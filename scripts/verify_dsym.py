#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (c) 2026 sol pbc
"""Verify that a macOS .dSYM bundle matches a binary's UUIDs and carries DWARF info."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import subprocess
import sys

UUID_LINE_RE = re.compile(
    r"^UUID:\s+([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})"
    r"\s+\(([^()\s]+)\)\s+(.+)$"
)
REQUIRED_DWARF_SECTIONS = ("__debug_info", "__debug_line")


class VerifyError(Exception):
    """Raised when a binary and its .dSYM fail verification."""


def run_tool(argv: list[str]) -> str:
    """Run an Apple toolchain command and return stdout, failing closed on errors."""
    try:
        proc = subprocess.run(argv, capture_output=True, text=True, check=False)
    except FileNotFoundError as exc:
        raise VerifyError(f"required tool not found: {argv[0]}") from exc
    except OSError as exc:
        raise VerifyError(f"failed to run {' '.join(argv)}: {exc}") from exc
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout).strip()
        raise VerifyError(
            f"{' '.join(argv)} exited {proc.returncode}"
            + (f": {detail}" if detail else "")
        )
    return proc.stdout


def parse_uuids(output: str, label: str) -> dict[str, str]:
    """Parse `dwarfdump --uuid` stdout into {arch: UPPERCASE_UUID}."""
    found: dict[str, str] = {}
    for raw in output.splitlines():
        line = raw.strip()
        if not line:
            continue
        match = UUID_LINE_RE.fullmatch(line)
        if not match:
            raise VerifyError(f"unexpected dwarfdump output for {label}: {line!r}")
        uuid_hex, arch, _path = match.groups()
        if arch in found:
            raise VerifyError(f"duplicate architecture {arch!r} in dwarfdump output for {label}")
        found[arch] = uuid_hex.upper()
    if not found:
        raise VerifyError(f"no UUID entries returned by dwarfdump for {label}")
    return found


def parse_dwarf_sections(otool_output: str, label: str) -> dict[str, int]:
    """Parse `otool -arch <arch> -l` output and return __DWARF section byte sizes."""
    sections: dict[str, int] = {}
    current: dict[str, str] | None = None

    def flush() -> None:
        nonlocal current
        if current is None:
            return
        if current.get("segname") == "__DWARF":
            name = current.get("sectname")
            raw_size = current.get("size")
            if name and raw_size is not None:
                try:
                    size = int(raw_size, 0)
                except ValueError as exc:
                    raise VerifyError(
                        f"unparseable section size {raw_size!r} for {name} in {label}"
                    ) from exc
                sections[name] = sections.get(name, 0) + size
        current = None

    for raw in otool_output.splitlines():
        stripped = raw.strip()
        if not stripped:
            continue
        if stripped == "Section":
            flush()
            current = {}
            continue
        if not raw[0].isspace():
            flush()
            continue
        if current is not None:
            parts = stripped.split(None, 1)
            if len(parts) == 2 and parts[0] in ("sectname", "segname", "size"):
                current[parts[0]] = parts[1].strip()
    flush()
    return sections


def resolve_dwarf_payload(binary: Path, dsym_bundle: Path) -> Path:
    """Locate the single DWARF payload inside <dsym>/Contents/Resources/DWARF/."""
    dwarf_dir = dsym_bundle / "Contents" / "Resources" / "DWARF"
    if not dwarf_dir.is_dir() or dwarf_dir.is_symlink():
        raise VerifyError(f"dSYM DWARF directory missing: {dwarf_dir}")
    entries = sorted(dwarf_dir.iterdir(), key=lambda p: p.name)
    if len(entries) != 1:
        names = [p.name for p in entries]
        raise VerifyError(
            f"expected exactly 1 file in {dwarf_dir}, found {len(entries)}: {names}"
        )
    payload = entries[0]
    if payload.is_symlink() or not payload.is_file():
        raise VerifyError(f"dSYM DWARF payload is not a regular file: {payload}")
    if payload.name != binary.name:
        raise VerifyError(
            f"dSYM DWARF payload name {payload.name!r} does not match binary {binary.name!r}"
        )
    return payload


def verify_dsym(
    binary: Path,
    dsym_bundle: Path,
    required_arches: list[str],
    *,
    runner=run_tool,
) -> dict[str, tuple[str, dict[str, int]]]:
    """Verify binary and dSYM UUID parity and non-empty DWARF sections per architecture."""
    if not required_arches:
        raise VerifyError("at least one --require-arch is required")
    seen_req: set[str] = set()
    for arch in required_arches:
        if not arch or any(ch.isspace() for ch in arch):
            raise VerifyError(f"invalid required architecture: {arch!r}")
        if arch in seen_req:
            raise VerifyError(f"duplicate --require-arch: {arch!r}")
        seen_req.add(arch)

    if not binary.is_file():
        raise VerifyError(f"binary not found: {binary}")
    if dsym_bundle.is_symlink() or not dsym_bundle.is_dir():
        raise VerifyError(f"dSYM bundle not found or is a symlink: {dsym_bundle}")

    payload = resolve_dwarf_payload(binary, dsym_bundle)

    bin_uuids = parse_uuids(
        runner(["dwarfdump", "--uuid", os.fspath(binary)]),
        f"binary {binary}",
    )
    dsym_uuids = parse_uuids(
        runner(["dwarfdump", "--uuid", os.fspath(dsym_bundle)]),
        f"dSYM {dsym_bundle}",
    )

    missing_bin = sorted(seen_req - set(bin_uuids))
    if missing_bin:
        raise VerifyError(
            f"binary {binary} missing required architecture(s): {', '.join(missing_bin)}"
        )
    extra_bin = sorted(set(bin_uuids) - seen_req)
    if extra_bin:
        raise VerifyError(
            f"binary {binary} has unexpected architecture(s): {', '.join(extra_bin)}"
        )

    missing_dsym = sorted(seen_req - set(dsym_uuids))
    if missing_dsym:
        raise VerifyError(
            f"dSYM {dsym_bundle} missing required architecture(s): {', '.join(missing_dsym)}"
        )
    extra_dsym = sorted(set(dsym_uuids) - seen_req)
    if extra_dsym:
        raise VerifyError(
            f"dSYM {dsym_bundle} has unexpected architecture(s): {', '.join(extra_dsym)}"
        )

    mismatches = [
        f"{arch}: binary={bin_uuids[arch]} dSYM={dsym_uuids[arch]}"
        for arch in sorted(seen_req)
        if bin_uuids[arch] != dsym_uuids[arch]
    ]
    if mismatches:
        raise VerifyError("UUID mismatch: " + "; ".join(mismatches))

    results: dict[str, tuple[str, dict[str, int]]] = {}
    for arch in sorted(seen_req):
        otool_out = runner(["otool", "-arch", arch, "-l", os.fspath(payload)])
        sections = parse_dwarf_sections(otool_out, f"{payload} ({arch})")
        missing_or_empty = [
            sec for sec in REQUIRED_DWARF_SECTIONS if sections.get(sec, 0) <= 0
        ]
        if missing_or_empty:
            raise VerifyError(
                f"dSYM {payload} ({arch}) missing or empty __DWARF section(s): "
                + ", ".join(missing_or_empty)
            )
        results[arch] = (
            bin_uuids[arch],
            {sec: sections[sec] for sec in REQUIRED_DWARF_SECTIONS},
        )
    return results


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify UUID parity and non-empty DWARF sections between a binary and its .dSYM bundle."
    )
    parser.add_argument(
        "--require-arch",
        action="append",
        default=[],
        help="Architecture slice required in both binary and dSYM (repeatable, e.g. arm64, x86_64).",
    )
    parser.add_argument("binary", type=Path, help="Path to the Mach-O binary.")
    parser.add_argument("dsym_bundle", type=Path, help="Path to the .dSYM bundle directory.")
    args = parser.parse_args(argv)

    try:
        verified = verify_dsym(args.binary, args.dsym_bundle, args.require_arch)
    except VerifyError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    for arch, (uuid_hex, sections) in verified.items():
        print(
            f"✓ dSYM verified: {args.binary.name} ({arch}) uuid={uuid_hex} "
            f"__debug_info={sections['__debug_info']} __debug_line={sections['__debug_line']}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
