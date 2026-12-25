//! Shared UTF-16 LE → UTF-8 conversion for ODBC wide-text cells.
//!
//! Drivers deliver `NVARCHAR` / `WVARCHAR` via `SQL_C_WCHAR` as UTF-16 LE.
//! The hot path below keeps the historical `String::from_utf16_lossy`
//! semantics (unpaired surrogates → U+FFFD) while short-circuiting the
//! common ASCII-only case that never needs a UTF-16 decoder.

use crate::protocol::CellBytes;

/// Convert a UTF-16 LE slice to UTF-8 bytes.
///
/// ASCII-only input (every code unit `< 0x80`) is copied in a single pass
/// without allocating an intermediate `String`. Mixed / non-ASCII input
/// falls back to [`String::from_utf16_lossy`] so unpaired surrogates still
/// become U+FFFD — matching the legacy cell-reader contract.
#[inline]
pub fn wide_text_to_utf8_vec(wide: &[u16]) -> Vec<u8> {
    if is_ascii_wide(wide) {
        let mut out = Vec::with_capacity(wide.len());
        out.extend(wide.iter().map(|&u| u as u8));
        out
    } else {
        String::from_utf16_lossy(wide).into_bytes()
    }
}

/// Same as [`wide_text_to_utf8_vec`] but returns [`CellBytes`] so short
/// ASCII values (≤ 8 bytes) stay inline in `SmallVec<[u8; 8]>`. Non-ASCII
/// inputs of up to two code units also avoid an intermediate allocation.
#[inline]
pub fn wide_text_to_utf8_bytes(wide: &[u16]) -> CellBytes {
    if is_ascii_wide(wide) {
        if wide.len() >= 64 {
            let bytes: Vec<u8> = wide.iter().map(|&unit| unit as u8).collect();
            return CellBytes::from_vec(bytes);
        }
        let mut cell = CellBytes::with_capacity(wide.len());
        cell.extend(wide.iter().map(|&u| u as u8));
        cell
    } else if wide.len() <= 2 {
        // Two UTF-16 units need at most six UTF-8 bytes, even when both
        // become replacement characters, so the result always fits inline.
        let mut cell = CellBytes::new();
        let mut encoded = [0; 4];
        for decoded in char::decode_utf16(wide.iter().copied()) {
            let character = decoded.unwrap_or(char::REPLACEMENT_CHARACTER);
            cell.extend_from_slice(character.encode_utf8(&mut encoded).as_bytes());
        }
        cell
    } else {
        String::from_utf16_lossy(wide).into_bytes().into()
    }
}

#[inline]
pub(crate) fn is_ascii_wide(wide: &[u16]) -> bool {
    if wide.len() >= 64 {
        if wide[0] >= 128 {
            return false;
        }
        let mut blocks = wide.chunks_exact(32);
        // OR preserves every high bit and lets LLVM vectorize each block.
        if blocks.any(|block| block.iter().fold(0u16, |mask, unit| mask | unit) >= 128) {
            return false;
        }
        return blocks.remainder().iter().all(|&unit| unit < 128);
    }
    wide.iter().all(|&u| u < 0x80)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ascii_fast_path_matches_lossy() {
        let wide: Vec<u16> = b"Hello, world!".iter().map(|&b| u16::from(b)).collect();
        assert_eq!(
            wide_text_to_utf8_vec(&wide),
            String::from_utf16_lossy(&wide).into_bytes()
        );
        assert_eq!(wide_text_to_utf8_bytes(&wide).as_slice(), b"Hello, world!");
    }

    #[test]
    fn short_ascii_stays_inline_in_cell_bytes() {
        let wide = [b'H' as u16, b'i' as u16];
        let cell = wide_text_to_utf8_bytes(&wide);
        assert_eq!(cell.as_slice(), b"Hi");
        assert!(!cell.spilled());
    }

    #[test]
    fn cjk_matches_lossy_round_trip() {
        let wide: Vec<u16> = "你好".encode_utf16().collect();
        assert_eq!(wide_text_to_utf8_vec(&wide), "你好".as_bytes());
        assert_eq!(wide_text_to_utf8_bytes(&wide).as_slice(), "你好".as_bytes());
    }

    #[test]
    fn unpaired_surrogate_becomes_replacement_char() {
        let out = wide_text_to_utf8_vec(&[0xD800]);
        assert_eq!(out, "\u{FFFD}".as_bytes());
    }

    #[test]
    fn empty_slice_is_empty_utf8() {
        assert!(wide_text_to_utf8_vec(&[]).is_empty());
        assert!(wide_text_to_utf8_bytes(&[]).is_empty());
    }

    #[test]
    fn large_text_preserves_every_byte_across_the_heap_path_boundary() {
        for len in [63, 64, 65, 512, 4096] {
            let mut wide: Vec<u16> = (0..len).map(|i| (i % 128) as u16).collect();
            for last in [0x7f, 0x80, 0x4f60, 0xd800] {
                wide[len - 1] = last;
                assert_eq!(
                    wide_text_to_utf8_bytes(&wide).as_slice(),
                    String::from_utf16_lossy(&wide).as_bytes()
                );
            }
        }
    }

    #[test]
    fn non_ascii_in_any_lane_uses_lossy_utf16_decoding() {
        let mut wide = [65; 99];
        for i in 0..wide.len() {
            wide[i] = 0xd800;
            let expected = String::from_utf16_lossy(&wide);
            assert_eq!(wide_text_to_utf8_vec(&wide), expected.as_bytes());
            assert_eq!(
                wide_text_to_utf8_bytes(&wide).as_slice(),
                expected.as_bytes()
            );
            wide[i] = 65;
        }
    }

    #[test]
    fn latin1_above_ascii_uses_lossy_path() {
        // U+00E9 LATIN SMALL LETTER E WITH ACUTE — not ASCII fast-path.
        let wide = [0x00E9u16];
        assert_eq!(wide_text_to_utf8_vec(&wide), "é".as_bytes());
    }

    #[test]
    fn should_match_lossy_conversion_for_every_single_utf16_unit() {
        for unit in 0..=u16::MAX {
            let wide = [unit];
            let expected = String::from_utf16_lossy(&wide);
            let actual = wide_text_to_utf8_bytes(&wide);
            assert_eq!(actual.as_slice(), expected.as_bytes(), "unit {unit:#x}");
            assert!(!actual.spilled(), "single-unit text fits inline");
        }
    }

    #[test]
    fn should_preserve_utf16_pair_boundaries_and_replacement_semantics() {
        let units = [
            0, 0x41, 0x7f, 0x80, 0x7ff, 0x800, 0xd7ff, 0xd800, 0xdbff, 0xdc00, 0xdfff, 0xe000,
            0xffff,
        ];
        for first in units {
            for second in units {
                let wide = [first, second];
                let actual = wide_text_to_utf8_bytes(&wide);
                assert_eq!(
                    actual.as_slice(),
                    String::from_utf16_lossy(&wide).as_bytes()
                );
                assert!(!actual.spilled(), "two UTF-16 units use at most six bytes");
            }
        }
    }
}
