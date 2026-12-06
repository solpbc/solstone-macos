// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use std::fs;
use std::os::fd::AsRawFd;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use aws_lc_rs::signature::{Ed25519KeyPair, KeyPair};

use crate::cbor::{Value, decode, encode};
use crate::fs_verify::{
    bundle_tree_digest, file_matches_fd, isolate_and_verify_dmg, parse_ed25519_inputs,
};
use crate::host::resolve_macos_arch;
use crate::profile::test_support::{
    TestSigningKey, encode_bundle, encode_policy_payload, sign_offer, sign_transition,
};
use crate::profile::{
    DAY, KIND_DMG, LANE_RELEASE, MAX_OFFER_BYTES, Offer, PRODUCT_MACOS_DESKTOP,
    PRODUCT_MACOS_JOURNAL, PRODUCTION_ROOT_KID_HEX, Policy, PolicySigner, Release, Root,
    STATUS_CBOR, STATUS_DIGEST_MISMATCH, STATUS_ED_INVALID, STATUS_ED_MISSING, STATUS_FEED_LAG,
    STATUS_LENGTH_MISMATCH, STATUS_NOT_REGULAR, STATUS_OFFER_CONFLICT, STATUS_OFFER_DOWNGRADE,
    STATUS_OFFER_EXPIRED, STATUS_OFFER_MISMATCH, STATUS_OFFER_SEQUENCE, STATUS_OFFER_SIG,
    STATUS_POLICY_EXPIRED, STATUS_POLICY_ROLLBACK, STATUS_SIGNER_REVOKED, STATUS_SIGNER_SCOPE,
    STATUS_STATE_CONFLICT, STATUS_STATE_CORRUPT, STATUS_TOO_LARGE, STATUS_UNSUPPORTED_ARCH, Scope,
    TYP_POLICY, Target, active_root_pin, decode_base64_strict, hex, parse_semver_triple,
    product_for_bundle_id, sha256, verify_bundle, verify_ed25519, verify_offer,
};
use crate::state::{
    EvalMode, commit_trust_with_pin, evaluate_offer_with_pin, load_staged_artifacts_with_pin,
    revalidate_staged_with_pin, seed_installed_with_pin,
};

static TEST_SEQ: AtomicU64 = AtomicU64::new(1);

struct TempDir(PathBuf);

impl TempDir {
    fn new(tag: &str) -> Self {
        let base = std::env::temp_dir();
        let id = TEST_SEQ.fetch_add(1, Ordering::Relaxed);
        let dir = base.join(format!("solpbc-ua-test-{tag}-{}-{id}", std::process::id()));
        fs::create_dir_all(&dir).expect("mkdir temp");
        fs::set_permissions(&dir, fs::Permissions::from_mode(0o700)).expect("chmod temp");
        Self(dir)
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn b64_encode(input: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::new();
    for chunk in input.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let n = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((n >> 18) & 63) as usize] as char);
        out.push(TABLE[((n >> 12) & 63) as usize] as char);
        out.push(if chunk.len() > 1 {
            TABLE[((n >> 6) & 63) as usize] as char
        } else {
            '='
        });
        out.push(if chunk.len() > 2 {
            TABLE[(n & 63) as usize] as char
        } else {
            '='
        });
    }
    out
}

fn make_ed_key(label: &str) -> (Ed25519KeyPair, [u8; 32], String) {
    let seed = sha256(label.as_bytes());
    let kp = Ed25519KeyPair::from_seed_unchecked(&seed).expect("ed25519 seed");
    let pub_arr: [u8; 32] = kp.public_key().as_ref().try_into().unwrap();
    let pub_b64 = b64_encode(&pub_arr);
    (kp, pub_arr, pub_b64)
}

fn make_policy(
    root: &TestSigningKey,
    root_gen: u64,
    gen: u64,
    now: u64,
    mut signers: Vec<PolicySigner>,
    mut revoked: Vec<[u8; 32]>,
) -> Vec<u8> {
    signers.sort_by_key(|s| s.kid);
    revoked.sort();
    let p = Policy {
        root_generation: root_gen,
        root_kid: root.kid,
        generation: gen,
        issued: now - 60,
        expires: now + 30 * DAY,
        signers,
        revoked,
    };
    root.sign1(TYP_POLICY, &encode_policy_payload(&p))
}

fn desktop_signer(leaf: &TestSigningKey, arches: &[&str]) -> PolicySigner {
    let mut a: Vec<String> = arches.iter().map(|s| (*s).to_owned()).collect();
    a.sort();
    PolicySigner {
        kid: leaf.kid,
        public_key: leaf.public_key.clone(),
        role: "release".into(),
        scopes: vec![Scope {
            product: PRODUCT_MACOS_DESKTOP.into(),
            lanes: vec![LANE_RELEASE.into()],
            arches: a,
        }],
    }
}

fn journal_signer(leaf: &TestSigningKey) -> PolicySigner {
    PolicySigner {
        kid: leaf.kid,
        public_key: leaf.public_key.clone(),
        role: "release".into(),
        scopes: vec![Scope {
            product: PRODUCT_MACOS_JOURNAL.into(),
            lanes: vec![LANE_RELEASE.into()],
            arches: vec!["aarch64".into()],
        }],
    }
}

fn mac_offer(
    product: &str,
    policy_gen: u64,
    seq: u64,
    now: u64,
    ver: [u64; 3],
    build: u64,
    payload: &[u8],
) -> Offer {
    let v = format!("{}.{}.{}", ver[0], ver[1], ver[2]);
    let (path, arch) = if product == PRODUCT_MACOS_DESKTOP {
        (format!("solstone-macos/releases/v{v}/solstone-{v}.dmg"), "any")
    } else {
        (
            format!("journal-macos/releases/v{v}/build-{build}/journal-{v}-build-{build}.dmg"),
            "aarch64",
        )
    };
    Offer {
        product: product.into(),
        lane: LANE_RELEASE.into(),
        policy_generation: policy_gen,
        sequence: seq,
        issued: now - 60,
        expires: now + 10 * DAY,
        release: Release::new(ver, build),
        targets: vec![Target {
            path,
            kind: KIND_DMG.into(),
            arch: arch.into(),
            length: payload.len() as u64,
            sha256: sha256(payload),
        }],
        advisories: Vec::new(),
    }
}

