//! Ultra-fast pure-Rust RFC-1950/1951 parallel-strip PNG deflater (`BTYPE=10` static PNG-tuned
//! Dynamic Huffman + `u64` RLE/zero-run encoder + O(1) zero-row Adler-32).
//!
//! Eliminates `miniz_oxide` sliding-window copies, hash-chain misses on incompressible 16-bit low
//! bytes, and per-block Huffman tree builds while remaining 100% lossless and RFC-1951 compliant
//! across every PNG decoder (`png`, ImageIO, libpng, Krita, Photoshop, browsers).

use std::sync::OnceLock;

const ADLER32_MOD: u64 = 65521;

/// Exact O(1) Adler-32 update for `zero_count` consecutive `0x00` bytes.
#[inline]
pub(crate) fn adler32_feed_zeros(adler: u32, zero_count: usize) -> u32 {
    let s1 = (adler & 0xFFFF) as u64;
    let s2 = (adler >> 16) as u64;
    let rem = (zero_count as u64) % ADLER32_MOD;
    let s2_new = (s2 + rem * s1) % ADLER32_MOD;
    ((s2_new << 16) | s1) as u32
}

/// Exact RFC-1950 Adler-32 incremental update for a byte slice (using `simd_adler32`).
#[inline]
pub(crate) fn adler32_update(adler: u32, data: &[u8]) -> u32 {
    let mut h = simd_adler32::Adler32::from_checksum(adler);
    h.write(data);
    h.finish()
}

/// Exact RFC-1950 Adler-32 stream combination: `adler32(A || B)` from `(adler32(A), adler32(B), len(B))`.
#[inline]
pub(crate) fn adler32_combine(adler1: u32, adler2: u32, len2: usize) -> u32 {
    let rem = (len2 as u64) % ADLER32_MOD;
    let s1_1 = (adler1 & 0xFFFF) as u64;
    let s2_1 = (adler1 >> 16) as u64;
    let s1_2 = (adler2 & 0xFFFF) as u64;
    let s2_2 = (adler2 >> 16) as u64;
    let sum1 = (s1_1 + s1_2 + ADLER32_MOD - 1) % ADLER32_MOD;
    let sum2 = ((rem * s1_1) % ADLER32_MOD + s2_1 + s2_2 + ADLER32_MOD - rem) % ADLER32_MOD;
    ((sum2 << 16) | sum1) as u32
}

/// Packed `(code_bits_lsb_first: u32, bit_len: u32)` entry for fast shift-OR writing.
#[derive(Copy, Clone, Default)]
struct HuffCode {
    bits: u64,
    len: u32,
}

/// Precomputed RFC-1951 length-code entry for match length `l in 3..=258` fused with `dist=1` (`0`).
#[derive(Copy, Clone, Default)]
struct LenDist1Code {
    bits: u64,
    len: u32,
}

struct PrecomputedTable {
    lit: [HuffCode; 256],
    eob: HuffCode,
    /// Match length `l in 3..=258` combined with `dist = 1` (distance code 0, 1 bit = `0`).
    len_dist1: [LenDist1Code; 259],
    /// Pre-encoded RFC-1951 `BTYPE=10` block header for `BFINAL=0` and `BFINAL=1`.
    header_non_final: (Vec<u8>, u64, u32),
    header_final: (Vec<u8>, u64, u32),
}

/// Reverse the lowest `bit_len` bits of `code` (RFC-1951 Huffman codes are emitted MSB-first into
/// an LSB-first bitstream).
#[inline]
fn reverse_bits(mut code: u32, bit_len: u32) -> u32 {
    let mut rev = 0u32;
    for _ in 0..bit_len {
        rev = (rev << 1) | (code & 1);
        code >>= 1;
    }
    rev
}

