//! Layered OpenRaster export (ADR-0008): archive structure, recomposition fidelity measured the way
//! an OpenRaster reader composites (W3C `svg:multiply` / `svg:screen` / `svg:src-over` on encoded
//! sRGB values, compared with `mergedimage.png` in CIEDE2000), and proof that exporting leaves the
//! open document untouched.

use std::collections::HashMap;
use std::io::Read;
use std::path::{Path, PathBuf};

use engine_core::{CanvasSizePreset, ColorP3, ExportFormat, LayerBlendMode, PigmentId, ToolKind};
use engine_gpu::export::linear_p3_to_linear_srgb;
use engine_gpu::{EngineConfig, WatercolorEngine};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

struct TempDir(PathBuf);

impl TempDir {
    fn new(tag: &str) -> Self {
        let dir = std::env::temp_dir().join(format!("avpp_ora_{tag}_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).expect("create temp dir");
        Self(dir)
    }
    fn join(&self, name: &str) -> PathBuf {
        self.0.join(name)
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn engine() -> WatercolorEngine {
    WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 512,
        surface_height: 512,
        scale_factor: 1.0,
        paper_seed: 0x0A11_CE55,
    })
    .expect("headless GPU init")
}

fn stroke(engine: &mut WatercolorEngine, p0: [f32; 2], p1: [f32; 2], t: &mut f64) {
    let steps = 32;
    let samples: Vec<StrokeSample> = (0..=steps)
        .map(|i| {
            let f = i as f32 / steps as f32;
            *t += 0.008;
            StrokeSample {
                x: p0[0] + (p1[0] - p0[0]) * f,
                y: p0[1] + (p1[1] - p0[1]) * f,
                pressure: 0.8,
                altitude: 1.2,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: *t,
                phase: if i == 0 {
                    StrokePhase::Down
                } else if i == steps {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                },
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            }
        })
        .collect();
    engine.push_stroke_samples(&samples);
}

fn wash(engine: &mut WatercolorEngine, pigment: PigmentId, y: f32, t: &mut f64) {
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(pigment);
    engine.set_brush_size(150.0);
    engine.set_brush_water(0.7);
    engine.set_brush_load(0.85);
    stroke(engine, [300.0, y], [1700.0, y], t);
    stroke(engine, [300.0, y + 90.0], [1700.0, y + 90.0], t);
    engine.step_simulation_headless(8, 1.0 / 60.0);
    engine.dry_instantly();
}

// ---------------------------------------------------------------------------------------------
// Minimal OpenRaster reader
// ---------------------------------------------------------------------------------------------

struct OraLayer {
    name: String,
    src: String,
    visible: bool,
    op: String,
}

struct Image {
    w: usize,
    h: usize,
    bit_depth: png::BitDepth,
    has_icc_profile: bool,
    /// Straight-alpha unit RGBA in the file's encoded domain (sRGB or Display P3).
    px: Vec<[f32; 4]>,
}

struct Ora {
    entries: HashMap<String, Vec<u8>>,
    first_entry: String,
    first_entry_stored: bool,
    layers_top_to_bottom: Vec<OraLayer>,
    w: usize,
    h: usize,
}

fn attr(tag: &str, key: &str) -> Option<String> {
    let needle = format!(" {key}=\"");
    let start = tag.find(&needle)? + needle.len();
    let end = start + tag[start..].find('"')?;
    Some(
        tag[start..end]
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&quot;", "\"")
            .replace("&apos;", "'")
            .replace("&amp;", "&"),
    )
}

fn read_ora(path: &Path) -> Ora {
    let file = std::fs::File::open(path).expect("open ora");
    let mut zip = zip::ZipArchive::new(file).expect("ora is a zip");
    let mut entries = HashMap::new();
    let (first_entry, first_entry_stored) = {
        let f = zip.by_index(0).expect("first entry");
        (
            f.name().expect("entry name").to_string(),
            f.compression() == zip::CompressionMethod::Stored,
        )
    };
    for i in 0..zip.len() {
        let mut f = zip.by_index(i).expect("entry");
        let mut buf = Vec::new();
        f.read_to_end(&mut buf).expect("read entry");
        entries.insert(f.name().expect("entry name").to_string(), buf);
    }
    let xml = String::from_utf8(entries["stack.xml"].clone()).expect("utf8 stack.xml");
    let image_tag = &xml[xml.find("<image").expect("<image>")..];
    let image_tag = &image_tag[..image_tag.find('>').unwrap()];
    let w: usize = attr(image_tag, "w").unwrap().parse().unwrap();
    let h: usize = attr(image_tag, "h").unwrap().parse().unwrap();
    let mut layers_top_to_bottom = Vec::new();
    let mut rest = xml.as_str();
    while let Some(pos) = rest.find("<layer ") {
        let tag_end = pos + rest[pos..].find("/>").expect("self-closing layer");
        let tag = &rest[pos..tag_end];
        layers_top_to_bottom.push(OraLayer {
            name: attr(tag, "name").unwrap(),
            src: attr(tag, "src").unwrap(),
            visible: attr(tag, "visibility").as_deref() != Some("hidden"),
            op: attr(tag, "composite-op").unwrap_or_else(|| "svg:src-over".into()),
        });
        rest = &rest[tag_end..];
    }
    Ora {
        entries,
        first_entry,
        first_entry_stored,
        layers_top_to_bottom,
        w,
        h,
    }
}

fn decode_png(bytes: &[u8]) -> Image {
    let mut decoder = png::Decoder::new(std::io::Cursor::new(bytes));
    decoder.set_transformations(png::Transformations::IDENTITY);
    let mut reader = decoder.read_info().expect("png info");
    let mut buf = vec![0u8; reader.output_buffer_size().expect("png size")];
    let info = reader.next_frame(&mut buf).expect("png frame");
    assert_eq!(info.color_type, png::ColorType::Rgba);
    let has_icc_profile = reader.info().icc_profile.is_some();
    let (w, h) = (info.width as usize, info.height as usize);
    let px = match info.bit_depth {
        png::BitDepth::Sixteen => buf[..w * h * 8]
            .as_chunks::<8>()
            .0
            .iter()
            .map(|c| {
                let v = |i: usize| u16::from_be_bytes([c[i], c[i + 1]]) as f32 / 65535.0;
                [v(0), v(2), v(4), v(6)]
            })
            .collect(),
        png::BitDepth::Eight => buf[..w * h * 4]
            .as_chunks::<4>()
            .0
            .iter()
            .map(|c| [c[0], c[1], c[2], c[3]].map(|v| v as f32 / 255.0))
            .collect(),
        other => panic!("unexpected bit depth {other:?}"),
    };
    Image {
        w,
        h,
        bit_depth: info.bit_depth,
        has_icc_profile,
        px,
    }
}

/// Composite the stack exactly as a W3C-compliant OpenRaster reader does (encoded domain,
/// opaque backdrop, straight alpha): `co = cb * (1 - as) + as * B(cb, cs)`.
fn recompose(ora: &Ora) -> Vec<[f32; 3]> {
    let mut out = vec![[0.0f32; 3]; ora.w * ora.h];
    for layer in ora.layers_top_to_bottom.iter().rev() {
        if !layer.visible {
            continue;
        }
        let img = decode_png(&ora.entries[&layer.src]);
        assert_eq!((img.w, img.h), (ora.w, ora.h), "layer {} size", layer.name);
        for (dst, src) in out.iter_mut().zip(img.px.iter()) {
            let a = src[3];
            for c in 0..3 {
                let cb = dst[c];
                let cs = src[c];
                let blended = match layer.op.as_str() {
                    "svg:multiply" => cb * cs,
                    "svg:screen" => cb + cs - cb * cs,
                    "svg:src-over" => cs,
                    other => panic!("unsupported composite-op {other}"),
                };
                dst[c] = cb * (1.0 - a) + a * blended;
            }
        }
    }
    out
}

// ---------------------------------------------------------------------------------------------
// CIEDE2000 on encoded sRGB
// ---------------------------------------------------------------------------------------------

fn linear_srgb_to_lab(r: f64, g: f64, b: f64) -> [f64; 3] {
    let x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047;
    let y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b;
    let z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883;
    let f = |t: f64| {
        if t > 216.0 / 24389.0 {
            t.cbrt()
        } else {
            (24389.0 / 27.0 * t + 16.0) / 116.0
        }
    };
    let (fx, fy, fz) = (f(x), f(y), f(z));
    [116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz)]
}

