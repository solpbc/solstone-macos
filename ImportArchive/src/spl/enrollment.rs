// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::{SplBytes, call_slice_ffi, ensure_apple_host_resolver};
use spl_client::keyed::{self, Commit, Platform, Stage};
use spl_core::pairlink::v2::Route;
use std::ffi::c_void;
use std::panic::{AssertUnwindSafe, catch_unwind};
use zeroize::Zeroizing;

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
    addresses: Span,
    origin: Span,
    bundle: Span,
    port: u16,
}

type Save = extern "C" fn(*mut c_void, *const BorrowedStage) -> i32;

fn stage(record: Stage<'_>, context: *mut c_void, save: Save) -> bool {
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
        addresses: span(addresses.as_bytes()),
        origin: span(origin.as_bytes()),
        bundle: span(bundle),
        port,
    };
    save(context, &borrowed) == 1
}

/// # Safety
/// Nonempty inputs are immutable readable slices. The callback and context
/// remain live until return and must not retain the borrowed stage.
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
        || !(1..=1024).contains(&count)
        || !(1..=256).contains(&label_len)
    {
        return 0;
    }
    catch_unwind(AssertUnwindSafe(|| {
        ensure_apple_host_resolver();
        // SAFETY: both slices are bounded and borrowed for this call.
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

/// # Safety
/// The link is borrowed for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn solstone_invitation(link: *const u8, count: usize) -> SplBytes {
    call_slice_ffi(link, count, false, keyed::invitation)
}

fn comparison(input: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
    fn field(buf: &[u8]) -> Option<(&[u8], &[u8])> {
        let (size, rest) = buf.split_at_checked(2)?;
        rest.split_at_checked(usize::from(u16::from_be_bytes(size.try_into().ok()?)))
    }
    let (jid, rest) = input.split_at_checked(36)?;
    let (digest, rest) = rest.split_at_checked(32)?;
    let (ca, rest) = field(rest)?;
    let (leaf, rest) = field(rest)?;
    let (spki, trailing) = field(rest)?;
    if !trailing.is_empty() {
        return None;
    }
    Some(keyed::comparison(
        ca,
        leaf,
        spki,
        std::str::from_utf8(jid).ok()?,
        digest.try_into().ok()?,
    ))
}

/// # Safety
/// The public comparison fields are borrowed for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn solstone_comparison(fields: *const u8, count: usize) -> SplBytes {
    call_slice_ffi(fields, count, false, |input| {
        comparison(input).unwrap_or_else(|| keyed::invitation(&[]))
    })
}

/// Return only routing eligibility. Authentication still belongs to the relay
/// and the journal. No token or parsing diagnostic crosses back to the caller.
///
/// # Safety
/// The caller lends four readable, immutable buffers until return.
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
    use spl_core::pairlink::v2::{Access, Route, canonical_origin};
    if ca.is_null()
        || jid.is_null()
        || origin.is_null()
        || bundle.is_null()
        || !(1..=65535).contains(&ca_len)
        || jid_len != 36
        || !(1..=255).contains(&origin_len)
        || !(1..=65535).contains(&bundle_len)
    {
        return 0;
    }
    std::panic::catch_unwind(|| {
        // SAFETY: bounded non-null inputs borrowed for the duration of this call.
        let (ca, jid, origin, bundle) = unsafe {
            (
                std::slice::from_raw_parts(ca, ca_len),
                std::slice::from_raw_parts(jid, jid_len),
                std::slice::from_raw_parts(origin, origin_len),
                std::slice::from_raw_parts(bundle, bundle_len),
            )
        };
        let spki = spl_core::ca::extract_spki_der(ca).ok()?;
        let home = spl_core::relay_window::jid_from_spki(&spki).ok()?;
        let origin = std::str::from_utf8(origin).ok()?;
        if home.as_bytes() != jid || !canonical_origin(origin) {
            return None;
        }
        Access::decode(bundle, &Route::Relay(origin.to_owned()), &home, now)?;
        Some(1)
    })
    .ok()
    .flatten()
    .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    extern "C" fn check(_: *mut c_void, record: *const BorrowedStage) -> i32 {
        // SAFETY: stage keeps its record and the test fixture alive for this call.
        let s = unsafe { &*record };
        let field = |value: &Span| unsafe { std::slice::from_raw_parts(value.ptr, value.len) };
        let correct = field(&s.device_key) == [88; 32]
            && match s.port {
                0 => {
                    field(&s.origin) == b"https://example.org"
                        && field(&s.bundle) == b"opaque"
                        && s.addresses.len == 0
                }
                123 => {
                    field(&s.addresses) == b"10.0.0.2,10.0.0.1"
                        && s.bundle.len == 0
                        && s.origin.len == 0
                }
                _ => false,
            };
        i32::from(correct)
    }

    #[test]
    fn stage_excludes_migration_key_and_keeps_route() {
        let direct = Route::Direct {
            addresses: vec![[10, 0, 0, 2].into(), [10, 0, 0, 1].into()],
            port: 123,
        };
        let relay = Route::Relay("https://example.org".into());
        let make = |route, bundle, move_key| Stage {
            jid: "test",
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
        let key = Some(&[44; 32]);
        let run = |record| stage(record, std::ptr::null_mut(), check);
        assert!(run(make(&direct, None, None)));
        assert!(run(make(&relay, Some(b"opaque"), None)));
        assert!(!run(make(&relay, None, None)));
        assert!(!run(make(&direct, None, key)));
    }
}
