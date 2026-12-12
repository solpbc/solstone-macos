// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Decisions for a single GET. Verification and publication remain with the caller.

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum Plan {
    Fresh = 1,
    Resume = 2,
    Probe = 3,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum Action {
    WriteFromZero = 4,
    Append = 5,
    ReadOne = 6,
    VerifyLocal = 7,
    BadRange = 8,
    BadValidator = 9,
    Unsatisfied = 10,
    Unconfirmed = 11,
    OtherStatus = 12,
}

#[derive(Debug, Clone, Copy)]
pub struct Request<'a> {
    total: u64,
    saved: u64,
    expected: &'a str,
    plan: Plan,
}

fn strong(tag: &str) -> bool {
    let bytes = tag.as_bytes();
    (2..=256).contains(&bytes.len())
        && bytes[0] == b'"'
        && bytes[bytes.len() - 1] == b'"'
        && bytes[1..bytes.len() - 1]
            .iter()
            .all(|b| matches!(b, 0x21 | 0x23..=0x7e))
}

fn decimal(value: &str) -> Option<u64> {
    value
        .bytes()
        .all(|b| b.is_ascii_digit())
        .then(|| value.parse().ok())
        .flatten()
}

fn ows(value: &str) -> &str {
    value.trim_matches([' ', '\t'])
}

impl<'a> Request<'a> {
    pub fn new(total: u64, saved: u64, seekable: bool, expected: &'a str) -> Option<Self> {
        if total == 0 || saved > total || !strong(expected) {
            return None;
        }
        let plan = if saved == total {
            Plan::Probe
        } else if saved > 0 && seekable {
            Plan::Resume
        } else {
            Plan::Fresh
        };
        Some(Self {
            total,
            saved,
            expected,
            plan,
        })
    }

    pub fn plan(self) -> Plan {
        self.plan
    }

    pub fn range(self) -> Option<String> {
        match self.plan {
            Plan::Fresh => None,
            Plan::Resume => Some(format!("bytes={}-", self.saved)),
            Plan::Probe => {
                let last = self.total - 1;
                Some(format!("bytes={last}-{last}"))
            }
        }
    }

    fn matches(self, range: &str, start: u64) -> bool {
        let Some((span, total)) = ows(range)
            .strip_prefix("bytes ")
            .and_then(|s| s.split_once('/'))
        else {
            return false;
        };
        let Some((first, last)) = span.split_once('-') else {
            return false;
        };
        decimal(first) == Some(start)
            && decimal(last) == Some(self.total - 1)
            && decimal(total) == Some(self.total)
    }

    /// Only a private staging file may be replaced when a probe returns an
    /// untagged full body. A direct document must survive that response.
    pub fn response(
        self,
        status: u16,
        tag: Option<&str>,
        range: Option<&str>,
        length: Option<u64>,
        private_part: bool,
    ) -> Action {
        use Action::*;
        let probe = self.plan == Plan::Probe;
        let invalid = if probe { Unconfirmed } else { BadRange };
        let same = tag.map(ows) == Some(self.expected);
        match status {
            200 if range.is_some() || length.is_some_and(|n| n != self.total) => invalid,
            200 if !probe || (tag.is_none() && private_part) => WriteFromZero,
            200 if same => VerifyLocal,
            200 => Unconfirmed,
            206 => {
                let start = match self.plan {
                    Plan::Fresh => return BadRange,
                    Plan::Resume => self.saved,
                    Plan::Probe => self.total - 1,
                };
                if !range.is_some_and(|r| self.matches(r, start))
                    || length.is_some_and(|n| n != self.total - start)
                {
                    invalid
                } else if !same {
                    if probe { Unconfirmed } else { BadValidator }
                } else if probe {
                    ReadOne
                } else {
                    Append
                }
            }
            416 if probe => Unconfirmed,
            416 => Unsatisfied,
            _ => OtherStatus,
        }
    }
}