fn oetf_to_linear(v: f32) -> f64 {
    let v = v as f64;
    if v <= 0.04045 {
        v / 12.92
    } else {
        ((v + 0.055) / 1.055).powf(2.4)
    }
}

fn srgb_to_lab(c: [f32; 3]) -> [f64; 3] {
    linear_srgb_to_lab(
        oetf_to_linear(c[0]),
        oetf_to_linear(c[1]),
        oetf_to_linear(c[2]),
    )
}

/// Convert an encoded Display P3 triplet to CIE Lab via exact D65 primary transform -> CIE XYZ.
/// Returns `None` if the Display P3 color lies outside the unit sRGB gamut.
fn display_p3_in_srgb_to_lab(c: [f32; 3]) -> Option<[f64; 3]> {
    let srgb_lin = linear_p3_to_linear_srgb(ColorP3 {
        r: oetf_to_linear(c[0]) as f32,
        g: oetf_to_linear(c[1]) as f32,
        b: oetf_to_linear(c[2]) as f32,
    });
    if srgb_lin
        .iter()
        .all(|&v| v.is_finite() && (0.0..=1.0).contains(&v))
    {
        Some(linear_srgb_to_lab(
            srgb_lin[0] as f64,
            srgb_lin[1] as f64,
            srgb_lin[2] as f64,
        ))
    } else {
        None
    }
}

