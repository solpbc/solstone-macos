#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (c) 2026 sol pbc
"""Authenticated, mirror-bound, offline cargo-deny audit for solstone-macos.

Audits every tracked Rust lockfile in solstone-macos (the update verifier and import bridge)
and the pinned solstone-terminal revision from solpbc/solstone-linux (TERMINAL_CRATE_REV in
Makefile) against one signed RustSec advisory mirror packet, emitting one compact
solstone.advisory-audit.v1 JSON witness per graph on stdout.
"""
from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import re
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Set, Tuple

SCHEMA = "solstone.advisory-audit.v1"
PRODUCT = "solstone-macos"
SOURCE_COHORT = "sol-controlled-rustsec-mirror-v1"
CARGO_DENY_VERSION = "cargo-deny 0.20.2"
PUBLIC_KEY_SHA256 = "c9fb713fe57791afbdebddde7b334e950ce1efcc167d49daf4cc1cbd930bb122"
PUBLIC_KEY_ID = "5FCC81CD3DE12315"
RECEIPT_MAX_AGE = 86_400
FUTURE_TOLERANCE = 300
CACHE_HASH_SEED = 0xCA80DE71

POLICY_REL_PATH = "deny.toml"
UPDATE_AUTH_MANIFEST_REL = "vendor/sparkle/update-auth/Cargo.toml"
UPDATE_AUTH_LOCK_REL = "vendor/sparkle/update-auth/Cargo.lock"
READER_MANIFEST = "ImportArchive/Cargo.toml"
READER_LOCK = "ImportArchive/Cargo.lock"
EXPECTED_LOCKFILES = frozenset({UPDATE_AUTH_LOCK_REL, READER_LOCK})
TERMINAL_MANIFEST_REL = "crates/solstone-terminal/Cargo.toml"

_MASK64 = (1 << 64) - 1
_P1 = 11_400_714_785_074_694_791
_P2 = 14_029_467_366_897_019_727
_P3 = 1_609_587_929_392_839_161
_P4 = 9_650_029_242_287_828_579
_P5 = 2_870_177_450_012_600_261

_LOWER_HEX_40 = re.compile(r"^[0-9a-f]{40}$")
_UTC_RE = re.compile(r"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})Z$")
_TERMINAL_REV_ASSIGN_RE = re.compile(r"^\s*TERMINAL_CRATE_REV\s*(?::=|\?=|=)\s*(.*)$")


class AuditError(RuntimeError):
    """Fail-closed audit error."""


def _rotl64(val: int, bits: int) -> int:
    val &= _MASK64
    return ((val << bits) | (val >> (64 - bits))) & _MASK64


def xxh64(data: bytes, seed: int) -> int:
    """Pure-Python XXH64 matching cargo-deny / tame-index advisory DB cache hashing."""
    length = len(data)
    offset = 0

    def _round(acc: int, lane: int) -> int:
        acc = (acc + (lane * _P2)) & _MASK64
        acc = _rotl64(acc, 31)
        return (acc * _P1) & _MASK64

    def _merge(acc: int, lane: int) -> int:
        acc ^= _round(0, lane)
        return ((acc * _P1) + _P4) & _MASK64

    if length >= 32:
        v1 = (seed + _P1 + _P2) & _MASK64
        v2 = (seed + _P2) & _MASK64
        v3 = seed & _MASK64
        v4 = (seed - _P1) & _MASK64
        while offset <= length - 32:
            l1, l2, l3, l4 = struct.unpack_from("<4Q", data, offset)
            v1 = _round(v1, l1)
            v2 = _round(v2, l2)
            v3 = _round(v3, l3)
            v4 = _round(v4, l4)
            offset += 32
        h = (
            _rotl64(v1, 1)
            + _rotl64(v2, 7)
            + _rotl64(v3, 12)
            + _rotl64(v4, 18)
        ) & _MASK64
        h = _merge(h, v1)
        h = _merge(h, v2)
        h = _merge(h, v3)
        h = _merge(h, v4)
    else:
        h = (seed + _P5) & _MASK64

    h = (h + length) & _MASK64

    while offset + 8 <= length:
        (lane,) = struct.unpack_from("<Q", data, offset)
        h ^= _round(0, lane)
        h = ((_rotl64(h, 27) * _P1) + _P4) & _MASK64
        offset += 8

    if offset + 4 <= length:
        (lane32,) = struct.unpack_from("<I", data, offset)
        h ^= (lane32 * _P1) & _MASK64
        h = ((_rotl64(h, 23) * _P2) + _P3) & _MASK64
        offset += 4

    while offset < length:
        h ^= (data[offset] * _P5) & _MASK64
        h = (_rotl64(h, 11) * _P1) & _MASK64
        offset += 1

    h ^= h >> 33
    h = (h * _P2) & _MASK64
    h ^= h >> 29
    h = (h * _P3) & _MASK64
    h ^= h >> 32
    return h


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def redact_locator(text: str, locator: Optional[str]) -> str:
    if not locator:
        return text
    out = text.replace(locator, "<redacted-locator>")
    lower_loc = locator.lower()
    if lower_loc != locator:
        out = out.replace(lower_loc, "<redacted-locator>")
    return out


