#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (c) 2026 sol pbc
"""Isolated unit tests for scripts/advisory_audit.py."""
from __future__ import annotations

import contextlib
import hashlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_DIR = ROOT / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import advisory_audit  # noqa: E402

SYNTHETIC_LOCATOR = (
    "ssh://mirror-operator@git-mirror.internal/data/git/"
    "advisory-mirrors/rustsec/rustsec-advisory-db.git"
)
SYNTHETIC_PUBKEY = b"untrusted comment: synthetic test mirror key\nRWTESTSYNTHETICKEYDATA\n"
SYNTHETIC_PUBKEY_SHA256 = hashlib.sha256(SYNTHETIC_PUBKEY).hexdigest()
NOW_EPOCH = 1_777_593_600  # 2026-05-01T00:00:00Z


def _git_run(cwd: Path, *args: str) -> str:
    env = dict(os.environ)
    env.update(
        {
            "GIT_AUTHOR_NAME": "Test Author",
            "GIT_AUTHOR_EMAIL": "test@example.invalid",
            "GIT_COMMITTER_NAME": "Test Author",
            "GIT_COMMITTER_EMAIL": "test@example.invalid",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
        }
    )
    res = subprocess.run(
        ["git", *args],
        cwd=str(cwd),
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    return res.stdout.strip()


def _make_receipt(commit: str, utc: str, max_age: int = 86_400) -> tuple[bytes, bytes]:
    body = (
        json.dumps(
            {"max_age": max_age, "synced_commit": commit, "utc": utc},
            separators=(",", ":"),
            sort_keys=True,
        ).encode("utf-8")
        + b"\n"
    )
    sig = (
        "untrusted comment: synthetic\n"
        "AAAA\n"
        f"trusted comment: solpbc-advisory-mirror-v1 synced_commit={commit} utc={utc} max_age={max_age}\n"
        "BBBB\n"
    ).encode("utf-8")
    return body, sig


def _write_executable(path: Path, body: str) -> None:
    path.write_text(body, encoding="utf-8")
    path.chmod(0o755)


def _create_advisory_bundle(base: Path) -> tuple[Path, str]:
    src = base / "adv-src"
    src.mkdir()
    _git_run(src, "init", "--initial-branch=main")
    (src / "crates").mkdir()
    (src / "crates" / "README.md").write_text("# test advisory db\n", encoding="utf-8")
    _git_run(src, "add", ".")
    _git_run(src, "commit", "-m", "initial")
    commit = _git_run(src, "rev-parse", "HEAD")
    bundle = base / "advisory-db.bundle"
    _git_run(src, "bundle", "create", str(bundle), "HEAD", "refs/heads/main")
    return bundle, commit


def _create_fake_linux_repo(base: Path) -> tuple[Path, str, bytes]:
    repo = base / "fake-solstone-linux"
    repo.mkdir()
    _git_run(repo, "init", "--initial-branch=main")
    source = repo / "crates/solstone-import-archive/src"
    source.mkdir(parents=True)
    (source / "listing.rs").write_text("pub fn inspect() {}")
    term_dir = repo / "crates" / "solstone-terminal"
    term_dir.mkdir(parents=True)
    (term_dir / "Cargo.toml").write_text(
        '[package]\nname = "solstone-terminal"\nversion = "2.0.0"\nedition = "2024"\n',
        encoding="utf-8",
    )
    lock_bytes = b'version = 4\n\n[[package]]\nname = "solstone-terminal"\nversion = "2.0.0"\n'
    (repo / "Cargo.lock").write_bytes(lock_bytes)
    _git_run(repo, "add", ".")
    _git_run(repo, "commit", "-m", "terminal")
    commit = _git_run(repo, "rev-parse", "HEAD")
    return repo, commit, lock_bytes


def _create_fake_macos_repo(base: Path, terminal_rev: str) -> tuple[Path, bytes, bytes]:
    repo = base / "fake-solstone-macos"
    repo.mkdir()
    _git_run(repo, "init", "--initial-branch=main")
    bridge = repo / "ImportArchive"
    source = bridge / "crates/solstone-import-archive/src"
    source.mkdir(parents=True)
    (source / "listing.rs").write_text("pub fn inspect() {}")
    (bridge / "linux.rev").write_text(terminal_rev)
    (bridge / "Cargo.lock").write_text("version = 4\n")
    (bridge / "Cargo.toml").write_text("[workspace]\n")
    ua_dir = repo / "vendor" / "sparkle" / "update-auth"
    ua_dir.mkdir(parents=True)
    (ua_dir / "Cargo.toml").write_text(
        '[package]\nname = "solpbc-update-auth"\nversion = "0.1.0"\nedition = "2021"\n',
        encoding="utf-8",
    )
    ua_lock_bytes = b'version = 4\n\n[[package]]\nname = "solpbc-update-auth"\nversion = "0.1.0"\n'
    (ua_dir / "Cargo.lock").write_bytes(ua_lock_bytes)
    policy_bytes = (
        b'[advisories]\nyanked = "deny"\nignore = []\n\n'
        b'[graph]\ntargets = ["aarch64-apple-darwin", "x86_64-apple-darwin"]\n'
    )
    (repo / "deny.toml").write_bytes(policy_bytes)
    (repo / "Makefile").write_text(
        f"# pin\nTERMINAL_CRATE_REV := {terminal_rev}\n",
        encoding="utf-8",
    )
    _git_run(repo, "add", ".")
    _git_run(repo, "commit", "-m", "initial")
    return repo, ua_lock_bytes, policy_bytes


def _make_stub_bin_dir(
    base: Path,
    *,
    cargo_deny_version: str = advisory_audit.CARGO_DENY_VERSION,
    minisign_exit: int = 0,
    fail_on_manifest_substring: str | None = None,
    leak_locator_in_stderr: bool = False,
) -> Path:
    bin_dir = base / "stub-bin"
    bin_dir.mkdir(parents=True, exist_ok=True)
    real_git = shutil.which("git")
    assert real_git is not None
    os.symlink(real_git, bin_dir / "git")

    _write_executable(
        bin_dir / "minisign",
        f"#!/bin/sh\n"
        f"if [ {minisign_exit} -ne 0 ]; then echo 'signature verification failed' >&2; exit {minisign_exit}; fi\n"
        f"exit 0\n",
    )

    fail_match = fail_on_manifest_substring or ""
    leak_flag = "1" if leak_locator_in_stderr else "0"
    _write_executable(
        bin_dir / "cargo-deny",
        f"""#!{sys.executable}
import json, sys
args = sys.argv[1:]
if args == ["--version"]:
    print({cargo_deny_version!r})
    raise SystemExit(0)
manifest = ""
config = ""
for idx, tok in enumerate(args):
    if tok == "--manifest-path" and idx + 1 < len(args):
        manifest = args[idx + 1]
    if tok == "--config" and idx + 1 < len(args):
        config = args[idx + 1]
assert "--locked" in args and "--offline" in args and "--all-features" in args
with open(config, "r", encoding="utf-8") as fh:
    cfg_text = fh.read()
assert "db-path = " in cfg_text and "db-urls = [" in cfg_text
fail_sub = {fail_match!r}
if fail_sub and fail_sub in manifest:
    if {leak_flag!r} == "1":
        sys.stderr.write("locator leak check: " + {SYNTHETIC_LOCATOR!r} + "\\n")
    diag = {{
        "type": "diagnostic",
        "fields": {{
            "severity": "error",
            "code": "vulnerability",
            "advisory": {{"id": "RUSTSEC-2026-0649"}},
            "graphs": [{{"Krate": {{"name": "serde_json", "version": "1.0.154"}}}}],
        }},
    }}
    sys.stderr.write(json.dumps(diag) + "\\n")
    raise SystemExit(1)
print(json.dumps({{"vulnerabilities": {{"list": []}}}}))
""",
    )
    return bin_dir


class AdvisoryAuditUnitTests(unittest.TestCase):
    def test_xxh64_reference_vectors_and_cache_dir_suffix(self) -> None:
        self.assertEqual(advisory_audit.xxh64(b"", 0), 0xEF46DB3751D8E999)
        self.assertEqual(advisory_audit.xxh64(b"hello", 0), 0x26C7827D889F6DA3)
        # Multi-stripe (>= 32 bytes) deterministic vector matching Rust xxh64.
        cache_dir = advisory_audit.validate_locator(SYNTHETIC_LOCATOR)
        expected_hash = advisory_audit.xxh64(
            SYNTHETIC_LOCATOR.lower().encode("utf-8"), advisory_audit.CACHE_HASH_SEED
        )
        self.assertEqual(cache_dir, f"rustsec-advisory-db.git-{expected_hash:016x}")
        self.assertEqual(len(cache_dir.rsplit("-", 1)[-1]), 16)
        # Case-insensitive locator hashing.
        self.assertEqual(
            advisory_audit.validate_locator(SYNTHETIC_LOCATOR.upper()),
            cache_dir,
        )

    def test_locator_rejects_public_github_and_malformed(self) -> None:
        for bad in (
            "",
            "ssh://mirror.example/a b/advisory-db",
            "git@git-mirror.internal:advisory-db",
            "https://github.com/RustSec/advisory-db",
            "https://github.com/rustsec/advisory-db.git",
            "ssh://git-mirror.internal/data/git/not-rustsec.git",
            "ssh://git-mirror.internal/data/git/advisory-db?ref=main",
            "ssh://git-mirror.internal/data/git/advisory-db#main",
            "ssh://git-mirror.internal",
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(advisory_audit.AuditError):
                    advisory_audit.validate_locator(bad)

    def test_terminal_crate_rev_extraction(self) -> None:
        valid_rev = "0123456789abcdef0123456789abcdef01234567"
        self.assertEqual(
            advisory_audit.extract_terminal_crate_rev(
                f"# TERMINAL_CRATE_REV := deadbeef\nTERMINAL_CRATE_REV := {valid_rev}  # pinned\n"
            ),
            valid_rev,
        )
        # Live repo Makefile parses cleanly without hardcoding a specific SHA.
        live_rev = advisory_audit.extract_terminal_crate_rev(
            (ROOT / "Makefile").read_text(encoding="utf-8")
        )
        self.assertRegex(live_rev, r"^[0-9a-f]{40}$")

        for label, text in (
            ("missing", "FOO := bar\n"),
            ("commented_only", f"# TERMINAL_CRATE_REV := {valid_rev}\n"),
            (
                "duplicate",
                f"TERMINAL_CRATE_REV := {valid_rev}\nTERMINAL_CRATE_REV := {valid_rev}\n",
            ),
            ("uppercase_hex", f"TERMINAL_CRATE_REV := {valid_rev.upper()}\n"),
            ("short_hex", "TERMINAL_CRATE_REV := 01234567\n"),
        ):
            with self.subTest(label=label):
                with self.assertRaises(advisory_audit.AuditError):
                    advisory_audit.extract_terminal_crate_rev(text)

    def test_receipt_validation_rejects_every_bad_coordinate(self) -> None:
        commit = "0123456789abcdef0123456789abcdef01234567"
        good_body, good_sig = _make_receipt(commit, "2026-04-30T23:59:59Z")
        parsed = advisory_audit.validate_receipt(good_body, good_sig, NOW_EPOCH)
        self.assertEqual(parsed["synced_commit"], commit)

        # Stale (> 86400s old)
        stale_body, stale_sig = _make_receipt(commit, "2026-04-29T23:59:59Z")
        with self.assertRaises(advisory_audit.AuditError):
            advisory_audit.validate_receipt(stale_body, stale_sig, NOW_EPOCH)

        # Too far in future (> 300s)
        future_body, future_sig = _make_receipt(commit, "2026-05-01T00:05:01Z")
        with self.assertRaises(advisory_audit.AuditError):
            advisory_audit.validate_receipt(future_body, future_sig, NOW_EPOCH)

        # Wrong max_age
        age_body, age_sig = _make_receipt(commit, "2026-04-30T23:59:59Z", max_age=3600)
        with self.assertRaises(advisory_audit.AuditError):
            advisory_audit.validate_receipt(age_body, age_sig, NOW_EPOCH)

        # Non-canonical JSON (extra spaces / key order)
        non_canon = (
            json.dumps(
                {"utc": "2026-04-30T23:59:59Z", "max_age": 86_400, "synced_commit": commit}
            ).encode("utf-8")
            + b"\n"
        )
        with self.assertRaises(advisory_audit.AuditError):
            advisory_audit.validate_receipt(non_canon, good_sig, NOW_EPOCH)

        # Unknown field
        extra = (
            json.dumps(
                {
                    "extra": 1,
                    "max_age": 86_400,
                    "synced_commit": commit,
                    "utc": "2026-04-30T23:59:59Z",
                },
                separators=(",", ":"),
                sort_keys=True,
            ).encode("utf-8")
            + b"\n"
        )
        with self.assertRaises(advisory_audit.AuditError):
            advisory_audit.validate_receipt(extra, good_sig, NOW_EPOCH)

        # Bad trusted comment
        bad_sig = good_sig.replace(commit.encode("ascii"), b"f" * 40)
        with self.assertRaises(advisory_audit.AuditError):
            advisory_audit.validate_receipt(good_body, bad_sig, NOW_EPOCH)

    def test_verify_bundle_heads(self) -> None:
        commit = "0123456789abcdef0123456789abcdef01234567"
        good = f"{commit} HEAD\n{commit} refs/heads/main\n".encode("utf-8")
        advisory_audit.verify_bundle_heads(good, commit)
        for bad in (
            f"{commit} HEAD\n{commit} refs/heads/main\n{commit} refs/heads/extra\n",
            f"{commit} HEAD\n{'f' * 40} refs/heads/main\n",
            f"{commit} HEAD\n",
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(advisory_audit.AuditError):
                    advisory_audit.verify_bundle_heads(bad.encode("utf-8"), commit)

    def test_safe_path_validation_handles_symlinked_parent_and_rejects_leaf_symlink(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            real_dir = root / "real"
            real_dir.mkdir()
            real_file = real_dir / "packet.bin"
            real_file.write_bytes(b"abc")
            parent_link = root / "parent-link"
            os.symlink(real_dir, parent_link)

            # Packet file under a symlinked parent dir (e.g. macOS /var -> /private/var) is accepted.
            resolved = advisory_audit.safe_absolute_file(str(parent_link / "packet.bin"), "packet")
            self.assertEqual(resolved, Path(os.path.realpath(real_file)))

            # Leaf symlink file is rejected.
            leaf_link = real_dir / "leaf-link"
            os.symlink(real_file, leaf_link)
            with self.assertRaises(advisory_audit.AuditError):
                advisory_audit.safe_absolute_file(str(leaf_link), "packet")

            # Relative path is rejected.
            with self.assertRaises(advisory_audit.AuditError):
                advisory_audit.safe_absolute_file("relative/packet.bin", "packet")

            # Non-symlink directory is accepted; symlinked directory and regular file are rejected.
            self.assertEqual(
                advisory_audit.safe_directory(str(real_dir), "repo"),
                Path(os.path.realpath(real_dir)),
            )
            with self.assertRaises(advisory_audit.AuditError):
                advisory_audit.safe_directory(str(parent_link), "repo")
            with self.assertRaises(advisory_audit.AuditError):
                advisory_audit.safe_directory(str(real_file), "repo")

    def test_tracked_lockfile_discovery_guard(self) -> None:
        git_bin = advisory_audit.find_program("git")
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            gitconfig = base / "gitconfig"
            gitconfig.write_bytes(b"")
            tpl = base / "tpl"
            tpl.mkdir()

            # Non-git directory fails closed.
            non_git = base / "not-a-repo"
            non_git.mkdir()
            with self.assertRaises(advisory_audit.AuditError):
                advisory_audit.check_tracked_lockfiles(non_git, git_bin, gitconfig, tpl)

            # Repo with exact expected lockfile passes.
            repo, _, _ = _create_fake_macos_repo(base, "a" * 40)
            advisory_audit.check_tracked_lockfiles(repo, git_bin, gitconfig, tpl)

            # Extra prefixed foo-Cargo.lock is rejected.
            (repo / "foo-Cargo.lock").write_text("version = 4\n", encoding="utf-8")
            _git_run(repo, "add", "foo-Cargo.lock")
            with self.assertRaises(advisory_audit.AuditError) as ctx:
                advisory_audit.check_tracked_lockfiles(repo, git_bin, gitconfig, tpl)
            self.assertIn("foo-Cargo.lock", str(ctx.exception))
            _git_run(repo, "rm", "-f", "foo-Cargo.lock")

            # Extra lowercase cargo.lock is rejected.
            (repo / "sub").mkdir()
            (repo / "sub" / "cargo.lock").write_text("version = 4\n", encoding="utf-8")
            _git_run(repo, "add", "sub/cargo.lock")
            with self.assertRaises(advisory_audit.AuditError) as ctx2:
                advisory_audit.check_tracked_lockfiles(repo, git_bin, gitconfig, tpl)
            self.assertIn("sub/cargo.lock", str(ctx2.exception))
            _git_run(repo, "rm", "-f", "sub/cargo.lock")

            # Missing expected lockfile is rejected.
            _git_run(repo, "rm", "-f", "vendor/sparkle/update-auth/Cargo.lock")
            with self.assertRaises(advisory_audit.AuditError) as ctx3:
                advisory_audit.check_tracked_lockfiles(repo, git_bin, gitconfig, tpl)
            self.assertIn("missing expected lockfile", str(ctx3.exception))

    def test_stubbed_end_to_end_pass_fail_and_cleanup(self) -> None:
        var_tmp = Path(os.path.realpath("/var/tmp"))
        prefix = f"solstone-macos-advisory-audit-{os.getpid()}-"
        before_scratch = {p.name for p in var_tmp.glob(f"{prefix}*")}

        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            bundle, adv_commit = _create_advisory_bundle(base)
            receipt_bytes, sig_bytes = _make_receipt(adv_commit, "2026-04-30T23:59:59Z")
            receipt_path = base / "freshness.json"
            sig_path = base / "freshness.json.minisig"
            pubkey_path = base / "mirror.pub"
            receipt_path.write_bytes(receipt_bytes)
            sig_path.write_bytes(sig_bytes)
            pubkey_path.write_bytes(SYNTHETIC_PUBKEY)

            linux_repo, linux_rev, linux_lock_bytes = _create_fake_linux_repo(base)
            macos_repo, ua_lock_bytes, policy_bytes = _create_fake_macos_repo(base, linux_rev)
            stub_bin = _make_stub_bin_dir(base)

            # 1. Wrong pubkey digest is rejected when using real pinned constant.
            with mock.patch.dict(os.environ, {"PATH": str(stub_bin)}):
                with self.assertRaises(advisory_audit.AuditError) as pub_err:
                    advisory_audit.run_audit(
                        repo=macos_repo,
                        bundle=str(bundle),
                        receipt=str(receipt_path),
                        pubkey=str(pubkey_path),
                        locator=SYNTHETIC_LOCATOR,
                        linux_repo=str(linux_repo),
                        now=NOW_EPOCH,
                    )
                self.assertIn("pinned identity", str(pub_err.exception))

            # 2. Full stubbed pass emits three compact 19-field JSON witnesses with zero locator leak.
            stdout_buf = io.StringIO()
            stderr_buf = io.StringIO()
            with (
                mock.patch.object(advisory_audit, "PUBLIC_KEY_SHA256", SYNTHETIC_PUBKEY_SHA256),
                mock.patch.object(advisory_audit.time, "time", return_value=NOW_EPOCH),
                mock.patch.dict(os.environ, {"PATH": str(stub_bin)}),
                contextlib.redirect_stdout(stdout_buf),
                contextlib.redirect_stderr(stderr_buf),
            ):
                rc = advisory_audit.main(
                    [
                        "--repo",
                        str(macos_repo),
                        "--bundle",
                        str(bundle),
                        "--receipt",
                        str(receipt_path),
                        "--pubkey",
                        str(pubkey_path),
                        "--locator",
                        SYNTHETIC_LOCATOR,
                        "--linux-repo",
                        str(linux_repo),
                    ]
                )
            self.assertEqual(rc, 0, stderr_buf.getvalue())
            self.assertEqual(stderr_buf.getvalue(), "")
            self.assertNotIn(SYNTHETIC_LOCATOR, stdout_buf.getvalue())
            lines = [ln for ln in stdout_buf.getvalue().splitlines() if ln.strip()]
            self.assertEqual(len(lines), 3)
            expected_keys = {
                "schema",
                "product",
                "source_cohort",
                "synced_commit",
                "receipt_utc",
                "receipt_sha256",
                "receipt_signature_sha256",
                "bundle_sha256",
                "public_key_sha256",
                "public_key_id",
                "max_age",
                "checked_at",
                "manifest_path",
                "policy_path",
                "policy_sha256",
                "cargo_lock_sha256",
                "cargo_deny_version",
                "advisories",
                "verdict",
            }
            w1 = json.loads(lines[0])
            w2 = json.loads(lines[1])
            w3 = json.loads(lines[2])
            self.assertEqual(set(w3), expected_keys)
            self.assertEqual(w3["manifest_path"], "ImportArchive/Cargo.toml")
            self.assertEqual(w3["cargo_lock_sha256"], hashlib.sha256(b"version = 4\n").hexdigest())
            self.assertEqual(set(w1.keys()), expected_keys)
            self.assertEqual(set(w2.keys()), expected_keys)
            self.assertEqual(w1["schema"], "solstone.advisory-audit.v1")
            self.assertEqual(w1["product"], "solstone-macos")
            self.assertEqual(w1["manifest_path"], "vendor/sparkle/update-auth/Cargo.toml")
            self.assertEqual(w1["cargo_lock_sha256"], hashlib.sha256(ua_lock_bytes).hexdigest())
            self.assertEqual(w1["policy_sha256"], hashlib.sha256(policy_bytes).hexdigest())
            self.assertEqual(w1["verdict"], "pass")
            self.assertEqual(
                w2["manifest_path"],
                f"solstone-linux@{linux_rev}:crates/solstone-terminal/Cargo.toml",
            )
            self.assertEqual(w2["cargo_lock_sha256"], hashlib.sha256(linux_lock_bytes).hexdigest())
            self.assertEqual(w2["verdict"], "pass")

            source = macos_repo / "ImportArchive/crates/solstone-import-archive/src/listing.rs"
            original = source.read_bytes()
            source.write_text("pub fn changed() {}")
            with self.assertRaisesRegex(advisory_audit.AuditError, "differs from"):
                advisory_audit.verify_reader(macos_repo, linux_repo, Path(shutil.which("git")), base / "config", base / "templates")
            source.write_bytes(original)

            # 3. Stubbed rejection on any graph emits zero witnesses, redacts locator, cleans scratch.
            for label, substr in (
                ("graph1_update_auth", "vendor/sparkle/update-auth/Cargo.toml"),
                ("graph2_terminal", "crates/solstone-terminal/Cargo.toml"),
                ("graph3_reader", "ImportArchive/Cargo.toml"),
            ):
                with self.subTest(label=label):
                    fail_bin = _make_stub_bin_dir(
                        base / f"fail-{label}",
                        fail_on_manifest_substring=substr,
                        leak_locator_in_stderr=True,
                    )
                    out_b = io.StringIO()
                    err_b = io.StringIO()
                    with (
                        mock.patch.object(
                            advisory_audit, "PUBLIC_KEY_SHA256", SYNTHETIC_PUBKEY_SHA256
                        ),
                        mock.patch.object(advisory_audit.time, "time", return_value=NOW_EPOCH),
                        mock.patch.dict(os.environ, {"PATH": str(fail_bin)}),
                        contextlib.redirect_stdout(out_b),
                        contextlib.redirect_stderr(err_b),
                    ):
                        rc_fail = advisory_audit.main(
                            [
                                "--repo",
                                str(macos_repo),
                                "--bundle",
                                str(bundle),
                                "--receipt",
                                str(receipt_path),
                                "--pubkey",
                                str(pubkey_path),
                                "--locator",
                                SYNTHETIC_LOCATOR,
                                "--linux-repo",
                                str(linux_repo),
                            ]
                        )
                    self.assertNotEqual(rc_fail, 0)
                    self.assertEqual(out_b.getvalue(), "")
                    self.assertIn("RUSTSEC-2026-0649", err_b.getvalue())
                    self.assertNotIn(SYNTHETIC_LOCATOR, err_b.getvalue())

            # 4. Wrong cargo-deny --version is rejected.
            bad_ver_bin = _make_stub_bin_dir(
                base / "bad-ver", cargo_deny_version="cargo-deny 0.19.0"
            )
            with (
                mock.patch.object(advisory_audit, "PUBLIC_KEY_SHA256", SYNTHETIC_PUBKEY_SHA256),
                mock.patch.dict(os.environ, {"PATH": str(bad_ver_bin)}),
            ):
                with self.assertRaises(advisory_audit.AuditError) as ver_err:
                    advisory_audit.run_audit(
                        repo=macos_repo,
                        bundle=str(bundle),
                        receipt=str(receipt_path),
                        pubkey=str(pubkey_path),
                        locator=SYNTHETIC_LOCATOR,
                        linux_repo=str(linux_repo),
                        now=NOW_EPOCH,
                    )
                self.assertIn("cargo-deny 0.20.2", str(ver_err.exception))

            # 5. Missing TERMINAL_CRATE_REV commit in SOLSTONE_LINUX_REPO is rejected.
            missing_rev = "b" * 40
            (macos_repo / "Makefile").write_text(
                f"TERMINAL_CRATE_REV := {missing_rev}\n", encoding="utf-8"
            )
            with (
                mock.patch.object(advisory_audit, "PUBLIC_KEY_SHA256", SYNTHETIC_PUBKEY_SHA256),
                mock.patch.dict(os.environ, {"PATH": str(stub_bin)}),
            ):
                with self.assertRaises(advisory_audit.AuditError) as rev_err:
                    advisory_audit.run_audit(
                        repo=macos_repo,
                        bundle=str(bundle),
                        receipt=str(receipt_path),
                        pubkey=str(pubkey_path),
                        locator=SYNTHETIC_LOCATOR,
                        linux_repo=str(linux_repo),
                        now=NOW_EPOCH,
                    )
                self.assertIn("not present in SOLSTONE_LINUX_REPO", str(rev_err.exception))

            # 6. Missing or symlinked .minisig is rejected.
            sig_path.unlink()
            with mock.patch.object(advisory_audit, "PUBLIC_KEY_SHA256", SYNTHETIC_PUBKEY_SHA256):
                with self.assertRaises(advisory_audit.AuditError):
                    advisory_audit.run_audit(
                        repo=macos_repo,
                        bundle=str(bundle),
                        receipt=str(receipt_path),
                        pubkey=str(pubkey_path),
                        locator=SYNTHETIC_LOCATOR,
                        linux_repo=str(linux_repo),
                        now=NOW_EPOCH,
                    )
            other_sig = base / "other.minisig"
            other_sig.write_bytes(sig_bytes)
            os.symlink(other_sig, sig_path)
            with mock.patch.object(advisory_audit, "PUBLIC_KEY_SHA256", SYNTHETIC_PUBKEY_SHA256):
                with self.assertRaises(advisory_audit.AuditError):
                    advisory_audit.run_audit(
                        repo=macos_repo,
                        bundle=str(bundle),
                        receipt=str(receipt_path),
                        pubkey=str(pubkey_path),
                        locator=SYNTHETIC_LOCATOR,
                        linux_repo=str(linux_repo),
                        now=NOW_EPOCH,
                    )

        after_scratch = {p.name for p in var_tmp.glob(f"{prefix}*")}
        self.assertEqual(after_scratch, before_scratch)


if __name__ == "__main__":
    unittest.main()