#[test]
fn production_root_pin_matches_expected_kid() {
    let root = active_root_pin().expect("compiled root pin");
    assert_eq!(root.generation, 1);
    #[cfg(not(feature = "qualification-test-authority"))]
    assert_eq!(hex(&root.kid), PRODUCTION_ROOT_KID_HEX);
}

#[test]
fn cbor_deterministic_rejects_noncanonical() {
    assert!(decode(&[0x18, 0x01]).is_err());
    assert!(decode(&[0x9f, 0xff]).is_err());
    assert!(decode(&[0x00, 0x00]).is_err());
    assert!(decode(&[0xa2, 0x62, b'a', b'a', 0, 0x61, b'z', 0]).is_err());
    assert!(decode(&[0xa2, 0x61, b'a', 0, 0x61, b'a', 0]).is_err());
}

#[test]
fn bundle_id_and_semver_validation() {
    assert_eq!(product_for_bundle_id("app.solstone.observer").unwrap(), PRODUCT_MACOS_DESKTOP);
    assert_eq!(product_for_bundle_id("app.solstone.journal").unwrap(), PRODUCT_MACOS_JOURNAL);
    assert!(product_for_bundle_id("com.example.other").is_err());
    assert_eq!(parse_semver_triple("2.0.89").unwrap(), [2, 0, 89]);
    assert!(parse_semver_triple("2.00.89").is_err());
    assert!(parse_semver_triple("2.0").is_err());
    assert!(parse_semver_triple("2.0.89-rc1").is_err());
}

#[test]
fn rosetta_and_intel_host_arch_resolution() {
    assert_eq!(resolve_macos_arch(Ok(1), Some("x86_64")).unwrap(), "aarch64");
    assert_eq!(resolve_macos_arch(Ok(0), Some("x86_64")).unwrap(), "x86_64");
    assert_eq!(resolve_macos_arch(Err(libc::ENOENT), Some("arm64")).unwrap(), "aarch64");
    assert_eq!(resolve_macos_arch(Err(libc::EPERM), Some("arm64")).unwrap_err().status, STATUS_UNSUPPORTED_ARCH);
    assert_eq!(resolve_macos_arch(Ok(2), Some("arm64")).unwrap_err().status, STATUS_UNSUPPORTED_ARCH);
    assert_eq!(resolve_macos_arch(Ok(0), Some("ppc64")).unwrap_err().status, STATUS_UNSUPPORTED_ARCH);
}

#[test]
fn arch_any_requires_leaf_scope_to_cover_host_arch() {
    let now = 1_800_000_000;
    let root = TestSigningKey::from_label("root-any-test");
    let leaf = TestSigningKey::from_label("leaf-narrow-arm64");
    // Narrowed desktop leaf grants ONLY aarch64 (excludes x86_64).
    let policy_cose = make_policy(&root, 1, 1, now, vec![desktop_signer(&leaf, &["aarch64"])], vec![]);
    let bundle = encode_bundle(&policy_cose, &[]);
    let pin = Root::new(1, root.public_key.clone()).unwrap();
    let (_, policy, _) = verify_bundle(&bundle, &pin, now).unwrap();

    let dmg = b"universal-dmg-bytes";
    let offer = mac_offer(PRODUCT_MACOS_DESKTOP, 1, 1, now, [2, 0, 90], 171, dmg);
    let offer_cose = sign_offer(&leaf, &offer);

    // Accepted on granted host aarch64.
    assert!(verify_offer(&offer_cose, &policy, PRODUCT_MACOS_DESKTOP, LANE_RELEASE, Some("aarch64"), now).is_ok());
    // Refused on excluded host x86_64 even though target.arch == "any"!
    let err = verify_offer(&offer_cose, &policy, PRODUCT_MACOS_DESKTOP, LANE_RELEASE, Some("x86_64"), now).unwrap_err();
    assert_eq!(err.status, STATUS_SIGNER_SCOPE);
    assert_eq!(err.code, "signer-scope");
}

#[test]
fn policy_rejects_unexpected_not_before_key_and_offer_over_128kib() {
    let now = 1_800_000_000;
    let root = TestSigningKey::from_label("root-strict");
    let leaf = TestSigningKey::from_label("leaf-strict");
    let extra_payload = encode(&Value::map(vec![
        ("v", Value::Uint(1)),
        ("root_generation", Value::Uint(1)),
        ("root_kid", Value::Bytes(root.kid.to_vec())),
        ("generation", Value::Uint(1)),
        ("issued", Value::Uint(now - 60)),
        ("not_before", Value::Uint(now - 60)),
        ("expires", Value::Uint(now + 10 * DAY)),
        ("signers", Value::Array(vec![Value::map(vec![
            ("kid", Value::Bytes(leaf.kid.to_vec())),
            ("public_key", Value::Bytes(leaf.public_key.clone())),
            ("role", Value::text("release")),
            ("scopes", Value::Array(vec![])),
        ])])),
        ("revoked", Value::Array(vec![])),
    ]));
    let bad_policy = root.sign1(TYP_POLICY, &extra_payload);
    let bad_bundle = encode_bundle(&bad_policy, &[]);
    let pin = Root::new(1, root.public_key.clone()).unwrap();
    assert_eq!(verify_bundle(&bad_bundle, &pin, now).unwrap_err().status, STATUS_CBOR);

    let ok_policy_cose = make_policy(&root, 1, 1, now, vec![desktop_signer(&leaf, &["aarch64", "x86_64"])], vec![]);
    let (_, ok_policy, _) = verify_bundle(&encode_bundle(&ok_policy_cose, &[]), &pin, now).unwrap();
    let oversized_offer = vec![0u8; MAX_OFFER_BYTES + 1];
    assert_eq!(
        verify_offer(&oversized_offer, &ok_policy, PRODUCT_MACOS_DESKTOP, LANE_RELEASE, Some("aarch64"), now)
            .unwrap_err()
            .status,
        STATUS_TOO_LARGE
    );
}

