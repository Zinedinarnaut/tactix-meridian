// Applied to the public Atlas account service only. Use the server's clock and
// immutable session creation time. Never use a client-supplied device label.
const DAY: i64 = 86_400;

#[derive(Clone, Copy)]
pub(crate) enum SessionPolicy {
    Home,
    Atlas,
}

impl SessionPolicy {
    pub(crate) fn expires(self, created: i64, now: i64) -> i64 {
        match self {
            Self::Home => created.saturating_add(30 * DAY),
            Self::Atlas => now
                .saturating_add(90 * DAY)
                .min(created.saturating_add(180 * DAY)),
        }
    }

    // This is called only for a currently valid, unused token under row lock.
    // A shorter operator-issued lifetime must not be expanded for Home.
    pub(crate) fn rotate(self, created: i64, now: i64, current: i64) -> Option<i64> {
        if now >= current || created > now {
            return None;
        }
        let end = match self {
            Self::Home => current,
            Self::Atlas => self.expires(created, now),
        };
        (end > now).then_some(end)
    }
}

#[cfg(test)]
mod tests {
    use super::{DAY, SessionPolicy::*};
    #[test]
    fn only_valid_sessions_upgrade() {
        assert_eq!(Atlas.rotate(0, 15 * DAY, 30 * DAY), Some(105 * DAY));
        assert_eq!(Atlas.rotate(0, 30 * DAY, 30 * DAY), None);
        assert_eq!(Atlas.rotate(0, 98 * DAY, 90 * DAY), None);
        assert_eq!(Atlas.rotate(45, 10, 90), None);
    }
    #[test]
    fn absolute_limit_never_slides() {
        let start = 1_800_000_000;
        let mut end = Atlas.expires(start, start);
        assert_eq!(end, start + 90 * DAY);
        for day in 1..180 {
            end = Atlas.rotate(start, start + day * DAY, end).unwrap();
            assert!(end <= start + 180 * DAY);
        }
        assert_eq!(end, start + 180 * DAY);
        assert_eq!(Atlas.rotate(start, end, end), None);
    }
    #[test]
    fn private_home_unchanged() {
        assert_eq!(Home.expires(150, 150), 150 + 30 * DAY);
        assert_eq!(Home.rotate(0, DAY, 3 * DAY), Some(3 * DAY));
    }
}
