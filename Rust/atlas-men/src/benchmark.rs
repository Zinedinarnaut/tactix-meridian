//! Local, deterministic counterfactual replay. The generator has no access to
//! routes.json, live credentials, the model or the tuner’s candidate values.
use crate::{
    Lane,
    optimizer::{self, DEFAULTS, Features, Observation, WINDOW},
};
use atlas_zero::RouteProgram as Leaf;
use serde::Serialize;
use std::{hint::black_box, time::Instant};

const SCENARIOS: usize = 8;
const TEST: usize = 256;
const REPEAT: usize = 32;
const TRIALS: usize = 11;
#[derive(Serialize, Debug)]
pub struct Report {
    pub cases: usize,
    pub baseline_ns: f64,
    pub optimized_ns: f64,
    pub baseline_regret_us: f64,
    pub optimized_regret_us: f64,
    pub updated_windows: usize,
    pub windows: usize,
    pub verify_us: f64,
    pub per_lane: Vec<LaneReport>,
    pub loss_replay: LossReplay,
}
#[derive(Serialize, Debug, Default)]
pub struct LaneReport {
    pub lane: &'static str,
    pub baseline_regret_us: f64,
    pub optimized_regret_us: f64,
    pub updated_windows: usize,
}

struct Generator(u64);
impl Generator {
    fn draw(&mut self, n: u64) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0 % n
    }
    fn sample(&mut self, queue_us: u64, scenario: usize) -> Observation {
        // Three reachable paths with different RTT, load, occasional loss and
        // jitter. The queueing penalty is unknown to the learner.
        (0..3)
            .map(|index| {
                let rtt = 600 + index * 900 + self.draw(12_000);
                let active = self.draw(if scenario == 0 { 1 } else { 17 });
                let lost = if self.draw(9) == 0 { self.draw(4) } else { 0 };
                let m = Features {
                    rtt,
                    active,
                    loss: lost * 400,
                };
                let elapsed = rtt + active * queue_us + lost * 550 + self.draw(900);
                (m, elapsed)
            })
            .collect()
    }
}

#[derive(Serialize, Debug)]
pub struct LossReplay {
    pub cases: usize,
    pub windows: usize,
    pub updates: usize,
    pub baseline_regret_us: f64,
    pub optimized_regret_us: f64,
}

// Dedicated sensitivity test. Hold active streams equal across each set of
// routes to isolate loss behaviour. The former load-only rule cannot improve
// these choices. Include near-default loss costs as negative controls.
fn replay_loss() -> LossReplay {
    let mut rng = Generator(0x44af_7bc9_616a_f73b);
    let mut baseline = 0;
    let mut optimized = 0;
    let mut updates = 0;
    for lane in Lane::ALL {
        let stock = optimizer::baseline(lane);
        for loss_cost in [145, 240, 380, 400, 436, 570, 715, 971] {
            let mut draw = || {
                let active = rng.draw(18);
                (0..3)
                    .map(|_| {
                        let rtt = 1500 + rng.draw(9000);
                        let lost = rng.draw(30);
                        let f = Features::new(
                            std::time::Duration::from_micros(rtt),
                            active as usize,
                            lost,
                            1000,
                        );
                        (f, rtt + lost * loss_cost + rng.draw(750))
                    })
                    .collect::<Observation>()
            };
            let training: Vec<_> = (0..WINDOW).map(|_| draw()).collect();
            let leaf = optimizer::propose(lane, &stock, &training)
                .map_or_else(|| stock.clone(), |(p, _)| p);
            updates += usize::from(leaf != stock);
            let test: Vec<_> = (0..TEST).map(|_| draw()).collect();
            baseline += optimizer::measure(&test, &stock).regret_us;
            optimized += optimizer::measure(&test, &leaf).regret_us;
        }
    }
    let cases = 4 * 8 * TEST;
    LossReplay {
        cases,
        windows: 4 * 8,
        updates,
        baseline_regret_us: baseline as f64 / cases as f64,
        optimized_regret_us: optimized as f64 / cases as f64,
    }
}

struct Case {
    lane: Lane,
    routes: [Features; 3],
    leaf: Leaf,
}

