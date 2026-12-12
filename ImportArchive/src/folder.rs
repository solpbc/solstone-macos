// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#[path = "../../vendor/solstone-folder-eligibility/src/eligibility.rs"]
mod eligibility;
use eligibility::{Delivery, delivery};

#[repr(C)]
pub struct FolderDelivery {
    included: bool,
    content: bool,
}

#[unsafe(no_mangle)]
pub extern "C" fn solstone_folder_delivery(
    selected: bool,
    other: bool,
    within_limit: bool,
    details_only: bool,
) -> FolderDelivery {
    let result = delivery(selected, other, within_limit, details_only);
    FolderDelivery {
        included: result != Delivery::Ignore,
        content: result == Delivery::Content,
    }
}
