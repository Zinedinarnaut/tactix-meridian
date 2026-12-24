//! Dot's local proposer adjusts load and packet loss independently.
//! Pair selection, admission, encryption and DNS are external.
use crate::Lane;
use atlas_zero::RouteProgram as Leaf;
use serde::Serialize;
use std::time::Duration;

pub const DEFAULTS: [u16; 4] = [1200, 150, 650, 400];
pub const LOSS_DEFAULTS: [u16; 4] = [4; 4];
pub const WINDOW: usize = 60;
pub const MANUAL: usize = 45;
#[cfg(test)]
const TRAIN: usize = 40;

#[derive(Clone, Copy, Debug)]
pub struct Features {
    pub rtt: u64,
    pub active: u64,
    pub loss: u64,
}

impl Features {
    pub fn new(rtt: Duration, active: usize, lost: u64, sent: u64) -> Self {
        Self {
            rtt: rtt.as_micros().min(10_000_000) as u64,
            active: active.min(1024) as u64,
            loss: lost.min(sent).saturating_mul(400_000) / sent.max(64),
        }
    }

    #[inline]
    pub fn score(self, leaf: &Leaf) -> u64 {
        leaf.evaluate(self.rtt, self.active, self.loss)
    }
}

// Observed time for the same empty authenticated request across every
// eligible peer. Never record a target, name, response, path ID or payload.
pub type Observation = Vec<(Features, u64)>;

#[derive(Serialize, Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Quality {
    pub regret_us: u64,
    pub worst_us: u64,
}

pub fn measure(rows: &[Observation], leaf: &Leaf) -> Quality {
    let mut q = Quality::default();
    for row in rows {
        let Some(best) = row.iter().map(|(_, elapsed)| *elapsed).min() else {
            continue;
        };
        let selected = row.iter().min_by_key(|(m, _)| m.score(leaf)).unwrap().1;
        let regret = selected - best;
        q.regret_us += regret;
        q.worst_us = q.worst_us.max(regret);
    }
    q
}

#[derive(Serialize, Debug)]
pub struct Evidence {
    pub lane: &'static str,
    pub train: Quality,
    pub control: Quality,
    pub baseline: Quality,
    pub candidate: Quality,
}

pub fn baseline(lane: Lane) -> Leaf {
    Leaf::new(DEFAULTS[lane as usize]).expect("pinned MEN leaf")
}

// Keep the stock policy's interactive/bulk ordering even when every observed
// sample happened to favour a single path. Exercise boundary values separately
// from the training set, using an independent integer reference.
pub fn regression(lane: Lane, leaf: &Leaf) -> bool {
    let w = leaf.weight();
    let d = DEFAULTS[lane as usize];
    if !(d / 2..=d * 2).contains(&w) || Leaf::verify(leaf.bytes()).as_ref() != Ok(leaf) {
        return false;
    }
    for rtt in [0, 2000, 10_000_000] {
        for active in [0, 1, 44, 120, 1024] {
            for loss in [0, 3, 4097, 400_000] {
                if leaf.evaluate(rtt, active, loss)
                    != rtt + active * u64::from(w) + loss * u64::from(leaf.loss_quarters()) / 4
                {
                    return false;
                }
            }
        }
    }
    let busy = leaf.evaluate(2000, 6, 0);
    let empty = leaf.evaluate(6000, 0, 0);
    match lane {
        Lane::Browser => busy > empty,
        Lane::Dot => busy < empty,
        _ => true,
    }
}

fn improves(q: Quality, previous: Quality, count: usize) -> bool {
    // Both an absolute noise floor and a relative floor. Never make the
    // worst sampled decision worse to buy a better mean.
    q.worst_us <= previous.worst_us
        && q.regret_us + (count as u64 * 50).max(previous.regret_us.div_ceil(10))
            <= previous.regret_us
}

fn repeated_wins(rows: &[Observation], proposed: &Leaf, prior: &Leaf) -> bool {
    let mut wins = 0;
    let mut losses = 0;
    for row in rows {
        let observed = |rule: &Leaf| row.iter().min_by_key(|(f, _)| f.score(rule)).unwrap().1;
        let (new, old) = (observed(proposed), observed(prior));
        wins += usize::from(new < old);
        losses += usize::from(new > old);
    }
    wins >= 3 && wins > losses
}

