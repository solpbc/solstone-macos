// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Native host architecture resolution (including Rosetta 2 translation detection on macOS)
//! and validated user home-directory lookup via `getpwnam_r`.

use std::ffi::{CStr, CString};

use crate::profile::{R, STATUS_INVALID_ARG, STATUS_PRIVILEGE, STATUS_UNSUPPORTED_ARCH, refuse};

/// Pure resolver matching `SolstoneCoreAbout.nativeMacOSArch(procTranslated:hwMachine:)`.
///
/// On Apple Silicon running under Rosetta 2 (`sysctl.proc_translated == 1`), returns
/// `"aarch64"` even when the process slice and `hw.machine` report `x86_64`.
pub fn resolve_macos_arch(
    proc_translated: Result<i32, i32>,
    hw_machine: Option<&str>,
) -> R<&'static str> {
    match proc_translated {
        Ok(1) => Ok("aarch64"),
        Ok(0) => normalize_arch(hw_machine),
        Err(err) if err == libc::ENOENT => normalize_arch(hw_machine),
        Ok(other) => refuse(
            STATUS_UNSUPPORTED_ARCH,
            "unsupported-arch",
            format!("unexpected sysctl.proc_translated value {other}"),
        ),
        Err(err) => refuse(
            STATUS_UNSUPPORTED_ARCH,
            "unsupported-arch",
            format!("sysctl.proc_translated failed with errno {err}"),
        ),
    }
}

fn normalize_arch(hw_machine: Option<&str>) -> R<&'static str> {
    let raw = hw_machine.unwrap_or("").trim();
    match raw {
        "arm64" | "aarch64" | "ARM64" => Ok("aarch64"),
        "x86_64" | "amd64" | "x64" | "AMD64" => Ok("x86_64"),
        other => refuse(
            STATUS_UNSUPPORTED_ARCH,
            "unsupported-arch",
            format!("unsupported host machine architecture {other:?}"),
        ),
    }
}

#[cfg(target_os = "macos")]
pub fn native_host_arch() -> R<&'static str> {
    use std::ptr;

    let mut translated: i32 = 0;
    let mut size = std::mem::size_of::<i32>();
    let key = c"sysctl.proc_translated";
    let proc_res = unsafe {
        if libc::sysctlbyname(
            key.as_ptr(),
            (&mut translated as *mut i32).cast(),
            &mut size,
            ptr::null_mut(),
            0,
        ) == 0
            && size == std::mem::size_of::<i32>()
        {
            Ok(translated)
        } else {
            Err(*libc::__error())
        }
    };

    let hw_key = c"hw.machine";
    let mut buf = [0u8; 64];
    let mut buf_len = buf.len();
    let hw_machine = unsafe {
        if libc::sysctlbyname(
            hw_key.as_ptr(),
            buf.as_mut_ptr().cast(),
            &mut buf_len,
            ptr::null_mut(),
            0,
        ) == 0
            && buf_len > 0
        {
            let slice = &buf[..buf_len];
            let end = slice.iter().position(|&b| b == 0).unwrap_or(slice.len());
            std::str::from_utf8(&slice[..end]).ok()
        } else {
            None
        }
    };

    resolve_macos_arch(proc_res, hw_machine)
}

#[cfg(not(target_os = "macos"))]
pub fn native_host_arch() -> R<&'static str> {
    normalize_arch(Some(std::env::consts::ARCH))
}

/// Resolve the unified per-user update-auth state directory (`<pw_dir>/Library/Application Support/Solstone/update-auth`)
/// strictly via `getpwnam_r`, verifying `pw_uid == expected_uid` when `expected_uid >= 0`.
pub fn resolve_user_state_dir(
    user_name: Option<&str>,
    expected_uid: i64,
) -> R<(String, u32, u32)> {
    let mut pwd: libc::passwd = unsafe { std::mem::zeroed() };
    let mut result: *mut libc::passwd = std::ptr::null_mut();
    let mut buf = vec![0u8; 16_384];
    let rc = match user_name {
        Some(name) if !name.is_empty() => {
            if name.bytes().any(|b| b == 0 || b == b'/') {
                return refuse(
                    STATUS_INVALID_ARG,
                    "invalid-user",
                    "user name contains invalid characters",
                );
            }
            let c_name = CString::new(name).map_err(|_| crate::profile::Refusal {
                status: STATUS_INVALID_ARG,
                code: "invalid-user",
                detail: "user name contains NUL byte".into(),
            })?;
            unsafe {
                libc::getpwnam_r(
                    c_name.as_ptr(),
                    &mut pwd,
                    buf.as_mut_ptr().cast(),
                    buf.len(),
                    &mut result,
                )
            }
        }
        Some(_) => {
            return refuse(
                STATUS_INVALID_ARG,
                "invalid-user",
                "user name is empty",
            );
        }
        None => {
            let euid = unsafe { libc::geteuid() };
            let target_uid = if expected_uid >= 0 {
                u32::try_from(expected_uid).map_err(|_| crate::profile::Refusal {
                    status: STATUS_PRIVILEGE,
                    code: "uid-invalid",
                    detail: format!("expected_uid {expected_uid} out of range"),
                })?
            } else if euid == 0 {
                return refuse(
                    STATUS_PRIVILEGE,
                    "user-required",
                    "elevated caller must specify explicit user name or expected UID",
                );
            } else {
                euid
            };
            unsafe {
                libc::getpwuid_r(
                    target_uid,
                    &mut pwd,
                    buf.as_mut_ptr().cast(),
                    buf.len(),
                    &mut result,
                )
            }
        }
    };
    if rc != 0 || result.is_null() {
        return refuse(
            STATUS_PRIVILEGE,
            "user-unknown",
            format!("cannot resolve passwd entry for user {user_name:?}"),
        );
    }
    let uid = pwd.pw_uid;
    let gid = pwd.pw_gid;
    if expected_uid >= 0 && (uid as i64) != expected_uid {
        return refuse(
            STATUS_PRIVILEGE,
            "uid-mismatch",
            format!("passwd uid {uid} does not match authenticated caller uid {expected_uid}"),
        );
    }
    if expected_uid > 0 && uid == 0 {
        return refuse(
            STATUS_PRIVILEGE,
            "uid-root-refused",
            "non-root caller cannot resolve root state directory",
        );
    }
    if pwd.pw_dir.is_null() {
        return refuse(
            STATUS_PRIVILEGE,
            "home-missing",
            "passwd entry has null home directory",
        );
    }
    let home = unsafe { CStr::from_ptr(pwd.pw_dir) }
        .to_str()
        .map_err(|_| crate::profile::Refusal {
            status: STATUS_PRIVILEGE,
            code: "home-invalid",
            detail: "home directory is not valid UTF-8".into(),
        })?;
    if !home.starts_with('/') || home == "/" || home.split('/').any(|s| s == "..") {
        return refuse(
            STATUS_PRIVILEGE,
            "home-invalid",
            format!("refusing unsafe home directory {home:?}"),
        );
    }
    let trimmed = home.trim_end_matches('/');
    Ok((
        format!("{trimmed}/Library/Application Support/Solstone/update-auth"),
        uid,
        gid,
    ))
}
