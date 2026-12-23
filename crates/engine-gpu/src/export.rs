//! Display P3 / sRGB image export: parallel multi-strip RFC-1950/1951/2083 lossless PNG
//! (8-bit and 16-bit with embedded Display P3 ICC profile or perceptual sRGB chunk),
//! perceptual OKLCh Display P3 -> sRGB gamut mapping, and high-quality YUV 4:4:4 JPEG export.

use std::borrow::Cow;
use std::io::{BufWriter, Write};
use std::path::Path;
use std::sync::OnceLock;

use engine_core::{
    display_p3_icc_profile, gamut_map_linear_p3_oklch, linear_p3_to_oklab, srgb_icc_profile,
    ColorP3, ExportFormat,
};
use flate2::{Compress, Compression, FlushCompress, Status};
use half::f16;
use jpeg_rusturbo::{ChromaSubsampling, JpegEncoder};

use crate::document::{checked_rgba_len, write_atomic_with, write_bytes_atomic};
use crate::fast_deflate::{adler32_combine, FastStripDeflater};
use crate::EngineError;

const JPEG_EXPORT_QUALITY: u8 = 95;
pub(crate) const PNG_SIGNATURE: [u8; 8] = [137, 80, 78, 71, 13, 10, 26, 10];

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
    /// Embedded sRGB ICC profile (`iCCP`) instead of the `sRGB` chunk (OpenRaster layers, ADR-0008).
    SrgbIcc,
}

struct ParallelIdatStrip {
    payload: Vec<u8>,
    crc: crc32fast::Hasher,
    adler: u32,
    raw_len: usize,
}

