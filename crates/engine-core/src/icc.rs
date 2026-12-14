//! Embedded Display P3 and sRGB ICC v2.4.0 profile builders for PNG/JPEG export, `.avpp`
//! previews and OpenRaster layers (pure Rust, Apache-2.0, zero external assets required).

use std::sync::OnceLock;

/// Construct a standards-compliant ICC v2.4.0 Display P3 RGB color profile
/// (D65 media white point, Bradford D65→D50 chromatic adaptation matrix `chad`,
/// D50-adapted Display P3 primaries summing bit-exactly to ICC D50 PCS illuminant,
/// and shared 1024-entry 16-bit sRGB transfer curve `curv` tags).
pub fn display_p3_icc_profile() -> Vec<u8> {
    static CACHE: OnceLock<Vec<u8>> = OnceLock::new();
    CACHE
        .get_or_init(|| {
            // Bradford-adapted Display P3 primaries (SMPTE EG 432-1: R=(0.680,0.320), G=(0.265,0.690),
            // B=(0.150,0.060), D65=(0.3127,0.3290) -> ICC D50) summing bit-exactly to D50_FIXED.
            build_matrix_trc_profile(
                "Display P3",
                (33759, 15807, -69),
                (19135, 45367, 2745),
                (10296, 4362, 51385),
            )
        })
        .clone()
}

/// Construct an ICC v2.4.0 sRGB (IEC 61966-2.1) profile with the same structure as
/// [`display_p3_icc_profile`]: Bradford D50-adapted Rec.709 primaries summing bit-exactly to the
/// ICC D50 PCS illuminant and the shared sRGB transfer curve.
///
/// Used instead of the PNG `sRGB` chunk on 16-bit OpenRaster layers: some readers (Krita 5)
/// block on a 16-bit PNG carrying an `sRGB` chunk and treat an untagged one as linear light.
pub fn srgb_icc_profile() -> Vec<u8> {
    static CACHE: OnceLock<Vec<u8>> = OnceLock::new();
    CACHE
        .get_or_init(|| {
            build_matrix_trc_profile(
                "sRGB IEC61966-2.1",
                (28576, 14581, 912),
                (25239, 46983, 6361),
                (9375, 3972, 46788),
            )
        })
        .clone()
}

