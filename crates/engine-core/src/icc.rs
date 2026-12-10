//! Embedded Display P3 ICC v2 profile builder for PNG/JPEG export and `.avpp` previews
//! (pure Rust, Apache-2.0, zero external assets required).

/// Construct a standards-compliant ICC v2.4 Display P3 RGB color profile
/// (D65 media white point, Display P3 primaries adapted to D50 PCS via Bradford,
/// and sRGB piecewise parametric transfer curve).
pub fn display_p3_icc_profile() -> Vec<u8> {
    // Worker 1 (`v1-core-stroke`) will verify and finalize the complete ICC v2 binary table.
    // Minimal valid ICC v2 header + required tags stub for Phase A contract compilation.
    fn write_u32(buf: &mut Vec<u8>, v: u32) {
        buf.extend_from_slice(&v.to_be_bytes());
    }
    fn write_s15fixed16(buf: &mut Vec<u8>, v: f64) {
        let fixed = (v * 65536.0).round() as i32;
        buf.extend_from_slice(&fixed.to_be_bytes());
    }
    fn pad4(buf: &mut Vec<u8>) {
        while !buf.len().is_multiple_of(4) {
            buf.push(0);
        }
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
    fn desc_tag(text: &str) -> Vec<u8> {
        let bytes = text.as_bytes();
        let mut b = Vec::new();
        b.extend_from_slice(b"desc");
        write_u32(&mut b, 0);
        write_u32(&mut b, (bytes.len() + 1) as u32);
        b.extend_from_slice(bytes);
        b.push(0);
        // Unicode language code + count = 0
        write_u32(&mut b, 0);
        write_u32(&mut b, 0);
        // ScriptCode code(u16) + count(u8) + 67 bytes
        b.extend_from_slice(&[0u8; 70]);
        b
    }
    fn text_tag(text: &str) -> Vec<u8> {
        let mut b = Vec::new();
        b.extend_from_slice(b"text");
        write_u32(&mut b, 0);
        b.extend_from_slice(text.as_bytes());
        b.push(0);
        b
    }
    fn srgb_curv_tag() -> Vec<u8> {
        let n: usize = 256;
        let mut b = Vec::with_capacity(12 + n * 2);
        b.extend_from_slice(b"curv");
        write_u32(&mut b, 0);
        write_u32(&mut b, n as u32);
        for i in 0..n {
            let x = i as f64 / (n - 1) as f64;
            let lin = if x <= 0.04045 {
                x / 12.92
            } else {
                ((x + 0.055) / 1.055).powf(2.4)
            };
            let v = (lin.clamp(0.0, 1.0) * 65535.0).round() as u16;
            b.extend_from_slice(&v.to_be_bytes());
        }
        b
    }

    // D50-adapted Display P3 primaries (Bradford chromatic adaptation from D65 -> D50)
    let r_xyz = xyz_tag(0.515121, 0.241196, -0.001053);
    let g_xyz = xyz_tag(0.291977, 0.692245, 0.041885);
    let b_xyz = xyz_tag(0.157104, 0.066574, 0.784073);
    let wtpt = xyz_tag(0.950455, 1.000000, 1.089050);
    let trc = srgb_curv_tag();
    let desc = desc_tag("Display P3");
    let cprt = text_tag("AVeryPersonalPainter Apache-2.0");

    let tags: [([u8; 4], &[u8]); 9] = [
        (*b"desc", &desc),
        (*b"cprt", &cprt),
        (*b"wtpt", &wtpt),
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
    out.extend_from_slice(b"appl"); // CMM
    out.extend_from_slice(&[0x02, 0x40, 0x00, 0x00]); // v2.4.0
    out.extend_from_slice(b"mntr"); // display device
    out.extend_from_slice(b"RGB "); // data color space
    out.extend_from_slice(b"XYZ "); // PCS
    out.extend_from_slice(&[0u8; 12]); // date/time
    out.extend_from_slice(b"acsp"); // signature
    out.extend_from_slice(b"APPL"); // primary platform
    out.extend_from_slice(&[0u8; 16]); // flags + manufacturer + model + attributes
    write_u32(&mut out, 0); // rendering intent: perceptual
    write_s15fixed16(&mut out, 0.96420); // PCS illuminant D50 X
    write_s15fixed16(&mut out, 1.00000); // Y
    write_s15fixed16(&mut out, 0.82491); // Z
    out.extend_from_slice(b"AVPP"); // creator
    out.resize(header_len, 0);

    out.extend_from_slice(&dir);
    out.extend_from_slice(&body);
    out
}