#[test]
fn root_transition_and_policy_generation_rollback_refused() {
    let now = 1_800_000_000;
    let root1 = TestSigningKey::from_label("root-t1");
    let root2 = TestSigningKey::from_label("root-t2");
    let leaf = TestSigningKey::from_label("leaf-t1");
    let pin = Root::new(1, root1.public_key.clone()).unwrap();
    let tmp = TempDir::new("root-rot");
    let udir = tmp.0.join("Solstone/update-auth");
    let ustr = udir.to_str().unwrap();

    // Commit root gen 1, policy gen 2.
    let p2 = make_policy(&root1, 1, 2, now, vec![desktop_signer(&leaf, &["aarch64", "x86_64"])], vec![]);
    let b2 = encode_bundle(&p2, &[]);
    commit_trust_with_pin(ustr, None, 0, 0, &pin, &b2, now, false).unwrap();

    // Valid root 1 -> 2 transition with REGRESSED policy generation 1 MUST fail closed.
    let tr12 = sign_transition(&root1, &root2, 1, now - 30);
    let p_back = make_policy(&root2, 2, 1, now, vec![desktop_signer(&leaf, &["aarch64", "x86_64"])], vec![]);
    let b_back = encode_bundle(&p_back, std::slice::from_ref(&tr12));
    assert_eq!(
        commit_trust_with_pin(ustr, None, 0, 0, &pin, &b_back, now, false).unwrap_err().status,
        STATUS_POLICY_ROLLBACK
    );

    // Valid root 1 -> 2 with policy gen 3 succeeds.
    let p3 = make_policy(&root2, 2, 3, now, vec![desktop_signer(&leaf, &["aarch64", "x86_64"])], vec![]);
    let b3 = encode_bundle(&p3, &[tr12]);
    let committed = commit_trust_with_pin(ustr, None, 0, 0, &pin, &b3, now, false).unwrap();
    assert_eq!(committed.root.generation, 2);
    assert_eq!(committed.policy.generation, 3);
}

#[test]
fn trust_before_offer_revocation_blocks_previously_staged_update() {
    let now = 1_800_000_000;
    let root = TestSigningKey::from_label("root-rev");
    let leaf1 = TestSigningKey::from_label("leaf-rev-1");
    let leaf2 = TestSigningKey::from_label("leaf-rev-2");
    let pin = Root::new(1, root.public_key.clone()).unwrap();
    let tmp = TempDir::new("rev");
    let ustr = tmp.0.join("Solstone/update-auth").to_str().unwrap().to_owned();

    let p1 = make_policy(&root, 1, 1, now, vec![desktop_signer(&leaf1, &["aarch64", "x86_64"])], vec![]);
    commit_trust_with_pin(&ustr, None, 0, 0, &pin, &encode_bundle(&p1, &[]), now, false).unwrap();

    let dmg = b"release-2-0-90";
    let o1 = mac_offer(PRODUCT_MACOS_DESKTOP, 1, 10, now, [2, 0, 90], 171, dmg);
    let o1_bytes = sign_offer(&leaf1, &o1);
    let eval = evaluate_offer_with_pin(
        &ustr, None, 0, 0, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &o1_bytes,
        "2.0.90", 171, &o1.targets[0].path, dmg.len() as u64, Some("2.0.89"), 170,
        EvalMode::UpdateStrictlyNewer, true, now, false,
    ).unwrap();

    // Valid staged offline check passes before revocation.
    revalidate_staged_with_pin(
        &ustr, None, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &o1_bytes,
        "2.0.90", 171, &eval.target_path, &hex(&eval.target_sha256), dmg.len() as u64, now + 60, false,
    ).unwrap();

    // Policy gen 2 revokes leaf1; commit trust FIRST (even if subsequent offer fetch 404s or fails).
    let p2 = make_policy(&root, 1, 2, now + 100, vec![desktop_signer(&leaf2, &["aarch64", "x86_64"])], vec![leaf1.kid]);
    commit_trust_with_pin(&ustr, None, 0, 0, &pin, &encode_bundle(&p2, &[]), now + 100, false).unwrap();

    // Previously valid staged offer is now refused as SIGNER_REVOKED!
    let err = revalidate_staged_with_pin(
        &ustr, None, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &o1_bytes,
        "2.0.90", 171, &eval.target_path, &hex(&eval.target_sha256), dmg.len() as u64, now + 120, false,
    ).unwrap_err();
    assert_eq!(err.status, STATUS_SIGNER_REVOKED);

    // Offline reload of cached staged artifact still works for inspection, then revalidation blocks it.
    let (_tb, loaded_o) = load_staged_artifacts_with_pin(
        &ustr, None, &pin, PRODUCT_MACOS_DESKTOP, &hex(&eval.offer_sha256), false,
    ).unwrap();
    assert_eq!(loaded_o, o1_bytes);

    // Quiet renewal under new unrevoked leaf2 (seq 11 > 10, exact same DMG bytes) restores validity!
    let o2 = mac_offer(PRODUCT_MACOS_DESKTOP, 2, 11, now + 120, [2, 0, 90], 171, dmg);
    let o2_bytes = sign_offer(&leaf2, &o2);
    evaluate_offer_with_pin(
        &ustr, None, 0, 0, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &o2_bytes,
        "2.0.90", 171, &o2.targets[0].path, dmg.len() as u64, Some("2.0.89"), 170,
        EvalMode::UpdateStrictlyNewer, true, now + 120, false,
    ).unwrap();
    revalidate_staged_with_pin(
        &ustr, None, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &o1_bytes,
        "2.0.90", 171, &eval.target_path, &hex(&eval.target_sha256), dmg.len() as u64, now + 130, false,
    ).unwrap();
}

