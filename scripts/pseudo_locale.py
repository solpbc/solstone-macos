#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (c) 2026 sol pbc
"""Dev/test-only en-XA pseudo-locale sweep for solstone-macos.

Transforms each localized target's en-US Mac.strings and Mac.stringsdict
template text nodes into bracketed, vowel-expanded `⟦...⟧` BEFORE printf
placeholder interpolation, stages a throwaway APFS clone of
solstoneTests.xctest without modifying committed Localization/ files or
i18n/generated-lock.json, runs PseudoLocaleTests via swiftpm-testing-helper,
and verifies every rendered string and accessibility value.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent

LOCALIZED_TARGETS = (
    "JournalLocalAccess",
    "JournalMarkKit",
    "SetupChrome",
    "SolstoneCore",
    "UpdateKit",
    "solstone",
)

PLURAL_KEYS = frozenset({"zero", "one", "two", "few", "many", "other"})

VOWEL_MAP = str.maketrans({
    "a": "áá",
    "e": "éé",
    "i": "íí",
    "o": "óó",
    "u": "úú",
    "A": "ÁÁ",
    "E": "ÉÉ",
    "I": "ÍÍ",
    "O": "ÓÓ",
    "U": "ÚÚ",
})

PRINTF_RE = re.compile(
    r"%%|%(?:\d+\$)?#@[^@]+@|%(?:\d+\$)?[-+ #0]*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:hh|h|ll|l|q|z|t|j)?[@dDiIuUxXoOeEfFgGcCsSp]"
)

# Keep fixed product marks and inline technical tokens intact inside brackets.
PROTECTED_INLINE_RE = re.compile(
    r"https?://[^\s,);]+"
    r"|[^\s@]+@solstone\.app"
    r"|~/Library/Application Support/[^\n)]+"
    r"|~/[^\s,)]+"
    r"|/usr/bin/[A-Za-z0-9._-]+"
    r"|--[A-Za-z0-9-]+"
    r"|\bsolstone\.me\b"
    r"|\bsolstone\.app\b"
    r"|\bsol pbc\b"
    r"|\bsolstone\b"
    r"|\bvit\b",
    re.IGNORECASE,
)

# Whole-phrase marks and proper/OS names allowed outside ⟦...⟧ when passed
# dynamically or emitted by system chrome. Never add common English UI words here.
ALLOWED_PHRASES = (
    "solstone.me",
    "solstone.app",
    "sol pbc",
    "Claude Code",
)

# Distinctive synthetic fixture tokens and exact single-token proper/OS/unit
# values used in PseudoLocaleTests. Common UI words are intentionally absent.
ALLOWED_TOKENS = frozenset({
    "solstone",
    "vit",
    "Obsidian",
    "Codex",
    "Safari",
    "Chrome",
    "Edge",
    "Brave",
    "Firefox",
    "macOS",
    "macos",
    "iPhone",
    "iPad",
    "SSH",
    "URL",
    "PDF",
    "ZIP",
    "HTML",
    "JSON",
    "HTTP",
    "HTTPS",
    "CSV",
    "MD",
    "PNG",
    "JPG",
    "JPEG",
    "HEIC",
    "MOV",
    "MP4",
    "M4A",
    "arm64",
    "x86_64",
    "KB",
    "MB",
    "GB",
    "KiB",
    "MiB",
    "GiB",
    "ms",
    "px",
    "FPS",
    "kHz",
    "Hz",
    "dB",
    # Distinctive synthetic fixtures owned by PseudoLocaleTests.swift
    "FxHost",
    "fx-host.example",
    "fx-journal.example",
    "FxVault",
    "FxDevice",
    "FxLaptop",
    "FxFolder",
    "FxDisplay",
    "FxMic",
    "FxFile",
    "fx-export.zip",
    "fx-notes.md",
    "fx-photo.jpg",
    "fx-archive.zip",
    "fx-scan.pdf",
    "FxTileAlpha",
    "FxTileBeta",
    "FxAgent",
    "fx-reason-token",
    "FxStatusText",
    "fx_slug_alpha",
    "fx-import-01",
    "fx-import-02",
    "fx-folder-01",
    "fx-mark-word-alpha",
    "fx-mark-word-beta",
    "fx-icon-alpha",
    "fx-color-alpha",
    "fx-path",
    "FxOwner",
    "alice.example.com",
    "tl_fx01",
    "tl_fx02",
    "sha256:fxself",
    "sol-ring",
    "go.solstone.app",
    "support@solstone.app",
    "link.solstone.app",
    "github.com",
})

# Only scoped to explicit diagnostic/about technical lines (never global).
SCOPED_ALLOWED_TOKENS = {
    "diagnostic_raw": frozenset({
        "pending",
        "oldest_pending_folder_age_s",
        "preserved_failure_folders",
        "set_aside_since_launch",
        "last_stage",
        "last_set_aside_age_s",
        "listener_down",
        "app_launch",
        "capture_on",
        "sync_ok",
        "delivery_unknown",
        "external_offline",
        "browser_pages",
    }),
    "about_tech": frozenset({
        "macos",
        "linux",
        "windows",
        "arm64",
        "x86_64",
    }),
    # The journal app's own name, which its update lines show untranslated.
    "journal_app_name": frozenset({
        "journal",
    }),
}

REQUIRED_SCENARIOS = frozenset({
    "canary.JournalLocalAccess",
    "canary.JournalMarkKit",
    "canary.SetupChrome",
    "canary.SolstoneCore",
    "canary.UpdateKit",
    "canary.solstone",
    "plural.waiting.one",
    "plural.waiting.other",
    "plural.segmentKept.one",
    "plural.segmentKept.other",
    "plural.audioRecovering.one",
    "plural.audioRecovering.other",
    "plural.setupVerdict.one",
    "plural.setupVerdict.other",
    "plural.sharedObsidian.one",
    "plural.sharedObsidian.other",
    "plural.takeoutMatched.one",
    "plural.takeoutMatched.other",
    "plural.folderCounts.one",
    "plural.folderCounts.other",
    "branch.browser.chrome",
    "branch.browser.safari",
    "branch.updates.solstone",
    "branch.updates.journal",
    "branch.websites.macos15",
    "branch.websites.macos27",
    "branch.websites.macos273",
})

BRACKET_RE = re.compile(r"⟦[^⟦⟧]*⟧")
ASCII_WORD_RE = re.compile(r"[A-Za-z][A-Za-z0-9._:/-]*")
PHRASE_RES = tuple(re.compile(r"(?<![A-Za-z])" + re.escape(p) + r"(?![A-Za-z])") for p in ALLOWED_PHRASES)

MIN_RENDER_COUNT = 20
MIN_TOTAL_ENTRIES = 120


def transform_text_segment(segment: str) -> str:
    if not re.search(r"[A-Za-z]", segment):
        return segment
    leading_len = len(segment) - len(segment.lstrip())
    trailing_len = len(segment) - len(segment.rstrip())
    leading = segment[:leading_len]
    trailing = segment[len(segment) - trailing_len:] if trailing_len else ""
    core = segment[leading_len : len(segment) - trailing_len if trailing_len else len(segment)]

    parts: list[str] = []
    pos = 0
    for match in PROTECTED_INLINE_RE.finditer(core):
        if match.start() > pos:
            parts.append(core[pos : match.start()].translate(VOWEL_MAP))
        parts.append(match.group(0))
        pos = match.end()
    if pos < len(core):
        parts.append(core[pos:].translate(VOWEL_MAP))
    return f"{leading}⟦{''.join(parts)}⟧{trailing}"


def pseudo_localize_template(template: str) -> str:
    """Wrap each literal text segment between printf specifiers in ⟦...⟧."""
    out: list[str] = []
    pos = 0
    for match in PRINTF_RE.finditer(template):
        if match.start() > pos:
            out.append(transform_text_segment(template[pos : match.start()]))
        out.append(match.group(0))
        pos = match.end()
    if pos < len(template):
        out.append(transform_text_segment(template[pos:]))
    result = "".join(out)
    before = PRINTF_RE.findall(template)
    after = PRINTF_RE.findall(result)
    if before != after:
        raise ValueError(f"printf placeholder mismatch: {template!r} -> {result!r}")
    return result


def transform_strings_plist(data: bytes) -> tuple[bytes, int]:
    obj = plistlib.loads(data)
    if not isinstance(obj, dict):
        raise ValueError("Mac.strings root must be a dict")
    transformed = {}
    for key, value in obj.items():
        if not isinstance(value, str):
            raise ValueError(f"Mac.strings value for {key} is not a string")
        transformed[key] = pseudo_localize_template(value)
    return plistlib.dumps(transformed, fmt=plistlib.FMT_XML), len(transformed)


def transform_stringsdict_node(node):
    if not isinstance(node, dict):
        raise ValueError("Mac.stringsdict entry must be a dict")
    out = {}
    for key, value in node.items():
        if isinstance(value, dict):
            out[key] = transform_stringsdict_node(value)
        elif key in PLURAL_KEYS and isinstance(value, str):
            out[key] = pseudo_localize_template(value)
        else:
            out[key] = value
    return out


def transform_stringsdict_plist(data: bytes) -> tuple[bytes, int]:
    obj = plistlib.loads(data)
    if not isinstance(obj, dict):
        raise ValueError("Mac.stringsdict root must be a dict")
    transformed = {k: transform_stringsdict_node(v) for k, v in obj.items()}
    return plistlib.dumps(transformed, fmt=plistlib.FMT_XML), len(transformed)


def load_shipped_templates(root: Path) -> dict[str, list[str]]:
    """Every en-US template a message id ships as, keyed by message id."""
    config = json.loads((root / "i18n/targets.json").read_text())
    shipped: dict[str, list[str]] = {}
    for target, ids in config["targets"].items():
        table: dict[str, str] = {}
        en_dir = root / "Sources" / target / "Localization/en-US.lproj"
        strings_path = en_dir / "Mac.strings"
        if strings_path.is_file():
            table.update(plistlib.loads(strings_path.read_bytes()))
        sd_path = en_dir / "Mac.stringsdict"
        if sd_path.is_file():
            for key, value in plistlib.loads(sd_path.read_bytes()).items():
                table[key] = json.dumps(value, ensure_ascii=False)
        for msg_id in ids:
            value = table.get("m" + msg_id.encode("utf-8").hex())
            if value is not None:
                shipped.setdefault(msg_id, []).append(value)

    # The Info.plist tables are keyed by plist name, so targets.json names the message.
    for section, rel in (
        ("info", "i18n/generated/InfoPlist.xcstrings"),
        ("extension_info", "i18n/generated/Extension/InfoPlist.xcstrings"),
    ):
        path = root / rel
        entries = json.loads(path.read_text()).get("strings", {}) if path.is_file() else {}
        for plist_key, msg_id in config[section].items():
            unit = entries.get(plist_key, {}).get("localizations", {}).get("en-US", {}).get("stringUnit", {})
            if isinstance(unit.get("value"), str):
                shipped.setdefault(msg_id, []).append(unit["value"])
    return shipped


def check_protected_slots(root: Path) -> list[str]:
    """Verify every non-whitespace protected_slots literal survives unmutated in en-XA."""
    shipped = load_shipped_templates(root)
    failures: list[str] = []
    for meta_path in sorted((root / "i18n/catalog/meta").glob("*.json")):
        meta = json.loads(meta_path.read_text())
        slots = [s for s in meta.get("protected_slots", []) if s.get("kind") != "whitespace"]
        if not slots:
            continue
        msg_id = meta_path.stem
        sources = shipped.get(msg_id)
        if not sources:
            failures.append(f"{msg_id}: has protected slots but no generated en-US string to check")
            continue
        for source in sources:
            xa = pseudo_localize_template(source)
            for slot in slots:
                val = slot.get("value", "")
                if val and val not in source:
                    failures.append(f"{msg_id}: protected slot {slot.get('name')}={val!r} missing from {source!r}")
                elif val and val not in xa:
                    failures.append(f"{msg_id}: protected slot {slot.get('name')}={val!r} mutated in {xa!r}")
    return failures


def find_unbracketed_hits(text: str, scope: str = "ui") -> list[str]:
    stripped = text
    while BRACKET_RE.search(stripped):
        stripped = BRACKET_RE.sub(" ", stripped)
    # Remove whole-phrase allowed literals before scanning individual tokens.
    for rx in PHRASE_RES:
        stripped = rx.sub(" ", stripped)
    # Remove URLs, emails, and synthetic filesystem paths.
    stripped = re.sub(r"https?://[^\s,);]+", " ", stripped)
    stripped = re.sub(r"[^\s@]+@solstone\.app", " ", stripped)
    stripped = re.sub(r"/Users/FxOwner/[^\s,;)]*", " ", stripped)
    stripped = re.sub(r"~/[^\s,;)]*", " ", stripped)
    scoped = SCOPED_ALLOWED_TOKENS.get(scope, frozenset())

    hits: list[str] = []
    for match in ASCII_WORD_RE.finditer(stripped):
        token = match.group(0).strip(".,:;!?()[]{}\"'`<>")
        if not token:
            continue
        if token in ALLOWED_TOKENS or token in scoped:
            continue
        # Version-like or hex-like synthetic tokens (e.g., 2.0.99, v2.0.103).
        if re.fullmatch(r"v?\d+(?:\.\d+)+(?:-[A-Za-z0-9]+)?", token):
            continue
        # Allow pure single-letter ellipsis/dimension tokens only when synthetic? No, flag them.
        hits.append(token)
    return hits


def clone_bundle(src: Path, dst: Path) -> None:
    if sys.platform == "darwin":
        res = subprocess.run(["cp", "-cR", str(src), str(dst)], check=False)
        if res.returncode == 0:
            return
    shutil.copytree(src, dst, symlinks=True)


def stage_pseudo_xctest(bin_path: Path, stage_dir: Path) -> tuple[Path, dict[str, dict[str, int]]]:
    src_xctest = bin_path / "solstoneTests.xctest"
    if not src_xctest.is_dir():
        raise SystemExit(f"test bundle not found at {src_xctest}")
    dst_xctest = stage_dir / "solstoneTests.xctest"
    clone_bundle(src_xctest, dst_xctest)

    counts: dict[str, dict[str, int]] = {}
    for target in LOCALIZED_TARGETS:
        bundle_res = dst_xctest / "Contents/Resources" / f"solstone_{target}.bundle/Contents/Resources"
        en_dir = bundle_res / "en-US.lproj"
        if not en_dir.is_dir():
            raise SystemExit(f"missing en-US.lproj in staged bundle: {en_dir}")
        for child in list(bundle_res.iterdir()):
            if child.name.endswith(".lproj") and child.name != "en-US.lproj":
                shutil.rmtree(child)
        target_counts: dict[str, int] = {}
        strings_path = en_dir / "Mac.strings"
        if strings_path.is_file():
            out, n = transform_strings_plist(strings_path.read_bytes())
            strings_path.write_bytes(out)
            target_counts["strings"] = n
        sd_path = en_dir / "Mac.stringsdict"
        if sd_path.is_file():
            out, n = transform_stringsdict_plist(sd_path.read_bytes())
            sd_path.write_bytes(out)
            target_counts["stringsdict"] = n
        counts[target] = target_counts

    # Re-seal staged ad-hoc signature after replacing Resources in the clone.
    if shutil.which("codesign"):
        subprocess.run(["codesign", "--force", "--sign", "-", str(dst_xctest)], check=True)
    return dst_xctest, counts


def resolve_testing_helper() -> Path:
    swift_bin = Path(subprocess.check_output(["xcrun", "--find", "swift"], text=True).strip())
    helper = swift_bin.parent.parent / "libexec/swift/pm/swiftpm-testing-helper"
    if not helper.is_file():
        raise SystemExit(f"swiftpm-testing-helper not found at {helper}")
    return helper


def self_test_protected_slots() -> None:
    """Protected slots are checked in both Info.plist tables, and an unresolved one fails."""
    def slot(value: str) -> dict[str, object]:
        return {"protected_slots": [{"name": "company", "kind": "mark-word", "value": value}]}

    def table(key: str, value: str) -> str:
        unit = {"state": "translated", "value": value}
        return json.dumps({"strings": {key: {"localizations": {"en-US": {"stringUnit": unit}}}}})

    with tempfile.TemporaryDirectory(prefix="solstone-pseudo-selftest-") as temp:
        root = Path(temp)
        files = {
            "i18n/targets.json": json.dumps({
                "targets": {},
                "info": {"NSHumanReadableCopyright": "fx.info.kept"},
                "extension_info": {"NSHumanReadableCopyright": "fx.extension.mutated"},
            }),
            "i18n/generated/InfoPlist.xcstrings": table("NSHumanReadableCopyright", "made by sol pbc"),
            "i18n/generated/Extension/InfoPlist.xcstrings": table("NSHumanReadableCopyright", "made by fixture co"),
            "i18n/catalog/meta/fx.info.kept.json": json.dumps(slot("sol pbc")),
            "i18n/catalog/meta/fx.extension.mutated.json": json.dumps(slot("fixture co")),
            "i18n/catalog/meta/fx.unresolved.json": json.dumps(slot("sol pbc")),
            "i18n/catalog/meta/fx.noslots.json": json.dumps({}),
        }
        for rel, text in files.items():
            path = root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        failures = check_protected_slots(root)
        assert len(failures) == 2, failures
        assert failures[0].startswith("fx.extension.mutated:") and "mutated in" in failures[0], failures
        assert failures[1].startswith("fx.unresolved:") and "no generated en-US string" in failures[1], failures


def self_test() -> int:
    # Template wrapping occurs BEFORE placeholder interpolation.
    sample = pseudo_localize_template("no answer: %1$@")
    assert sample == "⟦nóó áánswéér:⟧ %1$@", f"unexpected: {sample!r}"
    assert find_unbracketed_hits(sample.replace("%1$@", "execution")) == ["execution"]
    assert find_unbracketed_hits(sample.replace("%1$@", "⟦rééáásóón⟧")) == []

    # Fixed marks stay verbatim inside brackets; plural keys leave metadata intact.
    brand = pseudo_localize_template("the solstone app by sol pbc")
    assert "solstone" in brand and "sol pbc" in brand and brand.startswith("⟦") and brand.endswith("⟧"), brand
    assert find_unbracketed_hits("⟦chóóséé⟧ Google Takeout ⟦óór⟧ FxVault") == ["Google", "Takeout"]
    assert find_unbracketed_hits("status") == ["status"]
    assert find_unbracketed_hits("unavailable") == ["unavailable"]
    assert find_unbracketed_hits("running") == ["running"]
    assert find_unbracketed_hits("pause") == ["pause"]
    assert find_unbracketed_hits("Google status") == ["Google", "status"]

    # Transform every committed en-US Mac.strings & Mac.stringsdict without mutating disk.
    total_strings = 0
    total_sd = 0
    for target in LOCALIZED_TARGETS:
        en_dir = ROOT / "Sources" / target / "Localization/en-US.lproj"
        sp = en_dir / "Mac.strings"
        assert sp.is_file(), f"missing {sp}"
        _, n = transform_strings_plist(sp.read_bytes())
        total_strings += n
        sdp = en_dir / "Mac.stringsdict"
        if sdp.is_file():
            _, n = transform_stringsdict_plist(sdp.read_bytes())
            total_sd += n
    self_test_protected_slots()
    ps_failures = check_protected_slots(ROOT)
    assert not ps_failures, "protected slot failures:\n" + "\n".join(ps_failures)
    print(f"pseudo-locale self-test ok: strings={total_strings} stringsdict={total_sd} protected_slots=ok")
    return 0


def run_check(args: argparse.Namespace) -> int:
    ps_failures = check_protected_slots(ROOT)
    if ps_failures:
        print("protected_slots failures:", file=sys.stderr)
        for line in ps_failures:
            print(f"  {line}", file=sys.stderr)
        if args.strict:
            return 1

    if not args.skip_build:
        subprocess.run(
            [str(ROOT / "scripts/with-import-reader"), "build", "--build-tests", *shlex.split(args.swift_flags)],
            cwd=ROOT,
            check=True,
        )
    bin_path = Path(
        subprocess.check_output(
            [str(ROOT / "scripts/with-import-reader"), "build", "--show-bin-path"],
            cwd=ROOT,
            text=True,
        ).strip()
    )
    platform_path = Path(
        subprocess.check_output(["xcrun", "--show-sdk-platform-path"], text=True).strip()
    )
    helper = resolve_testing_helper()

    stage_root = Path(tempfile.mkdtemp(prefix="solstone-pseudo-"))
    png_dir = Path(args.render_dir).resolve() if args.render_dir else stage_root / "pngs"
    png_dir.mkdir(parents=True, exist_ok=True)
    report_path = Path(args.report).resolve() if args.report else stage_root / "pseudo-locale-report.json"

    try:
        staged_xctest, bundle_counts = stage_pseudo_xctest(bin_path, stage_root)
        env = os.environ.copy()
        env["SOLSTONE_PSEUDO_LOCALE"] = "1"
        env["SOLSTONE_PSEUDO_LOCALE_REPORT"] = str(report_path)
        env["SOLSTONE_PSEUDO_LOCALE_PNG_DIR"] = str(png_dir)
        framework_paths = [
            str(platform_path / "Developer/Library/Frameworks"),
            str(bin_path),
            str(bin_path / "PackageFrameworks"),
        ]
        # SwiftPM/SwiftBuild may emit third-party xcframeworks under bin_path subdirectories.
        for candidate in (bin_path / "Sparkle.framework",):
            if candidate.is_dir():
                framework_paths.insert(0, str(candidate.parent))
        env["DYLD_FRAMEWORK_PATH"] = ":".join(dict.fromkeys(framework_paths))
        env["DYLD_LIBRARY_PATH"] = ":".join(
            dict.fromkeys([str(platform_path / "Developer/usr/lib"), str(bin_path)])
        )

        cmd = [
            str(helper),
            "--test-bundle-path",
            str(staged_xctest / "Contents/MacOS/solstoneTests"),
            "--testing-library",
            "swift-testing",
            "--filter",
            "PseudoLocaleTests",
        ]
        result = subprocess.run(cmd, cwd=ROOT, env=env, check=False)
        if result.returncode != 0:
            print(f"error: pseudo-locale test runner exited {result.returncode}", file=sys.stderr)
            return result.returncode

        if not report_path.is_file():
            print(f"error: expected report not written at {report_path}", file=sys.stderr)
            return 1

        report = json.loads(report_path.read_text())
        entries = report.get("entries", [])
        scenarios = set(report.get("scenarios", []))
        renders = report.get("renders", [])
        canaries = report.get("canaries", {})

        bad_canaries = sorted(t for t in LOCALIZED_TARGETS if not canaries.get(t, False))
        missing_scenarios = sorted(REQUIRED_SCENARIOS - scenarios)
        violations: list[dict[str, object]] = []
        for entry in entries:
            scope = entry.get("scope", "ui")
            text = entry.get("text", "")
            hits = find_unbracketed_hits(text, scope=scope)
            if hits:
                violations.append({
                    "id": entry.get("id", "?"),
                    "scope": scope,
                    "hits": hits,
                    "text": text,
                })

        summary = {
            "bundles": bundle_counts,
            "entries": len(entries),
            "scenarios": len(scenarios),
            "renders": len(renders),
            "bad_canaries": bad_canaries,
            "missing_scenarios": missing_scenarios,
            "protected_slot_failures": ps_failures,
            "violations": violations,
            "png_dir": str(png_dir),
            "report_path": str(report_path),
        }
        print(
            f"pseudo-locale: bundles={len(bundle_counts)} entries={len(entries)} "
            f"scenarios={len(scenarios)} renders={len(renders)} "
            f"bad_canaries={len(bad_canaries)} missing_scenarios={len(missing_scenarios)} "
            f"protected_slot_failures={len(ps_failures)} violations={len(violations)}"
        )
        print(f"report: {report_path}")
        print(f"renders: {png_dir}")

        if bad_canaries:
            print("error: failed en-XA canaries: " + ", ".join(bad_canaries), file=sys.stderr)
        if missing_scenarios:
            print("error: missing required scenarios: " + ", ".join(missing_scenarios), file=sys.stderr)
        if len(entries) < MIN_TOTAL_ENTRIES:
            print(f"error: too few entries ({len(entries)} < {MIN_TOTAL_ENTRIES})", file=sys.stderr)
        if len(renders) < MIN_RENDER_COUNT:
            print(f"error: too few rendered views ({len(renders)} < {MIN_RENDER_COUNT})", file=sys.stderr)
        for v in violations[:80]:
            print(f"  UNBRACKETED [{v['scope']}] {v['id']}: {v['hits']} -> {v['text']!r}", file=sys.stderr)
        if len(violations) > 80:
            print(f"  ... ({len(violations) - 80} more violations; see {report_path})", file=sys.stderr)

        failed = (
            bool(bad_canaries)
            or bool(missing_scenarios)
            or len(entries) < MIN_TOTAL_ENTRIES
            or len(renders) < MIN_RENDER_COUNT
            or (args.strict and (bool(violations) or bool(ps_failures)))
        )
        if args.json_out:
            Path(args.json_out).write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n")
        return 1 if failed else 0
    finally:
        if not args.keep_stage and not args.render_dir and not args.report:
            shutil.rmtree(stage_root, ignore_errors=True)
        elif not args.keep_stage:
            # Keep user-requested render_dir/report; remove staged xctest only.
            staged = stage_root / "solstoneTests.xctest"
            if staged.exists():
                shutil.rmtree(staged, ignore_errors=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--strict", action="store_true", help="Fail on any unallowlisted unbracketed run or protected-slot mutation.")
    parser.add_argument("--skip-build", action="store_true", help="Reuse already-built test bundle.")
    parser.add_argument("--swift-flags", default="", help="Extra flags for the test build, so it matches the app that ships.")
    parser.add_argument("--render-dir", help="Directory to retain rendered en-XA PNG screenshots.")
    parser.add_argument("--report", help="Path to write raw pseudo-locale report JSON.")
    parser.add_argument("--json-out", help="Path to write summary JSON with violations.")
    parser.add_argument("--keep-stage", action="store_true", help="Keep staged xctest directory for inspection.")
    parser.add_argument("--self-test", action="store_true", help="Run offline Python self-test over committed en-US resources.")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    return run_check(args)


if __name__ == "__main__":
    raise SystemExit(main())