fn ciede2000(l1: [f64; 3], l2: [f64; 3]) -> f64 {
    use std::f64::consts::PI;
    let (lp1, a1, b1) = (l1[0], l1[1], l1[2]);
    let (lp2, a2, b2) = (l2[0], l2[1], l2[2]);
    let c1 = (a1 * a1 + b1 * b1).sqrt();
    let c2 = (a2 * a2 + b2 * b2).sqrt();
    let cbar7 = ((c1 + c2) / 2.0).powi(7);
    let g = 0.5 * (1.0 - (cbar7 / (cbar7 + 25f64.powi(7))).sqrt());
    let (a1p, a2p) = ((1.0 + g) * a1, (1.0 + g) * a2);
    let (c1p, c2p) = ((a1p * a1p + b1 * b1).sqrt(), (a2p * a2p + b2 * b2).sqrt());
    let hue = |b: f64, a: f64| {
        if b == 0.0 && a == 0.0 {
            0.0
        } else {
            let h = b.atan2(a).to_degrees();
            if h < 0.0 {
                h + 360.0
            } else {
                h
            }
        }
    };
    let (h1p, h2p) = (hue(b1, a1p), hue(b2, a2p));
    let dlp = lp2 - lp1;
    let dcp = c2p - c1p;
    let dhp = if c1p * c2p == 0.0 {
        0.0
    } else if (h2p - h1p).abs() <= 180.0 {
        h2p - h1p
    } else if h2p - h1p > 180.0 {
        h2p - h1p - 360.0
    } else {
        h2p - h1p + 360.0
    };
    let dhp_big = 2.0 * (c1p * c2p).sqrt() * (dhp.to_radians() / 2.0).sin();
    let lbar = (lp1 + lp2) / 2.0;
    let cbarp = (c1p + c2p) / 2.0;
    let hbarp = if c1p * c2p == 0.0 {
        h1p + h2p
    } else if (h1p - h2p).abs() <= 180.0 {
        (h1p + h2p) / 2.0
    } else if h1p + h2p < 360.0 {
        (h1p + h2p + 360.0) / 2.0
    } else {
        (h1p + h2p - 360.0) / 2.0
    };
    let t = 1.0 - 0.17 * (hbarp - 30.0).to_radians().cos()
        + 0.24 * (2.0 * hbarp).to_radians().cos()
        + 0.32 * (3.0 * hbarp + 6.0).to_radians().cos()
        - 0.20 * (4.0 * hbarp - 63.0).to_radians().cos();
    let dtheta = 30.0 * (-((hbarp - 275.0) / 25.0).powi(2)).exp();
    let cbarp7 = cbarp.powi(7);
    let rc = 2.0 * (cbarp7 / (cbarp7 + 25f64.powi(7))).sqrt();
    let sl = 1.0 + 0.015 * (lbar - 50.0).powi(2) / (20.0 + (lbar - 50.0).powi(2)).sqrt();
    let sc = 1.0 + 0.045 * cbarp;
    let sh = 1.0 + 0.015 * cbarp * t;
    let rt = -(2.0 * dtheta * PI / 180.0).sin() * rc;
    ((dlp / sl).powi(2)
        + (dcp / sc).powi(2)
        + (dhp_big / sh).powi(2)
        + rt * (dcp / sc) * (dhp_big / sh))
        .sqrt()
}

