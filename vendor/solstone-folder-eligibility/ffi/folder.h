// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#pragma once
#include <stdbool.h>

typedef struct { bool included, content; } FolderDelivery;
FolderDelivery solstone_folder_delivery(bool selected, bool other, bool within_limit, bool details_only);
