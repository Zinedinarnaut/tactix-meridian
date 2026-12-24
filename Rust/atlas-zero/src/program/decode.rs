// SPDX-License-Identifier: Apache-2.0
//! Two independent checks of the restricted A64 vocabulary. Inspired by
//! Vercel Labs zerolang 02fe899 src/verify/cross-check.ts. New ARM rules.
//! Equality compares every operand, including immediate and branch target.
use super::{
    Alu::*,
    Insn::{self, *},
};

/// First decoder uses instruction-class masks and little-endian bit fields.
fn decode_word(word: u32) -> Option<Insn> {
    let field = |bits: u32| ((word >> bits) & 31) as u8;
    let (d, n, m) = (field(0), field(5), field(16));
    let wide = (word >> 5) as u16;
    let shift = ((word >> 21) & 3) as u8 * 16;
    match word & 0xff80_0000 {
        0xd280_0000 => return Some(MovZ(d, wide, shift)),
        0xf280_0000 => return Some(MovK(d, wide, shift)),
        _ => {}
    }
    let imm12 = ((word >> 10) & 0xfff) as u16;
    match word & 0xffc0_0000 {
        0x9100_0000 if n != 31 => return Some(Imm(Add, d, n, imm12)),
        0xd100_0000 if n != 31 => return Some(Imm(Sub, d, n, imm12)),
        0xd340_0000 => {
            let rotate = ((word >> 16) & 63) as u8;
            let end = ((word >> 10) & 63) as u8;
            return if end == 63 {
                Some(Lsr(d, n, rotate))
            } else if end + 1 == rotate {
                Some(Lsl(d, n, 64 - rotate))
            } else {
                None
            };
        }
        _ => {}
    }
    // Unshifted register operations and UDIV.
    match word & 0xffe0_fc00 {
        0x8b00_0000 => return Some(Reg(Add, d, n, m)),
        0xcb00_0000 => return Some(Reg(Sub, d, n, m)),
        0x8a00_0000 => return Some(Reg(And, d, n, m)),
        0xaa00_0000 => return Some(Reg(Orr, d, n, m)),
        0xca00_0000 => return Some(Reg(Eor, d, n, m)),
        0x9ac0_0800 => return Some(Reg(Udiv, d, n, m)),
        _ => {}
    }
    if word & 0xffe0_8000 == 0x9b00_0000 {
        return Some(Madd(d, n, m, field(10)));
    }
    // The input register, extension, shift and index are fixed.
    if word & 0xffff_ffe0 == 0x3862_6800 {
        return Some(Load(d));
    }
    let delta = ((word << 8) as i32) >> 13;
    match word & 0xff00_001f {
        0xb400_0001 => return Some(Cbz(delta)),
        0x5400_0003 => return Some(Blo(delta)),
        _ => {}
    }
    match word {
        0xeb01_005f => Some(Cmp),
        0xd65f_03c0 => Some(Ret),
        _ => None,
    }
}

/// Second decoder matches byte patterns, then reconstructs operands from
/// independent byte slices. No instruction masks, encoder or word decoder.
fn oracle([lo, b, c, hi]: [u8; 4]) -> Option<Insn> {
    let d = lo % 32;
    let n = lo / 32 + (b % 4) * 8;
    let m = c % 32;
    match hi {
        0xd2 | 0xf2 if c >= 128 => {
            let value = u16::from(lo / 32) + 8 * u16::from(b) + 2048 * u16::from(m);
            let shift = (c - 128) / 32 * 16;
            Some(if hi == 0xd2 {
                MovZ(d, value, shift)
            } else {
                MovK(d, value, shift)
            })
        }
        0x91 | 0xd1 if c < 64 && n != 31 => {
            let value = u16::from(b / 4) + u16::from(c) * 64;
            Some(Imm(if hi == 0x91 { Add } else { Sub }, d, n, value))
        }
        0xd3 if (64..128).contains(&c) && b >= 252 => Some(Lsr(d, n, c - 64)),
        0xd3 if (65..128).contains(&c) && b / 4 == c - 65 => Some(Lsl(d, n, 128 - c)),
        0x9b if c < 32 && b < 128 => Some(Madd(d, n, m, b / 4)),
        0x9a if (192..224).contains(&c) && (8..12).contains(&b) => Some(Reg(Udiv, d, n, m)),
        0x38 if lo < 32 && b == 0x68 && c == 0x62 => Some(Load(d)),
        0xeb if [lo, b, c] == [0x5f, 0, 1] => Some(Cmp),
        0xd6 if [lo, b, c] == [0xc0, 3, 0x5f] => Some(Ret),
        0xb4 | 0x54 => {
            let delta = i32::from(lo / 32) + i32::from(b) * 8 + i32::from(c as i8) * 2048;
            match (hi, d) {
                (0xb4, 1) => Some(Cbz(delta)),
                (0x54, 3) => Some(Blo(delta)),
                _ => None,
            }
        }
        _ if c < 32 && b < 4 => {
            let kind = match hi {
                0xaa => Orr,
                0x8a => And,
                0xca => Eor,
                0x8b => Add,
                0xcb => Sub,
                _ => return None,
            };
            Some(Reg(kind, d, n, m))
        }
        _ => None,
    }
}

pub(super) fn checked(image: &[u8]) -> Result<Vec<Insn>, String> {
    let (words, tail) = image.as_chunks::<4>();
    if words.is_empty() || !tail.is_empty() || image.len() > 128 {
        return Err("bad-length".into());
    }
    words
        .iter()
        .enumerate()
        .map(|(index, &bytes)| {
            let offset = index * 4;
            match (decode_word(u32::from_le_bytes(bytes)), oracle(bytes)) {
                (Some(a), Some(b)) if a == b => Ok(a),
                (None, None) => Err(format!("unsupported-instruction at {offset}")),
                _ => Err(format!("decoder-disagreement at {offset}")),
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn independent_decoders_agree_on_perturbed_and_generated_words() {
        let compare =
            |word: u32| assert_eq!(decode_word(word), oracle(word.to_le_bytes()), "{word:08x}");
        for seed in [
            0x9b030020, 0xd2809603, 0xf2a01fef, 0x38626804, 0xb40000c1, 0x54ffff83, 0xeb01005f,
            0xd65f03c0, 0x8b040063, 0x8a0f000c, 0xaa02002d, 0xca0d018e, 0xd13ffdc0, 0x913ffc00,
            0xcb020000, 0xd37be800, 0xd343fc00, 0x9ac10800,
        ] {
            compare(seed);
            for bit in 0..32 {
                compare(seed ^ (1 << bit));
            }
        }
        let mut word = 0x2303110cu32;
        for _ in 0..100_000 {
            word ^= word << 13;
            word ^= word >> 17;
            word ^= word << 5;
            compare(word);
        }
    }
}
