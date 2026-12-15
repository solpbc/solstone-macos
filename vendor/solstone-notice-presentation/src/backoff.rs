// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Saturating exponential backoff and deterministic jitter helpers.

/// Saturating exponential backoff in milliseconds.
///
/// Returns `0` when `consecutive_errors == 0`. Otherwise computes
/// `floor * 2^min(consecutive_errors - 1, 10)` clamped to `max_ms`, where
/// `floor = min_ms.min(max_ms)`.
pub fn backoff_ms(consecutive_errors: u32, min_ms: u64, max_ms: u64) -> u64 {
    if consecutive_errors == 0 || max_ms == 0 {
        return 0;
    }
    let floor = min_ms.min(max_ms);
    let shift = consecutive_errors.saturating_sub(1).min(10);
    let factor = 1u64 << shift;
    floor.saturating_mul(factor).min(max_ms)
}

/// Deterministic symmetric jitter around `base_ms` by up to `±jitter_pct%`
/// (clamped to `0..=100`). Uses no OS RNG or syscalls.
pub fn jitter_ms(base_ms: u64, seed: u64, jitter_pct: u8) -> u64 {
    if base_ms == 0 || jitter_pct == 0 {
        return base_ms;
    }
    let pct = u128::from(jitter_pct.min(100));
    let base = u128::from(base_ms);
    let spread = (base * pct) / 100;
    if spread == 0 {
        return base_ms;
    }
    let span = spread * 2 + 1;
    let offset = u128::from(mix64(seed)) % span;
    let adjusted = base - spread + offset;
    adjusted.min(u128::from(u64::MAX)) as u64
}

/// Saturating exponential backoff combined with deterministic symmetric jitter,
/// clamped to `[min_ms.min(max_ms), max_ms]` when `consecutive_errors > 0`.
pub fn backoff_with_jitter_ms(
    consecutive_errors: u32,
    min_ms: u64,
    max_ms: u64,
    seed: u64,
    jitter_pct: u8,
) -> u64 {
    let base = backoff_ms(consecutive_errors, min_ms, max_ms);
    if base == 0 {
        return 0;
    }
    let floor = min_ms.min(max_ms);
    jitter_ms(base, seed, jitter_pct).clamp(floor, max_ms)
}

/// SplitMix64 mixing function for deterministic jitter dispersion.
fn mix64(mut x: u64) -> u64 {
    x = x.wrapping_add(0x9e37_79b9_7f4a_7c15);
    x = (x ^ (x >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    x = (x ^ (x >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    x ^ (x >> 31)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;

    #[test]
    fn backoff_progresses_exponentially_and_saturates() {
        assert_eq!(backoff_ms(0, 1_000, 60_000), 0);
        assert_eq!(backoff_ms(1, 1_000, 60_000), 1_000);
        assert_eq!(backoff_ms(2, 1_000, 60_000), 2_000);
        assert_eq!(backoff_ms(3, 1_000, 60_000), 4_000);
        assert_eq!(backoff_ms(6, 1_000, 60_000), 32_000);
        assert_eq!(backoff_ms(7, 1_000, 60_000), 60_000);
        assert_eq!(backoff_ms(u32::MAX, 1_000, 60_000), 60_000);
        assert_eq!(backoff_ms(5, 5_000, 2_000), 2_000);
        assert_eq!(backoff_ms(3, 1_000, 0), 0);
        assert_eq!(backoff_ms(20, u64::MAX, u64::MAX), u64::MAX);
    }

    #[test]
    fn jitter_stays_bounded_and_varies_across_seeds() {
        assert_eq!(jitter_ms(0, 1, 20), 0);
        assert_eq!(jitter_ms(10_000, 1, 0), 10_000);
        assert_eq!(backoff_with_jitter_ms(0, 1_000, 60_000, 7, 25), 0);

        let mut distinct = BTreeSet::new();
        for seed in 0..16u64 {
            let v = jitter_ms(10_000, seed, 25);
            assert!((7_500..=12_500).contains(&v), "seed {seed}: {v}");
            distinct.insert(v);
        }
        assert!(distinct.len() > 1, "jitter must vary across seeds");

        // Narrow jitter at u64::MAX catches wrapping casts.
        let low = u64::MAX - (u64::MAX / 10);
        for seed in 0..16u64 {
            let v = jitter_ms(u64::MAX, seed, 10);
            assert!(v >= low, "seed {seed}: {v} < {low}");
            let clamped = backoff_with_jitter_ms(3, 1_000, 60_000, seed, 255);
            assert!(
                (1_000..=60_000).contains(&clamped),
                "seed {seed}: {clamped}"
            );
            assert_eq!(backoff_with_jitter_ms(3, 5_000, 2_000, seed, 50), 2_000);
        }
    }
}
