//! Layered Photoshop document writer.
//!
//! The layers are the ones already derived for OpenRaster (ADR-0008): paper, then one multiply or
//! screen filter per painted layer, plus the true physical composite as the merged image. PSD stores
//! them as 8-bit sRGB with PackBits compression, which every PSD reader supports.

use std::io::{Read, Seek, Write};

use crate::export::{OraCompositeOp, OraLayerEntry};
use crate::EngineError;

struct Bitmap {
    width: usize,
    height: usize,
    /// Straight-alpha RGBA, 8 bits per channel.
    rgba: Vec<u8>,
}

/// Smallest rectangle holding every non-transparent pixel.
#[derive(Copy, Clone, Debug, Default, PartialEq, Eq)]
struct Rect {
    top: usize,
    left: usize,
    bottom: usize,
    right: usize,
}

fn io_err(what: &str, err: impl core::fmt::Display) -> EngineError {
    EngineError::Io(format!("PSD export: {what}: {err}"))
}

/// Translate a finished OpenRaster archive into a PSD. `entries` are ordered top to bottom.
pub(crate) fn write_psd_from_ora<R: Read + Seek, W: Write>(
    ora: R,
    entries: &[OraLayerEntry],
    out: &mut W,
) -> Result<(), EngineError> {
    let mut zip = zip::ZipArchive::new(ora).map_err(|e| io_err("layer archive", e))?;
    let merged = read_png(&mut zip, "mergedimage.png")?;

    let mut records = Vec::new();
    let mut channel_data = Vec::new();
    // PSD lists layers from bottom to top.
    for entry in entries.iter().rev() {
        let bitmap = read_png(&mut zip, &entry.src)?;
        if (bitmap.width, bitmap.height) != (merged.width, merged.height) {
            return Err(io_err("layer size differs from the sheet", &entry.src));
        }
        let rect = visible_rect(&bitmap);
        let mut lengths = Vec::with_capacity(4);
        for (id, offset) in [(-1i16, 3usize), (0, 0), (1, 1), (2, 2)] {
            let before = channel_data.len();
            channel_data.extend_from_slice(&1u16.to_be_bytes());
            let (counts, data) = pack_channel(&bitmap, rect, offset);
            channel_data.extend_from_slice(&counts);
            channel_data.extend_from_slice(&data);
            lengths.push((id, channel_data.len() - before));
        }
        write_layer_record(&mut records, entry, rect, &lengths)?;
    }

    let layer_count = i16::try_from(entries.len()).map_err(|e| io_err("too many layers", e))?;
    let mut layer_info = Vec::with_capacity(2 + records.len() + channel_data.len() + 1);
    layer_info.extend_from_slice(&layer_count.to_be_bytes());
    layer_info.extend_from_slice(&records);
    layer_info.extend_from_slice(&channel_data);
    if layer_info.len() % 2 != 0 {
        layer_info.push(0);
    }

    let mut head = Vec::new();
    head.extend_from_slice(b"8BPS");
    head.extend_from_slice(&1u16.to_be_bytes());
    head.extend_from_slice(&[0; 6]);
    head.extend_from_slice(&3u16.to_be_bytes());
    head.extend_from_slice(&be32(merged.height)?);
    head.extend_from_slice(&be32(merged.width)?);
    head.extend_from_slice(&8u16.to_be_bytes());
    head.extend_from_slice(&3u16.to_be_bytes()); // RGB
    head.extend_from_slice(&0u32.to_be_bytes()); // no palette

    let icc = engine_core::icc::srgb_icc_profile();
    let mut resources = Vec::new();
    resources.extend_from_slice(b"8BIM");
    resources.extend_from_slice(&1039u16.to_be_bytes());
    resources.extend_from_slice(&[0, 0]);
    resources.extend_from_slice(&be32(icc.len())?);
    resources.extend_from_slice(&icc);
    if !icc.len().is_multiple_of(2) {
        resources.push(0);
    }
    head.extend_from_slice(&be32(resources.len())?);
    head.extend_from_slice(&resources);

    head.extend_from_slice(&be32(4 + layer_info.len() + 4)?);
    head.extend_from_slice(&be32(layer_info.len())?);

    let full = Rect {
        top: 0,
        left: 0,
        bottom: merged.height,
        right: merged.width,
    };
    let planes: Vec<_> = (0..3).map(|c| pack_channel(&merged, full, c)).collect();

    let mut write = |bytes: &[u8]| out.write_all(bytes).map_err(|e| io_err("write", e));
    write(&head)?;
    write(&layer_info)?;
    write(&0u32.to_be_bytes())?; // no global layer mask
    write(&1u16.to_be_bytes())?;
    for (counts, _) in &planes {
        write(counts)?;
    }
    for (_, data) in &planes {
        write(data)?;
    }
    Ok(())
}

