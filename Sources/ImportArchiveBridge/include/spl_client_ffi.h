/* SPDX-License-Identifier: AGPL-3.0-only
 * Copyright (c) 2026 sol pbc
 *
 * Canonical C99 ABI contract for consumer staticlib / JNI shims wrapping the
 * safe Rust `spl_client::abi` facade.
 *
 * Memory & Secret-Wiping Contract:
 *   - Every function returning `SplBytes` hands ownership of a UTF-8 JSON
 *     envelope buffer to the caller.
 *   - Consumer Rust shims allocate an exact-sized `Box<[u8]>` (for example
 *     `vec![0u8; src.len()].into_boxed_slice()`), copy from the `Zeroizing<Vec<u8>>`
 *     returned by `spl_client::abi`, drop the `Zeroizing<Vec<u8>>` (wiping any
 *     over-capacity heap bytes), and return `{ ptr, len }` (or `{ NULL, 0 }` when
 *     empty).
 *   - Every returned `SplBytes` MUST be released by calling `spl_bytes_free`.
 *   - `spl_bytes_free` MUST treat `bytes.ptr == NULL || bytes.len == 0` as a
 *     safe no-op, otherwise reconstruct the exact-sized `Box<[u8]>` of length
 *     `bytes.len`, zeroize every byte before deallocation, and free it.
 *   - Callers MUST wipe transient input buffers containing private keys, device
 *     tokens, attestations, pairing secrets, or loopback capabilities after each
 *     call returns.
 *
 * Input Pointer & Panic-Containment Contract:
 *   - Input byte slices with `(ptr == NULL && len == 0)` are treated as an
 *     empty slice `&[]` (valid for functions with optional empty payloads;
 *     functions requiring a JSON object return `invalid_input`).
 *   - Input byte slices with `(ptr == NULL && len > 0)` MUST fail closed in
 *     the consumer shim without dereferencing `ptr`, returning an `invalid_input`
 *     JSON error envelope.
 *   - Consumer shims MUST NOT unwind across `extern "C"`; both `spl_client::abi`
 *     and every consumer `extern "C"` wrapper wrap execution in
 *     `std::panic::catch_unwind` and return a constant secret-free
 *     `internal_panic` JSON error envelope without formatting panic payloads.
 *
 * Note: `spl_client::register_host_resolver` is a Rust-only hook for consumer
 * `staticlib` crates (such as Apple NAT64 `getaddrinfo(AI_DEFAULT)` adapters)
 * and is intentionally not declared in this C header.
 */

#ifndef SPL_CLIENT_FFI_H
#define SPL_CLIENT_FFI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Exact-sized owned byte buffer returned across the C ABI. */
typedef struct SplBytes {
    uint8_t *ptr;
    size_t len;
} SplBytes;

/* Zeroize and free an `SplBytes` buffer returned by any `spl_*` function.
 * Safe no-op when `bytes.ptr == NULL || bytes.len == 0`. */
void spl_bytes_free(SplBytes bytes);

/* Pure helpers (8) */
SplBytes spl_derive_mark(const uint8_t *req_json, size_t req_len);
SplBytes spl_parse_pair_link(const uint8_t *req_json, size_t req_len);
SplBytes spl_generate_csr(const uint8_t *req_json, size_t req_len);
SplBytes spl_extract_ca_jid(const uint8_t *req_json, size_t req_len);
SplBytes spl_cert_chain_fingerprints(const uint8_t *req_json, size_t req_len);
SplBytes spl_verify_key_binding(const uint8_t *req_json, size_t req_len);
SplBytes spl_parse_relay_token_claims(const uint8_t *req_json, size_t req_len);
SplBytes spl_validate_relay_access(const uint8_t *req_json, size_t req_len);

/* Pairing, enrollment, and relay token refresh (4) */
SplBytes spl_pair_start(const uint8_t *req_json, size_t req_len);
SplBytes spl_pair_cancel(uint64_t op_id);
SplBytes spl_enroll_device(const uint8_t *req_json, size_t req_len);
SplBytes spl_refresh_device_token(const uint8_t *req_json, size_t req_len);

/* Persistent session, loopback bridge, streaming HTTP, and events (21) */
SplBytes spl_session_create(const uint8_t *req_json, size_t req_len);
SplBytes spl_session_connect(uint64_t session_id, const uint8_t *req_json, size_t req_len);
SplBytes spl_session_destroy(uint64_t session_id);
SplBytes spl_session_update_endpoints(uint64_t session_id, const uint8_t *req_json, size_t req_len);
SplBytes spl_session_update_relay(uint64_t session_id, const uint8_t *req_json, size_t req_len);
SplBytes spl_session_set_keepalive(uint64_t session_id, const uint8_t *req_json, size_t req_len);
SplBytes spl_session_request_reconnect(uint64_t session_id, const uint8_t *req_json, size_t req_len);
SplBytes spl_session_request_upgrade(uint64_t session_id, const uint8_t *req_json, size_t req_len);
SplBytes spl_session_start_bridge(uint64_t session_id, const uint8_t *req_json, size_t req_len);
SplBytes spl_session_stop_bridge(uint64_t session_id);
SplBytes spl_session_request(uint64_t session_id, const uint8_t *req_json, size_t req_len);
SplBytes spl_stream_open(uint64_t session_id, const uint8_t *req_json, size_t req_len);
SplBytes spl_stream_write(uint64_t stream_handle, const uint8_t *bytes, size_t bytes_len);
SplBytes spl_stream_finish_write(uint64_t stream_handle);
SplBytes spl_stream_read(uint64_t stream_handle);
SplBytes spl_stream_cancel(uint64_t stream_handle);
SplBytes spl_session_status(uint64_t session_id, int64_t now_unix_ms);
SplBytes spl_session_is_transferring(
    uint64_t session_id,
    uint64_t quiet_ms,
    uint64_t pending_limit_ms
);
SplBytes spl_session_poll_events(uint64_t session_id, size_t max_events);
SplBytes spl_session_wait_events(uint64_t session_id, size_t max_events, uint64_t timeout_ms);
SplBytes spl_session_shutdown(uint64_t session_id);

#ifdef __cplusplus
}
#endif

#endif /* SPL_CLIENT_FFI_H */
