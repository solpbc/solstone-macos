// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! C99 FFI shim over `spl_client::keyed` and `spl_core::pairlink::v2`
//! matching `Sources/ImportArchiveBridge/include/keyed.h`.

use std::ffi::c_void;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;
use std::sync::Arc;

use spl_client::keyed::{self, Commit, NativeProof, NativeSlot, Platform, Stage};
use spl_core::pairlink::v2::{self, LocalInvitationError, Route};
use zeroize::Zeroizing;

use super::{
    INTERNAL_PANIC_JSON, INVALID_INPUT_JSON, SplBytes, call_slice_ffi, ensure_apple_host_resolver,
    into_spl_bytes, static_err_bytes,
};

const MAX_LOCAL_REPLY_BYTES: usize = 4096;
const MAX_INVITATION_BYTES: usize = 1024;
const MAX_LABEL_BYTES: usize = 256;
const JID_BYTES: usize = 36;
const MAX_RELAY_FIELD_BYTES: usize = 65535;
const MAX_RELAY_ORIGIN_BYTES: usize = 255;
const PROOF_SCRATCH_BYTES: usize = 65536 + 512;

const DIFFERENT_JOURNAL_JSON: &[u8] = br#"{"ok":false,"error":{"code":"different_journal","message":"invitation belongs to a different journal"}}"#;

#[repr(C)]
pub struct Span {
    ptr: *const u8,
    len: usize,
}

fn span(bytes: &[u8]) -> Span {
    Span {
        ptr: bytes.as_ptr(),
        len: bytes.len(),
    }
}

#[repr(C)]
pub struct BorrowedStage {
    jid: Span,
    handle: Span,
    cid: Span,
    ca: Span,
    leaf: Span,
    spki: Span,
    private_key: Span,
    device_key: Span,
    move_key: Span,
    addresses: Span,
    origin: Span,
    bundle: Span,
    port: u16,
}

type Save = extern "C" fn(*mut c_void, *const BorrowedStage) -> i32;

fn stage(record: Stage<'_>, context: *mut c_void, save: Save) -> bool {
    // macOS never stores a portable migration key.
    if record.move_key.is_some() {
        return false;
    }
    let (addresses, port, origin, bundle) = match record.route {
        Route::Direct { addresses, port } if record.bundle.is_none() => (
            addresses
                .iter()
                .map(ToString::to_string)
                .collect::<Vec<_>>()
                .join(","),
            *port,
            "",
            &[][..],
        ),
        Route::Relay(origin) if record.bundle.is_some() => (
            String::new(),
            0,
            origin.as_str(),
            record.bundle.unwrap_or_default(),
        ),
        _ => return false,
    };
    let borrowed = BorrowedStage {
        jid: span(record.jid.as_bytes()),
        handle: span(record.handle),
        cid: span(&record.cid),
        ca: span(record.ca),
        leaf: span(record.leaf),
        spki: span(record.spki),
        private_key: span(record.private_key),
        device_key: span(record.device_key),
        move_key: Span {
            ptr: ptr::null(),
            len: 0,
        },
        addresses: span(addresses.as_bytes()),
        origin: span(origin.as_bytes()),
        bundle: span(bundle),
        port,
    };
    save(context, &borrowed) == 1
}

/// # Safety
/// If `count > 0`, `link` must be readable for `count` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn solstone_invitation(link: *const u8, count: usize) -> SplBytes {
    call_slice_ffi(link, count, false, keyed::invitation)
}

/// # Safety
/// If `count > 0`, `fields` must be readable for `count` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn solstone_comparison(fields: *const u8, count: usize) -> SplBytes {
    call_slice_ffi(fields, count, false, keyed::comparison_packed)
}

