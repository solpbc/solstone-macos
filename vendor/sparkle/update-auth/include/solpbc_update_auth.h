// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#ifndef SOLPBC_UPDATE_AUTH_H
#define SOLPBC_UPDATE_AUTH_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    SOLPBC_AUTH_OK = 0,
    SOLPBC_AUTH_ERR_INVALID_ARG = 1,
    SOLPBC_AUTH_ERR_IO = 2,
    SOLPBC_AUTH_ERR_TOO_LARGE = 3,
    SOLPBC_AUTH_ERR_CBOR = 4,
    SOLPBC_AUTH_ERR_PIN = 5,
    SOLPBC_AUTH_ERR_TRANSITION = 6,
    SOLPBC_AUTH_ERR_POLICY_SIG = 7,
    SOLPBC_AUTH_ERR_POLICY_EXPIRED = 8,
    SOLPBC_AUTH_ERR_POLICY_FUTURE = 9,
    SOLPBC_AUTH_ERR_POLICY_ROLLBACK = 10,
    SOLPBC_AUTH_ERR_OFFER_SIG = 11,
    SOLPBC_AUTH_ERR_SIGNER_REVOKED = 12,
    SOLPBC_AUTH_ERR_SIGNER_UNKNOWN = 13,
    SOLPBC_AUTH_ERR_SIGNER_SCOPE = 14,
    SOLPBC_AUTH_ERR_OFFER_EXPIRED = 15,
    SOLPBC_AUTH_ERR_OFFER_FUTURE = 16,
    SOLPBC_AUTH_ERR_OFFER_SCOPE = 17,
    SOLPBC_AUTH_ERR_OFFER_SEQUENCE = 18,
    SOLPBC_AUTH_ERR_OFFER_CONFLICT = 19,
    SOLPBC_AUTH_ERR_OFFER_DOWNGRADE = 20,
    SOLPBC_AUTH_ERR_OFFER_MISMATCH = 21,
    SOLPBC_AUTH_ERR_FEED_LAG = 22,
    SOLPBC_AUTH_ERR_UNSUPPORTED_ARCH = 23,
    SOLPBC_AUTH_ERR_ED_MISSING = 24,
    SOLPBC_AUTH_ERR_ED_INVALID = 25,
    SOLPBC_AUTH_ERR_LENGTH_MISMATCH = 26,
    SOLPBC_AUTH_ERR_DIGEST_MISMATCH = 27,
    SOLPBC_AUTH_ERR_NOT_REGULAR = 28,
    SOLPBC_AUTH_ERR_STATE_CORRUPT = 29,
    SOLPBC_AUTH_ERR_STATE_CONFLICT = 30,
    SOLPBC_AUTH_ERR_PRIVILEGE = 31,
} solpbc_auth_status_t;

typedef enum {
    SOLPBC_AUTH_MODE_UPDATE_STRICTLY_NEWER = 0,
    SOLPBC_AUTH_MODE_DIRECT_ACQUIRE_GE = 1,
    SOLPBC_AUTH_MODE_UPTODATE_OR_RENEW = 2,
} solpbc_auth_mode_t;

// Maximum wire artifact byte lengths (solpbc-update-auth/1 profile).
#define SOLPBC_AUTH_MAX_BUNDLE_BYTES (1024u * 1024u)
#define SOLPBC_AUTH_MAX_OFFER_BYTES  (128u * 1024u)
#define SOLPBC_AUTH_MAX_DMG_BYTES    (1024ull * 1024ull * 1024ull)

int32_t solpbc_update_auth_active_root_kid_hex(
    char *out_buf,
    size_t out_cap
);

int32_t solpbc_update_auth_host_arch(
    char *out_buf,
    size_t out_cap,
    char *err_buf,
    size_t err_cap
);

int32_t solpbc_update_auth_product_for_bundle_id(
    const char *bundle_id,
    char *out_buf,
    size_t out_cap
);

