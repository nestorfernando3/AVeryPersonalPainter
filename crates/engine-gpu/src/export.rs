//! Display P3 / sRGB image export: parallel multi-strip RFC-1950/1951/2083 lossless PNG
//! (8-bit and 16-bit with embedded Display P3 ICC profile or perceptual sRGB chunk),
//! perceptual OKLCh Display P3 -> sRGB gamut mapping, and high-quality YUV 4:4:4 JPEG export.

use std::borrow::Cow;
use std::io::{BufWriter, Write};
use std::path::Path;
use std::sync::OnceLock;

use engine_core::{
    display_p3_icc_profile, gamut_map_linear_p3_oklch, linear_p3_to_oklab, ColorP3, ExportFormat,
};
use flate2::{Compress, Compression, FlushCompress, Status};
use half::f16;
use jpeg_rusturbo::{ChromaSubsampling, JpegEncoder};

use crate::document::{checked_rgba_len, write_atomic_with, write_bytes_atomic};
use crate::EngineError;

const JPEG_EXPORT_QUALITY: u8 = 95;
pub(crate) const PNG_SIGNATURE: [u8; 8] = [137, 80, 78, 71, 13, 10, 26, 10];
const ADLER32_MOD: u64 = 65521;

/// Exact CIE D65 Linear Display P3 -> Linear sRGB transformation matrix
/// (`M_XYZ_to_sRGB * M_P3_to_XYZ`, rows sum to `1.000000000000`).
#[allow(clippy::excessive_precision)]
const LINEAR_P3_TO_LINEAR_SRGB: [[f64; 3]; 3] = [
    [1.224940176281, -0.224940176281, 0.0],
    [-0.042056954710, 1.042056954710, 0.0],
    [-0.019637554590, -0.078636045551, 1.098273600141],
];

/// Exact inverse CIE D65 Linear sRGB -> Linear Display P3 matrix (used for verification & gamut tests).
#[cfg(test)]
#[allow(clippy::excessive_precision)]
const LINEAR_SRGB_TO_LINEAR_P3: [[f64; 3]; 3] = [
    [0.822461968723, 0.177538031277, 0.0],
    [0.033194198856, 0.966805801144, 0.0],
    [0.017082630721, 0.072397440664, 0.910519928615],
];

#[derive(Copy, Clone)]
enum PngColorProfile {
    DisplayP3Icc,
    SrgbPerceptual,
}

struct ParallelIdatStrip {
    payload: Vec<u8>,
    crc: crc32fast::Hasher,
    adler: u32,
    raw_len: usize,
}

/// Exact RFC-1950 Adler-32 stream combination: `adler32(A || B)` from `(adler32(A), adler32(B), len(B))`.
#[inline]
fn adler32_combine(adler1: u32, adler2: u32, len2: usize) -> u32 {
    let rem = (len2 as u64) % ADLER32_MOD;
    let s1_1 = (adler1 & 0xFFFF) as u64;
    let s2_1 = (adler1 >> 16) as u64;
    let s1_2 = (adler2 & 0xFFFF) as u64;
    let s2_2 = (adler2 >> 16) as u64;
    let sum1 = (s1_1 + s1_2 + ADLER32_MOD - 1) % ADLER32_MOD;
    let sum2 = ((rem * s1_1) % ADLER32_MOD + s2_1 + s2_2 + ADLER32_MOD - rem) % ADLER32_MOD;
    ((sum2 << 16) | sum1) as u32
}

/// Apply PNG Filter Type 1 (`Sub`) into `out` (`out.len() == raw.len() + 1`).
#[inline]
fn apply_png_sub_filter(raw: &[u8], out: &mut [u8], bpp: usize) {
    debug_assert_eq!(out.len(), raw.len() + 1);
    out[0] = 1; // PNG Filter::Sub
    let dst = &mut out[1..];
    let head = bpp.min(raw.len());
    dst[..head].copy_from_slice(&raw[..head]);
    for ((d, &cur), &prev) in dst[head..]
        .iter_mut()
        .zip(&raw[head..])
        .zip(&raw[..raw.len() - head])
    {
        *d = cur.wrapping_sub(prev);
    }
}

fn deflate_push(
    deflater: &mut Compress,
    mut input: &[u8],
    out: &mut Vec<u8>,
    flush: FlushCompress,
) -> Result<(), EngineError> {
    loop {
        if out.capacity() - out.len() < 4096 {
            out.reserve(out.len().max(16 * 1024));
        }
        let before_in = deflater.total_in();
        let before_out = deflater.total_out();
        let status = deflater
            .compress_vec(input, out, flush)
            .map_err(|e| EngineError::Io(format!("parallel PNG deflate error: {e}")))?;
        let consumed = (deflater.total_in() - before_in) as usize;
        let produced = (deflater.total_out() - before_out) as usize;
        input = &input[consumed..];

        match flush {
            FlushCompress::None => {
                if input.is_empty() {
                    return Ok(());
                }
                if consumed == 0 && produced == 0 {
                    out.reserve(16 * 1024);
                }
            }
            FlushCompress::Sync => {
                // `Sync` completes once all input is consumed AND the compressor did not fill output.
                if input.is_empty() && status == Status::Ok && out.len() < out.capacity() {
                    return Ok(());
                }
                out.reserve(16 * 1024);
            }
            FlushCompress::Finish => {
                if status == Status::StreamEnd {
                    return Ok(());
                }
                if consumed == 0 && produced == 0 {
                    out.reserve(16 * 1024);
                }
            }
            _ => {
                if input.is_empty() {
                    return Ok(());
                }
            }
        }
    }
}

fn write_png_chunk<W: Write>(
    writer: &mut W,
    chunk_type: &[u8; 4],
    data: &[u8],
) -> Result<(), EngineError> {
    let len = u32::try_from(data.len())
        .map_err(|_| EngineError::Io("PNG chunk payload exceeds u32::MAX".to_string()))?;
    let mut crc = crc32fast::Hasher::new();
    crc.update(chunk_type);
    crc.update(data);
    let checksum = crc.finalize();
    writer
        .write_all(&len.to_be_bytes())
        .and_then(|()| writer.write_all(chunk_type))
        .and_then(|()| writer.write_all(data))
        .and_then(|()| writer.write_all(&checksum.to_be_bytes()))
        .map_err(|e| EngineError::Io(format!("failed to write PNG chunk: {e}")))
}

fn display_p3_iccp_chunk_data() -> &'static [u8] {
    static ICCP: OnceLock<Vec<u8>> = OnceLock::new();
    ICCP.get_or_init(|| {
        let icc = display_p3_icc_profile();
        let mut out = Vec::with_capacity(icc.len() + 32);
        out.extend_from_slice(b"ICC Profile\0");
        out.push(0u8); // Compression method 0: zlib deflate
        let mut comp = Compress::new(Compression::default(), true);
        let _ = deflate_push(&mut comp, &icc, &mut out, FlushCompress::Finish);
        out
    })
}