/// Apply PNG Filter Type 1 (`Sub`) into `out` (`out.len() == raw.len() + 1`),
/// using 16-byte AArch64 NEON vector subtraction on the main body.
#[inline]
fn apply_png_sub_filter(raw: &[u8], out: &mut [u8], bpp: usize) {
    debug_assert_eq!(out.len(), raw.len() + 1);
    out[0] = 1; // PNG Filter::Sub
    let dst = &mut out[1..];
    let n = raw.len();
    let head = bpp.min(n);
    dst[..head].copy_from_slice(&raw[..head]);
    let mut i = head;
    #[cfg(target_arch = "aarch64")]
    {
        // SAFETY: NEON is mandatory on all AArch64 targets; loop bounds guarantee `[i..i+16]`
        // and `[i-bpp..i-bpp+16]` are in-bounds inside `raw` and `dst`.
        unsafe {
            use core::arch::aarch64::{vld1q_u8, vst1q_u8, vsubq_u8};
            let raw_ptr = raw.as_ptr();
            let dst_ptr = dst.as_mut_ptr();
            while i + 16 <= n {
                let cur = vld1q_u8(raw_ptr.add(i));
                let prev = vld1q_u8(raw_ptr.add(i - bpp));
                vst1q_u8(dst_ptr.add(i), vsubq_u8(cur, prev));
                i += 16;
            }
        }
    }
    for ((d, &cur), &prev) in dst[i..]
        .iter_mut()
        .zip(&raw[i..])
        .zip(&raw[i - head..n - head])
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
    if matches!(flush, FlushCompress::Sync) {
        // Drain any remaining input and any already-buffered output (`flush_remaining > 0` in
        // miniz_oxide) before requesting `Sync`. Otherwise `compress_vec(&[], out, Sync)` only
        // copies `flush_remaining` and returns `Status::Ok` without flushing lookahead or
        // emitting the byte-aligned `00 00 FF FF` sync block.
        if !input.is_empty() {
            deflate_push(deflater, input, out, FlushCompress::None)?;
            input = &[];
        }
        loop {
            if out.capacity() - out.len() < 4096 {
                out.reserve(out.len().max(16 * 1024));
            }
            let status = deflater
                .compress_vec(&[], out, FlushCompress::None)
                .map_err(|e| EngineError::Io(format!("parallel PNG deflate error: {e}")))?;
            if status == Status::BufError || out.len() < out.capacity() {
                break;
            }
            out.reserve(16 * 1024);
        }
    }

    loop {
        // Reserve > miniz_oxide's `OUT_BUF_SIZE` (85196) on `Sync` so `flush_block` writes
        // directly to `out` without hitting `local_buf` overflow, and >= 4096 otherwise.
        let min_spare = if matches!(flush, FlushCompress::Sync) {
            128 * 1024
        } else {
            4096
        };
        if out.capacity() - out.len() < min_spare {
            out.reserve(out.len().max(min_spare));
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
                if input.is_empty() && (status == Status::BufError || out.len() < out.capacity()) {
                    return Ok(());
                }
                if out.len() == out.capacity() || (consumed == 0 && produced == 0) {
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
                if out.len() == out.capacity() || (consumed == 0 && produced == 0) {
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

fn srgb_iccp_chunk_data() -> &'static [u8] {
    static ICCP: OnceLock<Vec<u8>> = OnceLock::new();
    ICCP.get_or_init(|| {
        let icc = srgb_icc_profile();
        let mut out = Vec::with_capacity(icc.len() + 32);
        out.extend_from_slice(b"sRGB\0");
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
    let hu = height as usize;
    let threads = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4)
        .min(10)
        .min(hu.max(1));
    let strip_count = if hu >= 256 { threads } else { 1 };
    encode_png_parallel_strips_with_count(width, height, bit_depth, strip_count, fill_row)
}

fn encode_png_parallel_strips_with_count<F>(
    width: u32,
    height: u32,
    bit_depth: u8,
    strip_count: usize,
    fill_row: F,
) -> Result<Vec<ParallelIdatStrip>, EngineError>
where
    F: Fn(usize, &mut [u8]) + Sync,
{
    encode_png_parallel_strips_sparse(width, height, bit_depth, strip_count, |_y| true, fill_row)
}

/// Parallel multi-strip RFC-1950/1951/2083 lossless RGBA PNG encoder backed by `FastStripDeflater`.
/// Rows where `row_is_dirty(y)` returns `false` are emitted in O(1) as bulk `Filter::None` zero
/// runs without touching any pixel buffer or calling `fill_row`.
fn encode_png_parallel_strips_sparse<P, F>(
    width: u32,
    height: u32,
    bit_depth: u8,
    strip_count: usize,
    row_is_dirty: P,
    fill_row: F,
) -> Result<Vec<ParallelIdatStrip>, EngineError>
where
    P: Fn(usize) -> bool + Sync,
    F: Fn(usize, &mut [u8]) + Sync,
{
    let bpp = if bit_depth == 16 { 8usize } else { 4usize };
    let row_bytes = (width as usize) * bpp;
    let filtered_row_len = row_bytes + 1;
    let hu = height as usize;
    let strip_count = strip_count.max(1).min(hu.max(1));
    let rows_per_strip = hu.div_ceil(strip_count);
    let dirty_ref = &row_is_dirty;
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
                    let mut raw_row = Vec::new();
                    let mut filtered_row = Vec::new();
                    let cap_hint = if bit_depth == 16 {
                        (rows_here * filtered_row_len) / 2 + 256
                    } else {
                        (rows_here * filtered_row_len) / 3 + 256
                    };
                    let mut deflater =
                        FastStripDeflater::new(bit_depth, is_first, is_last, cap_hint);

                    let mut y = y_start;
                    while y < y_end {
                        if !dirty_ref(y) {
                            let z0 = y;
                            y += 1;
                            while y < y_end && !dirty_ref(y) {
                                y += 1;
                            }
                            deflater.write_zero_rows(y - z0, filtered_row_len);
                            continue;
                        }
                        if raw_row.is_empty() {
                            raw_row.resize(row_bytes, 0);
                            filtered_row.resize(filtered_row_len, 0);
                        }
                        fill_ref(y, &mut raw_row);
                        apply_png_sub_filter(&raw_row, &mut filtered_row, bpp);
                        deflater.write_filtered_row(&filtered_row);
                        y += 1;
                    }

                    let (payload, adler, raw_len) = deflater.finish();
                    let mut crc = crc32fast::Hasher::new();
                    crc.update(b"IDAT");
                    crc.update(&payload);

                    Ok(ParallelIdatStrip {
                        payload,
                        crc,
                        adler,
                        raw_len,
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

    let Some(first) = strips.first() else {
        return Err(EngineError::Io(
            "parallel PNG produced zero strips".to_string(),
        ));
    };

    let mut combined_adler = first.adler;
    for s in &strips[1..] {
        combined_adler = adler32_combine(combined_adler, s.adler, s.raw_len);
    }
    let adler_be = combined_adler.to_be_bytes();
    let Some(last) = strips.last_mut() else {
        return Err(EngineError::Io(
            "parallel PNG produced zero strips".to_string(),
        ));
    };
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
        PngColorProfile::SrgbIcc => {
            write_png_chunk(writer, b"iCCP", srgb_iccp_chunk_data())?;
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

/// Stream-encode an sRGB RGBA8 buffer directly into `writer` using a caller-chosen strip count
/// (allows pipelined time-lapse workers to run concurrently without oversubscribing CPU cores).
pub(crate) fn encode_png_rgba8_srgb_to_writer_with_strips<W: Write>(
    writer: &mut W,
    width: u32,
    height: u32,
    rgba8_srgb: &[u8],
    strip_count: usize,
) -> Result<(), EngineError> {
    let expected = checked_rgba_len(width, height, 4)?;
    if rgba8_srgb.len() != expected {
        return Err(EngineError::Io(format!(
            "sRGB RGBA8 buffer size mismatch: expected {expected} bytes for {width}x{height}, got {}",
            rgba8_srgb.len()
        )));
    }
    if height >= 256 {
        let row_bytes = (width as usize) * 4;
        let strips =
            encode_png_parallel_strips_with_count(width, height, 8, strip_count, |y, dst| {
                dst.copy_from_slice(&rgba8_srgb[y * row_bytes..(y + 1) * row_bytes]);
            })?;
        return write_png_from_strips(
            writer,
            width,
            height,
            8,
            PngColorProfile::SrgbPerceptual,
            &strips,
        );
    }
    let bytes = encode_png_rgba8_srgb(width, height, rgba8_srgb)?;
    writer
        .write_all(&bytes)
        .map_err(|e| EngineError::Io(format!("PNG8 sRGB write failed: {e}")))
}

/// Stream-encode an sRGB RGBA8 buffer directly into `writer` (used by time-lapse export to avoid
/// allocating an intermediate full-frame PNG `Vec<u8>`).
#[allow(dead_code)]
pub(crate) fn encode_png_rgba8_srgb_to_writer<W: Write>(
    writer: &mut W,
    width: u32,
    height: u32,
    rgba8_srgb: &[u8],
) -> Result<(), EngineError> {
    let expected = checked_rgba_len(width, height, 4)?;
    if rgba8_srgb.len() != expected {
        return Err(EngineError::Io(format!(
            "sRGB RGBA8 buffer size mismatch: expected {expected} bytes for {width}x{height}, got {}",
            rgba8_srgb.len()
        )));
    }
    if height >= 256 {
        let row_bytes = (width as usize) * 4;
        let strips = encode_png_parallel_strips(width, height, 8, |y, dst| {
            dst.copy_from_slice(&rgba8_srgb[y * row_bytes..(y + 1) * row_bytes]);
        })?;
        return write_png_from_strips(
            writer,
            width,
            height,
            8,
            PngColorProfile::SrgbPerceptual,
            &strips,
        );
    }
    let bytes = encode_png_rgba8_srgb(width, height, rgba8_srgb)?;
    writer
        .write_all(&bytes)
        .map_err(|e| EngineError::Io(format!("PNG8 sRGB write failed: {e}")))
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
pub(crate) fn oetf_u8_lut() -> &'static [u8; 65536] {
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
pub(crate) fn f16_to_f32_lut() -> &'static [f32; 65536] {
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

/// 16,385-entry L1D-cache-resident (`64 KiB`) linear-interpolated sRGB/Display-P3 16-bit OETF
/// table (`< 0.08` u16 LSB max error vs `f64::powf(1/2.4)` across `[0, 1]`).
fn oetf_u16_f32_lut() -> &'static [f32; 16385] {
    static LUT: OnceLock<Box<[f32; 16385]>> = OnceLock::new();
    LUT.get_or_init(|| {
        let mut table = Box::new([0.0f32; 16385]);
        for (i, slot) in table.iter_mut().enumerate() {
            let x = (i as f64) / 16384.0;
            *slot = (srgb_oetf_f64(x) * 65535.0) as f32;
        }
        table
    })
}

#[inline(always)]
fn linear_to_oetf_u16_fast(v: f32, lut: &[f32; 16385]) -> u16 {
    if !v.is_finite() || v <= 0.0 {
        return 0;
    }
    if v >= 1.0 {
        return 65535;
    }
    if v <= 0.003_130_8 {
        return (v * (12.92 * 65535.0) + 0.5) as u16;
    }
    let pos = v * 16384.0;
    let idx = (pos as usize).min(16383);
    let frac = pos - (idx as f32);
    let y0 = lut[idx];
    let y1 = lut[idx + 1];
    (y0 + (y1 - y0) * frac + 0.5).clamp(0.0, 65535.0) as u16
}

#[cfg(test)]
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
            let lut = oetf_u16_f32_lut();
            let mut rgba16_be = vec![0u8; pixel_count * 8];
            parallel_convert_pixels(pixels, &mut rgba16_be, 8, |px_c, out_c| {
                let (dst_px, _) = out_c.as_chunks_mut::<8>();
                for (px, dst) in px_c.iter().zip(dst_px.iter_mut()) {
                    let p3 = gamut_map_linear_p3_oklch(ColorP3 {
                        r: px[0],
                        g: px[1],
                        b: px[2],
                    });
                    dst[0..2].copy_from_slice(&linear_to_oetf_u16_fast(p3.r, lut).to_be_bytes());
                    dst[2..4].copy_from_slice(&linear_to_oetf_u16_fast(p3.g, lut).to_be_bytes());
                    dst[4..6].copy_from_slice(&linear_to_oetf_u16_fast(p3.b, lut).to_be_bytes());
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
        ExportFormat::OpenRasterLayers | ExportFormat::PhotoshopLayers => {
            return Err(EngineError::Io(
                "layered export: use WatercolorEngine::export_openraster or export_psd".to_string(),
            ));
        }
    };

    write_bytes_atomic(path, &encoded)
}

/// CPU-side payload prepared from a mapped GPU `Rgba16Float` staging buffer so the caller can
/// immediately unmap & free the 128 MiB GPU staging buffer BEFORE JPEG compression and disk `fsync`.
pub(crate) struct PreparedExportPayload(PreparedExportKind);

enum PreparedExportKind {
    PngStrips {
        width: u32,
        height: u32,
        bit_depth: u8,
        profile: PngColorProfile,
        strips: Vec<ParallelIdatStrip>,
    },
    Rgb8ForJpeg {
        width: u32,
        height: u32,
        is_p3: bool,
        rgb8: Vec<u8>,
    },
}

/// Phase 1 of mapped GPU `Rgba16Float` export: read and convert/compress while the staging buffer
/// is mapped, returning a self-contained CPU payload so the GPU staging buffer can be unmapped and
/// dropped immediately before JPEG compression or atomic disk write + `fsync`.
pub(crate) fn prepare_rgba16f_p3_export(
    width: u32,
    height: u32,
    mapped_f16_bytes: &[u8],
    padded_bytes_per_row: u32,
    format: ExportFormat,
) -> Result<PreparedExportPayload, EngineError> {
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
            Ok(PreparedExportPayload(PreparedExportKind::PngStrips {
                width,
                height,
                bit_depth: 8,
                profile: PngColorProfile::DisplayP3Icc,
                strips,
            }))
        }
        ExportFormat::Png16DisplayP3 => {
            let oetf_f16 = f16_oetf_u16_be_lut();
            let unit_f16 = f16_unit_u16_be_lut();
            let oetf_u16 = oetf_u16_f32_lut();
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
                        dst[0..2].copy_from_slice(
                            &linear_to_oetf_u16_fast(p3.r, oetf_u16).to_be_bytes(),
                        );
                        dst[2..4].copy_from_slice(
                            &linear_to_oetf_u16_fast(p3.g, oetf_u16).to_be_bytes(),
                        );
                        dst[4..6].copy_from_slice(
                            &linear_to_oetf_u16_fast(p3.b, oetf_u16).to_be_bytes(),
                        );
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
            Ok(PreparedExportPayload(PreparedExportKind::PngStrips {
                width,
                height,
                bit_depth: 16,
                profile: PngColorProfile::DisplayP3Icc,
                strips,
            }))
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
            Ok(PreparedExportPayload(PreparedExportKind::PngStrips {
                width,
                height,
                bit_depth: 8,
                profile: PngColorProfile::SrgbPerceptual,
                strips,
            }))
        }
        ExportFormat::OpenRasterLayers | ExportFormat::PhotoshopLayers => Err(EngineError::Io(
            "layered export: use WatercolorEngine::export_openraster or export_psd".to_string(),
        )),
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
                        convert_f16_p3_span_to_srgb_rgb8(src_px, dst_px, f16_f32, oetf_f32);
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

            Ok(PreparedExportPayload(PreparedExportKind::Rgb8ForJpeg {
                width,
                height,
                is_p3,
                rgb8,
            }))
        }
    }
}

/// Phase 2 of mapped GPU `Rgba16Float` export (runs AFTER the 128 MiB GPU staging buffer is
/// unmapped & released): runs JPEG compression and atomic disk write + `fsync`.
pub(crate) fn finish_rgba16f_p3_export(
    path: &Path,
    payload: PreparedExportPayload,
) -> Result<(), EngineError> {
    match payload.0 {
        PreparedExportKind::PngStrips {
            width,
            height,
            bit_depth,
            profile,
            strips,
        } => write_atomic_with(path, |file| {
            let mut writer = BufWriter::with_capacity(256 * 1024, file);
            write_png_from_strips(&mut writer, width, height, bit_depth, profile, &strips)?;
            writer
                .into_inner()
                .map_err(|e| EngineError::Io(format!("PNG flush failed: {e}")))
        }),
        PreparedExportKind::Rgb8ForJpeg {
            width,
            height,
            is_p3,
            rgb8,
        } => {
            let pixel_count = (width as usize) * (height as usize);
            let mut jpeg_bytes = Vec::with_capacity(pixel_count / 2);
            let mut enc = JpegEncoder::new_with_quality(&mut jpeg_bytes, JPEG_EXPORT_QUALITY);
            enc.set_subsampling(ChromaSubsampling::Yuv444);
            if is_p3 {
                enc.set_icc_profile(Some(display_p3_icc_profile()));
            }
            enc.encode_rgb(&rgb8, width, height)
                .map_err(|e| EngineError::Io(format!("JPEG encode failed: {e}")))?;
            drop(rgb8);
            write_bytes_atomic(path, &jpeg_bytes)
        }
    }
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
    let prepared = prepare_rgba16f_p3_export(
        width,
        height,
        mapped_f16_bytes,
        padded_bytes_per_row,
        format,
    )?;
    finish_rgba16f_p3_export(path, prepared)
}

// ---------------------------------------------------------------------------------------------
// Layered OpenRaster export (ADR-0008)
// ---------------------------------------------------------------------------------------------

/// OpenRaster `mimetype` payload (must be the first, uncompressed ZIP entry).
pub const ORA_MIMETYPE: &str = "image/openraster";
/// Longest side of `Thumbnails/thumbnail.png` mandated by the OpenRaster specification.
pub const ORA_THUMBNAIL_MAX_SIDE: u32 = 256;
/// Overshoot (normalized encoded units) above which a filter channel counts as clipped.
const ORA_CLIP_TOLERANCE: f32 = 1.0 / 255.0;

/// W3C compositing operator an OpenRaster reader must apply to an exported layer.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum OraCompositeOp {
    /// `svg:src-over`: opaque paper base.
    SrcOver,
    /// `svg:multiply`: transmission filter of `Normal` and `MultiplyGlaze` layers.
    Multiply,
    /// `svg:screen`: luminous lift of `ScreenLight` layers.
    Screen,
}

impl OraCompositeOp {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::SrcOver => "svg:src-over",
            Self::Multiply => "svg:multiply",
            Self::Screen => "svg:screen",
        }
    }
}

/// One `<layer>` element of `stack.xml`.
#[derive(Clone, Debug)]
pub struct OraLayerEntry {
    pub name: String,
    pub src: String,
    pub visible: bool,
    pub op: OraCompositeOp,
    pub locked: bool,
}

/// Summary of a finished layered OpenRaster export.
#[derive(Copy, Clone, Debug, Default, PartialEq, Eq)]
pub struct OraExportReport {
    /// Painted layers written (the paper base layer is not counted).
    pub layer_count: u32,
    /// Pixels where a multiply/screen layer had to be clamped (within the tolerated fraction):
    /// the reader cannot reproduce them exactly.
    pub clipped_pixels: u64,
}

fn parallel_row_chunks<T, F>(out: &mut [T], row_len: usize, height: usize, f: F)
where
    T: Send,
    F: Fn(usize, &mut [T]) + Sync,
{
    if height == 0 || row_len == 0 {
        return;
    }
    let threads = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4)
        .clamp(1, 10)
        .min(height);
    let chunk_rows = height.div_ceil(threads);
    let f_ref = &f;
    std::thread::scope(|scope| {
        for (idx, chunk) in out.chunks_mut(chunk_rows * row_len).enumerate() {
            scope.spawn(move || f_ref(idx * chunk_rows, chunk));
        }
    });
}

/// Fast 4-pixel-wide Linear P3 (`f16` bits) -> perceptual sRGB RGB8 row converter.
/// In-gamut quads execute purely in `f32`/NEON (zero `f64` casts); out-of-gamut pixels fall back
/// per-lane to exact OKLCh chroma compression.
#[inline]
fn convert_f16_p3_span_to_srgb_rgb8(
    src_px: &[[u16; 4]],
    dst_px: &mut [[u8; 3]],
    f16_f32: &[f32; 65536],
    oetf_f32: &[u8; 65536],
) {
    const M00: f32 = LINEAR_P3_TO_LINEAR_SRGB[0][0] as f32;
    const M01: f32 = LINEAR_P3_TO_LINEAR_SRGB[0][1] as f32;
    const M10: f32 = LINEAR_P3_TO_LINEAR_SRGB[1][0] as f32;
    const M11: f32 = LINEAR_P3_TO_LINEAR_SRGB[1][1] as f32;
    const M20: f32 = LINEAR_P3_TO_LINEAR_SRGB[2][0] as f32;
    const M21: f32 = LINEAR_P3_TO_LINEAR_SRGB[2][1] as f32;
    const M22: f32 = LINEAR_P3_TO_LINEAR_SRGB[2][2] as f32;

    let n = src_px.len().min(dst_px.len());
    let mut i = 0usize;
    #[cfg(target_arch = "aarch64")]
    {
        // SAFETY: NEON is mandatory on all AArch64 targets.
        unsafe {
            use core::arch::aarch64::*;
            let zero = vdupq_n_f32(0.0);
            let one = vdupq_n_f32(1.0);
            let m00 = vdupq_n_f32(M00);
            let m01 = vdupq_n_f32(M01);
            let m10 = vdupq_n_f32(M10);
            let m11 = vdupq_n_f32(M11);
            let m20 = vdupq_n_f32(M20);
            let m21 = vdupq_n_f32(M21);
            let m22 = vdupq_n_f32(M22);
            while i + 4 <= n {
                let p0 = src_px[i];
                let p1 = src_px[i + 1];
                let p2 = src_px[i + 2];
                let p3 = src_px[i + 3];
                let max_bits = p0[0]
                    .max(p0[1])
                    .max(p0[2])
                    .max(p1[0])
                    .max(p1[1])
                    .max(p1[2])
                    .max(p2[0])
                    .max(p2[1])
                    .max(p2[2])
                    .max(p3[0])
                    .max(p3[1])
                    .max(p3[2]);
                if max_bits <= 0x3C00 {
                    let r_a = [
                        f16_f32[p0[0] as usize],
                        f16_f32[p1[0] as usize],
                        f16_f32[p2[0] as usize],
                        f16_f32[p3[0] as usize],
                    ];
                    let g_a = [
                        f16_f32[p0[1] as usize],
                        f16_f32[p1[1] as usize],
                        f16_f32[p2[1] as usize],
                        f16_f32[p3[1] as usize],
                    ];
                    let b_a = [
                        f16_f32[p0[2] as usize],
                        f16_f32[p1[2] as usize],
                        f16_f32[p2[2] as usize],
                        f16_f32[p3[2] as usize],
                    ];
                    let rv = vld1q_f32(r_a.as_ptr());
                    let gv = vld1q_f32(g_a.as_ptr());
                    let bv = vld1q_f32(b_a.as_ptr());
                    let sr = vfmaq_f32(vmulq_f32(m00, rv), m01, gv);
                    let sg = vfmaq_f32(vmulq_f32(m10, rv), m11, gv);
                    let sb = vfmaq_f32(vfmaq_f32(vmulq_f32(m22, bv), m20, rv), m21, gv);
                    let min_c = vminq_f32(vminq_f32(sr, sg), sb);
                    let max_c = vmaxq_f32(vmaxq_f32(sr, sg), sb);
                    let ok = vandq_u32(vcgeq_f32(min_c, zero), vcleq_f32(max_c, one));
                    if vminvq_u32(ok) != 0 {
                        let mut sr_a = [0.0f32; 4];
                        let mut sg_a = [0.0f32; 4];
                        let mut sb_a = [0.0f32; 4];
                        vst1q_f32(sr_a.as_mut_ptr(), sr);
                        vst1q_f32(sg_a.as_mut_ptr(), sg);
                        vst1q_f32(sb_a.as_mut_ptr(), sb);
                        for k in 0..4 {
                            dst_px[i + k] = [
                                linear_to_oetf_u8_fast(sr_a[k], oetf_f32),
                                linear_to_oetf_u8_fast(sg_a[k], oetf_f32),
                                linear_to_oetf_u8_fast(sb_a[k], oetf_f32),
                            ];
                        }
                        i += 4;
                        continue;
                    }
                }
                for k in 0..4 {
                    let px = src_px[i + k];
                    let srgb = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
                        r: f16_f32[px[0] as usize],
                        g: f16_f32[px[1] as usize],
                        b: f16_f32[px[2] as usize],
                    });
                    dst_px[i + k] = [
                        linear_to_oetf_u8_fast(srgb[0], oetf_f32),
                        linear_to_oetf_u8_fast(srgb[1], oetf_f32),
                        linear_to_oetf_u8_fast(srgb[2], oetf_f32),
                    ];
                }
                i += 4;
            }
        }
    }
    while i < n {
        let px = src_px[i];
        let srgb = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
            r: f16_f32[px[0] as usize],
            g: f16_f32[px[1] as usize],
            b: f16_f32[px[2] as usize],
        });
        dst_px[i] = [
            linear_to_oetf_u8_fast(srgb[0], oetf_f32),
            linear_to_oetf_u8_fast(srgb[1], oetf_f32),
            linear_to_oetf_u8_fast(srgb[2], oetf_f32),
        ];
        i += 1;
    }
}

