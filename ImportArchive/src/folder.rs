// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#[path = "../../vendor/solstone-folder-eligibility/src/eligibility.rs"]
mod eligibility;
#[allow(dead_code)]
#[path = "../../vendor/solstone-folder-eligibility/src/software_packages.rs"]
mod software_packages;

use eligibility::{Delivery, delivery};
use software_packages::{
    ImmediateDirClass, classify_immediate_dir_binary, detect_tree_packages_binary,
};

const MAX_FFI_INPUT_BYTES: usize = 32 * 1024 * 1024;
const CLASSIFY_ERROR: u8 = 255;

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

/// # Safety
/// `input` must point to `input_len` readable bytes for the duration of this call
/// whenever `input_len > 0`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn solstone_folder_classify_dir(
    input: *const u8,
    input_len: usize,
) -> u8 {
    if input_len > MAX_FFI_INPUT_BYTES || (input.is_null() && input_len > 0) {
        return CLASSIFY_ERROR;
    }
    std::panic::catch_unwind(|| {
        let bytes = if input_len == 0 {
            &[]
        } else {
            // SAFETY: Non-null and bounded above by MAX_FFI_INPUT_BYTES for this synchronous call.
            unsafe { std::slice::from_raw_parts(input, input_len) }
        };
        match classify_immediate_dir_binary(bytes) {
            Some(ImmediateDirClass::Keep) => 0,
            Some(ImmediateDirClass::SilentCache) => 1,
            Some(ImmediateDirClass::ExcludePackage) => 2,
            Some(ImmediateDirClass::ExcludeEmptyPackage) => 3,
            None => CLASSIFY_ERROR,
        }
    })
    .unwrap_or(CLASSIFY_ERROR)
}

/// # Safety
/// `input` must point to `input_len` readable bytes whenever `input_len > 0`, and
/// `out_ptr`/`out_len` must be valid writable pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn solstone_folder_detect_packages(
    input: *const u8,
    input_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> bool {
    if !out_ptr.is_null() {
        // SAFETY: Checked non-null before writing null sentinel.
        unsafe {
            *out_ptr = std::ptr::null_mut();
        }
    }
    if !out_len.is_null() {
        // SAFETY: Checked non-null before writing zero sentinel.
        unsafe {
            *out_len = 0;
        }
    }
    if out_ptr.is_null()
        || out_len.is_null()
        || input_len > MAX_FFI_INPUT_BYTES
        || (input.is_null() && input_len > 0)
    {
        return false;
    }
    std::panic::catch_unwind(|| {
        let bytes = if input_len == 0 {
            &[]
        } else {
            // SAFETY: Non-null and bounded above by MAX_FFI_INPUT_BYTES for this synchronous call.
            unsafe { std::slice::from_raw_parts(input, input_len) }
        };
        let Some(encoded) = detect_tree_packages_binary(bytes) else {
            return false;
        };
        let boxed = encoded.into_boxed_slice();
        let len = boxed.len();
        if len == 0 {
            return true;
        }
        let ptr = Box::into_raw(boxed) as *mut u8;
        // SAFETY: out_ptr and out_len were verified non-null above.
        unsafe {
            *out_ptr = ptr;
            *out_len = len;
        }
        true
    })
    .unwrap_or(false)
}