/// Parallel multi-strip RFC-1950/1951/2083 lossless RGBA PNG encoder.
/// Each worker thread converts rows on demand, applies `Filter::Sub`, computes SIMD Adler-32,
/// runs `flate2` raw DEFLATE with `FlushCompress::Sync` (or `Finish` on the final strip),
/// and precomputes the `IDAT` chunk's hardware CRC-32 — avoiding any full-frame pixel buffer.
fn encode_png_parallel_strips<F>(
    width: u32,
    height: u32,
    bit_depth: u8,
    fill_row: F,
) -> Result<Vec<ParallelIdatStrip>, EngineError>
where
    F: Fn(usize, &mut [u8]) + Sync,
{
    let bpp = if bit_depth == 16 { 8usize } else { 4usize };
    let row_bytes = (width as usize) * bpp;
    let filtered_row_len = row_bytes + 1;
    let hu = height as usize;

    let threads = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4)
        .min(10)
        .min(hu.max(1));
    let strip_count = if hu >= 256 { threads } else { 1 };
    let rows_per_strip = hu.div_ceil(strip_count);
    let fill_ref = &fill_row;

    let mut strips: Vec<ParallelIdatStrip> = std::thread::scope(|scope| {
        let mut handles = Vec::with_capacity(strip_count);
        for strip_idx in 0..strip_count {
            let y_start = strip_idx * rows_per_strip;
            if y_start >= hu {
                break;
            }
            let y_end = (y_start + rows_per_strip).min(hu);
            let is_first = strip_idx == 0;
            let is_last = y_end == hu;
            handles.push(
                scope.spawn(move || -> Result<ParallelIdatStrip, EngineError> {
                    let rows_here = y_end - y_start;
                    let mut raw_row = vec![0u8; row_bytes];
                    let mut filtered_row = vec![0u8; filtered_row_len];
                    let mut deflater = Compress::new(Compression::fast(), false);
                    let mut payload = Vec::with_capacity((rows_here * filtered_row_len) / 3 + 64);
                    if is_first {
                        // RFC 1950 zlib header: CM=8 (DEFLATE), CINFO=7 (32K window), FLEVEL=0, FCHECK=1
                        payload.extend_from_slice(&[0x78, 0x01]);
                    }
                    let mut adler = simd_adler32::Adler32::new();

                    for y in y_start..y_end {
                        fill_ref(y, &mut raw_row);
                        apply_png_sub_filter(&raw_row, &mut filtered_row, bpp);
                        adler.write(&filtered_row);
                        deflate_push(
                            &mut deflater,
                            &filtered_row,
                            &mut payload,
                            FlushCompress::None,
                        )?;
                    }

                    let final_flush = if is_last {
                        FlushCompress::Finish
                    } else {
                        FlushCompress::Sync
                    };
                    deflate_push(&mut deflater, &[], &mut payload, final_flush)?;

                    let mut crc = crc32fast::Hasher::new();
                    crc.update(b"IDAT");
                    crc.update(&payload);

                    Ok(ParallelIdatStrip {
                        payload,
                        crc,
                        adler: adler.finish(),
                        raw_len: rows_here * filtered_row_len,
                    })
                }),
            );
        }

        let mut out = Vec::with_capacity(handles.len());
        for h in handles {
            let strip = h.join().map_err(|_| {
                EngineError::Io("parallel PNG worker thread panicked".to_string())
            })??;
            out.push(strip);
        }
        Ok::<Vec<ParallelIdatStrip>, EngineError>(out)
    })?;

    if strips.is_empty() {
        return Err(EngineError::Io(
            "parallel PNG produced zero strips".to_string(),
        ));
    }

    let mut combined_adler = strips[0].adler;
    for s in &strips[1..] {
        combined_adler = adler32_combine(combined_adler, s.adler, s.raw_len);
    }
    let adler_be = combined_adler.to_be_bytes();
    let last = strips.last_mut().expect("non-empty strips");
    last.payload.extend_from_slice(&adler_be);
    last.crc.update(&adler_be);

    Ok(strips)
}

fn write_png_from_strips<W: Write>(
    writer: &mut W,
    width: u32,
    height: u32,
    bit_depth: u8,
    profile: PngColorProfile,
    strips: &[ParallelIdatStrip],
) -> Result<(), EngineError> {
    writer
        .write_all(&PNG_SIGNATURE)
        .map_err(|e| EngineError::Io(format!("failed to write PNG signature: {e}")))?;

    let mut ihdr = [0u8; 13];
    ihdr[0..4].copy_from_slice(&width.to_be_bytes());
    ihdr[4..8].copy_from_slice(&height.to_be_bytes());
    ihdr[8] = bit_depth;
    ihdr[9] = 6; // RGBA
    ihdr[10] = 0; // Deflate compression
    ihdr[11] = 0; // Adaptive filtering
    ihdr[12] = 0; // Non-interlaced
    write_png_chunk(writer, b"IHDR", &ihdr)?;

    match profile {
        PngColorProfile::DisplayP3Icc => {
            write_png_chunk(writer, b"iCCP", display_p3_iccp_chunk_data())?;
        }
        PngColorProfile::SrgbPerceptual => {
            write_png_chunk(writer, b"sRGB", &[0u8])?;
        }
    }

    for strip in strips {
        let len = u32::try_from(strip.payload.len())
            .map_err(|_| EngineError::Io("PNG IDAT strip exceeds u32::MAX".to_string()))?;
        let checksum = strip.crc.clone().finalize();
        writer
            .write_all(&len.to_be_bytes())
            .and_then(|()| writer.write_all(b"IDAT"))
            .and_then(|()| writer.write_all(&strip.payload))
            .and_then(|()| writer.write_all(&checksum.to_be_bytes()))
            .map_err(|e| EngineError::Io(format!("failed to write PNG IDAT strip: {e}")))?;
    }

    // IEND chunk (0 bytes, constant CRC32 = 0xAE426082)
    writer
        .write_all(&[0, 0, 0, 0, b'I', b'E', b'N', b'D', 0xAE, 0x42, 0x60, 0x82])
        .map_err(|e| EngineError::Io(format!("failed to write PNG IEND chunk: {e}")))?;
    Ok(())
}

fn encode_png_parallel_vec<F>(
    width: u32,
    height: u32,
    bit_depth: u8,
    profile: PngColorProfile,
    fill_row: F,
) -> Result<Vec<u8>, EngineError>
where
    F: Fn(usize, &mut [u8]) + Sync,
{
    let strips = encode_png_parallel_strips(width, height, bit_depth, fill_row)?;
    let total_idat: usize = strips.iter().map(|s| s.payload.len() + 12).sum();
    let mut out = Vec::with_capacity(total_idat + 1024);
    write_png_from_strips(&mut out, width, height, bit_depth, profile, &strips)?;
    Ok(out)
}

