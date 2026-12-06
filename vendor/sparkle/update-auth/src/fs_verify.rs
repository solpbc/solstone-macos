// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Safe no-follow filesystem helpers, fresh-inode DMG isolation + dual verification
//! (SHA-256 + Ed25519 without `mmap` over untrusted files), and deterministic bundle
//! tree digests.

use std::ffi::{CStr, CString};
use std::fs::File;
use std::io::{Read, Seek, SeekFrom, Write};
use std::os::fd::{AsRawFd, FromRawFd, IntoRawFd, OwnedFd, RawFd};
use std::path::Path;

use aws_lc_rs::digest;

use crate::profile::{
    ED25519_PUBLIC_KEY_LEN, ED25519_SIGNATURE_LEN, MAX_DMG_BYTES, R, Refusal,
    STATUS_DIGEST_MISMATCH, STATUS_ED_INVALID, STATUS_ED_MISSING, STATUS_INVALID_ARG, STATUS_IO,
    STATUS_LENGTH_MISMATCH, STATUS_NOT_REGULAR, decode_base64_strict, hex, refuse, verify_ed25519,
};

pub fn cstring_path(path: &str, what: &str) -> R<CString> {
    if path.is_empty() {
        return refuse(STATUS_INVALID_ARG, "path-empty", format!("{what} is empty"));
    }
    CString::new(path).map_err(|_| Refusal {
        status: STATUS_INVALID_ARG,
        code: "path-invalid",
        detail: format!("{what} contains NUL byte"),
    })
}

pub fn fstat_fd(fd: RawFd) -> R<libc::stat> {
    let mut st: libc::stat = unsafe { std::mem::zeroed() };
    if unsafe { libc::fstat(fd, &mut st) } != 0 {
        return refuse(
            STATUS_IO,
            "stat-failed",
            format!("fstat failed: {}", std::io::Error::last_os_error()),
        );
    }
    Ok(st)
}

pub fn lstat_path(path: &str) -> R<libc::stat> {
    let c = cstring_path(path, "path")?;
    let mut st: libc::stat = unsafe { std::mem::zeroed() };
    if unsafe { libc::lstat(c.as_ptr(), &mut st) } != 0 {
        return refuse(
            STATUS_IO,
            "stat-failed",
            format!("lstat({path}) failed: {}", std::io::Error::last_os_error()),
        );
    }
    Ok(st)
}

pub fn parse_ed25519_inputs(
    sig_b64: &str,
    pub_b64: &str,
) -> R<([u8; ED25519_SIGNATURE_LEN], [u8; ED25519_PUBLIC_KEY_LEN])> {
    let pub_trimmed = pub_b64.trim();
    if pub_trimmed.is_empty() {
        return refuse(STATUS_ED_MISSING, "ed-key-missing", "host SUPublicEDKey is missing");
    }
    let pub_raw = decode_base64_strict(pub_trimmed).ok_or_else(|| Refusal {
        status: STATUS_ED_INVALID,
        code: "ed-key-invalid",
        detail: "host SUPublicEDKey is not valid base64".into(),
    })?;
    let pub_arr: [u8; ED25519_PUBLIC_KEY_LEN] = pub_raw.try_into().map_err(|_| Refusal {
        status: STATUS_ED_INVALID,
        code: "ed-key-invalid",
        detail: "host SUPublicEDKey must be 32 bytes".into(),
    })?;

    let sig_trimmed = sig_b64.trim();
    if sig_trimmed.is_empty() {
        return refuse(STATUS_ED_MISSING, "ed-missing", "Sparkle Ed25519 signature is missing");
    }
    let sig_raw = decode_base64_strict(sig_trimmed).ok_or_else(|| Refusal {
        status: STATUS_ED_INVALID,
        code: "ed-invalid",
        detail: "Sparkle Ed25519 signature is not valid base64".into(),
    })?;
    let sig_arr: [u8; ED25519_SIGNATURE_LEN] = sig_raw.try_into().map_err(|_| Refusal {
        status: STATUS_ED_INVALID,
        code: "ed-invalid",
        detail: "Sparkle Ed25519 signature must be 64 bytes".into(),
    })?;
    Ok((sig_arr, pub_arr))
}

struct UnlinkOnDrop(Option<CString>);

impl Drop for UnlinkOnDrop {
    fn drop(&mut self) {
        if let Some(c) = self.0.take() {
            unsafe {
                libc::unlink(c.as_ptr());
            }
        }
    }
}

