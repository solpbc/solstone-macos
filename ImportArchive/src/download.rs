// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

/// # Safety
/// The caller lends a readable buffer of len bytes for this call only.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sol_export_download(
    total: i64,
    saved: i64,
    seekable: i32,
    private_part: i32,
    status: i32,
    data: *const u8,
    len: usize,
) -> i32 {
    if data.is_null() || len > 1024 || !matches!(seekable, 0 | 1) || !matches!(private_part, 0 | 1)
    {
        return -1;
    }
    // SAFETY: The caller retains the bounded buffer until return.
    let fields = unsafe { std::slice::from_raw_parts(data, len) };
    solstone_import_transfer::download::bridge(
        total,
        saved,
        seekable == 1,
        private_part == 1,
        status,
        fields,
    )
    .unwrap_or(-1)
}
