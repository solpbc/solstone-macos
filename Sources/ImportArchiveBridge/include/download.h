// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc
#pragma once
#include <stdint.h>
#include <stddef.h>

// Borrowed fields. Status 0 plans the request. Negative results never authorize I/O.
int32_t sol_export_download(int64_t total, int64_t saved, int32_t seekable,
                            int32_t private_part, int32_t status,
                            const uint8_t * _Nonnull data, size_t len);
