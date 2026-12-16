# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (c) 2026 sol pbc
"""Check the import bridge's third-party crate inventory on both Mac targets."""

import re
import subprocess
from pathlib import Path


def dependencies(tree):
    required = set()
    for line in tree.splitlines():
        row = re.fullmatch(r"([\w-]+) v([\w.+-]+)(?: \((.+?)\))?(?: \(\*\))?", line)
        if not row:
            raise ValueError(f"unexpected cargo tree row: {line!r}")
        name, version, source = row.groups()
        if source and (
            (source.startswith("/") and name.startswith("solstone-"))
            or source.startswith("https://github.com/solpbc/spl-rust?")
        ):
            continue
        required.add((name, version))
    if not required:
        raise ValueError("cargo tree returned no third-party crates")
    return required


def inventory(text):
    # The combined notices include both crate headings and a package list.
    return set(re.findall(r"^([\w-]+) v([\w.+-]+) \(", text, re.M)) | set(
        re.findall(r"^- ([\w-]+) ([\w.+-]+)$", text, re.M)
    )


def main():
    listed = inventory(Path("RUST_DEPENDENCY_NOTICES.txt").read_text(encoding="utf-8"))
    missing = set()
    for target in ("aarch64-apple-darwin", "x86_64-apple-darwin"):
        tree = subprocess.check_output([
            "cargo", "tree", "--locked", "--manifest-path", "ImportArchive/Cargo.toml",
            "-p", "solstone-import-bridge", "--target", target, "--edges", "normal,no-proc-macro",
            "--prefix", "none", "--format", "{p}",
        ], text=True)
        try:
            required = dependencies(tree)
        except ValueError as error:
            raise SystemExit(f"{target}: {error}") from error
        missing.update(required - listed)
        print(f"{target}: checked {len(required)} third-party crates")
    if missing:
        raise SystemExit("Missing from RUST_DEPENDENCY_NOTICES.txt:\n" +
                         "\n".join(f"{name} v{ver}" for name, ver in sorted(missing)))


if __name__ == "__main__":
    main()