struct Fidelity {
    painted_pixels: usize,
    mean: f64,
    p95: f64,
    max: f64,
}

/// Recompose and compare with `mergedimage.png` over painted pixels (merged differs from the paper).
fn measure(ora: &Ora) -> Fidelity {
    let merged = decode_png(&ora.entries["mergedimage.png"]);
    let paper = decode_png(&ora.entries["data/paper.png"]);
    let recomposed = recompose(ora);
    let mut des = Vec::new();
    for i in 0..merged.px.len() {
        let m = [merged.px[i][0], merged.px[i][1], merged.px[i][2]];
        let p = [paper.px[i][0], paper.px[i][1], paper.px[i][2]];
        let lab_m = srgb_to_lab(m);
        if ciede2000(lab_m, srgb_to_lab(p)) < 1.0 {
            continue;
        }
        des.push(ciede2000(lab_m, srgb_to_lab(recomposed[i])));
    }
    assert!(!des.is_empty(), "nothing painted");
    des.sort_by(|a, b| a.partial_cmp(b).unwrap());
    Fidelity {
        painted_pixels: des.len(),
        mean: des.iter().sum::<f64>() / des.len() as f64,
        p95: des[(des.len() * 95 / 100).min(des.len() - 1)],
        max: *des.last().unwrap(),
    }
}

fn export(engine: &mut WatercolorEngine, path: &Path) -> Ora {
    let report = engine.export_openraster(path).expect("export ora");
    eprintln!(
        "ORA report: {} layers, {} clipped pixels",
        report.layer_count, report.clipped_pixels
    );
    let ora = read_ora(path);
    let ops: Vec<String> = ora
        .layers_top_to_bottom
        .iter()
        .map(|l| format!("{}={}", l.name, l.op))
        .collect();
    eprintln!("ORA stack (top first): {}", ops.join(", "));
    ora
}

// ---------------------------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------------------------

#[test]
fn ora_archive_follows_openraster_structure() {
    let tmp = TempDir::new("structure");
    let mut e = engine();
    let mut t = 0.0;
    wash(&mut e, PigmentId::UltramarineBlue, 600.0, &mut t);
    let top = e.add_layer("Cielo <tormenta> & \"luz\"");
    wash(&mut e, PigmentId::IndianYellow, 700.0, &mut t);
    e.set_layer_visibility(top, false);

    let path = tmp.join("structure.ora");
    let ora = export(&mut e, &path);

    assert_eq!(ora.first_entry, "mimetype");
    assert!(ora.first_entry_stored, "mimetype must be stored");
    assert_eq!(ora.entries["mimetype"], b"image/openraster");
    for required in ["stack.xml", "mergedimage.png", "Thumbnails/thumbnail.png"] {
        assert!(ora.entries.contains_key(required), "missing {required}");
    }
    let thumb = decode_png(&ora.entries["Thumbnails/thumbnail.png"]);
    assert!(thumb.w.max(thumb.h) <= 256);

    // Top-most first: hidden glaze, base layer, paper.
    let names: Vec<&str> = ora
        .layers_top_to_bottom
        .iter()
        .map(|l| l.name.as_str())
        .collect();
    assert_eq!(names.len(), 3);
    assert_eq!(names[0], "Cielo <tormenta> & \"luz\"");
    assert_eq!(names[2], "Paper");
    assert!(!ora.layers_top_to_bottom[0].visible);
    assert!(ora.layers_top_to_bottom[1].visible);
    // A transparent wash straight on paper only darkens: a pure multiply filter.
    assert_eq!(ora.layers_top_to_bottom[1].op, "svg:multiply");
    assert_eq!(ora.layers_top_to_bottom[2].op, "svg:src-over");

    // Unpainted paper is fully transparent in a filter layer (editable in any tool).
    let base = decode_png(&ora.entries[&ora.layers_top_to_bottom[1].src]);
    assert_eq!(
        base.px[0][3], 0.0,
        "corner of base layer must be transparent"
    );

    // The generic export entry point routes to the layered exporter.
    let via_export_image = tmp.join("via_export_image.ora");
    e.export_image(&via_export_image, ExportFormat::OpenRasterLayers)
        .expect("export_image ora");
    assert_eq!(read_ora(&via_export_image).layers_top_to_bottom.len(), 3);
}

