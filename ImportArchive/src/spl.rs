// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! C99 FFI bridge over `spl_client::abi` matching
//! `Sources/ImportArchiveBridge/include/spl_client_ffi.h`.

mod keyed;

use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::ptr;
#[cfg(target_vendor = "apple")]
use std::sync::{Arc, Once};

use spl_client::abi;
use zeroize::{Zeroize, Zeroizing};

/// Upper bound on a single FFI request payload or stream write chunk.
const MAX_SPL_INPUT_BYTES: usize = 64 << 20;

const INVALID_INPUT_JSON: &[u8] =
    br#"{"ok":false,"error":{"code":"invalid_input","message":"invalid ffi input"}}"#;
const INTERNAL_PANIC_JSON: &[u8] =
    br#"{"ok":false,"error":{"code":"internal_panic","message":"internal panic"}}"#;

/// Exact-sized owned byte buffer returned across the C ABI.
/// Release once via [`spl_bytes_free`].
#[repr(C)]
pub struct SplBytes {
    pub ptr: *mut u8,
    pub len: usize,
}

fn into_spl_bytes(bytes: Zeroizing<Vec<u8>>) -> SplBytes {
    if bytes.is_empty() {
        return SplBytes {
            ptr: ptr::null_mut(),
            len: 0,
        };
    }
    let mut boxed: Box<[u8]> = vec![0u8; bytes.len()].into_boxed_slice();
    boxed.copy_from_slice(&bytes);
    drop(bytes);
    let len = boxed.len();
    let ptr = Box::into_raw(boxed).cast::<u8>();
    SplBytes { ptr, len }
}

fn static_err_bytes(json: &[u8]) -> SplBytes {
    let mut boxed: Box<[u8]> = vec![0u8; json.len()].into_boxed_slice();
    boxed.copy_from_slice(json);
    let len = boxed.len();
    let ptr = Box::into_raw(boxed).cast::<u8>();
    SplBytes { ptr, len }
}

fn wipe_boxed_slice(boxed: &mut Box<[u8]>) {
    boxed.zeroize();
}

/// # Safety
/// If `len > 0`, `ptr` must be non-null and readable for `len` bytes for the
/// duration of this call.
unsafe fn input_slice<'a>(ptr: *const u8, len: usize) -> Result<&'a [u8], ()> {
    if len == 0 {
        return Ok(&[]);
    }
    if ptr.is_null() || len > MAX_SPL_INPUT_BYTES {
        return Err(());
    }
    // SAFETY: Caller guarantees `[ptr, ptr + len)` is valid for this call and
    // `len` is bounded above by `MAX_SPL_INPUT_BYTES`.
    Ok(unsafe { std::slice::from_raw_parts(ptr, len) })
}

fn call_slice_ffi(
    req_json: *const u8,
    req_len: usize,
    needs_resolver: bool,
    f: impl FnOnce(&[u8]) -> Zeroizing<Vec<u8>> + std::panic::UnwindSafe,
) -> SplBytes {
    // SAFETY: Pointer validity for `(req_json, req_len)` is guaranteed by the
    // enclosing `unsafe extern "C"` caller contract.
    let Ok(slice) = (unsafe { input_slice(req_json, req_len) }) else {
        return static_err_bytes(INVALID_INPUT_JSON);
    };
    if needs_resolver {
        ensure_apple_host_resolver();
    }
    std::panic::catch_unwind(|| into_spl_bytes(f(slice)))
        .unwrap_or_else(|_| static_err_bytes(INTERNAL_PANIC_JSON))
}

fn call_id_slice_ffi(
    id: u64,
    req_json: *const u8,
    req_len: usize,
    needs_resolver: bool,
    f: impl FnOnce(u64, &[u8]) -> Zeroizing<Vec<u8>> + std::panic::UnwindSafe,
) -> SplBytes {
    // SAFETY: Pointer validity for `(req_json, req_len)` is guaranteed by the
    // enclosing `unsafe extern "C"` caller contract.
    let Ok(slice) = (unsafe { input_slice(req_json, req_len) }) else {
        return static_err_bytes(INVALID_INPUT_JSON);
    };
    if needs_resolver {
        ensure_apple_host_resolver();
    }
    std::panic::catch_unwind(|| into_spl_bytes(f(id, slice)))
        .unwrap_or_else(|_| static_err_bytes(INTERNAL_PANIC_JSON))
}

