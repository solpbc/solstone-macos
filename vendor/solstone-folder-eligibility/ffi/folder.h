// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct { bool included, content; } FolderDelivery;
FolderDelivery solstone_folder_delivery(bool selected, bool other, bool within_limit, bool details_only);

/*
 * Length-prefixed UTF-8 binary input (all integers little-endian uint32, max 32 MiB):
 *   dir_name (str), child_dirs (str list), child_files (str list),
 *   sibling_dirs (str list), sibling_files (str list)
 * where str = (u32 len, utf8 bytes) and str list = (u32 count, count * str).
 * Returns: 0 = keep, 1 = silent cache, 2 = exclude package,
 *          3 = exclude empty package, 255 = error (invalid/oversized input or panic).
 */
uint8_t solstone_folder_classify_dir(const uint8_t *input, size_t input_len);

/*
 * Length-prefixed UTF-8 binary input (max 32 MiB):
 *   u32 count, followed by count * (u8 flags, u32 path_len, path_utf8)
 * where flags = 0 (regular file) or 1 (empty directory).
 *
 * On success returns true and writes a heap buffer released with
 * solstone_folder_free_bytes:
 *   u32 count, followed by count * (u8 kind, u32 path_len, path_utf8)
 * where kind = 1 (silent cache), 2 (exclude package), 3 (exclude empty package).
 * Returns false on invalid/oversized input or panic (leaving *out_ptr = NULL, *out_len = 0).
 */
bool solstone_folder_detect_packages(
    const uint8_t *input,
    size_t input_len,
    uint8_t **out_ptr,
    size_t *out_len
);

void solstone_folder_free_bytes(uint8_t *ptr, size_t len);