#[test]
fn feed_lag_first_post_bridge_check_and_conflicting_renewal() {
    let now = 1_800_000_000;
    let root = TestSigningKey::from_label("root-lag");
    let leaf = TestSigningKey::from_label("leaf-lag");
    let pin = Root::new(1, root.public_key.clone()).unwrap();
    let tmp = TempDir::new("lag");
    let ustr = tmp.0.join("Solstone/update-auth").to_str().unwrap().to_owned();

    // Pre-bridge -> bridge hop: installed 2.0.90-r171 seeded with target_sha256 = None.
    seed_installed_with_pin(&ustr, None, 0, 0, PRODUCT_MACOS_DESKTOP, "2.0.90", 171, false).unwrap();
    let p1 = make_policy(&root, 1, 1, now, vec![desktop_signer(&leaf, &["aarch64", "x86_64"])], vec![]);
    commit_trust_with_pin(&ustr, None, 0, 0, &pin, &encode_bundle(&p1, &[]), now, false).unwrap();

    // First up-to-date check adopts matching offer 2.0.90-r171 (seq 1).
    let dmg90 = b"bridge-2-0-90";
    let o1 = mac_offer(PRODUCT_MACOS_DESKTOP, 1, 1, now, [2, 0, 90], 171, dmg90);
    let o1_bytes = sign_offer(&leaf, &o1);
    evaluate_offer_with_pin(
        &ustr, None, 0, 0, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &o1_bytes,
        "2.0.90", 171, &o1.targets[0].path, dmg90.len() as u64, Some("2.0.90"), 171,
        EvalMode::UpToDateOrRenew, true, now, false,
    ).unwrap();

    // Conflicting renewal at same coordinate 2.0.90-r171 (seq 2, altered bytes) MUST fail!
    let dmg90_bad = b"bridge-2-0-90-evil";
    let o1_bad = mac_offer(PRODUCT_MACOS_DESKTOP, 1, 2, now, [2, 0, 90], 171, dmg90_bad);
    assert_eq!(
        evaluate_offer_with_pin(
            &ustr, None, 0, 0, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &sign_offer(&leaf, &o1_bad),
            "2.0.90", 171, &o1_bad.targets[0].path, dmg90_bad.len() as u64, Some("2.0.90"), 171,
            EvalMode::UpToDateOrRenew, true, now, false,
        ).unwrap_err().status,
        STATUS_OFFER_CONFLICT
    );

    // feed_lag when offer (2.0.92-r173, seq 5) > appcast_top (2.0.90-r171 == installed) AND (2.0.91-r172 > installed).
    let dmg92 = b"release-2-0-92";
    let o92 = mac_offer(PRODUCT_MACOS_DESKTOP, 1, 5, now, [2, 0, 92], 173, dmg92);
    let o92_bytes = sign_offer(&leaf, &o92);
    assert_eq!(
        evaluate_offer_with_pin(
            &ustr, None, 0, 0, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &o92_bytes,
            "2.0.90", 171, &o1.targets[0].path, dmg90.len() as u64, Some("2.0.90"), 171,
            EvalMode::UpToDateOrRenew, true, now, false,
        ).unwrap_err().status,
        STATUS_FEED_LAG
    );
    assert_eq!(
        evaluate_offer_with_pin(
            &ustr, None, 0, 0, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &o92_bytes,
            "2.0.91", 172, "solstone-macos/releases/v2.0.91/solstone-2.0.91.dmg", 10, Some("2.0.90"), 171,
            EvalMode::UpdateStrictlyNewer, true, now, false,
        ).unwrap_err().status,
        STATUS_FEED_LAG
    );
    // Watermark must NOT have jumped to seq 5 — seq 2 renewal of 2.0.90 still works!
    let o1_ren = mac_offer(PRODUCT_MACOS_DESKTOP, 1, 2, now + 60, [2, 0, 90], 171, dmg90);
    let o1_ren_bytes = sign_offer(&leaf, &o1_ren);
    evaluate_offer_with_pin(
        &ustr, None, 0, 0, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &o1_ren_bytes,
        "2.0.90", 171, &o1.targets[0].path, dmg90.len() as u64, Some("2.0.90"), 171,
        EvalMode::UpToDateOrRenew, true, now + 60, false,
    ).unwrap();

    // Same-sequence distinct-bytes offer is refused as OFFER_CONFLICT (equivocation).
    let o1_ren_alt = mac_offer(PRODUCT_MACOS_DESKTOP, 1, 2, now + 61, [2, 0, 90], 171, dmg90);
    assert_eq!(
        evaluate_offer_with_pin(
            &ustr, None, 0, 0, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &sign_offer(&leaf, &o1_ren_alt),
            "2.0.90", 171, &o1.targets[0].path, dmg90.len() as u64, Some("2.0.90"), 171,
            EvalMode::UpToDateOrRenew, true, now + 61, false,
        ).unwrap_err().status,
        STATUS_OFFER_CONFLICT
    );

    // offer < appcast_top is hard OFFER_MISMATCH, NEVER feed_lag!
    assert_eq!(
        evaluate_offer_with_pin(
            &ustr, None, 0, 0, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &o1_ren_bytes,
            "2.0.91", 172, "solstone-macos/releases/v2.0.91/solstone-2.0.91.dmg", 10, Some("2.0.90"), 171,
            EvalMode::UpdateStrictlyNewer, true, now + 60, false,
        ).unwrap_err().status,
        STATUS_OFFER_MISMATCH
    );
    // Sequence rollback rejected.
    assert_eq!(
        evaluate_offer_with_pin(
            &ustr, None, 0, 0, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &o1_bytes,
            "2.0.90", 171, &o1.targets[0].path, dmg90.len() as u64, Some("2.0.90"), 171,
            EvalMode::UpToDateOrRenew, true, now + 60, false,
        ).unwrap_err().status,
        STATUS_OFFER_SEQUENCE
    );
    // Downgrade below installed rejected.
    let dmg89 = b"old-2-0-89";
    let o89 = mac_offer(PRODUCT_MACOS_DESKTOP, 1, 3, now + 60, [2, 0, 89], 170, dmg89);
    assert_eq!(
        evaluate_offer_with_pin(
            &ustr, None, 0, 0, &pin, "aarch64", PRODUCT_MACOS_DESKTOP, &sign_offer(&leaf, &o89),
            "2.0.89", 170, &o89.targets[0].path, dmg89.len() as u64, Some("2.0.90"), 171,
            EvalMode::DirectAcquireGe, true, now + 60, false,
        ).unwrap_err().status,
        STATUS_OFFER_DOWNGRADE
    );
}

