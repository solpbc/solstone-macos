// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

mod download;
#[path = "../../vendor/solstone-folder-eligibility/ffi/folder.rs"]
mod folder;
mod transfer;

use solstone_import_archive::{Error, inspect};
use std::{ffi::c_void, fs::File, os::fd::BorrowedFd};

#[repr(C)]
#[derive(Default)]
pub struct Report {
    status: u32,
    flags: u32,
    keep_bytes: u64,
    blogger_bytes: u64,
    gemini_bytes: u64,
    archive_bytes: u64,
}

fn failed(status: u32) -> Report {
    Report {
        status,
        ..Default::default()
    }
}

/// # Safety
/// Caller keeps fd open and supplies a synchronous callback with a valid context
/// for this call. Neither descriptor nor callback context is retained.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sol_inspect_archive(
    fd: i32,
    length: u64,
    cancelled: Option<extern "C" fn(*mut c_void) -> bool>,
    context: *mut c_void,
) -> Report {
    if fd < 0 {
        return failed(1);
    }
    std::panic::catch_unwind(|| {
        // SAFETY: Swift keeps the open FileHandle alive until this call returns.
        let borrowed = unsafe { BorrowedFd::borrow_raw(fd) };
        let Ok(owned) = borrowed.try_clone_to_owned() else {
            return failed(1);
        };
        match inspect(&File::from(owned), length, &|| {
            cancelled.is_some_and(|f| f(context))
        }) {
            Ok(f) => Report {
                status: 0,
                flags: [
                    f.keep,
                    f.blogger,
                    f.gemini,
                    f.health,
                    f.journal,
                    f.chat,
                    f.photos,
                    f.possible_photos,
                    f.other,
                ]
                .iter()
                .enumerate()
                .fold(0, |bits, (i, flag)| bits | (u32::from(*flag) << i)),
                keep_bytes: f.keep_bytes,
                blogger_bytes: f.blogger_bytes,
                gemini_bytes: f.gemini_bytes,
                archive_bytes: f.archive_bytes,
            },
            Err(Error::Cancelled) => failed(2),
            Err(Error::Changed) => failed(3),
            Err(Error::Limit) => failed(4),
            Err(_) => failed(1),
        }
    })
    .unwrap_or_else(|_| failed(1))
}

mod desktop;

#[unsafe(no_mangle)]
pub extern "C" fn sol_structured_export_max_bytes() -> usize {
    solstone_core_structured_exports::MAX_STRUCTURED_EXPORT_BYTES
}

/// # Safety
/// Both non-null ranges must remain readable and immutable during this call.
/// Neither pointer is retained.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sol_structured_export_layout(
    extension: *const std::ffi::c_char,
    extension_len: usize,
    bytes: *const c_void,
    length: usize,
) -> u8 {
    use solstone_core_structured_exports::{Recognition, recognize};
    // Keep the ABI independent of the Rust enum layout. Invalid calls
    // cannot give a document fallback permission to send content.
    const UNREADABLE: u8 = 2;
    if extension.is_null()
        || bytes.is_null()
        || !(3..=4).contains(&extension_len)
        || !(1..=sol_structured_export_max_bytes()).contains(&length)
    {
        return UNREADABLE;
    }
    std::panic::catch_unwind(|| {
        // SAFETY: Swift borrows the UTF-8 extension and Data for this call.
        // Both ranges are non-null and bounded above before constructing slices.
        let (ext, data) = unsafe {
            (
                std::slice::from_raw_parts(extension.cast(), extension_len),
                std::slice::from_raw_parts(bytes.cast(), length),
            )
        };
        match std::str::from_utf8(ext).map(|ext| recognize(ext, data)) {
            Ok(Recognition::NoMatch) => 0,
            Ok(Recognition::Transcript) => 1,
            Ok(Recognition::Unreadable) | Err(_) => UNREADABLE,
        }
    })
    .unwrap_or(UNREADABLE)
}