/// Encode Display P3 RGBA8 pixels into a PNG byte buffer with embedded Display P3 ICC profile.
pub fn encode_png_rgba8_display_p3(
    width: u32,
    height: u32,
    rgba8_p3: &[u8],
) -> Result<Vec<u8>, EngineError> {
    let expected = checked_rgba_len(width, height, 4)?;
    if rgba8_p3.len() != expected {
        return Err(EngineError::Io(format!(
            "Display P3 RGBA8 buffer size mismatch: expected {expected} bytes for {width}x{height}, got {}",
            rgba8_p3.len()
        )));
    }

    if height >= 256 {
        let row_bytes = (width as usize) * 4;
        return encode_png_parallel_vec(
            width,
            height,
            8,
            PngColorProfile::DisplayP3Icc,
            |y, dst| {
                dst.copy_from_slice(&rgba8_p3[y * row_bytes..(y + 1) * row_bytes]);
            },
        );
    }

    let icc = display_p3_icc_profile();
    let mut info = png::Info::with_size(width, height);
    info.color_type = png::ColorType::Rgba;
    info.bit_depth = png::BitDepth::Eight;
    info.icc_profile = Some(Cow::Owned(icc));

    let mut out = Vec::with_capacity((width as usize * height as usize) / 2);
    let mut encoder = png::Encoder::with_info(&mut out, info)
        .map_err(|e| EngineError::Io(format!("PNG8 Display P3 encoder init failed: {e}")))?;
    encoder.set_compression(png::Compression::Fast);
    let mut writer = encoder
        .write_header()
        .map_err(|e| EngineError::Io(format!("PNG8 Display P3 header write failed: {e}")))?;
    writer
        .write_image_data(rgba8_p3)
        .map_err(|e| EngineError::Io(format!("PNG8 Display P3 image write failed: {e}")))?;
    writer
        .finish()
        .map_err(|e| EngineError::Io(format!("PNG8 Display P3 finish failed: {e}")))?;
    Ok(out)
}

/// Encode Display P3 RGBA16 (big-endian channel bytes) into a 16-bit PNG with embedded Display P3 ICC profile.
pub fn encode_png_rgba16_display_p3(
    width: u32,
    height: u32,
    rgba16_be_p3: &[u8],
) -> Result<Vec<u8>, EngineError> {
    let expected = checked_rgba_len(width, height, 8)?;
    if rgba16_be_p3.len() != expected {
        return Err(EngineError::Io(format!(
            "Display P3 RGBA16 buffer size mismatch: expected {expected} bytes for {width}x{height}, got {}",
            rgba16_be_p3.len()
        )));
    }

    if height >= 256 {
        let row_bytes = (width as usize) * 8;
        return encode_png_parallel_vec(
            width,
            height,
            16,
            PngColorProfile::DisplayP3Icc,
            |y, dst| {
                dst.copy_from_slice(&rgba16_be_p3[y * row_bytes..(y + 1) * row_bytes]);
            },
        );
    }

    let icc = display_p3_icc_profile();
    let mut info = png::Info::with_size(width, height);
    info.color_type = png::ColorType::Rgba;
    info.bit_depth = png::BitDepth::Sixteen;
    info.icc_profile = Some(Cow::Owned(icc));

    let mut out = Vec::with_capacity(width as usize * height as usize * 2);
    let mut encoder = png::Encoder::with_info(&mut out, info)
        .map_err(|e| EngineError::Io(format!("PNG16 Display P3 encoder init failed: {e}")))?;
    encoder.set_compression(png::Compression::Fast);
    let mut writer = encoder
        .write_header()
        .map_err(|e| EngineError::Io(format!("PNG16 Display P3 header write failed: {e}")))?;
    writer
        .write_image_data(rgba16_be_p3)
        .map_err(|e| EngineError::Io(format!("PNG16 Display P3 image write failed: {e}")))?;
    writer
        .finish()
        .map_err(|e| EngineError::Io(format!("PNG16 Display P3 finish failed: {e}")))?;
    Ok(out)
}

fn encode_png_rgba8_srgb(
    width: u32,
    height: u32,
    rgba8_srgb: &[u8],
) -> Result<Vec<u8>, EngineError> {
    let expected = checked_rgba_len(width, height, 4)?;
    if rgba8_srgb.len() != expected {
        return Err(EngineError::Io(format!(
            "sRGB RGBA8 buffer size mismatch: expected {expected} bytes for {width}x{height}, got {}",
            rgba8_srgb.len()
        )));
    }

    if height >= 256 {
        let row_bytes = (width as usize) * 4;
        return encode_png_parallel_vec(
            width,
            height,
            8,
            PngColorProfile::SrgbPerceptual,
            |y, dst| {
                dst.copy_from_slice(&rgba8_srgb[y * row_bytes..(y + 1) * row_bytes]);
            },
        );
    }

    let mut out = Vec::with_capacity((width as usize * height as usize) / 2);
    let mut encoder = png::Encoder::new(&mut out, width, height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    encoder.set_source_srgb(png::SrgbRenderingIntent::Perceptual);
    encoder.set_compression(png::Compression::Fast);

    let mut writer = encoder
        .write_header()
        .map_err(|e| EngineError::Io(format!("PNG8 sRGB header write failed: {e}")))?;
    writer
        .write_image_data(rgba8_srgb)
        .map_err(|e| EngineError::Io(format!("PNG8 sRGB image write failed: {e}")))?;
    writer
        .finish()
        .map_err(|e| EngineError::Io(format!("PNG8 sRGB finish failed: {e}")))?;
    Ok(out)
}

/// Convert Linear Display P3 to unclamped Linear sRGB via the exact D65 primary transform.
#[inline]
pub fn linear_p3_to_linear_srgb(c: ColorP3) -> [f32; 3] {
    let r = if c.r.is_finite() { c.r as f64 } else { 0.0 };
    let g = if c.g.is_finite() { c.g as f64 } else { 0.0 };
    let b = if c.b.is_finite() { c.b as f64 } else { 0.0 };
    [
        (LINEAR_P3_TO_LINEAR_SRGB[0][0] * r
            + LINEAR_P3_TO_LINEAR_SRGB[0][1] * g
            + LINEAR_P3_TO_LINEAR_SRGB[0][2] * b) as f32,
        (LINEAR_P3_TO_LINEAR_SRGB[1][0] * r
            + LINEAR_P3_TO_LINEAR_SRGB[1][1] * g
            + LINEAR_P3_TO_LINEAR_SRGB[1][2] * b) as f32,
        (LINEAR_P3_TO_LINEAR_SRGB[2][0] * r
            + LINEAR_P3_TO_LINEAR_SRGB[2][1] * g
            + LINEAR_P3_TO_LINEAR_SRGB[2][2] * b) as f32,
    ]
}

#[inline]
fn in_unit_rgb(rgb: [f32; 3]) -> bool {
    rgb[0].is_finite()
        && rgb[1].is_finite()
        && rgb[2].is_finite()
        && rgb[0] >= 0.0
        && rgb[1] >= 0.0
        && rgb[2] >= 0.0
        && rgb[0] <= 1.0
        && rgb[1] <= 1.0
        && rgb[2] <= 1.0
}

/// Convert Linear Display P3 into `[0, 1]^3` Linear sRGB with perceptual OKLCh chroma compression.
///
/// Colors already inside sRGB are converted exactly with zero distortion. Out-of-sRGB Display P3
/// colors (vivid reds, greens, cyans) preserve their perceptual OKLCh lightness `L` and hue `h`
/// while smoothly compressing chroma onto the sRGB gamut boundary.
#[allow(clippy::excessive_precision)]
pub fn gamut_map_linear_p3_to_linear_srgb_oklch(c: ColorP3) -> [f32; 3] {
    if !c.r.is_finite() || !c.g.is_finite() || !c.b.is_finite() {
        return [0.0, 0.0, 0.0];
    }

    let direct = linear_p3_to_linear_srgb(c);
    if in_unit_rgb(direct) {
        return direct;
    }

    // Zero-trig Cartesian OKLab chroma bisection preserving exact OKLCh lightness L and hue h.
    let [okl, oka, okb] = linear_p3_to_oklab(c);
    if !okl.is_finite() || okl <= 0.0 {
        return [0.0, 0.0, 0.0];
    }
    if okl >= 1.0 {
        return [1.0, 1.0, 1.0];
    }

    let dl = 0.3963377922 * oka + 0.2158037581 * okb;
    let dm = -0.1055613423 * oka - 0.0638541748 * okb;
    let ds = -0.0894841821 * oka - 1.2914855379 * okb;

    let mut lo = 0.0f32;
    let mut hi = 1.0f32;
    for _ in 0..18 {
        let mid = 0.5 * (lo + hi);
        let l_ = okl + mid * dl;
        let m_ = okl + mid * dm;
        let s_ = okl + mid * ds;
        let l = l_ * l_ * l_;
        let m = m_ * m_ * m_;
        let s = s_ * s_ * s_;
        let probe_p3 = ColorP3 {
            r: 3.1277689573 * l - 2.2571357663 * m + 0.1293668090 * s,
            g: -1.0910090160 * l + 2.4133317135 * m - 0.3223226975 * s,
            b: -0.0260108092 * l - 0.5080413222 * m + 1.5340521314 * s,
        };
        let probe_srgb = linear_p3_to_linear_srgb(probe_p3);
        if in_unit_rgb(probe_srgb) {
            lo = mid;
        } else {
            hi = mid;
        }
    }

    let l_ = okl + lo * dl;
    let m_ = okl + lo * dm;
    let s_ = okl + lo * ds;
    let l = l_ * l_ * l_;
    let m = m_ * m_ * m_;
    let s = s_ * s_ * s_;
    let mapped_p3 = ColorP3 {
        r: 3.1277689573 * l - 2.2571357663 * m + 0.1293668090 * s,
        g: -1.0910090160 * l + 2.4133317135 * m - 0.3223226975 * s,
        b: -0.0260108092 * l - 0.5080413222 * m + 1.5340521314 * s,
    };
    let mapped_srgb = linear_p3_to_linear_srgb(mapped_p3);
    [
        mapped_srgb[0].clamp(0.0, 1.0),
        mapped_srgb[1].clamp(0.0, 1.0),
        mapped_srgb[2].clamp(0.0, 1.0),
    ]
}

#[inline]
fn srgb_oetf_f64(linear: f64) -> f64 {
    let x = if linear.is_finite() {
        linear.clamp(0.0, 1.0)
    } else {
        0.0
    };
    if x <= 0.003_130_8 {
        12.92 * x
    } else {
        1.055 * x.powf(1.0 / 2.4) - 0.055
    }
}

/// 65,536-entry L1-cache-resident sRGB/Display-P3 OETF table (`<= 0.025 LSB` error vs `f64::powf`).
fn oetf_u8_lut() -> &'static [u8; 65536] {
    static LUT: OnceLock<Box<[u8; 65536]>> = OnceLock::new();
    LUT.get_or_init(|| {
        let mut table = Box::new([0u8; 65536]);
        for (i, slot) in table.iter_mut().enumerate() {
            let x = (i as f64) / 65535.0;
            *slot = (srgb_oetf_f64(x) * 255.0).round().clamp(0.0, 255.0) as u8;
        }
        table
    })
}