#[test]
fn single_layer_recomposes_exactly() {
    let tmp = TempDir::new("single");
    let mut e = engine();
    let mut t = 0.0;
    wash(&mut e, PigmentId::UltramarineBlue, 600.0, &mut t);
    let ora = export(&mut e, &tmp.join("single.ora"));
    let fid = measure(&ora);
    eprintln!(
        "single layer: n={} mean={:.3} p95={:.3} max={:.3}",
        fid.painted_pixels, fid.mean, fid.p95, fid.max
    );
    assert!(
        fid.mean <= 0.5 && fid.max <= 1.5,
        "single layer ΔE00 too large"
    );
}

#[test]
fn three_transparent_glazes_recompose_within_tolerance() {
    let tmp = TempDir::new("glazes");
    let mut e = engine();
    let mut t = 0.0;
    wash(&mut e, PigmentId::IndianYellow, 500.0, &mut t);
    e.add_layer("Ftalo");
    wash(&mut e, PigmentId::PhthaloBlue, 650.0, &mut t);
    let carmine = e.add_layer("Carmín");
    wash(&mut e, PigmentId::AlizarinCrimson, 800.0, &mut t);
    assert!(e.set_layer_blend_mode(carmine, LayerBlendMode::MultiplyGlaze));

    let path = tmp.join("glazes.ora");
    let ora = export(&mut e, &path);
    // Keep a copy for manual validation with an external reader (e.g. Krita), see ADR-0008.
    if let Some(dir) = std::env::var_os("AVPP_ORA_EXPORT_DIR") {
        std::fs::copy(&path, Path::new(&dir).join("glazes.ora")).expect("copy ora");
        e.save_avpp(&Path::new(&dir).join("glazes.avpp"))
            .expect("save avpp for the Quick Look check");
    }
    let fid = measure(&ora);
    eprintln!(
        "three glazes: n={} mean={:.3} p95={:.3} max={:.3}",
        fid.painted_pixels, fid.mean, fid.p95, fid.max
    );
    assert!(fid.mean <= 0.5, "mean ΔE00 {:.3}", fid.mean);
    assert!(fid.p95 <= 1.0, "p95 ΔE00 {:.3}", fid.p95);
}

#[test]
fn screen_light_layer_recomposes_within_tolerance() {
    let tmp = TempDir::new("screen");
    let mut e = engine();
    let mut t = 0.0;
    wash(&mut e, PigmentId::UltramarineBlue, 600.0, &mut t);
    let light = e.add_layer("Luz");
    wash(&mut e, PigmentId::LemonYellow, 650.0, &mut t);
    assert!(e.set_layer_blend_mode(light, LayerBlendMode::ScreenLight));

    let ora = export(&mut e, &tmp.join("screen.ora"));
    eprintln!(
        "screen layer exported as {}",
        ora.layers_top_to_bottom[0].op
    );
    let fid = measure(&ora);
    eprintln!(
        "screen light: n={} mean={:.3} p95={:.3} max={:.3}",
        fid.painted_pixels, fid.mean, fid.p95, fid.max
    );
    assert!(fid.mean <= 0.5, "mean ΔE00 {:.3}", fid.mean);
    assert!(fid.p95 <= 1.0, "p95 ΔE00 {:.3}", fid.p95);
}

#[test]
fn opaque_light_over_dark_recomposes_via_src_over() {
    let tmp = TempDir::new("opaque");
    let mut e = engine();
    let mut t = 0.0;
    wash(&mut e, PigmentId::BurntUmber, 600.0, &mut t);
    e.add_layer("Blanco");
    wash(&mut e, PigmentId::TitaniumWhite, 650.0, &mut t);
    let ora = export(&mut e, &tmp.join("opaque.ora"));
    let fid = measure(&ora);
    // Multiply can never lighten: the white layer must fall back to `svg:src-over` (ADR-0008).
    eprintln!(
        "opaque light over dark: n={} mean={:.3} p95={:.3} max={:.3}",
        fid.painted_pixels, fid.mean, fid.p95, fid.max
    );
    assert_eq!(ora.layers_top_to_bottom[0].op, "svg:src-over");
    assert!(
        fid.mean <= 0.5 && fid.p95 <= 1.0,
        "opaque light ΔE00 too large"
    );
}