def validate_locator(locator: str) -> str:
    if not locator or any(ch.isspace() for ch in locator):
        raise AuditError("advisory mirror locator is empty or contains whitespace")
    lower = locator.lower()
    if "github.com/rustsec/advisory-db" in lower:
        raise AuditError("public RustSec GitHub locator is forbidden")
    if lower.startswith("ssh://"):
        rest = lower[len("ssh://") :]
    elif lower.startswith("https://"):
        rest = lower[len("https://") :]
    else:
        raise AuditError("advisory mirror locator must use ssh:// or https://")
    if "/" not in rest:
        raise AuditError("advisory mirror locator has no repository path")
    authority, path = rest.split("/", 1)
    if not authority or not path or "?" in path or "#" in path:
        raise AuditError("advisory mirror locator is malformed")
    terminal = path.rsplit("/", 1)[-1]
    if terminal not in ("advisory-db", "rustsec-advisory-db.git"):
        raise AuditError(
            "advisory mirror locator must end in advisory-db or rustsec-advisory-db.git"
        )
    digest = xxh64(lower.encode("utf-8"), CACHE_HASH_SEED)
    return f"{terminal}-{digest:016x}"


def safe_absolute_file(raw_path: str, label: str) -> Path:
    path = Path(raw_path)
    if not path.is_absolute():
        raise AuditError(f"{label} path must be absolute")
    try:
        st = os.lstat(path)
    except OSError as exc:
        raise AuditError(f"read {label} metadata: {exc}") from exc
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise AuditError(f"{label} is not one regular non-link file")
    return Path(os.path.realpath(path))


def safe_directory(raw_path: str, label: str) -> Path:
    if not raw_path:
        raise AuditError(f"{label} path is required")
    path = Path(raw_path)
    try:
        st = os.lstat(path)
    except OSError as exc:
        raise AuditError(f"read {label} metadata: {exc}") from exc
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        raise AuditError(f"{label} is not a non-symlink directory")
    return Path(os.path.realpath(path))


def parse_utc(text: str) -> int:
    m = _UTC_RE.match(text)
    if not m:
        raise AuditError("freshness receipt utc must be canonical UTC seconds")
    year, month, day, hour, minute, second = (int(x) for x in m.groups())
    try:
        dt = datetime.datetime(
            year, month, day, hour, minute, second, tzinfo=datetime.timezone.utc
        )
    except ValueError as exc:
        raise AuditError("freshness receipt utc is not a valid calendar instant") from exc
    return int(dt.timestamp())


def format_utc(epoch: int) -> str:
    return datetime.datetime.fromtimestamp(epoch, tz=datetime.timezone.utc).strftime(
        "%Y-%m-%dT%H:%M:%SZ"
    )