/// Exact 65,536-entry `f16` bit-pattern -> OETF 8-bit LUT (64 KiB, L1D-resident).
pub(crate) fn f16_oetf_u8_lut() -> &'static [u8; 65536] {
    static LUT: OnceLock<Box<[u8; 65536]>> = OnceLock::new();
    LUT.get_or_init(|| {
        let mut table = Box::new([0u8; 65536]);
        for (bits, slot) in table.iter_mut().enumerate() {
            let v = f16::from_bits(bits as u16).to_f32() as f64;
            *slot = (srgb_oetf_f64(v) * 255.0).round().clamp(0.0, 255.0) as u8;
        }
        table
    })
}

/// Exact 65,536-entry `f16` bit-pattern -> linear `[0, 1]` 8-bit alpha LUT (64 KiB).
pub(crate) fn f16_unit_u8_lut() -> &'static [u8; 65536] {
    static LUT: OnceLock<Box<[u8; 65536]>> = OnceLock::new();
    LUT.get_or_init(|| {
        let mut table = Box::new([0u8; 65536]);
        for (bits, slot) in table.iter_mut().enumerate() {
            let v = f16::from_bits(bits as u16).to_f32() as f64;
            let x = if v.is_finite() {
                v.clamp(0.0, 1.0)
            } else {
                0.0
            };
            *slot = (x * 255.0).round().clamp(0.0, 255.0) as u8;
        }
        table
    })
}

/// Exact 65,536-entry `f16` bit-pattern -> OETF 16-bit big-endian LUT (128 KiB).
fn f16_oetf_u16_be_lut() -> &'static [[u8; 2]; 65536] {
    static LUT: OnceLock<Box<[[u8; 2]; 65536]>> = OnceLock::new();
    LUT.get_or_init(|| {
        let mut table = Box::new([[0u8; 2]; 65536]);
        for (bits, slot) in table.iter_mut().enumerate() {
            let v = f16::from_bits(bits as u16).to_f32() as f64;
            let q = (srgb_oetf_f64(v) * 65535.0).round().clamp(0.0, 65535.0) as u16;
            *slot = q.to_be_bytes();
        }
        table
    })
}

/// Exact 65,536-entry `f16` bit-pattern -> linear `[0, 1]` 16-bit big-endian alpha LUT (128 KiB).
fn f16_unit_u16_be_lut() -> &'static [[u8; 2]; 65536] {
    static LUT: OnceLock<Box<[[u8; 2]; 65536]>> = OnceLock::new();
    LUT.get_or_init(|| {
        let mut table = Box::new([[0u8; 2]; 65536]);
        for (bits, slot) in table.iter_mut().enumerate() {
            let v = f16::from_bits(bits as u16).to_f32() as f64;
            let x = if v.is_finite() {
                v.clamp(0.0, 1.0)
            } else {
                0.0
            };
            let q = (x * 65535.0).round().clamp(0.0, 65535.0) as u16;
            *slot = q.to_be_bytes();
        }
        table
    })
}

/// Exact 65,536-entry `f16` bit-pattern -> `f32` table (256 KiB, avoids software bit-unpacking).
fn f16_to_f32_lut() -> &'static [f32; 65536] {
    static LUT: OnceLock<Box<[f32; 65536]>> = OnceLock::new();
    LUT.get_or_init(|| {
        let mut table = Box::new([0.0f32; 65536]);
        for (bits, slot) in table.iter_mut().enumerate() {
            *slot = f16::from_bits(bits as u16).to_f32();
        }
        table
    })
}

#[inline(always)]
fn unit_f32_to_u8(v: f32) -> u8 {
    let x = if v.is_finite() {
        v.clamp(0.0, 1.0)
    } else {
        0.0
    };
    (x * 255.0 + 0.5) as u8
}

#[inline(always)]
fn linear_to_oetf_u8_fast(v: f32, lut: &[u8; 65536]) -> u8 {
    if !v.is_finite() || v <= 0.0 {
        return 0;
    }
    if v >= 1.0 {
        return 255;
    }
    if v <= 0.003_130_8 {
        return (v * (12.92 * 255.0) + 0.5) as u8;
    }
    lut[(v * 65535.0 + 0.5) as usize]
}

