// SPDX-License-Identifier: Apache-2.0
//! Small A64 data-processing programs. Verify all instruction words and
//! control flow before interpreting. Image and input bytes always remain data.
//!
//! `run` starts with x0 = 0 (input base), x1 = byte length, x2 = 0 (index).
//! `run_registers` accepts three raw arguments for scalar programs only.
//! See PROGRAM.md for the instruction profile and counted-loop contract.
#![forbid(unsafe_code)]
mod check;
mod decode;

use std::fmt::Write;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Alu {
    Add,
    Sub,
    And,
    Orr,
    Eor,
    Udiv,
}

impl Alu {
    fn eval(self, a: u64, b: u64) -> u64 {
        match self {
            Self::Add => a.wrapping_add(b),
            Self::Sub => a.wrapping_sub(b),
            Self::And => a & b,
            Self::Orr => a | b,
            Self::Eor => a ^ b,
            Self::Udiv => a.checked_div(b).unwrap_or(0), // A64 UDIV returns 0 on a zero divisor.
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Insn {
    MovZ(u8, u16, u8),
    MovK(u8, u16, u8),
    Reg(Alu, u8, u8, u8),
    Imm(Alu, u8, u8, u16),
    Madd(u8, u8, u8, u8),
    Lsl(u8, u8, u8),
    Lsr(u8, u8, u8),
    Load(u8),
    Cbz(i32),
    Cmp,
    Blo(i32),
    Ret,
}

impl Insn {
    fn describe(self, pc: usize) -> String {
        use Insn::*;
        let x = |r| {
            if r == 31 {
                String::from("xzr")
            } else {
                format!("x{r}")
            }
        };
        let target = |delta: i32| (pc as i32 + delta) * 4;
        match self {
            MovZ(d, v, s) => format!("movz x{d}, #{v}, lsl #{s}"),
            MovK(d, v, s) => format!("movk x{d}, #{v}, lsl #{s}"),
            Reg(op, d, n, m) => format!("{op:?} x{d}, {}, {}", x(n), x(m)),
            Imm(op, d, n, v) => format!("{op:?} x{d}, x{n}, #{v}"),
            Madd(d, n, m, a) => format!("madd x{d}, {}, {}, {}", x(n), x(m), x(a)),
            Lsl(d, n, s) => format!("lsl x{d}, {}, #{s}", x(n)),
            Lsr(d, n, s) => format!("lsr x{d}, {}, #{s}", x(n)),
            Load(d) => format!("ldrb w{d}, [x0, x2]"),
            Cbz(delta) => format!("cbz x1, 0x{:04x}", target(delta)),
            Cmp => "cmp x2, x1".into(),
            Blo(delta) => format!("b.lo 0x{:04x}", target(delta)),
            Ret => "ret".into(),
        }
        .to_ascii_lowercase()
    }
}

/// A verified AArch64 program. Instructions cannot change after verification.
#[derive(Clone, Debug)]
pub struct Program {
    image: Box<[u8]>,
    code: Box<[Insn]>,
    uses_input: bool,
}

impl Program {
    /// Accept one to 32 little-endian words ending in a single RET X30.
    pub fn verify(image: &[u8]) -> Result<Self, String> {
        let code = decode::checked(image)?;
        let uses_input = check::validate(&code)?;
        Ok(Self {
            image: image.into(),
            code: code.into(),
            uses_input,
        })
    }

    /// Return the exact bytes with decorative offsets and instruction comments.
    pub fn disassemble(&self) -> String {
        let mut text = String::new();
        for (i, op) in self.code.iter().enumerate() {
            let [a, b, c, d] = self.image.as_chunks::<4>().0[i];
            writeln!(
                text,
                "{:04x}: {a:02x} {b:02x} {c:02x} {d:02x} ; {}",
                i * 4,
                op.describe(i)
            )
            .unwrap();
        }
        text
    }

    /// One step for each executed instruction, including conditional branches
    /// and the final return. No allocation depends on the supplied budget.
    pub fn run(&self, input: &[u8], max_steps: u64) -> Result<u64, String> {
        if input.len() > 4096 {
            return Err("input-too-large".into());
        }
        self.execute([0, input.len() as u64, 0], input, max_steps)
    }

    /// Non-memory ABI. A caller cannot supply an unchecked base, length or
    /// index to a byte-processing program.
    pub fn run_registers(&self, inputs: [u64; 3], max_steps: u64) -> Result<u64, String> {
        if self.uses_input {
            return Err("byte-input-required".into());
        }
        self.execute(inputs, &[], max_steps)
    }

    fn execute(&self, inputs: [u64; 3], input: &[u8], mut budget: u64) -> Result<u64, String> {
        use Insn::*;
        let mut regs = [0u64; 32];
        regs[..3].copy_from_slice(&inputs);
        let mut pc = 0usize;
        let mut lower = false;
        while let Some(&op) = self.code.get(pc) {
            if budget == 0 {
                return Err("step-limit".into());
            }
            budget -= 1;
            let x = |n: u8| regs[n as usize];
            let (dest, value) = match op {
                MovZ(d, v, s) => (d, u64::from(v) << s),
                MovK(d, v, s) => (d, (x(d) & !(0xffffu64 << s)) | (u64::from(v) << s)),
                Reg(alu, d, n, m) => (d, alu.eval(x(n), x(m))),
                Imm(alu, d, n, v) => (d, alu.eval(x(n), u64::from(v))),
                Madd(d, n, m, a) => (d, x(n).wrapping_mul(x(m)).wrapping_add(x(a))),
                Lsl(d, n, s) => (d, x(n) << s),
                Lsr(d, n, s) => (d, x(n) >> s),
                Load(d) => {
                    // Independent runtime check in addition to the loop proof.
                    if x(0) != 0 || x(1) != input.len() as u64 || x(2) >= x(1) {
                        return Err("out-of-bounds".into());
                    }
                    (d, u64::from(input[x(2) as usize]))
                }
                Cmp => {
                    lower = x(2) < x(1);
                    pc += 1;
                    continue;
                }
                Cbz(delta) | Blo(delta) => {
                    let taken = if matches!(op, Cbz(_)) {
                        x(1) == 0
                    } else {
                        lower
                    };
                    pc = pc
                        .checked_add_signed(if taken { delta as isize } else { 1 })
                        .ok_or("branch-out-of-range")?;
                    continue;
                }
                Ret => return Ok(x(0)),
            };
            regs[dest as usize] = value;
            pc += 1;
        }
        Err("missing-return".into())
    }
}
