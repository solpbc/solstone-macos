#!/usr/bin/env python3
"""Build or verify the pinned downstream Sparkle framework and ML-DSA-65 verifier."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
VENDOR = ROOT / "vendor/sparkle"
UPDATE_AUTH_DIR = VENDOR / "update-auth"
PROD_ROOT_PIN_PATH = UPDATE_AUTH_DIR / "pins/update-pq-root.pub"
PROD_ROOT_KID_HEX = "fb5e780adab5e79a9afabc56b3cb83410f97ae0f4adf431170b382e935cc22bd"
ROOT_PUB_LEN = 1952
MIN_MACOS_VERSION = "15.0"
RUST_TOOLCHAIN = "1.97.1"
UPSTREAM = "https://github.com/sparkle-project/Sparkle.git"
REVISION = "b6496a74a087257ef5e6da1c5b29a447a60f5bd7"

QUAL_MARKERS = (
    b"SOLPBC_QUAL_TEST_AUTHORITY",
    b"SOLPBC_QUAL_ALLOW_LOOPBACK_HTTP",
)

INSPECTED_BINARIES = (
    "macos-arm64_x86_64/Sparkle.framework/Versions/B/Sparkle",
    "macos-arm64_x86_64/Sparkle.framework/Versions/B/Autoupdate",
    "macos-arm64_x86_64/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc/Contents/MacOS/Downloader",
    "macos-arm64_x86_64/Sparkle.framework/Versions/B/Updater.app/Contents/MacOS/Updater",
)

PINNED_BINARIES = (
    "macos-arm64_x86_64/Sparkle.framework/Versions/B/Sparkle",
    "macos-arm64_x86_64/Sparkle.framework/Versions/B/Autoupdate",
)


def run(*args, cwd=None, env=None):
    try:
        return subprocess.run(
            args,
            cwd=cwd,
            env=env,
            check=True,
            text=True,
            capture_output=True,
            timeout=1800,
        ).stdout.strip()
    except subprocess.CalledProcessError as error:
        print(error.stdout or "")
        print(error.stderr or "")
        raise


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def members(root: Path) -> dict:
    result = {}
    for path in sorted(root.rglob("*")):
        key = path.relative_to(root).as_posix()
        if path.is_symlink():
            result[key] = {"symlink": str(path.readlink())}
        elif path.is_file():
            result[key] = {
                "sha256": digest(path),
                "executable": bool(path.stat().st_mode & 0o111),
            }
    return result


def update_auth_sources() -> dict:
    result = {}
    for path in sorted(UPDATE_AUTH_DIR.rglob("*")):
        rel = path.relative_to(UPDATE_AUTH_DIR).as_posix()
        if rel == "target" or rel.startswith("target/"):
            continue
        if path.is_file():
            result[rel] = digest(path)
    return result


def check_macho_slices_and_markers(xcframework_root: Path, expected_root_bytes: bytes, forbid_qual: bool) -> None:
    for rel in INSPECTED_BINARIES:
        binary = xcframework_root / rel
        if not binary.is_file():
            raise SystemExit(f"Expected Sparkle framework binary missing: {rel}")
        raw = binary.read_bytes()
        if forbid_qual:
            for marker in QUAL_MARKERS:
                if marker in raw:
                    raise SystemExit(
                        f"Forbidden qualification marker {marker.decode()} found in production binary {rel}"
                    )

        if platform.system() == "Darwin":
            archs_out = run("lipo", "-archs", str(binary))
            archs = set(archs_out.split())
            if not {"arm64", "x86_64"}.issubset(archs):
                raise SystemExit(f"Binary {rel} is not universal arm64+x86_64 (found: {archs_out})")
            for arch in ("arm64", "x86_64"):
                load_cmds = run("otool", "-arch", arch, "-l", str(binary))
                minos_matches = re.findall(r"cmd LC_BUILD_VERSION\b.*?\bminos\s+([0-9.]+)", load_cmds, re.S)
                if not minos_matches or any(m != MIN_MACOS_VERSION for m in minos_matches):
                    raise SystemExit(
                        f"Binary {rel} ({arch}) LC_BUILD_VERSION minos mismatch: expected {MIN_MACOS_VERSION}, got {minos_matches}"
                    )

    for rel in PINNED_BINARIES:
        binary = xcframework_root / rel
        if platform.system() == "Darwin":
            with tempfile.TemporaryDirectory(prefix="sparkle-thin-") as tmpdir:
                for arch in ("arm64", "x86_64"):
                    thin = Path(tmpdir) / f"{binary.name}-{arch}"
                    run("lipo", "-thin", arch, str(binary), "-output", str(thin))
                    if expected_root_bytes not in thin.read_bytes():
                        raise SystemExit(
                            f"Pinned root public key ({ROOT_PUB_LEN} bytes) absent from {rel} ({arch} slice)"
                        )
        else:
            raw = binary.read_bytes()
            if raw.count(expected_root_bytes) < 2:
                raise SystemExit(
                    f"Pinned root public key absent from one or both slices of {rel}"
                )


def verify(xcframework_override: Path | None = None, receipt_override: Path | None = None) -> None:
    receipt_path = receipt_override or (VENDOR / "build.json")
    xcframework_path = xcframework_override or (VENDOR / "Sparkle.xcframework")
    receipt = json.loads(receipt_path.read_text())

    if receipt["upstream_revision"] != REVISION or receipt["patch_sha256"] != digest(VENDOR / "origin.patch"):
        raise SystemExit("Sparkle source/patch identity differs from its build receipt")
    if receipt["resume_policy_probe_sha256"] != digest(VENDOR / "tests/ResumePolicyProbe.m"):
        raise SystemExit("Sparkle resume probe differs from its build receipt")
    if receipt.get("update_auth_probe_sha256") != digest(VENDOR / "tests/UpdateAuthProbe.m"):
        raise SystemExit("Sparkle update-auth probe differs from its build receipt")
    if receipt.get("update_auth_sources") != update_auth_sources():
        raise SystemExit("update-auth Rust source or Cargo.lock differs from build receipt")

    root_bytes = PROD_ROOT_PIN_PATH.read_bytes()
    if len(root_bytes) != ROOT_PUB_LEN or hashlib.sha256(root_bytes).hexdigest() != PROD_ROOT_KID_HEX:
        raise SystemExit("Compiled production root pin file does not match expected ML-DSA-65 root key")
    if receipt.get("production_root_kid_sha256") != PROD_ROOT_KID_HEX:
        raise SystemExit("Build receipt production_root_kid_sha256 mismatch")
    if receipt.get("macos_deployment_target") != MIN_MACOS_VERSION:
        raise SystemExit("Build receipt macos_deployment_target mismatch")
    if receipt["members"] != members(xcframework_path):
        raise SystemExit("Sparkle framework differs from its build receipt")

    check_macho_slices_and_markers(xcframework_path, root_bytes, forbid_qual=True)
    print("Sparkle source, patch, update-auth verifier and universal framework match the pinned build receipt")


def build_update_auth(
    work: Path,
    cargo_target_dir: Path,
    qualification_root: Path | None,
    conformance_fixture_root: Path | None,
) -> Path:
    env = os.environ.copy()
    env["MACOSX_DEPLOYMENT_TARGET"] = MIN_MACOS_VERSION
    env["CARGO_TARGET_DIR"] = str(cargo_target_dir)
    if "RUSTUP_TOOLCHAIN" not in env:
        env["RUSTUP_TOOLCHAIN"] = RUST_TOOLCHAIN
    if conformance_fixture_root is not None:
        env["SOLPBC_CONFORMANCE_FIXTURE_ROOT"] = str(conformance_fixture_root)

    feat_args = []
    if qualification_root is not None:
        env["SOLPBC_QUAL_ROOT_PUB_PATH"] = str(qualification_root.resolve())
        feat_args = ["--features", "qualification-test-authority"]
    else:
        run("cargo", "test", "--locked", cwd=UPDATE_AUTH_DIR, env=env)

    for target in ("aarch64-apple-darwin", "x86_64-apple-darwin"):
        run(
            "cargo",
            "build",
            "--release",
            "--locked",
            "--target",
            target,
            *feat_args,
            cwd=UPDATE_AUTH_DIR,
            env=env,
        )

    lib_dir = work / "update-auth-lib"
    lib_dir.mkdir(parents=True, exist_ok=True)
    universal_lib = lib_dir / "libsolpbc_update_auth.a"
    run(
        "lipo",
        "-create",
        str(cargo_target_dir / "aarch64-apple-darwin/release/libsolpbc_update_auth.a"),
        str(cargo_target_dir / "x86_64-apple-darwin/release/libsolpbc_update_auth.a"),
        "-output",
        str(universal_lib),
    )
    return lib_dir


def test_resume(source: Path, build_root: Path, lib_dir: Path) -> dict:
    objects = (
        build_root
        / "Build/Intermediates.noindex/Sparkle.build/Release/Sparkle.build/Objects-normal"
        / platform.machine()
        / "Sparkle.LinkFileList"
    )
    binary = build_root / "resume-policy-probe"
    run(
        "clang",
        "-fobjc-arc",
        "-fmodules",
        "-fblocks",
        "-mmacosx-version-min=" + MIN_MACOS_VERSION,
        "-DSPU_OBJC_DIRECT=__attribute__((objc_direct))",
        "-DSPU_OBJC_DIRECT_MEMBERS=__attribute__((objc_direct_members))",
        "-DBUILDING_SPARKLE=1",
        "-I" + str(source / "Sparkle"),
        "-I" + str(source / "Autoupdate"),
        "-I" + str(source / "Downloader"),
        "-I" + str(source),
        str(VENDOR / "tests/ResumePolicyProbe.m"),
        "@" + str(objects),
        str(build_root / "Build/Products/Release/libed25519.a"),
        str(lib_dir / "libsolpbc_update_auth.a"),
        "-framework", "Cocoa",
        "-framework", "Security",
        "-framework", "WebKit",
        "-framework", "ServiceManagement",
        "-o", str(binary),
    )
    result = json.loads(run(str(binary)))
    if result.get("pass") is not True:
        raise SystemExit("Sparkle resume policy probe failed")
    return result


def test_update_auth_probe(source: Path, build_root: Path, lib_dir: Path) -> dict:
    autoupdate_objs_file = (
        build_root
        / "Build/Intermediates.noindex/Sparkle.build/Release/Autoupdate.build/Objects-normal"
        / platform.machine()
        / "Autoupdate.LinkFileList"
    )
    filtered_list = build_root / "AutoupdateProbe.LinkFileList"
    lines = [
        line
        for line in autoupdate_objs_file.read_text().splitlines()
        if line.strip() and not line.strip().endswith("/main.o")
    ]
    filtered_list.write_text("\n".join(lines) + "\n")

    binary = build_root / "update-auth-probe"
    run(
        "clang",
        "-fobjc-arc",
        "-fblocks",
        "-mmacosx-version-min=" + MIN_MACOS_VERSION,
        "-DSPU_OBJC_DIRECT=__attribute__((objc_direct))",
        "-DSPU_OBJC_DIRECT_MEMBERS=__attribute__((objc_direct_members))",
        "-DBUILDING_SPARKLE_SOURCES_EXTERNALLY=1",
        "-DSPARKLE_BUILD_LEGACY_DSA_SUPPORT=1",
        "-I" + str(source / "Sparkle"),
        "-I" + str(source / "Autoupdate"),
        "-I" + str(source / "Downloader"),
        "-I" + str(source / "Configurations"),
        "-I" + str(source),
        str(VENDOR / "tests/UpdateAuthProbe.m"),
        "@" + str(filtered_list),
        str(build_root / "Build/Products/Release/libed25519.a"),
        str(build_root / "Build/Products/Release/libbsdiff.a"),
        str(lib_dir / "libsolpbc_update_auth.a"),
        "-Wl,-dead_strip",
        "-lbz2",
        "-lz",
        "-lxar",
        "-lcompression",
        "-framework", "Foundation",
        "-framework", "Security",
        "-framework", "CoreServices",
        "-o", str(binary),
    )
    result = json.loads(run(str(binary)))
    if result.get("pass") is not True:
        raise SystemExit("Sparkle update-auth probe failed")
    return result


def is_inside(path: Path, parent: Path) -> bool:
    try:
        path.resolve().relative_to(parent.resolve())
        return True
    except ValueError:
        return False


def build(args: argparse.Namespace) -> None:
    is_qual = args.qualification_root_file is not None or args.allow_loopback_http
    if is_qual:
        if args.output is None:
            raise SystemExit("--qualification-root-file / --allow-loopback-http requires an explicit --output outside vendor/sparkle/")
        if is_inside(args.output, VENDOR):
            raise SystemExit(f"Refusing to write qualification Sparkle.xcframework inside {VENDOR}")
        destination = args.output.resolve()
    else:
        destination = (args.output.resolve() if args.output is not None else (VENDOR / "Sparkle.xcframework"))

    qual_root = args.qualification_root_file.resolve() if args.qualification_root_file is not None else None
    if qual_root is not None:
        raw_q = qual_root.read_bytes()
        if len(raw_q) != ROOT_PUB_LEN:
            raise SystemExit(f"Qualification root public key must be {ROOT_PUB_LEN} bytes, got {len(raw_q)}")
        expected_root_bytes = raw_q
    else:
        expected_root_bytes = PROD_ROOT_PIN_PATH.read_bytes()
        if len(expected_root_bytes) != ROOT_PUB_LEN or hashlib.sha256(expected_root_bytes).hexdigest() != PROD_ROOT_KID_HEX:
            raise SystemExit("Production root pin file does not match expected key")

    with tempfile.TemporaryDirectory(prefix="sparkle-build-") as directory:
        work = Path(directory)
        cargo_target = args.cargo_target_dir.resolve() if args.cargo_target_dir else (work / "cargo-target")
        lib_dir = build_update_auth(
            work=work,
            cargo_target_dir=cargo_target,
            qualification_root=qual_root,
            conformance_fixture_root=args.conformance_fixture_root.resolve() if args.conformance_fixture_root else None,
        )

        source = work / "source"
        clone_src = str(args.upstream_dir.resolve()) if args.upstream_dir is not None else UPSTREAM
        run("git", "clone", "--no-checkout", clone_src, str(source))
        run("git", "checkout", "--detach", REVISION, cwd=source)
        run("git", "apply", str(VENDOR / "origin.patch"), cwd=source)

        extra_defs = ""
        if args.allow_loopback_http:
            extra_defs = "SOLPBC_QUAL_ALLOW_LOOPBACK_HTTP=1"

        override_xcconfig = work / "override.xcconfig"
        override_lines = [
            f"MACOSX_DEPLOYMENT_TARGET = {MIN_MACOS_VERSION}",
            f"SOLPBC_UPDATE_AUTH_INCLUDE_DIR = {UPDATE_AUTH_DIR / 'include'}",
            f"SOLPBC_UPDATE_AUTH_LIB_DIR = {lib_dir}",
            "ARCHS = arm64 x86_64",
            "ONLY_ACTIVE_ARCH = NO",
        ]
        if extra_defs:
            override_lines.append(f"GCC_PREPROCESSOR_DEFINITIONS = $(inherited) {extra_defs}")
        override_xcconfig.write_text("\n".join(override_lines) + "\n")

        env = os.environ.copy()
        env["MACOSX_DEPLOYMENT_TARGET"] = MIN_MACOS_VERSION
        run(
            "xcodebuild",
            "-quiet",
            "-scheme", "Sparkle",
            "-configuration", "Release",
            "-derivedDataPath", str(work / "build"),
            "-destination", "generic/platform=macOS",
            "-xcconfig", str(override_xcconfig),
            "CODE_SIGNING_ALLOWED=NO",
            f"MACOSX_DEPLOYMENT_TARGET={MIN_MACOS_VERSION}",
            cwd=source,
            env=env,
        )

        resume_result = test_resume(source, work / "build", lib_dir)
        auth_probe_result = test_update_auth_probe(source, work / "build", lib_dir)

        output = work / "Sparkle.xcframework"
        run(
            "xcodebuild",
            "-create-xcframework",
            "-framework", str(work / "build/Build/Products/Release/Sparkle.framework"),
            "-output", str(output),
        )
        check_macho_slices_and_markers(output, expected_root_bytes, forbid_qual=not is_qual)

        if destination.exists():
            shutil.rmtree(destination)
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(output, destination, symlinks=True)

        if not is_qual and args.output is None:
            receipt = {
                "upstream_repository": UPSTREAM,
                "upstream_revision": REVISION,
                "patch_sha256": digest(VENDOR / "origin.patch"),
                "macos_deployment_target": MIN_MACOS_VERSION,
                "rust_toolchain": os.environ.get("RUSTUP_TOOLCHAIN", RUST_TOOLCHAIN),
                "production_root_kid_sha256": PROD_ROOT_KID_HEX,
                "xcode": run("xcodebuild", "-version"),
                "macos_sdk": run("xcrun", "--show-sdk-version"),
                "resume_policy_probe": resume_result,
                "resume_policy_probe_sha256": digest(VENDOR / "tests/ResumePolicyProbe.m"),
                "update_auth_probe": auth_probe_result,
                "update_auth_probe_sha256": digest(VENDOR / "tests/UpdateAuthProbe.m"),
                "update_auth_sources": update_auth_sources(),
                "members": members(destination),
            }
            (VENDOR / "build.json").write_text(json.dumps(receipt, indent=2) + "\n")
            verify()
        else:
            print(f"Built qualification Sparkle.xcframework at {destination} (root kid {hashlib.sha256(expected_root_bytes).hexdigest()})")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    pb = sub.add_parser("build", help="Build Sparkle.xcframework from pinned upstream and update-auth sources")
    pb.add_argument("--upstream-dir", type=Path, default=None, help="Optional local git mirror of upstream Sparkle")
    pb.add_argument("--cargo-target-dir", type=Path, default=None, help="Optional reusable Cargo target directory")
    pb.add_argument("--conformance-fixture-root", type=Path, default=None, help="Optional conformance fixture root for cargo test")
    pb.add_argument("--qualification-root-file", type=Path, default=None, help="Build-time test authority root pubkey (requires --output outside vendor/sparkle/)")
    pb.add_argument("--allow-loopback-http", action="store_true", help="Allow http://127.0.0.1 / [::1] for qualification (requires --output outside vendor/sparkle/)")
    pb.add_argument("--output", type=Path, default=None, help="Output path for Sparkle.xcframework")

    pv = sub.add_parser("verify", help="Verify pinned Sparkle.xcframework against build.json and binary invariants")
    pv.add_argument("--xcframework", type=Path, default=None, help="Optional alternate Sparkle.xcframework path to verify")
    pv.add_argument("--receipt", type=Path, default=None, help="Optional alternate build.json path")

    args = parser.parse_args()
    if args.command == "build":
        build(args)
    else:
        verify(xcframework_override=args.xcframework, receipt_override=args.receipt)


if __name__ == "__main__":
    main()
