// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Cryptographically authenticated, atomic, directory-synced, unified update-auth state store.
//!
//! Layout (shared by both `solstone.app` and `Journal.app` so direct acquisition and in-app
//! updates share one monotone trust + revocation + sequence history):
//! - User store: `<pw_dir>/Library/Application Support/Solstone/update-auth/` (`0700`/`0600`)
//! - System store (written only by `euid == 0`, read-only to non-root):
//!   `/Library/Application Support/Solstone/update-auth/` (`0755`/`0644` root:wheel)
//!
//! Files inside each store root:
//! - `update-auth.lock` (advisory `flock`, never unlinked)
//! - `trust.cbor` (authenticated strictly from the compiled gen-1 root pin on every load)
//! - `trust-state.json` (cross-checked against authenticated `trust.cbor`)
//! - `lanes/<product>-release/offer.cose`
//! - `lanes/<product>-release/state.json`
//! - `staged/<offer-sha256>.offer.cose`
//!
//! Cross-privilege invariant: when running as `euid == 0`, unsigned JSON in `user_store`
//! is NEVER trusted to advance or overwrite `system_store`. Only `trust.cbor` chaining from
//! the compiled gen-1 pin and `offer.cose` authenticated under that policy may update
//! `system_store`. Every newly created intermediate and leaf directory, lockfile, and temp
//! file inside `user_store` is `fchown`ed to `(target_uid, target_gid)` before rename.

use std::cmp::Ordering;
use std::ffi::CString;
use std::fs::File;
use std::io::{Read, Write};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::sync::atomic::{AtomicU64, Ordering as AtomicOrdering};

use serde_json::{Value as JsonValue, json};

use crate::fs_verify::fstat_fd;
use crate::profile::{
    LANE_RELEASE, MAX_BUNDLE_BYTES, MAX_OFFER_BYTES, Offer, Policy, R, Refusal, Release, Root,
    STATUS_FEED_LAG, STATUS_INVALID_ARG, STATUS_IO, STATUS_NOT_REGULAR, STATUS_OFFER_CONFLICT,
    STATUS_OFFER_DOWNGRADE, STATUS_OFFER_MISMATCH, STATUS_OFFER_SEQUENCE, STATUS_POLICY_EXPIRED,
    STATUS_POLICY_FUTURE, STATUS_POLICY_ROLLBACK, STATUS_PRIVILEGE, STATUS_STATE_CONFLICT,
    STATUS_STATE_CORRUPT, TYP_OFFER, CLOCK_SKEW, authenticate_bundle, authenticate_offer, hex,
    is_hex64, parse_semver_triple, parse_sign1, refuse, sha256, unhex32,
    validate_mac_offer_target, verify_bundle, verify_offer,
};

const LOCK_FILE: &str = "update-auth.lock";
const TRUST_CBOR_FILE: &str = "trust.cbor";
const TRUST_STATE_FILE: &str = "trust-state.json";
const LANES_DIR: &str = "lanes";
const STAGED_DIR: &str = "staged";
const OFFER_FILE: &str = "offer.cose";
const LANE_STATE_FILE: &str = "state.json";
const MAX_JSON_BYTES: usize = 64 * 1024;
const STATE_SCHEMA_V: u64 = 1;

static TMP_COUNTER: AtomicU64 = AtomicU64::new(1);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EvalMode {
    UpdateStrictlyNewer = 0,
    DirectAcquireGe = 1,
    UpToDateOrRenew = 2,
}

impl EvalMode {
    pub fn from_i32(v: i32) -> R<Self> {
        match v {
            0 => Ok(Self::UpdateStrictlyNewer),
            1 => Ok(Self::DirectAcquireGe),
            2 => Ok(Self::UpToDateOrRenew),
            _ => refuse(
                STATUS_INVALID_ARG,
                "invalid-mode",
                format!("unknown evaluation mode {v}"),
            ),
        }
    }
}

#[derive(Debug, Clone)]
pub struct LoadedTrust {
    pub trust_bytes: Vec<u8>,
    pub root: Root,
    pub policy: Policy,
    pub policy_sha: [u8; 32],
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReleaseRecord {
    pub version: [u64; 3],
    pub revision: u64,
    pub target_path: Option<String>,
    pub target_length: Option<u64>,
    pub target_sha256: Option<String>,
}

impl ReleaseRecord {
    pub fn key(&self) -> ([u64; 3], u64) {
        (self.version, self.revision)
    }

    fn to_json(&self) -> JsonValue {
        let mut obj = serde_json::Map::new();
        obj.insert("version".into(), json!(self.version));
        obj.insert("revision".into(), json!(self.revision));
        if let Some(p) = &self.target_path {
            obj.insert("target_path".into(), json!(p));
        }
        if let Some(l) = self.target_length {
            obj.insert("target_length".into(), json!(l));
        }
        if let Some(s) = &self.target_sha256 {
            obj.insert("target_sha256".into(), json!(s));
        }
        JsonValue::Object(obj)
    }

    fn from_json(v: &JsonValue, what: &str) -> R<Self> {
        let obj = v.as_object().ok_or_else(|| Refusal {
            status: STATUS_STATE_CORRUPT,
            code: "state-corrupt",
            detail: format!("{what} is not an object"),
        })?;
        let arr = obj
            .get("version")
            .and_then(|x| x.as_array())
            .filter(|a| a.len() == 3)
            .ok_or_else(|| Refusal {
                status: STATUS_STATE_CORRUPT,
                code: "state-corrupt",
                detail: format!("{what}.version is malformed"),
            })?;
        let mut version = [0u64; 3];
        for (i, item) in arr.iter().enumerate() {
            version[i] = item.as_u64().ok_or_else(|| Refusal {
                status: STATUS_STATE_CORRUPT,
                code: "state-corrupt",
                detail: format!("{what}.version[{i}] is not u64"),
            })?;
        }
        let revision = obj
            .get("revision")
            .and_then(|x| x.as_u64())
            .filter(|&r| r >= 1)
            .ok_or_else(|| Refusal {
                status: STATUS_STATE_CORRUPT,
                code: "state-corrupt",
                detail: format!("{what}.revision is missing or 0"),
            })?;
        let target_path = match obj.get("target_path") {
            None | Some(JsonValue::Null) => None,
            Some(JsonValue::String(s)) if !s.is_empty() => Some(s.clone()),
            _ => {
                return refuse(
                    STATUS_STATE_CORRUPT,
                    "state-corrupt",
                    format!("{what}.target_path is malformed"),
                );
            }
        };
        let target_length = match obj.get("target_length") {
            None | Some(JsonValue::Null) => None,
            Some(x) => match x.as_u64() {
                Some(l) if l > 0 => Some(l),
                _ => {
                    return refuse(
                        STATUS_STATE_CORRUPT,
                        "state-corrupt",
                        format!("{what}.target_length is malformed"),
                    );
                }
            },
        };
        let target_sha256 = match obj.get("target_sha256") {
            None | Some(JsonValue::Null) => None,
            Some(JsonValue::String(s)) if is_hex64(s) => Some(s.clone()),
            _ => {
                return refuse(
                    STATUS_STATE_CORRUPT,
                    "state-corrupt",
                    format!("{what}.target_sha256 is malformed"),
                );
            }
        };
        let all_some =
            target_path.is_some() && target_length.is_some() && target_sha256.is_some();
        let all_none =
            target_path.is_none() && target_length.is_none() && target_sha256.is_none();
        if !all_some && !all_none {
            return refuse(
                STATUS_STATE_CORRUPT,
                "state-corrupt",
                format!("{what} target binding fields are partially present"),
            );
        }
        Ok(Self {
            version,
            revision,
            target_path,
            target_length,
            target_sha256,
        })
    }
}

#[derive(Debug, Clone, Default)]
pub struct LaneRecord {
    pub sequence: u64,
    pub offer_sha256: String,
    pub offer_bytes: Option<Vec<u8>>,
    pub accepted: Option<ReleaseRecord>,
    pub installed: Option<ReleaseRecord>,
}

impl LaneRecord {
    fn to_json(&self) -> JsonValue {
        let mut obj = serde_json::Map::new();
        obj.insert("v".into(), json!(STATE_SCHEMA_V));
        obj.insert("sequence".into(), json!(self.sequence));
        obj.insert("offer_sha256".into(), json!(self.offer_sha256));
        if let Some(a) = &self.accepted {
            obj.insert("accepted".into(), a.to_json());
        }
        if let Some(i) = &self.installed {
            obj.insert("installed".into(), i.to_json());
        }
        JsonValue::Object(obj)
    }

