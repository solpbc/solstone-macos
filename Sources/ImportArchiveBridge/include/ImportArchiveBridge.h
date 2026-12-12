// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint32_t status, flags;
    uint64_t keep_bytes, blogger_bytes, gemini_bytes, archive_bytes;
} SolArchiveReport;

SolArchiveReport sol_inspect_archive(int32_t fd, uint64_t length,
    bool (* _Nullable cancelled)(void * _Nullable), void * _Nullable context);