/// Stream-copy `src_path` (`O_RDONLY | O_NOFOLLOW`) into a brand-new `O_CREAT | O_EXCL`
/// mode `0600` file owned by `geteuid()` at `isolated_path`, verifying exact length,
/// SHA-256 digest against the ML-DSA-65 offer target, AND pure Ed25519 signature over
/// the exact isolated copy bytes.
///
/// Copying to a fresh `0600` inode inside the helper's `0700` directory closes cross-UID
/// hardlink and pre-opened writable FD TOCTOU attacks and avoids `mmap` `SIGBUS` / UB.
/// Returns a read-only `O_NOFOLLOW` `OwnedFd` pinned to the verified isolated file.
pub fn isolate_and_verify_dmg(
    src_path: &str,
    isolated_path: &str,
    expected_length: u64,
    expected_sha256: &[u8; 32],
    ed_sig: &[u8; ED25519_SIGNATURE_LEN],
    ed_pub: &[u8; ED25519_PUBLIC_KEY_LEN],
) -> R<OwnedFd> {
    if expected_length == 0 || expected_length > MAX_DMG_BYTES {
        return refuse(
            STATUS_LENGTH_MISMATCH,
            "length-invalid",
            format!("expected DMG length {expected_length} outside 1..={MAX_DMG_BYTES}"),
        );
    }
    let c_src = cstring_path(src_path, "src_dmg_path")?;
    let c_dst = cstring_path(isolated_path, "isolated_dmg_path")?;

    // Check destination parent directory is a non-symlink directory owned by geteuid().
    let parent = Path::new(isolated_path)
        .parent()
        .and_then(|p| p.to_str())
        .ok_or_else(|| Refusal {
            status: STATUS_INVALID_ARG,
            code: "path-invalid",
            detail: "isolated_dmg_path has no parent directory".into(),
        })?;
    let parent_st = lstat_path(parent)?;
    if (parent_st.st_mode & libc::S_IFMT) != libc::S_IFDIR {
        return refuse(
            STATUS_NOT_REGULAR,
            "dest-dir-invalid",
            "isolated parent path is a symlink or not a directory",
        );
    }
    let euid = unsafe { libc::geteuid() };
    if parent_st.st_uid != euid {
        return refuse(
            STATUS_IO,
            "dest-dir-owner",
            format!(
                "isolated directory owner {} does not match effective uid {euid}",
                parent_st.st_uid
            ),
        );
    }

    // Open source without following symlinks.
    let src_raw = unsafe {
        libc::open(
            c_src.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if src_raw < 0 {
        let err = std::io::Error::last_os_error();
        let status = if err.raw_os_error() == Some(libc::ELOOP) {
            STATUS_NOT_REGULAR
        } else {
            STATUS_IO
        };
        return refuse(status, "src-open-failed", format!("cannot open source DMG: {err}"));
    }
    let mut src_file = unsafe { File::from_raw_fd(src_raw) };
    let src_st = fstat_fd(src_file.as_raw_fd())?;
    if (src_st.st_mode & libc::S_IFMT) != libc::S_IFREG {
        return refuse(
            STATUS_NOT_REGULAR,
            "src-not-regular",
            "source DMG is not a regular file",
        );
    }
    if (src_st.st_size as u64) != expected_length {
        return refuse(
            STATUS_LENGTH_MISMATCH,
            "length-mismatch",
            format!(
                "source DMG length {} does not match expected {expected_length}",
                src_st.st_size
            ),
        );
    }

    // Create fresh 0600 exclusive file owned by geteuid().
    let dst_raw = unsafe {
        libc::open(
            c_dst.as_ptr(),
            libc::O_RDWR | libc::O_CREAT | libc::O_EXCL | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            0o600 as libc::c_uint,
        )
    };
    if dst_raw < 0 {
        return refuse(
            STATUS_IO,
            "dst-create-failed",
            format!(
                "cannot create isolated DMG file: {}",
                std::io::Error::last_os_error()
            ),
        );
    }
    let mut guard = UnlinkOnDrop(Some(c_dst.clone()));
    let mut dst_file = unsafe { File::from_raw_fd(dst_raw) };
    // Enforce exact 0600 ignoring umask quirks.
    if unsafe { libc::fchmod(dst_file.as_raw_fd(), 0o600) } != 0 {
        return refuse(
            STATUS_IO,
            "dst-chmod-failed",
            format!("fchmod failed: {}", std::io::Error::last_os_error()),
        );
    }

    // Stream-copy in 1 MiB chunks while computing SHA-256 and enforcing exact byte length.
    let mut sha_ctx = digest::Context::new(&digest::SHA256);
    let mut buf = vec![0u8; 1024 * 1024];
    let mut copied: u64 = 0;
    loop {
        let n = src_file.read(&mut buf).map_err(|e| Refusal {
            status: STATUS_IO,
            code: "src-read-failed",
            detail: format!("failed reading source DMG: {e}"),
        })?;
        if n == 0 {
            break;
        }
        copied = copied.saturating_add(n as u64);
        if copied > expected_length {
            return refuse(
                STATUS_LENGTH_MISMATCH,
                "length-mismatch",
                "source DMG grew past expected authorized length during copy",
            );
        }
        sha_ctx.update(&buf[..n]);
        dst_file.write_all(&buf[..n]).map_err(|e| Refusal {
            status: STATUS_IO,
            code: "dst-write-failed",
            detail: format!("failed writing isolated DMG: {e}"),
        })?;
    }
    drop(src_file);

    if copied != expected_length {
        return refuse(
            STATUS_LENGTH_MISMATCH,
            "length-mismatch",
            format!("copied DMG length {copied} differs from expected {expected_length}"),
        );
    }
    let actual_sha: [u8; 32] = sha_ctx
        .finish()
        .as_ref()
        .try_into()
        .expect("sha256 is 32 bytes");
    if &actual_sha != expected_sha256 {
        return refuse(
            STATUS_DIGEST_MISMATCH,
            "digest-mismatch",
            format!(
                "DMG SHA-256 {} does not match authorized {}",
                hex(&actual_sha),
                hex(expected_sha256)
            ),
        );
    }

    // Re-read the exact isolated 0600 file owned by geteuid() into an owned buffer to
    // verify pure Ed25519 AND re-confirm SHA-256 (eliminating any mmap/TOCTOU window).
    dst_file.seek(SeekFrom::Start(0)).map_err(|e| Refusal {
        status: STATUS_IO,
        code: "dst-seek-failed",
        detail: format!("cannot rewind isolated DMG: {e}"),
    })?;
    let mut owned = Vec::new();
    owned
        .try_reserve_exact(expected_length as usize)
        .map_err(|_| Refusal {
            status: STATUS_IO,
            code: "oom",
            detail: format!("insufficient memory to verify {expected_length}-byte DMG"),
        })?;
    dst_file.read_to_end(&mut owned).map_err(|e| Refusal {
        status: STATUS_IO,
        code: "dst-read-failed",
        detail: format!("cannot read isolated DMG: {e}"),
    })?;
    if owned.len() as u64 != expected_length {
        return refuse(
            STATUS_LENGTH_MISMATCH,
            "length-mismatch",
            "isolated DMG length changed before Ed25519 check",
        );
    }
    let recheck_sha: [u8; 32] = digest::digest(&digest::SHA256, &owned)
        .as_ref()
        .try_into()
        .expect("sha256 is 32 bytes");
    if &recheck_sha != expected_sha256 {
        return refuse(
            STATUS_DIGEST_MISMATCH,
            "digest-mismatch",
            "isolated DMG bytes changed before Ed25519 check",
        );
    }
    if !verify_ed25519(ed_pub, &owned, ed_sig) {
        return refuse(
            STATUS_ED_INVALID,
            "ed-invalid",
            "Sparkle Ed25519 signature verification failed against pinned host key",
        );
    }
    drop(owned);

    let created_st = fstat_fd(dst_file.as_raw_fd())?;
    let ro_raw = unsafe {
        libc::open(
            c_dst.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if ro_raw < 0 {
        return refuse(
            STATUS_IO,
            "dst-reopen-failed",
            format!(
                "cannot reopen isolated DMG read-only: {}",
                std::io::Error::last_os_error()
            ),
        );
    }
    let ro_fd = unsafe { OwnedFd::from_raw_fd(ro_raw) };
    let ro_st = fstat_fd(ro_fd.as_raw_fd())?;
    if ro_st.st_dev != created_st.st_dev
        || ro_st.st_ino != created_st.st_ino
        || ro_st.st_size != created_st.st_size
        || ro_st.st_uid != euid
        || ro_st.st_nlink != 1
    {
        return refuse(
            STATUS_NOT_REGULAR,
            "dst-identity-changed",
            "isolated DMG changed identity or link count during verification",
        );
    }

    // Success: retain isolated file on disk and return the held read-only FD.
    guard.0 = None;
    Ok(ro_fd)
}

/// Confirm `path` (`lstat`, non-symlink regular file) still matches `fd` (`fstat`)
/// on `(st_dev, st_ino, st_size, st_mtime, st_mtime_nsec, st_uid, st_nlink == 1)`.
pub fn file_matches_fd(path: &str, fd: RawFd) -> R<()> {
    if fd < 0 {
        return refuse(STATUS_INVALID_ARG, "fd-invalid", "held file descriptor is negative");
    }
    let fst = fstat_fd(fd)?;
    let lst = lstat_path(path)?;
    if (lst.st_mode & libc::S_IFMT) != libc::S_IFREG
        || (fst.st_mode & libc::S_IFMT) != libc::S_IFREG
    {
        return refuse(STATUS_NOT_REGULAR, "not-regular", "DMG path is not a regular file");
    }
    if lst.st_dev != fst.st_dev
        || lst.st_ino != fst.st_ino
        || lst.st_size != fst.st_size
        || lst.st_mtime != fst.st_mtime
        || lst.st_mtime_nsec != fst.st_mtime_nsec
        || lst.st_uid != fst.st_uid
        || lst.st_nlink != 1
    {
        return refuse(
            STATUS_DIGEST_MISMATCH,
            "file-identity-changed",
            "DMG file identity, mtime, or link count changed across mount",
        );
    }
    Ok(())
}

/// Deterministic SHA-256 over a bundle directory tree using `openat(..., O_NOFOLLOW)`.
///
/// Captures relative path, entry type (`d`/`f`/`l`), POSIX mode bits (`st_mode & 0o7777`),
/// symlink targets, and regular-file SHA-256 digests. Excludes ownership, timestamps, and xattrs.
/// Rejects FIFOs, sockets, device nodes, and symlink roots.
pub fn bundle_tree_digest(bundle_path: &str) -> R<[u8; 32]> {
    let c_root = cstring_path(bundle_path, "bundle_path")?;
    let root_fd = unsafe {
        libc::open(
            c_root.as_ptr(),
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if root_fd < 0 {
        let err = std::io::Error::last_os_error();
        let status = if err.raw_os_error() == Some(libc::ELOOP)
            || err.raw_os_error() == Some(libc::ENOTDIR)
        {
            STATUS_NOT_REGULAR
        } else {
            STATUS_IO
        };
        return refuse(
            status,
            "bundle-open-failed",
            format!("cannot open bundle directory {bundle_path}: {err}"),
        );
    }
    let root_owned = unsafe { OwnedFd::from_raw_fd(root_fd) };
    let mut lines: Vec<String> = Vec::new();
    let mut scratch = vec![0u8; 256 * 1024];
    walk_dir_nofollow(root_owned, ".", &mut lines, &mut scratch)?;
    let body = lines.join("\n");
    Ok(digest::digest(&digest::SHA256, body.as_bytes())
        .as_ref()
        .try_into()
        .expect("sha256 is 32 bytes"))
}

fn walk_dir_nofollow(
    dir_fd: OwnedFd,
    rel_dir: &str,
    lines: &mut Vec<String>,
    scratch: &mut [u8],
) -> R<()> {
    let dir_st = fstat_fd(dir_fd.as_raw_fd())?;
    let dir_mode = (dir_st.st_mode as u32) & 0o7777;
    lines.push(format!("d {rel_dir} {dir_mode:o}"));

    // `fdopendir` takes ownership of a duplicated fd so `dir_fd` remains usable for `openat`.
    let dup_fd = unsafe { libc::fcntl(dir_fd.as_raw_fd(), libc::F_DUPFD_CLOEXEC, 0) };
    if dup_fd < 0 {
        return refuse(
            STATUS_IO,
            "dup-failed",
            format!("fcntl(F_DUPFD_CLOEXEC) failed: {}", std::io::Error::last_os_error()),
        );
    }
    let dirp = unsafe { libc::fdopendir(dup_fd) };
    if dirp.is_null() {
        unsafe { libc::close(dup_fd) };
        return refuse(
            STATUS_IO,
            "fdopendir-failed",
            format!("fdopendir failed: {}", std::io::Error::last_os_error()),
        );
    }

    let mut names: Vec<Vec<u8>> = Vec::new();
    loop {
        unsafe {
            #[cfg(target_os = "macos")]
            {
                *libc::__error() = 0;
            }
            #[cfg(not(target_os = "macos"))]
            {
                *libc::__errno_location() = 0;
            }
            let ent = libc::readdir(dirp);
            if ent.is_null() {
                let err = std::io::Error::last_os_error();
                libc::closedir(dirp);
                if err.raw_os_error().unwrap_or(0) != 0 {
                    return refuse(
                        STATUS_IO,
                        "readdir-failed",
                        format!("readdir failed in {rel_dir}: {err}"),
                    );
                }
                break;
            }
            let name = CStr::from_ptr((*ent).d_name.as_ptr()).to_bytes();
            if name == b"." || name == b".." {
                continue;
            }
            names.push(name.to_vec());
        }
    }
    names.sort();

    let mut subdirs: Vec<(CString, String)> = Vec::new();
    for raw_name in names {
        let c_name = CString::new(raw_name.clone()).map_err(|_| Refusal {
            status: STATUS_NOT_REGULAR,
            code: "bundle-entry-invalid",
            detail: "directory entry contains NUL".into(),
        })?;
        let name_str = String::from_utf8_lossy(&raw_name);
        let rel = if rel_dir == "." {
            name_str.into_owned()
        } else {
            format!("{rel_dir}/{name_str}")
        };
        let mut st: libc::stat = unsafe { std::mem::zeroed() };
        if unsafe {
            libc::fstatat(
                dir_fd.as_raw_fd(),
                c_name.as_ptr(),
                &mut st,
                libc::AT_SYMLINK_NOFOLLOW,
            )
        } != 0
        {
            return refuse(
                STATUS_IO,
                "fstatat-failed",
                format!("fstatat({rel}) failed: {}", std::io::Error::last_os_error()),
            );
        }
        let ftype = st.st_mode & libc::S_IFMT;
        let mode = (st.st_mode as u32) & 0o7777;
        match ftype {
            libc::S_IFLNK => {
                let mut target_buf = vec![0u8; 4096];
                let n = unsafe {
                    libc::readlinkat(
                        dir_fd.as_raw_fd(),
                        c_name.as_ptr(),
                        target_buf.as_mut_ptr().cast(),
                        target_buf.len(),
                    )
                };
                if n < 0 || (n as usize) >= target_buf.len() {
                    return refuse(
                        STATUS_IO,
                        "readlink-failed",
                        format!("readlinkat({rel}) failed or exceeded 4096 bytes"),
                    );
                }
                let target_hex = hex(&target_buf[..n as usize]);
                lines.push(format!("l {rel} {target_hex}"));
            }
            libc::S_IFREG => {
                let f_raw = unsafe {
                    libc::openat(
                        dir_fd.as_raw_fd(),
                        c_name.as_ptr(),
                        libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
                    )
                };
                if f_raw < 0 {
                    return refuse(
                        STATUS_IO,
                        "file-open-failed",
                        format!("openat({rel}) failed: {}", std::io::Error::last_os_error()),
                    );
                }
                let mut file = unsafe { File::from_raw_fd(f_raw) };
                let opened_st = fstat_fd(file.as_raw_fd())?;
                if (opened_st.st_mode & libc::S_IFMT) != libc::S_IFREG {
                    return refuse(
                        STATUS_NOT_REGULAR,
                        "bundle-entry-changed",
                        format!("{rel} is no longer a regular file"),
                    );
                }
                let mut ctx = digest::Context::new(&digest::SHA256);
                loop {
                    let n = file.read(scratch).map_err(|e| Refusal {
                        status: STATUS_IO,
                        code: "file-read-failed",
                        detail: format!("read({rel}) failed: {e}"),
                    })?;
                    if n == 0 {
                        break;
                    }
                    ctx.update(&scratch[..n]);
                }
                let d = hex(ctx.finish().as_ref());
                lines.push(format!("f {rel} {mode:o} {d}"));
            }
            libc::S_IFDIR => {
                subdirs.push((c_name, rel));
            }
            _ => {
                return refuse(
                    STATUS_NOT_REGULAR,
                    "bundle-entry-unsupported",
                    format!("unexpected non-regular entry in bundle: {rel}"),
                );
            }
        }
    }

    for (c_name, rel) in subdirs {
        let sub_raw = unsafe {
            libc::openat(
                dir_fd.as_raw_fd(),
                c_name.as_ptr(),
                libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            )
        };
        if sub_raw < 0 {
            return refuse(
                STATUS_NOT_REGULAR,
                "subdir-open-failed",
                format!("openat dir({rel}) failed: {}", std::io::Error::last_os_error()),
            );
        }
        let sub_fd = unsafe { OwnedFd::from_raw_fd(sub_raw) };
        walk_dir_nofollow(sub_fd, &rel, lines, scratch)?;
    }
    Ok(())
}

pub fn into_raw_fd(fd: OwnedFd) -> RawFd {
    fd.into_raw_fd()
}