int32_t solpbc_update_auth_resolve_user_state_dir(
    const char *user_name,
    int64_t expected_uid,
    char *out_buf,
    size_t out_cap,
    uint32_t *out_uid,
    uint32_t *out_gid,
    char *err_buf,
    size_t err_cap
);

int32_t solpbc_update_auth_seed_installed(
    const char *user_state_dir,
    const char *system_state_dir,
    uint32_t target_uid,
    uint32_t target_gid,
    const char *product,
    const char *installed_short_version,
    uint64_t installed_build,
    char *err_buf,
    size_t err_cap
);

int32_t solpbc_update_auth_commit_trust(
    const char *user_state_dir,
    const char *system_state_dir,
    uint32_t target_uid,
    uint32_t target_gid,
    const uint8_t *trust_bytes,
    size_t trust_len,
    uint64_t now_unix,
    char *err_buf,
    size_t err_cap
);

int32_t solpbc_update_auth_evaluate_offer(
    const char *user_state_dir,
    const char *system_state_dir,
    uint32_t target_uid,
    uint32_t target_gid,
    const char *product,
    const uint8_t *offer_bytes,
    size_t offer_len,
    const char *appcast_short_version,
    uint64_t appcast_build,
    const char *enclosure_rel_path,
    uint64_t expected_length,
    const char *installed_short_version,
    uint64_t installed_build,
    int32_t mode,
    bool persist_on_match,
    uint64_t now_unix,
    char *out_offer_sha256_hex,
    size_t out_offer_sha256_cap,
    char *err_buf,
    size_t err_cap
);

int32_t solpbc_update_auth_isolate_and_verify_dmg(
    const char *user_state_dir,
    const char *system_state_dir,
    uint32_t target_uid,
    uint32_t target_gid,
    const char *product,
    const uint8_t *trust_bytes,
    size_t trust_len,
    const uint8_t *offer_bytes,
    size_t offer_len,
    const char *src_dmg_path,
    const char *isolated_dmg_path,
    const char *ed_signature_b64,
    const char *ed_public_key_b64,
    const char *expected_short_version,
    uint64_t expected_build,
    const char *enclosure_rel_path,
    uint64_t expected_length,
    const char *installed_short_version,
    uint64_t installed_build,
    int32_t mode,
    bool persist_lane,
    uint64_t now_unix,
    int32_t *out_held_fd,
    char *out_target_sha256_hex,
    size_t out_target_sha256_cap,
    char *out_offer_sha256_hex,
    size_t out_offer_sha256_cap,
    char *err_buf,
    size_t err_cap
);

int32_t solpbc_update_auth_revalidate_staged(
    const char *user_state_dir,
    const char *system_state_dir,
    const char *product,
    const uint8_t *staged_offer_bytes,
    size_t staged_offer_len,
    const char *expected_short_version,
    uint64_t expected_build,
    const char *enclosure_rel_path,
    const char *expected_target_sha256_hex,
    uint64_t expected_length,
    uint64_t now_unix,
    char *err_buf,
    size_t err_cap
);

int32_t solpbc_update_auth_load_staged_artifacts(
    const char *user_state_dir,
    const char *system_state_dir,
    const char *product,
    const char *offer_sha256_hex,
    uint8_t **out_trust_bytes,
    size_t *out_trust_len,
    uint8_t **out_offer_bytes,
    size_t *out_offer_len,
    char *err_buf,
    size_t err_cap
);

int32_t solpbc_update_auth_bundle_tree_digest(
    const char *bundle_path,
    char *out_hex,
    size_t out_cap,
    char *err_buf,
    size_t err_cap
);

int32_t solpbc_update_auth_file_matches_fd(
    const char *path,
    int32_t fd,
    char *err_buf,
    size_t err_cap
);

void solpbc_update_auth_bytes_free(uint8_t *ptr, size_t len);

#ifdef __cplusplus
}
#endif

#endif // SOLPBC_UPDATE_AUTH_H
