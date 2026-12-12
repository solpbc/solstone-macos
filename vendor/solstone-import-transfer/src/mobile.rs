// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::{Answer, MAX_CHUNK, Policy, Window, answer, create_duplicate};
use std::time::Duration;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Id {
    Missing,
    Null,
    Other,
    Matching,
    Invalid,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Step {
    Create,
    Save,
    Start,
    Inspect,
}

/// Host compares identifiers byte-for-byte and checks the task or staged path.
pub fn proof(step: Step, http: u16, status: &str, reason: &str, kind: &str, id: Id) -> Answer {
    use Id::*;
    let nullable = matches!(id, Null | Other | Matching);
    if step == Step::Create && create_duplicate(http, status, reason, kind, nullable) {
        return Answer::Duplicate;
    }
    if step == Step::Inspect {
        return if http == 200 && id == Matching && super::confirmed(status, reason == "true", kind)
        {
            Answer::Started
        } else {
            Answer::Other
        };
    }
    match answer(http, step == Step::Start, status, reason, kind) {
        Answer::Duplicate if status.is_empty() && (nullable || id == Missing) => Answer::Duplicate,
        Answer::Started if id == Matching && reason.is_empty() && kind.is_empty() => {
            Answer::Started
        }
        Answer::Staged if step == Step::Save && reason.is_empty() && kind.is_empty() => {
            Answer::Staged
        }
        Answer::Review if matches!(id, Missing | Matching) => Answer::Review,
        _ => Answer::Other,
    }
}

/// A new session has no prior cursor. Explicit conflict recovery can rewind.
/// A status probe after an interruption must not roll back confirmed bytes.
pub fn open(
    http: u16,
    identity: (bool, bool),
    expected: u64,
    reported: u64,
    offset: u64,
    chunk: u64,
    minimum: Option<u64>,
) -> bool {
    identity == (true, true)
        && (1..=1 << 32).contains(&expected)
        && reported == expected
        && offset <= expected
        && (1..=MAX_CHUNK).contains(&chunk)
        && match http {
            201 => minimum.is_none() && offset == 0,
            200 => minimum.is_none_or(|old| offset >= old),
            _ => false,
        }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Phone {
    Ios,
    Android,
}

impl Phone {
    pub fn resume(
        self,
        window: Window,
        previous: u64,
        offset: u64,
        total: u64,
        interrupted: Option<u64>,
    ) -> Option<u64> {
        if window.size() == 0 || offset < previous {
            return None;
        }
        let mut next = window.resumed(
            Policy::Projected,
            Some(previous),
            interrupted.filter(|_| self == Self::Ios),
            offset,
            total,
        )?;
        if self == Self::Android && interrupted.is_some() && offset == previous {
            next.limit = Some(next.size().min(256 * 1024));
        }
        Some(next.size())
    }

    pub fn grow(self, window: Window, streak: u8, sent: u64, elapsed: Duration) -> (u64, u8) {
        let current = window.size();
        match self {
            Self::Ios => {
                let (next, fast) = window.after_receipt(Policy::Projected, streak, sent, elapsed);
                (next.size(), fast)
            }
            Self::Android
                if current < window.advertised
                    && current == sent
                    && elapsed < Duration::from_secs(5) =>
            {
                ((current.saturating_mul(2)).min(window.advertised), 0)
            }
            Self::Android => (current, 0),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_bound_proofs_release() {
        let reason = "invalid_operation_for_state";
        let duplicate = "already_imported";
        for id in [Id::Missing, Id::Null, Id::Matching, Id::Other, Id::Invalid] {
            assert_eq!(
                proof(Step::Create, 200, duplicate, reason, duplicate, id) == Answer::Duplicate,
                matches!(id, Id::Null | Id::Matching | Id::Other)
            );
            assert_eq!(
                proof(Step::Create, 200, duplicate, "", "", id),
                Answer::Other
            );
            assert_eq!(
                proof(Step::Start, 200, "ok", "", "", id) == Answer::Started,
                id == Id::Matching
            );
            assert_eq!(
                proof(Step::Inspect, 200, "success", "", "", id) == Answer::Started,
                id == Id::Matching
            );
        }
        assert_eq!(
            proof(Step::Save, 400, "", reason, duplicate, Id::Missing),
            Answer::Duplicate
        );
        assert_eq!(
            proof(Step::Start, 400, "", reason, "", Id::Missing),
            Answer::Other
        );
        assert_eq!(
            proof(
                Step::Start,
                409,
                "",
                "import_preview_required",
                "confirmation_required",
                Id::Other
            ),
            Answer::Other
        );
    }

    #[test]
    fn even_an_abort_requires_the_right_session() {
        let check = |http, item, upload, offset, old| {
            open(http, (item, upload), 1 << 32, 1 << 32, offset, 4096, old)
        };
        assert!(check(201, true, true, 0, None));
        assert!(!check(201, true, true, 1, None));
        assert!(!check(201, false, true, 0, None));
        assert!(!check(200, true, false, 10, Some(0)));
        assert!(!check(200, true, true, 9, Some(10)));
        assert!(check(200, true, true, 10, Some(10)));
        assert!(!check(200, true, true, u64::MAX, None));
    }

    #[test]
    fn native_deadlines_are_exact() {
        let size = 256 * 1024;
        let w = Window {
            advertised: 4 * 1024 * 1024,
            limit: Some(size),
        };
        let five = Duration::from_secs(5);
        assert_eq!(Phone::Android.grow(w, 0, size, five), (size, 0));
        assert_eq!(
            Phone::Android.grow(w, 0, size, five - Duration::from_nanos(1)),
            (2 * size, 0)
        );
        assert_eq!(Phone::Android.grow(w, 0, 3, Duration::ZERO), (size, 0));
        assert_eq!(
            Phone::Ios.grow(w, 0, size, Duration::from_millis(500)),
            (size, 1)
        );
        assert_eq!(
            Phone::Ios.grow(w, 1, size, Duration::from_nanos(500000001)),
            (size, 0)
        );
        assert_eq!(
            Phone::Ios.grow(w, 1, size, Duration::from_millis(500)),
            (2 * size, 0)
        );
        let full = Window { limit: None, ..w };
        assert_eq!(Phone::Android.resume(full, 1, 1, 10, Some(1)), Some(size));
        assert_eq!(
            Phone::Android.resume(full, 1, 2, 10, Some(1)),
            Some(full.advertised)
        );
        assert_eq!(
            Phone::Ios.resume(full, 1, 1, 10, Some(full.advertised)),
            Some(2 * size)
        );
    }
}
