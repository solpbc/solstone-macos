// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::ensure_apple_host_resolver;
use spl_client::keyed::{self, NativeProof, NativeRoute, NativeSlot};
use spl_core::pairlink::v2::canonical_origin;
use std::ffi::c_void;
use std::net::Ipv4Addr;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::Arc;
use zeroize::Zeroizing;

type Check = extern "C" fn(*mut c_void) -> i32;
type Notify = extern "C" fn(*mut c_void);
type Read = extern "C" fn(*mut c_void, *mut u8, usize) -> usize;

#[repr(C)]
pub struct Callbacks {
    context: *mut c_void,
    current: Check,
    read: Read,
    admitted: Check,
    revoked: Notify,
    release: Notify,
}

// SAFETY: Swift transfers one retained, synchronized object. Its only
// accesses are these thread-safe callbacks, until the last Arc drops.
unsafe impl Send for Callbacks {}
// SAFETY: concurrent calls use the same serialized Swift guard.
unsafe impl Sync for Callbacks {}

impl Drop for Callbacks {
    fn drop(&mut self) {
        (self.release)(self.context);
    }
}

// This buffer never leaves the process. The public route follows the
// fixed handle and device key. A zero port selects the hosted fields.
fn decode(input: &[u8]) -> Option<NativeProof> {
    let (id, tail) = input.split_at_checked(16)?;
    let (key, tail) = tail.split_at_checked(32)?;
    let (port, tail) = tail.split_at_checked(2)?;
    let port = u16::from_be_bytes(port.try_into().ok()?);
    let route = if port != 0 {
        let list = std::str::from_utf8(tail).ok()?;
        if list.len() > 63 {
            return None;
        }
        let ips = list
            .split(',')
            .map(str::parse::<Ipv4Addr>)
            .collect::<Result<Vec<_>, _>>()
            .ok()?;
        if !(1..=4).contains(&ips.len()) {
            return None;
        }
        NativeRoute::Direct(ips, port)
    } else {
        let (jid, tail) = tail.split_at_checked(36)?;
        let (len, tail) = tail.split_at_checked(2)?;
        let (origin, bundle) =
            tail.split_at_checked(usize::from(u16::from_be_bytes(len.try_into().ok()?)))?;
        let origin = std::str::from_utf8(origin).ok()?;
        if !canonical_origin(origin) || bundle.is_empty() {
            return None;
        }
        NativeRoute::Relay {
            jid: std::str::from_utf8(jid).ok()?.to_owned(),
            origin: origin.to_owned(),
            bundle: Zeroizing::new(bundle.to_vec()),
        }
    };
    let mut device = Zeroizing::new([0; 32]);
    device.copy_from_slice(key);
    Some(NativeProof {
        id: id.try_into().ok()?,
        device,
        route,
    })
}

impl NativeSlot for Callbacks {
    fn current(&self) -> bool {
        (self.current)(self.context) == 1
    }

    fn proof(&self) -> Option<NativeProof> {
        let mut scratch = Zeroizing::new(vec![0u8; 65536]);
        let n = (self.read)(self.context, scratch.as_mut_ptr(), scratch.len());
        decode(scratch.get(..n)?)
    }

    fn admitted(&self) -> bool {
        (self.admitted)(self.context) == 1
    }

    fn revoked(&self) {
        (self.revoked)(self.context);
    }
}

/// # Safety
/// The handle is readable for this call. The context has a transferred
/// retain, with non-null, thread-safe callbacks valid until release.
/// The read callback borrows its writable buffer for the call only.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn solstone_keyed_connect(
    handle: *const u8,
    len: usize,
    callbacks: Callbacks,
) -> u64 {
    catch_unwind(AssertUnwindSafe(move || {
        if len != 16 || handle.is_null() {
            return None;
        }
        // SAFETY: the caller lends exactly len bytes above.
        let id = unsafe { std::slice::from_raw_parts(handle, len) }
            .try_into()
            .ok()?;
        ensure_apple_host_resolver();
        keyed::connect(id, Arc::new(callbacks))
    }))
    .ok()
    .flatten()
    .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bounded_proof_keeps_device_key_and_direct_order() {
        let mut bytes = [vec![3; 16], vec![7; 32]].concat();
        bytes.extend(3000u16.to_be_bytes());
        bytes.extend(b"10.0.0.2,10.0.0.1");
        let value = decode(&bytes).unwrap();
        assert_eq!(value.id, [3; 16]);
        assert_eq!(*value.device, [7; 32]);
        let NativeRoute::Direct(ips, port) = value.route else {
            panic!("direct");
        };
        assert_eq!(port, 3000);
        assert_eq!(
            ips,
            [Ipv4Addr::new(10, 0, 0, 2), Ipv4Addr::new(10, 0, 0, 1)]
        );
        bytes.push(b',');
        assert!(decode(&bytes).is_none());
    }

    #[test]
    fn reject_unusable_relay_before_connect() {
        for origin in [
            "http://example.org",
            "https://Example.org",
            "https://example.org",
        ] {
            let mut bytes = vec![0; 50];
            bytes.extend([b'0'; 36]);
            bytes.extend(u16::try_from(origin.len()).unwrap().to_be_bytes());
            bytes.extend(origin.as_bytes());
            for i in 0..=bytes.len() {
                assert!(decode(&bytes[..i]).is_none());
            }
            bytes.push(1);
            assert_eq!(decode(&bytes).is_some(), origin == "https://example.org");
        }
    }
}
