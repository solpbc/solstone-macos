// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! C-ABI entry points matching `include/solpbc_update_auth.h`.

use std::ffi::CStr;
use std::os::raw::c_char;
use std::ptr;
use std::slice;

use crate::fs_verify::{
    bundle_tree_digest, file_matches_fd, into_raw_fd, isolate_and_verify_dmg, parse_ed25519_inputs,
};
use crate::host::{native_host_arch, resolve_user_state_dir};
use crate::profile::{
    R, Refusal, STATUS_INVALID_ARG, STATUS_OK, active_root_pin, hex, product_for_bundle_id, refuse,
};
use crate::state::{
    EvalMode, commit_trust_with_pin, evaluate_offer_with_pin, load_staged_artifacts_with_pin,
    revalidate_staged_with_pin, seed_installed_with_pin,
};

fn write_cstr(dst: *mut c_char, cap: usize, text: &str) -> bool {
    if dst.is_null() || cap == 0 {
        return false;
    }
    let bytes = text.as_bytes();
    let copy_len = bytes.len().min(cap - 1);
    unsafe {
        ptr::copy_nonoverlapping(bytes.as_ptr(), dst.cast::<u8>(), copy_len);
        *dst.add(copy_len) = 0;
    }
    bytes.len() < cap
}

fn write_err(err_buf: *mut c_char, err_cap: usize, err: &Refusal) -> i32 {
    let _ = write_cstr(err_buf, err_cap, &err.to_string());
    err.status
}

fn clear_err(err_buf: *mut c_char, err_cap: usize) {
    if !err_buf.is_null() && err_cap > 0 {
        unsafe {
            *err_buf = 0;
        }
    }
}

fn req_str<'a>(p: *const c_char, name: &str) -> R<&'a str> {
    if p.is_null() {
        return refuse(STATUS_INVALID_ARG, "null-arg", format!("{name} is null"));
    }
    unsafe { CStr::from_ptr(p) }.to_str().map_err(|_| Refusal {
        status: STATUS_INVALID_ARG,
        code: "invalid-utf8",
        detail: format!("{name} is not valid UTF-8"),
    })
}

fn opt_str<'a>(p: *const c_char, name: &str) -> R<Option<&'a str>> {
    if p.is_null() {
        return Ok(None);
    }
    req_str(p, name).map(|s| if s.is_empty() { None } else { Some(s) })
}

fn req_bytes<'a>(p: *const u8, len: usize, name: &str) -> R<&'a [u8]> {
    if len == 0 || p.is_null() {
        return refuse(
            STATUS_INVALID_ARG,
            "empty-bytes",
            format!("{name} is null or empty"),
        );
    }
    Ok(unsafe { slice::from_raw_parts(p, len) })
}

#[no_mangle]
pub extern "C" fn solpbc_update_auth_active_root_kid_hex(
    out_buf: *mut c_char,
    out_cap: usize,
) -> i32 {
    match active_root_pin() {
        Ok(root) => {
            if write_cstr(out_buf, out_cap, &hex(&root.kid)) {
                STATUS_OK
            } else {
                STATUS_INVALID_ARG
            }
        }
        Err(e) => e.status,
    }
}

#[no_mangle]
pub extern "C" fn solpbc_update_auth_host_arch(
    out_buf: *mut c_char,
    out_cap: usize,
    err_buf: *mut c_char,
    err_cap: usize,
) -> i32 {
    clear_err(err_buf, err_cap);
    match native_host_arch() {
        Ok(arch) => {
            if write_cstr(out_buf, out_cap, arch) {
                STATUS_OK
            } else {
                STATUS_INVALID_ARG
            }
        }
        Err(e) => write_err(err_buf, err_cap, &e),
    }
}

