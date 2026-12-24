// SPDX-License-Identifier: Apache-2.0
//! A specialised, independently checked entry point for MEN. General programs
//! never enter the network process. Only the two MOVZ immediates may change.
use crate::program::Program;

const LENGTH: usize = 28;
// Apple Clang A64, little endian, with both MOVZ immediates cleared.
const TEMPLATE: [u8; LENGTH] = [
    3, 0, 128, 210, 32, 0, 3, 155, 4, 0, 128, 210, 66, 124, 4, 155, 66, 252, 66, 211, 0, 0, 2, 139,
    192, 3, 95, 214,
];

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct RouteProgram {
    image: [u8; LENGTH],
    weight: u16,
    quarters: u16,
}

fn write_value(image: &mut [u8; LENGTH], offset: usize, value: u16) {
    let reg = if offset == 0 { 3 } else { 4 };
    let word = 0xd280_0000 | (u32::from(value) << 5) | reg;
    image[offset..offset + 4].copy_from_slice(&word.to_le_bytes());
}

impl RouteProgram {
    pub fn new(weight: u16) -> Result<Self, String> {
        Self::from_weights(weight, 4)
    }

    pub fn from_weights(weight: u16, quarters: u16) -> Result<Self, String> {
        let mut image = TEMPLATE;
        write_value(&mut image, 0, weight);
        write_value(&mut image, 8, quarters);
        Self::verify(&image)
    }

    pub fn verify(bytes: &[u8]) -> Result<Self, String> {
        let image: [u8; LENGTH] = bytes.try_into().map_err(|_| "wrong routing length")?;
        let mut fixed = image;
        let mut read = |i: usize| {
            let v = (u16::from(image[i] >> 5))
                | u16::from(image[i + 1]) << 3
                | u16::from(image[i + 2] & 31) << 11;
            fixed[i] &= 31;
            fixed[i + 1] = 0;
            fixed[i + 2] &= 224;
            v
        };
        let weight = read(0);
        let quarters = read(8);
        if fixed != TEMPLATE || !(1..=6000).contains(&weight) || !(2..=8).contains(&quarters) {
            return Err("invalid routing profile".into());
        }
        let program = Program::verify(&image)?;
        let policy = Self {
            image,
            weight,
            quarters,
        };
        // Exercise rounding and the full-width arithmetic independently of
        // the fast path. No interpreted instructions on the request path.
        for inputs in [
            [0, 1, 0],
            [0, 0, 4],
            [31, 15, 57],
            [10_000_000, 1024, 400_000],
            [u64::MAX, 7, u64::MAX],
        ] {
            if program.run_registers(inputs, 7)? != policy.evaluate(inputs[0], inputs[1], inputs[2])
            {
                return Err("routing evaluator disagreement".into());
            }
        }
        Ok(policy)
    }

    pub fn bytes(&self) -> &[u8; LENGTH] {
        &self.image
    }
    pub fn weight(&self) -> u16 {
        self.weight
    }
    pub fn loss_quarters(&self) -> u16 {
        self.quarters
    }

    pub fn edit(&self, weight: u16) -> Result<Self, String> {
        let mut image = self.image;
        write_value(&mut image, 0, weight);
        Self::verify(&image)
    }

    pub fn with_loss(&self, quarters: u16) -> Result<Self, String> {
        let mut image = self.image;
        write_value(&mut image, 8, quarters);
        Self::verify(&image)
    }

    #[inline]
    pub fn evaluate(&self, rtt: u64, active: u64, loss: u64) -> u64 {
        rtt.wrapping_add(active.wrapping_mul(u64::from(self.weight)))
            .wrapping_add(loss.wrapping_mul(u64::from(self.quarters)) >> 2)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_two_bounded_immediates_are_editable() {
        let p = RouteProgram::new(1200).unwrap();
        let clang = crate::parse_hex(
            "039680d22000039b840080d2427c049b42fc42d30000028bc0035fd6",
            28,
        )
        .unwrap();
        assert_eq!(p.bytes().as_slice(), clang);
        for bit in 0..LENGTH * 8 {
            if (5..21).contains(&bit) || (69..85).contains(&bit) {
                continue;
            }
            let mut bad = *p.bytes();
            bad[bit / 8] ^= 1 << (bit % 8);
            assert!(RouteProgram::verify(&bad).is_err(), "bit {bit}");
        }
        for q in [0, 1, 9, 65535] {
            assert!(p.with_loss(q).is_err());
        }
        for w in [0, 6001, 65535] {
            assert!(p.edit(w).is_err());
        }
        for q in 2..=8 {
            let trial = p.edit(150).unwrap().with_loss(q).unwrap();
            assert_eq!(trial.evaluate(2000, 6, 101), 2900 + 101 * u64::from(q) / 4);
            assert_eq!(trial.weight(), 150);
        }
        assert_eq!(p.evaluate(2000, 6, 101), 9301);
    }
}
