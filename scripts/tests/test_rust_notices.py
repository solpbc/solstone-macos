# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (c) 2026 sol pbc

import subprocess
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_rust_notices as notices


class RustNoticesTest(unittest.TestCase):
    def test_inventory_matches_exact_versions(self):
        tree = """solstone-agent-sessions v0.1.0 (/repo/vendor/solstone-agent-sessions)
zstd v0.14.5
zstd-sys v2.2.0+zstd.1.6.0
spl-core v0.1.0 (https://github.com/solpbc/spl-rust?rev=6048b3b2)
libc v0.2.191
libc v0.2.191 (*)
cpufeatures v0.2.17
cpufeatures v0.3.0"""
        listed = notices.inventory("""zstd v0.14.5 (BSD-3-Clause)
zstd-sys v2.2.0+zstd.1.5.0 (BSD)
- libc 0.2.191
cpufeatures v0.2.17 (MIT)""")
        self.assertEqual(notices.dependencies(tree) - listed, {
            ("zstd-sys", "2.2.0+zstd.1.6.0"), ("cpufeatures", "0.3.0"),
        })

    def test_partial_target_cannot_pass(self):
        for bad in ("", "solstone-import-bridge v0.1.0 (/repo/ImportArchive)",
                    "libc v0.2.191\ninvalid", subprocess.CalledProcessError(1, "cargo")):
            with self.subTest(bad=bad), patch.object(Path, "read_text", return_value="- libc 0.2.191"), patch.object(
                subprocess, "check_output", side_effect=["libc v0.2.191", bad]
            ), self.assertRaises((SystemExit, subprocess.CalledProcessError)):
                notices.main()