#[inline]
fn linear_to_oetf_u16(v: f32) -> u16 {
    (srgb_oetf_f64(v as f64) * 65535.0)
        .round()
        .clamp(0.0, 65535.0) as u16
}

#[inline]
fn unit_f32_to_u16(v: f32) -> u16 {
    let x = if v.is_finite() {
        (v as f64).clamp(0.0, 1.0)
    } else {
        0.0
    };
    (x * 65535.0).round().clamp(0.0, 65535.0) as u16
}

fn parallel_convert_pixels<F>(pixels: &[[f32; 4]], out: &mut [u8], bytes_per_px: usize, f: F)
where
    F: Fn(&[[f32; 4]], &mut [u8]) + Sync,
{
    let n = pixels.len();
    if n < 16_384 {
        f(pixels, out);
        return;
    }
    let threads = std::thread::available_parallelism()
        .map(|t| t.get())
        .unwrap_or(4)
        .min(10)
        .min(n);
    let chunk_px = n.div_ceil(threads);
    let chunk_bytes = chunk_px * bytes_per_px;
    let f_ref = &f;
    std::thread::scope(|scope| {
        for (px_chunk, out_chunk) in pixels.chunks(chunk_px).zip(out.chunks_mut(chunk_bytes)) {
            scope.spawn(move || {
                f_ref(px_chunk, out_chunk);
            });
        }
    });
}

/// Export Linear Display P3 RGBA16F/f32 canvas pixels (`width * height * 4` linear f32)
/// to PNG (8/16-bit Display P3 with ICC or perceptual OKLCh->sRGB) or JPEG (Display P3 / sRGB).
pub fn export_linear_p3_image(
    path: &Path,
    width: u32,
    height: u32,
    linear_p3_rgba: &[f32],
    format: ExportFormat,
) -> Result<(), EngineError> {
    let expected_floats = checked_rgba_len(width, height, 4)?;
    if linear_p3_rgba.len() != expected_floats {
        return Err(EngineError::Io(format!(
            "linear_p3_rgba buffer size mismatch: expected {expected_floats} floats for {width}x{height}, got {}",
            linear_p3_rgba.len()
        )));
    }
    let pixel_count = (width as usize) * (height as usize);
    let (pixels, _) = linear_p3_rgba.as_chunks::<4>();

    let encoded = match format {
        ExportFormat::Png8DisplayP3 => {
            let lut = oetf_u8_lut();
            let mut rgba8 = vec![0u8; pixel_count * 4];
            parallel_convert_pixels(pixels, &mut rgba8, 4, |px_c, out_c| {
                let (dst_px, _) = out_c.as_chunks_mut::<4>();
                for (px, dst) in px_c.iter().zip(dst_px.iter_mut()) {
                    let p3 = gamut_map_linear_p3_oklch(ColorP3 {
                        r: px[0],
                        g: px[1],
                        b: px[2],
                    });
                    dst[0] = linear_to_oetf_u8_fast(p3.r, lut);
                    dst[1] = linear_to_oetf_u8_fast(p3.g, lut);
                    dst[2] = linear_to_oetf_u8_fast(p3.b, lut);
                    dst[3] = unit_f32_to_u8(px[3]);
                }
            });
            encode_png_rgba8_display_p3(width, height, &rgba8)?
        }
        ExportFormat::Png16DisplayP3 => {
            let mut rgba16_be = vec![0u8; pixel_count * 8];
            parallel_convert_pixels(pixels, &mut rgba16_be, 8, |px_c, out_c| {
                let (dst_px, _) = out_c.as_chunks_mut::<8>();
                for (px, dst) in px_c.iter().zip(dst_px.iter_mut()) {
                    let p3 = gamut_map_linear_p3_oklch(ColorP3 {
                        r: px[0],
                        g: px[1],
                        b: px[2],
                    });
                    dst[0..2].copy_from_slice(&linear_to_oetf_u16(p3.r).to_be_bytes());
                    dst[2..4].copy_from_slice(&linear_to_oetf_u16(p3.g).to_be_bytes());
                    dst[4..6].copy_from_slice(&linear_to_oetf_u16(p3.b).to_be_bytes());
                    dst[6..8].copy_from_slice(&unit_f32_to_u16(px[3]).to_be_bytes());
                }
            });
            encode_png_rgba16_display_p3(width, height, &rgba16_be)?
        }
        ExportFormat::Png8Srgb => {
            let lut = oetf_u8_lut();
            let mut rgba8 = vec![0u8; pixel_count * 4];
            parallel_convert_pixels(pixels, &mut rgba8, 4, |px_c, out_c| {
                let (dst_px, _) = out_c.as_chunks_mut::<4>();
                for (px, dst) in px_c.iter().zip(dst_px.iter_mut()) {
                    let srgb = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
                        r: px[0],
                        g: px[1],
                        b: px[2],
                    });
                    dst[0] = linear_to_oetf_u8_fast(srgb[0], lut);
                    dst[1] = linear_to_oetf_u8_fast(srgb[1], lut);
                    dst[2] = linear_to_oetf_u8_fast(srgb[2], lut);
                    dst[3] = unit_f32_to_u8(px[3]);
                }
            });
            encode_png_rgba8_srgb(width, height, &rgba8)?
        }
        ExportFormat::JpegDisplayP3 => {
            let lut = oetf_u8_lut();
            let mut rgb8 = vec![0u8; pixel_count * 3];
            parallel_convert_pixels(pixels, &mut rgb8, 3, |px_c, out_c| {
                let (dst_px, _) = out_c.as_chunks_mut::<3>();
                for (px, dst) in px_c.iter().zip(dst_px.iter_mut()) {
                    let p3 = gamut_map_linear_p3_oklch(ColorP3 {
                        r: px[0],
                        g: px[1],
                        b: px[2],
                    });
                    dst[0] = linear_to_oetf_u8_fast(p3.r, lut);
                    dst[1] = linear_to_oetf_u8_fast(p3.g, lut);
                    dst[2] = linear_to_oetf_u8_fast(p3.b, lut);
                }
            });
            let mut jpeg_bytes = Vec::with_capacity(pixel_count / 2);
            let mut enc = JpegEncoder::new_with_quality(&mut jpeg_bytes, JPEG_EXPORT_QUALITY);
            enc.set_subsampling(ChromaSubsampling::Yuv444);
            enc.set_icc_profile(Some(display_p3_icc_profile()));
            enc.encode_rgb(&rgb8, width, height)
                .map_err(|e| EngineError::Io(format!("JPEG Display P3 encode failed: {e}")))?;
            jpeg_bytes
        }
        ExportFormat::JpegSrgb => {
            let lut = oetf_u8_lut();
            let mut rgb8 = vec![0u8; pixel_count * 3];
            parallel_convert_pixels(pixels, &mut rgb8, 3, |px_c, out_c| {
                let (dst_px, _) = out_c.as_chunks_mut::<3>();
                for (px, dst) in px_c.iter().zip(dst_px.iter_mut()) {
                    let srgb = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
                        r: px[0],
                        g: px[1],
                        b: px[2],
                    });
                    dst[0] = linear_to_oetf_u8_fast(srgb[0], lut);
                    dst[1] = linear_to_oetf_u8_fast(srgb[1], lut);
                    dst[2] = linear_to_oetf_u8_fast(srgb[2], lut);
                }
            });
            let mut jpeg_bytes = Vec::with_capacity(pixel_count / 2);
            let mut enc = JpegEncoder::new_with_quality(&mut jpeg_bytes, JPEG_EXPORT_QUALITY);
            enc.set_subsampling(ChromaSubsampling::Yuv444);
            enc.encode_rgb(&rgb8, width, height)
                .map_err(|e| EngineError::Io(format!("JPEG sRGB encode failed: {e}")))?;
            jpeg_bytes
        }
    };

    write_bytes_atomic(path, &encoded)
}