#[test]
fn bit_flip_falsification_and_fresh_inode_isolation() {
    let tmp = TempDir::new("iso");
    let src = tmp.0.join("src.dmg");
    let link = tmp.0.join("hardlink.dmg");
    let iso_ok = tmp.0.join("iso-ok.dmg");
    let bytes = b"synthetic-valid-dmg-payload-for-isolation-test";
    fs::write(&src, bytes).unwrap();
    fs::hard_link(&src, &link).unwrap();

    let (kp, pub_arr, pub_b64) = make_ed_key("sparkle-test-key");
    let sig_bytes: [u8; 64] = kp.sign(bytes).as_ref().try_into().unwrap();
    let sig_b64 = b64_encode(&sig_bytes);
    let (parsed_sig, parsed_pub) = parse_ed25519_inputs(&sig_b64, &pub_b64).unwrap();
    assert_eq!(parsed_pub, pub_arr);
    assert_eq!(parse_ed25519_inputs("", &pub_b64).unwrap_err().status, STATUS_ED_MISSING);
    assert_eq!(parse_ed25519_inputs("not-valid-b64!", &pub_b64).unwrap_err().status, STATUS_ED_INVALID);

    let want_sha = sha256(bytes);
    // Valid isolation copy succeeds even though src has a hardlink; mutating hardlink does NOT change iso!
    let held = isolate_and_verify_dmg(
        src.to_str().unwrap(), iso_ok.to_str().unwrap(), bytes.len() as u64, &want_sha, &parsed_sig, &parsed_pub,
    ).unwrap();
    fs::write(&link, b"MUTATED-VIA-HARDLINK-SAME-LENGTH-XXXXXXXXXXXXX").unwrap();
    assert_eq!(fs::read(&iso_ok).unwrap(), bytes);
    file_matches_fd(iso_ok.to_str().unwrap(), held.as_raw_fd()).unwrap();

    // 1-bit flip in Ed25519 signature -> ED_INVALID.
    let mut bad_sig = parsed_sig;
    bad_sig[0] ^= 0x01;
    fs::write(&src, bytes).unwrap();
    let iso_bad_ed = tmp.0.join("iso-bad-ed.dmg");
    assert_eq!(
        isolate_and_verify_dmg(
            src.to_str().unwrap(), iso_bad_ed.to_str().unwrap(), bytes.len() as u64, &want_sha, &bad_sig, &parsed_pub,
        ).unwrap_err().status,
        STATUS_ED_INVALID
    );
    assert!(!iso_bad_ed.exists());

    // 1-byte flip in DMG -> DIGEST_MISMATCH.
    let mut bad_bytes = bytes.to_vec();
    bad_bytes[5] ^= 0x80;
    fs::write(&src, &bad_bytes).unwrap();
    let iso_bad_dmg = tmp.0.join("iso-bad-dmg.dmg");
    assert_eq!(
        isolate_and_verify_dmg(
            src.to_str().unwrap(), iso_bad_dmg.to_str().unwrap(), bytes.len() as u64, &want_sha, &parsed_sig, &parsed_pub,
        ).unwrap_err().status,
        STATUS_DIGEST_MISMATCH
    );
    assert!(!iso_bad_dmg.exists());

    // Wrong length -> LENGTH_MISMATCH.
    assert_eq!(
        isolate_and_verify_dmg(
            src.to_str().unwrap(), tmp.0.join("iso-len.dmg").to_str().unwrap(), bytes.len() as u64 + 1, &want_sha, &parsed_sig, &parsed_pub,
        ).unwrap_err().status,
        STATUS_LENGTH_MISMATCH
    );

    // Symlink source -> NOT_REGULAR.
    let sym = tmp.0.join("sym.dmg");
    symlink(&src, &sym).unwrap();
    assert_eq!(
        isolate_and_verify_dmg(
            sym.to_str().unwrap(), tmp.0.join("iso-sym.dmg").to_str().unwrap(), bytes.len() as u64, &want_sha, &parsed_sig, &parsed_pub,
        ).unwrap_err().status,
        STATUS_NOT_REGULAR
    );

    // 1-bit flip in ML-DSA-65 offer signature -> OFFER_SIG.
    let now = 1_800_000_000;
    let root = TestSigningKey::from_label("root-flip");
    let leaf = TestSigningKey::from_label("leaf-flip");
    let pin = Root::new(1, root.public_key.clone()).unwrap();
    let p = make_policy(&root, 1, 1, now, vec![journal_signer(&leaf)], vec![]);
    let (_, pol, _) = verify_bundle(&encode_bundle(&p, &[]), &pin, now).unwrap();
    let o = mac_offer(PRODUCT_MACOS_JOURNAL, 1, 1, now, [2, 0, 103], 155, bytes);
    let mut oc = sign_offer(&leaf, &o);
    let last = oc.len() - 1;
    oc[last] ^= 0x01;
    assert_eq!(
        verify_offer(&oc, &pol, PRODUCT_MACOS_JOURNAL, LANE_RELEASE, Some("aarch64"), now).unwrap_err().status,
        STATUS_OFFER_SIG
    );
}