fn call_scalar_ffi(f: impl FnOnce() -> Zeroizing<Vec<u8>> + std::panic::UnwindSafe) -> SplBytes {
    std::panic::catch_unwind(|| into_spl_bytes(f()))
        .unwrap_or_else(|_| static_err_bytes(INTERNAL_PANIC_JSON))
}

/// Orders addresses returned by OS resolution for Apple NAT64 synthesis:
/// 1. Loopback literals (`127.0.0.1`, `::1`, `localhost`, etc.) pass through unchanged.
/// 2. Non-loopback IPv4 literals discard IPv4-mapped IPv6 (`::ffff:*`) and prefer
///    synthesized NAT64 IPv6 ahead of raw IPv4.
/// 3. DNS hostnames and IPv6 literals preserve the OS's native RFC 6724 order.
pub(crate) fn order_resolved_addrs(host: &str, raw_addrs: Vec<SocketAddr>) -> Vec<SocketAddr> {
    let trimmed = host.trim();
    if is_loopback_host(trimmed) {
        return dedup_addrs(raw_addrs);
    }

    if let Ok(v4) = trimmed.parse::<Ipv4Addr>()
        && !v4.is_loopback()
    {
        let mut synthesized_v6 = Vec::new();
        let mut v4_addrs = Vec::new();
        for addr in raw_addrs {
            match addr {
                SocketAddr::V6(v6) => {
                    if v6.ip().to_ipv4_mapped().is_none() {
                        synthesized_v6.push(SocketAddr::V6(v6));
                    }
                }
                SocketAddr::V4(v4_addr) => {
                    v4_addrs.push(SocketAddr::V4(v4_addr));
                }
            }
        }
        synthesized_v6.extend(v4_addrs);
        return dedup_addrs(synthesized_v6);
    }

    dedup_addrs(raw_addrs)
}

fn is_loopback_host(host: &str) -> bool {
    if host.eq_ignore_ascii_case("localhost") {
        return true;
    }
    let unbracketed = host
        .strip_prefix('[')
        .and_then(|rest| rest.strip_suffix(']'))
        .unwrap_or(host);
    unbracketed
        .parse::<IpAddr>()
        .is_ok_and(|addr| addr.is_loopback())
}

fn dedup_addrs(addrs: Vec<SocketAddr>) -> Vec<SocketAddr> {
    let mut out = Vec::with_capacity(addrs.len());
    for addr in addrs {
        if !out.contains(&addr) {
            out.push(addr);
        }
    }
    out
}

#[cfg(target_vendor = "apple")]
struct DarwinNat64Resolver;