/// Stream-export mapped GPU `Rgba16Float` Linear Display P3 rows directly to PNG or JPEG without
/// allocating a 256 MB `Vec<f32>` intermediate or a full-frame uncompressed PNG pixel buffer.
pub fn export_rgba16f_p3_image(
    path: &Path,
    width: u32,
    height: u32,
    mapped_f16_bytes: &[u8],
    padded_bytes_per_row: u32,
    format: ExportFormat,
) -> Result<(), EngineError> {
    let wu = width as usize;
    let hu = height as usize;
    let unpadded_bpr = checked_rgba_len(width, 1, 8)?;
    let padded_bpr = padded_bytes_per_row as usize;
    if padded_bpr < unpadded_bpr {
        return Err(EngineError::Io(format!(
            "padded_bytes_per_row ({padded_bpr}) < unpadded row width ({unpadded_bpr})"
        )));
    }
    let min_mapped = padded_bpr.checked_mul(hu).ok_or_else(|| {
        EngineError::Io(format!(
            "mapped f16 buffer size overflow for {width}x{height}"
        ))
    })?;
    if mapped_f16_bytes.len() < min_mapped {
        return Err(EngineError::Io(format!(
            "mapped f16 buffer too small: expected >= {min_mapped} bytes, got {}",
            mapped_f16_bytes.len()
        )));
    }

    match format {
        ExportFormat::Png8DisplayP3 => {
            let oetf_f16 = f16_oetf_u8_lut();
            let unit_f16 = f16_unit_u8_lut();
            let oetf_f32 = oetf_u8_lut();
            let f16_f32 = f16_to_f32_lut();
            let strips = encode_png_parallel_strips(width, height, 8, |y, dst_row| {
                let row_bytes = &mapped_f16_bytes[y * padded_bpr..y * padded_bpr + unpadded_bpr];
                let halves: &[u16] = bytemuck::cast_slice(row_bytes);
                let (src_px, _) = halves.as_chunks::<4>();
                let (dst_px, _) = dst_row.as_chunks_mut::<4>();
                for (px, dst) in src_px.iter().zip(dst_px.iter_mut()) {
                    let rb = px[0];
                    let gb = px[1];
                    let bb = px[2];
                    let ab = px[3];
                    if rb <= 0x3C00 && gb <= 0x3C00 && bb <= 0x3C00 {
                        dst[0] = oetf_f16[rb as usize];
                        dst[1] = oetf_f16[gb as usize];
                        dst[2] = oetf_f16[bb as usize];
                    } else {
                        let p3 = gamut_map_linear_p3_oklch(ColorP3 {
                            r: f16_f32[rb as usize],
                            g: f16_f32[gb as usize],
                            b: f16_f32[bb as usize],
                        });
                        dst[0] = linear_to_oetf_u8_fast(p3.r, oetf_f32);
                        dst[1] = linear_to_oetf_u8_fast(p3.g, oetf_f32);
                        dst[2] = linear_to_oetf_u8_fast(p3.b, oetf_f32);
                    }
                    dst[3] = if ab == 0x3C00 {
                        255
                    } else {
                        unit_f16[ab as usize]
                    };
                }
            })?;
            write_atomic_with(path, |file| {
                let mut writer = BufWriter::with_capacity(256 * 1024, file);
                write_png_from_strips(
                    &mut writer,
                    width,
                    height,
                    8,
                    PngColorProfile::DisplayP3Icc,
                    &strips,
                )?;
                writer
                    .into_inner()
                    .map_err(|e| EngineError::Io(format!("PNG8 flush failed: {e}")))
            })
        }
        ExportFormat::Png16DisplayP3 => {
            let oetf_f16 = f16_oetf_u16_be_lut();
            let unit_f16 = f16_unit_u16_be_lut();
            let f16_f32 = f16_to_f32_lut();
            let strips = encode_png_parallel_strips(width, height, 16, |y, dst_row| {
                let row_bytes = &mapped_f16_bytes[y * padded_bpr..y * padded_bpr + unpadded_bpr];
                let halves: &[u16] = bytemuck::cast_slice(row_bytes);
                let (src_px, _) = halves.as_chunks::<4>();
                let (dst_px, _) = dst_row.as_chunks_mut::<8>();
                for (px, dst) in src_px.iter().zip(dst_px.iter_mut()) {
                    let rb = px[0];
                    let gb = px[1];
                    let bb = px[2];
                    let ab = px[3];
                    if rb <= 0x3C00 && gb <= 0x3C00 && bb <= 0x3C00 {
                        let r16 = oetf_f16[rb as usize];
                        let g16 = oetf_f16[gb as usize];
                        let b16 = oetf_f16[bb as usize];
                        dst[0] = r16[0];
                        dst[1] = r16[1];
                        dst[2] = g16[0];
                        dst[3] = g16[1];
                        dst[4] = b16[0];
                        dst[5] = b16[1];
                    } else {
                        let p3 = gamut_map_linear_p3_oklch(ColorP3 {
                            r: f16_f32[rb as usize],
                            g: f16_f32[gb as usize],
                            b: f16_f32[bb as usize],
                        });
                        dst[0..2].copy_from_slice(&linear_to_oetf_u16(p3.r).to_be_bytes());
                        dst[2..4].copy_from_slice(&linear_to_oetf_u16(p3.g).to_be_bytes());
                        dst[4..6].copy_from_slice(&linear_to_oetf_u16(p3.b).to_be_bytes());
                    }
                    let a16 = if ab == 0x3C00 {
                        [0xFF, 0xFF]
                    } else {
                        unit_f16[ab as usize]
                    };
                    dst[6] = a16[0];
                    dst[7] = a16[1];
                }
            })?;
            write_atomic_with(path, |file| {
                let mut writer = BufWriter::with_capacity(256 * 1024, file);
                write_png_from_strips(
                    &mut writer,
                    width,
                    height,
                    16,
                    PngColorProfile::DisplayP3Icc,
                    &strips,
                )?;
                writer
                    .into_inner()
                    .map_err(|e| EngineError::Io(format!("PNG16 flush failed: {e}")))
            })
        }
        ExportFormat::Png8Srgb => {
            let oetf_f32 = oetf_u8_lut();
            let unit_f16 = f16_unit_u8_lut();
            let f16_f32 = f16_to_f32_lut();
            let strips = encode_png_parallel_strips(width, height, 8, |y, dst_row| {
                let row_bytes = &mapped_f16_bytes[y * padded_bpr..y * padded_bpr + unpadded_bpr];
                let halves: &[u16] = bytemuck::cast_slice(row_bytes);
                let (src_px, _) = halves.as_chunks::<4>();
                let (dst_px, _) = dst_row.as_chunks_mut::<4>();
                for (px, dst) in src_px.iter().zip(dst_px.iter_mut()) {
                    let srgb = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
                        r: f16_f32[px[0] as usize],
                        g: f16_f32[px[1] as usize],
                        b: f16_f32[px[2] as usize],
                    });
                    dst[0] = linear_to_oetf_u8_fast(srgb[0], oetf_f32);
                    dst[1] = linear_to_oetf_u8_fast(srgb[1], oetf_f32);
                    dst[2] = linear_to_oetf_u8_fast(srgb[2], oetf_f32);
                    let ab = px[3];
                    dst[3] = if ab == 0x3C00 {
                        255
                    } else {
                        unit_f16[ab as usize]
                    };
                }
            })?;
            write_atomic_with(path, |file| {
                let mut writer = BufWriter::with_capacity(256 * 1024, file);
                write_png_from_strips(
                    &mut writer,
                    width,
                    height,
                    8,
                    PngColorProfile::SrgbPerceptual,
                    &strips,
                )?;
                writer
                    .into_inner()
                    .map_err(|e| EngineError::Io(format!("PNG8 sRGB flush failed: {e}")))
            })
        }
        ExportFormat::JpegDisplayP3 | ExportFormat::JpegSrgb => {
            let is_p3 = matches!(format, ExportFormat::JpegDisplayP3);
            let oetf_f16 = f16_oetf_u8_lut();
            let oetf_f32 = oetf_u8_lut();
            let f16_f32 = f16_to_f32_lut();
            let pixel_count = wu * hu;
            let row_rgb_bytes = wu * 3;
            let mut rgb8 = vec![0u8; pixel_count * 3];

            let convert_rows = |y_start: usize, out_chunk: &mut [u8]| {
                let rows_here = out_chunk.len() / row_rgb_bytes;
                for ly in 0..rows_here {
                    let y = y_start + ly;
                    let row_bytes =
                        &mapped_f16_bytes[y * padded_bpr..y * padded_bpr + unpadded_bpr];
                    let halves: &[u16] = bytemuck::cast_slice(row_bytes);
                    let (src_px, _) = halves.as_chunks::<4>();
                    let dst_row = &mut out_chunk[ly * row_rgb_bytes..(ly + 1) * row_rgb_bytes];
                    let (dst_px, _) = dst_row.as_chunks_mut::<3>();
                    if is_p3 {
                        for (px, dst) in src_px.iter().zip(dst_px.iter_mut()) {
                            let rb = px[0];
                            let gb = px[1];
                            let bb = px[2];
                            if rb <= 0x3C00 && gb <= 0x3C00 && bb <= 0x3C00 {
                                dst[0] = oetf_f16[rb as usize];
                                dst[1] = oetf_f16[gb as usize];
                                dst[2] = oetf_f16[bb as usize];
                            } else {
                                let p3 = gamut_map_linear_p3_oklch(ColorP3 {
                                    r: f16_f32[rb as usize],
                                    g: f16_f32[gb as usize],
                                    b: f16_f32[bb as usize],
                                });
                                dst[0] = linear_to_oetf_u8_fast(p3.r, oetf_f32);
                                dst[1] = linear_to_oetf_u8_fast(p3.g, oetf_f32);
                                dst[2] = linear_to_oetf_u8_fast(p3.b, oetf_f32);
                            }
                        }
                    } else {
                        for (px, dst) in src_px.iter().zip(dst_px.iter_mut()) {
                            let srgb = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
                                r: f16_f32[px[0] as usize],
                                g: f16_f32[px[1] as usize],
                                b: f16_f32[px[2] as usize],
                            });
                            dst[0] = linear_to_oetf_u8_fast(srgb[0], oetf_f32);
                            dst[1] = linear_to_oetf_u8_fast(srgb[1], oetf_f32);
                            dst[2] = linear_to_oetf_u8_fast(srgb[2], oetf_f32);
                        }
                    }
                }
            };

            if hu >= 256 {
                let threads = std::thread::available_parallelism()
                    .map(|n| n.get())
                    .unwrap_or(4)
                    .min(10)
                    .min(hu);
                let chunk_rows = hu.div_ceil(threads);
                let chunk_bytes = chunk_rows * row_rgb_bytes;
                let convert_ref = &convert_rows;
                std::thread::scope(|scope| {
                    for (idx, chunk) in rgb8.chunks_mut(chunk_bytes).enumerate() {
                        let y_start = idx * chunk_rows;
                        scope.spawn(move || convert_ref(y_start, chunk));
                    }
                });
            } else {
                convert_rows(0, &mut rgb8);
            }

            let mut jpeg_bytes = Vec::with_capacity(pixel_count / 2);
            let mut enc = JpegEncoder::new_with_quality(&mut jpeg_bytes, JPEG_EXPORT_QUALITY);
            enc.set_subsampling(ChromaSubsampling::Yuv444);
            if is_p3 {
                enc.set_icc_profile(Some(display_p3_icc_profile()));
            }
            enc.encode_rgb(&rgb8, width, height)
                .map_err(|e| EngineError::Io(format!("JPEG encode failed: {e}")))?;
            write_bytes_atomic(path, &jpeg_bytes)
        }
    }
}