/// Build canonical RFC-1951 Huffman codes from exact bit lengths (`len == 0` = unused symbol).
fn build_canonical_codes<const N: usize>(lengths: &[u8; N]) -> [HuffCode; N] {
    let mut bl_count = [0u32; 16];
    for &l in lengths {
        if l > 0 {
            bl_count[l as usize] += 1;
        }
    }
    let mut next_code = [0u32; 16];
    let mut code = 0u32;
    for bits in 1..=15 {
        code = (code + bl_count[bits - 1]) << 1;
        next_code[bits] = code;
    }
    let mut out = [HuffCode::default(); N];
    for (sym, &l) in lengths.iter().enumerate() {
        if l > 0 {
            let c = next_code[l as usize];
            next_code[l as usize] = c + 1;
            out[sym] = HuffCode {
                bits: reverse_bits(c, l as u32) as u64,
                len: l as u32,
            };
        }
    }
    out
}

/// RFC-1951 length base and extra bits for symbols `257..=285`.
const LEN_BASE: [u16; 29] = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131,
    163, 195, 227, 258,
];
const LEN_EXTRA: [u8; 29] = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
];

/// RFC-1951 code-length alphabet permutation order.
const CL_ORDER: [usize; 19] = [
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
];

fn encode_dynamic_header(
    bfinal: bool,
    litlen_lengths: &[u8; 286],
    dist_lengths: &[u8; 6],
) -> (Vec<u8>, u64, u32) {
    // Fixed 4-bit canonical alphabet for code-length symbols `0..=15` (`16, 17, 18` unused = 0).
    // Kraft sum = 16 * 2^-4 = 1.0 exact.
    let mut cl_lengths = [0u8; 19];
    for cl in cl_lengths.iter_mut().take(16) {
        *cl = 4;
    }
    let cl_codes = build_canonical_codes(&cl_lengths);

    let mut bytes = Vec::with_capacity(200);
    let mut bit_buf = 0u64;
    let mut bit_cnt = 0u32;

    let mut push_bits = |bits: u64, len: u32| {
        bit_buf |= bits << bit_cnt;
        bit_cnt += len;
        while bit_cnt >= 8 {
            bytes.push((bit_buf & 0xFF) as u8);
            bit_buf >>= 8;
            bit_cnt -= 8;
        }
    };

    // BFINAL (1 bit) + BTYPE=10 (2 bits -> 0b10 = 2)
    push_bits(u64::from(bfinal), 1);
    push_bits(2, 2);
    // HLIT = 286 - 257 = 29 (5 bits)
    push_bits(29, 5);
    // HDIST = 6 - 1 = 5 (5 bits)
    push_bits(5, 5);
    // HCLEN = 19 - 4 = 15 (4 bits)
    push_bits(15, 4);

    // 19 * 3-bit code-length lengths in RFC-1951 order
    for &sym in &CL_ORDER {
        push_bits(cl_lengths[sym] as u64, 3);
    }
    // 286 literal/length code lengths + 6 distance code lengths
    for &l in litlen_lengths {
        let c = cl_codes[l as usize];
        push_bits(c.bits, c.len);
    }
    for &l in dist_lengths {
        let c = cl_codes[l as usize];
        push_bits(c.bits, c.len);
    }

    (bytes, bit_buf, bit_cnt)
}