fn be32(value: usize) -> Result<[u8; 4], EngineError> {
    u32::try_from(value)
        .map(u32::to_be_bytes)
        .map_err(|e| io_err("document exceeds the PSD size limit", e))
}

fn read_png<R: Read + Seek>(
    zip: &mut zip::ZipArchive<R>,
    name: &str,
) -> Result<Bitmap, EngineError> {
    let mut bytes = Vec::new();
    zip.by_name(name)
        .map_err(|e| io_err(name, e))?
        .read_to_end(&mut bytes)
        .map_err(|e| io_err(name, e))?;
    let mut decoder = png::Decoder::new(std::io::Cursor::new(bytes));
    decoder.set_transformations(png::Transformations::IDENTITY);
    let mut reader = decoder.read_info().map_err(|e| io_err(name, e))?;
    let size = reader
        .output_buffer_size()
        .ok_or_else(|| io_err(name, "image too large"))?;
    let mut raw = vec![0u8; size];
    let info = reader.next_frame(&mut raw).map_err(|e| io_err(name, e))?;
    let channels = match info.color_type {
        png::ColorType::Rgb => 3,
        png::ColorType::Rgba => 4,
        _ => return Err(io_err(name, "unexpected colour type")),
    };
    let sample = |px: &[u8], c: usize| -> u8 {
        if info.bit_depth == png::BitDepth::Sixteen {
            let wide = u16::from_be_bytes([px[c * 2], px[c * 2 + 1]]) as u32;
            ((wide * 255 + 32767) / 65535) as u8
        } else {
            px[c]
        }
    };
    let stride = channels
        * if info.bit_depth == png::BitDepth::Sixteen {
            2
        } else {
            1
        };
    let (width, height) = (info.width as usize, info.height as usize);
    let mut rgba = Vec::with_capacity(width * height * 4);
    for px in raw.chunks_exact(stride).take(width * height) {
        let alpha = if channels == 4 { sample(px, 3) } else { 255 };
        rgba.extend_from_slice(&[sample(px, 0), sample(px, 1), sample(px, 2), alpha]);
    }
    if rgba.len() != width * height * 4 {
        return Err(io_err(name, "truncated image"));
    }
    Ok(Bitmap {
        width,
        height,
        rgba,
    })
}

fn visible_rect(bitmap: &Bitmap) -> Rect {
    let mut rect = Rect {
        top: usize::MAX,
        left: usize::MAX,
        bottom: 0,
        right: 0,
    };
    for (y, row) in bitmap.rgba.chunks_exact(bitmap.width * 4).enumerate() {
        let pixels = row.as_chunks::<4>().0;
        let Some(first) = pixels.iter().position(|px| px[3] != 0) else {
            continue;
        };
        let last = pixels.iter().rposition(|px| px[3] != 0).unwrap_or(first);
        rect.top = rect.top.min(y);
        rect.bottom = y + 1;
        rect.left = rect.left.min(first);
        rect.right = rect.right.max(last + 1);
    }
    if rect.bottom == 0 {
        Rect::default()
    } else {
        rect
    }
}

/// Row byte counts followed by the PackBits rows of one channel.
fn pack_channel(bitmap: &Bitmap, rect: Rect, channel: usize) -> (Vec<u8>, Vec<u8>) {
    let mut counts = Vec::with_capacity((rect.bottom - rect.top) * 2);
    let mut data = Vec::new();
    let mut row = vec![0u8; rect.right - rect.left];
    for y in rect.top..rect.bottom {
        for (dst, x) in row.iter_mut().zip(rect.left..rect.right) {
            *dst = bitmap.rgba[(y * bitmap.width + x) * 4 + channel];
        }
        let before = data.len();
        pack_bits(&row, &mut data);
        // Sheets are at most 8192 px wide, so a packed row always fits in 16 bits.
        counts.extend_from_slice(&((data.len() - before) as u16).to_be_bytes());
    }
    (counts, data)
}