/// Fast 4-pixel-wide Linear P3 (`f16` bits) -> perceptual sRGB RGB16 row converter.
#[inline]
fn convert_f16_p3_span_to_srgb_rgb16(
    src_px: &[[u16; 4]],
    dst_px: &mut [[u16; 3]],
    f16_f32: &[f32; 65536],
    oetf_u16: &[f32; 16385],
) {
    const M00: f32 = LINEAR_P3_TO_LINEAR_SRGB[0][0] as f32;
    const M01: f32 = LINEAR_P3_TO_LINEAR_SRGB[0][1] as f32;
    const M10: f32 = LINEAR_P3_TO_LINEAR_SRGB[1][0] as f32;
    const M11: f32 = LINEAR_P3_TO_LINEAR_SRGB[1][1] as f32;
    const M20: f32 = LINEAR_P3_TO_LINEAR_SRGB[2][0] as f32;
    const M21: f32 = LINEAR_P3_TO_LINEAR_SRGB[2][1] as f32;
    const M22: f32 = LINEAR_P3_TO_LINEAR_SRGB[2][2] as f32;

    let n = src_px.len().min(dst_px.len());
    let mut i = 0usize;
    #[cfg(target_arch = "aarch64")]
    {
        // SAFETY: NEON is mandatory on all AArch64 targets.
        unsafe {
            use core::arch::aarch64::*;
            let zero = vdupq_n_f32(0.0);
            let one = vdupq_n_f32(1.0);
            let m00 = vdupq_n_f32(M00);
            let m01 = vdupq_n_f32(M01);
            let m10 = vdupq_n_f32(M10);
            let m11 = vdupq_n_f32(M11);
            let m20 = vdupq_n_f32(M20);
            let m21 = vdupq_n_f32(M21);
            let m22 = vdupq_n_f32(M22);
            while i + 4 <= n {
                let p0 = src_px[i];
                let p1 = src_px[i + 1];
                let p2 = src_px[i + 2];
                let p3 = src_px[i + 3];
                let max_bits = p0[0]
                    .max(p0[1])
                    .max(p0[2])
                    .max(p1[0])
                    .max(p1[1])
                    .max(p1[2])
                    .max(p2[0])
                    .max(p2[1])
                    .max(p2[2])
                    .max(p3[0])
                    .max(p3[1])
                    .max(p3[2]);
                if max_bits <= 0x3C00 {
                    let r_a = [
                        f16_f32[p0[0] as usize],
                        f16_f32[p1[0] as usize],
                        f16_f32[p2[0] as usize],
                        f16_f32[p3[0] as usize],
                    ];
                    let g_a = [
                        f16_f32[p0[1] as usize],
                        f16_f32[p1[1] as usize],
                        f16_f32[p2[1] as usize],
                        f16_f32[p3[1] as usize],
                    ];
                    let b_a = [
                        f16_f32[p0[2] as usize],
                        f16_f32[p1[2] as usize],
                        f16_f32[p2[2] as usize],
                        f16_f32[p3[2] as usize],
                    ];
                    let rv = vld1q_f32(r_a.as_ptr());
                    let gv = vld1q_f32(g_a.as_ptr());
                    let bv = vld1q_f32(b_a.as_ptr());
                    let sr = vfmaq_f32(vmulq_f32(m00, rv), m01, gv);
                    let sg = vfmaq_f32(vmulq_f32(m10, rv), m11, gv);
                    let sb = vfmaq_f32(vfmaq_f32(vmulq_f32(m22, bv), m20, rv), m21, gv);
                    let min_c = vminq_f32(vminq_f32(sr, sg), sb);
                    let max_c = vmaxq_f32(vmaxq_f32(sr, sg), sb);
                    let ok = vandq_u32(vcgeq_f32(min_c, zero), vcleq_f32(max_c, one));
                    if vminvq_u32(ok) != 0 {
                        let mut sr_a = [0.0f32; 4];
                        let mut sg_a = [0.0f32; 4];
                        let mut sb_a = [0.0f32; 4];
                        vst1q_f32(sr_a.as_mut_ptr(), sr);
                        vst1q_f32(sg_a.as_mut_ptr(), sg);
                        vst1q_f32(sb_a.as_mut_ptr(), sb);
                        for k in 0..4 {
                            dst_px[i + k] = [
                                linear_to_oetf_u16_fast(sr_a[k], oetf_u16),
                                linear_to_oetf_u16_fast(sg_a[k], oetf_u16),
                                linear_to_oetf_u16_fast(sb_a[k], oetf_u16),
                            ];
                        }
                        i += 4;
                        continue;
                    }
                }
                for k in 0..4 {
                    let px = src_px[i + k];
                    let srgb = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
                        r: f16_f32[px[0] as usize],
                        g: f16_f32[px[1] as usize],
                        b: f16_f32[px[2] as usize],
                    });
                    dst_px[i + k] = [
                        linear_to_oetf_u16_fast(srgb[0], oetf_u16),
                        linear_to_oetf_u16_fast(srgb[1], oetf_u16),
                        linear_to_oetf_u16_fast(srgb[2], oetf_u16),
                    ];
                }
                i += 4;
            }
        }
    }
    while i < n {
        let px = src_px[i];
        let srgb = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
            r: f16_f32[px[0] as usize],
            g: f16_f32[px[1] as usize],
            b: f16_f32[px[2] as usize],
        });
        dst_px[i] = [
            linear_to_oetf_u16_fast(srgb[0], oetf_u16),
            linear_to_oetf_u16_fast(srgb[1], oetf_u16),
            linear_to_oetf_u16_fast(srgb[2], oetf_u16),
        ];
        i += 1;
    }
}