#[cfg(test)]
mod tests {
    use std::io::Cursor;

    use engine_core::linear_p3_to_oklch;

    use super::*;

    fn linear_srgb_to_linear_p3(rgb: [f32; 3]) -> ColorP3 {
        let r = rgb[0] as f64;
        let g = rgb[1] as f64;
        let b = rgb[2] as f64;
        ColorP3 {
            r: (LINEAR_SRGB_TO_LINEAR_P3[0][0] * r
                + LINEAR_SRGB_TO_LINEAR_P3[0][1] * g
                + LINEAR_SRGB_TO_LINEAR_P3[0][2] * b) as f32,
            g: (LINEAR_SRGB_TO_LINEAR_P3[1][0] * r
                + LINEAR_SRGB_TO_LINEAR_P3[1][1] * g
                + LINEAR_SRGB_TO_LINEAR_P3[1][2] * b) as f32,
            b: (LINEAR_SRGB_TO_LINEAR_P3[2][0] * r
                + LINEAR_SRGB_TO_LINEAR_P3[2][1] * g
                + LINEAR_SRGB_TO_LINEAR_P3[2][2] * b) as f32,
        }
    }

    #[test]
    fn encode_png_rgba8_display_p3_embeds_exact_icc_and_decodes_losslessly() {
        let width = 8u32;
        let height = 4u32;
        let mut rgba = Vec::with_capacity((width * height * 4) as usize);
        for y in 0..height {
            for x in 0..width {
                rgba.extend_from_slice(&[(x * 32) as u8, (y * 64) as u8, 200, 255]);
            }
        }

        let png_bytes =
            encode_png_rgba8_display_p3(width, height, &rgba).expect("encode Display P3 PNG8");
        assert_eq!(&png_bytes[..8], &[137, 80, 78, 71, 13, 10, 26, 10]);

        let decoder = png::Decoder::new(Cursor::new(&png_bytes));
        let mut reader = decoder.read_info().expect("read png header");
        let icc = reader
            .info()
            .icc_profile
            .as_deref()
            .expect("Display P3 iCCP chunk must be present");
        assert_eq!(icc, display_p3_icc_profile().as_slice());
        assert_eq!(reader.info().color_type, png::ColorType::Rgba);
        assert_eq!(reader.info().bit_depth, png::BitDepth::Eight);

        let mut decoded = vec![0u8; reader.output_buffer_size().unwrap()];
        let out = reader.next_frame(&mut decoded).expect("decode pixels");
        assert_eq!(&decoded[..out.buffer_size()], rgba.as_slice());
    }