#[inline]
fn best<const CANDIDATE: bool>(case: &Case) -> usize {
    // Compare identical normalised metrics and candidate order. This only
    // measures choosing the lowest score, not locking, DNS, I/O or HTTP.
    (0..3)
        .min_by_key(|&i| {
            let m = case.routes[i];
            if CANDIDATE {
                m.score(&case.leaf)
            } else {
                m.rtt + m.active * u64::from(DEFAULTS[case.lane as usize]) + m.loss
            }
        })
        .unwrap()
}

fn time<const CANDIDATE: bool>(cases: &[Case]) -> f64 {
    let start = Instant::now();
    for _ in 0..REPEAT {
        let mut checksum = 0;
        for c in black_box(cases) {
            checksum += best::<CANDIDATE>(black_box(c));
        }
        black_box(checksum);
    }
    start.elapsed().as_secs_f64() * 1e9 / (cases.len() * REPEAT) as f64
}

pub fn run() -> Report {
    let mut rng = Generator(0xa441_aa28_944c_1f37);
    let mut cases = Vec::new();
    let mut per_lane = Vec::new();
    let mut verify = std::time::Duration::ZERO;
    for lane in Lane::ALL {
        let stock = optimizer::baseline(lane);
        let mut report = LaneReport {
            lane: lane.name(),
            ..Default::default()
        };
        for (i, queue) in [0, 60, 180, 340, 640, 980, 1600, 2400]
            .into_iter()
            .enumerate()
        {
            let fitting: Vec<_> = (0..WINDOW).map(|_| rng.sample(queue, i)).collect();
            let start = Instant::now();
            let trial = optimizer::propose(lane, &stock, &fitting);
            verify += start.elapsed();
            report.updated_windows += usize::from(trial.is_some());
            let leaf = trial.map_or_else(|| stock.clone(), |(new, _)| new);
            // This third set is never seen during tuning or acceptance.
            let unseen: Vec<_> = (0..TEST).map(|_| rng.sample(queue, i)).collect();
            report.baseline_regret_us += optimizer::measure(&unseen, &stock).regret_us as f64;
            report.optimized_regret_us += optimizer::measure(&unseen, &leaf).regret_us as f64;
            for row in unseen {
                cases.push(Case {
                    lane,
                    leaf: leaf.clone(),
                    routes: std::array::from_fn(|j| row[j].0),
                });
            }
        }
        report.baseline_regret_us /= (SCENARIOS * TEST) as f64;
        report.optimized_regret_us /= (SCENARIOS * TEST) as f64;
        per_lane.push(report);
    }
    let mut a = [0.; TRIALS];
    let mut b = [0.; TRIALS];
    black_box(time::<false>(&cases));
    black_box(time::<true>(&cases));
    for i in 0..TRIALS {
        if i % 2 == 0 {
            a[i] = time::<false>(&cases);
            b[i] = time::<true>(&cases);
        } else {
            b[i] = time::<true>(&cases);
            a[i] = time::<false>(&cases);
        }
    }
    a.sort_by(f64::total_cmp);
    b.sort_by(f64::total_cmp);
    Report {
        cases: cases.len(),
        baseline_ns: a[TRIALS / 2],
        optimized_ns: b[TRIALS / 2],
        baseline_regret_us: per_lane.iter().map(|l| l.baseline_regret_us).sum::<f64>() / 4.,
        optimized_regret_us: per_lane.iter().map(|l| l.optimized_regret_us).sum::<f64>() / 4.,
        updated_windows: per_lane.iter().map(|l| l.updated_windows).sum(),
        windows: 4 * SCENARIOS,
        verify_us: verify.as_secs_f64() * 1e6 / (4 * SCENARIOS) as f64,
        per_lane,
        loss_replay: replay_loss(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn bench_reference_matches_production_with_stock_coefficients() {
        let mut g = Generator(666);
        for lane in Lane::ALL {
            for _ in 0..512 {
                let row = g.sample(800, 2);
                let c = Case {
                    lane,
                    leaf: optimizer::baseline(lane),
                    routes: std::array::from_fn(|j| row[j].0),
                };
                assert_eq!(best::<false>(&c), best::<true>(&c));
            }
        }
    }
    #[test]
    fn loss_replay_uses_unseen_samples_and_includes_no_change_controls() {
        let result = replay_loss();
        assert!(result.updates > 0 && result.updates < result.windows);
        assert!(result.optimized_regret_us < result.baseline_regret_us);
    }
}
