// SPDX-License-Identifier: Apache-2.0
//! Local CPU microbenchmark. See BENCHMARK.md for methodology.
use atlas_zero::{RouteProgram, parse_hex, program::Program};
use std::{hint::black_box, time::Instant};

// Same Apple Clang fixtures as tests/program.rs. No assembler is required.
const SUM: &str =
    "030080d2 c10000b4 04686238 6300048b 42040091 5f0001eb 83ffff54 e00303aa c0035fd6";
const FNV: &str = "a36484d2 4384b0f2 839cd3f2 437ef9f2 653680d2 0520c0f2 e10000b4 04686238
                   630004ca 637c059b 42040091 5f0001eb 63ffff54 e00303aa c0035fd6";
const TRIALS: usize = 7;
const TARGET_NS: u64 = 12_000_000;

struct Case<'a> {
    operation: &'static str,
    implementation: &'static str,
    image_bytes: usize,
    input_bytes: Option<usize>,
    batch: Box<dyn Fn(usize) -> u64 + 'a>,
    iterations: usize,
    samples: [u64; TRIALS],
}

impl<'a> Case<'a> {
    fn new<T>(
        operation: &'static str,
        implementation: &'static str,
        image_bytes: usize,
        input_bytes: Option<usize>,
        work: impl Fn(usize) -> T + 'a,
    ) -> Self {
        // Dispatch once per batch, outside its timer. Consume each result
        // separately to prevent the optimizer eliding or combining runs.
        let batch = Box::new(move |iterations| {
            let start = Instant::now();
            for i in 0..iterations {
                black_box(work(i));
            }
            start.elapsed().as_nanos() as u64
        });
        Self {
            operation,
            implementation,
            image_bytes,
            input_bytes,
            batch,
            iterations: 1,
            samples: [0; TRIALS],
        }
    }

    fn warm_up(&mut self) {
        // Size batches to this machine before starting the measured rounds.
        let mut n = 16;
        loop {
            let elapsed = (self.batch)(n);
            if elapsed >= 2_000_000 || n >= 1 << 23 {
                self.iterations =
                    (n as u64 * TARGET_NS / elapsed.max(1)).clamp(1, 1 << 24) as usize;
                break;
            }
            n *= 2;
        }
    }

    fn report(&mut self) {
        self.samples.sort_unstable();
        let median = self.samples[TRIALS / 2] as f64 / self.iterations as f64;
        let input = self
            .input_bytes
            .map_or_else(|| "null".into(), |n| n.to_string());
        print!(
            r#"{{"operation":"{}","implementation":"{}","image_bytes":{},"input_bytes":{},"iterations_per_trial":{},"median_ns_per_op":{:.3}}}"#,
            self.operation, self.implementation, self.image_bytes, input, self.iterations, median,
        );
    }
}

fn byte_cases<'a>(
    cases: &mut Vec<Case<'a>>,
    name: &'static str,
    image: &'a [u8],
    program: &'a Program,
    buffers: &'a [Vec<u8>; 16],
    reference: impl Fn(&[u8]) -> u64 + Copy + 'a,
) {
    cases.push(Case::new(name, "verify_vm", image.len(), None, move |_| {
        Program::verify(black_box(image)).unwrap()
    }));
    for len in [64, 4096] {
        for buf in buffers {
            let bytes = &buf[..len];
            assert_eq!(program.run(bytes, 25_000).unwrap(), reference(bytes));
        }
        let input = move |i: usize| black_box(&buffers[i % 16][..len]);
        cases.push(Case::new(name, "vm", image.len(), Some(len), move |i| {
            black_box(program).run(input(i), 25_000).unwrap()
        }));
        cases.push(Case::new(name, "rust", image.len(), Some(len), move |i| {
            reference(input(i))
        }));
    }
}

fn main() {
    let sum_image = parse_hex(SUM, 128).unwrap();
    let fnv_image = parse_hex(FNV, 128).unwrap();
    let sum = Program::verify(&sum_image).unwrap();
    let fnv = Program::verify(&fnv_image).unwrap();
    let buffers = std::array::from_fn(|k| {
        (0..4096)
            .map(|i| (i * 71 + (i >> 5) * k + 237 + k * 11) as u8)
            .collect()
    });
    // Both evaluators consume the same 28-byte image with a fractional loss
    // multiplier. Include overflow and rounding in the untimed preflight.
    let route = RouteProgram::from_weights(1200, 7).unwrap();
    let image = route.bytes().as_slice();
    let scalar = Program::verify(image).unwrap();
    let inputs: [[u64; 3]; 256] = std::array::from_fn(|i| {
        let k = i as u64;
        [137 + k * 331, (k * 73) % 101, (k * 7919) % 400_000]
    });
    for args @ [rtt, active, loss] in inputs.into_iter().chain([[0; 3], [u64::MAX; 3]]) {
        let expected = rtt
            .wrapping_add(active.wrapping_mul(1200))
            .wrapping_add(loss.wrapping_mul(7) >> 2);
        assert_eq!(scalar.run_registers(args, 7).unwrap(), expected);
        assert_eq!(route.evaluate(rtt, active, loss), expected);
    }

    let args = |i: usize| black_box(inputs[i % inputs.len()]);
    let mut cases = Vec::new();
    byte_cases(
        &mut cases,
        "byte_sum",
        &sum_image,
        &sum,
        &buffers,
        |bytes| bytes.iter().map(|&b| u64::from(b)).sum(),
    );
    byte_cases(&mut cases, "fnv1a64", &fnv_image, &fnv, &buffers, |bytes| {
        bytes.iter().fold(0xcbf29ce484222325u64, |h, &b| {
            (h ^ u64::from(b)).wrapping_mul(0x100000001b3)
        })
    });
    cases.push(Case::new("route", "verify_vm", image.len(), None, |_| {
        Program::verify(black_box(image)).unwrap()
    }));
    cases.push(Case::new(
        "route",
        "verify_specialised",
        image.len(),
        None,
        |_| RouteProgram::verify(black_box(image)).unwrap(),
    ));
    cases.push(Case::new("route", "vm", image.len(), None, |i| {
        black_box(&scalar).run_registers(args(i), 7).unwrap()
    }));
    cases.push(Case::new("route", "specialised", image.len(), None, |i| {
        let [rtt, active, loss] = args(i);
        black_box(&route).evaluate(rtt, active, loss)
    }));

    for case in &mut cases {
        case.warm_up();
    }
    for round in 0..TRIALS {
        // Rotate the start and alternate the direction across rounds.
        let count = cases.len();
        for i in 0..count {
            let offset = if round % 2 == 0 { i } else { count - 1 - i };
            let case = &mut cases[(offset + round) % count];
            case.samples[round] = (case.batch)(case.iterations);
        }
    }
    print!(
        r#"{{"arch":"{}","os":"{}","debug_assertions":{},"trials":{},"results":["#,
        std::env::consts::ARCH,
        std::env::consts::OS,
        cfg!(debug_assertions),
        TRIALS
    );
    for (i, case) in cases.iter_mut().enumerate() {
        if i > 0 {
            print!(",");
        }
        case.report();
    }
    println!("]}}");
}
