// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Decides whether one notice should be ignored, reset, cleared, shown in the
//! open view, or posted once. The caller owns revision order, permission,
//! storage and the operating-system handle.
#![forbid(unsafe_code)]

/// How the incoming journal revision compares with the one the caller stored.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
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
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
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
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Disposition {
    Event,
    Active,
    Resolved,
    Withdrawn,
}

/// What the caller should do for this identity.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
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
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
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
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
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

    struct Case {
        label: &'static str,
        fact: Fact,
        decision: Decision,
    }

    const LIVE: Fact = Fact {
        scope_changed: false,
        same_scope: true,
        revision: Revision::Newer,
        arrival: Arrival::Live,
        disposition: Some(Disposition::Event),
        alert: true,
        read: false,
        explicit_unread: false,
        settled: false,
        outstanding: false,
        permission: true,
        preference: true,
        foreground: false,
    };

    const SEALED: Fact = Fact {
        arrival: Arrival::Sealed,
        revision: Revision::Absent,
        disposition: Some(Disposition::Event),
        ..LIVE
    };

    const LABELS: &[&str] = &[
        "live_background",
        "live_foreground",
        "live_event",
        "catch_up",
        "catch_up_foreground",
        "snapshot_alert",
        "live_after_known",
        "permission_off",
        "permission_off_outstanding",
        "preference_off",
        "preference_off_outstanding",
        "duplicate_same",
        "duplicate_after_catch_up",
        "stale_cancel",
        "pairing_change",
        "generation_change",
        "wrong_scope_cancel",
        "selective_clear",
        "selective_keep",
        "read_outstanding",
        "read_settled",
        "resolved_outstanding",
        "resolved_alert",
        "withdrawn_settled",
        "explicit_unread",
        "alert_false",
        "repeat_newer",
        "outstanding_blocks_second",
        "sealed_background",
        "sealed_foreground",
        "sealed_event",
        "sealed_active_alert",
        "sealed_read",
        "sealed_read_outstanding",
        "sealed_unread",
        "sealed_resolved",
        "sealed_resolved_outstanding",
        "sealed_withdrawn",
        "sealed_withdrawn_outstanding",
        "sealed_again",
        "sealed_permission_off",
        "sealed_permission_off_outstanding",
        "sealed_with_revision",
        "live_without_revision",
    ];

    fn decision(effect: Effect, accept: bool, remember: bool) -> Decision {
        Decision {
            effect,
            accept,
            remember,
        }
    }

    fn cases() -> Vec<Case> {
        vec![
            Case {
                label: "live_background",
                fact: LIVE,
                decision: decision(Effect::Local, true, true),
            },
            Case {
                label: "live_foreground",
                fact: Fact {
                    foreground: true,
                    ..LIVE
                },
                decision: decision(Effect::Inline, true, true),
            },
            Case {
                label: "live_event",
                fact: Fact {
                    disposition: Some(Disposition::Active),
                    ..LIVE
                },
                decision: decision(Effect::Local, true, true),
            },
            Case {
                label: "catch_up",
                fact: Fact {
                    alert: false,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, true, false),
            },
            Case {
                label: "catch_up_foreground",
                fact: Fact {
                    alert: false,
                    foreground: true,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, true, false),
            },
            Case {
                label: "snapshot_alert",
                fact: Fact {
                    arrival: Arrival::CatchUp,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, true, false),
            },
            Case {
                label: "live_after_known",
                fact: Fact {
                    settled: true,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, true, false),
            },
            Case {
                label: "permission_off",
                fact: Fact {
                    permission: false,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, true, false),
            },
            Case {
                label: "permission_off_outstanding",
                fact: Fact {
                    permission: false,
                    outstanding: true,
                    ..LIVE
                },
                decision: decision(Effect::Clear, true, false),
            },
            Case {
                label: "preference_off",
                fact: Fact {
                    preference: false,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, true, false),
            },
            Case {
                label: "preference_off_outstanding",
                fact: Fact {
                    preference: false,
                    outstanding: true,
                    ..LIVE
                },
                decision: decision(Effect::Clear, true, false),
            },
            Case {
                label: "duplicate_same",
                fact: Fact {
                    revision: Revision::Same,
                    settled: true,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, false, false),
            },
            Case {
                label: "duplicate_after_catch_up",
                fact: Fact {
                    revision: Revision::Same,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, false, false),
            },
            Case {
                label: "stale_cancel",
                fact: Fact {
                    revision: Revision::Older,
                    disposition: Some(Disposition::Withdrawn),
                    outstanding: true,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, false, false),
            },
            Case {
                label: "pairing_change",
                fact: Fact {
                    scope_changed: true,
                    ..LIVE
                },
                decision: decision(Effect::Reset, false, false),
            },
            Case {
                label: "generation_change",
                fact: Fact {
                    scope_changed: true,
                    ..LIVE
                },
                decision: decision(Effect::Reset, false, false),
            },
            Case {
                label: "wrong_scope_cancel",
                fact: Fact {
                    same_scope: false,
                    disposition: Some(Disposition::Withdrawn),
                    outstanding: true,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, false, false),
            },
            Case {
                label: "selective_clear",
                fact: Fact {
                    disposition: Some(Disposition::Withdrawn),
                    outstanding: true,
                    ..LIVE
                },
                decision: decision(Effect::Clear, true, true),
            },
            Case {
                label: "selective_keep",
                fact: Fact {
                    revision: Revision::Older,
                    outstanding: true,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, false, false),
            },
            Case {
                label: "read_outstanding",
                fact: Fact {
                    read: true,
                    outstanding: true,
                    ..LIVE
                },
                decision: decision(Effect::Clear, true, true),
            },
            Case {
                label: "read_settled",
                fact: Fact { read: true, ..LIVE },
                decision: decision(Effect::Ignore, true, true),
            },
            Case {
                label: "resolved_outstanding",
                fact: Fact {
                    disposition: Some(Disposition::Resolved),
                    outstanding: true,
                    ..LIVE
                },
                decision: decision(Effect::Clear, true, true),
            },
            Case {
                label: "resolved_alert",
                fact: Fact {
                    disposition: Some(Disposition::Resolved),
                    ..LIVE
                },
                decision: decision(Effect::Ignore, true, true),
            },
            Case {
                label: "withdrawn_settled",
                fact: Fact {
                    disposition: Some(Disposition::Withdrawn),
                    ..LIVE
                },
                decision: decision(Effect::Ignore, true, true),
            },
            Case {
                label: "explicit_unread",
                fact: Fact {
                    explicit_unread: true,
                    outstanding: true,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, true, true),
            },
            Case {
                label: "alert_false",
                fact: Fact {
                    alert: false,
                    outstanding: true,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, true, false),
            },
            Case {
                label: "repeat_newer",
                fact: Fact {
                    arrival: Arrival::Repeat,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, true, false),
            },
            Case {
                label: "outstanding_blocks_second",
                fact: Fact {
                    outstanding: true,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, true, false),
            },
            Case {
                label: "sealed_background",
                fact: Fact {
                    disposition: None,
                    ..SEALED
                },
                decision: decision(Effect::Sealed, false, true),
            },
            Case {
                label: "sealed_foreground",
                fact: Fact {
                    foreground: true,
                    ..SEALED
                },
                decision: decision(Effect::Inline, false, true),
            },
            Case {
                label: "sealed_event",
                fact: Fact {
                    disposition: Some(Disposition::Active),
                    alert: false,
                    ..SEALED
                },
                decision: decision(Effect::Sealed, false, true),
            },
            Case {
                label: "sealed_active_alert",
                fact: Fact {
                    disposition: Some(Disposition::Active),
                    ..SEALED
                },
                decision: decision(Effect::Sealed, false, true),
            },
            Case {
                label: "sealed_read",
                fact: Fact {
                    read: true,
                    ..SEALED
                },
                decision: decision(Effect::Ignore, false, true),
            },
            Case {
                label: "sealed_read_outstanding",
                fact: Fact {
                    read: true,
                    outstanding: true,
                    ..SEALED
                },
                decision: decision(Effect::Clear, false, true),
            },
            Case {
                label: "sealed_unread",
                fact: Fact {
                    explicit_unread: true,
                    ..SEALED
                },
                decision: decision(Effect::Ignore, false, true),
            },
            Case {
                label: "sealed_resolved",
                fact: Fact {
                    disposition: Some(Disposition::Resolved),
                    ..SEALED
                },
                decision: decision(Effect::Ignore, false, true),
            },
            Case {
                label: "sealed_resolved_outstanding",
                fact: Fact {
                    disposition: Some(Disposition::Resolved),
                    outstanding: true,
                    ..SEALED
                },
                decision: decision(Effect::Clear, false, true),
            },
            Case {
                label: "sealed_withdrawn",
                fact: Fact {
                    disposition: Some(Disposition::Withdrawn),
                    ..SEALED
                },
                decision: decision(Effect::Ignore, false, true),
            },
            Case {
                label: "sealed_withdrawn_outstanding",
                fact: Fact {
                    disposition: Some(Disposition::Withdrawn),
                    outstanding: true,
                    ..SEALED
                },
                decision: decision(Effect::Clear, false, true),
            },
            Case {
                label: "sealed_again",
                fact: Fact {
                    settled: true,
                    ..SEALED
                },
                decision: decision(Effect::Ignore, false, false),
            },
            Case {
                label: "sealed_permission_off",
                fact: Fact {
                    permission: false,
                    ..SEALED
                },
                decision: decision(Effect::Ignore, false, false),
            },
            Case {
                label: "sealed_permission_off_outstanding",
                fact: Fact {
                    permission: false,
                    outstanding: true,
                    ..SEALED
                },
                decision: decision(Effect::Clear, false, false),
            },
            Case {
                label: "sealed_with_revision",
                fact: Fact {
                    arrival: Arrival::Sealed,
                    revision: Revision::Newer,
                    disposition: None,
                    ..LIVE
                },
                decision: decision(Effect::Ignore, false, false),
            },
            Case {
                label: "live_without_revision",
                fact: Fact {
                    revision: Revision::Absent,
                    disposition: Some(Disposition::Active),
                    ..LIVE
                },
                decision: decision(Effect::Ignore, false, false),
            },
        ]
    }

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

    fn find(label: &str) -> Case {
        cases()
            .into_iter()
            .find(|case| case.label == label)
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
    fn literals_are_what_decide_returns() {
        let found = cases();
        assert_eq!(found.len(), LABELS.len());
        for (case, label) in found.iter().zip(LABELS) {
            assert_eq!(case.label, *label);
            let got = decide(case.fact);
            assert_eq!(got, case.decision, "{label}");
        }
    }

    #[test]
    fn tsv_matches_the_literals() {
        let rows = parse_table(include_str!("../vectors/presentation.tsv")).expect("tsv parses");
        let found = cases();
        assert_eq!(rows.len(), found.len());
        for (row, case) in rows.iter().zip(found.iter()) {
            assert_eq!(row.label, case.label);
            let label = case.label;
            assert_eq!(row.fact, case.fact, "{label}");
            assert_eq!(row.decision, case.decision, "{label}");
        }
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
    fn caught_up_alert_does_not_ring_on_the_same_revision() {
        let mut record = Record {
            settled: false,
            stored_revision: false,
        };
        let first = find("snapshot_alert");
        let decision = apply(&mut record, first.fact);
        assert_eq!(decision, first.decision);
        assert!(record.stored_revision);
        assert!(!record.settled);
        let second = find("duplicate_after_catch_up");
        assert!(!second.fact.settled);
        assert_eq!(second.fact.revision, Revision::Same);
        assert_eq!(apply(&mut record, second.fact).effect, Effect::Ignore);
        assert!(!record.settled);
    }

    #[test]
    fn permission_miss_leaves_a_later_revision_free_to_ring() {
        let mut record = Record {
            settled: false,
            stored_revision: false,
        };
        let missed = find("permission_off");
        assert_eq!(apply(&mut record, missed.fact), missed.decision);
        assert!(record.stored_revision);
        assert!(!record.settled);
        let later = find("live_background");
        assert_eq!(later.fact.revision, Revision::Newer);
        assert_eq!(apply(&mut record, later.fact).effect, Effect::Local);
    }

    #[test]
    fn sealed_unread_settles_without_storing_a_revision() {
        let mut record = Record {
            settled: false,
            stored_revision: false,
        };
        let unread = find("sealed_unread");
        let decision = apply(&mut record, unread.fact);
        assert!(decision.remember);
        assert!(!decision.accept);
        assert!(record.settled);
        assert!(!record.stored_revision);
        let again = find("sealed_again");
        assert!(again.fact.settled);
        let kept = apply(&mut record, again.fact);
        assert_eq!(kept.effect, Effect::Ignore);
        assert!(!kept.remember);
        assert!(record.settled);
    }

    #[test]
    fn selective_clear_and_keep_do_not_depend_on_call_order() {
        let clear = find("selective_clear");
        let keep = find("selective_keep");
        assert_eq!(decide(clear.fact), clear.decision);
        assert_eq!(decide(keep.fact), keep.decision);
        assert_eq!(decide(keep.fact), keep.decision);
        assert_eq!(decide(clear.fact), clear.decision);
    }
}