fn build_precomputed_table(litlen_lengths: [u8; 286]) -> PrecomputedTable {
    // Distance alphabet: dist=1 (sym 0 -> 1 bit), dist=4 (sym 3 -> 2 bits), dist=7..8 (sym 5 -> 2 bits).
    // Kraft sum = 1/2 + 1/4 + 1/4 = 1.0 exact.
    let dist_lengths: [u8; 6] = [1, 0, 0, 2, 0, 2];

    // Debug-assert exact Kraft sums = 2^15.
    let lit_kraft: u32 = litlen_lengths
        .iter()
        .map(|&l| if l == 0 { 0 } else { 1u32 << (15 - l) })
        .sum();
    debug_assert_eq!(
        lit_kraft, 32_768,
        "litlen Huffman Kraft sum must equal 2^15"
    );

    let litlen_codes = build_canonical_codes(&litlen_lengths);
    let dist_codes = build_canonical_codes(&dist_lengths);

    let mut lit = [HuffCode::default(); 256];
    lit.copy_from_slice(&litlen_codes[..256]);
    let eob = litlen_codes[256];

    let d1 = dist_codes[0];
    let mut len_dist1 = [LenDist1Code::default(); 259];
    for sym_off in 0..29usize {
        let base = LEN_BASE[sym_off] as usize;
        let extra_bits = LEN_EXTRA[sym_off] as u32;
        let count = 1usize << extra_bits;
        let lc = litlen_codes[257 + sym_off];
        for e in 0..count {
            let length = base + e;
            if length <= 258 {
                let mut bits = lc.bits;
                let mut total_len = lc.len;
                if extra_bits > 0 {
                    bits |= (e as u64) << total_len;
                    total_len += extra_bits;
                }
                bits |= d1.bits << total_len;
                total_len += d1.len;
                len_dist1[length] = LenDist1Code {
                    bits,
                    len: total_len,
                };
            }
        }
    }

    let header_non_final = encode_dynamic_header(false, &litlen_lengths, &dist_lengths);
    let header_final = encode_dynamic_header(true, &litlen_lengths, &dist_lengths);

    PrecomputedTable {
        lit,
        eob,
        len_dist1,
        header_non_final,
        header_final,
    }
}

/// Static PNG-tuned `Filter::Sub` table for 8-bit RGBA images (exact Kraft sum = 32,768).
fn table_8bit() -> &'static PrecomputedTable {
    static TABLE: OnceLock<PrecomputedTable> = OnceLock::new();
    TABLE.get_or_init(|| {
        let mut l = [11u8; 286];
        l[0] = 2;
        l[1] = 4;
        l[255] = 4;
        l[2] = 5;
        l[254] = 5;
        for &s in &[3usize, 4, 252, 253] {
            l[s] = 6;
        }
        l[285] = 6; // len = 258 RLE
        l[5..=12].fill(7);
        l[244..=251].fill(7);
        l[13..=28].fill(8);
        l[228..=243].fill(8);
        l[29..=52].fill(9);
        l[204..=227].fill(9);
        l[53..=92].fill(10);
        l[164..=203].fill(10);
        l[257..=284].fill(10);
        l[256] = 11;
        build_precomputed_table(l)
    })
}

/// Static PNG-tuned `Filter::Sub` table for 16-bit RGBA images (exact Kraft sum = 32,768).
fn table_16bit() -> &'static PrecomputedTable {
    static TABLE: OnceLock<PrecomputedTable> = OnceLock::new();
    TABLE.get_or_init(|| {
        let mut l = [9u8; 286];
        l[0] = 2;
        l[1] = 4;
        l[255] = 4;
        l[2] = 6;
        l[254] = 6;
        l[285] = 6; // len = 258 RLE / zero-runs
        l[3..=6].fill(7);
        l[250..=253].fill(7);
        l[7..=13].fill(8);
        l[244..=249].fill(8);
        l[256] = 10;
        l[257] = 10;
        l[258] = 10;
        l[259..=284].fill(11);
        build_precomputed_table(l)
    })
}

/// Streaming single-strip RFC-1951 deflater that emits one PNG-tuned `BTYPE=10` block, supporting
/// both full filtered scanlines and O(1) bulk zero rows, plus clean RFC-1951 sync-flush for
/// lock-free parallel IDAT strip concatenation.
pub(crate) struct FastStripDeflater {
    table: &'static PrecomputedTable,
    out: Vec<u8>,
    row_scratch: Vec<u8>,
    bit_buf: u64,
    bit_cnt: u32,
    adler: u32,
    raw_len: usize,
    has_prev: bool,
    prev_byte: u8,
    is_last: bool,
}

