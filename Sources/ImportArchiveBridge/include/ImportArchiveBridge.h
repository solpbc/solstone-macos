// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stddef.h>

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
