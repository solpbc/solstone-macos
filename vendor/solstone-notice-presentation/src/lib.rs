// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Shared Sans-I/O notification client engine.
//!
//! Decides whether one notice should be ignored, reset, cleared, shown in the
//! open view, or posted once, and provides canonical v1 protocol parsing,
//! probe classification, bounded notice-book state transitions, saturating
//! backoff, and a tagged JSON dispatcher for non-Rust clients.
//! The caller owns transport I/O, storage, wall clocks, and operating-system handles.
#![forbid(unsafe_code)]

use serde::{Deserialize, Serialize};

pub mod backoff;
pub mod book;
pub mod ffi_json;
pub mod protocol;

/// How the incoming journal revision compares with the one the caller stored.
#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Revision {
    /// The delivery brought no revision.
    Absent,
    /// Strictly older than the stored revision.
    Older,
    /// Equal to the stored revision.
    Same,
    /// Nothing is stored yet, or the incoming revision is greater.
    Newer,
}

/// Why the caller is asking.
#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Arrival {
    /// A new live delivery.
    Live,
    /// History or a snapshot. This includes a historical fact whose alert flag is set.
    CatchUp,
    /// A repeat of a delivery the caller already handled.
    Repeat,
    /// A disconnected sealed delivery. It is a fallback, not a new journal revision.
    Sealed,
}

/// The journal state of the notice, when the delivery carried one.
#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Disposition {
    Event,
    Active,
    Resolved,
    Withdrawn,
}

/// What the caller should do for this identity.
#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Effect {
    /// Show nothing.
    Ignore,
    /// Drop the previous scope and store nothing. Ask again for the new scope.
    Reset,
    /// Remove this identity's outstanding alert.
    Clear,
    /// Show the notice in the open view. Do not post an operating-system alert.
    Inline,
    /// Post one operating-system alert.
    Local,
    /// Post one operating-system alert from a sealed delivery that brought no revision.
    Sealed,
}

/// One identity in the current pairing and generation.
#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct Fact {
    /// The pairing or generation changed. This call drops the old scope.
    pub scope_changed: bool,
    /// The fact belongs to the scope the caller is reconciling.
    pub same_scope: bool,
    pub revision: Revision,
    pub arrival: Arrival,
    pub disposition: Option<Disposition>,
    /// Journal alert flag. Ignored for a sealed fallback.
    pub alert: bool,
    pub read: bool,
    /// The owner marked this notice unread. That consumes it and does not clear an alert.
    pub explicit_unread: bool,
    /// A previous decision asked the caller to remember this identity.
    pub settled: bool,
    /// This identity currently has an operating-system alert.
    pub outstanding: bool,
    pub permission: bool,
    pub preference: bool,
    /// The relevant view is already in front.
    pub foreground: bool,
}

/// The caller's next step. `accept` stores the revision the caller already
/// compared. `remember` marks the identity settled and never clears that mark.
#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[must_use]
pub struct Decision {
    pub effect: Effect,
    pub accept: bool,
    pub remember: bool,
}

fn closed(disposition: Option<Disposition>) -> bool {
    matches!(
        disposition,
        Some(Disposition::Resolved | Disposition::Withdrawn)
    )
}

fn open_notice(disposition: Option<Disposition>) -> bool {
    matches!(disposition, Some(Disposition::Event | Disposition::Active))
}

fn showable_when_sealed(disposition: Option<Disposition>) -> bool {
    matches!(
        disposition,
        None | Some(Disposition::Event | Disposition::Active)
    )
}

fn ineligible(fact: Fact) -> bool {
    !fact.permission || !fact.preference || fact.read || closed(fact.disposition)
}

fn authoritative(fact: Fact) -> bool {
    fact.revision != Revision::Absent && fact.disposition.is_some()
}

fn sealed_fallback(fact: Fact) -> bool {
    fact.arrival == Arrival::Sealed && fact.revision == Revision::Absent
}

fn show_sealed(fact: Fact) -> bool {
    sealed_fallback(fact)
        && !fact.settled
        && !fact.outstanding
        && !ineligible(fact)
        && !fact.explicit_unread
        && showable_when_sealed(fact.disposition)
}

fn terminal(fact: Fact) -> bool {
    fact.read || fact.explicit_unread || closed(fact.disposition)
}

fn fresh_live(fact: Fact) -> bool {
    !fact.settled
        && !fact.outstanding
        && fact.arrival == Arrival::Live
        && fact.alert
        && !fact.explicit_unread
        && !ineligible(fact)
        && open_notice(fact.disposition)
        && fact.revision == Revision::Newer
        && authoritative(fact)
}