#[test]
fn export_leaves_open_document_untouched() {
    let tmp = TempDir::new("untouched");
    let mut e = engine();
    let mut t = 0.0;
    wash(&mut e, PigmentId::CobaltBlue, 600.0, &mut t);
    let hidden = e.add_layer("Oculta");
    wash(&mut e, PigmentId::PyrrolRed, 700.0, &mut t);
    e.set_layer_visibility(hidden, false);
    e.add_layer("Activa");
    wash(&mut e, PigmentId::YellowOchre, 800.0, &mut t);
    e.set_layer_opacity(2, 0.6);

    let before_pixels = e.render_to_rgba8_srgb(512, 512).expect("render before");
    let before_infos: Vec<_> = (0..e.layer_count()).map(|i| e.layer_info(i)).collect();
    let before_active = e.active_layer_index();
    let before_can_undo = e.can_undo();
    let before_can_redo = e.can_redo();

    export(&mut e, &tmp.join("untouched.ora"));

    let after_pixels = e.render_to_rgba8_srgb(512, 512).expect("render after");
    let after_infos: Vec<_> = (0..e.layer_count()).map(|i| e.layer_info(i)).collect();
    assert_eq!(before_infos, after_infos, "layer metadata changed");
    assert_eq!(before_active, e.active_layer_index());
    assert_eq!(before_can_undo, e.can_undo());
    assert_eq!(before_can_redo, e.can_redo());
    assert!(before_pixels == after_pixels, "on-screen composite changed");

    // The undo stack holds the same steps: undoing the opacity change still works first.
    assert!(e.undo());
    assert!((e.layer_info(2).expect("layer").opacity - 1.0).abs() < 1e-4);
}