/// Compact sparse container holding encoded sRGB RGB16 pixels only for the painted `64x64` tiles
/// of one OpenRaster layer (eliminates 96 MiB full-frame `target` allocations and conversion!).
pub(crate) struct SparseRgb16Tiles {
    pub(crate) width: u32,
    pub(crate) height: u32,
    pub(crate) grid_w: u32,
    /// Sorted unique painted tile indices.
    pub(crate) tile_indices: Vec<u32>,
    /// Per tile-row `ty`: list of `(tx, slot)` pairs present in that row.
    pub(crate) row_tiles: Vec<Vec<(u32, usize)>>,
    /// Packed `tile_indices.len() * 64 * 64 * 3` RGB16 triplets (row-major within each 64x64 tile).
    pub(crate) pixels: Vec<u16>,
}

const ORA_TILE_SIZE: usize = 64;
const ORA_TILE_RGB16_LEN: usize = ORA_TILE_SIZE * ORA_TILE_SIZE * 3;

impl SparseRgb16Tiles {
    /// Patch all stored dirty tiles directly into a full-frame `backdrop_rgb16` buffer.
    pub(crate) fn patch_into(&self, backdrop_rgb16: &mut [u16]) {
        let wu = self.width as usize;
        let hu = self.height as usize;
        let gw = self.grid_w as usize;
        let row_triplets = wu * 3;
        for (slot, &ti) in self.tile_indices.iter().enumerate() {
            let tx = (ti as usize) % gw;
            let ty = (ti as usize) / gw;
            let x0 = tx * ORA_TILE_SIZE;
            let y0 = ty * ORA_TILE_SIZE;
            let x1 = (x0 + ORA_TILE_SIZE).min(wu);
            let y1 = (y0 + ORA_TILE_SIZE).min(hu);
            let span_u16 = (x1 - x0) * 3;
            let tile_base = slot * ORA_TILE_RGB16_LEN;
            for y in y0..y1 {
                let ly = y - y0;
                let src_off = tile_base + ly * ORA_TILE_SIZE * 3;
                let dst_off = y * row_triplets + x0 * 3;
                backdrop_rgb16[dst_off..dst_off + span_u16]
                    .copy_from_slice(&self.pixels[src_off..src_off + span_u16]);
            }
        }
    }
}

