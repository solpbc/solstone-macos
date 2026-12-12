// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint32_t status, flags;
    uint64_t keep_bytes, blogger_bytes, gemini_bytes, archive_bytes;
} SolArchiveReport;

SolArchiveReport sol_inspect_archive(int32_t fd, uint64_t length,
    bool (* _Nullable cancelled)(void * _Nullable), void * _Nullable context);

size_t sol_structured_export_max_bytes(void);
// 0 = no match, 1 = transcript, 2 = unreadable (never offer as a document).
uint8_t sol_structured_export_layout(const char * _Nullable extension, size_t extension_len,
    const void * _Nullable bytes, size_t length);