impl FastStripDeflater {
    pub(crate) fn new(bit_depth: u8, is_first: bool, is_last: bool, cap_hint: usize) -> Self {
        let table = if bit_depth == 16 {
            table_16bit()
        } else {
            table_8bit()
        };
        let mut out = Vec::with_capacity(cap_hint.max(256));
        if is_first {
            // RFC 1950 zlib header: CM=8 (DEFLATE), CINFO=7 (32K window), FLEVEL=0, FCHECK=1
            out.extend_from_slice(&[0x78, 0x01]);
        }
        let (hdr_bytes, bit_buf, bit_cnt) = if is_last {
            &table.header_final
        } else {
            &table.header_non_final
        };
        out.extend_from_slice(hdr_bytes);
        Self {
            table,
            out,
            row_scratch: Vec::new(),
            bit_buf: *bit_buf,
            bit_cnt: *bit_cnt,
            adler: 1,
            raw_len: 0,
            has_prev: false,
            prev_byte: 0,
            is_last,
        }
    }

    #[inline(always)]
    fn push_bits(&mut self, bits: u64, len: u32) {
        self.bit_buf |= bits << self.bit_cnt;
        self.bit_cnt += len;
        if self.bit_cnt >= 32 {
            let lo = (self.bit_buf as u32).to_le_bytes();
            self.out.extend_from_slice(&lo);
            self.bit_buf >>= 32;
            self.bit_cnt -= 32;
        }
    }

    #[inline(always)]
    fn emit_dist1_run(&mut self, mut run: usize) {
        let c258 = self.table.len_dist1[258];
        // Pack 4 copies of `(len=258, dist=1)` (4 * 7 = 28 bits) per iteration for huge zero runs.
        let quad_bits = c258.bits
            | (c258.bits << c258.len)
            | (c258.bits << (c258.len * 2))
            | (c258.bits << (c258.len * 3));
        let quad_len = c258.len * 4;
        while run >= 258 * 4 {
            self.push_bits(quad_bits, quad_len);
            run -= 258 * 4;
        }
        while run >= 258 {
            self.push_bits(c258.bits, c258.len);
            run -= 258;
        }
        if run >= 3 {
            let c = self.table.len_dist1[run];
            self.push_bits(c.bits, c.len);
        } else {
            let lit = self.table.lit[self.prev_byte as usize];
            for _ in 0..run {
                self.push_bits(lit.bits, lit.len);
            }
        }
    }

    /// Emit `row_count` completely transparent (`0x00`) scanlines using PNG `Filter::None` (`0x00`)
    /// in O(`total_zeros / 1032`) bit writes and O(1) Adler-32 arithmetic — never touches a pixel buffer!
    pub(crate) fn write_zero_rows(&mut self, row_count: usize, filtered_row_len: usize) {
        let total = row_count.saturating_mul(filtered_row_len);
        if total == 0 {
            return;
        }
        self.adler = adler32_feed_zeros(self.adler, total);
        self.raw_len += total;
        let mut rem = total;
        if !self.has_prev || self.prev_byte != 0 {
            let c0 = self.table.lit[0];
            self.push_bits(c0.bits, c0.len);
            self.has_prev = true;
            self.prev_byte = 0;
            rem -= 1;
        }
        if rem > 0 {
            self.out.reserve((rem / 258) + 16);
            self.emit_dist1_run(rem);
        }
    }