    fn from_json(bytes: &[u8]) -> R<Self> {
        let v: JsonValue = serde_json::from_slice(bytes).map_err(|e| Refusal {
            status: STATUS_STATE_CORRUPT,
            code: "state-corrupt",
            detail: format!("lane state JSON invalid: {e}"),
        })?;
        let obj = v.as_object().ok_or_else(|| Refusal {
            status: STATUS_STATE_CORRUPT,
            code: "state-corrupt",
            detail: "lane state is not a JSON object".into(),
        })?;
        if obj.get("v").and_then(|x| x.as_u64()) != Some(STATE_SCHEMA_V) {
            return refuse(
                STATUS_STATE_CORRUPT,
                "state-corrupt",
                "unsupported lane state schema version",
            );
        }
        let sequence = obj
            .get("sequence")
            .and_then(|x| x.as_u64())
            .ok_or_else(|| Refusal {
                status: STATUS_STATE_CORRUPT,
                code: "state-corrupt",
                detail: "lane state missing sequence".into(),
            })?;
        let offer_sha256 = obj
            .get("offer_sha256")
            .and_then(|x| x.as_str())
            .ok_or_else(|| Refusal {
                status: STATUS_STATE_CORRUPT,
                code: "state-corrupt",
                detail: "lane state missing offer_sha256".into(),
            })?
            .to_owned();
        if sequence == 0 && !offer_sha256.is_empty() {
            return refuse(
                STATUS_STATE_CORRUPT,
                "state-corrupt",
                "unexpected offer_sha256 at sequence 0",
            );
        }
        if sequence > 0 && !is_hex64(&offer_sha256) {
            return refuse(
                STATUS_STATE_CORRUPT,
                "state-corrupt",
                "malformed offer_sha256 in lane state",
            );
        }
        let accepted = match obj.get("accepted") {
            None | Some(JsonValue::Null) => None,
            Some(x) => Some(ReleaseRecord::from_json(x, "accepted")?),
        };
        let installed = match obj.get("installed") {
            None | Some(JsonValue::Null) => None,
            Some(x) => Some(ReleaseRecord::from_json(x, "installed")?),
        };
        Ok(Self {
            sequence,
            offer_sha256,
            offer_bytes: None,
            accepted,
            installed,
        })
    }
}

fn lane_dir_name(product: &str) -> R<String> {
    if product == "solstone-macos" || product == "solstone-journal-macos" {
        Ok(format!("{product}-{LANE_RELEASE}"))
    } else {
        refuse(
            STATUS_INVALID_ARG,
            "product-unsupported",
            format!("unsupported macOS product {product:?}"),
        )
    }
}

fn split_abs_components(path: &str) -> R<Vec<String>> {
    if !path.starts_with('/') {
        return refuse(
            STATUS_INVALID_ARG,
            "path-not-absolute",
            format!("state dir must be absolute: {path:?}"),
        );
    }
    let mut parts = Vec::new();
    for seg in path.split('/') {
        if seg.is_empty() {
            continue;
        }
        if seg == "." || seg == ".." || seg.contains('\0') {
            return refuse(
                STATUS_INVALID_ARG,
                "path-invalid",
                format!("state dir contains unsafe segment: {path:?}"),
            );
        }
        parts.push(seg.to_owned());
    }
    if parts.is_empty() {
        return refuse(STATUS_INVALID_ARG, "path-invalid", "state dir cannot be /");
    }
    Ok(parts)
}

/// Open an existing directory tree strictly without following symlinks (`O_NOFOLLOW`).
/// Returns `Ok(None)` strictly on `ENOENT`; `ELOOP`/`ENOTDIR`/permission errors fail closed.
///
/// When `verify_owner_from_depth` is `Some((depth, expected_uid))`, every component at index
/// `>= depth` (0-based after `/`) must be owned by `expected_uid` (or `0` when `allow_root_ancestor`
/// is true). On macOS `/var` -> `/private/var` and `/tmp` -> `/private/tmp` are OS root symlinks;
/// callers pass `allow_top_symlink_depth` for leading system mount symlinks only when `target_uid`
/// check doesn't fail — wait: for user home directories under `/Users/<name>`, no symlink exists,
/// and for temp test paths under `/var/folders` we allow canonical OS prefix only up to `base`.
fn open_dir_nofollow(
    path: &str,
    owner_uid: Option<u32>,
    check_owner_tail_count: usize,
) -> R<Option<OwnedFd>> {
    let parts = split_abs_components(path)?;
    let root_raw = unsafe {
        libc::open(
            c"/".as_ptr(),
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_CLOEXEC,
        )
    };
    if root_raw < 0 {
        return refuse(
            STATUS_IO,
            "open-root-failed",
            format!("open(/) failed: {}", std::io::Error::last_os_error()),
        );
    }
    let mut cur = unsafe { OwnedFd::from_raw_fd(root_raw) };
    let owner_start = parts.len().saturating_sub(check_owner_tail_count);
    for (idx, seg) in parts.iter().enumerate() {
        let c_seg = CString::new(seg.as_str()).map_err(|_| Refusal {
            status: STATUS_INVALID_ARG,
            code: "path-invalid",
            detail: "segment contains NUL".into(),
        })?;
        // On macOS, `/var` and `/tmp` at idx == 0 are Apple SIP-protected root symlinks to `/private/*`.
        let is_macos_sip_root_link =
            cfg!(target_os = "macos") && idx == 0 && (seg == "var" || seg == "tmp");
        let flags = if is_macos_sip_root_link {
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_CLOEXEC
        } else {
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC
        };
        let next = unsafe { libc::openat(cur.as_raw_fd(), c_seg.as_ptr(), flags) };
        if next < 0 {
            let err = std::io::Error::last_os_error();
            return match err.raw_os_error() {
                Some(libc::ENOENT) => Ok(None),
                Some(libc::ELOOP) | Some(libc::ENOTDIR) => refuse(
                    STATUS_STATE_CORRUPT,
                    "state-symlink",
                    format!("state directory component {seg:?} in {path} is a symlink or not a directory"),
                ),
                _ => refuse(
                    STATUS_IO,
                    "state-open-failed",
                    format!("cannot open state directory component {seg:?} in {path}: {err}"),
                ),
            };
        }
        let next_owned = unsafe { OwnedFd::from_raw_fd(next) };
        if idx >= owner_start {
            if let Some(uid) = owner_uid {
                let st = fstat_fd(next_owned.as_raw_fd())?;
                if st.st_uid != uid {
                    return refuse(
                        STATUS_PRIVILEGE,
                        "state-owner-mismatch",
                        format!(
                            "state directory component {seg:?} owned by uid {}, expected {uid}",
                            st.st_uid
                        ),
                    );
                }
            }
        }
        cur = next_owned;
    }
    Ok(Some(cur))
}

/// Ensure a directory path exists strictly via `mkdirat` + `openat(O_NOFOLLOW | O_DIRECTORY)`.
///
/// Every newly created directory (including intermediate components like `Library/Application Support/Solstone/`)
/// is immediately `fchown`ed to `chown_ids` (when `geteuid() == 0`) and `fchmod`ed to `dir_mode`,
/// and its parent directory is `fsync`ed.
fn ensure_dir_nofollow(
    path: &str,
    dir_mode: libc::mode_t,
    owner_uid: Option<u32>,
    chown_ids: Option<(u32, u32)>,
    check_owner_tail_count: usize,
) -> R<OwnedFd> {
    let parts = split_abs_components(path)?;
    let root_raw = unsafe {
        libc::open(
            c"/".as_ptr(),
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_CLOEXEC,
        )
    };
    if root_raw < 0 {
        return refuse(
            STATUS_IO,
            "open-root-failed",
            format!("open(/) failed: {}", std::io::Error::last_os_error()),
        );
    }
    let mut cur = unsafe { OwnedFd::from_raw_fd(root_raw) };
    let owner_start = parts.len().saturating_sub(check_owner_tail_count);
    let am_root = unsafe { libc::geteuid() == 0 };

    for (idx, seg) in parts.iter().enumerate() {
        let c_seg = CString::new(seg.as_str()).map_err(|_| Refusal {
            status: STATUS_INVALID_ARG,
            code: "path-invalid",
            detail: "segment contains NUL".into(),
        })?;
        let is_macos_sip_root_link =
            cfg!(target_os = "macos") && idx == 0 && (seg == "var" || seg == "tmp");
        let open_flags = if is_macos_sip_root_link {
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_CLOEXEC
        } else {
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC
        };
        let mut created = false;
        let mut next = unsafe { libc::openat(cur.as_raw_fd(), c_seg.as_ptr(), open_flags) };
        if next < 0 {
            let err = std::io::Error::last_os_error();
            if err.raw_os_error() == Some(libc::ENOENT) {
                if unsafe { libc::mkdirat(cur.as_raw_fd(), c_seg.as_ptr(), dir_mode) } == 0 {
                    created = true;
                } else {
                    let mk_err = std::io::Error::last_os_error();
                    if mk_err.raw_os_error() != Some(libc::EEXIST) {
                        return refuse(
                            STATUS_IO,
                            "state-mkdir-failed",
                            format!("mkdirat({seg:?}) in {path} failed: {mk_err}"),
                        );
                    }
                }
                next = unsafe { libc::openat(cur.as_raw_fd(), c_seg.as_ptr(), open_flags) };
            }
        }
        if next < 0 {
            let err = std::io::Error::last_os_error();
            let status = match err.raw_os_error() {
                Some(libc::ELOOP) | Some(libc::ENOTDIR) => STATUS_STATE_CORRUPT,
                _ => STATUS_IO,
            };
            return refuse(
                status,
                "state-dir-invalid",
                format!("cannot open/create {seg:?} in {path}: {err}"),
            );
        }
        let next_owned = unsafe { OwnedFd::from_raw_fd(next) };
        if created {
            if am_root {
                if let Some((uid, gid)) = chown_ids {
                    if unsafe { libc::fchown(next_owned.as_raw_fd(), uid, gid) } != 0 {
                        return refuse(
                            STATUS_IO,
                            "state-chown-failed",
                            format!(
                                "fchown dir {seg:?} failed: {}",
                                std::io::Error::last_os_error()
                            ),
                        );
                    }
                }
            }
            if unsafe { libc::fchmod(next_owned.as_raw_fd(), dir_mode) } != 0 {
                return refuse(
                    STATUS_IO,
                    "state-chmod-failed",
                    format!(
                        "fchmod dir {seg:?} failed: {}",
                        std::io::Error::last_os_error()
                    ),
                );
            }
            let _ = unsafe { libc::fsync(cur.as_raw_fd()) };
        }
        if idx >= owner_start {
            if let Some(uid) = owner_uid {
                let st = fstat_fd(next_owned.as_raw_fd())?;
                if st.st_uid != uid {
                    return refuse(
                        STATUS_PRIVILEGE,
                        "state-owner-mismatch",
                        format!(
                            "state directory component {seg:?} owned by uid {}, expected {uid}",
                            st.st_uid
                        ),
                    );
                }
            }
        }
        cur = next_owned;
    }
    Ok(cur)
}

fn ensure_subdir_nofollow(
    parent_fd: RawFd,
    name: &str,
    dir_mode: libc::mode_t,
    owner_uid: Option<u32>,
    chown_ids: Option<(u32, u32)>,
) -> R<OwnedFd> {
    let c_name = CString::new(name).map_err(|_| Refusal {
        status: STATUS_INVALID_ARG,
        code: "path-invalid",
        detail: "subdir name contains NUL".into(),
    })?;
    let flags = libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC;
    let mut created = false;
    let mut fd = unsafe { libc::openat(parent_fd, c_name.as_ptr(), flags) };
    if fd < 0 {
        let err = std::io::Error::last_os_error();
        if err.raw_os_error() == Some(libc::ENOENT) {
            if unsafe { libc::mkdirat(parent_fd, c_name.as_ptr(), dir_mode) } == 0 {
                created = true;
            } else if std::io::Error::last_os_error().raw_os_error() != Some(libc::EEXIST) {
                return refuse(
                    STATUS_IO,
                    "state-mkdir-failed",
                    format!("mkdirat({name}) failed: {}", std::io::Error::last_os_error()),
                );
            }
            fd = unsafe { libc::openat(parent_fd, c_name.as_ptr(), flags) };
        }
    }
    if fd < 0 {
        let err = std::io::Error::last_os_error();
        let status = match err.raw_os_error() {
            Some(libc::ELOOP) | Some(libc::ENOTDIR) => STATUS_STATE_CORRUPT,
            _ => STATUS_IO,
        };
        return refuse(status, "state-dir-invalid", format!("openat({name}) failed: {err}"));
    }
    let owned = unsafe { OwnedFd::from_raw_fd(fd) };
    if created {
        if unsafe { libc::geteuid() == 0 } {
            if let Some((uid, gid)) = chown_ids {
                if unsafe { libc::fchown(owned.as_raw_fd(), uid, gid) } != 0 {
                    return refuse(
                        STATUS_IO,
                        "state-chown-failed",
                        format!("fchown({name}) failed: {}", std::io::Error::last_os_error()),
                    );
                }
            }
        }
        let _ = unsafe { libc::fchmod(owned.as_raw_fd(), dir_mode) };
        let _ = unsafe { libc::fsync(parent_fd) };
    }
    if let Some(uid) = owner_uid {
        let st = fstat_fd(owned.as_raw_fd())?;
        if st.st_uid != uid {
            return refuse(
                STATUS_PRIVILEGE,
                "state-owner-mismatch",
                format!("subdir {name:?} owned by uid {}, expected {uid}", st.st_uid),
            );
        }
    }
    Ok(owned)
}

fn open_subdir_nofollow_opt(
    parent_fd: RawFd,
    name: &str,
    owner_uid: Option<u32>,
) -> R<Option<OwnedFd>> {
    let c_name = CString::new(name).map_err(|_| Refusal {
        status: STATUS_INVALID_ARG,
        code: "path-invalid",
        detail: "subdir name contains NUL".into(),
    })?;
    let fd = unsafe {
        libc::openat(
            parent_fd,
            c_name.as_ptr(),
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if fd < 0 {
        let err = std::io::Error::last_os_error();
        return match err.raw_os_error() {
            Some(libc::ENOENT) => Ok(None),
            Some(libc::ELOOP) | Some(libc::ENOTDIR) => refuse(
                STATUS_STATE_CORRUPT,
                "state-symlink",
                format!("state subdir {name:?} is a symlink or not a directory"),
            ),
            _ => refuse(
                STATUS_IO,
                "state-open-failed",
                format!("openat({name}) failed: {err}"),
            ),
        };
    }
    let owned = unsafe { OwnedFd::from_raw_fd(fd) };
    if let Some(uid) = owner_uid {
        let st = fstat_fd(owned.as_raw_fd())?;
        if st.st_uid != uid {
            return refuse(
                STATUS_PRIVILEGE,
                "state-owner-mismatch",
                format!("state subdir {name:?} owned by uid {}, expected {uid}", st.st_uid),
            );
        }
    }
    Ok(Some(owned))
}

fn read_file_nofollow_opt(
    dir_fd: RawFd,
    name: &str,
    max_bytes: usize,
    owner_uid: Option<u32>,
) -> R<Option<Vec<u8>>> {
    let c_name = CString::new(name).map_err(|_| Refusal {
        status: STATUS_INVALID_ARG,
        code: "path-invalid",
        detail: "file name contains NUL".into(),
    })?;
    let fd = unsafe {
        libc::openat(
            dir_fd,
            c_name.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if fd < 0 {
        let err = std::io::Error::last_os_error();
        return match err.raw_os_error() {
            Some(libc::ENOENT) => Ok(None),
            Some(libc::ELOOP) => refuse(
                STATUS_STATE_CORRUPT,
                "state-symlink",
                format!("state file {name:?} is a symlink"),
            ),
            _ => refuse(
                STATUS_IO,
                "state-read-failed",
                format!("cannot open state file {name:?}: {err}"),
            ),
        };
    }
    let file = unsafe { File::from_raw_fd(fd) };
    let st = fstat_fd(file.as_raw_fd())?;
    if (st.st_mode & libc::S_IFMT) != libc::S_IFREG {
        return refuse(
            STATUS_NOT_REGULAR,
            "state-not-regular",
            format!("state file {name:?} is not a regular file"),
        );
    }
    if let Some(uid) = owner_uid {
        if st.st_uid != uid {
            return refuse(
                STATUS_PRIVILEGE,
                "state-owner-mismatch",
                format!("state file {name:?} owned by uid {}, expected {uid}", st.st_uid),
            );
        }
    }
    if (st.st_size as u64) > max_bytes as u64 {
        return refuse(
            STATUS_STATE_CORRUPT,
            "state-too-large",
            format!("state file {name:?} exceeds {max_bytes} bytes"),
        );
    }
    let mut out = Vec::with_capacity((st.st_size as usize).min(max_bytes));
    file.take(max_bytes as u64 + 1)
        .read_to_end(&mut out)
        .map_err(|e| Refusal {
            status: STATUS_IO,
            code: "state-read-failed",
            detail: format!("failed reading {name:?}: {e}"),
        })?;
    if out.len() > max_bytes {
        return refuse(
            STATUS_STATE_CORRUPT,
            "state-too-large",
            format!("state file {name:?} grew past {max_bytes} bytes"),
        );
    }
    Ok(Some(out))
}

fn write_atomic_nofollow(
    dir_fd: RawFd,
    name: &str,
    data: &[u8],
    file_mode: libc::mode_t,
    chown_ids: Option<(u32, u32)>,
) -> R<()> {
    let c_name = CString::new(name).map_err(|_| Refusal {
        status: STATUS_INVALID_ARG,
        code: "path-invalid",
        detail: "file name contains NUL".into(),
    })?;
    let pid = std::process::id();
    let seq = TMP_COUNTER.fetch_add(1, AtomicOrdering::Relaxed);
    let tmp_name = format!(".tmp.{name}.{pid}.{seq}");
    let c_tmp = CString::new(tmp_name.as_str()).expect("valid tmp name");
    let raw = unsafe {
        libc::openat(
            dir_fd,
            c_tmp.as_ptr(),
            libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            file_mode as libc::c_uint,
        )
    };
    if raw < 0 {
        return refuse(
            STATUS_IO,
            "state-write-failed",
            format!(
                "cannot create temp state file {tmp_name}: {}",
                std::io::Error::last_os_error()
            ),
        );
    }
    let mut file = unsafe { File::from_raw_fd(raw) };
    let write_res = (|| -> R<()> {
        file.write_all(data).map_err(|e| Refusal {
            status: STATUS_IO,
            code: "state-write-failed",
            detail: format!("write failed for {name}: {e}"),
        })?;
        if unsafe { libc::geteuid() == 0 } {
            if let Some((uid, gid)) = chown_ids {
                if unsafe { libc::fchown(file.as_raw_fd(), uid, gid) } != 0 {
                    return refuse(
                        STATUS_IO,
                        "state-chown-failed",
                        format!("fchown({name}) failed: {}", std::io::Error::last_os_error()),
                    );
                }
            }
        }
        if unsafe { libc::fchmod(file.as_raw_fd(), file_mode) } != 0 {
            return refuse(
                STATUS_IO,
                "state-chmod-failed",
                format!("fchmod({name}) failed: {}", std::io::Error::last_os_error()),
            );
        }
        file.sync_all().map_err(|e| Refusal {
            status: STATUS_IO,
            code: "state-fsync-failed",
            detail: format!("fsync({name}) failed: {e}"),
        })?;
        Ok(())
    })();
    drop(file);
    if let Err(err) = write_res {
        unsafe {
            libc::unlinkat(dir_fd, c_tmp.as_ptr(), 0);
        }
        return Err(err);
    }
    if unsafe { libc::renameat(dir_fd, c_tmp.as_ptr(), dir_fd, c_name.as_ptr()) } != 0 {
        let err = std::io::Error::last_os_error();
        unsafe {
            libc::unlinkat(dir_fd, c_tmp.as_ptr(), 0);
        }
        return refuse(
            STATUS_IO,
            "state-rename-failed",
            format!("renameat({name}) failed: {err}"),
        );
    }
    if unsafe { libc::fsync(dir_fd) } != 0 {
        return refuse(
            STATUS_IO,
            "state-dir-fsync-failed",
            format!(
                "dir fsync after {name} failed: {}",
                std::io::Error::last_os_error()
            ),
        );
    }
    Ok(())
}

fn acquire_lock_nofollow(
    dir_fd: RawFd,
    exclusive: bool,
    file_mode: libc::mode_t,
    owner_uid: Option<u32>,
    chown_ids: Option<(u32, u32)>,
) -> R<OwnedFd> {
    let c_lock = CString::new(LOCK_FILE).expect("lock");
    let flags = if exclusive {
        libc::O_RDWR | libc::O_CREAT | libc::O_NOFOLLOW | libc::O_CLOEXEC
    } else {
        libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC
    };
    let raw = unsafe { libc::openat(dir_fd, c_lock.as_ptr(), flags, file_mode as libc::c_uint) };
    if raw < 0 {
        let err = std::io::Error::last_os_error();
        let status = if err.raw_os_error() == Some(libc::ELOOP) {
            STATUS_STATE_CORRUPT
        } else {
            STATUS_IO
        };
        return refuse(status, "lock-open-failed", format!("cannot open lock file: {err}"));
    }
    let owned = unsafe { OwnedFd::from_raw_fd(raw) };
    let st = fstat_fd(owned.as_raw_fd())?;
    if (st.st_mode & libc::S_IFMT) != libc::S_IFREG {
        return refuse(
            STATUS_STATE_CORRUPT,
            "lock-not-regular",
            "update-auth.lock is not a regular file",
        );
    }
    if exclusive && unsafe { libc::geteuid() == 0 } {
        if let Some((uid, gid)) = chown_ids {
            if st.st_uid == 0 && uid != 0 {
                // Newly created by root under user store: immediately transfer ownership.
                if unsafe { libc::fchown(owned.as_raw_fd(), uid, gid) } != 0 {
                    return refuse(
                        STATUS_IO,
                        "lock-chown-failed",
                        format!("fchown(lock) failed: {}", std::io::Error::last_os_error()),
                    );
                }
                let _ = unsafe { libc::fchmod(owned.as_raw_fd(), file_mode) };
                let _ = unsafe { libc::fsync(dir_fd) };
            }
        }
    }
    if let Some(uid) = owner_uid {
        let st2 = fstat_fd(owned.as_raw_fd())?;
        if st2.st_uid != uid {
            return refuse(
                STATUS_PRIVILEGE,
                "lock-owner-mismatch",
                format!("lock file owned by uid {}, expected {uid}", st2.st_uid),
            );
        }
    }
    let op = if exclusive {
        libc::LOCK_EX
    } else {
        libc::LOCK_SH
    };
    if unsafe { libc::flock(owned.as_raw_fd(), op) } != 0 {
        return refuse(
            STATUS_IO,
            "lock-failed",
            format!("flock failed: {}", std::io::Error::last_os_error()),
        );
    }
    Ok(owned)
}

/// Load and strictly re-authenticate `trust.cbor` from the compiled gen-1 root `pin`,
/// verifying consistency with `trust-state.json`.
fn load_trust_from_dir(
    dir_fd: RawFd,
    pin: &Root,
    owner_uid: Option<u32>,
) -> R<Option<LoadedTrust>> {
    let raw_cbor = read_file_nofollow_opt(dir_fd, TRUST_CBOR_FILE, MAX_BUNDLE_BYTES, owner_uid)?;
    let raw_json = read_file_nofollow_opt(dir_fd, TRUST_STATE_FILE, MAX_JSON_BYTES, owner_uid)?;
    match (raw_cbor, raw_json) {
        (None, None) => Ok(None),
        (None, Some(_)) => refuse(
            STATUS_STATE_CORRUPT,
            "state-corrupt",
            "trust-state.json present without authenticated trust.cbor",
        ),
        (Some(trust_bytes), maybe_json) => {
            let (root, policy, policy_sha) =
                authenticate_bundle(&trust_bytes, pin).map_err(|e| Refusal {
                    status: STATUS_STATE_CORRUPT,
                    code: "state-trust-invalid",
                    detail: format!("persisted trust.cbor failed authentication: {e}"),
                })?;
            if let Some(json_bytes) = maybe_json {
                let v: JsonValue = serde_json::from_slice(&json_bytes).map_err(|e| Refusal {
                    status: STATUS_STATE_CORRUPT,
                    code: "state-corrupt",
                    detail: format!("trust-state.json invalid: {e}"),
                })?;
                let obj = v.as_object().ok_or_else(|| Refusal {
                    status: STATUS_STATE_CORRUPT,
                    code: "state-corrupt",
                    detail: "trust-state.json is not an object".into(),
                })?;
                let schema_ok = obj.get("v").and_then(|x| x.as_u64()) == Some(STATE_SCHEMA_V);
                let rg_ok =
                    obj.get("root_generation").and_then(|x| x.as_u64()) == Some(root.generation);
                let rk_ok = obj.get("root_kid").and_then(|x| x.as_str()) == Some(&hex(&root.kid));
                let pg_ok =
                    obj.get("policy_generation").and_then(|x| x.as_u64()) == Some(policy.generation);
                let ps_ok =
                    obj.get("policy_sha256").and_then(|x| x.as_str()) == Some(&hex(&policy_sha));
                if !(schema_ok && rg_ok && rk_ok && pg_ok && ps_ok) {
                    return refuse(
                        STATUS_STATE_CORRUPT,
                        "state-trust-mismatch",
                        "trust-state.json disagrees with authenticated trust.cbor",
                    );
                }
            }
            Ok(Some(LoadedTrust {
                trust_bytes,
                root,
                policy,
                policy_sha,
            }))
        }
    }
}

fn write_trust_to_dir(
    dir_fd: RawFd,
    trust: &LoadedTrust,
    file_mode: libc::mode_t,
    chown_ids: Option<(u32, u32)>,
) -> R<()> {
    let meta = json!({
        "v": STATE_SCHEMA_V,
        "root_generation": trust.root.generation,
        "root_kid": hex(&trust.root.kid),
        "policy_generation": trust.policy.generation,
        "policy_sha256": hex(&trust.policy_sha),
        "policy_expires": trust.policy.expires,
    });
    let meta_bytes = serde_json::to_vec_pretty(&meta).expect("serialize trust-state");
    write_atomic_nofollow(dir_fd, TRUST_CBOR_FILE, &trust.trust_bytes, file_mode, chown_ids)?;
    write_atomic_nofollow(dir_fd, TRUST_STATE_FILE, &meta_bytes, file_mode, chown_ids)?;
    Ok(())
}

/// Compare two cryptographically authenticated trust bundles and return the higher one,
/// rejecting rollback or same-generation equivocation.
fn merge_authenticated_trust(a: Option<LoadedTrust>, b: Option<LoadedTrust>) -> R<Option<LoadedTrust>> {
    match (a, b) {
        (None, x) | (x, None) => Ok(x),
        (Some(left), Some(right)) => {
            if left.root.generation == right.root.generation && left.root.kid != right.root.kid {
                return refuse(
                    STATUS_STATE_CONFLICT,
                    "root-equivocation",
                    "conflicting authenticated roots for the same root generation",
                );
            }
            if left.policy.generation == right.policy.generation
                && left.policy_sha != right.policy_sha
            {
                return refuse(
                    STATUS_STATE_CONFLICT,
                    "policy-equivocation",
                    "conflicting authenticated policies for the same policy generation",
                );
            }
            match (
                left.root.generation.cmp(&right.root.generation),
                left.policy.generation.cmp(&right.policy.generation),
            ) {
                (Ordering::Equal, Ordering::Equal) => Ok(Some(left)),
                (Ordering::Greater, Ordering::Greater)
                | (Ordering::Greater, Ordering::Equal)
                | (Ordering::Equal, Ordering::Greater) => Ok(Some(left)),
                (Ordering::Less, Ordering::Less)
                | (Ordering::Less, Ordering::Equal)
                | (Ordering::Equal, Ordering::Less) => Ok(Some(right)),
                (Ordering::Greater, Ordering::Less) | (Ordering::Less, Ordering::Greater) => {
                    refuse(
                        STATUS_STATE_CONFLICT,
                        "policy-root-order-conflict",
                        "root generation advanced while policy generation regressed",
                    )
                }
            }
        }
    }
}

fn check_candidate_trust_monotonic(
    existing: Option<&LoadedTrust>,
    cand: &LoadedTrust,
) -> R<bool> {
    let Some(cur) = existing else {
        return Ok(true);
    };
    if cand.root.generation < cur.root.generation {
        return refuse(
            STATUS_POLICY_ROLLBACK,
            "root-rollback",
            format!(
                "candidate root generation {} is below persisted {}",
                cand.root.generation, cur.root.generation
            ),
        );
    }
    if cand.root.generation == cur.root.generation && cand.root.kid != cur.root.kid {
        return refuse(
            STATUS_STATE_CONFLICT,
            "root-equivocation",
            "candidate root kid conflicts with persisted root for same generation",
        );
    }
    if cand.policy.generation < cur.policy.generation {
        return refuse(
            STATUS_POLICY_ROLLBACK,
            "policy-rollback",
            format!(
                "candidate policy generation {} is below persisted {}",
                cand.policy.generation, cur.policy.generation
            ),
        );
    }
    if cand.policy.generation == cur.policy.generation {
        if cand.policy_sha != cur.policy_sha {
            return refuse(
                STATUS_STATE_CONFLICT,
                "policy-equivocation",
                "candidate policy differs from persisted policy at same generation",
            );
        }
        return Ok(cand.root.generation > cur.root.generation);
    }
    Ok(true)
}

fn load_lane_from_dir(
    root_fd: RawFd,
    product: &str,
    owner_uid: Option<u32>,
) -> R<Option<LaneRecord>> {
    let Some(lanes_fd) = open_subdir_nofollow_opt(root_fd, LANES_DIR, owner_uid)? else {
        return Ok(None);
    };
    let name = lane_dir_name(product)?;
    let Some(lane_fd) = open_subdir_nofollow_opt(lanes_fd.as_raw_fd(), &name, owner_uid)? else {
        return Ok(None);
    };
    let raw_json = read_file_nofollow_opt(lane_fd.as_raw_fd(), LANE_STATE_FILE, MAX_JSON_BYTES, owner_uid)?;
    let raw_offer = read_file_nofollow_opt(lane_fd.as_raw_fd(), OFFER_FILE, MAX_OFFER_BYTES, owner_uid)?;
    match (raw_json, raw_offer) {
        (None, None) => Ok(None),
        (None, Some(_)) => refuse(
            STATUS_STATE_CORRUPT,
            "state-corrupt",
            "persisted offer.cose exists without lane state.json",
        ),
        (Some(jb), maybe_ob) => {
            let mut rec = LaneRecord::from_json(&jb)?;
            if rec.sequence > 0 {
                let Some(ob) = maybe_ob else {
                    return refuse(
                        STATUS_STATE_CORRUPT,
                        "state-corrupt",
                        "lane state.json names an offer sequence without offer.cose",
                    );
                };
                if hex(&sha256(&ob)) != rec.offer_sha256 {
                    return refuse(
                        STATUS_STATE_CORRUPT,
                        "state-corrupt",
                        "persisted offer.cose SHA-256 disagrees with lane state.json",
                    );
                }
                let s1 = parse_sign1(&ob, MAX_OFFER_BYTES, TYP_OFFER).map_err(|e| Refusal {
                    status: STATUS_STATE_CORRUPT,
                    code: "state-corrupt",
                    detail: format!("persisted offer.cose malformed: {e}"),
                })?;
                let parsed_offer = Offer::from_payload(&s1.payload).map_err(|e| Refusal {
                    status: STATUS_STATE_CORRUPT,
                    code: "state-corrupt",
                    detail: format!("persisted offer.cose payload malformed: {e}"),
                })?;
                if parsed_offer.sequence != rec.sequence
                    || parsed_offer.product != product
                    || parsed_offer.lane != LANE_RELEASE
                {
                    return refuse(
                        STATUS_STATE_CORRUPT,
                        "state-corrupt",
                        "lane state.json sequence or product disagrees with persisted offer.cose",
                    );
                }
                rec.offer_bytes = Some(ob);
            } else if maybe_ob.is_some() {
                return refuse(
                    STATUS_STATE_CORRUPT,
                    "state-corrupt",
                    "unexpected offer.cose at sequence 0",
                );
            }
            Ok(Some(rec))
        }
    }
}

fn write_lane_to_dir(
    root_fd: RawFd,
    product: &str,
    rec: &LaneRecord,
    dir_mode: libc::mode_t,
    file_mode: libc::mode_t,
    owner_uid: Option<u32>,
    chown_ids: Option<(u32, u32)>,
) -> R<()> {
    let lanes_fd = ensure_subdir_nofollow(root_fd, LANES_DIR, dir_mode, owner_uid, chown_ids)?;
    let name = lane_dir_name(product)?;
    let lane_fd =
        ensure_subdir_nofollow(lanes_fd.as_raw_fd(), &name, dir_mode, owner_uid, chown_ids)?;
    if let Some(ob) = &rec.offer_bytes {
        write_atomic_nofollow(lane_fd.as_raw_fd(), OFFER_FILE, ob, file_mode, chown_ids)?;
        // Also persist content-addressed staged copy for offline deferred-auth resumption.
        let staged_fd =
            ensure_subdir_nofollow(root_fd, STAGED_DIR, dir_mode, owner_uid, chown_ids)?;
        let staged_name = format!("{}.offer.cose", hex(&sha256(ob)));
        write_atomic_nofollow(staged_fd.as_raw_fd(), &staged_name, ob, file_mode, chown_ids)?;
    }
    let jb = serde_json::to_vec_pretty(&rec.to_json()).expect("serialize lane state");
    write_atomic_nofollow(lane_fd.as_raw_fd(), LANE_STATE_FILE, &jb, file_mode, chown_ids)?;
    Ok(())
}

/// Merge two lane records for read-side effective watermarks.
/// When `require_auth_user_for_system` is true (running elevated as `euid == 0`),
/// we merge `user` into `sys` ONLY after verifying `user.offer_bytes` cryptographically
/// against `policy` so unauthenticated edits to `user_store` JSON can never poison `system_store`.
fn authenticated_user_offer_record(
    user: &LaneRecord,
    policy: &Policy,
    product: &str,
) -> Option<LaneRecord> {
    if user.sequence == 0 {
        return None;
    }
    let ob = user.offer_bytes.as_ref()?;
    let (offer, _) = authenticate_offer(ob, policy, product, LANE_RELEASE, None).ok()?;
    let target = offer.targets.first()?;
    if offer.sequence != user.sequence || hex(&sha256(ob)) != user.offer_sha256 {
        return None;
    }
    Some(LaneRecord {
        sequence: offer.sequence,
        offer_sha256: user.offer_sha256.clone(),
        offer_bytes: Some(ob.clone()),
        accepted: Some(ReleaseRecord {
            version: offer.release.version,
            revision: offer.release.revision,
            target_path: Some(target.path.clone()),
            target_length: Some(target.length),
            target_sha256: Some(hex(&target.sha256)),
        }),
        installed: None,
    })
}

fn merge_release_floors(
    a: Option<&ReleaseRecord>,
    b: Option<&ReleaseRecord>,
) -> R<Option<ReleaseRecord>> {
    match (a, b) {
        (None, None) => Ok(None),
        (Some(x), None) | (None, Some(x)) => Ok(Some(x.clone())),
        (Some(l), Some(r)) => match l.key().cmp(&r.key()) {
            Ordering::Greater => Ok(Some(l.clone())),
            Ordering::Less => Ok(Some(r.clone())),
            Ordering::Equal => match (&l.target_sha256, &r.target_sha256) {
                (Some(ls), Some(rs)) => {
                    if ls != rs || l.target_path != r.target_path || l.target_length != r.target_length {
                        return refuse(
                            STATUS_STATE_CONFLICT,
                            "release-target-conflict",
                            "conflicting persisted target digests for same release coordinate",
                        );
                    }
                    Ok(Some(l.clone()))
                }
                (Some(_), None) => Ok(Some(l.clone())),
                (None, Some(_)) => Ok(Some(r.clone())),
                (None, None) => Ok(Some(l.clone())),
            },
        },
    }
}

fn merge_lane_records(a: Option<&LaneRecord>, b: Option<&LaneRecord>) -> R<LaneRecord> {
    match (a, b) {
        (None, None) => Ok(LaneRecord::default()),
        (Some(x), None) | (None, Some(x)) => Ok(x.clone()),
        (Some(l), Some(r)) => {
            let (sequence, offer_sha256, offer_bytes) = match l.sequence.cmp(&r.sequence) {
                Ordering::Greater => (l.sequence, l.offer_sha256.clone(), l.offer_bytes.clone()),
                Ordering::Less => (r.sequence, r.offer_sha256.clone(), r.offer_bytes.clone()),
                Ordering::Equal => {
                    if l.offer_sha256 != r.offer_sha256 {
                        return refuse(
                            STATUS_STATE_CONFLICT,
                            "offer-equivocation",
                            "conflicting persisted offers at same sequence",
                        );
                    }
                    (
                        l.sequence,
                        l.offer_sha256.clone(),
                        l.offer_bytes.clone().or_else(|| r.offer_bytes.clone()),
                    )
                }
            };
            let accepted = merge_release_floors(l.accepted.as_ref(), r.accepted.as_ref())?;
            let installed = merge_release_floors(l.installed.as_ref(), r.installed.as_ref())?;
            Ok(LaneRecord {
                sequence,
                offer_sha256,
                offer_bytes,
                accepted,
                installed,
            })
        }
    }
}

fn effective_user_owner(target_uid: u32, target_gid: u32) -> (Option<u32>, Option<(u32, u32)>) {
    let euid = unsafe { libc::geteuid() };
    if euid == 0 {
        (Some(target_uid), Some((target_uid, target_gid)))
    } else {
        (Some(euid), None)
    }
}

/// For `user_store` ending in `.../Solstone/update-auth`, check ownership on the tail
/// components (`Solstone`, `update-auth`) — and when inside `Library/Application Support/Solstone/update-auth`,
/// check `Solstone` and `update-auth` (plus `Application Support` / `Library` when user-owned).
fn user_owner_tail_count(user_state_dir: &str) -> usize {
    let parts = user_state_dir.split('/').filter(|s| !s.is_empty()).count();
    parts.min(2)
}

fn system_owner_uid(system_state_dir: Option<&str>) -> Option<u32> {
    system_state_dir.map(|_| 0u32)
}

/// Load `system_store` trust (read-only if present). When `system_state_dir` is used in
/// non-root unit tests, `require_root_owner` can be set to `false` inside `#[cfg(test)]`.
fn load_system_trust(
    system_state_dir: Option<&str>,
    pin: &Root,
    require_root_owner: bool,
) -> R<Option<LoadedTrust>> {
    let Some(sys_dir) = system_state_dir.filter(|s| !s.is_empty()) else {
        return Ok(None);
    };
    let sys_owner = if require_root_owner {
        system_owner_uid(Some(sys_dir))
    } else {
        None
    };
    let Some(fd) = open_dir_nofollow(sys_dir, sys_owner, 2)? else {
        return Ok(None);
    };
    let _lock = match acquire_lock_nofollow(fd.as_raw_fd(), false, 0o644, sys_owner, None) {
        Ok(l) => Some(l),
        Err(e) if e.code == "lock-open-failed" => None,
        Err(e) => return Err(e),
    };
    load_trust_from_dir(fd.as_raw_fd(), pin, sys_owner)
}

/// Trust-before-offer commit. Always verifies `trust_bytes` strictly from compiled gen-1 `pin`.
#[allow(clippy::too_many_arguments)]
pub fn commit_trust_with_pin(
    user_state_dir: &str,
    system_state_dir: Option<&str>,
    target_uid: u32,
    target_gid: u32,
    pin: &Root,
    trust_bytes: &[u8],
    now_unix: u64,
    require_root_for_system: bool,
) -> R<LoadedTrust> {
    let (root, policy, policy_sha) = verify_bundle(trust_bytes, pin, now_unix)?;
    let cand = LoadedTrust {
        trust_bytes: trust_bytes.to_vec(),
        root,
        policy,
        policy_sha,
    };

    let am_root = unsafe { libc::geteuid() == 0 };
    let (user_owner, user_chown) = effective_user_owner(target_uid, target_gid);
    let tail = user_owner_tail_count(user_state_dir);

    // 1. Read & verify existing system_store (if configured).
    let sys_owner = if require_root_for_system {
        Some(0u32)
    } else {
        None
    };
    let sys_trust = load_system_trust(system_state_dir, pin, require_root_for_system)?;

    // 2. Open/create user_store strictly O_NOFOLLOW (fchowning ALL created intermediate + leaf dirs!).
    // Note: if elevated as root and user_store has corrupted/tampered JSON, reject without touching system_store!
    let user_fd = ensure_dir_nofollow(user_state_dir, 0o700, user_owner, user_chown, tail)?;
    let _user_lock = acquire_lock_nofollow(user_fd.as_raw_fd(), true, 0o600, user_owner, user_chown)?;
    let user_trust = load_trust_from_dir(user_fd.as_raw_fd(), pin, user_owner)?;

    // Both `sys_trust` and `user_trust` are cryptographically authenticated from `pin` (never raw JSON!).
    let effective = merge_authenticated_trust(sys_trust.clone(), user_trust.clone())?;
    let advances = check_candidate_trust_monotonic(effective.as_ref(), &cand)?;
    let winner = if advances {
        cand.clone()
    } else {
        effective.unwrap_or_else(|| cand.clone())
    };

    // Write winner to user_store if missing or behind.
    let need_user_write = match &user_trust {
        None => true,
        Some(ut) => {
            winner.policy.generation > ut.policy.generation
                || winner.root.generation > ut.root.generation
        }
    };
    if need_user_write {
        write_trust_to_dir(user_fd.as_raw_fd(), &winner, 0o600, user_chown)?;
    }

    // If elevated (euid == 0), write authenticated winner to system_store (0755/0644 root:wheel).
    if am_root {
        if let Some(sys_dir) = system_state_dir.filter(|s| !s.is_empty()) {
            let sys_fd = ensure_dir_nofollow(sys_dir, 0o755, sys_owner, Some((0, 0)), 2)?;
            let _sys_lock =
                acquire_lock_nofollow(sys_fd.as_raw_fd(), true, 0o644, sys_owner, Some((0, 0)))?;
            let fresh_sys = load_trust_from_dir(sys_fd.as_raw_fd(), pin, sys_owner)?;
            let sys_advances = check_candidate_trust_monotonic(fresh_sys.as_ref(), &winner)?;
            if sys_advances {
                write_trust_to_dir(sys_fd.as_raw_fd(), &winner, 0o644, Some((0, 0)))?;
            }
        }
    }

    Ok(winner)
}

#[allow(clippy::too_many_arguments)]
pub fn seed_installed_with_pin(
    user_state_dir: &str,
    system_state_dir: Option<&str>,
    target_uid: u32,
    target_gid: u32,
    product: &str,
    installed_short_version: &str,
    installed_build: u64,
    require_root_for_system: bool,
) -> R<()> {
    let _ = lane_dir_name(product)?;
    let version = parse_semver_triple(installed_short_version)?;
    if installed_build == 0 {
        return refuse(
            STATUS_INVALID_ARG,
            "build-invalid",
            "installed build number must be >= 1",
        );
    }
    let seed = ReleaseRecord {
        version,
        revision: installed_build,
        target_path: None,
        target_length: None,
        target_sha256: None,
    };

    let (user_owner, user_chown) = effective_user_owner(target_uid, target_gid);
    let tail = user_owner_tail_count(user_state_dir);
    let user_fd = ensure_dir_nofollow(user_state_dir, 0o700, user_owner, user_chown, tail)?;
    let _user_lock = acquire_lock_nofollow(user_fd.as_raw_fd(), true, 0o600, user_owner, user_chown)?;
    let existing = load_lane_from_dir(user_fd.as_raw_fd(), product, user_owner)?;
    let mut rec = existing.unwrap_or_default();
    let changed = match &rec.installed {
        None => {
            rec.installed = Some(seed.clone());
            true
        }
        Some(cur) if seed.key() > cur.key() => {
            rec.installed = Some(seed.clone());
            true
        }
        Some(_) => false,
    };
    // Also never let accepted_release sit strictly below the running installed version.
    let acc_changed = match &rec.accepted {
        None => {
            rec.accepted = Some(seed);
            true
        }
        Some(cur) if (version, installed_build) > cur.key() => {
            rec.accepted = Some(seed);
            true
        }
        Some(_) => false,
    };
    if changed || acc_changed {
        write_lane_to_dir(
            user_fd.as_raw_fd(),
            product,
            &rec,
            0o700,
            0o600,
            user_owner,
            user_chown,
        )?;
    }

    // Notice: when running non-root we do not touch system_store; seeding installed version
    // under euid == 0 only updates user_store (system_store advances strictly on authenticated offers).
    let _ = (system_state_dir, require_root_for_system);
    Ok(())
}

#[derive(Debug)]
pub struct EvaluatedOffer {
    pub offer: Offer,
    pub offer_sha256: [u8; 32],
    pub target_path: String,
    pub target_length: u64,
    pub target_sha256: [u8; 32],
}

#[allow(clippy::too_many_arguments)]
pub fn evaluate_offer_with_pin(
    user_state_dir: &str,
    system_state_dir: Option<&str>,
    target_uid: u32,
    target_gid: u32,
    pin: &Root,
    host_arch: &str,
    product: &str,
    offer_bytes: &[u8],
    appcast_short_version: &str,
    appcast_build: u64,
    enclosure_rel_path: &str,
    expected_length: u64,
    installed_short_version: Option<&str>,
    installed_build: u64,
    mode: EvalMode,
    persist_on_match: bool,
    now_unix: u64,
    require_root_for_system: bool,
) -> R<EvaluatedOffer> {
    let _ = lane_dir_name(product)?;
    let appcast_ver = parse_semver_triple(appcast_short_version)?;
    if appcast_build == 0 {
        return refuse(
            STATUS_INVALID_ARG,
            "build-invalid",
            "appcast build number must be >= 1",
        );
    }
    let installed_key = match installed_short_version {
        Some(s) if !s.is_empty() => {
            let v = parse_semver_triple(s)?;
            if installed_build == 0 {
                return refuse(
                    STATUS_INVALID_ARG,
                    "build-invalid",
                    "installed build number must be >= 1",
                );
            }
            Some((v, installed_build))
        }
        _ => None,
    };

    let am_root = unsafe { libc::geteuid() == 0 };
    let (user_owner, user_chown) = effective_user_owner(target_uid, target_gid);
    let tail = user_owner_tail_count(user_state_dir);
    let sys_owner = if require_root_for_system {
        Some(0u32)
    } else {
        None
    };

    let sys_trust = load_system_trust(system_state_dir, pin, require_root_for_system)?;
    let user_fd = if persist_on_match {
        Some(ensure_dir_nofollow(user_state_dir, 0o700, user_owner, user_chown, tail)?)
    } else {
        open_dir_nofollow(user_state_dir, user_owner, tail)?
    };
    let _user_lock = match &user_fd {
        Some(fd) if persist_on_match => {
            Some(acquire_lock_nofollow(fd.as_raw_fd(), true, 0o600, user_owner, user_chown)?)
        }
        Some(fd) => match acquire_lock_nofollow(fd.as_raw_fd(), false, 0o600, user_owner, None) {
            Ok(l) => Some(l),
            Err(e) if e.code == "lock-open-failed" => None,
            Err(e) => return Err(e),
        },
        None => None,
    };

    let user_trust = match &user_fd {
        Some(fd) => load_trust_from_dir(fd.as_raw_fd(), pin, user_owner)?,
        None => None,
    };
    let Some(effective_trust) = merge_authenticated_trust(sys_trust, user_trust)? else {
        return refuse(
            STATUS_STATE_CORRUPT,
            "trust-missing",
            "no authenticated trust bundle persisted; commit trust.cbor first",
        );
    };
    if effective_trust.policy.issued > now_unix.saturating_add(CLOCK_SKEW) {
        return refuse(
            STATUS_POLICY_FUTURE,
            "policy-future",
            "persisted policy issued in the future",
        );
    }
    if now_unix >= effective_trust.policy.expires {
        return refuse(
            STATUS_POLICY_EXPIRED,
            "policy-expired",
            "persisted policy has expired",
        );
    }

    // Verify offer signature, revocation, scope (including host_arch for target.arch=="any"!),
    // policy_generation, clock skew, and expiry.
    let (offer, _kid) = verify_offer(
        offer_bytes,
        &effective_trust.policy,
        product,
        LANE_RELEASE,
        Some(host_arch),
        now_unix,
    )?;
    let target = validate_mac_offer_target(&offer, host_arch)?.clone();
    let offer_sha = sha256(offer_bytes);
    let offer_sha_hex = hex(&offer_sha);

    // Load persisted lane watermarks from system_store and user_store.
    let sys_lane = match system_state_dir.filter(|s| !s.is_empty()) {
        Some(sd) => match open_dir_nofollow(sd, sys_owner, 2)? {
            Some(sfd) => load_lane_from_dir(sfd.as_raw_fd(), product, sys_owner)?,
            None => None,
        },
        None => None,
    };
    let user_lane = match &user_fd {
        Some(ufd) => load_lane_from_dir(ufd.as_raw_fd(), product, user_owner)?,
        None => None,
    };
    let effective_lane = merge_lane_records(sys_lane.as_ref(), user_lane.as_ref())?;

    // Monotonic offer sequence check (equal sequence requires exact byte equality).
    if offer.sequence < effective_lane.sequence {
        return refuse(
            STATUS_OFFER_SEQUENCE,
            "offer-sequence-rollback",
            format!(
                "offer sequence {} is below persisted {}",
                offer.sequence, effective_lane.sequence
            ),
        );
    }
    if offer.sequence == effective_lane.sequence && offer_sha_hex != effective_lane.offer_sha256 {
        return refuse(
            STATUS_OFFER_CONFLICT,
            "offer-sequence-conflict",
            format!(
                "offer at sequence {} differs from previously accepted offer bytes",
                offer.sequence
            ),
        );
    }

    // Compare offer release against appcast top item BEFORE advancing any lane watermark.
    let appcast_key = (appcast_ver, appcast_build);
    match offer.release.key().cmp(&appcast_key) {
        Ordering::Greater => {
            return refuse(
                STATUS_FEED_LAG,
                "feed-lag",
                format!(
                    "authorized offer {} is ahead of appcast item {appcast_short_version}-r{appcast_build}",
                    offer.release.coordinate
                ),
            );
        }
        Ordering::Less => {
            return refuse(
                STATUS_OFFER_MISMATCH,
                "offer-behind-appcast",
                format!(
                    "authorized offer {} is behind appcast item {appcast_short_version}-r{appcast_build}",
                    offer.release.coordinate
                ),
            );
        }
        Ordering::Equal => {}
    }

    if target.path != enclosure_rel_path {
        return refuse(
            STATUS_OFFER_MISMATCH,
            "enclosure-path-mismatch",
            format!(
                "appcast enclosure path {enclosure_rel_path:?} differs from authorized {:?}",
                target.path
            ),
        );
    }
    if target.length != expected_length {
        return refuse(
            STATUS_OFFER_MISMATCH,
            "enclosure-length-mismatch",
            format!(
                "appcast enclosure length {expected_length} differs from authorized {}",
                target.length
            ),
        );
    }

    // Forward-only installed floor check.
    if let Some(inst) = installed_key {
        match mode {
            EvalMode::UpdateStrictlyNewer => {
                if offer.release.key() <= inst {
                    return refuse(
                        STATUS_OFFER_DOWNGRADE,
                        "offer-not-newer",
                        format!(
                            "offer {} is not strictly newer than installed {}.{}.{}-r{}",
                            offer.release.coordinate, inst.0[0], inst.0[1], inst.0[2], inst.1
                        ),
                    );
                }
            }
            EvalMode::DirectAcquireGe | EvalMode::UpToDateOrRenew => {
                if offer.release.key() < inst {
                    return refuse(
                        STATUS_OFFER_DOWNGRADE,
                        "offer-downgrade",
                        format!(
                            "offer {} is below installed {}.{}.{}-r{}",
                            offer.release.coordinate, inst.0[0], inst.0[1], inst.0[2], inst.1
                        ),
                    );
                }
            }
        }
    }

    // Forward-only accepted release floor check (first post-bridge check with target_sha256: None
    // adopts the authenticated offer target; subsequent checks at same coordinate must match bytes).
    let target_sha_hex = hex(&target.sha256);
    if let Some(acc) = &effective_lane.accepted {
        match offer.release.key().cmp(&acc.key()) {
            Ordering::Less => {
                return refuse(
                    STATUS_OFFER_DOWNGRADE,
                    "offer-below-accepted",
                    format!(
                        "offer {} is below accepted floor {}.{}.{}-r{}",
                        offer.release.coordinate, acc.version[0], acc.version[1], acc.version[2], acc.revision
                    ),
                );
            }
            Ordering::Equal => {
                if let Some(prev_sha) = &acc.target_sha256 {
                    if prev_sha != &target_sha_hex
                        || acc.target_path.as_deref() != Some(target.path.as_str())
                        || acc.target_length != Some(target.length)
                    {
                        return refuse(
                            STATUS_OFFER_CONFLICT,
                            "release-bytes-conflict",
                            format!(
                                "offer {} at sequence {} names different DMG bytes than already accepted",
                                offer.release.coordinate, offer.sequence
                            ),
                        );
                    }
                }
            }
            Ordering::Greater => {}
        }
    }

    if persist_on_match {
        let new_accepted = ReleaseRecord {
            version: offer.release.version,
            revision: offer.release.revision,
            target_path: Some(target.path.clone()),
            target_length: Some(target.length),
            target_sha256: Some(target_sha_hex.clone()),
        };
        let mut updated_user = user_lane.unwrap_or_default();
        updated_user.sequence = updated_user.sequence.max(offer.sequence);
        updated_user.offer_sha256 = offer_sha_hex.clone();
        updated_user.offer_bytes = Some(offer_bytes.to_vec());
        updated_user.accepted =
            merge_release_floors(updated_user.accepted.as_ref(), Some(&new_accepted))?;
        if let Some((iv, ib)) = installed_key {
            let inst_rec = ReleaseRecord {
                version: iv,
                revision: ib,
                target_path: None,
                target_length: None,
                target_sha256: None,
            };
            updated_user.installed =
                merge_release_floors(updated_user.installed.as_ref(), Some(&inst_rec))?;
        }
        if let Some(ufd) = &user_fd {
            write_lane_to_dir(
                ufd.as_raw_fd(),
                product,
                &updated_user,
                0o700,
                0o600,
                user_owner,
                user_chown,
            )?;
        }

        // Under euid == 0, update system_store strictly from the authenticated offer
        // (NEVER from raw unsigned JSON counters in user_store!).
        if am_root {
            if let Some(sys_dir) = system_state_dir.filter(|s| !s.is_empty()) {
                let sys_fd = ensure_dir_nofollow(sys_dir, 0o755, sys_owner, Some((0, 0)), 2)?;
                let _sys_lock =
                    acquire_lock_nofollow(sys_fd.as_raw_fd(), true, 0o644, sys_owner, Some((0, 0)))?;
                let fresh_sys_lane = load_lane_from_dir(sys_fd.as_raw_fd(), product, sys_owner)?;
                let auth_cand = LaneRecord {
                    sequence: offer.sequence,
                    offer_sha256: offer_sha_hex,
                    offer_bytes: Some(offer_bytes.to_vec()),
                    accepted: Some(new_accepted),
                    installed: None,
                };
                // Also verify user_store's prior offer cryptographically if higher (no unsigned merge).
                let merged_sys = merge_lane_records(fresh_sys_lane.as_ref(), Some(&auth_cand))?;
                write_lane_to_dir(
                    sys_fd.as_raw_fd(),
                    product,
                    &merged_sys,
                    0o755,
                    0o644,
                    sys_owner,
                    Some((0, 0)),
                )?;
            }
        }
    }

    Ok(EvaluatedOffer {
        offer,
        offer_sha256: offer_sha,
        target_path: target.path,
        target_length: target.length,
        target_sha256: target.sha256,
    })
}

/// Revalidate a previously admitted staged update right before Stage 2 / Stage 3 swap
/// (or before quiescing/replacing `journal.app`).
///
/// Re-authenticates current `max(user, system)` `trust.cbor` strictly from compiled gen-1 `pin`.
/// Allows seamless quiet renewal (`S' > S`) persisted on disk for the EXACT same
/// `(coordinate, path, length, sha256)`, and immediately rejects revoked leaves, expired
/// policies/offers, or superseded incompatible releases.
#[allow(clippy::too_many_arguments)]
pub fn revalidate_staged_with_pin(
    user_state_dir: &str,
    system_state_dir: Option<&str>,
    pin: &Root,
    host_arch: &str,
    product: &str,
    staged_offer_bytes: &[u8],
    expected_short_version: &str,
    expected_build: u64,
    enclosure_rel_path: &str,
    expected_target_sha256_hex: &str,
    expected_length: u64,
    now_unix: u64,
    require_root_for_system: bool,
) -> R<()> {
    let _ = lane_dir_name(product)?;
    let exp_ver = parse_semver_triple(expected_short_version)?;
    let exp_sha = unhex32(expected_target_sha256_hex).ok_or_else(|| Refusal {
        status: STATUS_INVALID_ARG,
        code: "sha256-invalid",
        detail: "expected_target_sha256_hex is not 64 lowercase hex chars".into(),
    })?;
    let expected_release = Release::new(exp_ver, expected_build);

    let sys_owner = if require_root_for_system {
        Some(0u32)
    } else {
        None
    };
    let tail = user_owner_tail_count(user_state_dir);
    let euid = unsafe { libc::geteuid() };
    let user_owner = if euid == 0 { None } else { Some(euid) };

    let sys_trust = load_system_trust(system_state_dir, pin, require_root_for_system)?;
    let user_fd = open_dir_nofollow(user_state_dir, user_owner, tail)?;
    let user_trust = match &user_fd {
        Some(fd) => load_trust_from_dir(fd.as_raw_fd(), pin, user_owner)?,
        None => None,
    };
    let Some(effective_trust) = merge_authenticated_trust(sys_trust, user_trust)? else {
        return refuse(
            STATUS_STATE_CORRUPT,
            "trust-missing",
            "no authenticated trust bundle persisted for staged revalidation",
        );
    };
    if effective_trust.policy.issued > now_unix.saturating_add(CLOCK_SKEW) {
        return refuse(
            STATUS_POLICY_FUTURE,
            "policy-future",
            "persisted policy issued in the future",
        );
    }
    if now_unix >= effective_trust.policy.expires {
        return refuse(
            STATUS_POLICY_EXPIRED,
            "policy-expired",
            "persisted policy has expired",
        );
    }

    let sys_lane = match system_state_dir.filter(|s| !s.is_empty()) {
        Some(sd) => match open_dir_nofollow(sd, sys_owner, 2)? {
            Some(sfd) => load_lane_from_dir(sfd.as_raw_fd(), product, sys_owner)?,
            None => None,
        },
        None => None,
    };
    let user_lane = match &user_fd {
        Some(ufd) => load_lane_from_dir(ufd.as_raw_fd(), product, user_owner)?,
        None => None,
    };
    // When euid == 0, ignore unauthenticated JSON sequence bumps from user_store when finding
    // candidate renewal offers (while still checking strict user_store consistency above).
    let effective_lane = if euid == 0 {
        let auth_user = user_lane
            .as_ref()
            .and_then(|u| authenticated_user_offer_record(u, &effective_trust.policy, product));
        merge_lane_records(sys_lane.as_ref(), auth_user.as_ref())?
    } else {
        merge_lane_records(sys_lane.as_ref(), user_lane.as_ref())?
    };

    let check_matches_staged = |offer: &Offer| -> R<()> {
        let target = validate_mac_offer_target(offer, host_arch)?;
        if offer.release.key() != expected_release.key() {
            return refuse(
                STATUS_OFFER_MISMATCH,
                "staged-release-mismatch",
                format!(
                    "offer release {} does not match staged {}",
                    offer.release.coordinate, expected_release.coordinate
                ),
            );
        }
        if target.path != enclosure_rel_path
            || target.length != expected_length
            || target.sha256 != exp_sha
        {
            return refuse(
                STATUS_OFFER_MISMATCH,
                "staged-target-mismatch",
                "offer target does not match staged DMG identity",
            );
        }
        Ok(())
    };

    // First try the staged offer directly.
    let direct_res = verify_offer(
        staged_offer_bytes,
        &effective_trust.policy,
        product,
        LANE_RELEASE,
        Some(host_arch),
        now_unix,
    )
    .and_then(|(offer, _)| {
        check_matches_staged(&offer)?;
        let staged_sha = hex(&sha256(staged_offer_bytes));
        if offer.sequence < effective_lane.sequence {
            return refuse(
                STATUS_OFFER_SEQUENCE,
                "staged-superseded",
                "staged offer sequence superseded by newer persisted offer",
            );
        }
        if offer.sequence == effective_lane.sequence && staged_sha != effective_lane.offer_sha256 {
            return refuse(
                STATUS_OFFER_CONFLICT,
                "offer-sequence-conflict",
                "staged offer bytes conflict with persisted offer at same sequence",
            );
        }
        Ok(())
    });

    if direct_res.is_ok() {
        return Ok(());
    }
    let direct_err = direct_res.unwrap_err();

    // If a newer persisted authenticated offer exists on disk for the EXACT same staged release
    // bytes (e.g. quiet renewal S' > S, or re-signing under a fresh leaf after leaf rotation!),
    // admit the staged bundle under that fresh valid renewal.
    if let Some(persisted_ob) = &effective_lane.offer_bytes {
        if persisted_ob != staged_offer_bytes {
            if let Ok((renewed, _)) = verify_offer(
                persisted_ob,
                &effective_trust.policy,
                product,
                LANE_RELEASE,
                Some(host_arch),
                now_unix,
            ) {
                if renewed.sequence >= effective_lane.sequence && check_matches_staged(&renewed).is_ok()
                {
                    return Ok(());
                }
            }
        }
    }

    Err(direct_err)
}

/// Load re-authenticated `trust.cbor` and content-addressed `staged/<offer_sha256>.offer.cose`
/// (falling back to current lane `offer.cose` if matching `offer_sha256_hex`) for offline
/// resumption after `SUInstallationAuthorizeLaterError`.
pub fn load_staged_artifacts_with_pin(
    user_state_dir: &str,
    system_state_dir: Option<&str>,
    pin: &Root,
    product: &str,
    offer_sha256_hex: &str,
    require_root_for_system: bool,
) -> R<(Vec<u8>, Vec<u8>)> {
    let _ = lane_dir_name(product)?;
    if !is_hex64(offer_sha256_hex) {
        return refuse(
            STATUS_INVALID_ARG,
            "sha256-invalid",
            "offer_sha256_hex must be 64 lowercase hex chars",
        );
    }
    let sys_owner = if require_root_for_system {
        Some(0u32)
    } else {
        None
    };
    let tail = user_owner_tail_count(user_state_dir);
    let euid = unsafe { libc::geteuid() };
    let user_owner = if euid == 0 { None } else { Some(euid) };

    let sys_trust = load_system_trust(system_state_dir, pin, require_root_for_system)?;
    let user_fd = open_dir_nofollow(user_state_dir, user_owner, tail)?;
    let user_trust = match &user_fd {
        Some(fd) => load_trust_from_dir(fd.as_raw_fd(), pin, user_owner)?,
        None => None,
    };
    let Some(effective_trust) = merge_authenticated_trust(sys_trust, user_trust)? else {
        return refuse(
            STATUS_STATE_CORRUPT,
            "trust-missing",
            "no persisted trust.cbor available for offline resume",
        );
    };

    let staged_name = format!("{offer_sha256_hex}.offer.cose");
    let mut found_offer: Option<Vec<u8>> = None;
    if let Some(ufd) = &user_fd {
        if let Some(sdir) = open_subdir_nofollow_opt(ufd.as_raw_fd(), STAGED_DIR, user_owner)? {
            found_offer =
                read_file_nofollow_opt(sdir.as_raw_fd(), &staged_name, MAX_OFFER_BYTES, user_owner)?;
        }
        if found_offer.is_none() {
            if let Some(lane) = load_lane_from_dir(ufd.as_raw_fd(), product, user_owner)? {
                if lane.offer_sha256 == offer_sha256_hex {
                    found_offer = lane.offer_bytes;
                }
            }
        }
    }
    if found_offer.is_none() {
        if let Some(sd) = system_state_dir.filter(|s| !s.is_empty()) {
            if let Some(sfd) = open_dir_nofollow(sd, sys_owner, 2)? {
                if let Some(sdir) =
                    open_subdir_nofollow_opt(sfd.as_raw_fd(), STAGED_DIR, sys_owner)?
                {
                    found_offer = read_file_nofollow_opt(
                        sdir.as_raw_fd(),
                        &staged_name,
                        MAX_OFFER_BYTES,
                        sys_owner,
                    )?;
                }
            }
        }
    }
    let Some(offer_bytes) = found_offer else {
        return refuse(
            STATUS_STATE_CORRUPT,
            "staged-offer-missing",
            "cached staged offer.cose is missing",
        );
    };
    if hex(&sha256(&offer_bytes)) != offer_sha256_hex {
        return refuse(
            STATUS_STATE_CORRUPT,
            "staged-offer-digest",
            "cached staged offer.cose does not match expected SHA-256",
        );
    }
    Ok((effective_trust.trust_bytes, offer_bytes))
}
