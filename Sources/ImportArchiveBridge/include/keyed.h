// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#pragma once
#include "spl_client_ffi.h"
#include <stddef.h>
#include <stdint.h>

// Borrowed immutable inputs for this call only. Returns 1 for a usable route, 0 otherwise.
int32_t solstone_check_relay_route(const uint8_t *ca, size_t ca_len,
                                   const uint8_t *jid, size_t jid_len,
                                   const uint8_t *origin, size_t origin_len,
                                   const uint8_t *bundle, size_t bundle_len,
                                   uint64_t now);

// Each field is immutable and valid only for the synchronous save callback.
// move_key is always empty on macOS; kept for ABI alignment across Apple clients.
typedef struct {
    const uint8_t *ptr;
    size_t len;
} SolstoneSpan;

typedef struct {
    SolstoneSpan jid, handle, cid, ca, leaf, spki;
    SolstoneSpan private_key, device_key, move_key;
    SolstoneSpan addresses, origin, bundle;
    uint16_t port;
} SolstoneStage;

typedef int32_t (*SolstoneSave)(void *, const SolstoneStage *);

SplBytes solstone_invitation(const uint8_t *link, size_t count);
SplBytes solstone_comparison(const uint8_t *fields, size_t count);
SplBytes solstone_parse_local_invitation_reply(const uint8_t *body, size_t body_len,
                                               const uint8_t *expected_jid, size_t jid_len);
int32_t solstone_enroll(const uint8_t *link, size_t count,
                        const uint8_t *label, size_t label_len,
                        void *context, SolstoneSave save);

// Ownership transfers to Rust. All callbacks may run on background threads.
// read borrows the output only during the call. release consumes one retain.
typedef struct {
    void *context;
    int32_t (*current)(void *);
    size_t (*read)(void *, uint8_t *, size_t);
    int32_t (*admitted)(void *);
    void (*revoked)(void *);
    void (*release)(void *);
} SolstoneSlot;

uint64_t solstone_keyed_connect(SolstoneSlot slot);