fn pack_bits(row: &[u8], out: &mut Vec<u8>) {
    let run_at = |i: usize| {
        row[i..]
            .iter()
            .take(128)
            .take_while(|&&b| b == row[i])
            .count()
    };
    let mut i = 0;
    while i < row.len() {
        let run = run_at(i);
        if run >= 3 {
            out.push((257 - run) as u8);
            out.push(row[i]);
            i += run;
        } else {
            let start = i;
            while i < row.len() && i - start < 128 && run_at(i) < 3 {
                i += 1;
            }
            out.push((i - start - 1) as u8);
            out.extend_from_slice(&row[start..i]);
        }
    }
}

fn write_layer_record(
    out: &mut Vec<u8>,
    entry: &OraLayerEntry,
    rect: Rect,
    channels: &[(i16, usize)],
) -> Result<(), EngineError> {
    for edge in [rect.top, rect.left, rect.bottom, rect.right] {
        out.extend_from_slice(&be32(edge)?);
    }
    out.extend_from_slice(&(channels.len() as u16).to_be_bytes());
    for &(id, len) in channels {
        out.extend_from_slice(&id.to_be_bytes());
        out.extend_from_slice(&be32(len)?);
    }
    out.extend_from_slice(b"8BIM");
    out.extend_from_slice(match entry.op {
        OraCompositeOp::SrcOver => b"norm",
        OraCompositeOp::Multiply => b"mul ",
        OraCompositeOp::Screen => b"scrn",
    });
    // Opacity is already part of the layer pixels. Flag bit 1 means hidden.
    out.extend_from_slice(&[255, 0, if entry.visible { 0x08 } else { 0x0A }, 0]);

    let mut extra = vec![0u8; 8]; // no mask, no blending ranges
    let ascii: Vec<u8> = entry
        .name
        .chars()
        .take(31)
        .map(|c| if c.is_ascii() { c as u8 } else { b'_' })
        .collect();
    extra.push(ascii.len() as u8);
    extra.extend_from_slice(&ascii);
    while !(extra.len() - 8).is_multiple_of(4) {
        extra.push(0);
    }
    let utf16: Vec<u16> = entry.name.encode_utf16().take(255).collect();
    let mut unicode = be32(utf16.len())?.to_vec();
    unicode.extend(utf16.iter().flat_map(|unit| unit.to_be_bytes()));
    while unicode.len() % 4 != 0 {
        unicode.push(0);
    }
    extra.extend_from_slice(b"8BIMluni");
    extra.extend_from_slice(&be32(unicode.len())?);
    extra.extend_from_slice(&unicode);

    out.extend_from_slice(&be32(extra.len())?);
    out.extend_from_slice(&extra);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unpack(mut data: &[u8]) -> Vec<u8> {
        let mut out = Vec::new();
        while let Some((&head, rest)) = data.split_first() {
            if head < 128 {
                let n = head as usize + 1;
                out.extend_from_slice(&rest[..n]);
                data = &rest[n..];
            } else {
                out.extend(std::iter::repeat_n(rest[0], 257 - head as usize));
                data = &rest[1..];
            }
        }
        out
    }

    #[test]
    fn pack_bits_roundtrips_runs_literals_and_long_rows() {
        let mut rows: Vec<Vec<u8>> = vec![
            vec![],
            vec![7],
            vec![1, 1],
            vec![5; 1000],
            (0..=255).cycle().take(700).collect(),
        ];
        rows.push((0..900u32).map(|i| (i / 5 * (i % 7 / 3)) as u8).collect());
        for row in rows {
            let mut packed = Vec::new();
            pack_bits(&row, &mut packed);
            assert_eq!(unpack(&packed), row);
        }
    }

    #[test]
    fn visible_rect_trims_transparent_margins() {
        let mut bitmap = Bitmap {
            width: 5,
            height: 4,
            rgba: vec![0; 80],
        };
        assert_eq!(visible_rect(&bitmap), Rect::default());
        bitmap.rgba[(5 + 2) * 4 + 3] = 9;
        bitmap.rgba[(2 * 5 + 3) * 4 + 3] = 9;
        assert_eq!(
            visible_rect(&bitmap),
            Rect {
                top: 1,
                left: 2,
                bottom: 3,
                right: 4
            }
        );
    }
}