#[cfg(target_vendor = "apple")]
impl spl_client::HostResolver for DarwinNat64Resolver {
    fn resolve(&self, host: &str, port: u16) -> std::io::Result<Vec<SocketAddr>> {
        use std::ffi::CString;
        use std::net::{Ipv6Addr, SocketAddrV4, SocketAddrV6};

        let trimmed = host.trim();
        let unbracketed = trimmed
            .strip_prefix('[')
            .and_then(|rest| rest.strip_suffix(']'))
            .unwrap_or(trimmed);

        // 1. Direct loopback IP literals bypass getaddrinfo / AI_ADDRCONFIG completely.
        if let Ok(ip) = unbracketed.parse::<IpAddr>()
            && ip.is_loopback()
        {
            return Ok(vec![SocketAddr::new(ip, port)]);
        }

        // Plain non-loopback IPv6 literals without zone IDs pass straight through.
        if let Ok(v6) = unbracketed.parse::<Ipv6Addr>() {
            return Ok(vec![SocketAddr::new(IpAddr::V6(v6), port)]);
        }

        let is_zoned_v6 = unbracketed
            .split_once('%')
            .is_some_and(|(addr, zone)| !zone.is_empty() && addr.parse::<Ipv6Addr>().is_ok());

        let is_non_loopback_v4 = unbracketed
            .parse::<Ipv4Addr>()
            .ok()
            .filter(|ip| !ip.is_loopback());

        let flags = if trimmed.eq_ignore_ascii_case("localhost") {
            0
        } else if is_zoned_v6 {
            libc::AI_NUMERICHOST
        } else if is_non_loopback_v4.is_some() {
            libc::AI_DEFAULT
        } else {
            libc::AI_ADDRCONFIG
        };

        let host_c = CString::new(unbracketed).map_err(|_| {
            std::io::Error::new(std::io::ErrorKind::InvalidInput, "invalid host name")
        })?;
        let port_c = CString::new(port.to_string())
            .map_err(|_| std::io::Error::new(std::io::ErrorKind::InvalidInput, "invalid port"))?;

        let mut hints: libc::addrinfo = unsafe { std::mem::zeroed() };
        hints.ai_family = libc::AF_UNSPEC;
        hints.ai_socktype = libc::SOCK_STREAM;
        hints.ai_flags = flags;

        let mut head: *mut libc::addrinfo = ptr::null_mut();
        // SAFETY: `host_c`, `port_c`, `hints`, and `head` are valid for the call.
        let rc = unsafe { libc::getaddrinfo(host_c.as_ptr(), port_c.as_ptr(), &hints, &mut head) };
        if rc != 0 {
            if let Some(v4) = is_non_loopback_v4 {
                return Ok(vec![SocketAddr::new(IpAddr::V4(v4), port)]);
            }
            return Err(std::io::Error::other(format!("getaddrinfo failed ({rc})")));
        }

        let mut raw = Vec::new();
        let mut cursor = head;
        while !cursor.is_null() {
            // SAFETY: `cursor` traverses the linked list allocated by `getaddrinfo`
            // until `freeaddrinfo(head)` below.
            let entry = unsafe { &*cursor };
            if !entry.ai_addr.is_null() {
                if entry.ai_family == libc::AF_INET
                    && (entry.ai_addrlen as usize) >= std::mem::size_of::<libc::sockaddr_in>()
                {
                    // SAFETY: `ai_family == AF_INET` and `ai_addrlen` covers `sockaddr_in`.
                    let sin = unsafe { &*(entry.ai_addr.cast::<libc::sockaddr_in>()) };
                    let ip = Ipv4Addr::from(u32::from_be(sin.sin_addr.s_addr));
                    let p = u16::from_be(sin.sin_port);
                    raw.push(SocketAddr::V4(SocketAddrV4::new(ip, p)));
                } else if entry.ai_family == libc::AF_INET6
                    && (entry.ai_addrlen as usize) >= std::mem::size_of::<libc::sockaddr_in6>()
                {
                    // SAFETY: `ai_family == AF_INET6` and `ai_addrlen` covers `sockaddr_in6`.
                    let sin6 = unsafe { &*(entry.ai_addr.cast::<libc::sockaddr_in6>()) };
                    let ip = Ipv6Addr::from(sin6.sin6_addr.s6_addr);
                    let p = u16::from_be(sin6.sin6_port);
                    raw.push(SocketAddr::V6(SocketAddrV6::new(
                        ip,
                        p,
                        u32::from_be(sin6.sin6_flowinfo),
                        sin6.sin6_scope_id,
                    )));
                }
            }
            cursor = entry.ai_next;
        }
        // SAFETY: `head` was allocated by `getaddrinfo` with `rc == 0`.
        unsafe { libc::freeaddrinfo(head) };

        let ordered = order_resolved_addrs(unbracketed, raw);
        if ordered.is_empty() {
            if let Some(v4) = is_non_loopback_v4 {
                return Ok(vec![SocketAddr::new(IpAddr::V4(v4), port)]);
            }
            return Err(std::io::Error::new(
                std::io::ErrorKind::AddrNotAvailable,
                "no addresses resolved",
            ));
        }
        Ok(ordered)
    }
}