    #[test]
    fn oklch_srgb_gamut_mapping_preserves_in_gamut_and_hue_for_p3_primaries() {
        for v in [0.0f32, 0.18, 0.5, 1.0] {
            let mapped = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 { r: v, g: v, b: v });
            for ch in mapped {
                assert!(
                    (ch - v).abs() < 1e-5,
                    "neutral {v} drifted to {mapped:?} in sRGB"
                );
            }
        }

        let wide_gamut_p3 = [
            ColorP3 {
                r: 1.0,
                g: 0.0,
                b: 0.0,
            },
            ColorP3 {
                r: 0.0,
                g: 1.0,
                b: 0.0,
            },
            ColorP3 {
                r: 0.0,
                g: 0.85,
                b: 0.90,
            },
            ColorP3 {
                r: 0.96,
                g: 0.12,
                b: 0.72,
            },
        ];
        for p3 in wide_gamut_p3 {
            let direct = linear_p3_to_linear_srgb(p3);
            assert!(
                !in_unit_rgb(direct),
                "test fixture {p3:?} should be out-of-sRGB (direct={direct:?})"
            );

            let mapped_srgb = gamut_map_linear_p3_to_linear_srgb_oklch(p3);
            assert!(in_unit_rgb(mapped_srgb), "mapped={mapped_srgb:?}");

            let orig_lch = linear_p3_to_oklch(p3);
            let mapped_lch = linear_p3_to_oklch(linear_srgb_to_linear_p3(mapped_srgb));
            assert!(
                (mapped_lch.l - orig_lch.l).abs() < 1e-3,
                "lightness shifted for {p3:?}: orig={}, mapped={}",
                orig_lch.l,
                mapped_lch.l
            );
            let mut dh = (mapped_lch.h - orig_lch.h).abs();
            if dh > core::f32::consts::PI {
                dh = core::f32::consts::TAU - dh;
            }
            assert!(
                dh < 2e-3,
                "OKLCh hue shifted for {p3:?}: dh={dh} rad (orig={}, mapped={})",
                orig_lch.h,
                mapped_lch.h
            );
            assert!(
                mapped_lch.c > 0.0 && mapped_lch.c < orig_lch.c,
                "chroma should compress smoothly inside sRGB: orig={}, mapped={}",
                orig_lch.c,
                mapped_lch.c
            );
        }

        let safe = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
            r: f32::NAN,
            g: f32::INFINITY,
            b: -f32::INFINITY,
        });
        assert!(in_unit_rgb(safe));
    }

    #[test]
    fn adler32_combine_matches_single_pass_across_arbitrary_splits() {
        let data: Vec<u8> = (0..131_077usize)
            .map(|i| ((i * 37 + (i >> 5) * 13) & 0xFF) as u8)
            .collect();
        let expected = simd_adler32::adler32(&data.as_slice());

        for &split in &[0usize, 1, 17, 65520, 65521, 65522, 100_000, data.len()] {
            let a1 = simd_adler32::adler32(&&data[..split]);
            let a2 = simd_adler32::adler32(&&data[split..]);
            assert_eq!(
                adler32_combine(a1, a2, data.len() - split),
                expected,
                "mismatch at split={split}"
            );
        }
    }

    #[test]
    fn parallel_png_encoders_roundtrip_bit_exact_with_icc_and_srgb() {
        let width = 320u32;
        let height = 288u32;

        let mut rgba8 = Vec::with_capacity((width * height * 4) as usize);
        for y in 0..height {
            for x in 0..width {
                rgba8.extend_from_slice(&[
                    ((x * 3 + y) & 0xFF) as u8,
                    ((y * 5 + (x >> 1)) & 0xFF) as u8,
                    ((x ^ y) & 0xFF) as u8,
                    if (x + y) % 19 == 0 { 180 } else { 255 },
                ]);
            }
        }
        let png8_p3 =
            encode_png_rgba8_display_p3(width, height, &rgba8).expect("parallel PNG8 Display P3");
        {
            let mut reader = png::Decoder::new(Cursor::new(&png8_p3))
                .read_info()
                .expect("decode PNG8 P3 header");
            assert_eq!(
                reader.info().icc_profile.as_deref(),
                Some(display_p3_icc_profile().as_slice())
            );
            assert_eq!(reader.info().bit_depth, png::BitDepth::Eight);
            let mut decoded = vec![0u8; reader.output_buffer_size().unwrap()];
            let out = reader.next_frame(&mut decoded).expect("decode PNG8 P3");
            assert_eq!(&decoded[..out.buffer_size()], rgba8.as_slice());
        }

        let mut rgba16 = Vec::with_capacity((width * height * 8) as usize);
        for y in 0..height {
            for x in 0..width {
                let r = ((x * 203 + y * 17) & 0xFFFF) as u16;
                let g = ((y * 227 + x * 31) & 0xFFFF) as u16;
                let b = (((x ^ y) * 257) & 0xFFFF) as u16;
                let a = 0xFFFFu16;
                rgba16.extend_from_slice(&r.to_be_bytes());
                rgba16.extend_from_slice(&g.to_be_bytes());
                rgba16.extend_from_slice(&b.to_be_bytes());
                rgba16.extend_from_slice(&a.to_be_bytes());
            }
        }
        let png16_p3 = encode_png_rgba16_display_p3(width, height, &rgba16)
            .expect("parallel PNG16 Display P3");
        {
            let mut reader = png::Decoder::new(Cursor::new(&png16_p3))
                .read_info()
                .expect("decode PNG16 P3 header");
            assert_eq!(
                reader.info().icc_profile.as_deref(),
                Some(display_p3_icc_profile().as_slice())
            );
            assert_eq!(reader.info().bit_depth, png::BitDepth::Sixteen);
            let mut decoded = vec![0u8; reader.output_buffer_size().unwrap()];
            let out = reader.next_frame(&mut decoded).expect("decode PNG16 P3");
            assert_eq!(&decoded[..out.buffer_size()], rgba16.as_slice());
        }

        let png8_srgb = encode_png_rgba8_srgb(width, height, &rgba8).expect("parallel PNG8 sRGB");
        {
            let mut reader = png::Decoder::new(Cursor::new(&png8_srgb))
                .read_info()
                .expect("decode PNG8 sRGB header");
            assert_eq!(
                reader.info().srgb,
                Some(png::SrgbRenderingIntent::Perceptual)
            );
            let mut decoded = vec![0u8; reader.output_buffer_size().unwrap()];
            let out = reader.next_frame(&mut decoded).expect("decode PNG8 sRGB");
            assert_eq!(&decoded[..out.buffer_size()], rgba8.as_slice());
        }
    }
}
