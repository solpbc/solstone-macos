// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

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
