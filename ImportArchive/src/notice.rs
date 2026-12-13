// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! One C call for the shared notice decision. Codes outside the table fail closed.

use solstone_notice_presentation::{Arrival, Disposition, Effect, Fact, Revision, decide};

fn bit(value: u8) -> Option<bool> {
    match value {
        0 => Some(false),
        1 => Some(true),
        _ => None,
    }
}

fn revision(code: u8) -> Option<Revision> {
    match code {
        0 => Some(Revision::Absent),
        1 => Some(Revision::Older),
        2 => Some(Revision::Same),
        3 => Some(Revision::Newer),
        _ => None,
    }
}

fn arrival(code: u8) -> Option<Arrival> {
    match code {
        0 => Some(Arrival::Live),
        1 => Some(Arrival::CatchUp),
        2 => Some(Arrival::Repeat),
        3 => Some(Arrival::Sealed),
        _ => None,
    }
}

fn disposition(code: u8) -> Option<Option<Disposition>> {
    match code {
        0 => Some(None),
        1 => Some(Some(Disposition::Event)),
        2 => Some(Some(Disposition::Active)),
        3 => Some(Some(Disposition::Resolved)),
        4 => Some(Some(Disposition::Withdrawn)),
        _ => None,
    }
}

fn pack(effect: Effect, accept: bool, remember: bool) -> u32 {
    let code = match effect {
        Effect::Ignore => 0,
        Effect::Reset => 1,
        Effect::Clear => 2,
        Effect::Inline => 3,
        Effect::Local => 4,
        Effect::Sealed => 5,
    };
    code | (u32::from(accept) << 8) | (u32::from(remember) << 16)
}

/// `effect` is the low byte, `accept` the next, `remember` the next.
/// An unknown code returns ignore, accept 0, remember 0.
#[unsafe(no_mangle)]
pub extern "C" fn sol_notice_decide(
    scope_changed: u8,
    same_scope: u8,
    revision_code: u8,
    arrival_code: u8,
    disposition_code: u8,
    alert: u8,
    read: u8,
    explicit_unread: u8,
    settled: u8,
    outstanding: u8,
    permission: u8,
    preference: u8,
    foreground: u8,
) -> u32 {
    let Some(scope_changed) = bit(scope_changed) else { return 0 };
    let Some(same_scope) = bit(same_scope) else { return 0 };
    let Some(revision) = revision(revision_code) else { return 0 };
    let Some(arrival) = arrival(arrival_code) else { return 0 };
    let Some(disposition) = disposition(disposition_code) else { return 0 };
    let Some(alert) = bit(alert) else { return 0 };
    let Some(read) = bit(read) else { return 0 };
    let Some(explicit_unread) = bit(explicit_unread) else { return 0 };
    let Some(settled) = bit(settled) else { return 0 };
    let Some(outstanding) = bit(outstanding) else { return 0 };
    let Some(permission) = bit(permission) else { return 0 };
    let Some(preference) = bit(preference) else { return 0 };
    let Some(foreground) = bit(foreground) else { return 0 };
    let decision = decide(Fact {
        scope_changed,
        same_scope,
        revision,
        arrival,
        disposition,
        alert,
        read,
        explicit_unread,
        settled,
        outstanding,
        permission,
        preference,
        foreground,
    });
    pack(decision.effect, decision.accept, decision.remember)
}
