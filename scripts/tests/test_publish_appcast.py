from __future__ import annotations

import importlib.util
import io
import os
import pathlib
import subprocess
import sys
import tempfile
import types
import unittest
from datetime import datetime, timezone
from unittest import mock


def load_publish_appcast():
    path = pathlib.Path(__file__).resolve().parents[1] / "publish-appcast.py"
    spec = importlib.util.spec_from_file_location("publish_appcast", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class ImportWithoutPyNaClTest(unittest.TestCase):
    def test_import_succeeds_without_pynacl(self):
        load_publish_appcast()


class BuildItemMarkdownFormatTest(unittest.TestCase):
    def test_description_has_sparkle_format_markdown(self):
        module = load_publish_appcast()
        item = module.build_item(
            module.APP_CONFIG["sol"],
            "1.3.0",
            9,
            "signature",
            123,
            "https://example.com/app.dmg",
            "### test\n- one",
        )
        description = item.find("description")

        self.assertIsNotNone(description)
        self.assertEqual(description.get(f"{{{module.SPARKLE_NS}}}format"), "markdown")

    def test_description_text_is_byte_identical_to_notes_argument(self):
        module = load_publish_appcast()
        notes = "### test\n- one"
        item = module.build_item(
            module.APP_CONFIG["sol"],
            "1.3.0",
            9,
            "signature",
            123,
            "https://example.com/app.dmg",
            notes,
        )
        description = item.find("description")

        self.assertIsNotNone(description)
        self.assertEqual(description.text, notes)

    def test_solstone_pubdate_can_be_frozen_and_dmg_name_is_solstone_prefixed(self):
        module = load_publish_appcast()
        config = module.APP_CONFIG["sol"]
        dmg_name = config["dmg_name"].format(version="1.2.3")
        item = module.build_item(
            config,
            "1.2.3",
            9,
            "signature",
            123,
            f"https://example.com/{dmg_name}",
            "notes",
            now=datetime(2026, 7, 5, 12, 34, tzinfo=timezone.utc),
        )

        self.assertEqual(dmg_name, "solstone-1.2.3.dmg")
        self.assertEqual(item.find("pubDate").text, "Sun, 05 Jul 2026 12:34:00 GMT")
        self.assertTrue(item.find("enclosure").get("url").endswith("/solstone-1.2.3.dmg"))


class AppConfigTest(unittest.TestCase):
    def test_per_app_mapping_isolated(self):
        module = load_publish_appcast()
        sol = module.APP_CONFIG["sol"]
        journal = module.APP_CONFIG["journal"]

        self.assertEqual(sol["prod_prefix"], "solstone-macos")
        self.assertEqual(sol["plist_path"], "Sources/solstone/Info.plist")
        self.assertEqual(sol["changelog_path"], "CHANGELOG.md")
        self.assertEqual(sol["dmg_name"].format(version="1.2.3"), "solstone-1.2.3.dmg")
        self.assertEqual(sol["item_title"].format(version="1.2.3"), "solstone 1.2.3")
        self.assertEqual(sol["seed_title"], "solstone")
        self.assertEqual(sol["seed_description"], "solstone for macos updates")

        self.assertEqual(journal["prod_prefix"], "journal-macos")
        self.assertEqual(journal["plist_path"], "Sources/journal/Info.plist")
        self.assertEqual(journal["changelog_path"], "CHANGELOG-journal.md")
        identity = module.build_identity("journal", short_version="1.0.0", bundle_version=14)
        self.assertEqual(journal["dmg_name"].format(version="1.0.0", build="14"), identity.dmg_name)
        self.assertEqual(journal["item_title"].format(version="1.0.0", build="14"), identity.appcast_item_title)
        self.assertNotEqual(journal["plist_path"], sol["plist_path"])

    def test_existing_appcast_adopts_current_channel_identity_without_changing_items(self):
        module = load_publish_appcast()
        config = module.APP_CONFIG["sol"]
        tree = module.seed_appcast(config, config["prod_prefix"])
        channel = tree.getroot().find("channel")
        channel.find("title").text = "old app name"
        channel.find("description").text = "old app description"
        item = module.build_item(
            config,
            "1.2.2",
            8,
            "signature",
            123,
            "https://example.com/old.dmg",
            "notes",
        )
        channel.append(item)
        item_before = module.ET.tostring(item)

        module.update_channel_identity(tree, config)

        self.assertEqual(channel.find("title").text, "solstone")
        self.assertEqual(channel.find("description").text, "solstone for macos updates")
        self.assertEqual(module.ET.tostring(channel.find("item")), item_before)

    def test_existing_appcast_requires_complete_channel_metadata(self):
        module = load_publish_appcast()
        config = module.APP_CONFIG["sol"]
        tree = module.seed_appcast(config, config["prod_prefix"])
        tree.getroot().find("channel").remove(tree.getroot().find("channel/title"))

        with self.assertRaises(SystemExit):
            module.update_channel_identity(tree, config)


class PreflightWranglerTest(unittest.TestCase):
    """The release-host wrangler/CF-auth gate must fail fast on a degraded OAuth
    token (the silent ~24h-cadence degrade) and pass only when whoami exits 0 AND
    lists the expected account id. subprocess.run is patched per-case (and
    restored) so the real wrangler is never invoked and no global state leaks."""

    def _assert_dies(self, fake_run):
        module = load_publish_appcast()
        with mock.patch.object(module.subprocess, "run", fake_run):
            with self.assertRaises(SystemExit) as ctx:
                module.preflight_wrangler()
        self.assertEqual(ctx.exception.code, 1)

    def test_passes_when_whoami_exit0_and_account_listed(self):
        module = load_publish_appcast()
        fake = lambda cmd, **kw: types.SimpleNamespace(
            returncode=0, stdout=f"account jer | {module.CF_ACCOUNT_ID}", stderr=""
        )
        with mock.patch.object(module.subprocess, "run", fake):
            module.preflight_wrangler()  # must not raise

    def test_passes_when_account_id_only_on_stderr(self):
        # wrangler routes the whoami table to stdout or stderr depending on
        # TTY/pipe detection — an id on stderr with a clean exit must still pass.
        module = load_publish_appcast()
        fake = lambda cmd, **kw: types.SimpleNamespace(
            returncode=0, stdout="", stderr=f"account jer | {module.CF_ACCOUNT_ID}"
        )
        with mock.patch.object(module.subprocess, "run", fake):
            module.preflight_wrangler()  # must not raise

    def test_dies_when_whoami_nonzero(self):
        self._assert_dies(
            lambda cmd, **kw: types.SimpleNamespace(
                returncode=1,
                stdout="Failed to automatically retrieve account IDs",
                stderr="incorrect permissions on your API token",
            )
        )

    def test_dies_when_account_id_absent(self):
        self._assert_dies(
            lambda cmd, **kw: types.SimpleNamespace(
                returncode=0, stdout="account other | deadbeefdeadbeefdeadbeefdeadbeef", stderr=""
            )
        )

    def test_dies_when_wrangler_missing(self):
        def missing(cmd, **kwargs):
            raise FileNotFoundError()

        self._assert_dies(missing)


class PreflightR2Test(unittest.TestCase):
    def fake_modules(self, fake_client):
        class FakeConfig:
            def __init__(self, **kwargs):
                self.kwargs = kwargs

        fake_boto3 = types.ModuleType("boto3")
        fake_boto3.client = fake_client
        fake_config_module = types.ModuleType("botocore.config")
        fake_config_module.Config = FakeConfig
        fake_botocore = types.ModuleType("botocore")
        fake_botocore.config = fake_config_module
        return {
            "boto3": fake_boto3,
            "botocore": fake_botocore,
            "botocore.config": fake_config_module,
        }

    def test_preflight_r2_lists_bucket_with_upload_client_kwargs(self):
        module = load_publish_appcast()
        client_calls = []
        list_calls = []

        class FakeClient:
            def list_objects_v2(self, **kwargs):
                list_calls.append(kwargs)
                return {}

        def fake_client(service, **kwargs):
            client_calls.append((service, kwargs))
            return FakeClient()

        with mock.patch.dict(sys.modules, self.fake_modules(fake_client)), \
             mock.patch.object(module, "load_r2_credentials", return_value={
                 "endpoint": "https://r2.example",
                 "access_key_id": "access",
                 "secret_access_key": "secret",
             }):
            module.preflight_r2()

        self.assertEqual(len(client_calls), 1)
        service, kwargs = client_calls[0]
        self.assertEqual(service, "s3")
        self.assertEqual(kwargs["endpoint_url"], "https://r2.example")
        self.assertEqual(kwargs["aws_access_key_id"], "access")
        self.assertEqual(kwargs["aws_secret_access_key"], "secret")
        self.assertEqual(kwargs["region_name"], "auto")
        self.assertEqual(kwargs["config"].kwargs, {"signature_version": "s3v4"})
        self.assertEqual(list_calls, [{"Bucket": module.R2_BUCKET, "MaxKeys": 1}])

    def test_preflight_r2_client_error_dies(self):
        module = load_publish_appcast()

        class FakeClient:
            def list_objects_v2(self, **kwargs):
                raise RuntimeError("denied")

        def fake_client(service, **kwargs):
            return FakeClient()

        with mock.patch.dict(sys.modules, self.fake_modules(fake_client)), \
             mock.patch.object(module, "load_r2_credentials", return_value={
                 "endpoint": "https://r2.example",
                 "access_key_id": "access",
                 "secret_access_key": "secret",
             }):
            with self.assertRaises(SystemExit) as ctx:
                module.preflight_r2()

        self.assertEqual(ctx.exception.code, 1)


class UploadRoutingTest(unittest.TestCase):
    def test_small_upload_uses_wrangler(self):
        module = load_publish_appcast()
        with tempfile.NamedTemporaryFile() as tmp:
            tmp.write(b"small")
            tmp.flush()
            calls = []

            def fake_run(cmd, **kwargs):
                calls.append(cmd)
                return types.SimpleNamespace(returncode=0, stdout="", stderr="")

            with mock.patch.object(module, "run", fake_run), mock.patch.object(module, "upload_r2_s3") as s3:
                module.upload(tmp.name, "path/object.txt", "text/plain")

        self.assertFalse(s3.called)
        self.assertEqual(calls[0][0:4], ["wrangler", "r2", "object", "put"])
        self.assertIn("solstone-updates/path/object.txt", calls[0])

    def test_large_upload_uses_r2_s3_fallback(self):
        module = load_publish_appcast()
        with tempfile.NamedTemporaryFile() as tmp:
            with mock.patch.object(os.path, "getsize", return_value=module.WRANGLER_MAX_UPLOAD_BYTES + 1), \
                 mock.patch.object(module, "run") as run, \
                 mock.patch.object(module, "upload_r2_s3") as s3:
                module.upload(tmp.name, "path/object.dmg", "application/x-apple-diskimage")

        self.assertFalse(run.called)
        s3.assert_called_once_with(tmp.name, "path/object.dmg", "application/x-apple-diskimage")


class AppcastMergeTest(unittest.TestCase):
    def make_item(self, module, version, build, url):
        identity = module.build_identity("journal", short_version=version, bundle_version=build)
        return module.build_item(
            module.APP_CONFIG["journal"],
            version,
            build,
            f"signature-{build}",
            123 + build,
            url,
            f"notes {build}",
            item_title=identity.appcast_item_title,
        )

    def item_versions(self, module, tree):
        channel = tree.getroot().find("channel")
        return [
            item.find(f"{{{module.SPARKLE_NS}}}version").text
            for item in channel.findall("item")
        ]

    def test_two_same_short_version_builds_remain_present_and_ordered(self):
        module = load_publish_appcast()
        config = module.APP_CONFIG["journal"]
        tree = module.seed_appcast(config, config["prod_prefix"])
        identity14 = module.build_identity("journal", short_version="1.0.12", bundle_version=14)
        identity15 = module.build_identity("journal", short_version="1.0.12", bundle_version=15)

        module.merge_item(
            tree,
            self.make_item(module, "1.0.12", 14, identity14.enclosure_url),
            14,
        )
        module.merge_item(
            tree,
            self.make_item(module, "1.0.12", 15, identity15.enclosure_url),
            15,
        )

        channel = tree.getroot().find("channel")
        items = channel.findall("item")
        self.assertEqual(self.item_versions(module, tree), ["15", "14"])
        self.assertEqual(
            [
                item.find(f"{{{module.SPARKLE_NS}}}shortVersionString").text
                for item in items
            ],
            ["1.0.12", "1.0.12"],
        )
        self.assertEqual(items[0].find("enclosure").get("url"), identity15.enclosure_url)
        self.assertEqual(items[1].find("enclosure").get("url"), identity14.enclosure_url)

    def test_decimal_build_10_orders_newer_than_9(self):
        module = load_publish_appcast()
        config = module.APP_CONFIG["journal"]
        tree = module.seed_appcast(config, config["prod_prefix"])

        module.merge_item(tree, self.make_item(module, "1.0.12", 9, "https://example/9"), 9)
        module.merge_item(tree, self.make_item(module, "1.0.12", 10, "https://example/10"), 10)

        self.assertEqual(self.item_versions(module, tree), ["10", "9"])

    def test_later_short_version_with_non_increasing_build_is_rejected(self):
        module = load_publish_appcast()
        config = module.APP_CONFIG["journal"]
        tree = module.seed_appcast(config, config["prod_prefix"])
        module.merge_item(tree, self.make_item(module, "1.0.12", 15, "https://example/15"), 15)

        with self.assertRaises(SystemExit):
            module.merge_item(tree, self.make_item(module, "1.0.13", 14, "https://example/14"), 14)

        self.assertEqual(self.item_versions(module, tree), ["15"])

    def test_equal_or_lower_build_rejected_without_rewrite(self):
        module = load_publish_appcast()
        config = module.APP_CONFIG["journal"]
        tree = module.seed_appcast(config, config["prod_prefix"])
        module.merge_item(tree, self.make_item(module, "1.0.12", 14, "https://example/14"), 14)

        with self.assertRaises(SystemExit):
            module.merge_item(tree, self.make_item(module, "1.0.12", 14, "https://example/new"), 14)

        channel = tree.getroot().find("channel")
        items = channel.findall("item")
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0].find("enclosure").get("url"), "https://example/14")

    def test_missing_or_malformed_existing_sparkle_version_fails_closed(self):
        module = load_publish_appcast()
        for existing_text in (None, "not-an-int"):
            with self.subTest(existing_text=existing_text):
                config = module.APP_CONFIG["journal"]
                tree = module.seed_appcast(config, config["prod_prefix"])
                channel = tree.getroot().find("channel")
                item = module.ET.SubElement(channel, "item")
                if existing_text is not None:
                    module.ET.SubElement(
                        item, f"{{{module.SPARKLE_NS}}}version"
                    ).text = existing_text

                with self.assertRaises(SystemExit):
                    module.merge_item(
                        tree,
                        self.make_item(module, "1.0.12", 14, "https://example/14"),
                        14,
                    )