fn shown(foreground: bool, background: Effect) -> Effect {
    if foreground {
        Effect::Inline
    } else {
        background
    }
}

/// First matching rule wins. A reset outranks a live payload in the same call.
pub fn decide(fact: Fact) -> Decision {
    let accept = fact.revision == Revision::Newer && authoritative(fact);
    if fact.scope_changed {
        return reset_decision();
    }
    if !fact.same_scope || fact.revision == Revision::Older {
        return Decision {
            effect: Effect::Ignore,
            accept: false,
            remember: false,
        };
    }
    if show_sealed(fact) {
        return Decision {
            effect: shown(fact.foreground, Effect::Sealed),
            accept: false,
            remember: true,
        };
    }
    if fact.outstanding && ineligible(fact) {
        return Decision {
            effect: Effect::Clear,
            accept,
            remember: fact.read || closed(fact.disposition),
        };
    }
    if terminal(fact) && !fact.settled && (authoritative(fact) || sealed_fallback(fact)) {
        return Decision {
            effect: Effect::Ignore,
            accept,
            remember: true,
        };
    }
    if fresh_live(fact) {
        return Decision {
            effect: shown(fact.foreground, Effect::Local),
            accept: true,
            remember: true,
        };
    }
    Decision {
        effect: Effect::Ignore,
        accept,
        remember: false,
    }
}