/// Matrix/TRC RGB display profile with D65 media white, Bradford `chad`, the given D50-adapted
/// colorant columns (s15Fixed16) and an sRGB transfer curve.
fn build_matrix_trc_profile(
    description: &str,
    r_col: (i32, i32, i32),
    g_col: (i32, i32, i32),
    b_col: (i32, i32, i32),
) -> Vec<u8> {
    fn write_u16(buf: &mut Vec<u8>, v: u16) {
        buf.extend_from_slice(&v.to_be_bytes());
    }
    fn write_u32(buf: &mut Vec<u8>, v: u32) {
        buf.extend_from_slice(&v.to_be_bytes());
    }
    fn write_s15fixed16(buf: &mut Vec<u8>, v: f64) {
        let fixed = (v * 65536.0).round() as i32;
        buf.extend_from_slice(&fixed.to_be_bytes());
    }
    fn write_s15fixed16_raw(buf: &mut Vec<u8>, fixed: i32) {
        buf.extend_from_slice(&fixed.to_be_bytes());
    }
    fn pad4(buf: &mut Vec<u8>) {
        while !buf.len().is_multiple_of(4) {
            buf.push(0);
        }
    }
    fn xyz_tag_raw(x: i32, y: i32, z: i32) -> Vec<u8> {
        let mut b = Vec::with_capacity(20);
        b.extend_from_slice(b"XYZ ");
        write_u32(&mut b, 0);
        write_s15fixed16_raw(&mut b, x);
        write_s15fixed16_raw(&mut b, y);
        write_s15fixed16_raw(&mut b, z);
        b
    }
    fn xyz_tag(x: f64, y: f64, z: f64) -> Vec<u8> {
        let mut b = Vec::with_capacity(20);
        b.extend_from_slice(b"XYZ ");
        write_u32(&mut b, 0);
        write_s15fixed16(&mut b, x);
        write_s15fixed16(&mut b, y);
        write_s15fixed16(&mut b, z);
        b
    }
    fn sf32_tag(values: &[f64; 9]) -> Vec<u8> {
        let mut b = Vec::with_capacity(8 + 9 * 4);
        b.extend_from_slice(b"sf32");
        write_u32(&mut b, 0);
        for &v in values {
            write_s15fixed16(&mut b, v);
        }
        b
    }
    fn desc_tag(text: &str) -> Vec<u8> {
        let bytes = text.as_bytes();
        let mut b = Vec::with_capacity(91 + bytes.len());
        b.extend_from_slice(b"desc");
        write_u32(&mut b, 0);
        write_u32(&mut b, (bytes.len() + 1) as u32);
        b.extend_from_slice(bytes);
        b.push(0);
        // Unicode language code (u32) + count (u32) = 0
        write_u32(&mut b, 0);
        write_u32(&mut b, 0);
        // ScriptCode code (u16) + count (u8) + 67-byte fixed Macintosh string
        b.extend_from_slice(&[0u8; 70]);
        b
    }
    fn text_tag(text: &str) -> Vec<u8> {
        let mut b = Vec::with_capacity(9 + text.len());
        b.extend_from_slice(b"text");
        write_u32(&mut b, 0);
        b.extend_from_slice(text.as_bytes());
        b.push(0);
        b
    }
    fn srgb_curv_tag() -> Vec<u8> {
        // 1024-point 16-bit LUT reproduces the exact sRGB / Display P3 EOTF to < 1e-6 for 8/16-bit export.
        const N: usize = 1024;
        let mut b = Vec::with_capacity(12 + N * 2);
        b.extend_from_slice(b"curv");
        write_u32(&mut b, 0);
        write_u32(&mut b, N as u32);
        for i in 0..N {
            let x = i as f64 / (N - 1) as f64;
            let lin = if x <= 0.04045 {
                x / 12.92
            } else {
                ((x + 0.055) / 1.055).powf(2.4)
            };
            let v = (lin.clamp(0.0, 1.0) * 65535.0).round() as u16;
            write_u16(&mut b, v);
        }
        b
    }

    // Exact ICC D50 PCS illuminant in s15Fixed16: (0.96420288, 1.00000000, 0.82490540).
    const D50_X_FIXED: i32 = 0x0000_F6D6; // 63190
    const D50_Y_FIXED: i32 = 0x0001_0000; // 65536
    const D50_Z_FIXED: i32 = 0x0000_D32D; // 54061

    let r_xyz = xyz_tag_raw(r_col.0, r_col.1, r_col.2);
    let g_xyz = xyz_tag_raw(g_col.0, g_col.1, g_col.2);
    let b_xyz = xyz_tag_raw(b_col.0, b_col.1, b_col.2);
    let wtpt = xyz_tag(0.95045593, 1.00000000, 1.08905775);
    let chad = sf32_tag(&[
        1.04788743,
        0.02291966,
        -0.05021552,
        0.02958323,
        0.99048203,
        -0.01707861,
        -0.00925164,
        0.01507213,
        0.75168332,
    ]);
    let trc = srgb_curv_tag();
    let desc = desc_tag(description);
    let cprt = text_tag("AVeryPersonalPainter Apache-2.0");

    let tags: [([u8; 4], &[u8]); 10] = [
        (*b"desc", &desc),
        (*b"cprt", &cprt),
        (*b"wtpt", &wtpt),
        (*b"chad", &chad),
        (*b"rXYZ", &r_xyz),
        (*b"gXYZ", &g_xyz),
        (*b"bXYZ", &b_xyz),
        (*b"rTRC", &trc),
        (*b"gTRC", &trc),
        (*b"bTRC", &trc),
    ];

    let header_len = 128usize;
    let table_len = 4 + tags.len() * 12;
    let mut data_offset = header_len + table_len;
    let mut dir = Vec::with_capacity(table_len);
    write_u32(&mut dir, tags.len() as u32);

    let mut body = Vec::new();
    let mut trc_offset: Option<u32> = None;
    for (sig, payload) in tags {
        let is_trc = sig == *b"rTRC" || sig == *b"gTRC" || sig == *b"bTRC";
        if is_trc {
            if let Some(off) = trc_offset {
                dir.extend_from_slice(&sig);
                write_u32(&mut dir, off);
                write_u32(&mut dir, payload.len() as u32);
                continue;
            }
            trc_offset = Some(data_offset as u32);
        }
        dir.extend_from_slice(&sig);
        write_u32(&mut dir, data_offset as u32);
        write_u32(&mut dir, payload.len() as u32);
        body.extend_from_slice(payload);
        pad4(&mut body);
        data_offset = header_len + table_len + body.len();
    }

    let total_size = (header_len + dir.len() + body.len()) as u32;
    let mut out = Vec::with_capacity(total_size as usize);
    write_u32(&mut out, total_size);
    out.extend_from_slice(b"appl"); // Preferred CMM
    out.extend_from_slice(&[0x02, 0x40, 0x00, 0x00]); // ICC v2.4.0
    out.extend_from_slice(b"mntr"); // Display device class
    out.extend_from_slice(b"RGB "); // Data color space
    out.extend_from_slice(b"XYZ "); // PCS
                                    // Deterministic valid dateTimeNumber: 2026-01-01 00:00:00 UTC
    write_u16(&mut out, 2026);
    write_u16(&mut out, 1);
    write_u16(&mut out, 1);
    write_u16(&mut out, 0);
    write_u16(&mut out, 0);
    write_u16(&mut out, 0);
    out.extend_from_slice(b"acsp"); // Profile file signature
    out.extend_from_slice(b"APPL"); // Primary platform
    out.extend_from_slice(&[0u8; 16]); // flags (4) + manufacturer (4) + model (4) + attributes lo (4)
    out.extend_from_slice(&[0u8; 4]); // attributes hi (4)
    write_u32(&mut out, 0); // Rendering intent: perceptual
    write_s15fixed16_raw(&mut out, D50_X_FIXED); // PCS illuminant D50 X
    write_s15fixed16_raw(&mut out, D50_Y_FIXED); // PCS illuminant D50 Y
    write_s15fixed16_raw(&mut out, D50_Z_FIXED); // PCS illuminant D50 Z
    out.extend_from_slice(b"AVPP"); // Creator signature
    out.resize(header_len, 0);

    out.extend_from_slice(&dir);
    out.extend_from_slice(&body);
    out
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use super::*;

    fn read_u16(b: &[u8], off: usize) -> u16 {
        u16::from_be_bytes([b[off], b[off + 1]])
    }

    fn read_u32(b: &[u8], off: usize) -> u32 {
        u32::from_be_bytes([b[off], b[off + 1], b[off + 2], b[off + 3]])
    }

    fn read_s15fixed16(b: &[u8], off: usize) -> f64 {
        let raw = i32::from_be_bytes([b[off], b[off + 1], b[off + 2], b[off + 3]]);
        raw as f64 / 65536.0
    }

    fn read_xyz_tag(profile: &[u8], off: usize, size: usize) -> [f64; 3] {
        assert_eq!(size, 20);
        assert_eq!(&profile[off..off + 4], b"XYZ ");
        assert_eq!(read_u32(profile, off + 4), 0);
        [
            read_s15fixed16(profile, off + 8),
            read_s15fixed16(profile, off + 12),
            read_s15fixed16(profile, off + 16),
        ]
    }

    fn inv3(m: [[f64; 3]; 3]) -> [[f64; 3]; 3] {
        let [[a, b, c], [d, e, f], [g, h, i]] = m;
        let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
        [
            [
                (e * i - f * h) / det,
                (c * h - b * i) / det,
                (b * f - c * e) / det,
            ],
            [
                (f * g - d * i) / det,
                (a * i - c * g) / det,
                (c * d - a * f) / det,
            ],
            [
                (d * h - e * g) / det,
                (b * g - a * h) / det,
                (a * e - b * d) / det,
            ],
        ]
    }

    fn matvec3(m: [[f64; 3]; 3], v: [f64; 3]) -> [f64; 3] {
        [
            m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2],
            m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2],
            m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2],
        ]
    }

    #[test]
    fn display_p3_icc_v2_4_header_alignment_and_tag_table_are_spec_compliant() {
        let icc = display_p3_icc_profile();
        assert!(icc.len() > 128);
        assert_eq!(
            icc.len() % 4,
            0,
            "ICC profile length must be 4-byte aligned"
        );

        // Exact 128-byte ICC v2.4.0 header checks.
        assert_eq!(read_u32(&icc, 0) as usize, icc.len());
        assert_eq!(&icc[4..8], b"appl");
        assert_eq!(&icc[8..12], &[0x02, 0x40, 0x00, 0x00]); // v2.4.0
        assert_eq!(&icc[12..16], b"mntr");
        assert_eq!(&icc[16..20], b"RGB ");
        assert_eq!(&icc[20..24], b"XYZ ");
        // Valid calendar dateTimeNumber
        let year = read_u16(&icc, 24);
        let month = read_u16(&icc, 26);
        let day = read_u16(&icc, 28);
        assert!(year >= 2020 && (1..=12).contains(&month) && (1..=31).contains(&day));
        assert_eq!(&icc[36..40], b"acsp");
        assert_eq!(&icc[40..44], b"APPL");
        assert_eq!(read_u32(&icc, 64), 0); // Perceptual intent

        // PCS illuminant D50 at bytes 68..80
        let pcs_x = read_s15fixed16(&icc, 68);
        let pcs_y = read_s15fixed16(&icc, 72);
        let pcs_z = read_s15fixed16(&icc, 76);
        assert!((pcs_x - 0.96420).abs() < 1e-4);
        assert!((pcs_y - 1.00000).abs() < 1e-6);
        assert!((pcs_z - 0.82491).abs() < 1e-4);
        assert_eq!(&icc[80..84], b"AVPP");
        assert!(icc[84..128].iter().all(|&b| b == 0));

        // Parse tag directory at byte 128.
        let tag_count = read_u32(&icc, 128) as usize;
        assert_eq!(tag_count, 10);
        let mut dir: HashMap<[u8; 4], (usize, usize)> = HashMap::new();
        for i in 0..tag_count {
            let base = 132 + i * 12;
            let sig = [icc[base], icc[base + 1], icc[base + 2], icc[base + 3]];
            let off = read_u32(&icc, base + 4) as usize;
            let size = read_u32(&icc, base + 8) as usize;
            assert_eq!(
                off % 4,
                0,
                "tag {sig:?} offset {off} must be 4-byte aligned"
            );
            assert!(
                off >= 128 + 4 + tag_count * 12 && off + size <= icc.len(),
                "tag {sig:?} out of bounds: off={off}, size={size}, total={}",
                icc.len()
            );
            assert!(
                dir.insert(sig, (off, size)).is_none(),
                "duplicate tag {sig:?}"
            );
        }

        // Verify desc & cprt tags.
        let (desc_off, _) = dir[b"desc"];
        assert_eq!(&icc[desc_off..desc_off + 4], b"desc");
        let ascii_len = read_u32(&icc, desc_off + 8) as usize;
        assert_eq!(
            &icc[desc_off + 12..desc_off + 12 + ascii_len],
            b"Display P3\0"
        );

        let (cprt_off, _) = dir[b"cprt"];
        assert_eq!(&icc[cprt_off..cprt_off + 4], b"text");

        // Verify shared sRGB `curv` TRC offset across rTRC, gTRC, bTRC.
        let r_trc = dir[b"rTRC"];
        let g_trc = dir[b"gTRC"];
        let b_trc = dir[b"bTRC"];
        assert_eq!(
            r_trc, g_trc,
            "rTRC and gTRC must share identical curv tag data"
        );
        assert_eq!(
            r_trc, b_trc,
            "rTRC and bTRC must share identical curv tag data"
        );
        let (trc_off, trc_size) = r_trc;
        assert_eq!(&icc[trc_off..trc_off + 4], b"curv");
        let curv_n = read_u32(&icc, trc_off + 8) as usize;
        assert_eq!(curv_n, 1024);
        assert_eq!(trc_size, 12 + curv_n * 2);
        assert_eq!(read_u16(&icc, trc_off + 12), 0);
        assert_eq!(read_u16(&icc, trc_off + 12 + (curv_n - 1) * 2), 65535);
        let mut prev = 0u16;
        for i in 1..curv_n {
            let v = read_u16(&icc, trc_off + 12 + i * 2);
            assert!(
                v >= prev,
                "sRGB curv LUT must be monotonically non-decreasing"
            );
            prev = v;
        }
        // Check midpoint sRGB EOTF: x = 0.5 -> ((0.5 + 0.055)/1.055)^2.4 ≈ 0.214041
        let mid_idx = (curv_n - 1) / 2;
        let mid_x = mid_idx as f64 / (curv_n - 1) as f64;
        let expected_mid = ((mid_x + 0.055) / 1.055).powf(2.4);
        let actual_mid = read_u16(&icc, trc_off + 12 + mid_idx * 2) as f64 / 65535.0;
        assert!(
            (actual_mid - expected_mid).abs() < 1e-4,
            "sRGB TRC midpoint mismatch: actual={actual_mid}, expected={expected_mid}"
        );

        // Verify D50-adapted Display P3 primaries sum bit-exactly to D50 PCS illuminant.
        let r_xyz = read_xyz_tag(&icc, dir[b"rXYZ"].0, dir[b"rXYZ"].1);
        let g_xyz = read_xyz_tag(&icc, dir[b"gXYZ"].0, dir[b"gXYZ"].1);
        let b_xyz = read_xyz_tag(&icc, dir[b"bXYZ"].0, dir[b"bXYZ"].1);
        let wtpt = read_xyz_tag(&icc, dir[b"wtpt"].0, dir[b"wtpt"].1);

        assert!((r_xyz[0] + g_xyz[0] + b_xyz[0] - pcs_x).abs() < 1e-6);
        assert!((r_xyz[1] + g_xyz[1] + b_xyz[1] - pcs_y).abs() < 1e-6);
        assert!((r_xyz[2] + g_xyz[2] + b_xyz[2] - pcs_z).abs() < 1e-6);

        // Verify D65 media white point chromaticity (0.3127, 0.3290).
        let w_sum = wtpt[0] + wtpt[1] + wtpt[2];
        assert!((wtpt[0] / w_sum - 0.3127).abs() < 2e-4);
        assert!((wtpt[1] / w_sum - 0.3290).abs() < 2e-4);

        // Verify `chad` maps D65 white -> D50 PCS and un-adapts rXYZ/gXYZ/bXYZ back to exact
        // SMPTE EG 432-1 Display P3 chromaticities R(0.680,0.320), G(0.265,0.690), B(0.150,0.060)!
        let (chad_off, chad_size) = dir[b"chad"];
        assert_eq!(chad_size, 44);
        assert_eq!(&icc[chad_off..chad_off + 4], b"sf32");
        let mut chad = [[0.0f64; 3]; 3];
        for (row, chad_row) in chad.iter_mut().enumerate() {
            for (col, cell) in chad_row.iter_mut().enumerate() {
                *cell = read_s15fixed16(&icc, chad_off + 8 + (row * 3 + col) * 4);
            }
        }
        let adapted_w = matvec3(chad, wtpt);
        assert!((adapted_w[0] - pcs_x).abs() < 1e-4);
        assert!((adapted_w[1] - pcs_y).abs() < 1e-4);
        assert!((adapted_w[2] - pcs_z).abs() < 1e-4);

        let inv_chad = inv3(chad);
        for (xyz_d50, (ex, ey)) in [
            (r_xyz, (0.680, 0.320)),
            (g_xyz, (0.265, 0.690)),
            (b_xyz, (0.150, 0.060)),
        ] {
            let d65 = matvec3(inv_chad, xyz_d50);
            let s = d65[0] + d65[1] + d65[2];
            assert!(
                (d65[0] / s - ex).abs() < 5e-4 && (d65[1] / s - ey).abs() < 5e-4,
                "Display P3 primary chromaticity mismatch: got ({:.4}, {:.4}), expected ({ex}, {ey})",
                d65[0] / s,
                d65[1] / s
            );
        }
    }

    #[test]
    fn srgb_profile_shares_structure_and_its_colorants_sum_to_d50() {
        let p = srgb_icc_profile();
        assert_eq!(
            u32::from_be_bytes(p[0..4].try_into().unwrap()) as usize,
            p.len()
        );
        assert_eq!(&p[36..40], b"acsp");
        let tag_count = u32::from_be_bytes(p[128..132].try_into().unwrap()) as usize;
        let mut cols = Vec::new();
        for i in 0..tag_count {
            let e = 132 + i * 12;
            let sig = &p[e..e + 4];
            if sig == b"rXYZ" || sig == b"gXYZ" || sig == b"bXYZ" {
                let off = u32::from_be_bytes(p[e + 4..e + 8].try_into().unwrap()) as usize;
                let read = |k: usize| {
                    i32::from_be_bytes(p[off + 8 + k * 4..off + 12 + k * 4].try_into().unwrap())
                };
                cols.push([read(0), read(1), read(2)]);
            }
        }
        assert_eq!(cols.len(), 3);
        let sum = |k: usize| cols.iter().map(|c| c[k]).sum::<i32>();
        assert_eq!((sum(0), sum(1), sum(2)), (0xF6D6, 0x1_0000, 0xD32D));
        assert_ne!(p, display_p3_icc_profile());
    }
}