class FakeClientError(Exception):
    def __init__(self, code, status):
        super().__init__(code)
        self.response = {
            "Error": {"Code": code},
            "ResponseMetadata": {"HTTPStatusCode": status},
        }


class JournalDmgCreateOnlyTest(unittest.TestCase):
    def identity(self, module):
        return module.build_identity("journal", short_version="1.0.12", bundle_version=14)

    def temp_dmg(self, payload=b"journal dmg bytes"):
        tmp = tempfile.NamedTemporaryFile(delete=False)
        tmp.write(payload)
        tmp.close()
        self.addCleanup(lambda: pathlib.Path(tmp.name).unlink(missing_ok=True))
        return tmp.name, payload

    def test_absent_journal_dmg_uses_create_only_multipart(self):
        module = load_publish_appcast()
        identity = self.identity(module)
        path, payload = self.temp_dmg()
        sha = module.hash_file_sha256(path)
        calls = []

        class FakeClient:
            def head_object(self, **kwargs):
                calls.append(("head", kwargs))
                raise FakeClientError("404", 404)

            def create_multipart_upload(self, **kwargs):
                calls.append(("create", kwargs))
                return {"UploadId": "upload-1"}

            def upload_part(self, **kwargs):
                calls.append(("part", kwargs))
                return {"ETag": '"part-etag"'}

            def complete_multipart_upload(self, **kwargs):
                calls.append(("complete", kwargs))
                return {}

        with mock.patch.object(module, "create_r2_client", return_value=FakeClient()):
            module.upload_journal_dmg_create_or_reuse(
                path,
                identity,
                "application/x-apple-diskimage",
                len(payload),
                sha,
            )

        self.assertEqual(calls[0][0], "head")
        create = calls[1][1]
        self.assertEqual(create["Key"], identity.dmg_key)
        self.assertEqual(create["Metadata"]["sha256"], sha)
        self.assertEqual(create["Metadata"]["short-version"], "1.0.12")
        self.assertEqual(create["Metadata"]["bundle-version"], "14")
        self.assertEqual(calls[2][1]["Body"], payload)
        self.assertEqual(calls[3][1]["IfNoneMatch"], "*")

    def test_identical_existing_journal_dmg_skips_upload(self):
        module = load_publish_appcast()
        identity = self.identity(module)
        path, payload = self.temp_dmg()
        sha = module.hash_file_sha256(path)
        calls = []

        class FakeClient:
            def head_object(self, **kwargs):
                calls.append(("head", kwargs))
                return {"ContentLength": len(payload), "Metadata": {"sha256": sha}}

            def get_object(self, **kwargs):
                calls.append(("get", kwargs))
                return {"Body": io.BytesIO(payload), "ETag": '"etag-1"'}

            def create_multipart_upload(self, **kwargs):
                calls.append(("create", kwargs))
                return {"UploadId": "upload-1"}

        with mock.patch.object(module, "create_r2_client", return_value=FakeClient()):
            module.upload_journal_dmg_create_or_reuse(
                path,
                identity,
                "application/x-apple-diskimage",
                len(payload),
                sha,
            )

        self.assertEqual([name for name, _ in calls], ["head", "get"])

    def test_spoofed_metadata_sha_with_different_remote_bytes_is_rejected(self):
        module = load_publish_appcast()
        identity = self.identity(module)
        path, payload = self.temp_dmg(b"journal dmg bytes")
        sha = module.hash_file_sha256(path)
        tampered = b"journal dmg byteZ"
        self.assertEqual(len(tampered), len(payload))
        calls = []

        class FakeClient:
            def head_object(self, **kwargs):
                calls.append(("head", kwargs))
                # Metadata falsely claims the expected sha256!
                return {"ContentLength": len(payload), "Metadata": {"sha256": sha}}

            def get_object(self, **kwargs):
                calls.append(("get", kwargs))
                return {"Body": io.BytesIO(tampered), "ETag": '"etag-tampered"'}

            def create_multipart_upload(self, **kwargs):
                calls.append(("create", kwargs))
                return {"UploadId": "upload-1"}

        with mock.patch.object(module, "create_r2_client", return_value=FakeClient()):
            with self.assertRaises(SystemExit):
                module.upload_journal_dmg_create_or_reuse(
                    path,
                    identity,
                    "application/x-apple-diskimage",
                    len(payload),
                    sha,
                )

        self.assertEqual([name for name, _ in calls], ["head", "get"])

    def test_nonidentical_existing_journal_dmg_fails_before_writes(self):
        module = load_publish_appcast()
        identity = self.identity(module)
        path, payload = self.temp_dmg()
        calls = []

        class FakeClient:
            def head_object(self, **kwargs):
                calls.append(("head", kwargs))
                return {"ContentLength": len(payload), "Metadata": {"sha256": "0" * 64}}

            def get_object(self, **kwargs):
                calls.append(("get", kwargs))
                return {"Body": io.BytesIO(b"X" * len(payload)), "ETag": '"etag-diff"'}

            def create_multipart_upload(self, **kwargs):
                calls.append(("create", kwargs))
                return {"UploadId": "upload-1"}

        with mock.patch.object(module, "create_r2_client", return_value=FakeClient()):
            with self.assertRaises(SystemExit):
                module.upload_journal_dmg_create_or_reuse(
                    path,
                    identity,
                    "application/x-apple-diskimage",
                    len(payload),
                    module.hash_file_sha256(path),
                )

        self.assertEqual([name for name, _ in calls], ["head", "get"])

    def test_missing_sha_or_length_mismatch_or_metadata_only_dict_fails_closed(self):
        module = load_publish_appcast()
        # Passing a raw HEAD metadata dict without an S3 client must fail closed.
        with self.assertRaises(SystemExit):
            module.prove_existing_journal_dmg(
                {"ContentLength": 17, "Metadata": {"sha256": "a" * 64}},
                r2_key="key",
                expected_length=17,
                expected_sha256="a" * 64,
            )

        for body_bytes, head in (
            (b"a" * 17, {"ContentLength": 18}),
            (b"a" * 16, {"ContentLength": 17}),
            (b"a" * 18, {"ContentLength": 17}),
            (b"b" * 17, {"ContentLength": 17}),
        ):
            class FakeClient:
                def __init__(self, b):
                    self._b = b

                def get_object(self, **kwargs):
                    return {"Body": io.BytesIO(self._b), "ETag": '"e"'}

            with self.subTest(body_len=len(body_bytes), head=head):
                with self.assertRaises(SystemExit):
                    module.prove_existing_journal_dmg(
                        FakeClient(body_bytes),
                        r2_key="key",
                        expected_length=17,
                        expected_sha256=module.sha256_bytes(b"a" * 17),
                        head=head,
                    )

    def test_preflight_to_complete_race_aborts_without_success(self):
        module = load_publish_appcast()
        identity = self.identity(module)
        calls = []

        class FakeClient:
            def head_object(self, **kwargs):
                raise FakeClientError("404", 404)

            def create_multipart_upload(self, **kwargs):
                return {"UploadId": "upload-1"}

            def upload_part(self, **kwargs):
                return {"ETag": '"part-etag"'}

            def complete_multipart_upload(self, **kwargs):
                calls.append(("complete", kwargs))
                raise FakeClientError("PreconditionFailed", 412)

            def abort_multipart_upload(self, **kwargs):
                calls.append(("abort", kwargs))

        with tempfile.TemporaryDirectory() as tmp:
            old_cwd = os.getcwd()
            os.chdir(tmp)
            try:
                pathlib.Path(identity.dmg_name).write_bytes(b"journal dmg bytes")
                tree = module.seed_appcast(
                    module.APP_CONFIG["journal"],
                    module.APP_CONFIG["journal"]["prod_prefix"],
                )
                with mock.patch.object(sys, "argv", [
                    "publish-appcast.py",
                    "1.0.12",
                    "--app",
                    "journal",
                    "--build",
                    "14",
                    "--support-checkout",
                    tmp,
                ]), \
                     mock.patch.object(module, "preflight_wrangler"), \
                     mock.patch.object(module, "preflight_r2"), \
                     mock.patch.object(module, "enforce_first_bridge_guard"), \
                     mock.patch.object(module, "load_private_key", return_value=object()), \
                     mock.patch.object(module, "sign_dmg", return_value=("signature", module.WRANGLER_MAX_UPLOAD_BYTES + 1)), \
                     mock.patch.object(module, "read_info_plist", return_value=14), \
                     mock.patch.object(module, "extract_release_notes", return_value="notes"), \
                     mock.patch.object(module, "fetch_appcast", return_value=tree), \
                     mock.patch.object(module, "create_r2_client", return_value=FakeClient()), \
                     mock.patch.object(module, "upload") as upload:
                    with self.assertRaises(SystemExit):
                        module.main()
            finally:
                os.chdir(old_cwd)

        self.assertEqual([name for name, _ in calls], ["complete", "abort"])
        self.assertEqual(calls[0][1]["IfNoneMatch"], "*")
        upload.assert_not_called()

    def test_zero_byte_journal_dmg_fails_before_multipart_create(self):
        module = load_publish_appcast()
        identity = self.identity(module)
        calls = []

        class FakeClient:
            def create_multipart_upload(self, **kwargs):
                calls.append(("create", kwargs))
                return {"UploadId": "upload-1"}

        with tempfile.NamedTemporaryFile() as tmp:
            with self.assertRaises(SystemExit):
                module.complete_create_only_multipart(
                    FakeClient(),
                    local_path=tmp.name,
                    identity=identity,
                    content_type="application/x-apple-diskimage",
                    length=0,
                    sha256="a" * 64,
                )

        self.assertEqual(calls, [])