#[no_mangle]
pub extern "C" fn solpbc_update_auth_product_for_bundle_id(
    bundle_id: *const c_char,
    out_buf: *mut c_char,
    out_cap: usize,
) -> i32 {
    let Ok(bid) = req_str(bundle_id, "bundle_id") else {
        return STATUS_INVALID_ARG;
    };
    match product_for_bundle_id(bid) {
        Ok(prod) => {
            if write_cstr(out_buf, out_cap, prod) {
                STATUS_OK
            } else {
                STATUS_INVALID_ARG
            }
        }
        Err(e) => e.status,
    }
}

#[no_mangle]
pub extern "C" fn solpbc_update_auth_resolve_user_state_dir(
    user_name: *const c_char,
    expected_uid: i64,
    out_buf: *mut c_char,
    out_cap: usize,
    out_uid: *mut u32,
    out_gid: *mut u32,
    err_buf: *mut c_char,
    err_cap: usize,
) -> i32 {
    clear_err(err_buf, err_cap);
    let res = (|| -> R<()> {
        let user = req_str(user_name, "user_name")?;
        let (dir, uid, gid) = resolve_user_state_dir(user, expected_uid)?;
        if !write_cstr(out_buf, out_cap, &dir) {
            return refuse(STATUS_INVALID_ARG, "buffer-small", "out_buf too small");
        }
        if !out_uid.is_null() {
            unsafe { *out_uid = uid };
        }
        if !out_gid.is_null() {
            unsafe { *out_gid = gid };
        }
        Ok(())
    })();
    match res {
        Ok(()) => STATUS_OK,
        Err(e) => write_err(err_buf, err_cap, &e),
    }
}

#[no_mangle]
pub extern "C" fn solpbc_update_auth_seed_installed(
    user_state_dir: *const c_char,
    system_state_dir: *const c_char,
    target_uid: u32,
    target_gid: u32,
    product: *const c_char,
    installed_short_version: *const c_char,
    installed_build: u64,
    err_buf: *mut c_char,
    err_cap: usize,
) -> i32 {
    clear_err(err_buf, err_cap);
    let res = (|| -> R<()> {
        let udir = req_str(user_state_dir, "user_state_dir")?;
        let sdir = opt_str(system_state_dir, "system_state_dir")?;
        let prod = req_str(product, "product")?;
        let ver = req_str(installed_short_version, "installed_short_version")?;
        seed_installed_with_pin(udir, sdir, target_uid, target_gid, prod, ver, installed_build, true)
    })();
    match res {
        Ok(()) => STATUS_OK,
        Err(e) => write_err(err_buf, err_cap, &e),
    }
}

