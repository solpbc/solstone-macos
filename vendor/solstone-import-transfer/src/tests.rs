// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::*;

const MIB: u64 = 1024 * 1024;
const NORMAL: Window = Window {
    advertised: 4 * MIB,
    limit: None,
};

#[test]
fn only_exact_receipts_authorize_progress() {
    assert!(valid_receipt(7, 12, 5, 12, 12, true));
    assert!(valid_receipt(7, 13, 5, 12, 13, false));
    for (offset, total, sent, next, reported, complete) in [
        (7, 12, 5, 7, 12, false),
        (7, 12, 5, 11, 12, false),
        (7, 13, 5, 13, 13, true),
        (7, 12, 5, 12, 12, false),
        (7, 12, 5, 12, 13, false),
        (7, 11, 5, 12, 11, false),
        (7, 12, 0, 7, 12, false),
        (u64::MAX, u64::MAX, 1, 0, u64::MAX, false),
    ] {
        assert!(!valid_receipt(
            offset, total, sent, next, reported, complete
        ));
    }
}

#[test]
fn unanswered_evidence_and_server_corrections_are_distinct() {
    for (policy, floor) in [(Policy::Prompt, 1024), (Policy::Projected, 65536)] {
        let resume = |old, sent, new| NORMAL.resumed(policy, Some(old), sent, new, 9 * MIB);
        assert_eq!(resume(8, Some(4), 7), None);
        assert_eq!(resume(8, None, 7), Some(NORMAL));
        assert_eq!(resume(8, Some(4), 12), Some(NORMAL));
        let reduced = resume(8, Some(4 * MIB), 8).unwrap();
        assert_eq!(reduced.size(), MIB / 2);
        assert_eq!(resume(8, Some(10), 8).unwrap().size(), floor);
        assert_eq!(reduced.next_len(8, 18), Some(10));
        assert_eq!(reduced.next_len(18, 18), None);
        assert_eq!(reduced.next_len(19, 18), None);
        let capped = Window {
            advertised: 128,
            ..reduced
        };
        assert_eq!(capped.next_len(0, 1000), Some(128));
        assert_eq!(
            capped.after_receipt(policy, 0, 128, Duration::ZERO),
            (capped, 0)
        );
        assert_eq!(resume(0, None, 10 * MIB), None);
    }
}

#[test]
fn growth_thresholds_preserve_fractional_time_and_short_tails() {
    let w = Window {
        limit: Some(MIB / 2),
        ..NORMAL
    };
    let ms = Duration::from_millis;
    assert_eq!(
        w.after_receipt(Policy::Prompt, 0, w.size(), ms(4000))
            .0
            .size(),
        MIB
    );
    assert_eq!(
        w.after_receipt(
            Policy::Prompt,
            0,
            w.size(),
            ms(4000) + Duration::from_nanos(1)
        ),
        (w, 0)
    );
    assert_eq!(
        w.after_receipt(Policy::Projected, 0, w.size(), ms(1000)),
        (w, 1)
    );
    assert_eq!(
        w.after_receipt(Policy::Projected, 1, w.size(), ms(1000))
            .0
            .size(),
        MIB
    );
    assert_eq!(
        w.after_receipt(
            Policy::Projected,
            1,
            w.size(),
            ms(1000) + Duration::from_nanos(1)
        ),
        (w, 0)
    );
    assert_eq!(
        w.after_receipt(Policy::Projected, 1, w.size() - 1, ms(1)),
        (w, 0)
    );
    assert_eq!(retry_seconds(usize::MAX), 60);
}

#[test]
fn duplicate_and_review_evidence_never_substitute_for_each_other() {
    let reason = "invalid_operation_for_state";
    let kind = "already_imported";
    assert_eq!(answer(400, false, "", reason, kind), Answer::Duplicate);
    assert!(create_duplicate(200, kind, reason, kind, true));
    assert!(!create_duplicate(200, kind, reason, kind, false));
    assert!(!create_duplicate(200, kind, "", kind, true));
    assert!(!create_duplicate(201, kind, reason, kind, true));
    assert_eq!(answer(200, true, "staged", "", ""), Answer::Other);
    assert_eq!(answer(200, false, "ok", "", ""), Answer::Other);
    assert_eq!(
        answer(
            409,
            true,
            "",
            "import_preview_required",
            "body_confirmation_required"
        ),
        Answer::Review
    );
    assert_eq!(
        answer(
            409,
            false,
            "",
            "import_preview_required",
            "confirmation_required"
        ),
        Answer::Other
    );
    assert!(!confirmed("pending", false, "unknown"));
    assert!(confirmed("pending", false, "consumed"));
}

// Compare each policy to the pre-extraction rules under identical synthetic
// schedules. Model wire bytes, not just successful replies.
#[test]
fn slow_then_fast_replays_match_the_previous_schedules() {
    for (route, rtt) in [("direct", 20), ("relay", 350)] {
        for policy in [Policy::Prompt, Policy::Projected] {
            let mut w = NORMAL;
            let mut streak = 0;
            let mut old_size = w.size();
            let mut old_fast = 0;
            let total = 24 * MIB + 13;
            let (mut offset, mut elapsed, mut attempted, mut requests) = (0, 0, 0, 0);
            while offset < total {
                let sent = w.next_len(offset, total).unwrap();
                assert_eq!(sent, old_size.min(total - offset));
                attempted += sent;
                requests += 1;
                let ms = rtt + sent * 1000 / if offset < 2 * MIB { MIB / 2 } else { 8 * MIB };
                if ms > 5000 || requests == 3 {
                    // A stall accepts nothing. The third response alone is lost.
                    let acknowledged = if requests == 3 { offset + sent } else { offset };
                    elapsed += 5000 + 1000 * retry_seconds(0) + rtt;
                    w = w
                        .resumed(policy, Some(offset), Some(sent), acknowledged, total)
                        .unwrap();
                    if acknowledged == offset {
                        old_size = (sent / 2).min(512 * 1024);
                    }
                    offset = acknowledged;
                    streak = 0;
                    old_fast = 0;
                } else {
                    assert!(valid_receipt(
                        offset,
                        total,
                        sent,
                        offset + sent,
                        total,
                        offset + sent == total
                    ));
                    (w, streak) = w.after_receipt(policy, streak, sent, Duration::from_millis(ms));
                    let fast = match policy {
                        Policy::Prompt => ms <= 4000,
                        Policy::Projected => ms <= 8000 * old_size / (4 * MIB),
                    };
                    if sent == old_size && fast {
                        old_fast += 1;
                        if policy == Policy::Prompt || old_fast == 2 {
                            old_size = (old_size * 2).min(4 * MIB);
                            old_fast = 0;
                        }
                    } else {
                        old_fast = 0;
                    }
                    offset += sent;
                    elapsed += ms;
                }
                assert!(requests < 100);
            }
            assert_eq!(offset, total);
            assert_eq!(attempted - total, 4 * MIB);
            println!(
                "{route} {policy:?} {requests} PUTs, {elapsed} ms, {} repeated bytes",
                attempted - total
            );
        }
    }
}