    /// Compress one filtered PNG scanline (`[filter_byte, ...payload]`), updating Adler-32.
    /// Keeps `bit_buf`/`bit_cnt`/`pos` in CPU registers and writes straight into an L1-resident
    /// `row_scratch` slice before one bulk `extend_from_slice` per row (zero per-word Vec checks).
    pub(crate) fn write_filtered_row(&mut self, row: &[u8]) {
        if row.is_empty() {
            return;
        }
        self.adler = adler32_update(self.adler, row);
        self.raw_len += row.len();

        // Max output per byte is 11 bits (< 1.5 bytes/byte) plus 16 bytes safety margin.
        let max_out = row.len() + (row.len() >> 1) + 32;
        if self.row_scratch.len() < max_out {
            self.row_scratch.resize(max_out, 0);
        }

        let lit = &self.table.lit;
        let len_dist1 = &self.table.len_dist1;
        let c258 = len_dist1[258];
        let quad_bits = c258.bits
            | (c258.bits << c258.len)
            | (c258.bits << (c258.len * 2))
            | (c258.bits << (c258.len * 3));
        let quad_len = c258.len * 4;

        let dst = &mut self.row_scratch[..max_out];
        let mut bit_buf = self.bit_buf;
        let mut bit_cnt = self.bit_cnt;
        let mut has_prev = self.has_prev;
        let mut prev_byte = self.prev_byte;
        let mut pos = 0usize;

        macro_rules! flush32 {
            () => {
                if bit_cnt >= 32 {
                    let lo = (bit_buf as u32).to_le_bytes();
                    dst[pos] = lo[0];
                    dst[pos + 1] = lo[1];
                    dst[pos + 2] = lo[2];
                    dst[pos + 3] = lo[3];
                    pos += 4;
                    bit_buf >>= 32;
                    bit_cnt -= 32;
                }
            };
        }

        let n = row.len();
        let mut i = 0usize;

        while i < n {
            let b = row[i];
            if has_prev && b == prev_byte && i + 2 < n && row[i + 1] == b && row[i + 2] == b {
                let start = i;
                i += 3;
                let splat = u64::from_ne_bytes([b; 8]);
                while i + 8 <= n {
                    let word = u64::from_ne_bytes([
                        row[i],
                        row[i + 1],
                        row[i + 2],
                        row[i + 3],
                        row[i + 4],
                        row[i + 5],
                        row[i + 6],
                        row[i + 7],
                    ]);
                    let diff = word ^ splat;
                    if diff == 0 {
                        i += 8;
                    } else {
                        #[cfg(target_endian = "little")]
                        let matched = (diff.trailing_zeros() / 8) as usize;
                        #[cfg(target_endian = "big")]
                        let matched = (diff.leading_zeros() / 8) as usize;
                        i += matched;
                        break;
                    }
                }
                while i < n && row[i] == b {
                    i += 1;
                }
                let mut run = i - start;
                while run >= 258 * 4 {
                    bit_buf |= quad_bits << bit_cnt;
                    bit_cnt += quad_len;
                    flush32!();
                    run -= 258 * 4;
                }
                while run >= 258 {
                    bit_buf |= c258.bits << bit_cnt;
                    bit_cnt += c258.len;
                    flush32!();
                    run -= 258;
                }
                if run >= 3 {
                    let c = len_dist1[run];
                    bit_buf |= c.bits << bit_cnt;
                    bit_cnt += c.len;
                    flush32!();
                } else {
                    let c = lit[prev_byte as usize];
                    for _ in 0..run {
                        bit_buf |= c.bits << bit_cnt;
                        bit_cnt += c.len;
                        flush32!();
                    }
                }
                continue;
            }

            if i + 4 <= n {
                let b0 = b;
                let b1 = row[i + 1];
                let b2 = row[i + 2];
                let b3 = row[i + 3];
                if !(b0 == b1 && b1 == b2) && !(b1 == b2 && b2 == b3) {
                    let c0 = lit[b0 as usize];
                    let c1 = lit[b1 as usize];
                    let c2 = lit[b2 as usize];
                    let c3 = lit[b3 as usize];
                    bit_buf |= (c0.bits | (c1.bits << c0.len)) << bit_cnt;
                    bit_cnt += c0.len + c1.len;
                    flush32!();
                    bit_buf |= (c2.bits | (c3.bits << c2.len)) << bit_cnt;
                    bit_cnt += c2.len + c3.len;
                    flush32!();
                    has_prev = true;
                    prev_byte = b3;
                    i += 4;
                    continue;
                }
            }

            let c = lit[b as usize];
            bit_buf |= c.bits << bit_cnt;
            bit_cnt += c.len;
            flush32!();
            has_prev = true;
            prev_byte = b;
            i += 1;
        }

        self.bit_buf = bit_buf;
        self.bit_cnt = bit_cnt;
        self.has_prev = has_prev;
        self.prev_byte = prev_byte;
        self.out.extend_from_slice(&self.row_scratch[..pos]);
    }