fn reset_decision() -> Decision {
    Decision {
        effect: Effect::Reset,
        accept: false,
        remember: false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;

    #[derive(Debug)]
    struct Row {
        label: String,
        fact: Fact,
        decision: Decision,
    }

    fn unknown(line: usize, token: &str) -> String {
        format!("line {line}: unknown token {token}")
    }

    fn parse_bool(line: usize, token: &str) -> Result<bool, String> {
        match token {
            "0" => Ok(false),
            "1" => Ok(true),
            other => Err(unknown(line, other)),
        }
    }

    fn parse_revision(line: usize, token: &str) -> Result<Revision, String> {
        match token {
            "absent" => Ok(Revision::Absent),
            "older" => Ok(Revision::Older),
            "same" => Ok(Revision::Same),
            "newer" => Ok(Revision::Newer),
            other => Err(unknown(line, other)),
        }
    }

    fn parse_arrival(line: usize, token: &str) -> Result<Arrival, String> {
        match token {
            "live" => Ok(Arrival::Live),
            "catch_up" => Ok(Arrival::CatchUp),
            "repeat" => Ok(Arrival::Repeat),
            "sealed" => Ok(Arrival::Sealed),
            other => Err(unknown(line, other)),
        }
    }

    fn parse_disposition(line: usize, token: &str) -> Result<Option<Disposition>, String> {
        match token {
            "none" => Ok(None),
            "event" => Ok(Some(Disposition::Event)),
            "active" => Ok(Some(Disposition::Active)),
            "resolved" => Ok(Some(Disposition::Resolved)),
            "withdrawn" => Ok(Some(Disposition::Withdrawn)),
            other => Err(unknown(line, other)),
        }
    }

    fn parse_effect(line: usize, token: &str) -> Result<Effect, String> {
        match token {
            "ignore" => Ok(Effect::Ignore),
            "reset" => Ok(Effect::Reset),
            "clear" => Ok(Effect::Clear),
            "inline" => Ok(Effect::Inline),
            "local" => Ok(Effect::Local),
            "sealed" => Ok(Effect::Sealed),
            other => Err(unknown(line, other)),
        }
    }

    fn parse_table(text: &str) -> Result<Vec<Row>, String> {
        const HEADER: &str = "case scope_changed same_scope revision arrival disposition alert read explicit_unread settled outstanding permission preference foreground effect accept remember";
        let mut rows = Vec::new();
        let mut saw_header = false;
        for (index, raw) in text.lines().enumerate() {
            let line_no = index + 1;
            let line = raw.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let fields: Vec<&str> = line.split_whitespace().collect();
            if !saw_header {
                if fields.join(" ") != HEADER {
                    return Err(format!("line {line_no}: header mismatch"));
                }
                saw_header = true;
                continue;
            }
            if fields.len() != 17 {
                let count = fields.len();
                return Err(format!("line {line_no}: expected 17 fields, found {count}"));
            }
            rows.push(Row {
                label: fields[0].to_string(),
                fact: Fact {
                    scope_changed: parse_bool(line_no, fields[1])?,
                    same_scope: parse_bool(line_no, fields[2])?,
                    revision: parse_revision(line_no, fields[3])?,
                    arrival: parse_arrival(line_no, fields[4])?,
                    disposition: parse_disposition(line_no, fields[5])?,
                    alert: parse_bool(line_no, fields[6])?,
                    read: parse_bool(line_no, fields[7])?,
                    explicit_unread: parse_bool(line_no, fields[8])?,
                    settled: parse_bool(line_no, fields[9])?,
                    outstanding: parse_bool(line_no, fields[10])?,
                    permission: parse_bool(line_no, fields[11])?,
                    preference: parse_bool(line_no, fields[12])?,
                    foreground: parse_bool(line_no, fields[13])?,
                },
                decision: Decision {
                    effect: parse_effect(line_no, fields[14])?,
                    accept: parse_bool(line_no, fields[15])?,
                    remember: parse_bool(line_no, fields[16])?,
                },
            });
        }
        if !saw_header {
            return Err("missing header".to_string());
        }
        Ok(rows)
    }

    fn tsv_rows() -> Vec<Row> {
        parse_table(include_str!("../vectors/presentation.tsv")).expect("tsv parses")
    }

    fn find<'a>(rows: &'a [Row], label: &str) -> &'a Row {
        rows.iter()
            .find(|row| row.label == label)
            .unwrap_or_else(|| panic!("missing {label}"))
    }

    struct Record {
        settled: bool,
        stored_revision: bool,
    }

    fn apply(record: &mut Record, fact: Fact) -> Decision {
        let decision = decide(fact);
        if decision.effect == Effect::Reset {
            return decision;
        }
        if decision.accept {
            record.stored_revision = true;
        }
        if decision.remember {
            record.settled = true;
        }
        decision
    }

    #[test]
    fn tsv_vectors_match_decide_with_unique_labels() {
        let rows = tsv_rows();
        assert!(!rows.is_empty());
        assert!(rows.len() >= 44, "unexpected row count {}", rows.len());
        let mut labels = BTreeSet::new();
        for row in &rows {
            assert!(
                labels.insert(row.label.as_str()),
                "duplicate vector label {}",
                row.label
            );
            assert_eq!(decide(row.fact), row.decision, "{}", row.label);
        }
    }

    #[test]
    fn serde_tokens_use_snake_case() {
        assert_eq!(
            serde_json::to_string(&Revision::Absent).unwrap(),
            "\"absent\""
        );
        assert_eq!(
            serde_json::to_string(&Arrival::CatchUp).unwrap(),
            "\"catch_up\""
        );
        assert_eq!(
            serde_json::to_string(&Disposition::Withdrawn).unwrap(),
            "\"withdrawn\""
        );
        assert_eq!(serde_json::to_string(&Effect::Local).unwrap(), "\"local\"");
    }

    #[test]
    fn parser_rejects_an_unknown_token() {
        let text = "\
case scope_changed same_scope revision arrival disposition alert read explicit_unread settled outstanding permission preference foreground effect accept remember
bogus 0 1 nope live event 1 0 0 0 0 1 1 0 local 1 1
";
        let err = parse_table(text).expect_err("unknown revision");
        assert!(err.contains("nope"), "{err}");
    }

    #[test]
    fn sequence_invariants_hold_from_tsv_vectors() {
        let rows = tsv_rows();

        let mut caught_up = Record {
            settled: false,
            stored_revision: false,
        };
        let first = find(&rows, "snapshot_alert");
        assert_eq!(apply(&mut caught_up, first.fact), first.decision);
        assert!(caught_up.stored_revision && !caught_up.settled);
        let second = find(&rows, "duplicate_after_catch_up");
        assert_eq!(apply(&mut caught_up, second.fact).effect, Effect::Ignore);
        assert!(!caught_up.settled);

        let mut perm = Record {
            settled: false,
            stored_revision: false,
        };
        let missed = find(&rows, "permission_off");
        assert_eq!(apply(&mut perm, missed.fact), missed.decision);
        assert!(perm.stored_revision && !perm.settled);
        let later = find(&rows, "live_background");
        assert_eq!(apply(&mut perm, later.fact).effect, Effect::Local);

        let mut sealed = Record {
            settled: false,
            stored_revision: false,
        };
        let unread = find(&rows, "sealed_unread");
        let dec = apply(&mut sealed, unread.fact);
        assert!(dec.remember && !dec.accept && sealed.settled && !sealed.stored_revision);
        let again = find(&rows, "sealed_again");
        assert_eq!(apply(&mut sealed, again.fact).effect, Effect::Ignore);

        let clear = find(&rows, "selective_clear");
        let keep = find(&rows, "selective_keep");
        assert_eq!(decide(clear.fact), clear.decision);
        assert_eq!(decide(keep.fact), keep.decision);
    }
}
