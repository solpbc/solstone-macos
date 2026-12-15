// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! JSON-bytes C FFI bridge over `solstone_notice_presentation::ffi_json::dispatch_json`.

use std::ptr;

const MAX_NOTICE_DISPATCH_INPUT_BYTES: usize = 4 << 20;
const INVALID_INPUT_JSON: &[u8] = br#"{"ok":false,"error":"invalid input"}"#;
const INTERNAL_ERROR_JSON: &[u8] = br#"{"ok":false,"error":"internal error"}"#;

/// Heap-owned UTF-8 JSON bytes returned by `sol_notice_dispatch`.
/// Release with `sol_notice_bytes_free`.
#[repr(C)]
pub struct SolNoticeBytes {
    pub data: *mut u8,
    pub length: usize,
}

fn into_ffi_bytes(bytes: Vec<u8>) -> SolNoticeBytes {
    if bytes.is_empty() {
        return SolNoticeBytes {
            data: ptr::null_mut(),
            length: 0,
        };
    }
    let boxed: Box<[u8]> = bytes.into_boxed_slice();
    let length = boxed.len();
    let data = Box::into_raw(boxed).cast::<u8>();
    SolNoticeBytes { data, length }
}

/// Dispatches one tagged JSON command through `solstone_notice_presentation::ffi_json::dispatch_json`.
///
/// # Safety
/// If `input_len > 0`, `input` must be non-null and point to `input_len` readable bytes
/// for the duration of this call. The pointer is not retained. The returned buffer must
/// be released once via `sol_notice_bytes_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sol_notice_dispatch(input: *const u8, input_len: usize) -> SolNoticeBytes {
    if (input.is_null() && input_len > 0) || input_len > MAX_NOTICE_DISPATCH_INPUT_BYTES {
        return into_ffi_bytes(INVALID_INPUT_JSON.to_vec());
    }
    std::panic::catch_unwind(|| {
        let slice = if input_len == 0 {
            &[]
        } else {
            // SAFETY: `input` is non-null and bounded above by `MAX_NOTICE_DISPATCH_INPUT_BYTES`;
            // caller guarantees `[input, input + input_len)` is valid for this call.
            unsafe { std::slice::from_raw_parts(input, input_len) }
        };
        into_ffi_bytes(solstone_notice_presentation::ffi_json::dispatch_json(slice))
    })
    .unwrap_or_else(|_| into_ffi_bytes(INTERNAL_ERROR_JSON.to_vec()))
}

/// Releases a buffer returned by `sol_notice_dispatch`.
///
/// # Safety
/// `bytes` must be either empty (`data == null` or `length == 0`) or a buffer returned
/// by `sol_notice_dispatch` that has not yet been freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sol_notice_bytes_free(bytes: SolNoticeBytes) {
    if bytes.data.is_null() || bytes.length == 0 {
        return;
    }
    // SAFETY: `bytes` originated from `Box::into_raw` on a `Box<[u8]>` of length `bytes.length`.
    unsafe {
        let slice_ptr = ptr::slice_from_raw_parts_mut(bytes.data, bytes.length);
        drop(Box::from_raw(slice_ptr));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    fn roundtrip(input: *const u8, len: usize) -> Value {
        let raw = unsafe { sol_notice_dispatch(input, len) };
        assert!(!raw.data.is_null());
        assert!(raw.length > 0);
        let bytes = unsafe { std::slice::from_raw_parts(raw.data, raw.length) }.to_vec();
        unsafe { sol_notice_bytes_free(raw) };
        serde_json::from_slice(&bytes).expect("FFI always returns valid UTF-8 JSON")
    }

    #[test]
    fn dispatch_decide_and_book_step_roundtrip() {
        let decide_req = json!({
            "op": "decide",
            "fact": {
                "scope_changed": false,
                "same_scope": true,
                "revision": "newer",
                "arrival": "live",
                "disposition": "event",
                "alert": true,
                "read": false,
                "explicit_unread": false,
                "settled": false,
                "outstanding": false,
                "permission": true,
                "preference": true,
                "foreground": false
            }
        })
        .to_string();
        let dec = roundtrip(decide_req.as_ptr(), decide_req.len());
        assert_eq!(dec["ok"], true);
        assert_eq!(dec["result"]["effect"], "local");
        assert_eq!(dec["result"]["accept"], true);
        assert_eq!(dec["result"]["remember"], true);

        let book_req = json!({
            "op": "book_step",
            "book": null,
            "command": {
                "cmd": "apply_pairing_change",
                "new_scope": "scope-a"
            }
        })
        .to_string();
        let step = roundtrip(book_req.as_ptr(), book_req.len());
        assert_eq!(step["ok"], true);
        assert_eq!(step["result"]["book"]["pairing_scope"], "scope-a");
        assert_eq!(step["result"]["effect"]["kind"], "pairing");
        assert_eq!(step["result"]["dirty"], true);
    }

    #[test]
    fn dispatch_rejects_null_oversized_and_malformed_utf8_and_free_tolerates_empty() {
        let empty = roundtrip(ptr::null(), 0);
        assert_eq!(empty["ok"], false);

        let null_nonzero = roundtrip(ptr::null(), 16);
        assert_eq!(null_nonzero["ok"], false);
        assert_eq!(null_nonzero["error"], "invalid input");

        let dummy = 0u8;
        let oversized = roundtrip(&dummy, MAX_NOTICE_DISPATCH_INPUT_BYTES + 1);
        assert_eq!(oversized["ok"], false);
        assert_eq!(oversized["error"], "invalid input");

        let bad_utf8 = [0xffu8, 0xfe, 0xfd];
        let malformed = roundtrip(bad_utf8.as_ptr(), bad_utf8.len());
        assert_eq!(malformed["ok"], false);

        unsafe {
            sol_notice_bytes_free(SolNoticeBytes {
                data: ptr::null_mut(),
                length: 0,
            });
            sol_notice_bytes_free(SolNoticeBytes {
                data: ptr::null_mut(),
                length: 42,
            });
        }
    }
}

/// # Safety
/// Input must be readable for the stated length. Free the result once with sol_notice_bytes_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sol_agent_sessions_dispatch(
    input: *const u8,
    input_len: usize,
) -> SolNoticeBytes {
    if input.is_null() || input_len > MAX_NOTICE_DISPATCH_INPUT_BYTES {
        return into_ffi_bytes(Vec::new());
    }
    std::panic::catch_unwind(|| {
        // SAFETY: The caller holds the command buffer for this call.
        let bytes = unsafe { std::slice::from_raw_parts(input, input_len) };
        let [base, op, agent, token]: [String; 4] = serde_json::from_slice(bytes).ok()?;
        let result =
            solstone_agent_sessions::dispatch(std::path::Path::new(&base), &op, &agent, &token)
                .ok()?;
        serde_json::to_vec(&result).ok()
    })
    .ok()
    .flatten()
    .map(into_ffi_bytes)
    .unwrap_or_else(|| into_ffi_bytes(Vec::new()))
}