/// # Safety
/// `(ptr, len)` must come from a prior `solstone_folder_detect_packages` call and be freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn solstone_folder_free_bytes(ptr: *mut u8, len: usize) {
    if ptr.is_null() || len == 0 {
        return;
    }
    let _ = std::panic::catch_unwind(|| {
        // SAFETY: Reconstructs the Box<[u8]> produced by Box::into_raw in solstone_folder_detect_packages.
        unsafe {
            drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len)));
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn push_str(buf: &mut Vec<u8>, s: &str) {
        buf.extend_from_slice(&(s.len() as u32).to_le_bytes());
        buf.extend_from_slice(s.as_bytes());
    }

    fn push_list(buf: &mut Vec<u8>, items: &[&str]) {
        buf.extend_from_slice(&(items.len() as u32).to_le_bytes());
        for item in items {
            push_str(buf, item);
        }
    }

    #[test]
    fn classify_dir_ffi_round_trip_and_error_sentinels() {
        let mut buf = Vec::new();
        push_str(&mut buf, "node_modules");
        push_list(&mut buf, &["pkg"]);
        push_list(&mut buf, &["line\nname\tπ.js"]);
        push_list(&mut buf, &["src"]);
        push_list(&mut buf, &["package.json"]);
        assert_eq!(
            unsafe { solstone_folder_classify_dir(buf.as_ptr(), buf.len()) },
            2
        );

        let mut empty_buf = Vec::new();
        push_str(&mut empty_buf, "node_modules");
        push_list(&mut empty_buf, &[]);
        push_list(&mut empty_buf, &[]);
        push_list(&mut empty_buf, &[]);
        push_list(&mut empty_buf, &[]);
        assert_eq!(
            unsafe { solstone_folder_classify_dir(empty_buf.as_ptr(), empty_buf.len()) },
            3
        );

        // Null with non-zero length, oversized length, truncated payload all fail closed with 255.
        assert_eq!(
            unsafe { solstone_folder_classify_dir(std::ptr::null(), 8) },
            255
        );
        assert_eq!(
            unsafe { solstone_folder_classify_dir(buf.as_ptr(), MAX_FFI_INPUT_BYTES + 1) },
            255
        );
        assert_eq!(
            unsafe { solstone_folder_classify_dir(buf.as_ptr(), 3) },
            255
        );
    }

    #[test]
    fn detect_packages_ffi_round_trip_and_error_sentinels() {
        let mut buf = Vec::new();
        let mut entries: Vec<(u8, String)> = Vec::new();
        for i in 0..12 {
            entries.push((0, format!("sdk/bin/tool{i:02}")));
            entries.push((0, format!("sdk/lib/lib{i:02}.a")));
            entries.push((0, format!("sdk/include/h{i:02}\tπ.h")));
        }
        buf.extend_from_slice(&(entries.len() as u32).to_le_bytes());
        for (flags, path) in &entries {
            buf.push(*flags);
            push_str(&mut buf, path);
        }

        let mut out_ptr: *mut u8 = std::ptr::null_mut();
        let mut out_len: usize = 0;
        assert!(unsafe {
            solstone_folder_detect_packages(buf.as_ptr(), buf.len(), &mut out_ptr, &mut out_len)
        });
        assert!(!out_ptr.is_null());
        assert!(out_len >= 4);
        let out = unsafe { std::slice::from_raw_parts(out_ptr, out_len) };
        let count = u32::from_le_bytes(out[0..4].try_into().unwrap());
        assert_eq!(count, 1);
        assert_eq!(out[4], 2);
        let path_len = u32::from_le_bytes(out[5..9].try_into().unwrap()) as usize;
        assert_eq!(&out[9..9 + path_len], b"sdk");
        unsafe { solstone_folder_free_bytes(out_ptr, out_len) };

        // Null / oversized / malformed fail closed and zero output pointers.
        out_ptr = std::ptr::dangling_mut();
        out_len = 99;
        assert!(!unsafe {
            solstone_folder_detect_packages(std::ptr::null(), 8, &mut out_ptr, &mut out_len)
        });
        assert!(out_ptr.is_null());
        assert_eq!(out_len, 0);

        out_ptr = std::ptr::dangling_mut();
        out_len = 99;
        assert!(!unsafe {
            solstone_folder_detect_packages(
                buf.as_ptr(),
                MAX_FFI_INPUT_BYTES + 1,
                &mut out_ptr,
                &mut out_len,
            )
        });
        assert!(out_ptr.is_null());
        assert_eq!(out_len, 0);

        out_ptr = std::ptr::dangling_mut();
        out_len = 99;
        assert!(!unsafe {
            solstone_folder_detect_packages(buf.as_ptr(), 2, &mut out_ptr, &mut out_len)
        });
        assert!(out_ptr.is_null());
        assert_eq!(out_len, 0);

        // Freeing null/zero is a safe no-op.
        unsafe { solstone_folder_free_bytes(std::ptr::null_mut(), 0) };
    }
}