#[test]
fn tampered_user_json_and_symlink_state_fail_closed() {
    let now = 1_800_000_000;
    let root = TestSigningKey::from_label("root-tamper");
    let leaf = TestSigningKey::from_label("leaf-tamper");
    let pin = Root::new(1, root.public_key.clone()).unwrap();
    let tmp = TempDir::new("tamper");
    let udir = tmp.0.join("Solstone/update-auth");
    let sdir = tmp.0.join("sys/Solstone/update-auth");
    let ustr = udir.to_str().unwrap();
    let sstr = sdir.to_str().unwrap();

    let p1 = make_policy(&root, 1, 1, now, vec![desktop_signer(&leaf, &["aarch64", "x86_64"])], vec![]);
    let b1 = encode_bundle(&p1, &[]);
    commit_trust_with_pin(ustr, Some(sstr), 0, 0, &pin, &b1, now, false).unwrap();

    // Tamper trust-state.json policy_generation -> u64::MAX.
    fs::write(
        udir.join("trust-state.json"),
        format!(r#"{{"v":1,"root_generation":1,"root_kid":"{}","policy_generation":18446744073709551615,"policy_sha256":"{}","policy_expires":9999999999}}"#, hex(&root.kid), hex(&[0u8; 32])),
    ).unwrap();
    let p2 = make_policy(&root, 1, 2, now + 10, vec![desktop_signer(&leaf, &["aarch64", "x86_64"])], vec![]);
    assert_eq!(
        commit_trust_with_pin(ustr, Some(sstr), 0, 0, &pin, &encode_bundle(&p2, &[]), now + 10, false)
            .unwrap_err()
            .status,
        STATUS_STATE_CORRUPT
    );
    assert!(!sdir.exists(), "system store must never be modified on tampered user state");

    // Same-generation equivocation rejected.
    let tmp2 = TempDir::new("eq");
    let u2 = tmp2.0.join("Solstone/update-auth").to_str().unwrap().to_owned();
    commit_trust_with_pin(&u2, None, 0, 0, &pin, &b1, now, false).unwrap();
    let p1_alt = make_policy(&root, 1, 1, now + 5, vec![desktop_signer(&leaf, &["aarch64", "x86_64"])], vec![]);
    assert_eq!(
        commit_trust_with_pin(&u2, None, 0, 0, &pin, &encode_bundle(&p1_alt, &[]), now + 5, false)
            .unwrap_err()
            .status,
        STATUS_STATE_CONFLICT
    );

    // Symlink state directory refused.
    let tmp3 = TempDir::new("symstate");
    let real = tmp3.0.join("real");
    fs::create_dir_all(&real).unwrap();
    let link = tmp3.0.join("link");
    symlink(&real, &link).unwrap();
    assert_eq!(
        commit_trust_with_pin(link.to_str().unwrap(), None, 0, 0, &pin, &b1, now, false)
            .unwrap_err()
            .status,
        STATUS_STATE_CORRUPT
    );

    // Expired policy and offer refused.
    assert_eq!(verify_bundle(&b1, &pin, now + 31 * DAY).unwrap_err().status, STATUS_POLICY_EXPIRED);
    let (_, pol, _) = verify_bundle(&b1, &pin, now).unwrap();
    let o = mac_offer(PRODUCT_MACOS_DESKTOP, 1, 1, now, [2, 0, 90], 171, b"x");
    assert_eq!(
        verify_offer(&sign_offer(&leaf, &o), &pol, PRODUCT_MACOS_DESKTOP, LANE_RELEASE, Some("aarch64"), now + 11 * DAY)
            .unwrap_err()
            .status,
        STATUS_OFFER_EXPIRED
    );
}

#[test]
fn unified_store_shares_watermarks_across_acquirer_and_journal_app() {
    let now = 1_800_000_000;
    let root = TestSigningKey::from_label("root-shared");
    let jleaf = TestSigningKey::from_label("leaf-shared-j");
    let pin = Root::new(1, root.public_key.clone()).unwrap();
    let tmp = TempDir::new("shared");
    let ustr = tmp.0.join("Solstone/update-auth").to_str().unwrap().to_owned();

    let p1 = make_policy(&root, 1, 1, now, vec![journal_signer(&jleaf)], vec![]);
    commit_trust_with_pin(&ustr, None, 0, 0, &pin, &encode_bundle(&p1, &[]), now, false).unwrap();

    // Direct acquisition writes solstone-journal-macos seq 10 into unified Solstone/update-auth.
    let dmg = b"journal-154";
    let o10 = mac_offer(PRODUCT_MACOS_JOURNAL, 1, 10, now, [2, 0, 102], 154, dmg);
    evaluate_offer_with_pin(
        &ustr, None, 0, 0, &pin, "aarch64", PRODUCT_MACOS_JOURNAL, &sign_offer(&jleaf, &o10),
        "2.0.102", 154, &o10.targets[0].path, dmg.len() as u64, None, 0,
        EvalMode::DirectAcquireGe, true, now, false,
    ).unwrap();

    // Journal.app later reads same unified store: replaying seq 9 fails OFFER_SEQUENCE!
    let o9 = mac_offer(PRODUCT_MACOS_JOURNAL, 1, 9, now, [2, 0, 103], 155, b"journal-155");
    assert_eq!(
        evaluate_offer_with_pin(
            &ustr, None, 0, 0, &pin, "aarch64", PRODUCT_MACOS_JOURNAL, &sign_offer(&jleaf, &o9),
            "2.0.103", 155, &o9.targets[0].path, 11, Some("2.0.102"), 154,
            EvalMode::UpdateStrictlyNewer, true, now, false,
        ).unwrap_err().status,
        STATUS_OFFER_SEQUENCE
    );
}

#[test]
fn bundle_tree_digest_detects_single_byte_or_mode_mutation() {
    let tmp = TempDir::new("tree");
    let app = tmp.0.join("Demo.app");
    fs::create_dir_all(app.join("Contents/MacOS")).unwrap();
    let bin = app.join("Contents/MacOS/demo");
    fs::write(&bin, b"hello").unwrap();
    fs::set_permissions(&bin, fs::Permissions::from_mode(0o755)).unwrap();
    symlink("demo", app.join("Contents/MacOS/alias")).unwrap();

    let d1 = bundle_tree_digest(app.to_str().unwrap()).unwrap();
    let d1_again = bundle_tree_digest(app.to_str().unwrap()).unwrap();
    assert_eq!(d1, d1_again);

    fs::write(&bin, b"hellO").unwrap();
    let d2 = bundle_tree_digest(app.to_str().unwrap()).unwrap();
    assert_ne!(d1, d2);

    fs::write(&bin, b"hello").unwrap();
    fs::set_permissions(&bin, fs::Permissions::from_mode(0o644)).unwrap();
    let d3 = bundle_tree_digest(app.to_str().unwrap()).unwrap();
    assert_ne!(d1, d3);
}

fn assert_expect(name: &str, expect: &str, res: Result<(), crate::profile::Refusal>, strict_code: bool) {
    if expect == "accept" {
        assert!(res.is_ok(), "case {name} expected accept, got {res:?}");
    } else if expect == "refuse" {
        assert!(res.is_err(), "case {name} expected refuse, got Ok");
    } else if let Some(want_code) = expect.strip_prefix("refuse:") {
        let err = res.expect_err(&format!("case {name} expected {expect}, got Ok"));
        if strict_code {
            assert_eq!(
                err.code, want_code,
                "case {name} expected refusal code {want_code}, got {} ({})",
                err.code, err.detail
            );
        }
    } else {
        panic!("unexpected expect {expect} on {name}");
    }
}

fn replay_case_suite(dir: &Path, suite_name: &str, strict_code: bool) -> usize {
    let doc: serde_json::Value =
        serde_json::from_slice(&fs::read(dir.join("vectors.json")).unwrap()).unwrap();
    let cases = doc["cases"].as_array().unwrap();
    assert!(!cases.is_empty(), "empty cases in {suite_name}");
    for c in cases {
        let name = format!("{suite_name}/{}", c["name"].as_str().unwrap());
        let expect = c["expect"].as_str().unwrap();
        let root_pub = fs::read(dir.join(c["root_pub"].as_str().unwrap())).unwrap();
        let root_gen = c["root_generation"].as_u64().unwrap();
        let bundle = fs::read(dir.join(c["bundle"].as_str().unwrap())).unwrap();
        let now = c["now"].as_u64().unwrap();
        let host_arch = c.get("host_arch").and_then(|x| x.as_str());
        let pin = Root::new(root_gen, root_pub).unwrap();
        let res = verify_bundle(&bundle, &pin, now).and_then(|(_, policy, _)| {
            if let Some(offer_rel) = c.get("offer").and_then(|x| x.as_str()) {
                let offer = fs::read(dir.join(offer_rel)).unwrap();
                let product = c["product"].as_str().unwrap();
                let lane = c["lane"].as_str().unwrap();
                let (o, _) = verify_offer(&offer, &policy, product, lane, host_arch, now)?;
                if product == PRODUCT_MACOS_DESKTOP || product == PRODUCT_MACOS_JOURNAL {
                    let check_arch = host_arch.unwrap_or("aarch64");
                    let _ = crate::profile::validate_mac_offer_target(&o, check_arch)?;
                }
            }
            Ok(())
        });
        assert_expect(&name, expect, res, strict_code);
    }
    cases.len()
}

/// Optional external conformance fixture replay (`SOLPBC_CONFORMANCE_FIXTURE_ROOT`
/// pointing to a fixture directory containing `macos/vectors.json`, `windows/vectors.json`,
/// and `vectors/vectors.json`).
#[test]
fn replay_conformance_fixtures_when_env_set() {
    let Ok(root_str) = std::env::var("SOLPBC_CONFORMANCE_FIXTURE_ROOT") else {
        return;
    };
    let root = Path::new(&root_str);
    let mac_dir = root.join("macos");
    assert!(mac_dir.join("vectors.json").is_file(), "missing macos/vectors.json");

    let mac_count = replay_case_suite(&mac_dir, "macos", true);
    assert!(mac_count >= 24, "expected >= 24 macos verify cases, got {mac_count}");

    let doc: serde_json::Value =
        serde_json::from_slice(&fs::read(mac_dir.join("vectors.json")).unwrap()).unwrap();
    let byte_cases = doc["byte_cases"].as_array().unwrap();
    assert_eq!(byte_cases.len(), 11);
    let g3_bundle = fs::read(mac_dir.join("bundles/g3-macos.cbor")).unwrap();
    let root1 = Root::new(1, fs::read(mac_dir.join("keys/root-1.pub")).unwrap()).unwrap();
    let (_, g3_policy, _) = verify_bundle(&g3_bundle, &root1, 1_796_515_200).unwrap();
    for bc in byte_cases {
        let name = format!("macos/{}", bc["name"].as_str().unwrap());
        let expect = bc["expect"].as_str().unwrap();
        let arch = bc["arch"].as_str().unwrap();
        let product = bc["product"].as_str().unwrap();
        let path = bc["path"].as_str().unwrap();
        let offer = fs::read(mac_dir.join(bc["offer"].as_str().unwrap())).unwrap();
        let staged = fs::read(mac_dir.join(bc["staged"].as_str().unwrap())).unwrap();
        let res = verify_offer(&offer, &g3_policy, product, LANE_RELEASE, Some(arch), 1_796_515_200)
            .and_then(|(o, _)| {
                let t = crate::profile::validate_mac_offer_target(&o, arch)?;
                if t.path != path || t.length != staged.len() as u64 || t.sha256 != sha256(&staged) {
                    return crate::profile::refuse(STATUS_DIGEST_MISMATCH, "target-mismatch", "mismatch");
                }
                Ok(())
            });
        assert_expect(&name, expect, res, false);
    }

    let default_sparkle_pub = doc["sparkle"]["public_key"].as_str().unwrap();
    let sparkle_cases = doc["sparkle_cases"].as_array().unwrap();
    assert_eq!(sparkle_cases.len(), 5);
    for sc in sparkle_cases {
        let name = sc["name"].as_str().unwrap();
        let expect = sc["expect"].as_str().unwrap();
        let pub_b64 = sc
            .get("public_key")
            .and_then(|x| x.as_str())
            .unwrap_or(default_sparkle_pub);
        let sig_b64 = sc["ed_signature"].as_str().unwrap_or("");
        let staged = fs::read(mac_dir.join(sc["staged"].as_str().unwrap())).unwrap();
        let ok = decode_base64_strict(pub_b64.trim())
            .and_then(|p| <[u8; 32]>::try_from(p).ok())
            .zip(decode_base64_strict(sig_b64.trim()).and_then(|s| <[u8; 64]>::try_from(s).ok()))
            .is_some_and(|(p, s)| verify_ed25519(&p, &staged, &s));
        match expect {
            "accept" => assert!(ok, "sparkle case {name} expected accept"),
            "refuse" => assert!(!ok, "sparkle case {name} expected refuse"),
            other => panic!("unexpected expect {other} on {name}"),
        }
    }

    // Replay Windows conformance fixture when present.
    let win_dir = root.join("windows");
    if win_dir.join("vectors.json").is_file() {
        let win_count = replay_case_suite(&win_dir, "windows", true);
        assert!(win_count >= 20, "expected >= 20 windows verify cases, got {win_count}");
        let wdoc: serde_json::Value =
            serde_json::from_slice(&fs::read(win_dir.join("vectors.json")).unwrap()).unwrap();
        let g2_bundle = fs::read(win_dir.join("bundles/g2-windows.cbor")).unwrap();
        let wroot1 = Root::new(1, fs::read(win_dir.join("keys/root-1.pub")).unwrap()).unwrap();
        let (_, g2_policy, _) = verify_bundle(&g2_bundle, &wroot1, 1_796_515_200).unwrap();
        for bc in wdoc["byte_cases"].as_array().unwrap() {
            let name = format!("windows/{}", bc["name"].as_str().unwrap());
            let expect = bc["expect"].as_str().unwrap();
            let arch = bc["arch"].as_str().unwrap();
            let product = bc["product"].as_str().unwrap();
            let path = bc["path"].as_str().unwrap();
            let offer = fs::read(win_dir.join(bc["offer"].as_str().unwrap())).unwrap();
            let staged = fs::read(win_dir.join(bc["staged"].as_str().unwrap())).unwrap();
            let res = verify_offer(&offer, &g2_policy, product, LANE_RELEASE, Some(arch), 1_796_515_200)
                .and_then(|(o, _)| {
                    let matched = o.targets.iter().find(|t| {
                        t.path == path
                            && (t.arch == "any" || t.arch == arch)
                            && t.length == staged.len() as u64
                            && t.sha256 == sha256(&staged)
                    });
                    if matched.is_none() {
                        return crate::profile::refuse(STATUS_DIGEST_MISMATCH, "target-mismatch", "mismatch");
                    }
                    Ok(())
                });
            assert_expect(&name, expect, res, false);
        }
    }

    // Replay Linux conformance fixture when present.
    let lin_dir = root.join("vectors");
    if lin_dir.join("vectors.json").is_file() {
        let lin_count = replay_case_suite(&lin_dir, "linux", false);
        assert!(lin_count >= 36, "expected >= 36 linux verify cases, got {lin_count}");
        let ldoc: serde_json::Value =
            serde_json::from_slice(&fs::read(lin_dir.join("vectors.json")).unwrap()).unwrap();
        let g1_bundle = fs::read(lin_dir.join("bundles/g1.cbor")).unwrap();
        let lroot1 = Root::new(1, fs::read(lin_dir.join("keys/root-1.pub")).unwrap()).unwrap();
        let (_, g1_policy, _) = verify_bundle(&g1_bundle, &lroot1, 1_796_515_200).unwrap();
        for bc in ldoc["byte_cases"].as_array().unwrap() {
            let name = format!("linux/{}", bc["name"].as_str().unwrap());
            let expect = bc["expect"].as_str().unwrap();
            let path = bc["path"].as_str().unwrap();
            let offer = fs::read(lin_dir.join(bc["offer"].as_str().unwrap())).unwrap();
            let staged = fs::read(lin_dir.join(bc["staged"].as_str().unwrap())).unwrap();
            let res = verify_offer(&offer, &g1_policy, "solstone-linux-tree", LANE_RELEASE, None, 1_796_515_200)
                .and_then(|(o, _)| {
                    let want_sha = sha256(&staged);
                    let want_len = staged.len() as u64;
                    let matched = o.targets.iter().any(|t| t.path == path && t.length == want_len && t.sha256 == want_sha)
                        || o.advisories.iter().any(|a| a.path == path && a.length == want_len && a.sha256 == want_sha);
                    if !matched {
                        return crate::profile::refuse(STATUS_DIGEST_MISMATCH, "target-mismatch", "mismatch");
                    }
                    Ok(())
                });
            assert_expect(&name, expect, res, false);
        }
    }
}