/// Convert ONLY `dirty_tiles` (sorted unique tile indices) from a row-band mapped GPU `Rgba16Float`
/// buffer starting at canvas row `y_origin` into a compact [`SparseRgb16Tiles`] container.
pub(crate) fn mapped_f16_p3_tiles_to_srgb_rgb16(
    width: u32,
    height: u32,
    y_origin: u32,
    mapped_f16_bytes: &[u8],
    padded_bytes_per_row: u32,
    dirty_tiles: &[u32],
) -> Result<SparseRgb16Tiles, EngineError> {
    let wu = width as usize;
    let hu = height as usize;
    let gw = width.div_ceil(ORA_TILE_SIZE as u32);
    let gh = height.div_ceil(ORA_TILE_SIZE as u32);
    let gwu = gw as usize;
    let padded_bpr = padded_bytes_per_row as usize;
    let unpadded_bpr = checked_rgba_len(width, 1, 8)?;
    if padded_bpr < unpadded_bpr {
        return Err(EngineError::Io(format!(
            "mapped f16 tile band row stride {padded_bpr} < {unpadded_bpr}"
        )));
    }
    let y_orig_u = y_origin as usize;
    let f16_f32 = f16_to_f32_lut();
    let oetf_u16 = oetf_u16_f32_lut();

    let count = dirty_tiles.len();
    let mut row_tiles: Vec<Vec<(u32, usize)>> = vec![Vec::new(); gh as usize];
    for (slot, &ti) in dirty_tiles.iter().enumerate() {
        let tx = ti % gw;
        let ty = ti / gw;
        if (ty as usize) < row_tiles.len() {
            row_tiles[ty as usize].push((tx, slot));
        }
    }

    let mut pixels = vec![0u16; count * ORA_TILE_RGB16_LEN];
    let convert_tile = |ti: u32, tile_out: &mut [u16]| {
        let tx = (ti as usize) % gwu;
        let ty = (ti as usize) / gwu;
        let x0 = tx * ORA_TILE_SIZE;
        let y0 = ty * ORA_TILE_SIZE;
        let x1 = (x0 + ORA_TILE_SIZE).min(wu);
        let y1 = (y0 + ORA_TILE_SIZE).min(hu);
        let tile_w = x1 - x0;
        for y in y0..y1 {
            let band_y = y.saturating_sub(y_orig_u);
            let byte_off = band_y * padded_bpr + x0 * 8;
            if byte_off + tile_w * 8 > mapped_f16_bytes.len() {
                continue;
            }
            let halves: &[u16] =
                bytemuck::cast_slice(&mapped_f16_bytes[byte_off..byte_off + tile_w * 8]);
            let (src_px, _) = halves.as_chunks::<4>();
            let ly = y - y0;
            let dst_row =
                &mut tile_out[ly * ORA_TILE_SIZE * 3..ly * ORA_TILE_SIZE * 3 + tile_w * 3];
            let (dst_px, _) = dst_row.as_chunks_mut::<3>();
            convert_f16_p3_span_to_srgb_rgb16(src_px, dst_px, f16_f32, oetf_u16);
        }
    };

    if count >= 16 {
        let threads = std::thread::available_parallelism()
            .map(|n| n.get())
            .unwrap_or(4)
            .clamp(1, 10)
            .min(count);
        let chunk_tiles = count.div_ceil(threads);
        let chunk_u16 = chunk_tiles * ORA_TILE_RGB16_LEN;
        let convert_ref = &convert_tile;
        std::thread::scope(|scope| {
            for (ci, chunk) in pixels.chunks_mut(chunk_u16).enumerate() {
                let start = ci * chunk_tiles;
                let end = (start + chunk_tiles).min(count);
                let slice = &dirty_tiles[start..end];
                scope.spawn(move || {
                    for (&ti, tile_out) in slice.iter().zip(chunk.chunks_mut(ORA_TILE_RGB16_LEN)) {
                        convert_ref(ti, tile_out);
                    }
                });
            }
        });
    } else {
        for (&ti, tile_out) in dirty_tiles
            .iter()
            .zip(pixels.chunks_mut(ORA_TILE_RGB16_LEN))
        {
            convert_tile(ti, tile_out);
        }
    }

    Ok(SparseRgb16Tiles {
        width,
        height,
        grid_w: gw,
        tile_indices: dirty_tiles.to_vec(),
        row_tiles,
        pixels,
    })
}

/// Convert a mapped `Rgba16Float` Linear Display P3 composite into perceptually gamut-mapped,
/// transfer-encoded sRGB `[r, g, b]` triplets normalized to `u16` (the domain OpenRaster readers blend in),
/// reusing caller-supplied `out` storage to avoid repeated multi-megabyte allocations across layers.
pub(crate) fn mapped_f16_p3_to_srgb_rgb16_into(
    width: u32,
    height: u32,
    mapped_f16_bytes: &[u8],
    padded_bytes_per_row: u32,
    out: &mut Vec<u16>,
) -> Result<(), EngineError> {
    let wu = width as usize;
    let hu = height as usize;
    let unpadded_bpr = checked_rgba_len(width, 1, 8)?;
    let padded_bpr = padded_bytes_per_row as usize;
    if padded_bpr < unpadded_bpr || mapped_f16_bytes.len() < padded_bpr.saturating_mul(hu) {
        return Err(EngineError::Io(format!(
            "mapped f16 composite too small for {width}x{height} (padded row {padded_bpr} B)"
        )));
    }
    let f16_f32 = f16_to_f32_lut();
    let oetf_u16 = oetf_u16_f32_lut();
    let needed = wu
        .checked_mul(hu)
        .and_then(|px| px.checked_mul(3))
        .ok_or_else(|| EngineError::Io("ORA rgb16 buffer size overflow".to_string()))?;
    if out.len() != needed {
        out.resize(needed, 0);
    }
    parallel_row_chunks(out, wu * 3, hu, |y0, chunk| {
        for (row_off, dst_row) in chunk.chunks_mut(wu * 3).enumerate() {
            let y = y0 + row_off;
            let row_bytes = &mapped_f16_bytes[y * padded_bpr..y * padded_bpr + unpadded_bpr];
            let halves: &[u16] = bytemuck::cast_slice(row_bytes);
            let (src_px, _) = halves.as_chunks::<4>();
            let (dst_px, _) = dst_row.as_chunks_mut::<3>();
            convert_f16_p3_span_to_srgb_rgb16(src_px, dst_px, f16_f32, oetf_u16);
        }
    });
    Ok(())
}

/// Convert a mapped `Rgba16Float` Linear Display P3 composite into perceptually gamut-mapped,
/// transfer-encoded sRGB `[r, g, b]` triplets normalized to `u16` (the domain OpenRaster readers blend in).
#[cfg_attr(not(test), allow(dead_code))]
pub(crate) fn mapped_f16_p3_to_srgb_rgb16(
    width: u32,
    height: u32,
    mapped_f16_bytes: &[u8],
    padded_bytes_per_row: u32,
) -> Result<Vec<u16>, EngineError> {
    let mut out = Vec::new();
    mapped_f16_p3_to_srgb_rgb16_into(
        width,
        height,
        mapped_f16_bytes,
        padded_bytes_per_row,
        &mut out,
    )?;
    Ok(out)
}

#[inline]
fn u16_unit(v: u16) -> f32 {
    v as f32 / 65535.0
}

#[inline]
fn unit_u16(v: f32) -> u16 {
    (v.clamp(0.0, 1.0) * 65535.0).round() as u16
}

/// Derive one OpenRaster pixel (`[r, g, b, a]`, unit floats, straight alpha) that turns the encoded
/// `backdrop` (everything visible below the layer, paper included) into the encoded `target` (the
/// same stack with the layer added) under W3C compositing on an opaque backdrop (ADR-0008).
///
/// * `Multiply`: filter `M = target / backdrop`, minimal alpha `a = 1 - min(M)`, colour
///   `(M - min) / a`, so `cb * (1 - a + a * C) == cb * M`.
/// * `Screen`: lift `s = 1 - (1 - target) / (1 - backdrop)`, alpha `a = max(s)`, colour `s / a`,
///   so `cb + a * C * (1 - cb) == 1 - (1 - cb) * (1 - s)`.
/// * `SrcOver`: minimal alpha that keeps `C = backdrop + (target - backdrop) / a` inside `[0, 1]`;
///   exact for any change.
///
/// Returns the pixel and whether a channel had to be clamped (only possible for multiply/screen).
pub fn derive_ora_filter_pixel(
    backdrop: [f32; 3],
    target: [f32; 3],
    op: OraCompositeOp,
) -> ([f32; 4], bool) {
    const A_EPS: f32 = 0.5 / 65535.0;
    let mut f = [0.0f32; 3];
    let mut clipped = false;
    match op {
        OraCompositeOp::Multiply => {
            for c in 0..3 {
                let raw = if backdrop[c] > 1e-6 {
                    target[c] / backdrop[c]
                } else {
                    1.0
                };
                clipped |= target[c] > backdrop[c] + ORA_CLIP_TOLERANCE;
                f[c] = raw.clamp(0.0, 1.0);
            }
            let min = f[0].min(f[1]).min(f[2]);
            let a = 1.0 - min;
            if a <= A_EPS {
                return ([0.0; 4], clipped);
            }
            (
                [(f[0] - min) / a, (f[1] - min) / a, (f[2] - min) / a, a],
                clipped,
            )
        }
        OraCompositeOp::Screen => {
            for c in 0..3 {
                let headroom = 1.0 - backdrop[c];
                let raw = if headroom > 1e-6 {
                    1.0 - (1.0 - target[c]) / headroom
                } else {
                    0.0
                };
                clipped |= target[c] + ORA_CLIP_TOLERANCE < backdrop[c];
                f[c] = raw.clamp(0.0, 1.0);
            }
            let a = f[0].max(f[1]).max(f[2]);
            if a <= A_EPS {
                return ([0.0; 4], clipped);
            }
            ([f[0] / a, f[1] / a, f[2] / a, a], clipped)
        }
        OraCompositeOp::SrcOver => {
            let mut a = 0.0f32;
            for c in 0..3 {
                let (b, t) = (backdrop[c], target[c].clamp(0.0, 1.0));
                let need = if t > b {
                    (t - b) / (1.0 - b).max(1e-6)
                } else {
                    (b - t) / b.max(1e-6)
                };
                a = a.max(need);
            }
            let a = a.min(1.0);
            if a <= A_EPS {
                return ([0.0; 4], false);
            }
            for c in 0..3 {
                f[c] = (backdrop[c] + (target[c] - backdrop[c]) / a).clamp(0.0, 1.0);
            }
            ([f[0], f[1], f[2], a], false)
        }
    }
}