/// # Safety
/// Every non-empty slice must be readable for its stated byte length during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn solstone_check_relay_route(
    ca: *const u8,
    ca_len: usize,
    jid: *const u8,
    jid_len: usize,
    origin: *const u8,
    origin_len: usize,
    bundle: *const u8,
    bundle_len: usize,
    now: u64,
) -> i32 {
    if ca.is_null()
        || jid.is_null()
        || origin.is_null()
        || bundle.is_null()
        || !(1..=MAX_RELAY_FIELD_BYTES).contains(&ca_len)
        || jid_len != JID_BYTES
        || !(1..=MAX_RELAY_ORIGIN_BYTES).contains(&origin_len)
        || !(1..=MAX_RELAY_FIELD_BYTES).contains(&bundle_len)
    {
        return 0;
    }
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: all four pointers are non-null and bounded above for this call.
        let (ca, jid, origin, bundle) = unsafe {
            (
                std::slice::from_raw_parts(ca, ca_len),
                std::slice::from_raw_parts(jid, jid_len),
                std::slice::from_raw_parts(origin, origin_len),
                std::slice::from_raw_parts(bundle, bundle_len),
            )
        };
        let (Ok(jid), Ok(origin)) = (std::str::from_utf8(jid), std::str::from_utf8(origin)) else {
            return 0;
        };
        i32::from(keyed::check_relay_route(ca, jid, origin, bundle, now))
    }))
    .unwrap_or(0)
}

/// # Safety
/// `link` and `label` must be readable for `count` and `label_len` bytes during
/// this call. `context` and `save` remain valid until return and must not retain
/// the borrowed stage.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn solstone_enroll(
    link: *const u8,
    count: usize,
    label: *const u8,
    label_len: usize,
    context: *mut c_void,
    save: Option<Save>,
) -> i32 {
    let Some(save) = save else {
        return 0;
    };
    if context.is_null()
        || link.is_null()
        || label.is_null()
        || !(1..=MAX_INVITATION_BYTES).contains(&count)
        || !(1..=MAX_LABEL_BYTES).contains(&label_len)
    {
        return 0;
    }
    catch_unwind(AssertUnwindSafe(|| {
        ensure_apple_host_resolver();
        // SAFETY: both slices are non-null, bounded, and borrowed for this call.
        let (link, label) = unsafe {
            (
                std::slice::from_raw_parts(link, count),
                std::slice::from_raw_parts(label, label_len),
            )
        };
        let Ok(label) = std::str::from_utf8(label) else {
            return 0;
        };
        match keyed::enroll(link, label, Platform::Mac, |record| {
            stage(record, context, save)
        }) {
            Commit::NotAttempted => 0,
            Commit::Uncertain => 1,
            Commit::Acknowledged => 2,
        }
    }))
    .unwrap_or(1)
}

type Check = extern "C" fn(*mut c_void) -> i32;
type Notify = extern "C" fn(*mut c_void);
type Read = extern "C" fn(*mut c_void, *mut u8, usize) -> usize;

#[repr(C)]
pub struct Callbacks {
    context: *mut c_void,
    current: Option<Check>,
    read: Option<Read>,
    admitted: Option<Check>,
    revoked: Option<Notify>,
    release: Option<Notify>,
}

// SAFETY: Swift transfers one retained, thread-safe object whose only accesses
// are these callbacks until the last `Arc<Callbacks>` drops and calls `release`.
unsafe impl Send for Callbacks {}
// SAFETY: Concurrent invocations synchronize inside the Swift owner.
unsafe impl Sync for Callbacks {}

impl Drop for Callbacks {
    fn drop(&mut self) {
        if !self.context.is_null()
            && let Some(release) = self.release
        {
            release(self.context);
        }
    }
}

impl NativeSlot for Callbacks {
    fn current(&self) -> bool {
        self.current.is_some_and(|f| f(self.context) == 1)
    }

    fn proof(&self) -> Option<NativeProof> {
        let read = self.read?;
        let mut scratch = Zeroizing::new(vec![0u8; PROOF_SCRATCH_BYTES]);
        let n = read(self.context, scratch.as_mut_ptr(), scratch.len());
        keyed::decode_proof_packed(scratch.get(..n)?)
    }

    fn admitted(&self) -> bool {
        self.admitted.is_some_and(|f| f(self.context) == 1)
    }

    fn revoked(&self) {
        if let Some(revoked) = self.revoked {
            revoked(self.context);
        }
    }
}

