// SPDX-License-Identifier: Apache-2.0
//! Checked AArch64 programs and specialised MEN routing policies.
//! Verified bytes remain data on every host. No JIT or host system calls.
#![forbid(unsafe_code)]

mod hex;
pub use hex::parse_hex;
pub mod program;
mod route;
pub use route::RouteProgram;
const SIZE: usize = 16;
const WORD: usize = 4;

/// Immutable, fully verified four-instruction A64 leaf. All constructors verify.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Leaf {
    image: [u8; SIZE],
    weight: u16,
}

// Only the 16-bit immediate of MOVZ X3, #weight, LSL #0 may vary.
fn movz(weight: u16) -> [u8; WORD] {
    (0xd280_0003 | (u32::from(weight) << 5)).to_le_bytes()
}

// First check: decode the four little-endian instruction words. Require 64-bit
// register operands in the specified order, no shifts, no subtraction and RET X30.
fn decode(image: &[u8; SIZE]) -> Result<u16, String> {
    let word = |i: usize| u32::from_le_bytes(image[i..i + WORD].try_into().unwrap());
    let field = |v: u32, shift: u32| (v >> shift) & 31;
    let dest = |v| field(v, 0);
    let source = |v| field(v, 5);
    let other = |v| field(v, 16);

    let mov = word(0);
    if mov >> 21 != 0b110_1001_0100 || dest(mov) != 3 {
        return Err("invalid-movz".into());
    }
    let madd = word(4);
    if madd & 0xffe0_8000 != 0x9b00_0000
        || [dest(madd), source(madd), other(madd), field(madd, 10)] != [0, 1, 3, 0]
    {
        return Err("invalid-madd".into());
    }
    let add = word(8);
    if add & 0xffe0_fc00 != 0x8b00_0000 || [dest(add), source(add), other(add)] != [0, 0, 2] {
        return Err("invalid-add".into());
    }
    let ret = word(12);
    if ret & 0xffff_fc1f != 0xd65f_0000 || source(ret) != 30 {
        return Err("invalid-ret".into());
    }
    Ok((mov >> 5) as u16)
}

// Independent byte-level oracle. The fixed suffix comes directly from Clang
// assembly of the reference function. This path does not use word masks, field
// extraction, or the encoder. Compare all bits except the immediate, then
// reconstruct that immediate from the three bytes which contain it.
fn oracle(image: &[u8; SIZE]) -> Result<u16, String> {
    let [lo, mid, hi, opcode, tail @ ..] = *image;
    if opcode != 0xd2
        || hi / 32 != 4
        || lo % 32 != 3
        || tail != [0x20, 0, 3, 0x9b, 0, 0, 2, 0x8b, 0xc0, 3, 0x5f, 0xd6]
    {
        return Err("oracle-failed".into());
    }
    Ok(u16::from(lo / 32) + 8 * u16::from(mid) + 2048 * u16::from(hi % 32))
}

impl Leaf {
    /// Produce a weight candidate in the sole declared edit slot.
    pub fn new(weight: u16) -> Result<Self, String> {
        let mut image = [0; SIZE];
        for (chunk, word) in image.as_chunks_mut::<4>().0.iter_mut().zip([
            movz(weight),
            0x9b03_0020_u32.to_le_bytes(),
            0x8b02_0000_u32.to_le_bytes(),
            0xd65f_03c0_u32.to_le_bytes(),
        ]) {
            chunk.copy_from_slice(&word);
        }
        Self::verify(&image)
    }

    /// No data outside the declared instruction stream is accepted.
    pub fn verify(bytes: &[u8]) -> Result<Self, String> {
        let image: [u8; SIZE] = bytes.try_into().map_err(|_| "bad-length")?;
        let weight = decode(&image)?;
        if oracle(&image)? != weight {
            return Err("decoder-disagreement".into());
        }
        if !(1..=6000).contains(&weight) {
            return Err("weight-out-of-range".into());
        }
        Ok(Self { image, weight })
    }

    pub fn weight(&self) -> u16 {
        self.weight
    }

    pub fn bytes(&self) -> &[u8] {
        &self.image
    }

    pub fn from_hex(view: &str) -> Result<Self, String> {
        Self::verify(&hex::parse(view)?)
    }

    pub fn to_hex(&self) -> String {
        hex::render(&self.image)
    }

    /// Rust port of Vercel Labs zerolang 02fe899, src/cli/commands.ts editCommand.
    /// Changes: compare the complete current image in place of a digest. The only
    /// range is a single four-byte instruction at offset zero. Return a verified
    /// candidate without modifying or publishing the caller's active revision.
    pub fn replace(
        &self,
        base: &[u8],
        offset: usize,
        expected: &[u8],
        new: &[u8],
    ) -> Result<Self, String> {
        if base != self.image {
            return Err("stale-base".into());
        }
        if expected.len() != new.len() || new.len() != WORD || offset != 0 {
            return Err("capacity-overflow".into());
        }
        let end = offset + new.len();
        if self.image[offset..end] != *expected {
            return Err("expected-mismatch".into());
        }
        let mut next = self.image;
        next[offset..end].copy_from_slice(new);
        if next[end..] != self.image[end..] {
            return Err("outside-span-changed".into());
        }
        Self::verify(&next)
    }

    pub fn edit(&self, weight: u16) -> Result<Self, String> {
        self.replace(self.bytes(), 0, &self.image[..WORD], &movz(weight))
    }

    /// Evaluate the sole accepted AArch64 program. Decoding and validation are
    /// done once. Use A64 modulo-2^64 arithmetic even in debug builds.
    #[inline]
    pub fn evaluate(&self, rtt_us: u64, active: u64, loss_penalty_us: u64) -> u64 {
        let x3 = u64::from(self.weight); // MOVZ X3, #weight
        let x0 = active.wrapping_mul(x3).wrapping_add(rtt_us); // MADD X0, X1, X3, X0
        x0.wrapping_add(loss_penalty_us) // ADD X0, X0, X2 and RET
    }
}
