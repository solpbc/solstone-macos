import importlib.util
import json
import pathlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = REPO_ROOT / "scripts" / "release_identity.py"
MAKEFILE = REPO_ROOT / "Makefile"


def load_release_identity():
    spec = importlib.util.spec_from_file_location("release_identity", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module

class ReleaseIdentityTest(unittest.TestCase):
    def test_version_bump_preserves_the_rest_of_the_plist(self):
        module = load_release_identity()
        original = (REPO_ROOT / module.APP_CONFIG["sol"]["plist_path"]).read_bytes()
        self.assertIn(b"<!-- Localized values generated", original)
        before, build = module.read_info_plist(REPO_ROOT / module.APP_CONFIG["sol"]["plist_path"])
        with tempfile.TemporaryDirectory() as scratch:
            path = pathlib.Path(scratch) / "Info.plist"
            path.write_bytes(original)
            module.set_plist_version(path, "99.1.2", "9876")
            self.assertEqual(module.read_info_plist(path), ("99.1.2", 9876))
            self.assertEqual(
                path.read_bytes(),
                original.replace(f"<string>{before}</string>".encode(), b"<string>99.1.2</string>", 1)
                .replace(f"<string>{build}</string>".encode(), b"<string>9876</string>", 1),
            )

    def test_journal_build_qualified_identity_examples(self):
        module = load_release_identity()

        build14 = module.build_identity(
            "journal", short_version="1.0.12", bundle_version=14
        ).as_dict()
        build15 = module.build_identity(
            "journal", short_version="1.0.12", bundle_version=15, staging=True
        ).as_dict()

        self.assertEqual(build14["github_tag"], "journal-v1.0.12-build-14")
        self.assertEqual(build14["dmg_name"], "journal-1.0.12-build-14.dmg")
        self.assertEqual(
            build14["dmg_key"],
            "journal-macos/releases/v1.0.12/build-14/journal-1.0.12-build-14.dmg",
        )
        self.assertEqual(build14["github_title"], "journal 1.0.12 (build 14)")
        self.assertEqual(build14["appcast_item_title"], "journal 1.0.12 (build 14)")
        self.assertEqual(build14["changelog_key"], "1.0.12 (build 14)")

        self.assertEqual(build15["github_tag"], "journal-v1.0.12-build-15")
        self.assertEqual(build15["dmg_name"], "journal-1.0.12-build-15.dmg")
        self.assertEqual(
            build15["dmg_key"],
            "journal-macos/releases/v1.0.12/build-15/journal-1.0.12-build-15.dmg",
        )
        self.assertEqual(
            build15["enclosure_url"],
            "https://staging-updates.solstone.app/journal-macos/releases/v1.0.12/build-15/journal-1.0.12-build-15.dmg",
        )
        self.assertEqual(build15["appcast_url"], "https://staging-updates.solstone.app/journal-macos/appcast.xml")
        self.assertEqual(build14["appcast_url"], "https://updates.solstone.app/journal-macos/appcast.xml")
        self.assertEqual(build15["github_title"], "journal 1.0.12 (build 15)")
        self.assertEqual(build15["appcast_item_title"], "journal 1.0.12 (build 15)")
        self.assertEqual(build15["changelog_key"], "1.0.12 (build 15)")

    def test_sol_identity_is_current_byte_shape(self):
        module = load_release_identity()
        identity = module.build_identity("sol", short_version="1.2.3").as_dict()

        self.assertEqual(identity["github_tag"], "v1.2.3")
        self.assertEqual(identity["dmg_name"], "solstone-1.2.3.dmg")
        self.assertEqual(identity["github_title"], "solstone 1.2.3 for macos")
        self.assertEqual(identity["appcast_item_title"], "solstone 1.2.3")
        self.assertEqual(
            identity["dmg_key"], "solstone-macos/releases/v1.2.3/solstone-1.2.3.dmg"
        )
        self.assertEqual(identity["changelog_key"], "1.2.3")

    def test_cli_default_json_and_field_output(self):
        raw = subprocess.run(
            [
                str(SCRIPT),
                "identity",
                "--app",
                "journal",
                "--version",
                "1.0.12",
                "--build",
                "14",
            ],
            cwd=REPO_ROOT,
            check=True,
            capture_output=True,
            text=True,
        ).stdout
        self.assertEqual(json.loads(raw)["dmg_name"], "journal-1.0.12-build-14.dmg")

        field = subprocess.run(
            [
                str(SCRIPT),
                "identity",
                "--app",
                "journal",
                "--version",
                "1.0.12",
                "--build",
                "14",
                "--field",
                "changelog_key",
            ],
            cwd=REPO_ROOT,
            check=True,
            capture_output=True,
            text=True,
        ).stdout.strip()
        self.assertEqual(field, "1.0.12 (build 14)")

    def test_sol_cli_rejects_build_argument(self):
        proc = subprocess.run(
            [
                str(SCRIPT),
                "identity",
                "--app",
                "sol",
                "--version",
                "1.2.3",
                "--build",
                "99",
            ],
            cwd=REPO_ROOT,
            capture_output=True,
            text=True,
        )

        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("sol release identity is version-only", proc.stderr)


class MakefileJournalIdentityContractTest(unittest.TestCase):
    def test_solstone_and_paired_dmg_identity(self):
        text = MAKEFILE.read_text()

        self.assertIn(
            "BOTH_DMG_NAME          ?= $(shell python3 scripts/both_dmg.py name --inputs $(BOTH_DIR)/inputs.json 2>/dev/null)",
            text,
        )
        self.assertIn("DMG_VOLNAME            ?= solstone", text)
        self.assertIn('--volname "install solstone"', text)
        self.assertNotIn("solstone-and-journal-", text)
        self.assertNotIn('--volname "solstone + journal"', text)
        self.assertNotIn("BOTH_DMG_NAME          ?= sol-journal-$(DIST_VERSION).dmg", text)
        self.assertNotIn("DMG_VOLNAME            ?= sol\n", text)
        self.assertNotIn('--volname "sol + journal"', text)


def appcast(*builds):
    items = "".join(
        f"<item><sparkle:version>{build}</sparkle:version></item>" for build in builds
    )
    return (
        '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">'
        f"<channel>{items}</channel></rss>"
    ).encode()


LIVE = "https://updates.solstone.app/{prefix}/appcast.xml"
STAGING_SITE = "https://staging-updates.solstone.app/{prefix}/appcast.xml"


class CheckBuildUnconsumedTest(unittest.TestCase):
    def check(self, build, *, live=None, staging_site=None, app="sol"):
        prefix = "solstone-macos" if app == "sol" else "journal-macos"
        feeds = {
            LIVE.format(prefix=prefix): live,
            STAGING_SITE.format(prefix=prefix): staging_site,
        }
        module = load_release_identity()
        seen = []

        def fetch(url):
            seen.append(url)
            return feeds[url]

        module.fetch_feed = fetch
        module.check_build_unconsumed(app, build)
        self.assertEqual(sorted(seen), sorted(feeds))

    def test_each_feed_alone_consumes_its_builds(self):
        for feed in ("live", "staging_site"):
            for app in ("sol", "journal"):
                with self.subTest(feed=feed, app=app):
                    with self.assertRaises(SystemExit):
                        self.check(123, app=app, **{feed: appcast(117, 123)})
                    self.check(124, app=app, **{feed: appcast(117, 123)})

    def test_highest_build_across_feeds_wins(self):
        with self.assertRaises(SystemExit):
            self.check(122, live=appcast(120), staging_site=appcast(122))
        self.check(123, live=appcast(120), staging_site=appcast(122))

    def test_missing_feeds_hold_no_build(self):
        self.check(1)

    def test_unreadable_feed_refuses(self):
        with self.assertRaises(SystemExit):
            self.check(5, live=b"<rss", staging_site=appcast(1))


class FetchFeedTest(unittest.TestCase):
    def fetch(self, status, body=b"<rss/>"):
        module = load_release_identity()

        class Result:
            returncode = 0
            stdout = body + b"\n" + status
            stderr = b""

        with mock.patch.object(module.subprocess, "run", return_value=Result()):
            return module.fetch_feed("https://staging-updates.solstone.app/solstone-macos/appcast.xml")

    def test_not_found_is_an_empty_feed(self):
        self.assertIsNone(self.fetch(b"404"))

    def test_server_error_fails_closed(self):
        with self.assertRaises(SystemExit):
            self.fetch(b"503")


if __name__ == "__main__":
    unittest.main()