def validate_receipt(
    receipt_bytes: bytes, signature_bytes: bytes, now: int
) -> Dict[str, Any]:
    try:
        parsed = json.loads(receipt_bytes.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise AuditError(f"freshness receipt is malformed: {exc}") from exc
    if not isinstance(parsed, dict):
        raise AuditError("freshness receipt must be a JSON object")
    expected_keys = {"max_age", "synced_commit", "utc"}
    if set(parsed.keys()) != expected_keys:
        raise AuditError("freshness receipt keys must be exactly max_age, synced_commit, utc")

    max_age = parsed["max_age"]
    synced_commit = parsed["synced_commit"]
    utc = parsed["utc"]
    if type(max_age) is not int or max_age != RECEIPT_MAX_AGE:
        raise AuditError(f"freshness receipt max_age must be {RECEIPT_MAX_AGE}")
    if not isinstance(synced_commit, str) or not _LOWER_HEX_40.match(synced_commit):
        raise AuditError(
            "freshness receipt commit must be one full lowercase Git object id"
        )
    if not isinstance(utc, str):
        raise AuditError("freshness receipt utc must be a string")

    receipt_time = parse_utc(utc)
    if receipt_time > now + FUTURE_TOLERANCE:
        raise AuditError("freshness receipt is too far in the future")
    if now - receipt_time > RECEIPT_MAX_AGE:
        raise AuditError("freshness receipt is stale")

    canonical = (
        json.dumps(
            {"max_age": max_age, "synced_commit": synced_commit, "utc": utc},
            separators=(",", ":"),
            sort_keys=True,
        ).encode("utf-8")
        + b"\n"
    )
    if receipt_bytes != canonical:
        raise AuditError("freshness receipt body is not canonical JSON")

    try:
        sig_text = signature_bytes.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise AuditError("freshness receipt signature is not UTF-8") from exc
    trusted = (
        f"trusted comment: solpbc-advisory-mirror-v1 "
        f"synced_commit={synced_commit} utc={utc} max_age={max_age}"
    )
    comments = [
        line for line in sig_text.splitlines() if line.startswith("trusted comment:")
    ]
    if comments != [trusted]:
        raise AuditError("freshness receipt trusted comment is not canonical")

    return {"max_age": max_age, "synced_commit": synced_commit, "utc": utc}


def verify_bundle_heads(stdout_bytes: bytes, synced_commit: str) -> None:
    try:
        text = stdout_bytes.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise AuditError("advisory bundle heads are not UTF-8") from exc
    heads: Set[str] = set()
    for line in text.splitlines():
        if " " not in line:
            raise AuditError("advisory bundle head row is malformed")
        oid, name = line.split(" ", 1)
        if oid != synced_commit or any(ch.isspace() for ch in name) or name in heads:
            raise AuditError("advisory bundle heads do not match the signed commit")
        heads.add(name)
    if heads != {"HEAD", "refs/heads/main"}:
        raise AuditError(
            "advisory bundle must advertise exactly signed HEAD and refs/heads/main"
        )


def find_program(name: str, env_path: Optional[str] = None) -> Path:
    search = env_path if env_path is not None else os.environ.get("PATH", "")
    if not search:
        raise AuditError(f"PATH is unavailable for {name}")
    for directory in search.split(os.pathsep):
        if not directory:
            continue
        candidate = Path(directory) / name
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return Path(os.path.realpath(candidate))
    raise AuditError(f"required audit program is unavailable: {name}")


def clean_env(extra: Optional[Dict[str, str]] = None) -> Dict[str, str]:
    env: Dict[str, str] = {"LC_ALL": "C"}
    for key in ("PATH", "HOME", "CARGO_HOME", "RUSTUP_HOME"):
        val = os.environ.get(key)
        if val is not None:
            env[key] = val
    if extra:
        env.update(extra)
    return env


def run_clean(
    program: Path,
    cwd: Path,
    args: Sequence[str],
    extra_env: Optional[Dict[str, str]] = None,
) -> subprocess.CompletedProcess:
    if not program.is_absolute():
        raise AuditError("audit child program is not absolute")
    try:
        return subprocess.run(
            [str(program), *args],
            cwd=str(cwd),
            env=clean_env(extra_env),
            capture_output=True,
            check=False,
        )
    except OSError as exc:
        raise AuditError(f"launch {program.name}: {exc}") from exc


def run_git(
    git_bin: Path,
    cwd: Path,
    args: Sequence[str],
    gitconfig: Path,
    template_root: Path,
    label: str,
    locator: Optional[str] = None,
) -> subprocess.CompletedProcess:
    res = run_clean(
        git_bin,
        cwd,
        args,
        extra_env={
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": str(gitconfig),
            "GIT_CONFIG_COUNT": "0",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_ALLOW_PROTOCOL": "file",
            "GIT_PROTOCOL_FROM_USER": "0",
            "GIT_TEMPLATE_DIR": str(template_root),
        },
    )
    if res.returncode != 0:
        detail = compact_text(res.stderr, locator)
        raise AuditError(f"{label} failed: {detail}")
    return res


def compact_text(raw: bytes, locator: Optional[str] = None) -> str:
    text = raw.decode("utf-8", errors="replace").strip()
    text = redact_locator(text, locator)
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    return " | ".join(lines[:10]) if lines else "(no output)"


def strict_line(raw: bytes) -> Optional[str]:
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        return None
    lines = text.splitlines()
    if len(lines) != 1:
        return None
    return lines[0].strip()


def extract_terminal_crate_rev(makefile_text: str) -> str:
    matches: List[str] = []
    for raw_line in makefile_text.splitlines():
        stripped = raw_line.lstrip()
        if not stripped or stripped.startswith("#"):
            continue
        m = _TERMINAL_REV_ASSIGN_RE.match(raw_line)
        if not m:
            continue
        val = m.group(1).split("#", 1)[0].strip()
        matches.append(val)
    if len(matches) == 0:
        raise AuditError("Makefile has no uncommented TERMINAL_CRATE_REV assignment")
    if len(matches) > 1:
        raise AuditError(
            f"Makefile has {len(matches)} TERMINAL_CRATE_REV assignments; expected exactly 1"
        )
    rev = matches[0]
    if not _LOWER_HEX_40.match(rev):
        raise AuditError(
            f"TERMINAL_CRATE_REV must be one full lowercase 40-hex commit id, got {rev!r}"
        )
    return rev


def check_tracked_lockfiles(
    repo: Path,
    git_bin: Path,
    gitconfig: Path,
    template_root: Path,
    expected: Set[str] = set(EXPECTED_LOCKFILES),
) -> None:
    inside = run_clean(
        git_bin,
        repo,
        ["rev-parse", "--is-inside-work-tree"],
        extra_env={
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": str(gitconfig),
            "GIT_CONFIG_COUNT": "0",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_ALLOW_PROTOCOL": "file",
            "GIT_PROTOCOL_FROM_USER": "0",
            "GIT_TEMPLATE_DIR": str(template_root),
        },
    )
    if inside.returncode != 0 or strict_line(inside.stdout) != "true":
        raise AuditError("repository is not inside a Git work tree; refusing lockfile census")
    listed = run_git(
        git_bin,
        repo,
        ["ls-files", "-z"],
        gitconfig,
        template_root,
        "list tracked repository files",
    )
    tracked_locks: Set[str] = set()
    for raw_entry in listed.stdout.split(b"\0"):
        if not raw_entry:
            continue
        rel = raw_entry.decode("utf-8", errors="surrogateescape")
        base = rel.rsplit("/", 1)[-1].lower()
        if base.endswith("cargo.lock"):
            tracked_locks.add(rel)
    unexpected = sorted(tracked_locks - expected)
    missing = sorted(expected - tracked_locks)
    if unexpected or missing:
        parts: List[str] = []
        if unexpected:
            parts.append(f"unexpected tracked lockfile(s): {', '.join(unexpected)}")
        if missing:
            parts.append(f"missing expected lockfile(s): {', '.join(missing)}")
        raise AuditError("tracked lockfile inventory mismatch: " + "; ".join(parts))


def materialize_config(
    policy_text: str, destination: Path, database_root: Path, locator: str
) -> None:
    header = "[advisories]\n"
    if header not in policy_text:
        raise AuditError("audit policy has no [advisories] table")
    insertion = (
        f"{header}"
        f"db-path = {json.dumps(str(database_root))}\n"
        f"db-urls = [{json.dumps(locator)}]\n"
    )
    rendered = policy_text.replace(header, insertion, 1)
    with open(destination, "xb") as fh:
        fh.write(rendered.encode("utf-8"))


def _collect_advisories(value: Any, findings: Dict[str, Set[Tuple[str, str]]]) -> None:
    if isinstance(value, dict):
        advisory = value.get("advisory")
        package = value.get("package")
        if isinstance(advisory, dict) and isinstance(package, dict):
            adv_id = advisory.get("id")
            pkg_name = package.get("name")
            pkg_ver = package.get("version")
            if (
                isinstance(adv_id, str)
                and isinstance(pkg_name, str)
                and isinstance(pkg_ver, str)
            ):
                findings.setdefault(adv_id, set()).add((pkg_name, pkg_ver))
        for child in value.values():
            _collect_advisories(child, findings)
    elif isinstance(value, list):
        for child in value:
            _collect_advisories(child, findings)


def parse_advisories(stdout_bytes: bytes) -> List[Dict[str, Any]]:
    try:
        text = stdout_bytes.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise AuditError("cargo-deny advisory output is not UTF-8") from exc
    findings: Dict[str, Set[Tuple[str, str]]] = {}
    parsed = 0
    for line in text.splitlines():
        if not line.strip():
            continue
        try:
            obj = json.loads(line)
        except json.JSONDecodeError as exc:
            raise AuditError(f"parse cargo-deny advisory JSON: {exc}") from exc
        _collect_advisories(obj, findings)
        parsed += 1
    if parsed == 0:
        raise AuditError("cargo-deny advisory output contained no JSON records")
    result: List[Dict[str, Any]] = []
    for adv_id in sorted(findings.keys()):
        pkgs = [
            {"name": name, "version": version}
            for name, version in sorted(findings[adv_id])
        ]
        result.append({"id": adv_id, "packages": pkgs})
    return result


def summarize_cargo_deny_rejection(
    stderr_bytes: bytes, stdout_bytes: bytes, locator: str
) -> str:
    combined = stderr_bytes + (b"\n" + stdout_bytes if stdout_bytes else b"")
    text = redact_locator(combined.decode("utf-8", errors="replace"), locator)
    cache_markers = (
        "attempting to make an HTTP request, but --offline was specified",
        "no matching package named",
        "failed to get `",
        "offline mode (--offline)",
    )
    for marker in cache_markers:
        if marker in text:
            return (
                "offline Cargo crate cache miss (run `cargo fetch --locked` for the audited graph first): "
                + compact_text(combined, locator)
            )
    findings: List[str] = []
    for line in text.splitlines():
        if not line.strip():
            continue
        try:
            obj = json.loads(line)
        except json.JSONDecodeError:
            continue
        if not isinstance(obj, dict) or obj.get("type") != "diagnostic":
            continue
        fields = obj.get("fields")
        if not isinstance(fields, dict) or fields.get("severity") != "error":
            continue
        advisory = fields.get("advisory")
        adv_id = advisory.get("id") if isinstance(advisory, dict) else None
        ident = adv_id if isinstance(adv_id, str) and adv_id else fields.get("code")
        if not isinstance(ident, str) or not ident:
            ident = "error"
        krate_desc = None
        graphs = fields.get("graphs")
        if isinstance(graphs, list) and graphs and isinstance(graphs[0], dict):
            krate = graphs[0].get("Krate")
            if isinstance(krate, dict):
                name = krate.get("name")
                version = krate.get("version")
                if isinstance(name, str) and isinstance(version, str):
                    krate_desc = f"{name} {version}"
        findings.append(f"{ident} {krate_desc}" if krate_desc else ident)
    if findings:
        return f"{len(findings)} error(s): " + ", ".join(findings[:20])
    return compact_text(combined, locator)


def run_cargo_deny_graph(
    cargo_deny_bin: Path,
    cwd: Path,
    manifest_abs: Path,
    manifest_label: str,
    lock_abs: Path,
    config_rendered: Path,
    locator: str,
) -> Tuple[str, List[Dict[str, Any]]]:
    try:
        lock_before = lock_abs.read_bytes()
    except OSError as exc:
        raise AuditError(f"read lockfile before audit ({manifest_label}): {exc}") from exc

    args = [
        "--format",
        "json",
        "--manifest-path",
        str(manifest_abs),
        "--all-features",
        "--locked",
        "--offline",
        "--config",
        str(config_rendered),
        "check",
        "advisories",
        "--audit-compatible-output",
    ]
    res = run_clean(
        cargo_deny_bin,
        cwd,
        args,
        extra_env={"CARGO_NET_OFFLINE": "true"},
    )
    if res.returncode != 0:
        detail = summarize_cargo_deny_rejection(res.stderr, res.stdout, locator)
        raise AuditError(
            f"cargo-deny rejected {manifest_label} against the authenticated advisory packet: {detail}"
        )
    advisories = parse_advisories(res.stdout)
    try:
        lock_after = lock_abs.read_bytes()
    except OSError as exc:
        raise AuditError(f"read lockfile after audit ({manifest_label}): {exc}") from exc
    if lock_after != lock_before:
        raise AuditError(f"lockfile changed during advisory audit ({manifest_label})")
    return sha256_hex(lock_before), advisories


def verify_reader(repo: Path, linux: Path, git: Path, config: Path, templates: Path) -> None:
    root = repo / "ImportArchive"
    for path in [root, root / "linux.rev", repo / READER_MANIFEST, repo / READER_LOCK, root / "crates"]:
        if path.is_symlink() or not path.exists():
            raise AuditError(f"missing or symlinked reader input: {path}")
    revision = (root / "linux.rev").read_text(encoding="ascii").strip()
    if not re.fullmatch("[0-9a-f]{40}", revision):
        raise AuditError("invalid import reader revision")
    for crate in ("solstone-import-archive", "solstone-folder-sync"):
        folder = root / "crates" / crate
        if crate == "solstone-folder-sync" and not folder.exists():
            continue
        paths = run_git(
            git, linux, ["ls-tree", "-rz", f"{revision}:crates/{crate}"],
            config, templates, "read pinned import sources",
        ).stdout.split(b"\0")
        expected = {}
        for row in filter(None, paths):
            meta, name = row.split(b"\t", 1)
            mode, kind, digest = meta.split()
            if mode != b"100644" or kind != b"blob":
                raise AuditError("unsupported pinned import source")
            expected[name.decode()] = digest.decode()
        actual = {}
        for path in [folder, *folder.rglob("*")]:
            if path.is_symlink():
                raise AuditError("symlink in vendored import sources")
            if path.is_dir():
                continue
            data = path.read_bytes()
            header = f"blob {len(data)}\0".encode()
            actual[path.relative_to(folder).as_posix()] = hashlib.sha1(header + data).hexdigest()
        if not expected or expected != actual:
            raise AuditError(f"vendored {crate} differs from {revision}")


def run_audit(
    repo: Path,
    bundle: str,
    receipt: str,
    pubkey: str,
    locator: str,
    linux_repo: str,
    now: Optional[int] = None,
) -> List[Dict[str, Any]]:
    repo = Path(os.path.realpath(repo))
    bundle_path = safe_absolute_file(bundle, "advisory mirror bundle")
    receipt_path = safe_absolute_file(receipt, "freshness receipt")
    signature_path = safe_absolute_file(f"{receipt}.minisig", "freshness receipt signature")
    pubkey_path = safe_absolute_file(pubkey, "mirror public key")
    linux_repo_path = safe_directory(linux_repo, "solstone-linux repository")
    database_name = validate_locator(locator)

    packet = {
        "bundle": bundle_path.read_bytes(),
        "receipt": receipt_path.read_bytes(),
        "signature": signature_path.read_bytes(),
        "pubkey": pubkey_path.read_bytes(),
    }
    if sha256_hex(packet["pubkey"]) != PUBLIC_KEY_SHA256:
        raise AuditError("mirror public key does not match the pinned identity")

    checked_epoch = int(time.time()) if now is None else now
    parsed_receipt = validate_receipt(packet["receipt"], packet["signature"], checked_epoch)

    git_bin = find_program("git")
    minisign_bin = find_program("minisign")
    cargo_deny_bin = find_program("cargo-deny")

    policy_abs = repo / POLICY_REL_PATH
    makefile_abs = repo / "Makefile"
    update_auth_manifest_abs = repo / UPDATE_AUTH_MANIFEST_REL
    update_auth_lock_abs = repo / UPDATE_AUTH_LOCK_REL
    if not policy_abs.is_file() or os.path.islink(policy_abs):
        raise AuditError(f"audit policy is missing or symlinked: {POLICY_REL_PATH}")
    if not makefile_abs.is_file() or os.path.islink(makefile_abs):
        raise AuditError("Makefile is missing or symlinked")
    if (
        not update_auth_manifest_abs.is_file()
        or os.path.islink(update_auth_manifest_abs)
        or not update_auth_lock_abs.is_file()
        or os.path.islink(update_auth_lock_abs)
    ):
        raise AuditError("vendor/sparkle/update-auth manifest or Cargo.lock is missing or symlinked")

    policy_bytes_before = policy_abs.read_bytes()
    makefile_bytes_before = makefile_abs.read_bytes()
    policy_text = policy_bytes_before.decode("utf-8")
    makefile_text = makefile_bytes_before.decode("utf-8")
    terminal_rev = extract_terminal_crate_rev(makefile_text)

    var_tmp = Path(os.path.realpath("/var/tmp"))
    run_root = Path(
        tempfile.mkdtemp(prefix=f"solstone-macos-advisory-audit-{os.getpid()}-", dir=str(var_tmp))
    )
    audit_error: Optional[BaseException] = None
    witnesses: List[Dict[str, Any]] = []
    try:
        packet_root = run_root / "packet"
        database_root = run_root / "advisory-dbs"
        verify_root = run_root / "bundle-verify"
        template_root = run_root / "git-template"
        linux_export = run_root / "solstone-linux-export"
        packet_root.mkdir()
        database_root.mkdir()
        verify_root.mkdir()
        template_root.mkdir()
        gitconfig = run_root / "gitconfig"
        with open(gitconfig, "xb") as fh:
            fh.write(b"")

        # Copy verified bytes into scratch before invoking external tools (no TOCTOU).
        sc_receipt = packet_root / "freshness.json"
        sc_sig = packet_root / "freshness.json.minisig"
        sc_pub = packet_root / "mirror.pub"
        sc_bundle = packet_root / "advisory-db.bundle"
        for p, data in (
            (sc_receipt, packet["receipt"]),
            (sc_sig, packet["signature"]),
            (sc_pub, packet["pubkey"]),
            (sc_bundle, packet["bundle"]),
        ):
            with open(p, "xb") as fh:
                fh.write(data)

        sig_res = run_clean(
            minisign_bin,
            var_tmp,
            ["-Vm", str(sc_receipt), "-x", str(sc_sig), "-p", str(sc_pub)],
        )
        if sig_res.returncode != 0:
            raise AuditError(
                f"freshness receipt signature is invalid: {compact_text(sig_res.stderr, locator)}"
            )

        run_git(
            git_bin,
            verify_root,
            ["init", "--initial-branch=main"],
            gitconfig,
            template_root,
            "initialize bundle verification repository",
            locator,
        )
        run_git(
            git_bin,
            verify_root,
            ["bundle", "verify", str(sc_bundle)],
            gitconfig,
            template_root,
            "verify advisory bundle",
            locator,
        )
        heads = run_git(
            git_bin,
            verify_root,
            ["bundle", "list-heads", str(sc_bundle)],
            gitconfig,
            template_root,
            "inspect advisory bundle heads",
            locator,
        )
        verify_bundle_heads(heads.stdout, parsed_receipt["synced_commit"])

        checkout = database_root / database_name
        run_git(
            git_bin,
            run_root,
            ["clone", "--no-checkout", "--no-tags", str(sc_bundle), str(checkout)],
            gitconfig,
            template_root,
            "materialize advisory bundle",
            locator,
        )
        run_git(
            git_bin,
            checkout,
            ["checkout", "--detach", "--force", parsed_receipt["synced_commit"]],
            gitconfig,
            template_root,
            "checkout signed advisory commit",
            locator,
        )
        head_out = run_git(
            git_bin,
            checkout,
            ["rev-parse", "--verify", "HEAD^{commit}"],
            gitconfig,
            template_root,
            "read advisory checkout head",
            locator,
        )
        if strict_line(head_out.stdout) != parsed_receipt["synced_commit"]:
            raise AuditError("advisory checkout does not match the signed commit")
        shallow = run_git(
            git_bin,
            checkout,
            ["rev-parse", "--is-shallow-repository"],
            gitconfig,
            template_root,
            "inspect advisory checkout depth",
            locator,
        )
        if strict_line(shallow.stdout) != "false":
            raise AuditError("advisory checkout is shallow")
        status = run_git(
            git_bin,
            checkout,
            ["status", "--porcelain=v1", "--untracked-files=all"],
            gitconfig,
            template_root,
            "inspect advisory checkout status",
            locator,
        )
        if status.stdout:
            raise AuditError("advisory checkout is dirty")

        ver_res = run_clean(cargo_deny_bin, repo, ["--version"])
        if ver_res.returncode != 0 or strict_line(ver_res.stdout) != CARGO_DENY_VERSION:
            raise AuditError(f"audit requires exactly {CARGO_DENY_VERSION}")

        check_tracked_lockfiles(repo, git_bin, gitconfig, template_root)

        # Verify TERMINAL_CRATE_REV exists in SOLSTONE_LINUX_REPO before evaluating.
        rev_check = run_clean(
            git_bin,
            linux_repo_path,
            ["rev-parse", "--verify", f"{terminal_rev}^{{commit}}"],
            extra_env={
                "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_CONFIG_GLOBAL": str(gitconfig),
                "GIT_CONFIG_COUNT": "0",
                "GIT_TERMINAL_PROMPT": "0",
                "GIT_ALLOW_PROTOCOL": "file",
                "GIT_PROTOCOL_FROM_USER": "0",
                "GIT_TEMPLATE_DIR": str(template_root),
            },
        )
        if rev_check.returncode != 0 or strict_line(rev_check.stdout) != terminal_rev:
            raise AuditError(
                f"TERMINAL_CRATE_REV {terminal_rev} is not present in SOLSTONE_LINUX_REPO"
            )

        config_rendered = run_root / "deny.toml"
        materialize_config(policy_text, config_rendered, database_root, locator)

        # Graph 1: vendor/sparkle/update-auth
        ua_lock_sha, ua_advisories = run_cargo_deny_graph(
            cargo_deny_bin,
            repo,
            update_auth_manifest_abs,
            UPDATE_AUTH_MANIFEST_REL,
            update_auth_lock_abs,
            config_rendered,
            locator,
        )

        # Graph 2: solstone-linux@TERMINAL_CRATE_REV crates/solstone-terminal
        run_git(
            git_bin,
            run_root,
            [
                "clone",
                "--local",
                "--no-hardlinks",
                "--no-checkout",
                str(linux_repo_path),
                str(linux_export),
            ],
            gitconfig,
            template_root,
            "clone solstone-linux for TERMINAL_CRATE_REV audit",
            locator,
        )
        run_git(
            git_bin,
            linux_export,
            ["checkout", "--detach", "--force", terminal_rev],
            gitconfig,
            template_root,
            "checkout TERMINAL_CRATE_REV in solstone-linux export",
            locator,
        )
        export_head = run_git(
            git_bin,
            linux_export,
            ["rev-parse", "--verify", "HEAD^{commit}"],
            gitconfig,
            template_root,
            "verify solstone-linux export head",
            locator,
        )
        if strict_line(export_head.stdout) != terminal_rev:
            raise AuditError("solstone-linux export HEAD does not match TERMINAL_CRATE_REV")

        term_manifest_abs = linux_export / TERMINAL_MANIFEST_REL
        term_lock_abs = linux_export / "Cargo.lock"
        if not term_manifest_abs.is_file() or not term_lock_abs.is_file():
            raise AuditError(
                f"solstone-linux@{terminal_rev} is missing {TERMINAL_MANIFEST_REL} or root Cargo.lock"
            )
        term_manifest_label = f"solstone-linux@{terminal_rev}:{TERMINAL_MANIFEST_REL}"
        term_lock_sha, term_advisories = run_cargo_deny_graph(
            cargo_deny_bin,
            linux_export,
            term_manifest_abs,
            term_manifest_label,
            term_lock_abs,
            config_rendered,
            locator,
        )

        verify_reader(repo, linux_repo_path, git_bin, gitconfig, template_root)
        reader_lock_sha, reader_advisories = run_cargo_deny_graph(
            cargo_deny_bin, repo, repo / READER_MANIFEST, READER_MANIFEST,
            repo / READER_LOCK, config_rendered, locator,
        )

        # Verify no repo or packet files mutated during audit.
        if policy_abs.read_bytes() != policy_bytes_before:
            raise AuditError(f"{POLICY_REL_PATH} changed during advisory audit")
        if makefile_abs.read_bytes() != makefile_bytes_before:
            raise AuditError("Makefile changed during advisory audit")
        for key, orig_path in (
            ("bundle", bundle_path),
            ("receipt", receipt_path),
            ("signature", signature_path),
            ("pubkey", pubkey_path),
        ):
            if orig_path.read_bytes() != packet[key]:
                raise AuditError(f"advisory packet file changed during audit: {key}")

        base_witness = {
            "schema": SCHEMA,
            "product": PRODUCT,
            "source_cohort": SOURCE_COHORT,
            "synced_commit": parsed_receipt["synced_commit"],
            "receipt_utc": parsed_receipt["utc"],
            "receipt_sha256": sha256_hex(packet["receipt"]),
            "receipt_signature_sha256": sha256_hex(packet["signature"]),
            "bundle_sha256": sha256_hex(packet["bundle"]),
            "public_key_sha256": PUBLIC_KEY_SHA256,
            "public_key_id": PUBLIC_KEY_ID,
            "max_age": parsed_receipt["max_age"],
            "checked_at": format_utc(checked_epoch),
            "policy_path": POLICY_REL_PATH,
            "policy_sha256": sha256_hex(policy_bytes_before),
            "cargo_deny_version": CARGO_DENY_VERSION,
            "verdict": "pass",
        }

        w1 = dict(base_witness)
        w1["manifest_path"] = UPDATE_AUTH_MANIFEST_REL
        w1["cargo_lock_sha256"] = ua_lock_sha
        w1["advisories"] = ua_advisories

        w2 = dict(base_witness)
        w2["manifest_path"] = term_manifest_label
        w2["cargo_lock_sha256"] = term_lock_sha
        w2["advisories"] = term_advisories

        w3 = dict(base_witness)
        w3["manifest_path"] = READER_MANIFEST
        w3["cargo_lock_sha256"] = reader_lock_sha
        w3["advisories"] = reader_advisories
        witnesses = [w1, w2, w3]
    except BaseException as exc:
        audit_error = exc
    finally:
        cleanup_error: Optional[OSError] = None
        if run_root.exists():
            try:
                shutil.rmtree(run_root)
            except OSError as exc:
                cleanup_error = exc
        if audit_error is None and cleanup_error is not None:
            raise AuditError(f"remove advisory audit scratch: {cleanup_error}") from cleanup_error

    if audit_error is not None:
        raise audit_error
    return witnesses


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bundle", required=True)
    parser.add_argument("--receipt", required=True)
    parser.add_argument("--pubkey", required=True)
    parser.add_argument("--locator", required=True)
    parser.add_argument("--linux-repo", required=True)
    parser.add_argument("--repo", default=str(Path(__file__).resolve().parent.parent))
    args = parser.parse_args(argv)
    try:
        witnesses = run_audit(
            repo=Path(args.repo),
            bundle=args.bundle,
            receipt=args.receipt,
            pubkey=args.pubkey,
            locator=args.locator,
            linux_repo=args.linux_repo,
        )
    except AuditError as exc:
        print(f"error: {redact_locator(str(exc), args.locator)}", file=sys.stderr)
        return 1
    encoded_lines: List[str] = []
    for witness in witnesses:
        line = json.dumps(witness, separators=(",", ":"))
        if args.locator in line or args.locator.lower() in line.lower():
            print("error: private advisory locator leaked into witness output", file=sys.stderr)
            return 1
        encoded_lines.append(line)
    for line in encoded_lines:
        print(line)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
