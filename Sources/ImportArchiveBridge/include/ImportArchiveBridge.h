// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#pragma once
#include "download.h"
#include "keyed.h"
#include "spl_client_ffi.h"
#include "../../../vendor/solstone-folder-eligibility/ffi/folder.h"
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stddef.h>

// App-owned journal origin. Releasing a handle permanently invalidates it.
uint64_t sol_origin_create(void);
void sol_origin_release(uint64_t handle);
SplBytes sol_origin_serve(uint64_t handle, uint64_t session_id, const uint8_t * _Nullable request, size_t size);

typedef struct {
    uint32_t status, flags;
    uint64_t keep_bytes, blogger_bytes, gemini_bytes, archive_bytes;
} SolArchiveReport;

SolArchiveReport sol_inspect_archive(int32_t fd, uint64_t length,
    bool (* _Nullable cancelled)(void * _Nullable), void * _Nullable context);

// The app provides a process-lifetime paired transport. Called on the Photos worker only.
typedef int32_t (*SolImportExchange)(const char * _Nonnull binding, uint64_t generation,
    const uint8_t * _Nullable request, size_t size, uint8_t * _Nonnull response, size_t capacity);
char * _Nullable sol_discovery(const char * _Nonnull input, SolImportExchange _Nonnull exchange);
void sol_discovery_release(char * _Nonnull result);

size_t sol_structured_export_max_bytes(void);
// 0 = no match, 1 = transcript, 2 = unreadable (never offer as a document).
uint8_t sol_structured_export_layout(const char * _Nullable extension, size_t extension_len,
    const void * _Nullable bytes, size_t length);

// Import decisions borrow their arguments only for the duration of the call.
typedef struct { const char * _Nullable data; size_t length; } SolImportText;
typedef struct { int64_t size; uint8_t streak; } SolImportGrowth;
int64_t sol_import_resume(int64_t advertised, int64_t current, int64_t previous,
                          int64_t unanswered, int64_t offset, int64_t total);
int64_t sol_import_length(int64_t current, int64_t offset, int64_t total);
bool sol_import_receipt(int64_t offset, int64_t total, int64_t sent,
                        int64_t next, int64_t reported, bool complete);
SolImportGrowth sol_import_growth(int64_t advertised, int64_t current,
                                 uint8_t streak, int64_t sent, uint64_t elapsed_ms);
uint64_t sol_import_retry_seconds(size_t step);
uint32_t sol_import_checksum_retries(void);
enum { SolImportOther, SolImportStaged, SolImportStarted, SolImportDuplicate, SolImportReview };
uint8_t sol_import_answer(uint16_t http, bool start, SolImportText status,
                          SolImportText reason, SolImportText kind);
bool sol_import_duplicate(uint16_t http, SolImportText status, SolImportText reason,
                          SolImportText kind, bool has_nullable_id);
bool sol_import_confirmed(SolImportText status, bool active, SolImportText saved_state);

// Heap-owned UTF-8 JSON bytes returned by sol_notice_dispatch. Free once with sol_notice_bytes_free.
typedef struct {
    uint8_t * _Nullable data;
    size_t length;
} SolNoticeBytes;

SolNoticeBytes sol_agent_sessions_dispatch(const uint8_t * _Nullable input, size_t input_len);
SolNoticeBytes sol_notice_dispatch(const uint8_t * _Nullable input, size_t input_len);
void sol_notice_bytes_free(SolNoticeBytes bytes);
