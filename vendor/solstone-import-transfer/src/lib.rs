// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Pure decisions for desktop imports. The caller owns bytes, identity checks,
//! persistence and cancellation. A PUT receipt and a status GET are different
//! evidence. Only the latter can resolve an unanswered write.
#![forbid(unsafe_code)]

pub mod download;
pub mod mobile;

use std::time::Duration;

pub const RETRY_SECONDS: [u64; 6] = [1, 2, 5, 10, 30, 60];
pub const CHECKSUM_RETRIES: u32 = 3;
pub const MAX_CHUNK: u64 = 8 * 1024 * 1024;

pub fn retry_seconds(step: usize) -> u64 {
    RETRY_SECONDS[step.min(RETRY_SECONDS.len() - 1)]
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Policy {
    Prompt,
    Projected,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Window {
    pub advertised: u64,
    // Linux persists the override separately, even when temporarily capped.
    pub limit: Option<u64>,
}

impl Window {
    pub fn size(self) -> u64 {
        self.limit.unwrap_or(self.advertised).min(self.advertised)
    }

    pub fn next_len(self, offset: u64, total: u64) -> Option<u64> {
        let size = self.size();
        (size > 0 && self.advertised <= MAX_CHUNK && offset < total)
            .then(|| size.min(total - offset))
    }

    // The caller has checked the session ID and file identity. Do not consume
    // timeout evidence on a stale answer. A real conflict may rewind the cursor.
    pub fn resumed(
        self,
        policy: Policy,
        previous: Option<u64>,
        unanswered: Option<u64>,
        offset: u64,
        total: u64,
    ) -> Option<Self> {
        if offset > total || total == 0 || !(1..=MAX_CHUNK).contains(&self.advertised) {
            return None;
        }
        let mut next = Self {
            limit: self.limit.filter(|n| *n > 0),
            ..self
        };
        if let (Some(old), Some(sent)) = (previous, unanswered) {
            if offset < old {
                return None;
            }
            if offset == old {
                let floor = match policy {
                    Policy::Prompt => 1024,
                    Policy::Projected => 64 * 1024,
                };
                let smaller = (sent / 2).clamp(floor, 512 * 1024);
                next.limit = Some(smaller.min(next.limit.unwrap_or(smaller)));
            }
        }
        Some(next)
    }

    // Returns the new window and number of consecutive fast receipts.
    pub fn after_receipt(
        self,
        policy: Policy,
        streak: u8,
        sent: u64,
        elapsed: Duration,
    ) -> (Self, u8) {
        let size = self.size();
        if sent != size
            || size == 0
            || self.advertised > MAX_CHUNK
            || self.limit != Some(size)
            || (policy == Policy::Projected && size >= self.advertised)
        {
            return (self, 0);
        }
        match policy {
            Policy::Prompt if elapsed > Duration::from_secs(4) => return (self, 0),
            Policy::Projected => {
                if elapsed > Duration::from_millis(8000 * size / self.advertised) {
                    return (self, 0);
                }
                if streak == 0 {
                    return (self, 1);
                }
            }
            _ => {}
        }
        let doubled = size * 2;
        (
            Self {
                limit: (doubled < self.advertised).then_some(doubled),
                ..self
            },
            0,
        )
    }
}

pub fn valid_receipt(
    offset: u64,
    total: u64,
    sent: u64,
    next: u64,
    reported: u64,
    complete: bool,
) -> bool {
    (1..=MAX_CHUNK).contains(&sent)
        && total == reported
        && next <= total
        && offset.checked_add(sent) == Some(next)
        && complete == (next == total)
}

pub fn confirmation_required(kind: &str) -> bool {
    kind == "confirmation_required" || kind.ends_with("_confirmation_required")
}

pub fn confirmed(status: &str, active: bool, saved_state: &str) -> bool {
    active
        || saved_state == "consumed"
        || matches!(
            status,
            "running" | "success" | "failed" | "unconfirmed" | "noted" | "unavailable"
        )
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Answer {
    Staged,
    Started,
    Duplicate,
    Review,
    Other,
}

/// These are protocol markers. The caller must still check path, timestamp,
/// task and item identifiers before applying the result.
pub fn answer(http: u16, start: bool, status: &str, reason: &str, kind: &str) -> Answer {
    match (http, start, status) {
        (200, false, "staged") => Answer::Staged,
        (200, true, "ok") => Answer::Started,
        (400, _, _) if duplicate(reason, kind) => Answer::Duplicate,
        (409, true, _) if reason == "import_preview_required" && confirmation_required(kind) => {
            Answer::Review
        }
        _ => Answer::Other,
    }
}

fn duplicate(reason: &str, kind: &str) -> bool {
    reason == "invalid_operation_for_state" && kind == "already_imported"
}

/// Unlike the legacy 400, the create replay includes an explicit nullable ID.
pub fn create_duplicate(
    http: u16,
    status: &str,
    reason: &str,
    kind: &str,
    string_or_null_id: bool,
) -> bool {
    http == 200 && status == "already_imported" && duplicate(reason, kind) && string_or_null_id
}

#[cfg(test)]
mod tests;