/// Sparse equivalent of [`choose_ora_composite_op`]: scans ONLY painted tiles (bit-exact same
/// decision since untouched tiles have zero difference from `backdrop_rgb16`).
pub(crate) fn choose_ora_composite_op_sparse(
    backdrop_rgb16: &[u16],
    sparse: &SparseRgb16Tiles,
) -> OraCompositeOp {
    const TOL_U16: i32 = 257;
    let wu = sparse.width as usize;
    let hu = sparse.height as usize;
    let gw = sparse.grid_w as usize;
    let row_triplets = wu * 3;
    let count = sparse.tile_indices.len();

    let scan_range = |start: usize, end: usize| -> (u64, u64, u64) {
        let (mut changed, mut lightens, mut darkens) = (0u64, 0u64, 0u64);
        for slot in start..end {
            let ti = sparse.tile_indices[slot] as usize;
            let tx = ti % gw;
            let ty = ti / gw;
            let x0 = tx * ORA_TILE_SIZE;
            let y0 = ty * ORA_TILE_SIZE;
            let x1 = (x0 + ORA_TILE_SIZE).min(wu);
            let y1 = (y0 + ORA_TILE_SIZE).min(hu);
            let span_u16 = (x1 - x0) * 3;
            let tile_base = slot * ORA_TILE_RGB16_LEN;
            for y in y0..y1 {
                let ly = y - y0;
                let t_off = tile_base + ly * ORA_TILE_SIZE * 3;
                let b_off = y * row_triplets + x0 * 3;
                let (b_px, _) = backdrop_rgb16[b_off..b_off + span_u16].as_chunks::<3>();
                let (t_px, _) = sparse.pixels[t_off..t_off + span_u16].as_chunks::<3>();
                for (b, t) in b_px.iter().zip(t_px.iter()) {
                    let d0 = t[0] as i32 - b[0] as i32;
                    let d1 = t[1] as i32 - b[1] as i32;
                    let d2 = t[2] as i32 - b[2] as i32;
                    let up = d0 > TOL_U16 || d1 > TOL_U16 || d2 > TOL_U16;
                    let down = d0 < -TOL_U16 || d1 < -TOL_U16 || d2 < -TOL_U16;
                    changed += u64::from(up || down);
                    lightens += u64::from(up);
                    darkens += u64::from(down);
                }
            }
        }
        (changed, lightens, darkens)
    };

    let (changed, lightens, darkens) = if count >= 16 {
        let threads = std::thread::available_parallelism()
            .map(|t| t.get())
            .unwrap_or(4)
            .clamp(1, 10)
            .min(count);
        let chunk = count.div_ceil(threads);
        std::thread::scope(|scope| {
            let mut handles = Vec::with_capacity(threads);
            let mut s = 0usize;
            while s < count {
                let e = (s + chunk).min(count);
                handles.push(scope.spawn(move || scan_range(s, e)));
                s = e;
            }
            let (mut c, mut l, mut d) = (0u64, 0u64, 0u64);
            for h in handles {
                let (hc, hl, hd) = h.join().unwrap_or((0, 0, 0));
                c += hc;
                l += hl;
                d += hd;
            }
            (c, l, d)
        })
    } else {
        scan_range(0, count)
    };

    let allowed = changed / 500;
    if lightens <= allowed {
        OraCompositeOp::Multiply
    } else if darkens <= allowed {
        OraCompositeOp::Screen
    } else {
        OraCompositeOp::SrcOver
    }
}

/// Pick the operator that reproduces a layer's measured effect: `Multiply` when it only darkens
/// (transparent watercolour), `Screen` when it only lightens, `SrcOver` when it does both
/// (e.g. an opaque light pigment over a dark wash). A small fraction of clamped pixels
/// (`<= 0.2 %` of the pixels the layer changes) is tolerated before falling back.
#[allow(dead_code)]
pub(crate) fn choose_ora_composite_op(
    backdrop_rgb16: &[u16],
    target_rgb16: &[u16],
) -> OraCompositeOp {
    // Exact integer equivalent of `ORA_CLIP_TOLERANCE = 1.0 / 255.0` in `[0..=65535]` since `65535 == 255 * 257`.
    const TOL_U16: i32 = 257;
    let len = backdrop_rgb16.len().min(target_rgb16.len());
    let (b_px, _) = backdrop_rgb16[..len].as_chunks::<3>();
    let (t_px, _) = target_rgb16[..len].as_chunks::<3>();
    let n = b_px.len();

    let scan_slice = |bs: &[[u16; 3]], ts: &[[u16; 3]]| -> (u64, u64, u64) {
        let (mut changed, mut lightens, mut darkens) = (0u64, 0u64, 0u64);
        for (b, t) in bs.iter().zip(ts.iter()) {
            let d0 = t[0] as i32 - b[0] as i32;
            let d1 = t[1] as i32 - b[1] as i32;
            let d2 = t[2] as i32 - b[2] as i32;
            let up = d0 > TOL_U16 || d1 > TOL_U16 || d2 > TOL_U16;
            let down = d0 < -TOL_U16 || d1 < -TOL_U16 || d2 < -TOL_U16;
            changed += u64::from(up || down);
            lightens += u64::from(up);
            darkens += u64::from(down);
        }
        (changed, lightens, darkens)
    };

    let (changed, lightens, darkens) = if n >= 65_536 {
        let threads = std::thread::available_parallelism()
            .map(|t| t.get())
            .unwrap_or(4)
            .clamp(1, 10)
            .min(n);
        let chunk = n.div_ceil(threads);
        std::thread::scope(|scope| {
            let handles: Vec<_> = b_px
                .chunks(chunk)
                .zip(t_px.chunks(chunk))
                .map(|(bc, tc)| scope.spawn(move || scan_slice(bc, tc)))
                .collect();
            let (mut c, mut l, mut d) = (0u64, 0u64, 0u64);
            for h in handles {
                let (hc, hl, hd) = h.join().unwrap_or((0, 0, 0));
                c += hc;
                l += hl;
                d += hd;
            }
            (c, l, d)
        })
    } else {
        scan_slice(b_px, t_px)
    };

    let allowed = changed / 500;
    if lightens <= allowed {
        OraCompositeOp::Multiply
    } else if darkens <= allowed {
        OraCompositeOp::Screen
    } else {
        OraCompositeOp::SrcOver
    }
}

/// Box-filter encoded RGB16 down to an opaque RGBA8 thumbnail whose longest side is `max_side`,
/// parallelized across output rows.
pub(crate) fn thumbnail_rgba8_from_rgb16(
    width: u32,
    height: u32,
    rgb16: &[u16],
    max_side: u32,
) -> (u32, u32, Vec<u8>) {
    let longest = width.max(height).max(1);
    let (tw, th) = if longest <= max_side {
        (width.max(1), height.max(1))
    } else {
        (
            ((width as u64 * max_side as u64) / longest as u64).max(1) as u32,
            ((height as u64 * max_side as u64) / longest as u64).max(1) as u32,
        )
    };
    let (wu, hu) = (width as usize, height as usize);
    let (twu, thu) = (tw as usize, th as usize);
    let mut out = vec![0u8; twu * thu * 4];
    parallel_row_chunks(&mut out, twu * 4, thu, |ty0, chunk| {
        for (row_off, dst_row) in chunk.chunks_mut(twu * 4).enumerate() {
            let ty = ty0 + row_off;
            let y0 = ty * hu / thu;
            let y1 = ((ty + 1) * hu / thu).max(y0 + 1).min(hu);
            for tx in 0..twu {
                let x0 = tx * wu / twu;
                let x1 = ((tx + 1) * wu / twu).max(x0 + 1).min(wu);
                let mut acc = [0u64; 3];
                for y in y0..y1 {
                    let row_p = (y * wu + x0) * 3;
                    let (pxs, _) = rgb16[row_p..row_p + (x1 - x0) * 3].as_chunks::<3>();
                    for px in pxs {
                        acc[0] += px[0] as u64;
                        acc[1] += px[1] as u64;
                        acc[2] += px[2] as u64;
                    }
                }
                let count = ((y1 - y0) * (x1 - x0)).max(1) as u64;
                let o = tx * 4;
                dst_row[o] = ((acc[0] / count + 128) / 257).min(255) as u8;
                dst_row[o + 1] = ((acc[1] / count + 128) / 257).min(255) as u8;
                dst_row[o + 2] = ((acc[2] / count + 128) / 257).min(255) as u8;
                dst_row[o + 3] = 255;
            }
        }
    });
    (tw, th, out)
}