pub fn propose(lane: Lane, current: &Leaf, rows: &[Observation]) -> Option<(Leaf, Evidence)> {
    if !(MANUAL..=WINDOW).contains(&rows.len())
        || !(2..=8).contains(&rows[0].len())
        || rows
            .iter()
            .any(|r| r.len() != rows[0].len() || r.iter().any(|(_, t)| *t > 2_000_000))
    {
        return None;
    }
    let (train, held) = rows.split_at(rows.len() * 2 / 3);
    let default = baseline(lane);
    let reference = measure(train, current);
    // Prefer a verified return to stock if the current policy degraded.
    // This decision has a fixed candidate, independent of the grid search.
    if *current != default {
        let stock_train = measure(train, &default);
        let base = measure(held, &default);
        let control = measure(held, current);
        if improves(stock_train, reference, train.len())
            && repeated_wins(train, &default, current)
            && improves(base, control, held.len())
            && repeated_wins(held, &default, current)
        {
            return Some((
                default,
                Evidence {
                    lane: lane.name(),
                    train: stock_train,
                    control,
                    baseline: base,
                    candidate: base,
                },
            ));
        }
    }
    // Change one instruction per trial. Prefer the smaller deviation from
    // stock on ties. A later independent window can adjust the other axis.
    let mut best = None;
    let mut rank = (u64::MAX, u64::MAX, u32::MAX);
    for quarter in 2_u16..=8 {
        for change_load in [true, false] {
            let trial = if change_load {
                current.edit(default.weight() * quarter / 4)
            } else {
                current.with_loss(quarter)
            };
            let leaf = trial.ok()?;
            if &leaf == current || !regression(lane, &leaf) {
                continue;
            }
            let q = measure(train, &leaf);
            let distance = 4 * u32::from(leaf.weight().abs_diff(default.weight()))
                + u32::from(default.weight()) * u32::from(leaf.loss_quarters().abs_diff(4));
            let candidate_rank = (q.regret_us, q.worst_us, distance);
            if candidate_rank < rank
                && improves(q, reference, train.len())
                && repeated_wins(train, &leaf, current)
            {
                best = Some(leaf);
                rank = candidate_rank;
            }
        }
    }
    let leaf = best?;
    let best_quality = measure(train, &leaf);
    let control = measure(held, current);
    let base = measure(held, &default);
    let candidate = measure(held, &leaf);
    if !improves(candidate, control, held.len())
        || !repeated_wins(held, &leaf, current)
        || (leaf != default
            && (!improves(candidate, base, held.len()) || !repeated_wins(held, &leaf, &default)))
    {
        return None;
    }
    Some((
        leaf,
        Evidence {
            lane: lane.name(),
            train: best_quality,
            control,
            baseline: base,
            candidate,
        },
    ))
}

#[cfg(test)]
pub fn fixture(lane: Lane) -> Vec<Observation> {
    let d = DEFAULTS[lane as usize] as u64;
    vec![
        vec![
            (
                Features {
                    rtt: 1000,
                    active: 4,
                    loss: 0
                },
                9000
            ),
            (
                Features {
                    rtt: 1000 + 5 * d,
                    active: 0,
                    loss: 0
                },
                4000
            )
        ];
        WINDOW
    ]
}
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn all_lanes_reject_regressions_and_inconclusive_observations() {
        for lane in Lane::ALL {
            let l = baseline(lane);
            let mut cases = fixture(lane);
            let (winning, proof) = propose(lane, &l, &cases).unwrap();
            assert!(winning.weight() > l.weight());
            assert_eq!(proof.candidate.regret_us, 0);
            assert!(propose(lane, &winning, &cases).is_none());
            assert!(propose(lane, &l, &cases[..MANUAL - 1]).is_none());
            for row in &mut cases[TRAIN..] {
                row[0].1 = 3000
            }
            assert!(propose(lane, &l, &cases).is_none());
            for row in &mut cases {
                row.pop();
            }
            assert!(propose(lane, &l, &cases).is_none());
        }
    }

    #[test]
    fn a_load_shift_can_restore_the_stock_policy() {
        let initial = baseline(Lane::Dot);
        let mut rows = fixture(Lane::Dot);
        let (tuned, _) = propose(Lane::Dot, &initial, &rows).unwrap();
        for row in &mut rows {
            row[0].1 = 1000;
        }
        let (reverted, _) = propose(Lane::Dot, &tuned, &rows).unwrap();
        assert_eq!(reverted, initial);
    }

    #[test]
    fn a_single_improvement_in_each_subset_is_insufficient() {
        let mut rows = fixture(Lane::Browser);
        for (i, row) in rows.iter_mut().enumerate() {
            if i != 0 && i != TRAIN {
                row[0].0.active = 0;
            }
        }
        assert!(propose(Lane::Browser, &baseline(Lane::Browser), &rows).is_none());
    }

    #[test]
    fn tail_regression_and_noise_prevent_publication() {
        let mut rows = fixture(Lane::Browser);
        let initial = baseline(Lane::Browser);
        rows[WINDOW - 1][1].1 = 30_000;
        assert!(propose(Lane::Browser, &initial, &rows).is_none());
        for r in &mut rows {
            r[1].1 = r[0].1 - 10
        }
        assert!(propose(Lane::Browser, &initial, &rows).is_none());
        assert!(!regression(Lane::Browser, &initial.edit(600).unwrap()));
    }
    #[test]
    fn loss_alone_can_be_learned_and_must_validate() {
        let stock = baseline(Lane::Services);
        let mut rows = vec![
            vec![
                (
                    Features {
                        rtt: 1000,
                        active: 0,
                        loss: 4000
                    },
                    9900
                ),
                (
                    Features {
                        rtt: 6200,
                        active: 0,
                        loss: 0
                    },
                    6200
                )
            ];
            WINDOW
        ];
        let (next, proof) = propose(Lane::Services, &stock, &rows).unwrap();
        assert_eq!(next.weight(), stock.weight());
        assert_eq!(next.loss_quarters(), 6);
        assert_eq!(proof.candidate.regret_us, 0);
        for row in &mut rows[TRAIN..] {
            row[0].1 = 4000;
        }
        assert!(propose(Lane::Services, &stock, &rows).is_none());
    }
}
