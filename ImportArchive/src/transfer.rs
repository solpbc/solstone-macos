// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use solstone_import_transfer::{self as transfer, Answer, Policy, Window};
use std::time::Duration;

#[unsafe(no_mangle)]
pub extern "C" fn sol_import_resume(
    advertised: i64,
    current: i64,
    previous: i64,
    unanswered: i64,
    offset: i64,
    total: i64,
) -> i64 {
    if advertised <= 0 || current <= 0 || offset < 0 || total <= 0 {
        return 0;
    }
    Window {
        advertised: advertised as u64,
        limit: Some(current as u64),
    }
    .resumed(
        Policy::Projected,
        u64::try_from(previous).ok(),
        u64::try_from(unanswered).ok(),
        offset as u64,
        total as u64,
    )
    .map_or(0, |w| w.size() as i64)
}

#[unsafe(no_mangle)]
pub extern "C" fn sol_import_length(current: i64, offset: i64, total: i64) -> i64 {
    if current <= 0 || offset < 0 || total <= 0 {
        return 0;
    }
    Window {
        advertised: current as u64,
        limit: None,
    }
    .next_len(offset as u64, total as u64)
    .unwrap_or_default() as i64
}

#[unsafe(no_mangle)]
pub extern "C" fn sol_import_receipt(
    offset: i64,
    total: i64,
    sent: i64,
    next: i64,
    reported: i64,
    complete: bool,
) -> bool {
    offset >= 0
        && total > 0
        && sent > 0
        && next >= 0
        && reported > 0
        && transfer::valid_receipt(
            offset as u64,
            total as u64,
            sent as u64,
            next as u64,
            reported as u64,
            complete,
        )
}

#[repr(C)]
pub struct Growth {
    size: i64,
    streak: u8,
}

#[unsafe(no_mangle)]
pub extern "C" fn sol_import_growth(
    advertised: i64,
    current: i64,
    streak: u8,
    sent: i64,
    elapsed_ms: u64,
) -> Growth {
    if advertised <= 0 || current <= 0 || sent <= 0 {
        return Growth { size: 0, streak: 0 };
    }
    let (next, streak) = Window {
        advertised: advertised as u64,
        limit: Some(current as u64),
    }
    .after_receipt(
        Policy::Projected,
        streak,
        sent as u64,
        Duration::from_millis(elapsed_ms),
    );
    Growth {
        size: next.size() as i64,
        streak,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sol_import_retry_seconds(step: usize) -> u64 {
    transfer::retry_seconds(step)
}

#[unsafe(no_mangle)]
pub extern "C" fn sol_import_checksum_retries() -> u32 {
    transfer::CHECKSUM_RETRIES
}

#[repr(C)]
pub struct Text {
    data: *const u8,
    length: usize,
}

impl Text {
    // Only the bridge constructs Text. Protocol words are short, bounded UTF-8.
    fn word(&self) -> &str {
        if self.data.is_null() || self.length > 1024 {
            return "";
        }
        // SAFETY: The Swift caller lends the entire immutable range until return.
        let bytes = unsafe { std::slice::from_raw_parts(self.data, self.length) };
        std::str::from_utf8(bytes).unwrap_or_default()
    }
}

/// # Safety
/// All non-null text ranges must remain readable and immutable until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sol_import_answer(
    http: u16,
    start: bool,
    status: Text,
    reason: Text,
    kind: Text,
) -> u8 {
    match transfer::answer(http, start, status.word(), reason.word(), kind.word()) {
        Answer::Other => 0,
        Answer::Staged => 1,
        Answer::Started => 2,
        Answer::Duplicate => 3,
        Answer::Review => 4,
    }
}

/// # Safety
/// All non-null text ranges must remain readable and immutable until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sol_import_duplicate(
    http: u16,
    status: Text,
    reason: Text,
    kind: Text,
    has_nullable_id: bool,
) -> bool {
    transfer::create_duplicate(
        http,
        status.word(),
        reason.word(),
        kind.word(),
        has_nullable_id,
    )
}

/// # Safety
/// All non-null text ranges must remain readable and immutable until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sol_import_confirmed(
    status: Text,
    active: bool,
    saved_state: Text,
) -> bool {
    transfer::confirmed(status.word(), active, saved_state.word())
}
