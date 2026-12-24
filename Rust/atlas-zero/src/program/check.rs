// SPDX-License-Identifier: Apache-2.0
//! Adapted from zerolang 02fe899 src/verify/{cfg,loops}.ts. Fixed-width A64
//! boundaries and exactly one canonical loop let us replace the general
//! graph and interval analysis with straight-line proofs for three blocks.
use super::{
    Alu::Add,
    Insn::{self, *},
};

const ENTRY: u32 = (1 << 0) | (1 << 1) | (1 << 2) | (1 << 31);

/// Register 31 is XZR only where explicitly allowed by the decoders. The
/// nonvolatile registers, SP, FP, LR and platform-specific registers are out.
fn block(
    ops: &[Insn],
    base: usize,
    mut defined: u32,
    protected: bool,
    in_loop: bool,
) -> Result<u32, String> {
    let mut loads = 0;
    for (i, &op) in ops.iter().enumerate() {
        let at = (base + i) * 4;
        let (dst, src) = match op {
            MovZ(d, ..) => (d, [31, 31, 31]),
            MovK(d, ..) => (d, [d, 31, 31]),
            Reg(_, d, n, m) => (d, [n, m, 31]),
            Imm(_, d, n, _) | Lsr(d, n, _) | Lsl(d, n, _) => (d, [n, 31, 31]),
            Madd(d, n, m, a) => (d, [n, m, a]),
            Load(d) if in_loop => {
                loads += 1;
                (d, [0, 2, 31])
            }
            Load(_) => return Err(format!("unguarded-load at {at}")),
            Ret => return Err(format!("unreachable-instruction after {at}")),
            _ => return Err(format!("unexpected-control at {at}")),
        };
        if dst > 15 || (protected && dst <= 2) {
            return Err(format!("protected-register at {at}"));
        }
        for reg in src {
            if defined & (1 << reg) == 0 {
                return Err(format!("uninitialized-register x{reg} at {at}"));
            }
        }
        defined |= 1 << dst;
    }
    if in_loop && loads != 1 {
        return Err("expected-one-byte-load".into());
    }
    Ok(defined)
}

/// A nonempty input enters with X2 = 0. Only ADD X2,X2,#1 writes X2;
/// it dominates the sole backward edge and its maximum result is 4096.
/// CMP/B.LO lets the body run again exactly while X2 < X1. X0 and X1
/// cannot change before exit. The zero case skips the complete loop.
pub(super) fn validate(ops: &[Insn]) -> Result<bool, String> {
    let Some((Ret, body)) = ops.split_last() else {
        return Err("missing-final-ret".into());
    };
    let Some((guard, &Cbz(forward))) = body.iter().enumerate().find(|(_, op)| matches!(op, Cbz(_)))
    else {
        block(body, 0, ENTRY, false, false)?;
        return Ok(false);
    };
    let start = guard + 1;
    let exit = guard
        .checked_add_signed(forward as isize)
        .filter(|&end| end <= body.len() && end >= start + 4)
        .ok_or_else(|| "invalid-loop-exit".to_string())?;
    let latch = exit - 3;
    if body[latch..exit]
        != [
            Imm(Add, 2, 2, 1),
            Cmp,
            Blo(start as i32 - (exit as i32 - 1)),
        ]
    {
        return Err("non-monotone-back-edge".into());
    }
    let before = block(&body[..guard], 0, ENTRY, true, false)?;
    let after = block(&body[start..latch], start, before, true, true)?;
    // Definite initialisation at the join uses the intersection. A register
    // assigned only in the body is undefined when the input is empty.
    block(&body[exit..], exit, before & after, false, false)?;
    Ok(true)
}
