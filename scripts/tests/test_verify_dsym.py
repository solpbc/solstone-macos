"""Tests for scripts/verify_dsym.py (UUID parity and DWARF section verification)."""

from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPTS_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS_DIR))

import verify_dsym  # noqa: E402

SCRIPT = SCRIPTS_DIR / "verify_dsym.py"

ARM64_UUID = "E081245C-0EA3-3E67-9B23-E3FDB6D226B1"
X86_UUID = "E105A15F-8974-35A1-AA35-3F986F6BEED2"
OTHER_UUID = "11111111-2222-3333-4444-555555555555"

# Captured Apple otool -arch <arch> -l section layout for a real __DWARF segment.
VALID_OTOOL = """\
Load command 6
      cmd LC_SEGMENT_64
  cmdsize 552
  segname __DWARF
   vmaddr 0x0000000100005000
   vmsize 0x0000000000001000
  fileoff 8192
 filesize 832
   nsects 2
Section
  sectname __debug_line
   segname __DWARF
      addr 0x0000000100005000
      size 0x0000000000000070
    offset 8192
Section
  sectname __debug_info
   segname __DWARF
      addr 0x00000001000050b8
      size 0x0000000000000054
    offset 8376
"""

# Captured Apple otool layout when dsymutil runs on a stripped executable (no __debug_info/__debug_line).
STRIPPED_STUB_OTOOL = """\
Load command 6
      cmd LC_SEGMENT_64
  cmdsize 552
  segname __DWARF
   vmaddr 0x0000000100005000
   vmsize 0x0000000000001000
  fileoff 8192
 filesize 158
   nsects 2
Section
  sectname __debug_abbrev
   segname __DWARF
      addr 0x0000000100005000
      size 0x0000000000000001
Section
  sectname __debug_str
   segname __DWARF
      addr 0x0000000100005001
      size 0x0000000000000001
"""

ZERO_DEBUG_LINE_OTOOL = VALID_OTOOL.replace("0x0000000000000070", "0x0000000000000000")
WRONG_SEGMENT_OTOOL = VALID_OTOOL.replace("segname __DWARF", "segname __TEXT")


class VerifyDsymUnitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="verify-dsym-"))
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.binary = self.tmp / "solstone-terminal"
        self.binary.write_bytes(b"placeholder")
        self.dsym = self.tmp / "solstone-terminal.dSYM"
        dwarf_dir = self.dsym / "Contents" / "Resources" / "DWARF"
        dwarf_dir.mkdir(parents=True)
        self.payload = dwarf_dir / "solstone-terminal"
        self.payload.write_bytes(b"dwarf")

    def make_runner(self, *, bin_uuids=None, dsym_uuids=None, otool_by_arch=None):
        default_uuids = (
            f"UUID: {X86_UUID} (x86_64) {self.binary}\n"
            f"UUID: {ARM64_UUID} (arm64) {self.binary}\n"
        )
        default_dsym_uuids = (
            f"UUID: {X86_UUID} (x86_64) {self.payload}\n"
            f"UUID: {ARM64_UUID} (arm64) {self.payload}\n"
        )
        otool_map = otool_by_arch or {"arm64": VALID_OTOOL, "x86_64": VALID_OTOOL}

        def runner(argv: list[str]) -> str:
            if argv[0] == "dwarfdump":
                target = Path(argv[-1])
                if target == self.binary:
                    return default_uuids if bin_uuids is None else bin_uuids
                return default_dsym_uuids if dsym_uuids is None else dsym_uuids
            if argv[0] == "otool":
                arch = argv[2]
                return otool_map[arch]
            raise AssertionError(f"unexpected tool call: {argv}")

        return runner

    def test_matching_universal_passes(self):
        verified = verify_dsym.verify_dsym(
            self.binary,
            self.dsym,
            ["arm64", "x86_64"],
            runner=self.make_runner(),
        )
        self.assertEqual(verified["arm64"][0], ARM64_UUID)
        self.assertEqual(verified["x86_64"][0], X86_UUID)
        self.assertGreater(verified["arm64"][1]["__debug_info"], 0)
        self.assertGreater(verified["x86_64"][1]["__debug_line"], 0)

    def test_zero_or_duplicate_require_arch_rejected(self):
        with self.assertRaisesRegex(verify_dsym.VerifyError, "at least one --require-arch"):
            verify_dsym.verify_dsym(self.binary, self.dsym, [], runner=self.make_runner())
        with self.assertRaisesRegex(verify_dsym.VerifyError, "duplicate --require-arch"):
            verify_dsym.verify_dsym(
                self.binary, self.dsym, ["arm64", "arm64"], runner=self.make_runner()
            )

    def test_uuid_mismatch_on_one_architecture_fails(self):
        bad_dsym = (
            f"UUID: {OTHER_UUID} (x86_64) {self.payload}\n"
            f"UUID: {ARM64_UUID} (arm64) {self.payload}\n"
        )
        with self.assertRaisesRegex(verify_dsym.VerifyError, "UUID mismatch.*x86_64"):
            verify_dsym.verify_dsym(
                self.binary,
                self.dsym,
                ["arm64", "x86_64"],
                runner=self.make_runner(dsym_uuids=bad_dsym),
            )

    def test_missing_or_extra_architecture_fails(self):
        arm_only = f"UUID: {ARM64_UUID} (arm64) {self.binary}\n"
        with self.assertRaisesRegex(verify_dsym.VerifyError, "missing required architecture.*x86_64"):
            verify_dsym.verify_dsym(
                self.binary,
                self.dsym,
                ["arm64", "x86_64"],
                runner=self.make_runner(bin_uuids=arm_only),
            )
        with self.assertRaisesRegex(verify_dsym.VerifyError, "unexpected architecture.*x86_64"):
            verify_dsym.verify_dsym(
                self.binary,
                self.dsym,
                ["arm64"],
                runner=self.make_runner(),
            )

    def test_duplicate_or_unparseable_dwarfdump_output_fails(self):
        dup = (
            f"UUID: {ARM64_UUID} (arm64) {self.binary}\n"
            f"UUID: {OTHER_UUID} (arm64) {self.binary}\n"
        )
        with self.assertRaisesRegex(verify_dsym.VerifyError, "duplicate architecture"):
            verify_dsym.verify_dsym(
                self.binary,
                self.dsym,
                ["arm64"],
                runner=self.make_runner(bin_uuids=dup),
            )
        noisy = (
            "warning: unexpected noise\n"
            f"UUID: {ARM64_UUID} (arm64) {self.binary}\n"
        )
        with self.assertRaisesRegex(verify_dsym.VerifyError, "unexpected dwarfdump output"):
            verify_dsym.verify_dsym(
                self.binary,
                self.dsym,
                ["arm64"],
                runner=self.make_runner(bin_uuids=noisy),
            )
        with self.assertRaisesRegex(verify_dsym.VerifyError, "no UUID entries"):
            verify_dsym.verify_dsym(
                self.binary,
                self.dsym,
                ["arm64"],
                runner=self.make_runner(bin_uuids="\n"),
            )

    def test_missing_paths_wrong_name_or_multiple_dwarf_files_fail(self):
        with self.assertRaisesRegex(verify_dsym.VerifyError, "binary not found"):
            verify_dsym.verify_dsym(
                self.tmp / "missing", self.dsym, ["arm64"], runner=self.make_runner()
            )
        with self.assertRaisesRegex(verify_dsym.VerifyError, "dSYM bundle not found"):
            verify_dsym.verify_dsym(
                self.binary, self.tmp / "missing.dSYM", ["arm64"], runner=self.make_runner()
            )
        # Symlinked .dSYM bundle (e.g. Cargo split-debuginfo=packed symlink) rejected
        sym_dsym = self.tmp / "linked.dSYM"
        sym_dsym.symlink_to(self.dsym)
        with self.assertRaisesRegex(verify_dsym.VerifyError, "symlink"):
            verify_dsym.verify_dsym(
                self.binary, sym_dsym, ["arm64", "x86_64"], runner=self.make_runner()
            )
        sym_dsym.unlink()
        # Multiple files in Contents/Resources/DWARF/
        extra = self.payload.parent / "extra"
        extra.write_bytes(b"other")
        with self.assertRaisesRegex(verify_dsym.VerifyError, "expected exactly 1 file"):
            verify_dsym.verify_dsym(
                self.binary, self.dsym, ["arm64", "x86_64"], runner=self.make_runner()
            )
        extra.unlink()
        # Single file with mismatched name
        wrong = self.payload.parent / "solstone_terminal-abc123"
        self.payload.rename(wrong)
        with self.assertRaisesRegex(verify_dsym.VerifyError, "does not match binary"):
            verify_dsym.verify_dsym(
                self.binary, self.dsym, ["arm64", "x86_64"], runner=self.make_runner()
            )
        wrong.unlink()
        shutil.rmtree(self.dsym / "Contents" / "Resources" / "DWARF")
        with self.assertRaisesRegex(verify_dsym.VerifyError, "DWARF directory missing"):
            verify_dsym.verify_dsym(
                self.binary, self.dsym, ["arm64", "x86_64"], runner=self.make_runner()
            )

    def test_stripped_stub_asymmetric_zero_and_wrong_segment_fail(self):
        for label, otool_map in (
            ("stripped_stub", {"arm64": STRIPPED_STUB_OTOOL, "x86_64": STRIPPED_STUB_OTOOL}),
            ("asymmetric_x86_stub", {"arm64": VALID_OTOOL, "x86_64": STRIPPED_STUB_OTOOL}),
            ("asymmetric_x86_zero_line", {"arm64": VALID_OTOOL, "x86_64": ZERO_DEBUG_LINE_OTOOL}),
            ("wrong_segment", {"arm64": WRONG_SEGMENT_OTOOL, "x86_64": WRONG_SEGMENT_OTOOL}),
        ):
            with self.subTest(case=label):
                with self.assertRaisesRegex(verify_dsym.VerifyError, "missing or empty __DWARF"):
                    verify_dsym.verify_dsym(
                        self.binary,
                        self.dsym,
                        ["arm64", "x86_64"],
                        runner=self.make_runner(otool_by_arch=otool_map),
                    )

    def test_cli_reports_missing_tool_and_nonzero_exit_cleanly(self):
        empty_path_dir = self.tmp / "empty-bin"
        empty_path_dir.mkdir()
        env = dict(os.environ, PATH=str(empty_path_dir))
        res = subprocess.run(
            [sys.executable, str(SCRIPT), "--require-arch", "arm64", str(self.binary), str(self.dsym)],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("required tool not found: dwarfdump", res.stderr)
        self.assertNotIn("Traceback", res.stderr)

        failing = empty_path_dir / "dwarfdump"
        failing.write_text("#!/bin/sh\necho 'boom' >&2\nexit 3\n", encoding="utf-8")
        failing.chmod(0o755)
        res2 = subprocess.run(
            [sys.executable, str(SCRIPT), "--require-arch", "arm64", str(self.binary), str(self.dsym)],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(res2.returncode, 0)
        self.assertIn("exited 3: boom", res2.stderr)
        self.assertNotIn("Traceback", res2.stderr)


@unittest.skipUnless(
    sys.platform == "darwin"
    and all(shutil.which(t) for t in ("cc", "lipo", "dsymutil", "dwarfdump", "otool", "strip", "codesign")),
    "needs macOS toolchain",
)
class VerifyDsymMacToolchainTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="verify-dsym-mac-"))
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)

    def build_universal(self, name: str, return_val: int) -> Path:
        src = self.tmp / f"{name}.c"
        src.write_text(
            f"int helper_{name}(int x) {{ return x + {return_val}; }}\n"
            f"int main(void) {{ return helper_{name}(0); }}\n",
            encoding="utf-8",
        )
        slices = []
        for arch in ("arm64", "x86_64"):
            obj = self.tmp / f"{name}-{arch}.o"
            exe = self.tmp / f"{name}-{arch}"
            subprocess.run(["cc", "-c", "-g", "-arch", arch, str(src), "-o", str(obj)], check=True)
            subprocess.run(["cc", "-g", "-arch", arch, str(obj), "-o", str(exe)], check=True)
            slices.append(exe)
        universal = self.tmp / name
        subprocess.run(["lipo", "-create", "-output", str(universal), *(str(s) for s in slices)], check=True)
        return universal

    def run_cli(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            capture_output=True,
            text=True,
            check=False,
        )

    def test_real_universal_dsym_passes_and_both_falsification_controls_fail(self):
        binary = self.build_universal("demo", 0)
        dsym = self.tmp / "demo.dSYM"
        subprocess.run(["dsymutil", str(binary), "-o", str(dsym)], check=True)
        subprocess.run(["strip", str(binary)], check=True)
        subprocess.run(
            ["codesign", "--force", "--options", "runtime", "--timestamp=none", "--sign", "-", str(binary)],
            check=True,
            capture_output=True,
        )

        # Positive control: stripped + signed universal binary matches its dSYM on both arches.
        ok = self.run_cli("--require-arch", "arm64", "--require-arch", "x86_64", str(binary), str(dsym))
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
        self.assertIn("(arm64)", ok.stdout)
        self.assertIn("(x86_64)", ok.stdout)

        # Falsification control A: stripped binary fed to dsymutil creates a matching-UUID stub with no DWARF info/line.
        stub_dsym = self.tmp / "stub.dSYM"
        subprocess.run(["dsymutil", str(binary), "-o", str(stub_dsym)], check=True, capture_output=True)
        bad_stub = self.run_cli("--require-arch", "arm64", "--require-arch", "x86_64", str(binary), str(stub_dsym))
        self.assertNotEqual(bad_stub.returncode, 0, bad_stub.stdout + bad_stub.stderr)
        self.assertIn("missing or empty __DWARF", bad_stub.stderr)

        # Falsification control B: swap x86_64 slice with a freshly linked UUID so only arm64 matches.
        other = self.build_universal("other", 1)
        arm_slice = self.tmp / "orig-arm64"
        other_x86 = self.tmp / "other-x86_64-slice"
        mixed = self.tmp / "demo-mixed"
        subprocess.run(["lipo", str(binary), "-thin", "arm64", "-output", str(arm_slice)], check=True)
        subprocess.run(["lipo", str(other), "-thin", "x86_64", "-output", str(other_x86)], check=True)
        subprocess.run(["lipo", "-create", "-output", str(mixed), str(arm_slice), str(other_x86)], check=True)
        # Rename mixed to "demo" in a subdir so DWARF filename matches and only the x86_64 UUID differs.
        mixed_dir = self.tmp / "mixed"
        mixed_dir.mkdir()
        mixed_named = mixed_dir / "demo"
        mixed.rename(mixed_named)
        bad_uuid = self.run_cli("--require-arch", "arm64", "--require-arch", "x86_64", str(mixed_named), str(dsym))
        self.assertNotEqual(bad_uuid.returncode, 0, bad_uuid.stdout + bad_uuid.stderr)
        self.assertIn("UUID mismatch", bad_uuid.stderr)
        self.assertIn("x86_64", bad_uuid.stderr)


if __name__ == "__main__":
    unittest.main()