#[test]
fn multilayer_blend_modes_and_display_p3_roundtrip_accuracy() {
    let tmp = TempDir::new("p3_roundtrip");
    let mut e = engine();
    let mut t = 0.0;

    // Layer 0 (Normal wide dark wash -> svg:multiply)
    e.set_tool(ToolKind::WatercolorRound);
    e.set_pigment(PigmentId::UltramarineBlue);
    e.set_brush_size(220.0);
    e.set_brush_water(0.70);
    e.set_brush_load(0.92);
    stroke(&mut e, [260.0, 520.0], [1740.0, 520.0], &mut t);
    stroke(&mut e, [260.0, 600.0], [1740.0, 600.0], &mut t);
    e.step_simulation_headless(8, 1.0 / 60.0);
    e.dry_instantly();

    // Layer 1 (blank layer -> fast transparent RGBA16 path)
    let _blank = e.add_layer("Vacia");

    // Layer 2 (MultiplyGlaze dark wash on lower region -> svg:multiply)
    let glaze = e.add_layer("Veladura Azul");
    wash(&mut e, PigmentId::UltramarineBlue, 1180.0, &mut t);
    assert!(e.set_layer_blend_mode(glaze, LayerBlendMode::MultiplyGlaze));

    // Layer 3 (hidden layer -> exercises dirty_from_prev_hidden across incremental below_cache)
    let hidden = e.add_layer("Oculta");
    wash(&mut e, PigmentId::BurntUmber, 1520.0, &mut t);
    e.set_layer_visibility(hidden, false);

    // Layer 4 (ScreenLight TitaniumWhite strictly inside Layer 0's dark wash -> svg:screen)
    let light = e.add_layer("Luz Blanca");
    e.set_tool(ToolKind::WatercolorRound);
    e.set_pigment(PigmentId::TitaniumWhite);
    e.set_brush_size(72.0);
    e.set_brush_water(0.65);
    e.set_brush_load(0.85);
    stroke(&mut e, [420.0, 560.0], [1580.0, 560.0], &mut t);
    e.step_simulation_headless(6, 1.0 / 60.0);
    e.dry_instantly();
    assert!(e.set_layer_blend_mode(light, LayerBlendMode::ScreenLight));

    // Layer 5 (Normal opaque TitaniumWhite crossing dark wash & paper -> svg:src-over)
    e.add_layer("Blanco Opaco");
    wash(&mut e, PigmentId::TitaniumWhite, 1220.0, &mut t);

    let p3_path = tmp.join("ref_p3_16.png");
    e.export_image(&p3_path, ExportFormat::Png16DisplayP3)
        .expect("export 16-bit Display P3 PNG");
    let p3_bytes = std::fs::read(&p3_path).expect("read P3 PNG");
    let p3_img = decode_png(&p3_bytes);
    assert_eq!(p3_img.bit_depth, png::BitDepth::Sixteen);
    assert!(p3_img.has_icc_profile, "Display P3 PNG must embed ICC");

    let ora = export(&mut e, &tmp.join("multilayer.ora"));
    assert_eq!(ora.layers_top_to_bottom.len(), 7); // 6 paint layers + Paper

    // Verify every exported layer PNG is 16-bit with embedded sRGB ICC profile and expected op.
    let ops_by_name: HashMap<&str, &str> = ora
        .layers_top_to_bottom
        .iter()
        .map(|l| (l.name.as_str(), l.op.as_str()))
        .collect();
    assert_eq!(ops_by_name["Capa 1"], "svg:multiply");
    assert_eq!(ops_by_name["Veladura Azul"], "svg:multiply");
    assert_eq!(ops_by_name["Luz Blanca"], "svg:screen");
    assert_eq!(ops_by_name["Blanco Opaco"], "svg:src-over");
    assert_eq!(ops_by_name["Paper"], "svg:src-over");

    let merged = decode_png(&ora.entries["mergedimage.png"]);
    assert_eq!(merged.bit_depth, png::BitDepth::Sixteen);
    assert!(
        merged.has_icc_profile,
        "mergedimage.png must embed sRGB ICC"
    );
    for layer in &ora.layers_top_to_bottom {
        let decoded = decode_png(&ora.entries[&layer.src]);
        assert_eq!(
            decoded.bit_depth,
            png::BitDepth::Sixteen,
            "layer {} must be 16-bit PNG",
            layer.name
        );
        assert!(
            decoded.has_icc_profile,
            "layer {} must embed sRGB ICC profile",
            layer.name
        );
    }

    // 1. Recomposition vs mergedimage.png (tests streaming add_filter_layer_png + oetf_u16 LUT)
    let fid = measure(&ora);
    eprintln!(
        "multilayer ora vs merged: n={} mean={:.4} p95={:.4} max={:.4}",
        fid.painted_pixels, fid.mean, fid.p95, fid.max
    );
    assert!(
        fid.mean <= 0.5,
        "multilayer ORA recomposition mean ΔE00 {:.4} > 0.5",
        fid.mean
    );
    assert!(
        fid.p95 <= 1.0,
        "multilayer ORA recomposition p95 ΔE00 {:.4} > 1.0",
        fid.p95
    );

    // 2. Display P3 16-bit roundtrip vs recomposed ORA stack on painted in-gamut pixels.
    let paper = decode_png(&ora.entries["data/paper.png"]);
    let recomposed = recompose(&ora);
    let mut p3_des = Vec::new();
    for i in 0..p3_img.px.len() {
        let m = [merged.px[i][0], merged.px[i][1], merged.px[i][2]];
        let p = [paper.px[i][0], paper.px[i][1], paper.px[i][2]];
        if ciede2000(srgb_to_lab(m), srgb_to_lab(p)) < 1.0 {
            continue;
        }
        if let Some(p3_lab) =
            display_p3_in_srgb_to_lab([p3_img.px[i][0], p3_img.px[i][1], p3_img.px[i][2]])
        {
            p3_des.push(ciede2000(p3_lab, srgb_to_lab(recomposed[i])));
        }
    }
    assert!(
        !p3_des.is_empty(),
        "expected painted in-gamut pixels for Display P3 roundtrip check"
    );
    p3_des.sort_by(|a, b| a.partial_cmp(b).unwrap());
    let p3_mean = p3_des.iter().sum::<f64>() / p3_des.len() as f64;
    let p3_p95 = p3_des[(p3_des.len() * 95 / 100).min(p3_des.len() - 1)];
    eprintln!(
        "multilayer P3->ORA roundtrip: n={} mean={:.4} p95={:.4}",
        p3_des.len(),
        p3_mean,
        p3_p95
    );
    assert!(
        p3_mean <= 0.5,
        "Display P3 roundtrip mean ΔE00 {:.4} > 0.5",
        p3_mean
    );
    assert!(
        p3_p95 <= 0.5,
        "Display P3 roundtrip p95 ΔE00 {:.4} > 0.5",
        p3_p95
    );
}