    /// Finalize this strip (`BFINAL=1` pad for the final strip, or RFC-1951 byte-aligned empty
    /// stored block `00 00 FF FF` for non-final strips) and return `(payload, adler, raw_len)`.
    pub(crate) fn finish(mut self) -> (Vec<u8>, u32, usize) {
        let eob = self.table.eob;
        self.push_bits(eob.bits, eob.len);
        if !self.is_last {
            // Emit 3-bit stored-block header (BFINAL=0, BTYPE=00) and byte-align.
            self.push_bits(0, 3);
        }
        while self.bit_cnt >= 8 {
            self.out.push((self.bit_buf & 0xFF) as u8);
            self.bit_buf >>= 8;
            self.bit_cnt -= 8;
        }
        if self.bit_cnt > 0 {
            self.out.push((self.bit_buf & 0xFF) as u8);
            self.bit_buf = 0;
            self.bit_cnt = 0;
        }
        if !self.is_last {
            // Empty stored block length = 0, nlen = 0xFFFF -> byte-aligned sync point.
            self.out.extend_from_slice(&[0x00, 0x00, 0xFF, 0xFF]);
        }
        (self.out, self.adler, self.raw_len)
    }
}

#[cfg(test)]
mod tests {
    use std::io::Read;

    use flate2::read::ZlibDecoder;

    use super::*;

    fn decode_zlib(bytes: &[u8]) -> Vec<u8> {
        let mut dec = ZlibDecoder::new(bytes);
        let mut out = Vec::new();
        dec.read_to_end(&mut out)
            .expect("valid RFC-1950/1951 stream");
        out
    }

    #[test]
    fn fast_deflate_roundtrips_single_and_multi_strip_8bit_and_16bit() {
        for bit_depth in [8u8, 16u8] {
            let row_len = 257usize;
            let mut expected = Vec::new();
            let mut stream = Vec::new();
            let mut adler = 1u32;

            // 3 concatenated strips: mixed data, bulk zero rows, pseudo-random noise
            for strip_idx in 0..3 {
                let is_first = strip_idx == 0;
                let is_last = strip_idx == 2;
                let mut d = FastStripDeflater::new(bit_depth, is_first, is_last, 1024);
                match strip_idx {
                    0 => {
                        for r in 0..17u8 {
                            let mut row = vec![0u8; row_len];
                            row[0] = 1;
                            for (x, slot) in row.iter_mut().enumerate().skip(1) {
                                *slot = if x % 4 == 0 {
                                    0
                                } else {
                                    r.wrapping_add((x as u8).wrapping_mul(3))
                                };
                            }
                            expected.extend_from_slice(&row);
                            d.write_filtered_row(&row);
                        }
                    }
                    1 => {
                        d.write_zero_rows(12, row_len);
                        expected.resize(expected.len() + 12 * row_len, 0);
                    }
                    _ => {
                        let mut rng = 0x1234_5678_9ABC_DEF0u64;
                        for _ in 0..19 {
                            let mut row = vec![0u8; row_len];
                            for b in &mut row {
                                rng = rng.wrapping_mul(6364136223846793005).wrapping_add(1);
                                *b = (rng >> 56) as u8;
                            }
                            expected.extend_from_slice(&row);
                            d.write_filtered_row(&row);
                        }
                    }
                }
                let (payload, strip_adler, strip_len) = d.finish();
                stream.extend_from_slice(&payload);
                adler = if is_first {
                    strip_adler
                } else {
                    adler32_combine(adler, strip_adler, strip_len)
                };
            }
            stream.extend_from_slice(&adler.to_be_bytes());

            let decoded = decode_zlib(&stream);
            assert_eq!(decoded, expected, "bit_depth={bit_depth} mismatch");
        }
    }

    #[test]
    fn adler32_feed_zeros_matches_simd_adler32() {
        let prefix = b"hello world 12345";
        let mut h = simd_adler32::Adler32::new();
        h.write(prefix);
        let a0 = h.finish();

        for &n in &[0usize, 1, 7, 258, 4097, 65521, 131_077] {
            let mut h2 = simd_adler32::Adler32::from_checksum(a0);
            h2.write(&vec![0u8; n]);
            assert_eq!(adler32_feed_zeros(a0, n), h2.finish(), "n={n}");
        }
    }
}