class Appcast404Test(unittest.TestCase):
    def test_404_without_first_publish_dies(self):
        module = load_publish_appcast()

        def fake_run(cmd, **kwargs):
            return types.SimpleNamespace(returncode=0, stdout="404", stderr="")

        with mock.patch.object(sys, "argv", ["publish-appcast.py", "1.3.31", "--app", "sol", "--source-checkout", "."]), \
             mock.patch.object(module, "preflight_wrangler"), \
             mock.patch.object(module, "preflight_r2"), \
             mock.patch.object(module, "create_r2_client", return_value=object()), \
             mock.patch.object(module, "enforce_first_bridge_guard"), \
             mock.patch.object(module, "load_private_key", return_value=object()), \
             mock.patch.object(module, "sign_dmg", return_value=("signature", 123)), \
             mock.patch.object(module, "read_info_plist", return_value=31), \
             mock.patch.object(module, "extract_release_notes", return_value="notes"), \
             mock.patch.object(module, "run", fake_run), \
             mock.patch.object(module, "seed_appcast", wraps=module.seed_appcast) as seed, \
             mock.patch.object(module, "upload") as upload:
            with self.assertRaises(SystemExit) as ctx:
                module.main()

        self.assertEqual(ctx.exception.code, 1)
        seed.assert_not_called()
        upload.assert_not_called()

    def test_404_with_first_publish_seeds(self):
        module = load_publish_appcast()

        def fake_run(cmd, **kwargs):
            return types.SimpleNamespace(returncode=0, stdout="404", stderr="")

        with mock.patch.object(sys, "argv", ["publish-appcast.py", "1.3.31", "--app", "sol", "--source-checkout", ".", "--first-publish"]), \
             mock.patch.object(module, "preflight_wrangler"), \
             mock.patch.object(module, "preflight_r2"), \
             mock.patch.object(module, "create_r2_client", return_value=object()), \
             mock.patch.object(module, "enforce_first_bridge_guard"), \
             mock.patch.object(module, "load_private_key", return_value=object()), \
             mock.patch.object(module, "sign_dmg", return_value=("signature", 123)), \
             mock.patch.object(module, "read_info_plist", return_value=31), \
             mock.patch.object(module, "extract_release_notes", return_value="notes"), \
             mock.patch.object(module, "run", fake_run), \
             mock.patch.object(module, "seed_appcast", wraps=module.seed_appcast) as seed, \
             mock.patch.object(module, "upload") as upload, \
             mock.patch.object(module, "head_check"):
            module.main()

        seed.assert_called_once_with(module.APP_CONFIG["sol"], module.APP_CONFIG["sol"]["prod_prefix"])
        self.assertEqual(upload.call_count, 2)

    def test_journal_identity_gate_runs_before_publish_side_effects(self):
        module = load_publish_appcast()
        with mock.patch.object(sys, "argv", [
            "publish-appcast.py",
            "1.0.0",
            "--app",
            "journal",
            "--build",
            "14",
        ]), \
             mock.patch.object(module, "read_info_plist", side_effect=SystemExit(1)), \
             mock.patch.object(module, "preflight_wrangler") as wrangler, \
             mock.patch.object(module, "preflight_r2") as r2:
            with self.assertRaises(SystemExit):
                module.main()

        wrangler.assert_not_called()
        r2.assert_not_called()

    def test_journal_dmg_failure_prevents_appcast_upload(self):
        module = load_publish_appcast()

        def fake_run(cmd, **kwargs):
            return types.SimpleNamespace(returncode=0, stdout="404", stderr="")

        with mock.patch.object(sys, "argv", [
            "publish-appcast.py",
            "1.0.0",
            "--app",
            "journal",
            "--build",
            "14",
            "--support-checkout",
            ".",
            "--first-publish",
        ]), \
             mock.patch.object(module, "preflight_wrangler"), \
             mock.patch.object(module, "preflight_r2"), \
             mock.patch.object(module, "create_r2_client", return_value=object()), \
             mock.patch.object(module, "enforce_first_bridge_guard"), \
             mock.patch.object(module, "load_private_key", return_value=object()), \
             mock.patch.object(module, "sign_dmg", return_value=("signature", 123)), \
             mock.patch.object(module, "hash_file_sha256", return_value="a" * 64), \
             mock.patch.object(module, "read_info_plist", return_value=14), \
             mock.patch.object(module, "extract_release_notes", return_value="notes"), \
             mock.patch.object(module, "run", fake_run), \
             mock.patch.object(module, "upload_journal_dmg_create_or_reuse", side_effect=SystemExit(1)), \
             mock.patch.object(module, "upload") as upload:
            with self.assertRaises(SystemExit):
                module.main()

        upload.assert_not_called()