/// Bridge input is four NUL-separated UTF-8 fields, each prefixed by a
/// presence byte. The transport cannot represent NUL in a header value.
/// Status zero requests a plan. None means no evidence for any effect.
pub fn bridge(
    total: i64,
    saved: i64,
    seekable: bool,
    private_part: bool,
    status: i32,
    fields: &[u8],
) -> Option<i32> {
    if fields.len() > 1024 {
        return None;
    }
    let mut parts = std::str::from_utf8(fields).ok()?.split('\0');
    let mut field = || match parts.next()? {
        "-" => Some(None),
        s => s.strip_prefix('+').map(Some),
    };
    let expected = field()??;
    let tag = field()?;
    let range = field()?;
    let length = field()?;
    if parts.next().is_some() {
        return None;
    }
    let req = Request::new(
        total.try_into().ok()?,
        saved.try_into().ok()?,
        seekable,
        expected,
    )?;
    if status == 0 {
        return Some(req.plan() as i32);
    }
    let length = match length {
        Some(raw) => Some(decimal(ows(raw))?),
        None => None,
    };
    Some(req.response(status.try_into().ok()?, tag, range, length, private_part) as i32)
}

#[cfg(test)]
mod tests {
    use super::{Action::*, *};
    const TAG: &str = "\"a\"";

    #[test]
    fn only_the_requested_suffix_can_append() {
        let req = Request::new(10, 4, true, TAG).unwrap();
        assert_eq!(req.range().as_deref(), Some("bytes=4-"));
        let range = Some("bytes 4-9/10");
        for length in [None, Some(6)] {
            assert_eq!(req.response(206, Some(TAG), range, length, true), Append);
        }
        for bad in [
            "bytes 3-9/10",
            "bytes 4-8/10",
            "bytes 4-9/11",
            "bytes 4-9/*",
            "bytes +4-9/10",
            "bytes 4-9/10, 0-1/10",
        ] {
            assert_eq!(
                req.response(206, Some(TAG), Some(bad), None, true),
                BadRange
            );
        }
        assert_eq!(req.response(206, Some(TAG), range, Some(7), true), BadRange);
        for tag in [None, Some("W/\"a\""), Some("\"b\""), Some("\"a\", \"a\"")] {
            assert_eq!(req.response(206, tag, range, None, true), BadValidator);
            assert_eq!(req.response(200, tag, None, Some(10), true), WriteFromZero);
        }
        assert_eq!(req.response(416, None, None, None, true), Unsatisfied);
        for saved in [0, 4] {
            let fresh = Request::new(10, saved, false, TAG).unwrap();
            assert_eq!(fresh.range(), None);
            assert_eq!(
                fresh.response(206, Some(TAG), Some("bytes 0-9/10"), None, false),
                BadRange
            );
        }
    }

    #[test]
    fn a_probe_never_appends_or_truncates_a_document() {
        let req = Request::new(1, 1, false, TAG).unwrap();
        assert_eq!(req.range().as_deref(), Some("bytes=0-0"));
        assert_eq!(
            req.response(206, Some(TAG), Some("bytes 0-0/1"), Some(1), false),
            ReadOne
        );
        assert_eq!(req.response(200, Some(TAG), None, None, false), VerifyLocal);
        assert_eq!(req.response(200, None, None, None, true), WriteFromZero);
        assert_eq!(req.response(200, None, None, None, false), Unconfirmed);
        assert_eq!(
            req.response(200, Some(TAG), None, Some(0), true),
            Unconfirmed
        );
        assert_eq!(
            req.response(200, Some("W/\"a\""), None, None, true),
            Unconfirmed
        );
        assert_eq!(req.response(416, None, None, None, true), Unconfirmed);
        assert_eq!(req.response(410, Some(TAG), None, None, true), OtherStatus);
    }

    #[test]
    fn bounded_bridge_preserves_offsets_and_missing_fields() {
        let plan = b"+\"a\"\0-\0-\0-";
        assert_eq!(
            bridge(
                4294967298,
                4294967296,
                true,
                true,
                206,
                b"+\"a\"\0+\"a\"\0+bytes 4294967296-4294967297/4294967298\0-"
            ),
            Some(Append as i32)
        );
        for invalid in [
            b"+a\0-\0-\0-".as_slice(),
            b"+w/\"a\"\0-\0-\0-",
            b"+\"a\"\0-\0-\0+18446744073709551616",
            b"+\"a\"\0-\0-\0-\0-",
        ] {
            assert_eq!(bridge(1, 0, true, true, 200, invalid), None);
        }
        assert_eq!(bridge(1, -1, true, true, 0, plan), None);
        assert_eq!(bridge(1, 2, true, true, 0, plan), None);
        assert_eq!(bridge(1, 0, true, true, 0, plan), Some(Plan::Fresh as i32));
    }
}