#[no_mangle]
pub extern "C" fn solpbc_update_auth_commit_trust(
    user_state_dir: *const c_char,
    system_state_dir: *const c_char,
    target_uid: u32,
    target_gid: u32,
    trust_bytes: *const u8,
    trust_len: usize,
    now_unix: u64,
    err_buf: *mut c_char,
    err_cap: usize,
) -> i32 {
    clear_err(err_buf, err_cap);
    let res = (|| -> R<()> {
        let udir = req_str(user_state_dir, "user_state_dir")?;
        let sdir = opt_str(system_state_dir, "system_state_dir")?;
        let tb = req_bytes(trust_bytes, trust_len, "trust_bytes")?;
        let pin = active_root_pin()?;
        let _ = commit_trust_with_pin(udir, sdir, target_uid, target_gid, &pin, tb, now_unix, true)?;
        Ok(())
    })();
    match res {
        Ok(()) => STATUS_OK,
        Err(e) => write_err(err_buf, err_cap, &e),
    }
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "C" fn solpbc_update_auth_evaluate_offer(
    user_state_dir: *const c_char,
    system_state_dir: *const c_char,
    target_uid: u32,
    target_gid: u32,
    product: *const c_char,
    offer_bytes: *const u8,
    offer_len: usize,
    appcast_short_version: *const c_char,
    appcast_build: u64,
    enclosure_rel_path: *const c_char,
    expected_length: u64,
    installed_short_version: *const c_char,
    installed_build: u64,
    mode: i32,
    persist_on_match: bool,
    now_unix: u64,
    out_offer_sha256_hex: *mut c_char,
    out_offer_sha256_cap: usize,
    err_buf: *mut c_char,
    err_cap: usize,
) -> i32 {
    clear_err(err_buf, err_cap);
    let res = (|| -> R<()> {
        let udir = req_str(user_state_dir, "user_state_dir")?;
        let sdir = opt_str(system_state_dir, "system_state_dir")?;
        let prod = req_str(product, "product")?;
        let ob = req_bytes(offer_bytes, offer_len, "offer_bytes")?;
        let asv = req_str(appcast_short_version, "appcast_short_version")?;
        let rel = req_str(enclosure_rel_path, "enclosure_rel_path")?;
        let isv = opt_str(installed_short_version, "installed_short_version")?;
        let eval_mode = EvalMode::from_i32(mode)?;
        let pin = active_root_pin()?;
        let arch = native_host_arch()?;
        let evaluated = evaluate_offer_with_pin(
            udir,
            sdir,
            target_uid,
            target_gid,
            &pin,
            arch,
            prod,
            ob,
            asv,
            appcast_build,
            rel,
            expected_length,
            isv,
            installed_build,
            eval_mode,
            persist_on_match,
            now_unix,
            true,
        )?;
        if !out_offer_sha256_hex.is_null()
            && !write_cstr(
                out_offer_sha256_hex,
                out_offer_sha256_cap,
                &hex(&evaluated.offer_sha256),
            )
        {
            return refuse(
                STATUS_INVALID_ARG,
                "buffer-small",
                "out_offer_sha256_hex buffer too small",
            );
        }
        Ok(())
    })();
    match res {
        Ok(()) => STATUS_OK,
        Err(e) => write_err(err_buf, err_cap, &e),
    }
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "C" fn solpbc_update_auth_isolate_and_verify_dmg(
    user_state_dir: *const c_char,
    system_state_dir: *const c_char,
    target_uid: u32,
    target_gid: u32,
    product: *const c_char,
    trust_bytes: *const u8,
    trust_len: usize,
    offer_bytes: *const u8,
    offer_len: usize,
    src_dmg_path: *const c_char,
    isolated_dmg_path: *const c_char,
    ed_signature_b64: *const c_char,
    ed_public_key_b64: *const c_char,
    expected_short_version: *const c_char,
    expected_build: u64,
    enclosure_rel_path: *const c_char,
    expected_length: u64,
    installed_short_version: *const c_char,
    installed_build: u64,
    mode: i32,
    persist_lane: bool,
    now_unix: u64,
    out_held_fd: *mut i32,
    out_target_sha256_hex: *mut c_char,
    out_target_sha256_cap: usize,
    out_offer_sha256_hex: *mut c_char,
    out_offer_sha256_cap: usize,
    err_buf: *mut c_char,
    err_cap: usize,
) -> i32 {
    clear_err(err_buf, err_cap);
    if !out_held_fd.is_null() {
        unsafe { *out_held_fd = -1 };
    }
    let res = (|| -> R<()> {
        let udir = req_str(user_state_dir, "user_state_dir")?;
        let sdir = opt_str(system_state_dir, "system_state_dir")?;
        let prod = req_str(product, "product")?;
        let ob = req_bytes(offer_bytes, offer_len, "offer_bytes")?;
        let src = req_str(src_dmg_path, "src_dmg_path")?;
        let iso = req_str(isolated_dmg_path, "isolated_dmg_path")?;
        let sig_s = opt_str(ed_signature_b64, "ed_signature_b64")?.unwrap_or("");
        let pub_s = opt_str(ed_public_key_b64, "ed_public_key_b64")?.unwrap_or("");
        let esv = req_str(expected_short_version, "expected_short_version")?;
        let rel = req_str(enclosure_rel_path, "enclosure_rel_path")?;
        let isv = opt_str(installed_short_version, "installed_short_version")?;
        let eval_mode = EvalMode::from_i32(mode)?;
        let pin = active_root_pin()?;
        let arch = native_host_arch()?;

        // 1. Trust-before-offer commit whenever caller supplied trust.cbor bytes.
        if !trust_bytes.is_null() && trust_len > 0 {
            let tb = unsafe { slice::from_raw_parts(trust_bytes, trust_len) };
            let _ =
                commit_trust_with_pin(udir, sdir, target_uid, target_gid, &pin, tb, now_unix, true)?;
        }

        // 2. Parse and validate Ed25519 key & signature presence/syntax before touching DMG.
        let (ed_sig, ed_pub) = parse_ed25519_inputs(sig_s, pub_s)?;

        // 3. Evaluate ML-DSA-65 offer without persisting lane until DMG bytes verify.
        let evaluated = evaluate_offer_with_pin(
            udir,
            sdir,
            target_uid,
            target_gid,
            &pin,
            arch,
            prod,
            ob,
            esv,
            expected_build,
            rel,
            expected_length,
            isv,
            installed_build,
            eval_mode,
            false,
            now_unix,
            true,
        )?;

        // 4. Stream-copy to fresh 0600 owned inode & verify length + SHA-256 + Ed25519.
        let held_fd = isolate_and_verify_dmg(
            src,
            iso,
            evaluated.target_length,
            &evaluated.target_sha256,
            &ed_sig,
            &ed_pub,
        )?;

        // 5. Commit lane watermark only after BOTH signatures verify over the exact isolated bytes.
        if persist_lane {
            let _ = evaluate_offer_with_pin(
                udir,
                sdir,
                target_uid,
                target_gid,
                &pin,
                arch,
                prod,
                ob,
                esv,
                expected_build,
                rel,
                expected_length,
                isv,
                installed_build,
                eval_mode,
                true,
                now_unix,
                true,
            )?;
        }

        if !out_target_sha256_hex.is_null()
            && !write_cstr(
                out_target_sha256_hex,
                out_target_sha256_cap,
                &hex(&evaluated.target_sha256),
            )
        {
            return refuse(
                STATUS_INVALID_ARG,
                "buffer-small",
                "out_target_sha256_hex buffer too small",
            );
        }
        if !out_offer_sha256_hex.is_null()
            && !write_cstr(
                out_offer_sha256_hex,
                out_offer_sha256_cap,
                &hex(&evaluated.offer_sha256),
            )
        {
            return refuse(
                STATUS_INVALID_ARG,
                "buffer-small",
                "out_offer_sha256_hex buffer too small",
            );
        }
        if !out_held_fd.is_null() {
            unsafe { *out_held_fd = into_raw_fd(held_fd) };
        }
        Ok(())
    })();
    match res {
        Ok(()) => STATUS_OK,
        Err(e) => write_err(err_buf, err_cap, &e),
    }
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "C" fn solpbc_update_auth_revalidate_staged(
    user_state_dir: *const c_char,
    system_state_dir: *const c_char,
    product: *const c_char,
    staged_offer_bytes: *const u8,
    staged_offer_len: usize,
    expected_short_version: *const c_char,
    expected_build: u64,
    enclosure_rel_path: *const c_char,
    expected_target_sha256_hex: *const c_char,
    expected_length: u64,
    now_unix: u64,
    err_buf: *mut c_char,
    err_cap: usize,
) -> i32 {
    clear_err(err_buf, err_cap);
    let res = (|| -> R<()> {
        let udir = req_str(user_state_dir, "user_state_dir")?;
        let sdir = opt_str(system_state_dir, "system_state_dir")?;
        let prod = req_str(product, "product")?;
        let ob = req_bytes(staged_offer_bytes, staged_offer_len, "staged_offer_bytes")?;
        let esv = req_str(expected_short_version, "expected_short_version")?;
        let rel = req_str(enclosure_rel_path, "enclosure_rel_path")?;
        let tsha = req_str(expected_target_sha256_hex, "expected_target_sha256_hex")?;
        let pin = active_root_pin()?;
        let arch = native_host_arch()?;
        revalidate_staged_with_pin(
            udir,
            sdir,
            &pin,
            arch,
            prod,
            ob,
            esv,
            expected_build,
            rel,
            tsha,
            expected_length,
            now_unix,
            true,
        )
    })();
    match res {
        Ok(()) => STATUS_OK,
        Err(e) => write_err(err_buf, err_cap, &e),
    }
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "C" fn solpbc_update_auth_load_staged_artifacts(
    user_state_dir: *const c_char,
    system_state_dir: *const c_char,
    product: *const c_char,
    offer_sha256_hex: *const c_char,
    out_trust_bytes: *mut *mut u8,
    out_trust_len: *mut usize,
    out_offer_bytes: *mut *mut u8,
    out_offer_len: *mut usize,
    err_buf: *mut c_char,
    err_cap: usize,
) -> i32 {
    clear_err(err_buf, err_cap);
    let res = (|| -> R<()> {
        if out_trust_bytes.is_null()
            || out_trust_len.is_null()
            || out_offer_bytes.is_null()
            || out_offer_len.is_null()
        {
            return refuse(STATUS_INVALID_ARG, "null-arg", "output pointer is null");
        }
        let udir = req_str(user_state_dir, "user_state_dir")?;
        let sdir = opt_str(system_state_dir, "system_state_dir")?;
        let prod = req_str(product, "product")?;
        let osha = req_str(offer_sha256_hex, "offer_sha256_hex")?;
        let pin = active_root_pin()?;
        let (tb, ob) = load_staged_artifacts_with_pin(udir, sdir, &pin, prod, osha, true)?;
        let tb_box = tb.into_boxed_slice();
        let ob_box = ob.into_boxed_slice();
        let tb_len = tb_box.len();
        let ob_len = ob_box.len();
        unsafe {
            *out_trust_bytes = Box::into_raw(tb_box).cast::<u8>();
            *out_trust_len = tb_len;
            *out_offer_bytes = Box::into_raw(ob_box).cast::<u8>();
            *out_offer_len = ob_len;
        }
        Ok(())
    })();
    match res {
        Ok(()) => STATUS_OK,
        Err(e) => write_err(err_buf, err_cap, &e),
    }
}

#[no_mangle]
pub extern "C" fn solpbc_update_auth_bundle_tree_digest(
    bundle_path: *const c_char,
    out_hex: *mut c_char,
    out_cap: usize,
    err_buf: *mut c_char,
    err_cap: usize,
) -> i32 {
    clear_err(err_buf, err_cap);
    let res = (|| -> R<()> {
        let bp = req_str(bundle_path, "bundle_path")?;
        let d = bundle_tree_digest(bp)?;
        if !write_cstr(out_hex, out_cap, &hex(&d)) {
            return refuse(STATUS_INVALID_ARG, "buffer-small", "out_hex buffer too small");
        }
        Ok(())
    })();
    match res {
        Ok(()) => STATUS_OK,
        Err(e) => write_err(err_buf, err_cap, &e),
    }
}

#[no_mangle]
pub extern "C" fn solpbc_update_auth_file_matches_fd(
    path: *const c_char,
    fd: i32,
    err_buf: *mut c_char,
    err_cap: usize,
) -> i32 {
    clear_err(err_buf, err_cap);
    let res = (|| -> R<()> {
        let p = req_str(path, "path")?;
        file_matches_fd(p, fd)
    })();
    match res {
        Ok(()) => STATUS_OK,
        Err(e) => write_err(err_buf, err_cap, &e),
    }
}

#[no_mangle]
pub extern "C" fn solpbc_update_auth_bytes_free(ptr: *mut u8, len: usize) {
    if !ptr.is_null() {
        unsafe {
            let slice_ptr = ptr::slice_from_raw_parts_mut(ptr, len);
            drop(Box::from_raw(slice_ptr));
        }
    }
}