class PostQuantumModeAndGuardTest(unittest.TestCase):
    def test_production_mode_rejects_endpoint_and_now_overrides(self):
        module = load_publish_appcast()
        for extra in (
            ["--s3-endpoint", "http://127.0.0.1:9000"],
            ["--public-base-url", "http://127.0.0.1:9000"],
            ["--now", "1700000000"],
            ["--sparkle-pub-key-b64", module.SPARKLE_PUBLIC_ED_KEY_B64],
        ):
            with self.subTest(extra=extra):
                with mock.patch.object(sys, "argv", ["publish-appcast.py", "2.0.90", "--app", "sol", *extra]):
                    with self.assertRaises(SystemExit) as ctx:
                        module.main()
                self.assertEqual(ctx.exception.code, 1)

    def test_fixture_mode_rejects_non_loopback_and_missing_pair(self):
        module = load_publish_appcast()
        for extra in (
            ["--fixture-mode"],
            ["--fixture-mode", "--s3-endpoint", "http://127.0.0.1:9000"],
            ["--fixture-mode", "--s3-endpoint", "https://updates.example.com", "--public-base-url", "http://127.0.0.1:9000"],
            ["--fixture-mode", "--s3-endpoint", "http://127.0.0.1:9000", "--public-base-url", "https://updates.solstone.app"],
            ["--fixture-mode", "--s3-endpoint", "http://10.0.0.1:9000", "--public-base-url", "http://127.0.0.1:9000"],
        ):
            with self.subTest(extra=extra):
                with mock.patch.object(sys, "argv", ["publish-appcast.py", "2.0.90", "--app", "sol", *extra]):
                    with self.assertRaises(SystemExit) as ctx:
                        module.main()
                self.assertEqual(ctx.exception.code, 1)

    def test_non_production_root_rejected_outside_fixture_mode(self):
        module = load_publish_appcast()
        with tempfile.NamedTemporaryFile(delete=False) as tf:
            tf.write(b"\x42" * module.ROOT_PUB_LEN)
            root_path = tf.name
        self.addCleanup(lambda: pathlib.Path(root_path).unlink(missing_ok=True))

        with self.assertRaises(SystemExit):
            module.load_root_pin(root_path, fixture_mode=False)

        loaded_path, loaded_bytes, kid = module.load_root_pin(root_path, fixture_mode=True)
        self.assertEqual(loaded_path, pathlib.Path(root_path))
        self.assertEqual(len(loaded_bytes), module.ROOT_PUB_LEN)
        self.assertEqual(kid, module.sha256_bytes(b"\x42" * module.ROOT_PUB_LEN))

    def test_native_prod_requires_explicit_checkout_flag(self):
        module = load_publish_appcast()
        with mock.patch.object(sys, "argv", ["publish-appcast.py", "2.0.90", "--app", "sol"]), \
             mock.patch.object(module, "read_info_plist", return_value=171):
            with self.assertRaises(SystemExit):
                module.main()

        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("MACOS_SUPPORT_ROOT", None)
            with mock.patch.object(sys, "argv", ["publish-appcast.py", "2.0.103", "--app", "journal", "--build", "155"]), \
                 mock.patch.object(module, "read_info_plist", return_value=155):
                with self.assertRaises(SystemExit):
                    module.main()

    def test_s3_get_object_distinguishes_404_from_errors(self):
        module = load_publish_appcast()

        class NotFoundClient:
            def get_object(self, **kwargs):
                raise FakeClientError("NoSuchKey", 404)

        self.assertIsNone(module.s3_get_object(NotFoundClient(), "k"))

        for code, status in (("AccessDenied", 403), ("InternalError", 500), ("ServiceUnavailable", 503)):
            class ErrClient:
                def __init__(self, c, s):
                    self.c, self.s = c, s

                def get_object(self, **kwargs):
                    raise FakeClientError(self.c, self.s)

            with self.subTest(code=code, status=status):
                with self.assertRaises(SystemExit):
                    module.s3_get_object(ErrClient(code, status), "k")

        class NoEtagClient:
            def get_object(self, **kwargs):
                return {"Body": io.BytesIO(b"hello")}

        with self.assertRaises(SystemExit):
            module.s3_get_object(NoEtagClient(), "k")

    def test_deterministic_cbor_rejects_malformed_inputs(self):
        module = load_publish_appcast()
        for bad_name, raw in (
            ("non_canonical_uint", bytes([0x18, 0x05])),
            ("indefinite_array", bytes([0x9F, 0xFF])),
            ("float_simple", bytes([0xF5])),
            ("bad_tag", bytes([0xC1, 0x00])),
            ("trailing_bytes", bytes([0x01, 0x02])),
            ("unsorted_map", bytes([0xA2, 0x61, ord("b"), 0x01, 0x61, ord("a"), 0x02])),
            ("duplicate_map_key", bytes([0xA2, 0x61, ord("a"), 0x01, 0x61, ord("a"), 0x02])),
        ):
            with self.subTest(bad_name=bad_name):
                with self.assertRaises(ValueError):
                    module.decode_deterministic_cbor(raw)

    def test_first_bridge_guard_checkout_and_pointer_checks(self):
        module = load_publish_appcast()
        needle = b"\xAB" * module.ROOT_PUB_LEN
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            root_pub = root / "test-root.pub"
            root_pub.write_bytes(needle)

            pre = root / "pre-checkout"
            bdir = pre / "vendor/sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework/Versions/B"
            bdir.mkdir(parents=True)
            (bdir / "Autoupdate").write_bytes(b"pre-bridge-autoupdate")
            (bdir / "Sparkle").write_bytes(b"pre-bridge-sparkle")
            # Clean pre-bridge checkout passes.
            module.inspect_checkout_for_pq_pin(pre, [needle])

            # Active pointer (HTTP 200) refuses native-only.
            class ActiveClient:
                def get_object(self, **kwargs):
                    return {"Body": io.BytesIO(b"offer"), "ETag": '"e1"'}

            with self.assertRaises(SystemExit):
                module.enforce_first_bridge_guard(
                    ActiveClient(),
                    app="sol",
                    dmg_path=str(root / "missing.dmg"),
                    checkout_dir=pre,
                    fixture_mode=True,
                    root_pub_arg=str(root_pub),
                )

            # Bridge pin embedded in checkout binary refuses.
            (bdir / "Autoupdate").write_bytes(b"hdr" + needle + b"trl")
            with self.assertRaises(SystemExit):
                module.inspect_checkout_for_pq_pin(pre, [needle])

            # Pin file present in checkout refuses.
            (bdir / "Autoupdate").write_bytes(b"clean")
            pin_file = pre / module.DEFAULT_ROOT_PUB_REL
            pin_file.parent.mkdir(parents=True, exist_ok=True)
            pin_file.write_bytes(needle)
            with self.assertRaises(SystemExit):
                module.inspect_checkout_for_pq_pin(pre, [needle])

            # 404 pointer + clean checkout + uninspectable DMG fails closed.
            pin_file.unlink()
            bad_dmg = root / "corrupt.dmg"
            bad_dmg.write_bytes(b"not a valid disk image")

            class AbsentClient:
                def get_object(self, **kwargs):
                    raise FakeClientError("NoSuchKey", 404)

            with self.assertRaises(SystemExit):
                module.enforce_first_bridge_guard(
                    AbsentClient(),
                    app="sol",
                    dmg_path=str(bad_dmg),
                    checkout_dir=pre,
                    fixture_mode=True,
                    root_pub_arg=str(root_pub),
                )


    def test_direct_private_gate_receipt_verification_and_missing_refusal(self):
        module = load_publish_appcast()
        # Missing --pq-private-gate-receipt on a new candidate fails before preflight_r2 / any write.
        with mock.patch.object(
            sys,
            "argv",
            [
                "publish-appcast.py",
                "2.0.90",
                "--app",
                "sol",
                "--pq-offer",
                "offer.cose",
                "--pq-trust-bundle",
                "trust.cbor",
                "--pq-signer",
                "/bin/true",
            ],
        ), mock.patch.object(module, "preflight_r2") as pre_r2:
            with self.assertRaises(SystemExit) as ctx:
                module.main()
        self.assertEqual(ctx.exception.code, 1)
        pre_r2.assert_not_called()

        # Missing --pq-identity-record or --pq-gate-report on new candidate -> refuses before preflight_r2!
        for extra_args in (
            ["--pq-private-gate-receipt", "pg.json"],
            ["--pq-private-gate-receipt", "pg.json", "--pq-identity-record", "id.json"],
            ["--pq-private-gate-receipt", "pg.json", "--pq-gate-report", "rg.json"],
        ):
            with self.subTest(extra_args=extra_args):
                with mock.patch.object(
                    sys,
                    "argv",
                    [
                        "publish-appcast.py",
                        "2.0.90",
                        "--app",
                        "sol",
                        "--pq-offer",
                        "offer.cose",
                        "--pq-trust-bundle",
                        "trust.cbor",
                        "--pq-signer",
                        "/bin/true",
                        *extra_args,
                    ],
                ), mock.patch.object(module, "preflight_r2") as pre_r2:
                    with self.assertRaises(SystemExit) as ctx:
                        module.main()
                self.assertEqual(ctx.exception.code, 1)
                pre_r2.assert_not_called()

        # Pointer-only (--activate-served / --renew) missing --published-receipt -> refuses before preflight_r2!
        for mode_flag in ("--activate-served", "--renew"):
            with self.subTest(mode_flag=mode_flag):
                with mock.patch.object(
                    sys,
                    "argv",
                    [
                        "publish-appcast.py",
                        "2.0.89",
                        "--app",
                        "sol",
                        "--build",
                        "170",
                        mode_flag,
                        "--pq-offer",
                        "offer.cose",
                        "--pq-trust-bundle",
                        "trust.cbor",
                        "--pq-signer",
                        "/bin/true",
                    ],
                ), mock.patch.object(module, "preflight_r2") as pre_r2:
                    with self.assertRaises(SystemExit) as ctx:
                        module.main()
                self.assertEqual(ctx.exception.code, 1)
                pre_r2.assert_not_called()

        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            src_commit = "1" * 40
            id_doc = {
                "schema": module.PRESIGN_IDENTITY_SCHEMA,
                "product": "solstone-macos",
                "bundle_id": "app.solstone.observer",
                "version": "2.0.90",
                "build": 171,
                "coordinate": "2.0.90-r171",
                "dmg_sha256": "a" * 64,
                "bytes": 1234,
                "source_commit": src_commit,
            }
            id_path = root / "id.json"
            id_path.write_text(module.json.dumps(id_doc), encoding="utf-8")
            gate_doc = {
                "result": "PASS",
                "failure": None,
                "profile": "sol",
                "observations": {
                    "product_commit": src_commit,
                    "sol_commit": src_commit,
                    "rig_dmg_sha256": {"sol_dmg": "a" * 64},
                    "rig_offer_sha256": {"sol_offer": "b" * 64},
                },
                "lanes": [
                    {"lane": "fresh-use", "result": "PASS", "exit_code": 0},
                    {"lane": "v2-upgrade-sol", "result": "PASS", "exit_code": 0},
                ],
                "steps": [
                    {"step": "preflight", "exit_code": 0},
                    {"step": "sync", "exit_code": 0},
                    {"step": "fresh-use", "exit_code": 0},
                    {"step": "v2-upgrade-sol", "exit_code": 0},
                    {"step": "spl-link", "exit_code": 0},
                    {"step": "verify", "exit_code": 0},
                ],
                "remote_delivery": {"result": "PASS", "exit_code": 0},
            }
            gate_path = root / "release-gate.json"
            gate_path.write_text(module.json.dumps(gate_doc), encoding="utf-8")
            base_receipt = {
                "schema": module.PRIVATE_GATE_SCHEMA,
                "result": "PASS",
                "gate_result": "PASS",
                "profile": "sol",
                "product": "solstone-macos",
                "lane": "release",
                "bundle_id": "app.solstone.observer",
                "coordinate": "2.0.90-r171",
                "source_commit": src_commit,
                "dmg_sha256": "a" * 64,
                "dmg_bytes": 1234,
                "offer_sha256": "b" * 64,
                "observed_offer_sha256": "b" * 64,
                "identity_record_sha256": module.sha256_bytes(id_path.read_bytes()),
                "gate_report_sha256": module.sha256_bytes(gate_path.read_bytes()),
                "checked_lanes": [
                    {"name": "fresh-use", "result": "PASS"},
                    {"name": "v2-upgrade-sol", "result": "PASS"},
                ],
                "origin": module.BASE_URL,
                "ordinary_owner_tls": True,
                "hosts_restored": True,
                "ca_removed": True,
            }
            rpath = root / "private-gate.json"
            rpath.write_text(module.json.dumps(base_receipt), encoding="utf-8")
            info = module.verify_private_gate_receipt(
                str(rpath),
                expected_product="solstone-macos",
                expected_coordinate="2.0.90-r171",
                expected_dmg_sha256="a" * 64,
                expected_dmg_bytes=1234,
                expected_offer_sha256="b" * 64,
                identity_record_path=str(id_path),
                gate_report_path=str(gate_path),
            )
            self.assertEqual(info["profile"], "sol")
            self.assertEqual(info["observed_offer_sha256"], "b" * 64)
            self.assertEqual(info["checked_lanes"], ["fresh-use", "v2-upgrade-sol"])

            # Direct Python call omitting identity_record_path or gate_report_path must fail!
            for empty_kwargs in (
                {"identity_record_path": "", "gate_report_path": str(gate_path)},
                {"identity_record_path": str(id_path), "gate_report_path": ""},
            ):
                with self.assertRaises(SystemExit):
                    module.verify_private_gate_receipt(
                        str(rpath),
                        expected_product="solstone-macos",
                        expected_coordinate="2.0.90-r171",
                        expected_dmg_sha256="a" * 64,
                        expected_dmg_bytes=1234,
                        expected_offer_sha256="b" * 64,
                        **empty_kwargs,
                    )

            for field, bad_val in (
                ("result", "FAIL"),
                ("profile", "journal"),
                ("profile", "unknown"),
                ("source_commit", "2" * 40),
                ("dmg_sha256", "c" * 64),
                ("dmg_bytes", 9999),
                ("offer_sha256", "d" * 64),
                ("observed_offer_sha256", "d" * 64),
                ("identity_record_sha256", "e" * 64),
                ("gate_report_sha256", "f" * 64),
                ("checked_lanes", []),
                ("checked_lanes", [{"name": "fresh-use", "result": "PASS"}]),
                ("checked_lanes", [{"name": "fresh-use", "result": "PASS"}, {"name": "v2-upgrade-sol", "result": "FAIL"}]),
                ("hosts_restored", False),
                ("ca_removed", False),
                ("ordinary_owner_tls", False),
            ):
                mut = dict(base_receipt)
                mut[field] = bad_val
                rpath.write_text(module.json.dumps(mut), encoding="utf-8")
                with self.subTest(field=field, bad_val=bad_val):
                    with self.assertRaises(SystemExit):
                        module.verify_private_gate_receipt(
                            str(rpath),
                            expected_product="solstone-macos",
                            expected_coordinate="2.0.90-r171",
                            expected_dmg_sha256="a" * 64,
                            expected_dmg_bytes=1234,
                            expected_offer_sha256="b" * 64,
                            identity_record_path=str(id_path),
                            gate_report_path=str(gate_path),
                        )

            # Gate report mutations (re-hashing receipt gate_report_sha256 so we isolate gate checks):
            # 1) Different rig-observed offer digest over IDENTICAL DMG bytes!
            # 2) Missing rig_offer_sha256
            # 3) Wrong profile (journal profile used for solstone-macos)
            # 4) Missing required lane (paired missing v2-upgrade-journal)
            # 5) Missing required step (verify)
            # 6) Non-PASS remote_delivery
            # 7) Non-null failure
            # 8) Mismatched source commit
            def _check_bad_gate(gmut: dict, rmut_extra: dict | None = None) -> None:
                gp = root / "bad-gate.json"
                gp.write_text(module.json.dumps(gmut), encoding="utf-8")
                rm = dict(base_receipt)
                rm["gate_report_sha256"] = module.sha256_bytes(gp.read_bytes())
                if rmut_extra:
                    rm.update(rmut_extra)
                rp = root / "bad-rec.json"
                rp.write_text(module.json.dumps(rm), encoding="utf-8")
                with self.assertRaises(SystemExit):
                    module.verify_private_gate_receipt(
                        str(rp),
                        expected_product="solstone-macos",
                        expected_coordinate="2.0.90-r171",
                        expected_dmg_sha256="a" * 64,
                        expected_dmg_bytes=1234,
                        expected_offer_sha256="b" * 64,
                        identity_record_path=str(id_path),
                        gate_report_path=str(gp),
                    )

            g_diff_offer = module.json.loads(module.json.dumps(gate_doc))
            g_diff_offer["observations"]["rig_offer_sha256"]["sol_offer"] = "9" * 64
            _check_bad_gate(g_diff_offer)

            g_no_offer = module.json.loads(module.json.dumps(gate_doc))
            del g_no_offer["observations"]["rig_offer_sha256"]
            _check_bad_gate(g_no_offer)

            g_paired_incomplete = module.json.loads(module.json.dumps(gate_doc))
            g_paired_incomplete["profile"] = "paired"
            _check_bad_gate(g_paired_incomplete, {"profile": "paired"})

            g_no_verify_step = module.json.loads(module.json.dumps(gate_doc))
            g_no_verify_step["steps"] = [s for s in g_no_verify_step["steps"] if s["step"] != "verify"]
            _check_bad_gate(g_no_verify_step)

            g_bad_delivery = module.json.loads(module.json.dumps(gate_doc))
            g_bad_delivery["remote_delivery"] = {"result": "FAIL", "exit_code": 1}
            _check_bad_gate(g_bad_delivery)

            g_nonnull_fail = module.json.loads(module.json.dumps(gate_doc))
            g_nonnull_fail["failure"] = {"class": "gate"}
            _check_bad_gate(g_nonnull_fail)

            g_bad_commit = module.json.loads(module.json.dumps(gate_doc))
            g_bad_commit["observations"]["sol_commit"] = "2" * 40
            _check_bad_gate(g_bad_commit)