/// # Safety
/// `callbacks.context` carries one transferred retain released unconditionally
/// via `callbacks.release` when the slot drops. All callback pointers must be
/// non-null, thread-safe, and valid until `release`. `read` borrows its writable
/// buffer for the duration of the callback only.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn solstone_keyed_connect(callbacks: Callbacks) -> u64 {
    catch_unwind(AssertUnwindSafe(move || {
        if callbacks.context.is_null()
            || callbacks.current.is_none()
            || callbacks.read.is_none()
            || callbacks.admitted.is_none()
            || callbacks.revoked.is_none()
            || callbacks.release.is_none()
        {
            return None;
        }
        ensure_apple_host_resolver();
        keyed::connect_slot(Arc::new(callbacks))
    }))
    .ok()
    .flatten()
    .unwrap_or(0)
}

/// # Safety
/// `body` and `expected_jid` must be readable for `body_len` and `jid_len` bytes
/// for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn solstone_parse_local_invitation_reply(
    body: *const u8,
    body_len: usize,
    expected_jid: *const u8,
    jid_len: usize,
) -> SplBytes {
    if body.is_null()
        || expected_jid.is_null()
        || !(1..=MAX_LOCAL_REPLY_BYTES).contains(&body_len)
        || jid_len != JID_BYTES
    {
        return static_err_bytes(INVALID_INPUT_JSON);
    }
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: both slices are non-null, bounded, and borrowed for this call.
        let (body, expected_jid) = unsafe {
            (
                std::slice::from_raw_parts(body, body_len),
                std::slice::from_raw_parts(expected_jid, jid_len),
            )
        };
        let Ok(expected_jid) = std::str::from_utf8(expected_jid) else {
            return static_err_bytes(INVALID_INPUT_JSON);
        };
        match v2::parse_local_invitation_reply(body, expected_jid) {
            Ok(invitation) => drop(invitation),
            Err(LocalInvitationError::DifferentJournal) => {
                return static_err_bytes(DIFFERENT_JOURNAL_JSON);
            }
            Err(LocalInvitationError::BadInvitation) => {
                return static_err_bytes(INVALID_INPUT_JSON);
            }
        }
        let Ok(mut map) = serde_json::from_slice::<serde_json::Map<String, serde_json::Value>>(body)
        else {
            return static_err_bytes(INVALID_INPUT_JSON);
        };
        let fragment = match map.get_mut("fragment") {
            Some(serde_json::Value::String(value)) => Zeroizing::new(std::mem::take(value)),
            _ => return static_err_bytes(INVALID_INPUT_JSON),
        };
        if fragment.is_empty() || fragment.len() > MAX_INVITATION_BYTES {
            return static_err_bytes(INVALID_INPUT_JSON);
        }
        let mut out = Zeroizing::new(Vec::with_capacity(fragment.len() + 32));
        out.extend_from_slice(br#"{"ok":true,"value":{"fragment":"#);
        if serde_json::to_writer(&mut *out, fragment.as_str()).is_err() {
            return static_err_bytes(INVALID_INPUT_JSON);
        }
        out.extend_from_slice(b"}}");
        into_spl_bytes(out)
    }))
    .unwrap_or_else(|_| static_err_bytes(INTERNAL_PANIC_JSON))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::spl::spl_bytes_free;
    use std::net::Ipv4Addr;
    use std::sync::atomic::{AtomicUsize, Ordering};

    const JID: &str = "f30ed159-ef46-8e9c-913f-e49f0fe7d201";
    const OTHER_JID: &str = "01984d90-3210-7143-b97e-201a446a1661";

    fn take_json(bytes: SplBytes) -> serde_json::Value {
        assert!(!bytes.ptr.is_null() && bytes.len > 0);
        // SAFETY: `bytes` was allocated by our FFI helper and is freed immediately below.
        let slice = unsafe { std::slice::from_raw_parts(bytes.ptr, bytes.len) };
        let value = serde_json::from_slice(slice).expect("valid json envelope");
        // SAFETY: exact-once release.
        unsafe { spl_bytes_free(bytes) };
        value
    }

    extern "C" fn verify_stage(_: *mut c_void, record: *const BorrowedStage) -> i32 {
        // SAFETY: `stage` keeps the record alive for the duration of this call.
        let s = unsafe { &*record };
        let field = |value: &Span| {
            if value.len == 0 {
                &[][..]
            } else {
                // SAFETY: non-empty span points to live borrowed bytes.
                unsafe { std::slice::from_raw_parts(value.ptr, value.len) }
            }
        };
        let ok = s.move_key.ptr.is_null()
            && s.move_key.len == 0
            && field(&s.device_key) == [88; 32]
            && match s.port {
                0 => {
                    field(&s.origin) == b"https://relay.example"
                        && field(&s.bundle) == b"opaque"
                        && s.addresses.len == 0
                }
                7657 => {
                    field(&s.addresses) == b"10.0.0.2,10.0.0.1"
                        && s.origin.len == 0
                        && s.bundle.len == 0
                }
                _ => false,
            };
        i32::from(ok)
    }

    #[test]
    fn stage_rejects_move_key_and_packs_direct_and_relay() {
        let direct = Route::Direct {
            addresses: vec![Ipv4Addr::new(10, 0, 0, 2), Ipv4Addr::new(10, 0, 0, 1)],
            port: 7657,
        };
        let relay = Route::Relay("https://relay.example".to_owned());
        let make = |route, bundle, move_key| Stage {
            jid: JID,
            handle: &[1; 16],
            cid: [2; 32],
            ca: &[3],
            leaf: &[4],
            spki: &[5],
            private_key: &[6],
            device_key: &[88; 32],
            move_key,
            route,
            bundle,
        };
        let key = [44; 32];
        assert!(stage(make(&direct, None, None), ptr::null_mut(), verify_stage));
        assert!(stage(
            make(&relay, Some(b"opaque"), None),
            ptr::null_mut(),
            verify_stage
        ));
        assert!(!stage(
            make(&direct, None, Some(&key)),
            ptr::null_mut(),
            verify_stage
        ));
        assert!(!stage(
            make(&relay, None, None),
            ptr::null_mut(),
            verify_stage
        ));
        assert!(!stage(
            make(&direct, Some(b"x"), None),
            ptr::null_mut(),
            verify_stage
        ));
    }

    #[test]
    fn decode_proof_packed_via_callbacks_and_release_on_failure() {
        let released = Box::new(AtomicUsize::new(0));
        let ctx = (&*released as *const AtomicUsize).cast_mut().cast::<c_void>();

        extern "C" fn always_false(_: *mut c_void) -> i32 {
            0
        }
        extern "C" fn write_direct(_: *mut c_void, out: *mut u8, cap: usize) -> usize {
            let mut buf = Vec::new();
            buf.extend_from_slice(&[5; 16]);
            buf.extend_from_slice(&[9; 32]);
            buf.extend_from_slice(&7657u16.to_be_bytes());
            buf.extend_from_slice(b"127.0.0.1");
            assert!(buf.len() <= cap);
            // SAFETY: caller provides `cap` writable bytes.
            unsafe { ptr::copy_nonoverlapping(buf.as_ptr(), out, buf.len()) };
            buf.len()
        }
        extern "C" fn noop(_: *mut c_void) {}
        extern "C" fn inc_release(ptr: *mut c_void) {
            // SAFETY: points to `released` kept alive past `solstone_keyed_connect`.
            let counter = unsafe { &*(ptr.cast::<AtomicUsize>()) };
            counter.fetch_add(1, Ordering::SeqCst);
        }

        let cb = Callbacks {
            context: ctx,
            current: Some(always_false),
            read: Some(write_direct),
            admitted: Some(always_false),
            revoked: Some(noop),
            release: Some(inc_release),
        };
        let proof = cb.proof().expect("direct proof decoded");
        assert_eq!(proof.id, [5; 16]);
        assert_eq!(*proof.device, [9; 32]);
        assert!(matches!(
            proof.route,
            spl_client::keyed::NativeRoute::Direct(ref ips, 7657) if ips == &[Ipv4Addr::LOCALHOST]
        ));

        // SAFETY: `ctx` outlives `solstone_keyed_connect` and `inc_release` is thread-safe.
        let sid = unsafe { solstone_keyed_connect(cb) };
        assert_eq!(sid, 0);
        assert_eq!(released.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn null_and_oversized_inputs_fail_closed() {
        // SAFETY: testing null-pointer rejection.
        unsafe {
            assert_eq!(solstone_enroll(ptr::null(), 1, b"Mac".as_ptr(), 3, ptr::null_mut(), None), 0);
            assert_eq!(
                solstone_check_relay_route(
                    ptr::null(),
                    1,
                    JID.as_ptr(),
                    JID_BYTES,
                    b"https://relay.example".as_ptr(),
                    21,
                    b"x".as_ptr(),
                    1,
                    100
                ),
                0
            );
            assert_eq!(
                solstone_check_relay_route(
                    b"not-a-ca".as_ptr(),
                    8,
                    JID.as_ptr(),
                    JID_BYTES,
                    b"http://relay.example".as_ptr(),
                    20,
                    b"x".as_ptr(),
                    1,
                    100
                ),
                0
            );
            let big = vec![b'a'; MAX_LOCAL_REPLY_BYTES + 1];
            let err = take_json(solstone_parse_local_invitation_reply(
                big.as_ptr(),
                big.len(),
                JID.as_ptr(),
                JID_BYTES,
            ));
            assert_eq!(err["ok"], false);
            assert_eq!(err["error"]["code"], "invalid_input");
            let null_inv = take_json(solstone_invitation(ptr::null(), 1));
            assert_eq!(null_inv["ok"], false);
            let null_cmp = take_json(solstone_comparison(ptr::null(), 1));
            assert_eq!(null_cmp["ok"], false);
        }
    }

    #[test]
    fn parse_local_invitation_reply_enforces_loopback_jid_and_length() {
        let localhost = Route::Direct {
            addresses: vec![Ipv4Addr::LOCALHOST],
            port: 7657,
        };
        let frag = v2::encode(&localhost, [3; 16], &[4; 32]).expect("encode localhost");
        let ok_body = serde_json::to_vec(&serde_json::json!({
            "jid": JID,
            "fragment": frag.expose(),
        }))
        .unwrap();
        // SAFETY: valid slices.
        let ok = unsafe {
            take_json(solstone_parse_local_invitation_reply(
                ok_body.as_ptr(),
                ok_body.len(),
                JID.as_ptr(),
                JID_BYTES,
            ))
        };
        assert_eq!(ok["ok"], true);
        assert_eq!(ok["value"]["fragment"], frag.expose());

        // Over-1024-byte hyphenated fragment must be rejected.
        let padded = format!("{}{}", "-".repeat(1025), frag.expose());
        let padded_body = serde_json::to_vec(&serde_json::json!({
            "jid": JID,
            "fragment": padded,
        }))
        .unwrap();
        // SAFETY: valid slices.
        let too_long = unsafe {
            take_json(solstone_parse_local_invitation_reply(
                padded_body.as_ptr(),
                padded_body.len(),
                JID.as_ptr(),
                JID_BYTES,
            ))
        };
        assert_eq!(too_long["ok"], false);
        assert_eq!(too_long["error"]["code"], "invalid_input");

        // Different canonical JID maps to `different_journal`.
        let wrong_body = serde_json::to_vec(&serde_json::json!({
            "jid": OTHER_JID,
            "fragment": frag.expose(),
        }))
        .unwrap();
        // SAFETY: valid slices.
        let wrong = unsafe {
            take_json(solstone_parse_local_invitation_reply(
                wrong_body.as_ptr(),
                wrong_body.len(),
                JID.as_ptr(),
                JID_BYTES,
            ))
        };
        assert_eq!(wrong["ok"], false);
        assert_eq!(wrong["error"]["code"], "different_journal");

        // Non-loopback 07, relay 08, and malformed JSON fail closed.
        let lan = Route::Direct {
            addresses: vec![Ipv4Addr::new(10, 0, 0, 2)],
            port: 7657,
        };
        let lan_frag = v2::encode(&lan, [3; 16], &[4; 32]).unwrap();
        let relay_frag =
            v2::encode(&Route::Relay("https://relay.example".into()), [3; 16], &[4; 32]).unwrap();
        for bad in [
            serde_json::to_vec(&serde_json::json!({"jid": JID, "fragment": lan_frag.expose()}))
                .unwrap(),
            serde_json::to_vec(&serde_json::json!({"jid": JID, "fragment": relay_frag.expose()}))
                .unwrap(),
            b"{not json".to_vec(),
        ] {
            // SAFETY: valid slices.
            let res = unsafe {
                take_json(solstone_parse_local_invitation_reply(
                    bad.as_ptr(),
                    bad.len(),
                    JID.as_ptr(),
                    JID_BYTES,
                ))
            };
            assert_eq!(res["ok"], false);
            assert_eq!(res["error"]["code"], "invalid_input");
        }
    }
}
