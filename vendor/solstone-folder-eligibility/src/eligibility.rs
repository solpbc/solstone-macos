// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Delivery {
    Ignore,
    MetadataOnly,
    Content,
}

// The host has already resolved overlapping kinds and any read restrictions.
// "Other" can admit details about a disabled kind, never its bytes.
#[must_use]
pub fn delivery(selected: bool, other: bool, within_limit: bool, details_only: bool) -> Delivery {
    if selected && within_limit && !details_only {
        Delivery::Content
    } else if selected || other {
        Delivery::MetadataOnly
    } else {
        Delivery::Ignore
    }
}

#[cfg(test)]
mod tests {
    use super::{Delivery::*, delivery};

    #[test]
    fn details_never_upgrade_a_refusal_to_content() {
        for within in [false, true] {
            for details in [false, true] {
                assert_eq!(delivery(false, false, within, details), Ignore);
                assert_eq!(delivery(false, true, within, details), MetadataOnly);
            }
        }
        for other in [false, true] {
            assert_eq!(delivery(true, other, true, false), Content);
            assert_eq!(delivery(true, other, false, false), MetadataOnly);
            assert_eq!(delivery(true, other, false, true), MetadataOnly);
            assert_eq!(delivery(true, other, true, true), MetadataOnly);
        }
    }
}