class FakeStagingS3:
    def __init__(self, fail_on_key=None):
        self.calls = []
        self.objects = {}
        self.fail_on_key = fail_on_key

    def _record(self, op, bucket, key):
        self.calls.append((op, bucket, key))
        if self.fail_on_key == key:
            raise RuntimeError("injected failure")

    def put_object(self, *, Bucket, Key, Body, ContentType, CacheControl):
        self._record("put_object", Bucket, Key)
        self.objects[Key] = (bytes(Body), CacheControl)

    def upload_file(self, local_path, bucket, key, ExtraArgs):
        self._record("upload_file", bucket, key)
        self.objects[key] = (pathlib.Path(local_path).read_bytes(), ExtraArgs["CacheControl"])


class StagingPublishTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = pathlib.Path(self.tmp.name)
        self.dmg = root / "candidate.dmg"
        self.dmg.write_bytes(b"dmg-bytes-v1")
        self.offer = root / "offer.cose"
        self.offer.write_bytes(b"offer-bytes")
        self.trust = root / "trust.cbor"
        self.trust.write_bytes(b"trust-bytes")
        self.receipt = root / "staged.json"

    def tearDown(self):
        self.tmp.cleanup()

    def argv(self, app="sol", extra=()):
        base = ["publish-appcast.py", "2.0.91", "--app", app]
        if app == "journal":
            base += ["--build", "156"]
        return base + [
            "--staging",
            "--dmg", str(self.dmg),
            "--pq-offer", str(self.offer),
            "--pq-trust-bundle", str(self.trust),
            "--receipt-out", str(self.receipt),
            *extra,
        ]

    def run_main(self, argv, *, client=None, inspect_offer=None, readback=None):
        module = load_publish_appcast()
        client = client or FakeStagingS3()
        readbacks = []

        def fake_readback(base_url, key, sha, length):
            readbacks.append((base_url, key))
            if readback is not None:
                readback(base_url, key, sha, length)

        with mock.patch.object(sys, "argv", argv), \
             mock.patch.object(module, "read_info_plist", side_effect=lambda v, p, b=None: int(b) if b else 172), \
             mock.patch.object(module, "load_private_key", return_value=object()), \
             mock.patch.object(module, "sign_dmg", side_effect=lambda key, path: ("sig", os.path.getsize(path))), \
             mock.patch.object(module, "extract_release_notes", return_value="notes"), \
             mock.patch.object(module, "inspect_trust_bundle_cbor", return_value={"generation": 3}) as inspect_trust, \
             mock.patch.object(module, "inspect_mac_offer_cbor", side_effect=inspect_offer) as inspect_offer_mock, \
             mock.patch.object(module, "create_r2_client", return_value=client), \
             mock.patch.object(module, "preflight_r2", side_effect=AssertionError("staging must not touch the live bucket")), \
             mock.patch.object(module, "preflight_wrangler", side_effect=AssertionError("staging does not use wrangler")), \
             mock.patch.object(module, "upload", side_effect=AssertionError("staging does not use wrangler")), \
             mock.patch.object(module, "verify_public_readback", side_effect=fake_readback):
            module.main()
        return module, client, inspect_offer_mock, inspect_trust, readbacks

    def test_sol_stages_live_layout_on_the_staging_bucket_only(self):
        module, client, inspect_offer, _, readbacks = self.run_main(self.argv())

        self.assertEqual(
            [(op, key) for op, _, key in client.calls],
            [
                ("upload_file", "solstone-macos/releases/v2.0.91/solstone-2.0.91.dmg"),
                ("put_object", "solstone/update-auth/v1/trust.cbor"),
                ("put_object", "solstone/update-auth/v1/solstone-macos/release/offer.cose"),
                ("put_object", "solstone-macos/appcast.xml"),
            ],
        )
        self.assertEqual({bucket for _, bucket, _ in client.calls}, {"solstone-updates-staging"})
        self.assertTrue(all(cache == module.NO_STORE_CACHE for _, cache in client.objects.values()))
        appcast = client.objects["solstone-macos/appcast.xml"][0].decode()
        self.assertIn(
            'url="https://staging-updates.solstone.app/solstone-macos/releases/v2.0.91/solstone-2.0.91.dmg"',
            appcast,
        )
        self.assertNotIn("https://updates.solstone.app/solstone-macos/releases", appcast)
        self.assertEqual(
            sorted(key for _, key in readbacks),
            sorted(key for _, _, key in client.calls),
        )
        self.assertEqual({base for base, _ in readbacks}, {"https://staging-updates.solstone.app"})
        kwargs = inspect_offer.call_args.kwargs
        self.assertEqual(kwargs["expected_product"], "solstone-macos")
        self.assertEqual(kwargs["expected_version"], "2.0.91")
        self.assertEqual(kwargs["expected_build"], 172)
        self.assertEqual(kwargs["expected_path"], "solstone-macos/releases/v2.0.91/solstone-2.0.91.dmg")
        self.assertEqual(kwargs["expected_length"], len(b"dmg-bytes-v1"))
        self.assertEqual(kwargs["expected_sha256"], module.sha256_bytes(b"dmg-bytes-v1"))
        receipt = __import__("json").loads(self.receipt.read_text())
        self.assertEqual(receipt["offer_sha256"], module.sha256_bytes(b"offer-bytes"))
        self.assertEqual(receipt["dmg_sha256"], module.sha256_bytes(b"dmg-bytes-v1"))

    def test_journal_stages_build_scoped_live_layout(self):
        _, client, inspect_offer, _, _ = self.run_main(self.argv(app="journal"))

        keys = [key for _, _, key in client.calls]
        self.assertEqual(keys[0], "journal-macos/releases/v2.0.91/build-156/journal-2.0.91-build-156.dmg")
        self.assertEqual(keys[2], "solstone/update-auth/v1/solstone-journal-macos/release/offer.cose")
        self.assertEqual(keys[3], "journal-macos/appcast.xml")
        self.assertEqual({bucket for _, bucket, _ in client.calls}, {"solstone-updates-staging"})
        self.assertEqual(inspect_offer.call_args.kwargs["expected_product"], "solstone-journal-macos")
        self.assertEqual(inspect_offer.call_args.kwargs["expected_build"], 156)

    def test_offer_that_does_not_cover_the_dmg_writes_nothing(self):
        client = FakeStagingS3()
        with self.assertRaises(SystemExit):
            self.run_main(self.argv(), client=client, inspect_offer=SystemExit(1))
        self.assertEqual(client.calls, [])

    def test_staging_requires_offer_and_trust(self):
        for drop in ("--pq-offer", "--pq-trust-bundle"):
            argv = self.argv()
            i = argv.index(drop)
            del argv[i:i + 2]
            client = FakeStagingS3()
            with self.subTest(drop=drop), self.assertRaises(SystemExit):
                self.run_main(argv, client=client)
            self.assertEqual(client.calls, [])

    def test_live_only_flags_are_refused_before_any_write(self):
        for extra in (
            ["--renew"],
            ["--activate-served"],
            ["--first-publish"],
            ["--pq-gate-report", "r.json"],
            ["--pq-identity-record", "i.json"],
            ["--pq-private-gate-receipt", "g.json"],
            ["--published-receipt", "p.json"],
            ["--allow-revoked-peer", "solstone-linux-tree"],
            ["--source-checkout", "."],
            ["--support-checkout", "."],
            ["--pq-git-repo", "."],
            ["--pq-git-repo", ""],
            ["--pq-policy", "p.json"],
            ["--pq-transition", "t.json"],
            ["--pq-signer", "/bin/true"],
            ["--pq-signer-sha256", "0" * 64],
            ["--pq-root-pub", "root.pub"],
        ):
            client = FakeStagingS3()
            stderr = io.StringIO()
            with self.subTest(extra=extra), self.assertRaises(SystemExit), mock.patch.object(sys, "stderr", stderr):
                self.run_main(self.argv(extra=extra), client=client)
            self.assertEqual(client.calls, [])
            self.assertIn("staging is pre-gate", stderr.getvalue())

    def test_restaging_a_version_overwrites_with_the_new_bytes(self):
        client = FakeStagingS3()
        self.run_main(self.argv(), client=client)
        self.dmg.write_bytes(b"dmg-bytes-v2-rebuilt")
        self.run_main(self.argv(), client=client)
        self.assertEqual(
            client.objects["solstone-macos/releases/v2.0.91/solstone-2.0.91.dmg"][0],
            b"dmg-bytes-v2-rebuilt",
        )

    def test_rerun_after_failure_before_the_appcast_completes(self):
        client = FakeStagingS3(fail_on_key="solstone-macos/appcast.xml")
        with self.assertRaises(SystemExit):
            self.run_main(self.argv(), client=client)
        self.assertNotIn("solstone-macos/appcast.xml", client.objects)
        client.fail_on_key = None
        self.run_main(self.argv(), client=client)
        self.assertIn("solstone-macos/appcast.xml", client.objects)


