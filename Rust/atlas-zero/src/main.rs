// SPDX-License-Identifier: Apache-2.0
//! Atlas Zero project and byte-view commands.
#![forbid(unsafe_code)]

mod project;
use atlas_zero::{Leaf, RouteProgram, parse_hex, program::Program};
use std::io::{self, Read, Write};
use std::process::ExitCode;

const HELP: &str = "\
atlas-zero verify                       Check an ARM64 hex view on stdin and show its instructions
atlas-zero run INPUT_HEX [MAX_STEPS]    Run a verified byte program from stdin
atlas-zero scalar X0 X1 X2              Evaluate a verified scalar program from stdin
atlas-zero route LOAD LOSS_QUARTERS     Display the 28-byte MEN scoring program

Programs accept 1 to 32 instruction words and up to 4096 input bytes.
Run uses up to 65536 steps. No command can update live MEN routing.

Legacy 16-byte MEN commands
atlas-zero observe [WEIGHT]             Print a leaf (default 1200)
atlas-zero verify-leaf                  Verify stdin and report its weight
atlas-zero edit --expected OLD --new NEW
                                        Check stdin and print a revised leaf
atlas-zero run-leaf RTT_US ACTIVE LOSS_US
                                        Evaluate stdin and print the score

Use decimal weights 1..6000. Input is a hex view of one 16-byte A64 MEN leaf,
up to 4096 bytes of text. Evaluation uses Rust arithmetic. No live changes.
";

fn input() -> Result<Leaf, String> {
    let mut view = String::new();
    io::stdin()
        .lock()
        .take(4097)
        .read_to_string(&mut view)
        .map_err(|e| format!("cannot read hex input ({e})"))?;
    Leaf::from_hex(&view)
}

fn number<T: std::str::FromStr>(arg: &str) -> Result<T, String> {
    if !arg.bytes().all(|c| c.is_ascii_digit()) {
        return Err("expected unsigned decimal integer".into());
    }
    arg.parse()
        .map_err(|_| "integer missing or out of range".into())
}

fn program() -> Result<Program, String> {
    let mut text = String::new();
    io::stdin()
        .lock()
        .take(65537)
        .read_to_string(&mut text)
        .map_err(|e| format!("cannot read program ({e})"))?;
    Program::verify(&parse_hex(&text, 128)?)
}

fn run(args: &[&str]) -> Result<String, String> {
    match args {
        ["--help" | "-h" | "help"] => Ok(format!("{HELP}\n{}", project::HELP)),
        ["project", rest @ ..] => project::command(rest),
        ["--version" | "-V"] => Ok(format!(
            "atlas-zero {} (AArch64)\n",
            env!("CARGO_PKG_VERSION")
        )),
        ["verify"] => Ok(program()?.disassemble()),
        ["run", hex] | ["run", hex, _] => {
            let steps = args
                .get(2)
                .map(|s| number::<u64>(s))
                .transpose()?
                .unwrap_or(65536);
            if !(1..=65536).contains(&steps) {
                return Err("step limit must be between 1 and 65536".into());
            }
            let answer = program()?.run(&parse_hex(hex, 4096)?, steps)?;
            Ok(format!("{answer}\n"))
        }
        ["scalar", a, b, c] => {
            let answer = program()?.run_registers([number(a)?, number(b)?, number(c)?], 32)?;
            Ok(format!("{answer}\n"))
        }
        ["route", weight, loss] => {
            let route = RouteProgram::from_weights(number(weight)?, number(loss)?)?;
            Ok(Program::verify(route.bytes())?.disassemble())
        }
        ["observe"] => Ok(Leaf::new(1200)?.to_hex()),
        ["observe", weight] => Ok(Leaf::new(number(weight)?)?.to_hex()),
        ["verify-leaf"] => Ok(format!("verified A64 MEN weight={}\n", input()?.weight())),
        ["edit", "--expected", old, "--new", new] => {
            let base = Leaf::new(number(old)?)?;
            let candidate = Leaf::new(number(new)?)?;
            let current = input()?;
            let edited =
                current.replace(base.bytes(), 0, &base.bytes()[..4], &candidate.bytes()[..4])?;
            Ok(edited.to_hex())
        }
        ["run-leaf", rtt, active, loss] => {
            let features = (number(rtt)?, number(active)?, number(loss)?);
            Ok(format!(
                "{}\n",
                input()?.evaluate(features.0, features.1, features.2)
            ))
        }
        _ => Err(HELP.into()),
    }
}

fn main() -> ExitCode {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let Some(argv): Option<Vec<_>> = args.iter().map(|s| s.to_str()).collect() else {
        eprintln!("atlas-zero: arguments must be UTF-8");
        return ExitCode::from(2);
    };
    match run(&argv) {
        Ok(output) if io::stdout().lock().write_all(output.as_bytes()).is_ok() => ExitCode::SUCCESS,
        Ok(_) => ExitCode::FAILURE,
        Err(reason) => {
            eprintln!("atlas-zero: {reason}");
            ExitCode::from(2)
        }
    }
}