/// Encode an sRGB RGBA8 buffer (used for the OpenRaster thumbnail).
pub(crate) fn encode_png_rgba8_srgb_bytes(
    width: u32,
    height: u32,
    rgba8: &[u8],
) -> Result<Vec<u8>, EngineError> {
    encode_png_rgba8_srgb(width, height, rgba8)
}

fn xml_escape_attr(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            c if (c as u32) < 0x20 && c != '\t' => out.push(' '),
            c => out.push(c),
        }
    }
    out
}

/// Build OpenRaster 0.0.6 `stack.xml` (layers listed top-most first, as the spec requires).
pub fn ora_stack_xml(width: u32, height: u32, layers_top_to_bottom: &[OraLayerEntry]) -> String {
    let mut xml = String::new();
    xml.push_str("<?xml version='1.0' encoding='UTF-8'?>\n");
    xml.push_str(&format!(
        "<image version=\"0.0.6\" w=\"{width}\" h=\"{height}\">\n <stack>\n"
    ));
    for layer in layers_top_to_bottom {
        xml.push_str(&format!(
            "  <layer name=\"{}\" src=\"{}\" x=\"0\" y=\"0\" opacity=\"1.000\" visibility=\"{}\" composite-op=\"{}\"{}/>\n",
            xml_escape_attr(&layer.name),
            xml_escape_attr(&layer.src),
            if layer.visible { "visible" } else { "hidden" },
            layer.op.as_str(),
            if layer.locked { " edit-locked=\"true\"" } else { "" },
        ));
    }
    xml.push_str(" </stack>\n</image>\n");
    xml
}

/// Streaming OpenRaster ZIP writer: `mimetype` first and stored, every entry stored (PNG payloads
/// are already deflated).
pub(crate) struct OraZipWriter<W: Write + std::io::Seek> {
    zip: zip::ZipWriter<W>,
}

impl<W: Write + std::io::Seek> OraZipWriter<W> {
    pub(crate) fn new(inner: W) -> Result<Self, EngineError> {
        let mut writer = Self {
            zip: zip::ZipWriter::new(inner),
        };
        writer.add("mimetype", ORA_MIMETYPE.as_bytes())?;
        Ok(writer)
    }