fn ensure_apple_host_resolver() {
    #[cfg(target_vendor = "apple")]
    {
        static HOST_RESOLVER_INIT: Once = Once::new();
        HOST_RESOLVER_INIT.call_once(|| {
            spl_client::register_host_resolver(Some(Arc::new(DarwinNat64Resolver)));
        });
    }
}

/// Zeroize and free an `SplBytes` buffer returned by any `spl_*` function.
/// Safe no-op when `bytes.ptr == NULL || bytes.len == 0`.
///
/// # Safety
/// `bytes` must be empty (`ptr == NULL` or `len == 0`) or a buffer returned by
/// an `spl_*` function in this module that has not yet been freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_bytes_free(bytes: SplBytes) {
    if bytes.ptr.is_null() || bytes.len == 0 {
        return;
    }
    // SAFETY: `bytes` originated from `Box::into_raw` on an exact-sized
    // `Box<[u8]>` of length `bytes.len`.
    let slice_ptr = ptr::slice_from_raw_parts_mut(bytes.ptr, bytes.len);
    let mut boxed = unsafe { Box::from_raw(slice_ptr) };
    wipe_boxed_slice(&mut boxed);
    drop(boxed);
}

// ---------------------------------------------------------------------------
// Pure helpers (8)
// ---------------------------------------------------------------------------

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_derive_mark(req_json: *const u8, req_len: usize) -> SplBytes {
    call_slice_ffi(req_json, req_len, false, abi::derive_mark)
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_parse_pair_link(req_json: *const u8, req_len: usize) -> SplBytes {
    call_slice_ffi(req_json, req_len, false, abi::parse_pair_link)
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_generate_csr(req_json: *const u8, req_len: usize) -> SplBytes {
    call_slice_ffi(req_json, req_len, false, abi::generate_csr)
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_extract_ca_jid(req_json: *const u8, req_len: usize) -> SplBytes {
    call_slice_ffi(req_json, req_len, false, abi::extract_ca_jid)
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_cert_chain_fingerprints(
    req_json: *const u8,
    req_len: usize,
) -> SplBytes {
    call_slice_ffi(req_json, req_len, false, abi::cert_chain_fingerprints)
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_verify_key_binding(req_json: *const u8, req_len: usize) -> SplBytes {
    call_slice_ffi(req_json, req_len, false, abi::verify_key_binding)
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_parse_relay_token_claims(
    req_json: *const u8,
    req_len: usize,
) -> SplBytes {
    call_slice_ffi(req_json, req_len, false, abi::parse_relay_token_claims)
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_validate_relay_access(
    req_json: *const u8,
    req_len: usize,
) -> SplBytes {
    call_slice_ffi(req_json, req_len, false, abi::validate_relay_access)
}

// ---------------------------------------------------------------------------
// Pairing, enrollment, and relay token refresh (4)
// ---------------------------------------------------------------------------

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_pair_start(req_json: *const u8, req_len: usize) -> SplBytes {
    call_slice_ffi(req_json, req_len, true, abi::pair_start)
}

#[unsafe(no_mangle)]
pub extern "C" fn spl_pair_cancel(op_id: u64) -> SplBytes {
    call_scalar_ffi(|| abi::pair_cancel(op_id))
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_enroll_device(req_json: *const u8, req_len: usize) -> SplBytes {
    call_slice_ffi(req_json, req_len, true, abi::enroll_device)
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_refresh_device_token(req_json: *const u8, req_len: usize) -> SplBytes {
    call_slice_ffi(req_json, req_len, true, abi::refresh_device_token)
}

// ---------------------------------------------------------------------------
// Persistent session, loopback bridge, streaming HTTP, and events (20)
// ---------------------------------------------------------------------------

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_session_create(req_json: *const u8, req_len: usize) -> SplBytes {
    call_slice_ffi(req_json, req_len, true, abi::session_create)
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_session_connect(
    session_id: u64,
    req_json: *const u8,
    req_len: usize,
) -> SplBytes {
    call_id_slice_ffi(session_id, req_json, req_len, true, abi::session_connect)
}

#[unsafe(no_mangle)]
pub extern "C" fn spl_session_destroy(session_id: u64) -> SplBytes {
    call_scalar_ffi(|| abi::session_destroy(session_id))
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_session_update_endpoints(
    session_id: u64,
    req_json: *const u8,
    req_len: usize,
) -> SplBytes {
    call_id_slice_ffi(
        session_id,
        req_json,
        req_len,
        false,
        abi::session_update_endpoints,
    )
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_session_update_relay(
    session_id: u64,
    req_json: *const u8,
    req_len: usize,
) -> SplBytes {
    call_id_slice_ffi(
        session_id,
        req_json,
        req_len,
        false,
        abi::session_update_relay,
    )
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_session_set_keepalive(
    session_id: u64,
    req_json: *const u8,
    req_len: usize,
) -> SplBytes {
    call_id_slice_ffi(
        session_id,
        req_json,
        req_len,
        false,
        abi::session_set_keepalive,
    )
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_session_request_reconnect(
    session_id: u64,
    req_json: *const u8,
    req_len: usize,
) -> SplBytes {
    call_id_slice_ffi(
        session_id,
        req_json,
        req_len,
        true,
        abi::session_request_reconnect,
    )
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_session_request_upgrade(
    session_id: u64,
    req_json: *const u8,
    req_len: usize,
) -> SplBytes {
    call_id_slice_ffi(
        session_id,
        req_json,
        req_len,
        true,
        abi::session_request_upgrade,
    )
}

// Handles keep a late Swift call from dereferencing an already retired
// origin. Never hold the table lock across a blocking session operation.
type Origins = std::collections::HashMap<u64, std::sync::Arc<abi::LoopbackReservation>>;
static ORIGINS: std::sync::LazyLock<std::sync::Mutex<Origins>> =
    std::sync::LazyLock::new(std::sync::Mutex::default);

#[unsafe(no_mangle)]
pub extern "C" fn sol_origin_create() -> u64 {
    use std::sync::atomic::{AtomicU64, Ordering};
    static NEXT: AtomicU64 = AtomicU64::new(1);
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    ORIGINS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .insert(id, Default::default());
    id
}

#[unsafe(no_mangle)]
pub extern "C" fn sol_origin_release(id: u64) {
    let owner = ORIGINS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .remove(&id);
    if let Some(owner) = owner {
        owner.release();
    }
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sol_origin_serve(
    handle: u64,
    session_id: u64,
    req_json: *const u8,
    req_len: usize,
) -> SplBytes {
    call_id_slice_ffi(session_id, req_json, req_len, false, |id, body| {
        let owner = ORIGINS
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&handle)
            .cloned();
        match owner {
            Some(owner) => abi::session_start_reserved_bridge(id, body, &owner),
            None => Zeroizing::new(INVALID_INPUT_JSON.to_vec()),
        }
    })
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_session_start_bridge(
    session_id: u64,
    req_json: *const u8,
    req_len: usize,
) -> SplBytes {
    call_id_slice_ffi(
        session_id,
        req_json,
        req_len,
        false,
        abi::session_start_bridge,
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn spl_session_stop_bridge(session_id: u64) -> SplBytes {
    call_scalar_ffi(|| abi::session_stop_bridge(session_id))
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_session_request(
    session_id: u64,
    req_json: *const u8,
    req_len: usize,
) -> SplBytes {
    call_id_slice_ffi(session_id, req_json, req_len, false, abi::session_request)
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_stream_open(
    session_id: u64,
    req_json: *const u8,
    req_len: usize,
) -> SplBytes {
    call_id_slice_ffi(session_id, req_json, req_len, false, abi::stream_open)
}

/// # Safety
/// See `spl_client_ffi.h` input pointer contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn spl_stream_write(
    stream_handle: u64,
    bytes: *const u8,
    bytes_len: usize,
) -> SplBytes {
    call_id_slice_ffi(stream_handle, bytes, bytes_len, false, abi::stream_write)
}

#[unsafe(no_mangle)]
pub extern "C" fn spl_stream_finish_write(stream_handle: u64) -> SplBytes {
    call_scalar_ffi(|| abi::stream_finish_write(stream_handle))
}

#[unsafe(no_mangle)]
pub extern "C" fn spl_stream_read(stream_handle: u64) -> SplBytes {
    call_scalar_ffi(|| abi::stream_read(stream_handle))
}

#[unsafe(no_mangle)]
pub extern "C" fn spl_stream_cancel(stream_handle: u64) -> SplBytes {
    call_scalar_ffi(|| abi::stream_cancel(stream_handle))
}

#[unsafe(no_mangle)]
pub extern "C" fn spl_session_status(session_id: u64, now_unix_ms: i64) -> SplBytes {
    call_scalar_ffi(|| abi::session_status(session_id, now_unix_ms))
}

#[unsafe(no_mangle)]
pub extern "C" fn spl_session_is_transferring(
    session_id: u64,
    quiet_ms: u64,
    pending_limit_ms: u64,
) -> SplBytes {
    call_scalar_ffi(|| abi::session_is_transferring(session_id, quiet_ms, pending_limit_ms))
}

#[unsafe(no_mangle)]
pub extern "C" fn spl_session_poll_events(session_id: u64, max_events: usize) -> SplBytes {
    call_scalar_ffi(|| abi::session_poll_events(session_id, max_events))
}

#[unsafe(no_mangle)]
pub extern "C" fn spl_session_wait_events(
    session_id: u64,
    max_events: usize,
    timeout_ms: u64,
) -> SplBytes {
    call_scalar_ffi(|| abi::session_wait_events(session_id, max_events, timeout_ms))
}

#[unsafe(no_mangle)]
pub extern "C" fn spl_session_shutdown(session_id: u64) -> SplBytes {
    call_scalar_ffi(|| abi::session_shutdown(session_id))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};
    use std::net::{Ipv6Addr, SocketAddrV4, SocketAddrV6};

    fn parse_and_free(raw: SplBytes) -> Value {
        assert!(!raw.ptr.is_null());
        assert!(raw.len > 0);
        let bytes = unsafe { std::slice::from_raw_parts(raw.ptr, raw.len) }.to_vec();
        unsafe { spl_bytes_free(raw) };
        serde_json::from_slice(&bytes).expect("FFI must return valid UTF-8 JSON")
    }

    #[test]
    fn wipe_boxed_slice_overwrites_every_byte_to_zero() {
        let mut boxed: Box<[u8]> = b"super-secret-device-token-and-key"
            .to_vec()
            .into_boxed_slice();
        assert!(boxed.iter().any(|&b| b != 0));
        wipe_boxed_slice(&mut boxed);
        assert!(boxed.iter().all(|&b| b == 0));
    }

    #[test]
    fn spl_bytes_free_tolerates_null_and_zero_length() {
        unsafe {
            spl_bytes_free(SplBytes {
                ptr: ptr::null_mut(),
                len: 0,
            });
            spl_bytes_free(SplBytes {
                ptr: ptr::null_mut(),
                len: 64,
            });
            let mut sentinel = 1u8;
            spl_bytes_free(SplBytes {
                ptr: &mut sentinel,
                len: 0,
            });
        }
    }

    #[test]
    fn bounds_checks_and_panic_containment_return_secret_free_errors() {
        let null_nonzero = parse_and_free(unsafe { spl_derive_mark(ptr::null(), 8) });
        assert_eq!(null_nonzero["ok"], false);
        assert_eq!(null_nonzero["error"]["code"], "invalid_input");

        let dummy = 0u8;
        let oversized = parse_and_free(unsafe { spl_derive_mark(&dummy, MAX_SPL_INPUT_BYTES + 1) });
        assert_eq!(oversized["ok"], false);
        assert_eq!(oversized["error"]["code"], "invalid_input");

        let empty_null = parse_and_free(unsafe { spl_derive_mark(ptr::null(), 0) });
        assert_eq!(empty_null["ok"], false);

        let panicked = parse_and_free(call_scalar_ffi(|| {
            panic!("synthetic panic with secret-canary-12345");
        }));
        assert_eq!(panicked["ok"], false);
        assert_eq!(panicked["error"]["code"], "internal_panic");
        assert!(!panicked.to_string().contains("secret-canary-12345"));
    }

    #[test]
    fn derive_mark_and_parse_pair_link_round_trip_across_c_abi() {
        let mark_req = json!({ "jid": "01234567-89ab-cdef-0123-456789abcdef" }).to_string();
        let mark = parse_and_free(unsafe { spl_derive_mark(mark_req.as_ptr(), mark_req.len()) });
        assert_eq!(mark["ok"], true);
        assert_eq!(mark["value"]["jid"], "01234567-89ab-cdef-0123-456789abcdef");
        assert_eq!(mark["value"]["words"].as_array().map(Vec::len), Some(2));

        let bad_link_req = json!({
            "link": "https://go.solstone.app/p#!",
            "admission": "strict_native",
            "normalize_zero_port": false
        })
        .to_string();
        let bad = parse_and_free(unsafe {
            spl_parse_pair_link(bad_link_req.as_ptr(), bad_link_req.len())
        });
        assert_eq!(bad["ok"], false);
        assert_eq!(bad["error"]["code"], "pair_link");
        assert_eq!(bad["error"]["pair_link"]["kind"], "invalid_symbol");
        assert_eq!(bad["error"]["pair_link"]["symbol"], "!");
    }

    #[test]
    fn order_resolved_addrs_handles_loopback_nat64_v4mapped_and_dns_order() {
        let v4_loopback = SocketAddr::V4(SocketAddrV4::new(Ipv4Addr::LOCALHOST, 7657));
        let v6_loopback = SocketAddr::V6(SocketAddrV6::new(Ipv6Addr::LOCALHOST, 7657, 0, 0));
        assert_eq!(
            order_resolved_addrs("127.0.0.1", vec![v4_loopback]),
            vec![v4_loopback]
        );
        assert_eq!(
            order_resolved_addrs("::1", vec![v6_loopback]),
            vec![v6_loopback]
        );
        assert_eq!(
            order_resolved_addrs("localhost", vec![v6_loopback, v4_loopback]),
            vec![v6_loopback, v4_loopback]
        );

        let lan_v4 = SocketAddr::V4(SocketAddrV4::new(Ipv4Addr::new(192, 168, 1, 20), 7657));
        let mapped_v6 = SocketAddr::V6(SocketAddrV6::new(
            Ipv4Addr::new(192, 168, 1, 20).to_ipv6_mapped(),
            7657,
            0,
            0,
        ));
        let nat64_v6 = SocketAddr::V6(SocketAddrV6::new(
            "64:ff9b::192.168.1.20".parse().unwrap(),
            7657,
            0,
            0,
        ));
        assert_eq!(
            order_resolved_addrs("192.168.1.20", vec![lan_v4, mapped_v6, nat64_v6, nat64_v6]),
            vec![nat64_v6, lan_v4]
        );

        let dns_v4 = SocketAddr::V4(SocketAddrV4::new(Ipv4Addr::new(203, 0, 113, 10), 443));
        let dns_v6 = SocketAddr::V6(SocketAddrV6::new(
            "2001:db8::10".parse().unwrap(),
            443,
            0,
            0,
        ));
        assert_eq!(
            order_resolved_addrs("link.solstone.app", vec![dns_v4, dns_v6]),
            vec![dns_v4, dns_v6]
        );
    }
}