class HarnessPinGateCommitTest(unittest.TestCase):
    """Tests for harness-pin-only linear descendant gate commit binding."""

    def _git(self, repo: pathlib.Path, *args: str) -> str:
        env = {
            **os.environ,
            "GIT_AUTHOR_NAME": "Test Author",
            "GIT_AUTHOR_EMAIL": "test@example.com",
            "GIT_COMMITTER_NAME": "Test Author",
            "GIT_COMMITTER_EMAIL": "test@example.com",
        }
        proc = subprocess.run(
            ["git", "-C", str(repo), *args],
            env=env,
            capture_output=True,
            text=True,
            check=True,
        )
        return proc.stdout.strip()

    def _init_repo(self, root: pathlib.Path, pin_rel: str, initial_pin: str) -> tuple[pathlib.Path, str]:
        repo = root / "repo"
        repo.mkdir()
        self._git(repo, "init", "-q", "-b", "main")
        (repo / "App.swift").write_text("let version = 1\n", encoding="utf-8")
        pin_file = repo / pin_rel
        pin_file.parent.mkdir(parents=True, exist_ok=True)
        pin_file.write_text(f"{initial_pin}\n", encoding="utf-8")
        self._git(repo, "add", ".")
        self._git(repo, "commit", "-q", "-m", "base release commit")
        return repo, self._git(repo, "rev-parse", "HEAD")

    def _write_gate_fixtures(
        self,
        module,
        root: pathlib.Path,
        *,
        product: str,
        source_commit: str,
        obs_commit: str,
        harness_pin: str | None = None,
        harness_head: str | None = None,
        receipt_extra: dict | None = None,
        omit_receipt_gate_commit: bool = False,
        omit_receipt_diff_only: bool = False,
    ) -> tuple[pathlib.Path, pathlib.Path, pathlib.Path]:
        spec = module.MAC_PRODUCT_SPEC[product]
        profile = "sol" if product == "solstone-macos" else "journal"
        lanes = list(module.GATE_PROFILE_REQUIREMENTS[profile]["lanes"])
        steps = list(module.GATE_PROFILE_REQUIREMENTS[profile]["steps"])
        id_doc = {
            "schema": module.PRESIGN_IDENTITY_SCHEMA,
            "product": product,
            "bundle_id": spec["bundle_id"],
            "version": "2.0.94",
            "build": 176,
            "coordinate": "2.0.94-r176",
            "source_commit": source_commit,
            "dmg_sha256": "a" * 64,
            "bytes": 1234,
        }
        id_path = root / "identity.json"
        id_path.write_text(module.json.dumps(id_doc), encoding="utf-8")

        obs = {
            spec["gate_commit_key"]: obs_commit,
            "rig_dmg_sha256": {spec["gate_dmg_key"]: "a" * 64},
            "rig_offer_sha256": {spec["gate_offer_key"]: "b" * 64},
        }
        if harness_pin is not None:
            obs["harness_pin"] = harness_pin
        if harness_head is not None:
            obs["harness_head"] = harness_head

        gate_doc = {
            "result": "PASS",
            "failure": None,
            "profile": profile,
            "observations": obs,
            "lanes": [{"lane": ln, "result": "PASS", "exit_code": 0} for ln in lanes],
            "steps": [{"step": st, "exit_code": 0} for st in steps],
            "remote_delivery": {"result": "PASS", "exit_code": 0},
        }
        gate_path = root / "release-gate.json"
        gate_path.write_text(module.json.dumps(gate_doc), encoding="utf-8")

        receipt_doc = {
            "schema": module.PRIVATE_GATE_SCHEMA,
            "result": "PASS",
            "gate_result": "PASS",
            "profile": profile,
            "product": product,
            "lane": "release",
            "bundle_id": spec["bundle_id"],
            "coordinate": "2.0.94-r176",
            "source_commit": source_commit,
            "dmg_sha256": "a" * 64,
            "dmg_bytes": 1234,
            "offer_sha256": "b" * 64,
            "observed_offer_sha256": "b" * 64,
            "identity_record_sha256": module.sha256_bytes(id_path.read_bytes()),
            "gate_report_sha256": module.sha256_bytes(gate_path.read_bytes()),
            "checked_lanes": [{"name": ln, "result": "PASS"} for ln in lanes],
            "origin": module.BASE_URL,
            "ordinary_owner_tls": True,
            "hosts_restored": True,
            "ca_removed": True,
        }
        if obs_commit != source_commit:
            if not omit_receipt_gate_commit:
                receipt_doc["gate_commit"] = obs_commit
            if not omit_receipt_diff_only:
                receipt_doc["gate_commit_diff_only"] = [spec["harness_pin_path"]]
        if receipt_extra:
            receipt_doc.update(receipt_extra)
        rec_path = root / "private-gate.json"
        rec_path.write_text(module.json.dumps(receipt_doc), encoding="utf-8")
        return id_path, gate_path, rec_path

    def test_single_and_multi_commit_pin_only_descendants_pass_for_both_products(self):
        module = load_publish_appcast()
        for product, use_subdir in (("solstone-macos", False), ("solstone-journal-macos", True)):
            with self.subTest(product=product), tempfile.TemporaryDirectory() as tmp:
                root = pathlib.Path(tmp)
                pin_rel = module.MAC_PRODUCT_SPEC[product]["harness_pin_path"]
                pin0 = "1" * 40
                pin1 = "2" * 40
                pin2 = "3" * 40
                repo, src_sha = self._init_repo(root, pin_rel, pin0)
                (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
                self._git(repo, "add", pin_rel)
                self._git(repo, "commit", "-q", "-m", "bump pin 1")
                gate_sha_1 = self._git(repo, "rev-parse", "HEAD")

                (repo / pin_rel).write_text(f"{pin2}\n", encoding="utf-8")
                self._git(repo, "add", pin_rel)
                self._git(repo, "commit", "-q", "-m", "bump pin 2")
                gate_sha_2 = self._git(repo, "rev-parse", "HEAD")

                repo_arg = (repo / "platforms/macos") if use_subdir else repo

                for gate_sha, expected_pin in ((gate_sha_1, pin1), (gate_sha_2, pin2)):
                    id_p, gate_p, rec_p = self._write_gate_fixtures(
                        module,
                        root,
                        product=product,
                        source_commit=src_sha,
                        obs_commit=gate_sha,
                        harness_pin=expected_pin,
                        harness_head=expected_pin,
                    )
                    std_info = module.verify_standard_gate_inputs(
                        expected_product=product,
                        expected_coordinate="2.0.94-r176",
                        expected_dmg_sha256="a" * 64,
                        expected_dmg_bytes=1234,
                        identity_record_path=str(id_p),
                        gate_report_path=str(gate_p),
                        git_repo=repo_arg,
                    )
                    self.assertEqual(std_info["source_commit"], src_sha)
                    self.assertEqual(std_info["gate_commit"], gate_sha)
                    self.assertEqual(std_info["gate_commit_diff_only"], [pin_rel])

                    priv_info = module.verify_private_gate_receipt(
                        str(rec_p),
                        expected_product=product,
                        expected_coordinate="2.0.94-r176",
                        expected_dmg_sha256="a" * 64,
                        expected_dmg_bytes=1234,
                        expected_offer_sha256="b" * 64,
                        identity_record_path=str(id_p),
                        gate_report_path=str(gate_p),
                        git_repo=repo_arg,
                    )
                    self.assertEqual(priv_info["source_commit"], src_sha)
                    self.assertEqual(priv_info["gate_commit"], gate_sha)
                    self.assertEqual(priv_info["gate_commit_diff_only"], [pin_rel])

                # Exact-match return dict carries gate_commit == source_commit without gate_commit_diff_only
                id_p, gate_p, rec_p = self._write_gate_fixtures(
                    module, root, product=product, source_commit=src_sha, obs_commit=src_sha
                )
                std_exact = module.verify_standard_gate_inputs(
                    expected_product=product,
                    expected_coordinate="2.0.94-r176",
                    expected_dmg_sha256="a" * 64,
                    expected_dmg_bytes=1234,
                    identity_record_path=str(id_p),
                    gate_report_path=str(gate_p),
                )
                self.assertEqual(std_exact["gate_commit"], src_sha)
                self.assertNotIn("gate_commit_diff_only", std_exact)
                priv_exact = module.verify_private_gate_receipt(
                    str(rec_p),
                    expected_product=product,
                    expected_coordinate="2.0.94-r176",
                    expected_dmg_sha256="a" * 64,
                    expected_dmg_bytes=1234,
                    expected_offer_sha256="b" * 64,
                    identity_record_path=str(id_p),
                    gate_report_path=str(gate_p),
                )
                self.assertEqual(priv_exact["gate_commit"], src_sha)
                self.assertNotIn("gate_commit_diff_only", priv_exact)

    def test_negative_twins_fail_closed(self):
        module = load_publish_appcast()
        product = "solstone-macos"
        pin_rel = module.MAC_PRODUCT_SPEC[product]["harness_pin_path"]
        other_pin_rel = module.MAC_PRODUCT_SPEC["solstone-journal-macos"]["harness_pin_path"]
        pin0 = "1" * 40
        pin1 = "2" * 40
        pin2 = "3" * 40

        def assert_rejected(root, repo_arg, src_sha, gate_sha, **kw):
            explicit = kw.pop("explicit_git_repo", False)
            id_p, gate_p, rec_p = self._write_gate_fixtures(
                module, root, product=product, source_commit=src_sha, obs_commit=gate_sha, **kw
            )
            with self.assertRaises(SystemExit):
                module.verify_standard_gate_inputs(
                    expected_product=product,
                    expected_coordinate="2.0.94-r176",
                    expected_dmg_sha256="a" * 64,
                    expected_dmg_bytes=1234,
                    identity_record_path=str(id_p),
                    gate_report_path=str(gate_p),
                    git_repo=repo_arg,
                    explicit_git_repo=explicit,
                )
            with self.assertRaises(SystemExit):
                module.verify_private_gate_receipt(
                    str(rec_p),
                    expected_product=product,
                    expected_coordinate="2.0.94-r176",
                    expected_dmg_sha256="a" * 64,
                    expected_dmg_bytes=1234,
                    expected_offer_sha256="b" * 64,
                    identity_record_path=str(id_p),
                    gate_report_path=str(gate_p),
                    git_repo=repo_arg,
                    explicit_git_repo=explicit,
                )

        # 1. Extra file modified alongside pin
        with self.subTest("extra_file"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            (repo / "App.swift").write_text("let version = 2\n", encoding="utf-8")
            self._git(repo, "add", ".")
            self._git(repo, "commit", "-q", "-m", "pin plus code")
            assert_rejected(root, repo, src_sha, self._git(repo, "rev-parse", "HEAD"))

        # 2. Intermediate commit modifies code and second commit reverts code + bumps pin
        with self.subTest("add_and_revert"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            (repo / "App.swift").write_text("let version = 99\n", encoding="utf-8")
            self._git(repo, "add", ".")
            self._git(repo, "commit", "-q", "-m", "sneaky edit")
            (repo / "App.swift").write_text("let version = 1\n", encoding="utf-8")
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            self._git(repo, "add", ".")
            self._git(repo, "commit", "-q", "-m", "revert code and bump pin")
            assert_rejected(root, repo, src_sha, self._git(repo, "rev-parse", "HEAD"))

        # 3. Merge commit in range
        with self.subTest("merge_commit"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            self._git(repo, "checkout", "-q", "-b", "side")
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "side pin")
            self._git(repo, "checkout", "-q", "main")
            self._git(repo, "merge", "--no-ff", "-q", "side", "-m", "merge side")
            assert_rejected(root, repo, src_sha, self._git(repo, "rev-parse", "HEAD"))

        # 4. Non-ancestor (diverged branch) and ancestor (older commit)
        with self.subTest("non_ancestor_and_older"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, base_sha = self._init_repo(root, pin_rel, pin0)
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "main pin")
            main_sha = self._git(repo, "rev-parse", "HEAD")
            self._git(repo, "checkout", "-q", "-b", "other", base_sha)
            (repo / pin_rel).write_text(f"{pin2}\n", encoding="utf-8")
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "other pin")
            other_sha = self._git(repo, "rev-parse", "HEAD")
            assert_rejected(root, repo, main_sha, other_sha)
            assert_rejected(root, repo, main_sha, base_sha)

        # 5. Empty commit (no diff)
        with self.subTest("empty_commit"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            self._git(repo, "commit", "--allow-empty", "-q", "-m", "empty")
            assert_rejected(root, repo, src_sha, self._git(repo, "rev-parse", "HEAD"))

        # 6. Non-40-hex pin contents
        with self.subTest("bad_pin_content"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            (repo / pin_rel).write_text("not-a-sha\n", encoding="utf-8")
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "bad content")
            assert_rejected(root, repo, src_sha, self._git(repo, "rev-parse", "HEAD"))

        # 7. Symlink with valid 40-hex target or executable mode on pin file
        with self.subTest("symlink_pin"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            (repo / pin_rel).unlink()
            (repo / pin_rel).symlink_to(pin1)
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "symlink pin")
            assert_rejected(root, repo, src_sha, self._git(repo, "rev-parse", "HEAD"))

        # 12. Annotated tag SHA rejected as obs_commit and as source_commit
        with self.subTest("annotated_tag"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            self._git(repo, "tag", "-a", "base-tag", "-m", "base tag", src_sha)
            base_tag_sha = self._git(repo, "rev-parse", "base-tag")
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "bump pin")
            gate_sha = self._git(repo, "rev-parse", "HEAD")
            self._git(repo, "tag", "-a", "gate-tag", "-m", "gate tag", gate_sha)
            gate_tag_sha = self._git(repo, "rev-parse", "gate-tag")
            assert_rejected(root, repo, src_sha, gate_tag_sha)
            assert_rejected(root, repo, base_tag_sha, gate_sha)

        # 13. Non-UTF8 filename raises SystemExit (not UnicodeDecodeError); pure git-object-store so macOS APFS passes
        with self.subTest("non_utf8_filename"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            git_env = {
                **os.environ,
                "GIT_AUTHOR_NAME": "Test Author",
                "GIT_AUTHOR_EMAIL": "test@example.com",
                "GIT_COMMITTER_NAME": "Test Author",
                "GIT_COMMITTER_EMAIL": "test@example.com",
            }
            blob_sha = subprocess.run(
                ["git", "-C", str(repo), "hash-object", "-w", "--stdin"],
                input=b"x\n",
                capture_output=True,
                check=True,
            ).stdout.decode("ascii").strip()
            base_tree = subprocess.run(
                ["git", "-C", str(repo), "ls-tree", "-z", src_sha],
                capture_output=True,
                check=True,
            ).stdout
            bad_tree = subprocess.run(
                ["git", "-C", str(repo), "mktree", "-z"],
                input=base_tree + f"100644 blob {blob_sha}\t".encode("ascii") + b"bad\xfffile\x00",
                capture_output=True,
                check=True,
            ).stdout.decode("ascii").strip()
            bad_commit = subprocess.run(
                ["git", "-C", str(repo), "commit-tree", bad_tree, "-p", src_sha, "-m", "add non-utf8"],
                env=git_env,
                capture_output=True,
                text=True,
                check=True,
            ).stdout.strip()
            assert_rejected(root, repo, src_sha, bad_commit)
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            self._git(repo, "add", pin_rel)
            clean_tree = self._git(repo, "write-tree")
            del_commit = subprocess.run(
                ["git", "-C", str(repo), "commit-tree", clean_tree, "-p", bad_commit, "-m", "del non-utf8 and bump pin"],
                env=git_env,
                capture_output=True,
                text=True,
                check=True,
            ).stdout.strip()
            assert_rejected(root, repo, src_sha, del_commit)

        # 14. Bare CR, trailing space, or extra line in pin blob rejected
        for label_bad, raw_blob in (
            ("bare_cr", f"{pin1}\r".encode("ascii")),
            ("trailing_space", f"{pin1} \n".encode("ascii")),
            ("extra_line", f"{pin1}\nextra\n".encode("ascii")),
        ):
            with self.subTest(bad_blob=label_bad), tempfile.TemporaryDirectory() as tmp:
                root = pathlib.Path(tmp)
                repo, src_sha = self._init_repo(root, pin_rel, pin0)
                (repo / pin_rel).write_bytes(raw_blob)
                self._git(repo, "add", pin_rel)
                self._git(repo, "commit", "-q", "-m", label_bad)
                assert_rejected(root, repo, src_sha, self._git(repo, "rev-parse", "HEAD"))

        # 15. git replace bypass attempt rejected (--no-replace-objects)
        with self.subTest("git_replace_bypass"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            (repo / "App.swift").write_text("let version = 999\n", encoding="utf-8")
            self._git(repo, "add", ".")
            self._git(repo, "commit", "-q", "-m", "bad commit")
            bad_sha = self._git(repo, "rev-parse", "HEAD")
            self._git(repo, "checkout", "-q", "-b", "clean", src_sha)
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "clean pin")
            clean_sha = self._git(repo, "rev-parse", "HEAD")
            self._git(repo, "replace", bad_sha, clean_sha)
            assert_rejected(root, repo, src_sha, bad_sha)

        # 16. Pin bump then revert back to pin0 (empty net diff) rejected
        with self.subTest("pin_bump_then_revert"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "bump pin")
            (repo / pin_rel).write_text(f"{pin0}\n", encoding="utf-8")
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "revert pin")
            assert_rejected(root, repo, src_sha, self._git(repo, "rev-parse", "HEAD"))

        # 17. Inherited GIT_DIR env var does not hijack git_repo; empty explicit git_repo fails closed
        with self.subTest("git_dir_sanitized_and_empty_explicit"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "bump pin")
            gate_sha = self._git(repo, "rev-parse", "HEAD")
            id_p, gate_p, _ = self._write_gate_fixtures(
                module, root, product=product, source_commit=src_sha, obs_commit=gate_sha
            )
            with mock.patch.dict(os.environ, {"GIT_DIR": str(root / "bogus.git")}):
                info = module.verify_standard_gate_inputs(
                    expected_product=product,
                    expected_coordinate="2.0.94-r176",
                    expected_dmg_sha256="a" * 64,
                    expected_dmg_bytes=1234,
                    identity_record_path=str(id_p),
                    gate_report_path=str(gate_p),
                    git_repo=repo,
                )
            self.assertEqual(info["gate_commit"], gate_sha)
            assert_rejected(root, None, src_sha, src_sha, explicit_git_repo=True)

        with self.subTest("executable_pin"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            os.chmod(repo / pin_rel, 0o755)
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "exec pin")
            assert_rejected(root, repo, src_sha, self._git(repo, "rev-parse", "HEAD"))

        # 8. Wrong product's pin path
        with self.subTest("wrong_product_pin"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            other = repo / other_pin_rel
            other.parent.mkdir(parents=True, exist_ok=True)
            other.write_text(f"{pin1}\n", encoding="utf-8")
            self._git(repo, "add", other_pin_rel)
            self._git(repo, "commit", "-q", "-m", "wrong product pin")
            assert_rejected(root, repo, src_sha, self._git(repo, "rev-parse", "HEAD"))

        # 9. Missing git repo on descendant AND bad explicit --pq-git-repo even on exact match
        with self.subTest("missing_or_bad_repo"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "bump pin")
            gate_sha = self._git(repo, "rev-parse", "HEAD")
            assert_rejected(root, None, src_sha, gate_sha)
            assert_rejected(root, root / "no-such-dir", src_sha, src_sha, explicit_git_repo=True)

        # 10. Report observations.harness_pin or harness_head mismatch
        with self.subTest("harness_pin_obs_mismatch"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "bump pin")
            gate_sha = self._git(repo, "rev-parse", "HEAD")
            assert_rejected(root, repo, src_sha, gate_sha, harness_pin="9" * 40)
            assert_rejected(root, repo, src_sha, gate_sha, harness_head="9" * 40)

        # 11. Private-gate receipt missing gate_commit, mismatched gate_commit, or bad gate_commit_diff_only
        with self.subTest("private_receipt_fields"), tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            repo, src_sha = self._init_repo(root, pin_rel, pin0)
            (repo / pin_rel).write_text(f"{pin1}\n", encoding="utf-8")
            self._git(repo, "add", pin_rel)
            self._git(repo, "commit", "-q", "-m", "bump pin")
            gate_sha = self._git(repo, "rev-parse", "HEAD")
            for case_kw in (
                {"omit_receipt_gate_commit": True},
                {"omit_receipt_diff_only": True},
                {"receipt_extra": {"gate_commit": "8" * 40}},
                {"receipt_extra": {"gate_commit_diff_only": ["App.swift"]}},
            ):
                id_p, gate_p, rec_p = self._write_gate_fixtures(
                    module, root, product=product, source_commit=src_sha, obs_commit=gate_sha, **case_kw
                )
                with self.assertRaises(SystemExit):
                    module.verify_private_gate_receipt(
                        str(rec_p),
                        expected_product=product,
                        expected_coordinate="2.0.94-r176",
                        expected_dmg_sha256="a" * 64,
                        expected_dmg_bytes=1234,
                        expected_offer_sha256="b" * 64,
                        identity_record_path=str(id_p),
                        gate_report_path=str(gate_p),
                        git_repo=repo,
                    )
            # Unexpected gate_commit_diff_only on exact match
            id_p, gate_p, rec_p = self._write_gate_fixtures(
                module,
                root,
                product=product,
                source_commit=src_sha,
                obs_commit=src_sha,
                receipt_extra={"gate_commit_diff_only": [pin_rel]},
            )
            with self.assertRaises(SystemExit):
                module.verify_private_gate_receipt(
                    str(rec_p),
                    expected_product=product,
                    expected_coordinate="2.0.94-r176",
                    expected_dmg_sha256="a" * 64,
                    expected_dmg_bytes=1234,
                    expected_offer_sha256="b" * 64,
                    identity_record_path=str(id_p),
                    gate_report_path=str(gate_p),
                )


if __name__ == "__main__":
    unittest.main()