    pub(crate) fn add(&mut self, name: &str, bytes: &[u8]) -> Result<(), EngineError> {
        let stored = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Stored);
        self.zip
            .start_file(name, stored)
            .map_err(|e| EngineError::Io(format!("ORA zip start '{name}' failed: {e}")))?;
        self.zip
            .write_all(bytes)
            .map_err(|e| EngineError::Io(format!("ORA zip write '{name}' failed: {e}")))
    }

    fn write_srgb_png16_strips(
        &mut self,
        name: &str,
        width: u32,
        height: u32,
        strips: &[ParallelIdatStrip],
    ) -> Result<(), EngineError> {
        let stored = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Stored);
        self.zip
            .start_file(name, stored)
            .map_err(|e| EngineError::Io(format!("ORA zip start '{name}' failed: {e}")))?;
        write_png_from_strips(
            &mut self.zip,
            width,
            height,
            16,
            PngColorProfile::SrgbIcc,
            strips,
        )
    }

    /// Stream an opaque RGB16 image directly as a 16-bit sRGB ICC PNG into the ORA ZIP
    /// (zero 128 MiB intermediate RGBA16 buffer and zero intermediate PNG `Vec<u8>` copy).
    pub(crate) fn add_opaque_rgb16_png(
        &mut self,
        name: &str,
        width: u32,
        height: u32,
        rgb16: &[u16],
    ) -> Result<(), EngineError> {
        let wu = width as usize;
        let hu = height as usize;
        if rgb16.len() != wu * hu * 3 {
            return Err(EngineError::Io(format!(
                "OpenRaster opaque RGB16 buffer mismatch for {width}x{height}"
            )));
        }
        let row_triplets = wu * 3;
        let strips = encode_png_parallel_strips(width, height, 16, |y, dst_row| {
            let src_row = &rgb16[y * row_triplets..(y + 1) * row_triplets];
            let (src_px, _) = src_row.as_chunks::<3>();
            let (dst_px, _) = dst_row.as_chunks_mut::<8>();
            for (src, dst) in src_px.iter().zip(dst_px.iter_mut()) {
                dst[0..2].copy_from_slice(&src[0].to_be_bytes());
                dst[2..4].copy_from_slice(&src[1].to_be_bytes());
                dst[4..6].copy_from_slice(&src[2].to_be_bytes());
                dst[6] = 0xFF;
                dst[7] = 0xFF;
            }
        })?;
        self.write_srgb_png16_strips(name, width, height, &strips)
    }

    /// Stream-derive an OpenRaster filter layer (full-canvas `(width, height)` big-endian RGBA16
    /// sRGB ICC PNG) directly from [`SparseRgb16Tiles`]: clean tile-rows emit in O(1) as bulk
    /// `Filter::None` zero runs, and dirty rows derive pixels only inside painted 64px tiles.
    pub(crate) fn add_filter_layer_png_sparse(
        &mut self,
        name: &str,
        width: u32,
        height: u32,
        backdrop_rgb16: &[u16],
        sparse: &SparseRgb16Tiles,
        op: OraCompositeOp,
    ) -> Result<u64, EngineError> {
        let wu = width as usize;
        let hu = height as usize;
        if backdrop_rgb16.len() != wu * hu * 3 || sparse.width != width || sparse.height != height {
            return Err(EngineError::Io(format!(
                "OpenRaster sparse layer buffer mismatch for {width}x{height}"
            )));
        }
        let row_triplets = wu * 3;
        let clipped = std::sync::atomic::AtomicU64::new(0);
        let threads = std::thread::available_parallelism()
            .map(|n| n.get())
            .unwrap_or(4)
            .min(10)
            .min(hu.max(1));
        let strip_count = if hu >= 256 { threads } else { 1 };
        let strips = encode_png_parallel_strips_sparse(
            width,
            height,
            16,
            strip_count,
            |y| {
                let ty = y / ORA_TILE_SIZE;
                sparse.row_tiles.get(ty).is_some_and(|v| !v.is_empty())
            },
            |y, dst_row| {
                dst_row.fill(0);
                let ty = y / ORA_TILE_SIZE;
                let ly = y - ty * ORA_TILE_SIZE;
                let Some(tiles_in_row) = sparse.row_tiles.get(ty) else {
                    return;
                };
                let b_row = &backdrop_rgb16[y * row_triplets..(y + 1) * row_triplets];
                let (dst_px, _) = dst_row.as_chunks_mut::<8>();
                let mut local_clipped = 0u64;
                for &(tx, slot) in tiles_in_row {
                    let x0 = (tx as usize) * ORA_TILE_SIZE;
                    let x1 = (x0 + ORA_TILE_SIZE).min(wu);
                    let span_px = x1 - x0;
                    let t_off = slot * ORA_TILE_RGB16_LEN + ly * ORA_TILE_SIZE * 3;
                    let (b_px, _) = b_row[x0 * 3..x1 * 3].as_chunks::<3>();
                    let (t_px, _) = sparse.pixels[t_off..t_off + span_px * 3].as_chunks::<3>();
                    for ((b, t), dst) in b_px.iter().zip(t_px.iter()).zip(dst_px[x0..x1].iter_mut())
                    {
                        if b == t {
                            continue;
                        }
                        let (px, was_clipped) = derive_ora_filter_pixel(
                            [u16_unit(b[0]), u16_unit(b[1]), u16_unit(b[2])],
                            [u16_unit(t[0]), u16_unit(t[1]), u16_unit(t[2])],
                            op,
                        );
                        local_clipped += u64::from(was_clipped);
                        dst[0..2].copy_from_slice(&unit_u16(px[0]).to_be_bytes());
                        dst[2..4].copy_from_slice(&unit_u16(px[1]).to_be_bytes());
                        dst[4..6].copy_from_slice(&unit_u16(px[2]).to_be_bytes());
                        dst[6..8].copy_from_slice(&unit_u16(px[3]).to_be_bytes());
                    }
                }
                if local_clipped > 0 {
                    clipped.fetch_add(local_clipped, std::sync::atomic::Ordering::Relaxed);
                }
            },
        )?;
        self.write_srgb_png16_strips(name, width, height, &strips)?;
        Ok(clipped.into_inner())
    }

    /// Stream-derive an OpenRaster filter layer (big-endian RGBA16 sRGB ICC PNG) directly into the
    /// ORA ZIP inside the parallel strip encoder callback — eliminates both the 128 MiB RGBA16
    /// intermediate and the full-layer PNG `Vec<u8>` copy, and fast-paths unchanged pixels.
    #[allow(dead_code)]
    pub(crate) fn add_filter_layer_png(
        &mut self,
        name: &str,
        width: u32,
        height: u32,
        backdrop_rgb16: &[u16],
        target_rgb16: &[u16],
        op: OraCompositeOp,
    ) -> Result<u64, EngineError> {
        let wu = width as usize;
        let hu = height as usize;
        let n = wu * hu;
        if backdrop_rgb16.len() != n * 3 || target_rgb16.len() != n * 3 {
            return Err(EngineError::Io(format!(
                "OpenRaster layer derivation buffer mismatch for {width}x{height}"
            )));
        }
        let row_triplets = wu * 3;
        let clipped = std::sync::atomic::AtomicU64::new(0);
        let strips = encode_png_parallel_strips(width, height, 16, |y, dst_row| {
            let b_row = &backdrop_rgb16[y * row_triplets..(y + 1) * row_triplets];
            let t_row = &target_rgb16[y * row_triplets..(y + 1) * row_triplets];
            let (b_px, _) = b_row.as_chunks::<3>();
            let (t_px, _) = t_row.as_chunks::<3>();
            let (dst_px, _) = dst_row.as_chunks_mut::<8>();
            let mut local_clipped = 0u64;
            for ((b, t), dst) in b_px.iter().zip(t_px.iter()).zip(dst_px.iter_mut()) {
                if b == t {
                    *dst = [0u8; 8];
                    continue;
                }
                let (px, was_clipped) = derive_ora_filter_pixel(
                    [u16_unit(b[0]), u16_unit(b[1]), u16_unit(b[2])],
                    [u16_unit(t[0]), u16_unit(t[1]), u16_unit(t[2])],
                    op,
                );
                local_clipped += u64::from(was_clipped);
                dst[0..2].copy_from_slice(&unit_u16(px[0]).to_be_bytes());
                dst[2..4].copy_from_slice(&unit_u16(px[1]).to_be_bytes());
                dst[4..6].copy_from_slice(&unit_u16(px[2]).to_be_bytes());
                dst[6..8].copy_from_slice(&unit_u16(px[3]).to_be_bytes());
            }
            if local_clipped > 0 {
                clipped.fetch_add(local_clipped, std::sync::atomic::Ordering::Relaxed);
            }
        })?;
        self.write_srgb_png16_strips(name, width, height, &strips)?;
        Ok(clipped.into_inner())
    }

    /// Stream an empty fully-transparent 16-bit sRGB ICC PNG directly into the ORA ZIP in O(1)
    /// via bulk `Filter::None` zero-row emission (zero GPU compositing, readback, or pixel work).
    pub(crate) fn add_transparent_rgba16_png(
        &mut self,
        name: &str,
        width: u32,
        height: u32,
    ) -> Result<(), EngineError> {
        let strips =
            encode_png_parallel_strips_sparse(width, height, 16, 1, |_y| false, |_y, _dst| {})?;
        self.write_srgb_png16_strips(name, width, height, &strips)
    }

    pub(crate) fn finish(self) -> Result<W, EngineError> {
        self.zip
            .finish()
            .map_err(|e| EngineError::Io(format!("ORA zip finish failed: {e}")))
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

    #[test]
    fn oetf_u16_fast_matches_exact_f64_powf_within_one_lsb() {
        let lut = oetf_u16_f32_lut();
        let mut max_diff = 0u32;
        for i in 0..=100_000u32 {
            let v = (i as f32) / 100_000.0;
            let exact = linear_to_oetf_u16(v);
            let fast = linear_to_oetf_u16_fast(v, lut);
            let diff = exact.abs_diff(fast) as u32;
            max_diff = max_diff.max(diff);
        }
        assert!(
            max_diff <= 1,
            "oetf_u16_fast diverged from f64::powf by {max_diff} u16 LSB"
        );
        assert_eq!(linear_to_oetf_u16_fast(0.0, lut), 0);
        assert_eq!(linear_to_oetf_u16_fast(1.0, lut), 65535);
        assert_eq!(linear_to_oetf_u16_fast(f32::NAN, lut), 0);
        assert_eq!(linear_to_oetf_u16_fast(-0.1, lut), 0);
        assert_eq!(linear_to_oetf_u16_fast(1.5, lut), 65535);
    }

    #[test]
    fn mapped_f16_p3_to_srgb_rgb16_into_matches_allocating_and_reuses_buffer() {
        let w = 4u32;
        let h = 2u32;
        let bpr = 256u32;
        let mut raw = vec![0u8; (bpr * h) as usize];
        let one_f16 = half::f16::from_f32(1.0).to_le_bytes();
        let half_f16 = half::f16::from_f32(0.5).to_le_bytes();
        for y in 0..h as usize {
            for x in 0..w as usize {
                let off = y * bpr as usize + x * 8;
                raw[off..off + 2].copy_from_slice(&half_f16);
                raw[off + 2..off + 4].copy_from_slice(&one_f16);
                raw[off + 4..off + 6].copy_from_slice(&half_f16);
                raw[off + 6..off + 8].copy_from_slice(&one_f16);
            }
        }
        let expected = mapped_f16_p3_to_srgb_rgb16(w, h, &raw, bpr).expect("allocating convert");
        let mut reused = Vec::with_capacity(64);
        let ptr_before = reused.as_ptr();
        mapped_f16_p3_to_srgb_rgb16_into(w, h, &raw, bpr, &mut reused).expect("into convert 1");
        assert_eq!(reused, expected);
        assert_eq!(reused.as_ptr(), ptr_before);
        mapped_f16_p3_to_srgb_rgb16_into(w, h, &raw, bpr, &mut reused).expect("into convert 2");
        assert_eq!(reused, expected);
        assert_eq!(reused.as_ptr(), ptr_before);
    }

    #[test]
    fn parallel_png_strips_decode_cleanly_for_all_strip_counts_1_through_12() {
        let w = 256u32;
        let h = 256u32;
        let row_bytes = (w as usize) * 4;
        // Both solid paper-like and patterned buffers matching 256x256 OpenRaster thumbnail
        let solid = vec![240u8; (w as usize) * (h as usize) * 4];
        let mut pattern = vec![0u8; (w as usize) * (h as usize) * 4];
        let mut noisy = vec![0u8; (w as usize) * (h as usize) * 4];
        let mut mixed = vec![0u8; (w as usize) * (h as usize) * 4];
        let mut rng_state = 0x9E37_79B9_7F4A_7C15u64;
        for y in 0..h as usize {
            for x in 0..w as usize {
                let i = (y * (w as usize) + x) * 4;
                pattern[i] = ((x * 3 + y) & 0xFF) as u8;
                pattern[i + 1] = ((y * 5) & 0xFF) as u8;
                pattern[i + 2] = ((x ^ y) & 0xFF) as u8;
                pattern[i + 3] = 255;

                // SplitMix64 high-entropy incompressible RGBA8 pixels (forces deflate buffer growth & stored blocks).
                rng_state = rng_state.wrapping_add(0x9E37_79B9_7F4A_7C15);
                let mut z = rng_state;
                z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
                z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
                z ^= z >> 31;
                let bytes = z.to_le_bytes();
                noisy[i..i + 4].copy_from_slice(&bytes[..4]);

                // Alternating solid rows and noisy rows across strip boundaries.
                if y % 3 == 0 {
                    mixed[i..i + 4].copy_from_slice(&[235, 232, 224, 255]);
                } else {
                    mixed[i..i + 4].copy_from_slice(&bytes[4..8]);
                }
            }
        }
        for (name, buf) in [
            ("solid", &solid),
            ("pattern", &pattern),
            ("noisy", &noisy),
            ("mixed", &mixed),
        ] {
            for strip_count in 1..=12usize {
                let strips =
                    encode_png_parallel_strips_with_count(w, h, 8, strip_count, |y, dst| {
                        dst.copy_from_slice(&buf[y * row_bytes..(y + 1) * row_bytes]);
                    })
                    .expect("encode strips");
                let mut png_bytes = Vec::new();
                write_png_from_strips(
                    &mut png_bytes,
                    w,
                    h,
                    8,
                    PngColorProfile::SrgbPerceptual,
                    &strips,
                )
                .expect("write png");

                let decoder = png::Decoder::new(Cursor::new(&png_bytes));
                let mut reader = decoder
                    .read_info()
                    .unwrap_or_else(|e| panic!("{name} strip_count={strip_count} read_info: {e}"));
                let mut decoded = vec![0u8; reader.output_buffer_size().unwrap()];
                let info = reader.next_frame(&mut decoded).unwrap_or_else(|e| {
                    panic!("{name} strip_count={strip_count} next_frame: {e:?}")
                });
                assert_eq!(
                    &decoded[..info.buffer_size()],
                    buf.as_slice(),
                    "{name} strip_count={strip_count} pixel mismatch"
                );
            }
        }
    }
}
