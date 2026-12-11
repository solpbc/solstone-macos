#!/usr/bin/env python3
"""
Publish a Sparkle 2 auto-update release, with optional ML-DSA-65 second-signature
authorization (solpbc-update-auth/1) on the release lane.

Usage:
  publish-appcast.py <version> --app {sol,journal} [--build <build>] [--staging]
                     [--source-checkout DIR] [--support-checkout DIR]
                     [--pq-offer FILE --pq-trust-bundle FILE --pq-signer BIN ...]
                     [--renew | --activate-served] [--dry-run] [--receipt-out FILE]

RELEASE-HOST ONLY (unless --fixture-mode with loopback S3 and public base URLs).
Requires: PyNaCl, boto3, curl (and wrangler only for legacy native-only uploads).
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from email.utils import format_datetime
from typing import Any, NoReturn, Optional, Tuple

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from release_identity import APP_CONFIG, BASE_URL, STAGING_BASE_URL, ReleaseIdentity, build_identity

R2_BUCKET = "solstone-updates"
# The staging site: same key layout as the live bucket, served on its own origin.
STAGING_R2_BUCKET = "solstone-updates-staging"
SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
MIN_SYSTEM = "15.0"
DEFAULT_KEY_PATH = "/tmp/sparkle-priv.key"
DEFAULT_R2_CREDENTIALS_PATH = os.path.expanduser("~/.config/solstone-release/r2.json")
WRANGLER_MAX_UPLOAD_BYTES = 300 * 1024 * 1024
# Cloudflare account id. wrangler whoami must list this — used by
# preflight_wrangler() to catch a silently-degraded OAuth token before any upload.
CF_ACCOUNT_ID = "3f2c1528c7d4d9685819ea9e9e307c92"
MULTIPART_CHUNK_BYTES = 8 * 1024 * 1024
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
SEMVER3_RE = re.compile(r"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$")
BUILD_INT_RE = re.compile(r"^[1-9][0-9]*$")
LOOPBACK_URL_RE = re.compile(r"^http://(127\.0\.0\.1|\[::1\]):[0-9]+(/.*)?$")
USER_AGENT = "solstone-publish-appcast/1"

PRODUCTION_ROOT_KID = "fb5e780adab5e79a9afabc56b3cb83410f97ae0f4adf431170b382e935cc22bd"
ROOT_PUB_LEN = 1952
SIG_LEN = 3309
SPARKLE_PUBLIC_ED_KEY_B64 = "5EP/CLtfMrN2qC8zWsHeIWcPVPjqFH7hW4m8cGX7Qg0="
DEFAULT_ROOT_PUB_REL = pathlib.Path("vendor/sparkle/update-auth/pins/update-pq-root.pub")
DEFAULT_XCFRAMEWORK_REL = pathlib.Path("vendor/sparkle/Sparkle.xcframework")

PQ_PREFIX = "solstone/update-auth/v1/"
TRUST_KEY = PQ_PREFIX + "trust.cbor"
LANE_RELEASE = "release"
LINUX_PRODUCT = "solstone-linux-tree"
LINUX_OFFER_KEY = f"{PQ_PREFIX}{LINUX_PRODUCT}/{LANE_RELEASE}/offer.cose"
PEER_PRODUCTS = (
    "solstone-journal-windows-x86_64",
    "solstone-journal-windows-aarch64",
    "solstone-windows-x86_64",
    "solstone-macos",
    "solstone-journal-macos",
)

IMMUTABLE_CACHE = "public, max-age=31536000, immutable"
NO_STORE_CACHE = "no-store, max-age=0"
CT_COSE = "application/cose"
CT_CBOR = "application/cbor"
CT_DMG = "application/x-apple-diskimage"
CT_XML = "application/xml"

MAX_OFFER_BYTES = 131_072
MAX_POLICY_BYTES = 65_536
MAX_TRANSITION_BYTES = 16_384
MAX_BUNDLE_BYTES = 1_048_576
MAX_POLICY_LIFETIME_SECS = 90 * 86_400
MAX_OFFER_LIFETIME_SECS = 30 * 86_400
MAX_CLOCK_SKEW_SECS = 300
MAX_CBOR_DEPTH = 16
MAX_CBOR_ITEMS = 16_384

TYP_OFFER = "application/vnd.solpbc.update-offer.v1+cbor"
TYP_POLICY = "application/vnd.solpbc.update-policy.v1+cbor"
TYP_TRANSITION = "application/vnd.solpbc.update-root-transition.v1+cbor"

APP_TO_PRODUCT = {
    "sol": "solstone-macos",
    "journal": "solstone-journal-macos",
}
PRIVATE_GATE_SCHEMA = "solstone-macos-private-gate/1"
PRESIGN_IDENTITY_SCHEMA = "solstone-macos-presign-identity/1"
COMMIT40_RE = re.compile(r"^[0-9a-f]{40}$")
GATE_PROFILE_REQUIREMENTS: dict[str, dict[str, tuple[str, ...]]] = {
    "sol": {
        "lanes": ("fresh-use", "v2-upgrade-sol"),
        "steps": ("preflight", "sync", "fresh-use", "v2-upgrade-sol", "spl-link", "verify"),
    },
    "journal": {
        "lanes": ("fresh-use", "v2-upgrade-journal"),
        "steps": ("preflight", "sync", "fresh-use", "v2-upgrade-journal", "spl-link", "verify"),
    },
    "paired": {
        "lanes": ("fresh-use", "v2-upgrade-sol", "v2-upgrade-journal"),
        "steps": ("preflight", "sync", "fresh-use", "v2-upgrade-sol", "v2-upgrade-journal", "spl-link", "verify"),
    },
}
MAC_PRODUCT_SPEC: dict[str, dict[str, Any]] = {
    "solstone-macos": {
        "app": "sol",
        "bundle_id": "app.solstone.observer",
        "surface": "solstone-macos",
        "gate_dmg_key": "sol_dmg",
        "gate_offer_key": "sol_offer",
        "gate_commit_key": "sol_commit",
        "allowed_gate_profiles": ("sol", "paired"),
        "target_arch": "any",
        "required_grant_arches": ("aarch64", "x86_64"),
        "bundle_name": "solstone.app",
        "harness_pin_path": "scripts/ja1r-gate/extro-tools.rev",
    },
    "solstone-journal-macos": {
        "app": "journal",
        "bundle_id": "app.solstone.journal",
        "surface": "Journal.app",
        "gate_dmg_key": "journal_dmg",
        "gate_offer_key": "journal_offer",
        "gate_commit_key": "journal_commit",
        "allowed_gate_profiles": ("journal", "paired"),
        "target_arch": "aarch64",
        "required_grant_arches": ("aarch64",),
        "bundle_name": "journal.app",
        "harness_pin_path": "platforms/macos/scripts/ja1r-gate/extro-tools.rev",
    },
}

ET.register_namespace("sparkle", SPARKLE_NS)


def die(msg: str) -> NoReturn:
    print(msg, file=sys.stderr)
    raise SystemExit(1)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def run(cmd: list[str], **kwargs) -> subprocess.CompletedProcess:
    params = {"check": True, "capture_output": True, "text": True}
    params.update(kwargs)
    try:
        return subprocess.run(cmd, **params)
    except subprocess.CalledProcessError as exc:
        if exc.stderr:
            sys.stderr.write(exc.stderr)
        die("command failed: " + " ".join(cmd))


def load_private_key(path: str):
    import nacl.signing

    if not os.path.exists(path):
        die(f"{path}: not found")
    if not os.path.isfile(path):
        die(f"{path}: not a file")
    mode = os.stat(path).st_mode & 0o777
    if mode != 0o600:
        die(f"{path}: mode must be 600, got {mode:03o}")
    try:
        raw = open(path, "rb").read()
    except OSError as exc:
        die(f"{path}: {exc}")
    seed_b64 = raw.rstrip(b"\n")
    if len(seed_b64) != 44:
        die(f"{path}: expected 44-byte base64 seed, got {len(seed_b64)} bytes")
    try:
        seed = base64.b64decode(seed_b64, validate=True)
    except (ValueError, base64.binascii.Error) as exc:
        die(f"{path}: invalid base64 seed: {exc}")
    if len(seed) != 32:
        die(f"{path}: expected 32 decoded bytes, got {len(seed)}")
    return nacl.signing.SigningKey(seed)


def sign_dmg(key, dmg_path: str) -> Tuple[str, int]:
    if not os.path.exists(dmg_path):
        die(f"{dmg_path}: not found")
    if not os.path.isfile(dmg_path):
        die(f"{dmg_path}: not a file")
    try:
        with open(dmg_path, "rb") as handle:
            payload = handle.read()
    except OSError as exc:
        die(f"{dmg_path}: {exc}")
    signature = key.sign(payload).signature
    return base64.b64encode(signature).decode("ascii"), len(payload)


def decode_ed25519_b64(value: str, expected_len: int, label: str) -> bytes:
    cleaned = (value or "").strip()
    if not cleaned:
        die(f"{label}: missing base64 value")
    try:
        raw = base64.b64decode(cleaned, validate=True)
    except (ValueError, base64.binascii.Error) as exc:
        die(f"{label}: invalid base64: {exc}")
    if len(raw) != expected_len:
        die(f"{label}: expected {expected_len} decoded bytes, got {len(raw)}")
    return raw


def verify_dmg_ed25519(dmg_path: str, signature_b64: str, public_key_b64: str) -> None:
    import nacl.exceptions
    import nacl.signing

    pub_bytes = decode_ed25519_b64(public_key_b64, 32, "sparkle public key")
    sig_bytes = decode_ed25519_b64(signature_b64, 64, "sparkle:edSignature")
    if not os.path.isfile(dmg_path):
        die(f"{dmg_path}: not a regular file")
    try:
        with open(dmg_path, "rb") as handle:
            payload = handle.read()
    except OSError as exc:
        die(f"{dmg_path}: {exc}")
    verify_key = nacl.signing.VerifyKey(pub_bytes)
    try:
        verify_key.verify(payload, sig_bytes)
    except nacl.exceptions.BadSignatureError as exc:
        die(f"{dmg_path}: Sparkle Ed25519 signature verification failed: {exc}")


def hash_file_sha256(path: str) -> str:
    digest = hashlib.sha256()
    try:
        with open(path, "rb") as handle:
            while True:
                chunk = handle.read(1024 * 1024)
                if not chunk:
                    break
                digest.update(chunk)
    except OSError as exc:
        die(f"{path}: {exc}")
    return digest.hexdigest()


def parse_semver3(raw: str, label: str) -> tuple[int, int, int]:
    match = SEMVER3_RE.fullmatch((raw or "").strip())
    if not match:
        die(f"{label}: expected strict 3-part semver, got {raw!r}")
    return (int(match.group(1)), int(match.group(2)), int(match.group(3)))


def parse_positive_build(raw: Any, label: str) -> int:
    text = str(raw if raw is not None else "").strip()
    if not BUILD_INT_RE.fullmatch(text):
        die(f"{label}: expected canonical positive integer build >= 1, got {text!r}")
    return int(text)


def read_info_plist(version: str, plist_path: str, expected_build: Optional[str] = None) -> int:
    try:
        with open(plist_path, "rb") as f:
            plist = plistlib.load(f)
    except (OSError, plistlib.InvalidFileException) as exc:
        die(f"{plist_path}: {exc}")
    short_version = str(plist.get("CFBundleShortVersionString", "")).strip()
    if short_version != version:
        die(f"{plist_path}: CFBundleShortVersionString is {short_version!r}, expected {version}")
    bundle_version_raw = str(plist.get("CFBundleVersion", "")).strip()
    try:
        bundle_version = int(bundle_version_raw)
    except ValueError:
        die(f"{plist_path}: CFBundleVersion is not an integer: {bundle_version_raw}")
    if expected_build is not None:
        try:
            expected_bundle_version = int(str(expected_build).strip())
        except ValueError:
            die(f"--build is not an integer: {expected_build}")
        if bundle_version != expected_bundle_version:
            die(
                f"{plist_path}: CFBundleVersion is {bundle_version_raw!r}, "
                f"expected {expected_bundle_version}"
            )
    return bundle_version


def extract_release_notes(version: str, changelog_path: str) -> str:
    try:
        changelog = open(changelog_path, "r", encoding="utf-8").read()
    except OSError as exc:
        die(f"{changelog_path}: {exc}")
    header_re = re.compile(rf"^## \[{re.escape(version)}\](?: .*)?$", re.MULTILINE)
    next_header_re = re.compile(r"^## \[", re.MULTILINE)
    header_match = header_re.search(changelog)
    if not header_match:
        die(f"{changelog_path}: no entry for version {version}")
    body_start = header_match.end()
    next_match = next_header_re.search(changelog, body_start)
    body_end = next_match.start() if next_match else len(changelog)
    return changelog[body_start:body_end].strip()


def fetch_appcast(url: str) -> Optional[ET.ElementTree]:
    with tempfile.NamedTemporaryFile(delete=False) as tmp:
        tmp_path = tmp.name
    try:
        status = run(["curl", "-sS", "-o", tmp_path, "-w", "%{http_code}", url]).stdout.strip()
        if status == "200":
            try:
                return ET.parse(tmp_path)
            except ET.ParseError as exc:
                die(f"{url}: invalid XML: {exc}")
        if status == "404":
            return None
        body = open(tmp_path, "r", encoding="utf-8", errors="replace").read()
        die(f"{url}: HTTP {status}\n{body}")
    finally:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)


def seed_appcast(config: dict[str, str], prefix: str, *, base_url: str = BASE_URL) -> ET.ElementTree:
    rss = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = config["seed_title"]
    ET.SubElement(channel, "link").text = f"{base_url.rstrip('/')}/{prefix}/appcast.xml"
    ET.SubElement(channel, "description").text = config["seed_description"]
    ET.SubElement(channel, "language").text = "en"
    return ET.ElementTree(rss)


def update_channel_identity(tree: ET.ElementTree, config: dict[str, str]) -> None:
    root = tree.getroot()
    if root.tag != "rss":
        die("appcast.xml: root element must be rss")
    channels = root.findall("channel")
    if len(channels) != 1:
        die(f"appcast.xml: expected exactly one channel element, found {len(channels)}")
    channel = channels[0]
    for field in ("title", "link", "description", "language"):
        elements = channel.findall(field)
        if len(elements) != 1 or not (elements[0].text or "").strip():
            die(f"appcast.xml: expected exactly one non-empty channel {field}")
    channel.find("title").text = config["seed_title"]
    channel.find("description").text = config["seed_description"]


def build_item(
    config: dict[str, str],
    version: str,
    bundle_version: int,
    signature: str,
    length: int,
    enclosure_url: str,
    notes: str,
    now: Optional[datetime] = None,
    item_title: Optional[str] = None,
) -> ET.Element:
    item = ET.Element("item")
    ET.SubElement(item, "title").text = item_title or config["item_title"].format(version=version)
    pubdate = now if now is not None else datetime.now(timezone.utc)
    ET.SubElement(item, "pubDate").text = format_datetime(pubdate, usegmt=True)
    ET.SubElement(item, f"{{{SPARKLE_NS}}}version").text = str(bundle_version)
    ET.SubElement(item, f"{{{SPARKLE_NS}}}shortVersionString").text = version
    ET.SubElement(item, f"{{{SPARKLE_NS}}}minimumSystemVersion").text = MIN_SYSTEM
    ET.SubElement(item, f"{{{SPARKLE_NS}}}fullReleaseNotesLink").text = config["full_release_notes_link"]
    ET.SubElement(item, "description", {f"{{{SPARKLE_NS}}}format": "markdown"}).text = notes
    ET.SubElement(
        item,
        "enclosure",
        {
            "url": enclosure_url,
            "length": str(length),
            "type": CT_DMG,
            f"{{{SPARKLE_NS}}}edSignature": signature,
        },
    )
    return item


def _item_matches_release(
    existing: ET.Element,
    *,
    version: str,
    bundle_version: int,
    signature: str,
    length: int,
    enclosure_url: str,
) -> bool:
    ver_el = existing.find(f"{{{SPARKLE_NS}}}version")
    short_el = existing.find(f"{{{SPARKLE_NS}}}shortVersionString")
    enc_el = existing.find("enclosure")
    if ver_el is None or short_el is None or enc_el is None:
        return False
    return (
        (ver_el.text or "").strip() == str(bundle_version)
        and (short_el.text or "").strip() == version
        and (enc_el.get("url") or "").strip() == enclosure_url
        and (enc_el.get("length") or "").strip() == str(length)
        and (enc_el.get("type") or "").strip() == CT_DMG
        and (enc_el.get(f"{{{SPARKLE_NS}}}edSignature") or "").strip() == signature
    )


def merge_item(
    tree: ET.ElementTree,
    item: ET.Element,
    bundle_version: int,
    *,
    allow_idempotent_top: bool = False,
    idempotent_spec: Optional[dict[str, Any]] = None,
) -> bool:
    """Insert `item` ahead of existing items. Returns True if inserted, False on idempotent noop."""
    channel = tree.getroot().find("channel")
    if channel is None:
        die("appcast.xml: missing channel element")
    items = channel.findall("item")
    published_versions: list[int] = []
    for index, existing in enumerate(items, start=1):
        existing_version = existing.find(f"{{{SPARKLE_NS}}}version")
        if existing_version is None:
            die(f"appcast.xml: item {index} missing sparkle:version")
        raw = (existing_version.text or "").strip()
        try:
            published_versions.append(int(raw))
        except ValueError:
            die(f"appcast.xml: item {index} has malformed sparkle:version {raw!r}")
    if bundle_version in published_versions:
        if (
            allow_idempotent_top
            and idempotent_spec is not None
            and items
            and max(published_versions) == bundle_version
            and published_versions.count(bundle_version) == 1
            and published_versions[0] == bundle_version
            and _item_matches_release(items[0], **idempotent_spec)
        ):
            return False
        die(f"appcast.xml: sparkle:version {bundle_version} is already published")
    if published_versions:
        max_published = max(published_versions)
        if bundle_version <= max_published:
            die(
                f"appcast.xml: sparkle:version {bundle_version} is not newer "
                f"than published maximum {max_published}"
            )
    children = list(channel)
    first_item_index = next((i for i, child in enumerate(children) if child.tag == "item"), len(children))
    channel.insert(first_item_index, item)
    return True


def serialize_appcast(tree: ET.ElementTree) -> bytes:
    ET.indent(tree, space="  ")
    return ET.tostring(tree.getroot(), encoding="UTF-8", xml_declaration=True)


def parse_top_default_appcast_item(xml_bytes: bytes, *, expected_origin: str, source: str) -> dict[str, Any]:
    """Parse an appcast XML document and return the top default-channel macOS item."""
    try:
        root = ET.fromstring(xml_bytes)
    except ET.ParseError as exc:
        die(f"{source}: invalid XML: {exc}")
    if root.tag != "rss":
        die(f"{source}: root element must be rss")
    channels = root.findall("channel")
    if len(channels) != 1:
        die(f"{source}: expected exactly one channel element")
    channel = channels[0]

    expected_parsed = urllib.parse.urlsplit(expected_origin.rstrip("/"))
    seen_builds: set[int] = set()
    best: Optional[tuple[tuple[int, int, int, int], dict[str, Any]]] = None

    for idx, item in enumerate(channel.findall("item"), start=1):
        chan_el = item.find(f"{{{SPARKLE_NS}}}channel")
        if chan_el is not None and (chan_el.text or "").strip():
            continue
        enc = item.find("enclosure")
        if enc is None:
            die(f"{source}: item {idx} missing enclosure")
        os_attr = (enc.get(f"{{{SPARKLE_NS}}}os") or "").strip().lower()
        if os_attr and os_attr != "macos":
            continue
        ver_el = item.find(f"{{{SPARKLE_NS}}}version")
        short_el = item.find(f"{{{SPARKLE_NS}}}shortVersionString")
        if ver_el is None or short_el is None:
            die(f"{source}: item {idx} missing sparkle:version or sparkle:shortVersionString")
        build = parse_positive_build(ver_el.text, f"{source} item {idx} sparkle:version")
        if build in seen_builds:
            die(f"{source}: duplicate sparkle:version {build}")
        seen_builds.add(build)
        short_ver = (short_el.text or "").strip()
        sv = parse_semver3(short_ver, f"{source} item {idx} sparkle:shortVersionString")
        enc_url = (enc.get("url") or "").strip()
        enc_type = (enc.get("type") or "").strip()
        enc_len_raw = (enc.get("length") or "").strip()
        enc_sig = (enc.get(f"{{{SPARKLE_NS}}}edSignature") or "").strip()
        if enc_type != CT_DMG:
            die(f"{source}: item {idx} enclosure type is {enc_type!r}, expected {CT_DMG!r}")
        if not BUILD_INT_RE.fullmatch(enc_len_raw):
            die(f"{source}: item {idx} invalid enclosure length {enc_len_raw!r}")
        enc_len = int(enc_len_raw)
        decode_ed25519_b64(enc_sig, 64, f"{source} item {idx} sparkle:edSignature")
        parsed_url = urllib.parse.urlsplit(enc_url)
        if parsed_url.query or parsed_url.fragment or parsed_url.username or parsed_url.password or "?" in enc_url or "#" in enc_url:
            die(f"{source}: item {idx} enclosure URL is not bare: {enc_url!r}")
        if (parsed_url.scheme.lower(), parsed_url.netloc.lower()) != (
            expected_parsed.scheme.lower(),
            expected_parsed.netloc.lower(),
        ):
            die(f"{source}: item {idx} enclosure URL origin mismatch: {enc_url!r}")
        rel_path = parsed_url.path.lstrip("/")
        if not rel_path.endswith(".dmg") or ".." in rel_path.split("/") or "%" in rel_path:
            die(f"{source}: item {idx} invalid enclosure relative path: {rel_path!r}")
        rank = (sv[0], sv[1], sv[2], build)
        record = {
            "short_version": short_ver,
            "version_tuple": sv,
            "build": build,
            "coordinate": f"{short_ver}-r{build}",
            "url": enc_url,
            "path": rel_path,
            "length": enc_len,
            "ed_signature": enc_sig,
        }
        if best is None or rank > best[0]:
            best = (rank, record)

    if best is None:
        die(f"{source}: no default-channel macOS items found")
    return best[1]


# ------------------------------------------------ Strict deterministic RFC 8949 CBOR


class _CborDecoder:
    def __init__(self, buf: bytes) -> None:
        self.buf = buf
        self.pos = 0
        self.items = 0

    def _read_arg(self, info: int) -> int:
        if info < 24:
            return info
        if info == 24:
            if self.pos + 1 > len(self.buf):
                raise ValueError("truncated CBOR 1-byte arg")
            val = self.buf[self.pos]
            self.pos += 1
            if val < 24:
                raise ValueError("non-canonical CBOR 1-byte arg")
            return val
        if info == 25:
            if self.pos + 2 > len(self.buf):
                raise ValueError("truncated CBOR 2-byte arg")
            val = int.from_bytes(self.buf[self.pos : self.pos + 2], "big")
            self.pos += 2
            if val < 0x100:
                raise ValueError("non-canonical CBOR 2-byte arg")
            return val
        if info == 26:
            if self.pos + 4 > len(self.buf):
                raise ValueError("truncated CBOR 4-byte arg")
            val = int.from_bytes(self.buf[self.pos : self.pos + 4], "big")
            self.pos += 4
            if val < 0x10000:
                raise ValueError("non-canonical CBOR 4-byte arg")
            return val
        if info == 27:
            if self.pos + 8 > len(self.buf):
                raise ValueError("truncated CBOR 8-byte arg")
            val = int.from_bytes(self.buf[self.pos : self.pos + 8], "big")
            self.pos += 8
            if val < 0x100000000:
                raise ValueError("non-canonical CBOR 8-byte arg")
            return val
        raise ValueError("indefinite or reserved CBOR additional info")

    def read(self, depth: int = 0) -> Any:
        if depth > MAX_CBOR_DEPTH:
            raise ValueError("CBOR nesting depth exceeded")
        self.items += 1
        if self.items > MAX_CBOR_ITEMS:
            raise ValueError("CBOR decoded item limit exceeded")
        if self.pos >= len(self.buf):
            raise ValueError("truncated CBOR input")
        initial = self.buf[self.pos]
        self.pos += 1
        major = initial >> 5
        info = initial & 0x1F
        if major == 7:
            raise ValueError("unsupported CBOR float or simple value")
        arg = self._read_arg(info)
        if major == 0:
            return arg
        if major == 1:
            return -1 - arg
        if major == 2:
            if self.pos + arg > len(self.buf):
                raise ValueError("truncated CBOR byte string")
            out = self.buf[self.pos : self.pos + arg]
            self.pos += arg
            return out
        if major == 3:
            if self.pos + arg > len(self.buf):
                raise ValueError("truncated CBOR text string")
            raw = self.buf[self.pos : self.pos + arg]
            self.pos += arg
            try:
                return raw.decode("utf-8", errors="strict")
            except UnicodeDecodeError as exc:
                raise ValueError(f"invalid UTF-8 in CBOR text: {exc}") from exc
        if major == 4:
            return [self.read(depth + 1) for _ in range(arg)]
        if major == 5:
            out_map: dict[Any, Any] = {}
            prev_key_raw: Optional[bytes] = None
            for _ in range(arg):
                k_start = self.pos
                k = self.read(depth + 1)
                k_raw = self.buf[k_start : self.pos]
                if not isinstance(k, (int, str, bytes)):
                    raise ValueError("unsupported CBOR map key type")
                if prev_key_raw is not None:
                    if k_raw == prev_key_raw:
                        raise ValueError("duplicate CBOR map key")
                    if k_raw < prev_key_raw:
                        raise ValueError("non-canonical CBOR map key order")
                prev_key_raw = k_raw
                v = self.read(depth + 1)
                out_map[k] = v
            return out_map
        if major == 6:
            if arg != 18:
                raise ValueError(f"unsupported CBOR tag {arg}")
            inner = self.read(depth + 1)
            return ("tag", arg, inner)
        raise ValueError(f"unknown CBOR major type {major}")


def decode_deterministic_cbor(data: bytes) -> Any:
    dec = _CborDecoder(data)
    val = dec.read(0)
    if dec.pos != len(data):
        raise ValueError("trailing bytes after CBOR document")
    return val


def _decode_cose_sign1(data: bytes, expected_typ: str, label: str) -> tuple[bytes, dict[str, Any], bytes]:
    top = decode_deterministic_cbor(data)
    if not (isinstance(top, tuple) and top[0] == "tag" and top[1] == 18):
        raise ValueError(f"{label}: expected COSE_Sign1 tag 18")
    arr = top[2]
    if not (isinstance(arr, list) and len(arr) == 4):
        raise ValueError(f"{label}: expected 4-element COSE_Sign1 array")
    protected_raw, unprotected, payload_raw, sig_raw = arr
    if not isinstance(protected_raw, bytes) or not isinstance(payload_raw, bytes) or not isinstance(sig_raw, bytes):
        raise ValueError(f"{label}: COSE_Sign1 elements must be byte strings")
    if not (isinstance(unprotected, dict) and len(unprotected) == 0):
        raise ValueError(f"{label}: unprotected header must be empty map")
    if len(sig_raw) != SIG_LEN:
        raise ValueError(f"{label}: expected {SIG_LEN}-byte ML-DSA-65 signature, got {len(sig_raw)}")
    protected = decode_deterministic_cbor(protected_raw)
    if not isinstance(protected, dict) or set(protected.keys()) != {1, 4, 16}:
        raise ValueError(f"{label}: protected header must hold exact keys {{1, 4, 16}}")
    if protected[1] != -49:
        raise ValueError(f"{label}: unsupported COSE alg {protected[1]!r}")
    kid = protected[4]
    if not (isinstance(kid, bytes) and len(kid) == 32):
        raise ValueError(f"{label}: header kid must be 32 bytes")
    if protected[16] != expected_typ:
        raise ValueError(f"{label}: unexpected typ {protected[16]!r}, expected {expected_typ!r}")
    payload = decode_deterministic_cbor(payload_raw)
    if not isinstance(payload, dict):
        raise ValueError(f"{label}: payload must be a CBOR map")
    return kid, payload, payload_raw


def _is_uint(val: Any) -> bool:
    return isinstance(val, int) and not isinstance(val, bool) and val >= 0


def inspect_trust_bundle_cbor(data: bytes, label: str = "trust.cbor") -> dict[str, Any]:
    if len(data) == 0 or len(data) > MAX_BUNDLE_BYTES:
        die(f"{label}: size {len(data)} outside 1..{MAX_BUNDLE_BYTES}")
    try:
        top = decode_deterministic_cbor(data)
        if not isinstance(top, dict) or set(top.keys()) != {"policy", "transitions", "v"}:
            raise ValueError("bundle map must hold exact keys {policy, transitions, v}")
        if top["v"] != 1:
            raise ValueError(f"unsupported bundle version {top['v']!r}")
        policy_bytes = top["policy"]
        transitions = top["transitions"]
        if not (isinstance(policy_bytes, bytes) and 1 <= len(policy_bytes) <= MAX_POLICY_BYTES):
            raise ValueError("invalid policy bytes length")
        if not (isinstance(transitions, list) and len(transitions) <= 64):
            raise ValueError("invalid transitions array")
        for idx, t_bytes in enumerate(transitions, start=1):
            if not (isinstance(t_bytes, bytes) and 1 <= len(t_bytes) <= MAX_TRANSITION_BYTES):
                raise ValueError(f"transition {idx} invalid length")
            t_arr = decode_deterministic_cbor(t_bytes)
            if not (isinstance(t_arr, list) and len(t_arr) == 2):
                raise ValueError(f"transition {idx} must be a 2-element array")
            for sig_idx, entry in enumerate(t_arr):
                if not (isinstance(entry, tuple) and entry[0] == "tag" and entry[1] == 18):
                    raise ValueError(f"transition {idx}[{sig_idx}] not COSE_Sign1")
                inner = entry[2]
                if not (isinstance(inner, list) and len(inner) == 4 and isinstance(inner[2], bytes)):
                    raise ValueError(f"transition {idx}[{sig_idx}] malformed COSE_Sign1")
            if t_arr[0][2][2] != t_arr[1][2][2]:
                raise ValueError(f"transition {idx} payloads differ")

        root_hdr_kid, policy, _ = _decode_cose_sign1(policy_bytes, TYP_POLICY, f"{label} policy")
        expected_policy_keys = {
            "v",
            "root_generation",
            "root_kid",
            "generation",
            "issued",
            "expires",
            "signers",
            "revoked",
        }
        if set(policy.keys()) != expected_policy_keys:
            raise ValueError(f"policy keys mismatch: {sorted(policy.keys())}")
        if policy["v"] != 1:
            raise ValueError(f"policy version mismatch: {policy['v']!r}")
        root_gen = policy["root_generation"]
        gen = policy["generation"]
        issued = policy["issued"]
        expires = policy["expires"]
        root_kid = policy["root_kid"]
        if not (_is_uint(root_gen) and root_gen >= 1 and _is_uint(gen) and gen >= 1):
            raise ValueError("invalid policy generation fields")
        if not (_is_uint(issued) and _is_uint(expires) and issued < expires <= issued + MAX_POLICY_LIFETIME_SECS):
            raise ValueError("invalid policy validity bounds")
        if not (isinstance(root_kid, bytes) and len(root_kid) == 32 and root_kid == root_hdr_kid):
            raise ValueError("policy root_kid mismatch")

        signers_raw = policy["signers"]
        revoked_raw = policy["revoked"]
        if not (isinstance(signers_raw, list) and 1 <= len(signers_raw) <= 16):
            raise ValueError("invalid policy signers array")
        if not (isinstance(revoked_raw, list) and len(revoked_raw) <= 256):
            raise ValueError("invalid policy revoked array")

        signers_by_kid: dict[str, dict[str, dict[str, Any]]] = {}
        prev_kid: Optional[bytes] = None
        for s in signers_raw:
            if not isinstance(s, dict) or set(s.keys()) != {"kid", "public_key", "role", "scopes"}:
                raise ValueError("invalid signer entry keys")
            skid = s["kid"]
            spub = s["public_key"]
            if not (isinstance(skid, bytes) and len(skid) == 32 and isinstance(spub, bytes) and len(spub) == ROOT_PUB_LEN):
                raise ValueError("invalid signer key lengths")
            if hashlib.sha256(spub).digest() != skid or skid == root_kid:
                raise ValueError("signer kid invalid or equals root_kid")
            if prev_kid is not None and skid <= prev_kid:
                raise ValueError("signers not strictly sorted by kid")
            prev_kid = skid
            if s["role"] != "release":
                raise ValueError(f"unsupported signer role {s['role']!r}")
            scopes = s["scopes"]
            if not (isinstance(scopes, list) and 1 <= len(scopes) <= 16):
                raise ValueError("invalid signer scopes")
            scopes_by_product: dict[str, dict[str, Any]] = {}
            prev_prod: Optional[str] = None
            for sc in scopes:
                if not isinstance(sc, dict) or set(sc.keys()) != {"arches", "lanes", "product"}:
                    raise ValueError("invalid scope keys")
                prod = sc["product"]
                lanes = sc["lanes"]
                arches = sc["arches"]
                if not isinstance(prod, str) or (prev_prod is not None and prod <= prev_prod):
                    raise ValueError("scopes not strictly sorted by product")
                prev_prod = prod
                if not (isinstance(lanes, list) and 1 <= len(lanes) <= 8 and all(isinstance(x, str) for x in lanes)):
                    raise ValueError("invalid scope lanes")
                if not (isinstance(arches, list) and 1 <= len(arches) <= 2 and all(x in ("aarch64", "x86_64") for x in arches)):
                    raise ValueError("invalid scope arches")
                if sorted(set(lanes)) != lanes or sorted(set(arches)) != arches:
                    raise ValueError("scope lanes/arches not sorted unique")
                scopes_by_product[prod] = {"lanes": list(lanes), "arches": list(arches)}
            signers_by_kid[skid.hex()] = scopes_by_product

        revoked_kids: set[str] = set()
        prev_rk: Optional[bytes] = None
        for rk in revoked_raw:
            if not (isinstance(rk, bytes) and len(rk) == 32):
                raise ValueError("invalid revoked kid")
            if prev_rk is not None and rk <= prev_rk:
                raise ValueError("revoked list not strictly sorted")
            prev_rk = rk
            rk_hex = rk.hex()
            if rk == root_kid or rk_hex in signers_by_kid:
                raise ValueError("revoked kid overlaps root or active signer")
            revoked_kids.add(rk_hex)
    except ValueError as exc:
        die(f"{label}: strict CBOR check failed: {exc}")

    return {
        "sha256": sha256_bytes(data),
        "policy_bytes": policy_bytes,
        "policy_sha256": sha256_bytes(policy_bytes),
        "transitions_bytes": transitions,
        "transitions_sha256": [sha256_bytes(t) for t in transitions],
        "root_generation": root_gen,
        "root_kid": root_kid.hex(),
        "generation": gen,
        "issued": issued,
        "expires": expires,
        "signers_by_kid": signers_by_kid,
        "revoked_kids": revoked_kids,
    }


def extract_offer_kid_hex(data: bytes, label: str = "offer.cose") -> str:
    if len(data) == 0 or len(data) > MAX_OFFER_BYTES:
        die(f"{label}: size {len(data)} outside 1..{MAX_OFFER_BYTES}")
    try:
        kid, _, _ = _decode_cose_sign1(data, TYP_OFFER, label)
    except ValueError as exc:
        die(f"{label}: strict CBOR check failed: {exc}")
    return kid.hex()


def inspect_mac_offer_cbor(
    data: bytes,
    *,
    trust_info: dict[str, Any],
    expected_product: str,
    expected_version: Optional[str] = None,
    expected_build: Optional[int] = None,
    expected_path: Optional[str] = None,
    expected_length: Optional[int] = None,
    expected_sha256: Optional[str] = None,
    now_unix: int,
    label: str = "offer.cose",
) -> dict[str, Any]:
    if expected_product not in MAC_PRODUCT_SPEC:
        die(f"{label}: unsupported Mac product {expected_product!r}")
    spec = MAC_PRODUCT_SPEC[expected_product]
    if len(data) == 0 or len(data) > MAX_OFFER_BYTES:
        die(f"{label}: size {len(data)} outside 1..{MAX_OFFER_BYTES}")
    try:
        kid_bytes, payload, _ = _decode_cose_sign1(data, TYP_OFFER, label)
        expected_keys = {
            "v",
            "product",
            "lane",
            "policy_generation",
            "sequence",
            "issued",
            "expires",
            "release",
            "targets",
            "advisories",
        }
        if set(payload.keys()) != expected_keys:
            raise ValueError(f"offer payload keys mismatch: {sorted(payload.keys())}")
        if payload["v"] != 1:
            raise ValueError(f"unsupported offer version {payload['v']!r}")
        if payload["product"] != expected_product:
            raise ValueError(f"product is {payload['product']!r}, expected {expected_product!r}")
        if payload["lane"] != LANE_RELEASE:
            raise ValueError(f"lane is {payload['lane']!r}, expected {LANE_RELEASE!r}")
        policy_gen = payload["policy_generation"]
        seq = payload["sequence"]
        issued = payload["issued"]
        expires = payload["expires"]
        if not (_is_uint(policy_gen) and policy_gen >= 1 and _is_uint(seq) and seq >= 1):
            raise ValueError("invalid policy_generation or sequence")
        if policy_gen > trust_info["generation"]:
            raise ValueError(
                f"offer policy_generation {policy_gen} exceeds active policy generation {trust_info['generation']}"
            )
        if not (_is_uint(issued) and _is_uint(expires) and issued < expires <= issued + MAX_OFFER_LIFETIME_SECS):
            raise ValueError("invalid offer validity bounds")
        if issued > now_unix + MAX_CLOCK_SKEW_SECS:
            raise ValueError(f"offer issued {issued} is in the future relative to now {now_unix}")
        if now_unix >= expires:
            raise ValueError(f"offer expired at {expires} (now {now_unix})")
        if payload["advisories"] != []:
            raise ValueError(f"advisories must be empty for Mac offers, got {payload['advisories']!r}")

        release = payload["release"]
        if not isinstance(release, dict) or set(release.keys()) != {"coordinate", "revision", "version"}:
            raise ValueError("invalid release map keys")
        ver_list = release["version"]
        rev = release["revision"]
        coord = release["coordinate"]
        if not (isinstance(ver_list, list) and len(ver_list) == 3 and all(_is_uint(x) for x in ver_list)):
            raise ValueError("invalid release version triple")
        if not (_is_uint(rev) and rev >= 1):
            raise ValueError(f"Mac release revision must be >= 1, got {rev!r}")
        short_ver = f"{ver_list[0]}.{ver_list[1]}.{ver_list[2]}"
        canonical_coord = f"{short_ver}-r{rev}"
        if coord != canonical_coord:
            raise ValueError(f"release coordinate {coord!r} != canonical {canonical_coord!r}")
        if expected_version is not None and short_ver != expected_version:
            raise ValueError(f"release version {short_ver!r} != expected {expected_version!r}")
        if expected_build is not None and rev != expected_build:
            raise ValueError(f"release revision {rev} != expected {expected_build}")

        targets = payload["targets"]
        if not (isinstance(targets, list) and len(targets) == 1):
            raise ValueError(f"expected exactly 1 target, got {len(targets) if isinstance(targets, list) else type(targets)}")
        target = targets[0]
        if not isinstance(target, dict) or set(target.keys()) != {"arch", "kind", "length", "path", "sha256"}:
            raise ValueError("invalid target keys")
        if target["kind"] != "dmg":
            raise ValueError(f"target kind is {target['kind']!r}, expected 'dmg'")
        if target["arch"] != spec["target_arch"]:
            raise ValueError(f"target arch is {target['arch']!r}, expected {spec['target_arch']!r}")
        t_len = target["length"]
        t_path = target["path"]
        t_sha = target["sha256"]
        if not (_is_uint(t_len) and t_len >= 1):
            raise ValueError("target length must be positive")
        if not isinstance(t_path, str):
            raise ValueError("target path must be text")
        if expected_product == "solstone-macos":
            canonical_path = f"solstone-macos/releases/v{short_ver}/solstone-{short_ver}.dmg"
        else:
            canonical_path = f"journal-macos/releases/v{short_ver}/build-{rev}/journal-{short_ver}-build-{rev}.dmg"
        if t_path != canonical_path:
            raise ValueError(f"target path {t_path!r} != canonical {canonical_path!r}")
        if expected_path is not None and t_path != expected_path:
            raise ValueError(f"target path {t_path!r} != expected {expected_path!r}")
        if expected_length is not None and t_len != expected_length:
            raise ValueError(f"target length {t_len} != expected {expected_length}")
        if not (isinstance(t_sha, bytes) and len(t_sha) == 32):
            raise ValueError("target sha256 must be 32 bytes")
        t_sha_hex = t_sha.hex()
        if expected_sha256 is not None and t_sha_hex != expected_sha256:
            raise ValueError(f"target sha256 {t_sha_hex} != expected {expected_sha256}")

        kid_hex = kid_bytes.hex()
        if kid_hex in trust_info["revoked_kids"]:
            raise ValueError(f"signing leaf {kid_hex} is revoked in active policy")
        signer_scopes = trust_info["signers_by_kid"].get(kid_hex)
        if signer_scopes is None:
            raise ValueError(f"signing leaf {kid_hex} not authorized in active policy")
        prod_scope = signer_scopes.get(expected_product)
        if prod_scope is None:
            raise ValueError(f"signing leaf {kid_hex} has no scope for {expected_product}")
        if LANE_RELEASE not in prod_scope["lanes"]:
            raise ValueError(f"signing leaf {kid_hex} lacks lane {LANE_RELEASE!r} for {expected_product}")
        missing_arches = [a for a in spec["required_grant_arches"] if a not in prod_scope["arches"]]
        if missing_arches:
            raise ValueError(
                f"signing leaf {kid_hex} for {expected_product} missing required arches {missing_arches} "
                f"(granted: {prod_scope['arches']})"
            )
    except ValueError as exc:
        die(f"{label}: strict CBOR check failed: {exc}")

    return {
        "sha256": sha256_bytes(data),
        "kid": kid_hex,
        "policy_generation": policy_gen,
        "sequence": seq,
        "issued": issued,
        "expires": expires,
        "short_version": short_ver,
        "build": rev,
        "coordinate": canonical_coord,
        "target_path": t_path,
        "target_length": t_len,
        "target_sha256": t_sha_hex,
        "target_arch": target["arch"],
        "granted_arches": list(prod_scope["arches"]),
    }


# ------------------------------------------------------------ S3 / R2 helpers


def load_r2_credentials() -> dict[str, str]:
    path = os.environ.get("SOLSTONE_R2_CREDENTIALS_PATH", DEFAULT_R2_CREDENTIALS_PATH)
    try:
        with open(path, "r", encoding="utf-8") as handle:
            raw = json.load(handle)
    except (OSError, json.JSONDecodeError) as exc:
        die(f"{path}: cannot load R2 credentials: {exc}")

    required = ("access_key_id", "secret_access_key", "endpoint")
    missing = [key for key in required if not raw.get(key)]
    if missing:
        die(f"{path}: missing R2 credential fields: {', '.join(missing)}")
    return {key: str(raw[key]) for key in required}


def _load_fixture_s3_credentials(s3_endpoint: str) -> dict[str, str]:
    key_id = os.environ.get("AWS_ACCESS_KEY_ID", "").strip()
    secret = os.environ.get("AWS_SECRET_ACCESS_KEY", "").strip()
    if not key_id or not secret:
        die(
            "fixture mode requires explicit non-empty AWS_ACCESS_KEY_ID and "
            "AWS_SECRET_ACCESS_KEY environment variables"
        )
    return {
        "access_key_id": key_id,
        "secret_access_key": secret,
        "endpoint": s3_endpoint.rstrip("/"),
    }


def preflight_r2(*, fixture_mode: bool = False, s3_endpoint: Optional[str] = None) -> None:
    """Fail fast if the R2-S3 credential path is broken."""
    try:
        import boto3
        from botocore.config import Config
    except ImportError as exc:
        die(f"boto3/botocore unavailable for R2 preflight: {exc}")

    creds = _load_fixture_s3_credentials(s3_endpoint) if fixture_mode else load_r2_credentials()
    try:
        client = boto3.client(
            "s3",
            endpoint_url=creds["endpoint"],
            aws_access_key_id=creds["access_key_id"],
            aws_secret_access_key=creds["secret_access_key"],
            region_name="auto",
            config=Config(signature_version="s3v4"),
        )
        client.list_objects_v2(Bucket=R2_BUCKET, MaxKeys=1)
    except Exception as exc:
        die(f"R2 credential preflight failed for bucket {R2_BUCKET}: {exc}")


def create_r2_client(*, fixture_mode: bool = False, s3_endpoint: Optional[str] = None):
    try:
        import boto3
        from botocore.config import Config
    except ImportError as exc:
        die(f"boto3/botocore unavailable for R2 upload: {exc}")

    creds = _load_fixture_s3_credentials(s3_endpoint) if fixture_mode else load_r2_credentials()
    return boto3.client(
        "s3",
        endpoint_url=creds["endpoint"],
        aws_access_key_id=creds["access_key_id"],
        aws_secret_access_key=creds["secret_access_key"],
        region_name="auto",
        config=Config(signature_version="s3v4"),
    )


def upload_r2_s3(local_path: str, r2_key: str, content_type: str) -> None:
    try:
        client = create_r2_client()
        client.upload_file(local_path, R2_BUCKET, r2_key, ExtraArgs={"ContentType": content_type})
    except Exception as exc:
        die(f"R2 multipart upload failed for {r2_key}: {exc}")


def client_error_code(exc: Exception) -> str:
    response = getattr(exc, "response", None)
    if not isinstance(response, dict):
        return ""
    error = response.get("Error")
    if not isinstance(error, dict):
        return ""
    return str(error.get("Code", ""))


def client_error_status(exc: Exception) -> int | None:
    response = getattr(exc, "response", None)
    if not isinstance(response, dict):
        return None
    metadata = response.get("ResponseMetadata")
    if not isinstance(metadata, dict):
        return None
    status = metadata.get("HTTPStatusCode")
    return status if isinstance(status, int) else None


def is_not_found_error(exc: Exception) -> bool:
    return client_error_code(exc) in {"404", "NoSuchKey", "NotFound"} or client_error_status(exc) == 404


def is_precondition_failed_error(exc: Exception) -> bool:
    return client_error_code(exc) in {"412", "PreconditionFailed"} or client_error_status(exc) == 412


def s3_get_object(client, r2_key: str, *, max_bytes: Optional[int] = None) -> Optional[Tuple[bytes, str]]:
    """Return (bytes, etag) on HTTP 200, None ONLY on confirmed 404/NoSuchKey.

    Any other HTTP status, network error, missing ETag, or oversized response fails closed.
    """
    try:
        resp = client.get_object(Bucket=R2_BUCKET, Key=r2_key)
    except Exception as exc:
        if is_not_found_error(exc):
            return None
        die(f"R2 get_object failed for {r2_key} (status={client_error_status(exc)}, code={client_error_code(exc)}): {exc}")
    etag = str(resp.get("ETag") or "").strip()
    if not etag:
        die(f"R2 get_object for {r2_key}: missing ETag header")
    body = resp.get("Body")
    if body is None:
        die(f"R2 get_object for {r2_key}: missing Body stream")
    chunks: list[bytes] = []
    total = 0
    try:
        while True:
            chunk = body.read(1024 * 1024)
            if not chunk:
                break
            total += len(chunk)
            if max_bytes is not None and total > max_bytes:
                die(f"R2 object {r2_key}: exceeded maximum size {max_bytes} bytes")
            chunks.append(chunk)
    finally:
        close = getattr(body, "close", None)
        if callable(close):
            close()
    return b"".join(chunks), etag


def prove_existing_journal_dmg(
    client,
    *,
    r2_key: str,
    expected_length: int,
    expected_sha256: str,
    head: Optional[dict] = None,
) -> None:
    """Stream actual remote object bytes to prove exact length and SHA-256 identity.

    Never trusts mutable S3/R2 user Metadata["sha256"] alone.
    """
    if isinstance(client, dict):
        die(
            f"R2 object {r2_key}: metadata-only proof is rejected; "
            "caller must stream actual remote bytes via an S3 client"
        )
    if head is not None:
        content_length = head.get("ContentLength")
        if content_length is not None and content_length != expected_length:
            die(
                f"R2 object {r2_key}: ContentLength is {content_length!r}, "
                f"expected {expected_length}; remote object differs from the local DMG. "
                "Investigate the existing object; this tool will not overwrite, clobber, or reuse it."
            )
    try:
        resp = client.get_object(Bucket=R2_BUCKET, Key=r2_key)
    except Exception as exc:
        die(f"R2 get_object failed while proving existing object {r2_key}: {exc}")
    body = resp.get("Body")
    if body is None:
        die(f"R2 object {r2_key}: missing Body stream while proving byte identity")
    digest = hashlib.sha256()
    total = 0
    try:
        while True:
            chunk = body.read(1024 * 1024)
            if not chunk:
                break
            total += len(chunk)
            if total > expected_length:
                die(
                    f"R2 object {r2_key}: remote stream exceeded expected length {expected_length}; "
                    "remote object differs from the local DMG. "
                    "Investigate the existing object; this tool will not overwrite, clobber, or reuse it."
                )
            digest.update(chunk)
    finally:
        close = getattr(body, "close", None)
        if callable(close):
            close()
    if total != expected_length:
        die(
            f"R2 object {r2_key}: streamed {total} bytes, expected {expected_length}; "
            "remote object differs from the local DMG. "
            "Investigate the existing object; this tool will not overwrite, clobber, or reuse it."
        )
    actual_sha256 = digest.hexdigest()
    if actual_sha256 != expected_sha256:
        die(
            f"R2 object {r2_key}: streamed sha256 {actual_sha256!r} does not match "
            f"expected sha256 {expected_sha256!r}; remote object differs from the local DMG. "
            "Investigate the existing object; this tool will not overwrite, clobber, or reuse it."
        )


def complete_create_only_multipart(
    client,
    *,
    local_path: str,
    identity: ReleaseIdentity,
    content_type: str,
    length: int,
    sha256: str,
    cache_control: Optional[str] = None,
) -> None:
    if length <= 0:
        die(f"{identity.dmg_name}: DMG is empty; refusing create-only upload")

    upload_id = None
    try:
        create_kwargs: dict[str, Any] = {
            "Bucket": R2_BUCKET,
            "Key": identity.dmg_key,
            "ContentType": content_type,
            "Metadata": {
                "sha256": sha256,
                "short-version": identity.short_version,
                "bundle-version": str(identity.bundle_version if identity.bundle_version is not None else ""),
            },
        }
        if cache_control is not None:
            create_kwargs["CacheControl"] = cache_control
        response = client.create_multipart_upload(**create_kwargs)
        upload_id = response["UploadId"]
        parts = []
        with open(local_path, "rb") as handle:
            part_number = 1
            while True:
                chunk = handle.read(MULTIPART_CHUNK_BYTES)
                if not chunk:
                    break
                upload_part_response = client.upload_part(
                    Bucket=R2_BUCKET,
                    Key=identity.dmg_key,
                    UploadId=upload_id,
                    PartNumber=part_number,
                    Body=chunk,
                )
                parts.append({"PartNumber": part_number, "ETag": upload_part_response["ETag"]})
                part_number += 1
        if not parts:
            raise RuntimeError(f"{local_path}: empty DMG")
        client.complete_multipart_upload(
            Bucket=R2_BUCKET,
            Key=identity.dmg_key,
            UploadId=upload_id,
            MultipartUpload={"Parts": parts},
            IfNoneMatch="*",
        )
    except Exception as exc:
        if upload_id is not None:
            try:
                client.abort_multipart_upload(
                    Bucket=R2_BUCKET,
                    Key=identity.dmg_key,
                    UploadId=upload_id,
                )
            except Exception:
                pass
        if is_precondition_failed_error(exc):
            die(
                f"R2 create-only failed for {identity.dmg_key}: object appeared "
                "before multipart completion"
            )
        die(f"R2 create-only multipart upload failed for {identity.dmg_key}: {exc}")


def upload_journal_dmg_create_or_reuse(
    local_path: str,
    identity: ReleaseIdentity,
    content_type: str,
    length: int,
    sha256: str,
    *,
    client=None,
    cache_control: Optional[str] = None,
) -> str:
    if client is None:
        client = create_r2_client()
    try:
        head = client.head_object(Bucket=R2_BUCKET, Key=identity.dmg_key)
    except Exception as exc:
        if not is_not_found_error(exc):
            die(f"R2 head_object failed for {identity.dmg_key}: {exc}")
    else:
        prove_existing_journal_dmg(
            client,
            r2_key=identity.dmg_key,
            expected_length=length,
            expected_sha256=sha256,
            head=head,
        )
        return "reused"

    complete_create_only_multipart(
        client,
        local_path=local_path,
        identity=identity,
        content_type=content_type,
        length=length,
        sha256=sha256,
        cache_control=cache_control,
    )
    return "uploaded"


def s3_put_immutable_bytes(
    client,
    *,
    r2_key: str,
    data: bytes,
    content_type: str,
    expected_sha256: str,
    metadata: Optional[dict[str, str]] = None,
) -> str:
    """Create-only upload for immutable objects with equal-byte skip on existing/412."""
    existing = s3_get_object(client, r2_key, max_bytes=len(data))
    if existing is not None:
        cur_bytes, _ = existing
        if len(cur_bytes) != len(data) or sha256_bytes(cur_bytes) != expected_sha256:
            die(f"R2 immutable collision on {r2_key}: existing bytes differ from expected {expected_sha256}")
        return "reused"
    kwargs: dict[str, Any] = {
        "Bucket": R2_BUCKET,
        "Key": r2_key,
        "Body": data,
        "ContentType": content_type,
        "CacheControl": IMMUTABLE_CACHE,
        "IfNoneMatch": "*",
    }
    if metadata:
        kwargs["Metadata"] = metadata
    try:
        client.put_object(**kwargs)
        return "uploaded"
    except Exception as exc:
        if is_precondition_failed_error(exc):
            raced = s3_get_object(client, r2_key, max_bytes=len(data))
            if raced is not None and len(raced[0]) == len(data) and sha256_bytes(raced[0]) == expected_sha256:
                return "reused"
            die(f"R2 immutable race collision on {r2_key}: concurrent writer stored different bytes")
        die(f"R2 immutable put_object failed for {r2_key}: {exc}")


def s3_put_immutable_file(
    client,
    *,
    local_path: str,
    identity: ReleaseIdentity,
    content_type: str,
    length: int,
    sha256: str,
) -> str:
    """Create-only immutable DMG upload (put_object for small files, multipart for large)."""
    if length <= 0:
        die(f"{identity.dmg_name}: DMG is empty; refusing create-only upload")
    try:
        head = client.head_object(Bucket=R2_BUCKET, Key=identity.dmg_key)
    except Exception as exc:
        if not is_not_found_error(exc):
            die(f"R2 head_object failed for {identity.dmg_key}: {exc}")
    else:
        prove_existing_journal_dmg(
            client,
            r2_key=identity.dmg_key,
            expected_length=length,
            expected_sha256=sha256,
            head=head,
        )
        return "reused"

    if length <= MULTIPART_CHUNK_BYTES:
        with open(local_path, "rb") as handle:
            data = handle.read()
        if len(data) != length or sha256_bytes(data) != sha256:
            die(f"{local_path}: file changed while reading for upload")
        meta = {
            "sha256": sha256,
            "short-version": identity.short_version,
            "bundle-version": str(identity.bundle_version if identity.bundle_version is not None else ""),
        }
        try:
            client.put_object(
                Bucket=R2_BUCKET,
                Key=identity.dmg_key,
                Body=data,
                ContentType=content_type,
                CacheControl=IMMUTABLE_CACHE,
                Metadata=meta,
                IfNoneMatch="*",
            )
            return "uploaded"
        except Exception as exc:
            if is_precondition_failed_error(exc):
                prove_existing_journal_dmg(
                    client,
                    r2_key=identity.dmg_key,
                    expected_length=length,
                    expected_sha256=sha256,
                )
                return "reused"
            die(f"R2 create-only put_object failed for {identity.dmg_key}: {exc}")

    return upload_journal_dmg_create_or_reuse(
        local_path,
        identity,
        content_type,
        length,
        sha256,
        client=client,
        cache_control=IMMUTABLE_CACHE,
    )


def s3_put_cas(
    client,
    *,
    r2_key: str,
    data: bytes,
    content_type: str,
    expected_etag: Optional[str],
    cache_control: str = NO_STORE_CACHE,
) -> str:
    kwargs: dict[str, Any] = {
        "Bucket": R2_BUCKET,
        "Key": r2_key,
        "Body": data,
        "ContentType": content_type,
        "CacheControl": cache_control,
    }
    if expected_etag is None:
        kwargs["IfNoneMatch"] = "*"
    else:
        kwargs["IfMatch"] = expected_etag
    try:
        resp = client.put_object(**kwargs)
    except Exception as exc:
        if is_precondition_failed_error(exc):
            die(f"R2 CAS conflict (HTTP 412) updating {r2_key}; re-read live state and retry")
        die(f"R2 CAS put_object failed for {r2_key}: {exc}")
    return str(resp.get("ETag") or "")


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise urllib.error.HTTPError(req.full_url, code, f"unexpected redirect to {newurl}", headers, fp)


def verify_public_readback(base_url: str, key: str, expected_sha256: str, expected_length: int) -> None:
    url = f"{base_url.rstrip('/')}/{key.lstrip('/')}"
    opener = urllib.request.build_opener(_NoRedirectHandler)
    req = urllib.request.Request(
        url,
        headers={"User-Agent": USER_AGENT, "Cache-Control": "no-cache"},
    )
    try:
        with opener.open(req, timeout=120) as resp:
            if resp.status != 200:
                die(f"readback {url}: expected HTTP 200, got {resp.status}")
            digest = hashlib.sha256()
            total = 0
            while True:
                chunk = resp.read(1024 * 1024)
                if not chunk:
                    break
                total += len(chunk)
                if total > expected_length:
                    die(f"readback {url}: exceeded expected length {expected_length}")
                digest.update(chunk)
    except urllib.error.HTTPError as exc:
        die(f"readback {url}: HTTP {exc.code}: {exc.reason}")
    except Exception as exc:
        die(f"readback {url}: failed: {exc}")
    if total != expected_length:
        die(f"readback {url}: got {total} bytes, expected {expected_length}")
    actual = digest.hexdigest()
    if actual != expected_sha256:
        die(f"readback {url}: sha256 {actual} != expected {expected_sha256}")


def upload(local_path: str, r2_key: str, content_type: str) -> None:
    size = os.path.getsize(local_path)
    if size > WRANGLER_MAX_UPLOAD_BYTES:
        upload_r2_s3(local_path, r2_key, content_type)
        return

    run(
        [
            "wrangler",
            "r2",
            "object",
            "put",
            f"{R2_BUCKET}/{r2_key}",
            f"--file={local_path}",
            "--remote",
            f"--content-type={content_type}",
        ]
    )


def head_check(url: str) -> None:
    status = run(["curl", "-sS", "-I", "-o", "/dev/null", "-w", "%{http_code}", url]).stdout.strip()
    if status != "200":
        die(f"{url}: HEAD returned HTTP {status}")


def preflight_wrangler() -> None:
    """Fail fast if wrangler's Cloudflare auth has degraded."""
    try:
        proc = subprocess.run(["wrangler", "whoami"], capture_output=True, text=True)
    except FileNotFoundError:
        die("wrangler not found on PATH — publish-appcast.py runs on the release host only.")
    combined = (proc.stdout or "") + (proc.stderr or "")
    if proc.returncode != 0 or CF_ACCOUNT_ID not in combined:
        die(
            "wrangler Cloudflare auth is degraded — run 'wrangler login' "
            "(browser OAuth refresh), then retry."
        )


# -------------------------------------------- Root pin & first-bridge guard


def load_root_pin(
    root_pub_arg: Optional[str],
    *,
    fixture_mode: bool,
    fallback_checkout: Optional[pathlib.Path] = None,
) -> tuple[pathlib.Path, bytes, str]:
    if root_pub_arg:
        path = pathlib.Path(root_pub_arg)
    else:
        if fixture_mode:
            die("--pq-root-pub is required in --fixture-mode")
        candidates = []
        if fallback_checkout is not None:
            candidates.append(fallback_checkout / DEFAULT_ROOT_PUB_REL)
        candidates.append(SCRIPT_DIR.parent / DEFAULT_ROOT_PUB_REL)
        path = next((p for p in candidates if p.is_file() and not p.is_symlink()), candidates[0])
    if not path.is_file() or path.is_symlink():
        die(f"pq root public key missing or not a regular file: {path}")
    data = path.read_bytes()
    if len(data) != ROOT_PUB_LEN:
        die(f"pq root public key {path}: expected {ROOT_PUB_LEN} bytes, got {len(data)}")
    kid = sha256_bytes(data)
    if not fixture_mode and kid != PRODUCTION_ROOT_KID:
        die(
            f"pq root public key {path}: sha256 {kid} != pinned production root {PRODUCTION_ROOT_KID} "
            "(non-production roots are refused outside --fixture-mode)"
        )
    return path, data, kid


def _find_7z_binary() -> Optional[str]:
    for name in ("7zz", "7z"):
        found = shutil.which(name)
        if found:
            return found
    local = pathlib.Path.home() / ".local/bin/7zz"
    if local.is_file() and os.access(local, os.X_OK):
        return str(local)
    return None


def _extract_sparkle_binaries_from_dmg(dmg_path: str, bundle_name: str, out_dir: pathlib.Path) -> list[pathlib.Path]:
    """Extract Autoupdate and Sparkle from inside the DMG, asserting exactly 2 regular files."""
    if not os.path.isfile(dmg_path):
        die(f"first-bridge guard: DMG not found: {dmg_path}")
    if sys.platform == "darwin":
        mount_point = out_dir / "mnt"
        mount_point.mkdir(parents=True, exist_ok=True)
        attach = subprocess.run(
            [
                "/usr/bin/hdiutil",
                "attach",
                "-readonly",
                "-nobrowse",
                "-noautoopen",
                "-noverify",
                "-mountpoint",
                str(mount_point),
                dmg_path,
            ],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
        )
        if attach.returncode != 0:
            die(f"first-bridge guard: cannot mount DMG {dmg_path}: {attach.stderr.strip()}")
        try:
            copied: list[pathlib.Path] = []
            for name in ("Autoupdate", "Sparkle"):
                src = mount_point / bundle_name / f"Contents/Frameworks/Sparkle.framework/Versions/B/{name}"
                if not src.is_file() or src.is_symlink():
                    die(f"first-bridge guard: DMG missing {bundle_name}/.../Sparkle.framework/Versions/B/{name}")
                dst = out_dir / name
                shutil.copy2(src, dst)
                copied.append(dst)
            return copied
        finally:
            subprocess.run(
                ["/usr/bin/hdiutil", "detach", "-force", str(mount_point)],
                stdin=subprocess.DEVNULL,
                capture_output=True,
            )

    seven_z = _find_7z_binary()
    if not seven_z:
        die("first-bridge guard: 7zz/7z not found on PATH; cannot inspect DMG contents")
    ext_dir = out_dir / "ext"
    ext_dir.mkdir(parents=True, exist_ok=True)
    patterns = [
        f"*/{bundle_name}/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate",
        f"*/{bundle_name}/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle",
        f"{bundle_name}/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate",
        f"{bundle_name}/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle",
    ]
    proc = subprocess.run(
        [seven_z, "x", "-y", f"-o{ext_dir}", dmg_path, *patterns],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        die(f"first-bridge guard: failed inspecting DMG {dmg_path}: {(proc.stderr or proc.stdout).strip()}")
    found_map: dict[str, list[pathlib.Path]] = {"Autoupdate": [], "Sparkle": []}
    for p in sorted(ext_dir.rglob("*")):
        if p.name in found_map and p.is_file() and not p.is_symlink():
            rel = p.relative_to(ext_dir).as_posix()
            suffix = f"{bundle_name}/Contents/Frameworks/Sparkle.framework/Versions/B/{p.name}"
            if rel == suffix or rel.endswith("/" + suffix):
                found_map[p.name].append(p)
    all_found = found_map["Autoupdate"] + found_map["Sparkle"]
    if len(found_map["Autoupdate"]) != 1 or len(found_map["Sparkle"]) != 1 or len(all_found) != 2:
        die(
            f"first-bridge guard: expected exactly 2 Sparkle binaries (Autoupdate, Sparkle) in {dmg_path}, "
            f"found Autoupdate={len(found_map['Autoupdate'])}, Sparkle={len(found_map['Sparkle'])}"
        )
    return all_found


def inspect_checkout_for_pq_pin(checkout_dir: pathlib.Path, needles: list[bytes]) -> None:
    if not checkout_dir.is_dir():
        die(f"first-bridge guard: checkout directory not found: {checkout_dir}")
    pin_file = checkout_dir / DEFAULT_ROOT_PUB_REL
    if pin_file.exists() or pin_file.is_symlink():
        die(
            f"first-bridge guard: checkout {checkout_dir} contains {DEFAULT_ROOT_PUB_REL}; "
            "bridge release must publish with ML-DSA-65 (--pq-offer / --pq-trust-bundle)"
        )
    xcfw = checkout_dir / DEFAULT_XCFRAMEWORK_REL
    if not xcfw.is_dir():
        die(f"first-bridge guard: checkout {checkout_dir} missing {DEFAULT_XCFRAMEWORK_REL}; cannot prove pre-bridge")
    bins = [
        xcfw / "macos-arm64_x86_64/Sparkle.framework/Versions/B/Autoupdate",
        xcfw / "macos-arm64_x86_64/Sparkle.framework/Versions/B/Sparkle",
    ]
    for b in bins:
        if not b.is_file() or b.is_symlink():
            die(f"first-bridge guard: checkout missing Sparkle binary {b}; cannot prove pre-bridge")
        raw = b.read_bytes()
        for needle in needles:
            if needle in raw:
                die(
                    f"first-bridge guard: checkout binary {b} embeds the ML-DSA-65 root pin; "
                    "bridge release must publish with ML-DSA-65 (--pq-offer / --pq-trust-bundle)"
                )


def enforce_first_bridge_guard(
    client,
    *,
    app: str,
    dmg_path: str,
    checkout_dir: pathlib.Path,
    fixture_mode: bool,
    root_pub_arg: Optional[str],
) -> None:
    """Allow native-only production publish ONLY when pointer is confirmed 404 AND both DMG and checkout lack the root pin."""
    product = APP_TO_PRODUCT[app]
    offer_key = f"{PQ_PREFIX}{product}/{LANE_RELEASE}/offer.cose"
    existing = s3_get_object(client, offer_key, max_bytes=MAX_OFFER_BYTES)
    if existing is not None:
        die(
            f"first-bridge guard: {offer_key} is already active (HTTP 200); "
            "native-only publish is refused after ML-DSA-65 activation"
        )

    needles: list[bytes] = []
    if root_pub_arg:
        _, rbytes, _ = load_root_pin(root_pub_arg, fixture_mode=fixture_mode)
        needles.append(rbytes)
    else:
        _, rbytes, _ = load_root_pin(None, fixture_mode=False)
        needles.append(rbytes)
    if fixture_mode:
        # Also detect the compiled production root pin if present beside this script.
        prod_pin = SCRIPT_DIR.parent / DEFAULT_ROOT_PUB_REL
        if prod_pin.is_file() and not prod_pin.is_symlink():
            pdata = prod_pin.read_bytes()
            if len(pdata) == ROOT_PUB_LEN and sha256_bytes(pdata) == PRODUCTION_ROOT_KID and pdata not in needles:
                needles.append(pdata)

    inspect_checkout_for_pq_pin(checkout_dir, needles)

    bundle_name = MAC_PRODUCT_SPEC[product]["bundle_name"]
    with tempfile.TemporaryDirectory(prefix="publish-bridge-guard-") as td:
        bins = _extract_sparkle_binaries_from_dmg(dmg_path, bundle_name, pathlib.Path(td))
        for b in bins:
            raw = b.read_bytes()
            for needle in needles:
                if needle in raw:
                    die(
                        f"first-bridge guard: candidate DMG binary {b.name} embeds the ML-DSA-65 root pin; "
                        "bridge release must publish with ML-DSA-65 (--pq-offer / --pq-trust-bundle)"
                    )


# ------------------------------------------------ Signer CLI wrappers


def validate_signer_binary(signer_arg: str, expected_sha256: Optional[str], *, fixture_mode: bool) -> tuple[pathlib.Path, str]:
    path = pathlib.Path(signer_arg)
    if not path.is_file() or not os.access(path, os.X_OK):
        die(f"--pq-signer is missing or not executable: {path}")
    actual = hash_file_sha256(str(path))
    if expected_sha256 is not None:
        exp = expected_sha256.strip().lower()
        if not SHA256_RE.fullmatch(exp):
            die(f"--pq-signer-sha256 must be 64 lowercase hex characters, got {expected_sha256!r}")
        if actual != exp:
            die(f"--pq-signer digest mismatch: got {actual}, expected {exp}")
    elif not fixture_mode:
        die("--pq-signer-sha256 is required in production mode")
    return path, actual


def run_signer_json(signer: pathlib.Path, argv: list[str], label: str) -> dict[str, Any]:
    proc = subprocess.run([str(signer), *argv], capture_output=True, text=True)
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip()
        die(f"{label}: signer refused (exit {proc.returncode}): {detail}")
    out = (proc.stdout or "").strip()
    try:
        return json.loads(out)
    except json.JSONDecodeError as exc:
        die(f"{label}: invalid signer JSON output: {exc}: {out!r}")


def stage_file_for_signer(stage_root: pathlib.Path, rel_path: str, local_path: str) -> pathlib.Path:
    dst = stage_root / rel_path
    dst.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.link(local_path, dst)
    except OSError:
        shutil.copy2(local_path, dst)
    return dst


def verify_bundle_reproducibility(
    signer: pathlib.Path,
    *,
    root_pub_path: pathlib.Path,
    policy_path: pathlib.Path,
    transition_paths: list[pathlib.Path],
    expected_bundle_bytes: bytes,
    tmp_dir: pathlib.Path,
) -> None:
    rebuilt = tmp_dir / "rebuilt-trust.cbor"
    argv = ["bundle", "--policy", str(policy_path), "--root-pub", str(root_pub_path), "--out", str(rebuilt)]
    for tp in transition_paths:
        argv.extend(["--transition", str(tp)])
    run_signer_json(signer, argv, "bundle reproducibility")
    got = rebuilt.read_bytes()
    if got != expected_bundle_bytes:
        die(
            f"--pq-trust-bundle digest {sha256_bytes(expected_bundle_bytes)} does not match "
            f"rebuilt bundle digest {sha256_bytes(got)} from --pq-policy / --pq-transition"
        )


def verify_with_signer(
    signer: pathlib.Path,
    *,
    root_pub_path: pathlib.Path,
    bundle_path: pathlib.Path,
    offer_path: Optional[pathlib.Path] = None,
    product: Optional[str] = None,
    staged_dir: Optional[pathlib.Path] = None,
    host_arch: Optional[str] = None,
    now_unix: Optional[int] = None,
    label: str,
) -> dict[str, Any]:
    argv = ["verify", "--root-pub", str(root_pub_path), "--bundle", str(bundle_path)]
    if offer_path is not None:
        assert product is not None
        argv.extend(["--offer", str(offer_path), "--product", product, "--lane", LANE_RELEASE])
    if staged_dir is not None:
        argv.extend(["--staged", str(staged_dir)])
    if host_arch is not None:
        argv.extend(["--host-arch", host_arch])
    if now_unix is not None:
        argv.extend(["--now", str(now_unix)])
    return run_signer_json(signer, argv, label)


def run_promote_check(
    signer: pathlib.Path,
    *,
    root_pub_path: pathlib.Path,
    bundle_path: pathlib.Path,
    product: str,
    candidate_path: pathlib.Path,
    current_path: Optional[pathlib.Path],
    now_unix: Optional[int] = None,
) -> dict[str, Any]:
    argv = [
        "promote-check",
        "--root-pub",
        str(root_pub_path),
        "--bundle",
        str(bundle_path),
        "--product",
        product,
        "--lane",
        LANE_RELEASE,
        "--candidate",
        str(candidate_path),
        "--current",
        str(current_path) if current_path is not None else "none",
    ]
    if now_unix is not None:
        argv.extend(["--now", str(now_unix)])
    return run_signer_json(signer, argv, f"promote-check {product}")


def _write_receipt(receipt_out: Optional[str], doc: dict[str, Any]) -> None:
    if not receipt_out:
        return
    out_path = pathlib.Path(receipt_out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=out_path.parent, delete=False) as tf:
        json.dump(doc, tf, indent=2, sort_keys=True)
        tf.write("\n")
        tmp_name = tf.name
    os.replace(tmp_name, out_path)


# ------------------------------------------------------------ Main orchestration


def _resolve_checkout_dir(args: argparse.Namespace) -> Optional[pathlib.Path]:
    if args.app == "sol":
        return pathlib.Path(args.source_checkout) if args.source_checkout else None
    raw = args.support_checkout or os.environ.get("MACOS_SUPPORT_ROOT", "").strip()
    return pathlib.Path(raw) if raw else None


_GIT_ENV_STRIP = frozenset(
    {
        "GIT_DIR",
        "GIT_WORK_TREE",
        "GIT_COMMON_DIR",
        "GIT_INDEX_FILE",
        "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES",
        "GIT_REPLACE_REF_BASE",
    }
)


def _sanitized_git_env() -> dict[str, str]:
    return {k: v for k, v in os.environ.items() if k not in _GIT_ENV_STRIP}


def _run_git_plumbing(repo_dir: pathlib.Path, args: list[str], *, label: str) -> bytes:
    try:
        proc = subprocess.run(
            ["git", "--no-replace-objects", "-C", str(repo_dir), *args],
            env=_sanitized_git_env(),
            capture_output=True,
            check=False,
        )
    except OSError as exc:
        die(f"{label}: git invocation failed: {exc}")
    if proc.returncode != 0:
        err = proc.stderr.decode("utf-8", errors="replace").strip()
        die(f"{label}: git {' '.join(args)} failed (rc={proc.returncode}): {err}")
    return proc.stdout


def _verify_gate_commit_binding(
    *,
    obs_commit: str,
    source_commit: str,
    harness_pin_path: str,
    git_repo: Optional[pathlib.Path],
    explicit_git_repo: bool,
    obs: dict[str, Any],
    commit_key: str,
    label: str,
) -> dict[str, Any]:
    """Verify gate report commit equals source_commit OR is a strict linear descendant
    whose diff from source_commit (net and per-commit) modifies only harness_pin_path."""
    if not COMMIT40_RE.fullmatch(source_commit):
        die(f"{label}: malformed identity record source_commit {source_commit!r}")
    if not COMMIT40_RE.fullmatch(obs_commit):
        die(f"{label}: missing or malformed observations.{commit_key} {obs_commit!r}")
    if explicit_git_repo:
        if git_repo is None or not git_repo.is_dir():
            die(f"{label}: --pq-git-repo missing or not a directory: {git_repo}")
    if obs_commit == source_commit:
        return {
            "source_commit": source_commit,
            "gate_commit": obs_commit,
            "harness_pin_only_delta": False,
        }
    if git_repo is None or not git_repo.is_dir():
        die(
            f"{label}: observations.{commit_key} {obs_commit!r} != identity record source_commit "
            f"{source_commit!r} (no readable git checkout to verify harness-pin-only descendant)"
        )
    toplevel_raw = _run_git_plumbing(git_repo, ["rev-parse", "--show-toplevel"], label=label)
    try:
        toplevel = pathlib.Path(toplevel_raw.rstrip(b"\r\n").decode("utf-8", errors="strict"))
    except UnicodeDecodeError:
        die(f"{label}: resolved git toplevel path is not valid UTF-8")
    if not toplevel.is_dir():
        die(f"{label}: resolved git toplevel is not a directory: {toplevel}")

    for commit_role, sha in (("source_commit", source_commit), (f"observations.{commit_key}", obs_commit)):
        obj_type = _run_git_plumbing(toplevel, ["cat-file", "-t", sha], label=label).strip()
        if obj_type != b"commit":
            die(f"{label}: {commit_role} {sha!r} is git object type {obj_type.decode('utf-8', errors='replace')!r}, expected 'commit'")

    try:
        anc = subprocess.run(
            ["git", "--no-replace-objects", "-C", str(toplevel), "merge-base", "--is-ancestor", source_commit, obs_commit],
            env=_sanitized_git_env(),
            capture_output=True,
            check=False,
        )
    except OSError as exc:
        die(f"{label}: git merge-base invocation failed: {exc}")
    if anc.returncode != 0:
        if anc.returncode != 1:
            err = anc.stderr.decode("utf-8", errors="replace").strip()
            die(f"{label}: git merge-base --is-ancestor failed (rc={anc.returncode}): {err}")
        die(
            f"{label}: observations.{commit_key} {obs_commit!r} is not a descendant of "
            f"identity record source_commit {source_commit!r}"
        )

    merges_raw = _run_git_plumbing(
        toplevel, ["rev-list", "--merges", f"{source_commit}..{obs_commit}"], label=label
    )
    if merges_raw.strip():
        die(
            f"{label}: merge commit(s) found between source_commit {source_commit!r} "
            f"and gate commit {obs_commit!r}; only linear harness-pin commits are allowed"
        )

    pin_path_bytes = harness_pin_path.encode("utf-8")
    net_raw = _run_git_plumbing(
        toplevel,
        ["diff-tree", "-r", "--no-renames", "--no-commit-id", "--name-only", "-z", source_commit, obs_commit],
        label=label,
    )
    net_files_b = [p for p in net_raw.split(b"\x00") if p]
    if net_files_b != [pin_path_bytes]:
        shown = [p.decode("utf-8", errors="replace") for p in net_files_b]
        die(
            f"{label}: gate commit {obs_commit!r} differs from source_commit {source_commit!r} "
            f"on {shown!r}; only [{harness_pin_path!r}] may change"
        )

    commits_raw = _run_git_plumbing(toplevel, ["rev-list", f"{source_commit}..{obs_commit}"], label=label)
    commits = [c for c in commits_raw.decode("ascii", errors="strict").splitlines() if c]
    if not commits:
        die(f"{label}: empty commit range between {source_commit!r} and {obs_commit!r}")
    for c in commits:
        step_raw = _run_git_plumbing(
            toplevel,
            ["diff-tree", "--no-commit-id", "--no-renames", "--name-only", "-r", "-z", c],
            label=label,
        )
        step_files_b = [p for p in step_raw.split(b"\x00") if p]
        if step_files_b != [pin_path_bytes]:
            shown = [p.decode("utf-8", errors="replace") for p in step_files_b]
            die(
                f"{label}: intermediate commit {c!r} between {source_commit!r} and {obs_commit!r} "
                f"touched {shown!r}; only [{harness_pin_path!r}] may change"
            )

    ls_raw = _run_git_plumbing(
        toplevel, ["ls-tree", "-z", obs_commit, "--", harness_pin_path], label=label
    )
    ls_entries_b = [e for e in ls_raw.split(b"\x00") if e]
    expected_ls_re = re.compile(rb"^100644 blob [0-9a-f]{40}\t" + re.escape(pin_path_bytes) + rb"$")
    if len(ls_entries_b) != 1 or not expected_ls_re.fullmatch(ls_entries_b[0]):
        shown = [e.decode("utf-8", errors="replace") for e in ls_entries_b]
        die(
            f"{label}: {harness_pin_path!r} at {obs_commit!r} must be a 100644 regular blob, "
            f"got {shown!r}"
        )

    blob_raw = _run_git_plumbing(
        toplevel, ["cat-file", "blob", f"{obs_commit}:{harness_pin_path}"], label=label
    )
    try:
        blob_text = blob_raw.decode("ascii")
    except UnicodeDecodeError:
        die(f"{label}: {harness_pin_path!r} at {obs_commit!r} is not ASCII 40-hex commit SHA")
    pin_match = re.fullmatch(r"([0-9a-f]{40})(?:\r?\n)?", blob_text)
    if not pin_match:
        die(f"{label}: {harness_pin_path!r} at {obs_commit!r} must contain exactly a 40-hex commit SHA")
    pin_sha = pin_match.group(1)

    for obs_key in ("harness_pin", "harness_head"):
        raw_val = obs.get(obs_key)
        if raw_val is not None:
            got_val = str(raw_val).strip().lower()
            if got_val != pin_sha:
                die(
                    f"{label}: observations.{obs_key} {got_val!r} != {harness_pin_path} "
                    f"pin {pin_sha!r} at gate commit {obs_commit!r}"
                )

    return {
        "source_commit": source_commit,
        "gate_commit": obs_commit,
        "harness_pin_only_delta": True,
        "gate_commit_diff_only": [harness_pin_path],
        "harness_pin_sha": pin_sha,
    }


def verify_private_gate_receipt(
    receipt_path_str: str,
    *,
    expected_product: str,
    expected_coordinate: str,
    expected_dmg_sha256: str,
    expected_dmg_bytes: int,
    expected_offer_sha256: str,
    identity_record_path: str,
    gate_report_path: str,
    git_repo: Optional[pathlib.Path] = None,
    explicit_git_repo: bool = False,
) -> dict[str, Any]:
    """Verify a PASS private exact-binary gate receipt and both underlying source records
    before the first public write.

    Required directly inside publish-appcast.py for every new bridge-capable candidate
    publish (so direct script and Makefile invocations cannot bypass the private gate).
    Both ``identity_record_path`` and ``gate_report_path`` are mandatory; the gate report
    must itself record the exact rig-observed offer digest (``observations.rig_offer_sha256``),
    exact DMG digest, source commit, allowed release profile, and every required passing lane,
    step, and remote-delivery verdict.

    Unchanged companion activation (--activate-served) and quiet renewal (--renew)
    use the required --published-receipt and verified served-byte path instead.
    """
    spec = MAC_PRODUCT_SPEC[expected_product]
    if not str(receipt_path_str or "").strip():
        die("private-gate receipt path is required for new candidate publish")
    if not str(identity_record_path or "").strip():
        die("--pq-identity-record is required for new candidate publish")
    if not str(gate_report_path or "").strip():
        die("--pq-gate-report is required for new candidate publish")

    path = pathlib.Path(receipt_path_str)
    if not path.is_file() or path.is_symlink():
        die(f"private-gate receipt missing or not a regular file: {path}")
    raw = path.read_bytes()
    receipt_sha = sha256_bytes(raw)
    try:
        doc = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        die(f"private-gate receipt {path}: invalid JSON: {exc}")
    if not isinstance(doc, dict):
        die(f"private-gate receipt {path}: root must be a JSON object")
    if doc.get("schema") != PRIVATE_GATE_SCHEMA:
        die(f"private-gate receipt {path}: schema is {doc.get('schema')!r}, expected {PRIVATE_GATE_SCHEMA!r}")
    if doc.get("result") != "PASS":
        die(f"private-gate receipt {path}: result is {doc.get('result')!r}, expected 'PASS'")
    if doc.get("product") != expected_product:
        die(f"private-gate receipt {path}: product is {doc.get('product')!r}, expected {expected_product!r}")
    if doc.get("lane") != LANE_RELEASE:
        die(f"private-gate receipt {path}: lane is {doc.get('lane')!r}, expected {LANE_RELEASE!r}")
    if doc.get("bundle_id") != spec["bundle_id"]:
        die(f"private-gate receipt {path}: bundle_id is {doc.get('bundle_id')!r}, expected {spec['bundle_id']!r}")
    if doc.get("coordinate") != expected_coordinate:
        die(f"private-gate receipt {path}: coordinate is {doc.get('coordinate')!r}, expected {expected_coordinate!r}")
    profile = doc.get("profile")
    if not isinstance(profile, str) or profile not in spec["allowed_gate_profiles"]:
        die(
            f"private-gate receipt {path}: profile {profile!r} not allowed for {expected_product} "
            f"(expected one of {spec['allowed_gate_profiles']})"
        )
    if str(doc.get("dmg_sha256", "")).strip().lower() != expected_dmg_sha256:
        die(
            f"private-gate receipt {path}: dmg_sha256 {doc.get('dmg_sha256')!r} "
            f"!= candidate DMG {expected_dmg_sha256!r}"
        )
    if doc.get("dmg_bytes") != expected_dmg_bytes or isinstance(doc.get("dmg_bytes"), bool):
        die(
            f"private-gate receipt {path}: dmg_bytes {doc.get('dmg_bytes')!r} "
            f"!= candidate DMG length {expected_dmg_bytes}"
        )
    if str(doc.get("offer_sha256", "")).strip().lower() != expected_offer_sha256:
        die(
            f"private-gate receipt {path}: offer_sha256 {doc.get('offer_sha256')!r} "
            f"!= candidate offer {expected_offer_sha256!r}"
        )
    if str(doc.get("observed_offer_sha256", "")).strip().lower() != expected_offer_sha256:
        die(
            f"private-gate receipt {path}: observed_offer_sha256 {doc.get('observed_offer_sha256')!r} "
            f"!= candidate offer {expected_offer_sha256!r}"
        )
    if doc.get("origin") != BASE_URL:
        die(f"private-gate receipt {path}: origin must be {BASE_URL!r}, got {doc.get('origin')!r}")
    if doc.get("ordinary_owner_tls") is not True:
        die(f"private-gate receipt {path}: ordinary_owner_tls must be true")
    if doc.get("hosts_restored") is not True or doc.get("ca_removed") is not True:
        die(f"private-gate receipt {path}: teardown incomplete (hosts_restored and ca_removed must be true)")

    id_sha = str(doc.get("identity_record_sha256", "")).strip().lower()
    if not SHA256_RE.fullmatch(id_sha):
        die(f"private-gate receipt {path}: missing or malformed identity_record_sha256")
    gate_sha = str(doc.get("gate_report_sha256", "")).strip().lower()
    if not SHA256_RE.fullmatch(gate_sha):
        die(f"private-gate receipt {path}: missing or malformed gate_report_sha256")
    if doc.get("gate_result") != "PASS":
        die(f"private-gate receipt {path}: gate_result must be 'PASS', got {doc.get('gate_result')!r}")
    rec_commit = str(doc.get("source_commit", "")).strip().lower()
    if not COMMIT40_RE.fullmatch(rec_commit):
        die(f"private-gate receipt {path}: missing or malformed source_commit")

    req_lanes = set(GATE_PROFILE_REQUIREMENTS[profile]["lanes"])
    req_steps = set(GATE_PROFILE_REQUIREMENTS[profile]["steps"])

    checked_lanes = doc.get("checked_lanes")
    if not (isinstance(checked_lanes, list) and len(checked_lanes) >= 1):
        die(f"private-gate receipt {path}: checked_lanes must be a non-empty list")
    receipt_lane_names: list[str] = []
    for idx, row in enumerate(checked_lanes, start=1):
        if not isinstance(row, dict) or row.get("result") != "PASS":
            die(f"private-gate receipt {path}: checked_lanes[{idx}] is not a passing lane entry")
        lname = str(row.get("name", "")).strip()
        if not lname or lname in receipt_lane_names:
            die(f"private-gate receipt {path}: checked_lanes[{idx}] has missing or duplicate lane name {lname!r}")
        receipt_lane_names.append(lname)
    if not req_lanes.issubset(set(receipt_lane_names)):
        missing = sorted(req_lanes - set(receipt_lane_names))
        die(f"private-gate receipt {path}: checked_lanes missing required lane(s) for profile {profile!r}: {missing}")

    # Mandatory underlying pre-sign build identity record check
    ip = pathlib.Path(identity_record_path)
    if not ip.is_file() or ip.is_symlink():
        die(f"--pq-identity-record missing or not a regular file: {ip}")
    iraw = ip.read_bytes()
    if sha256_bytes(iraw) != id_sha:
        die(f"--pq-identity-record {ip}: sha256 {sha256_bytes(iraw)} != receipt identity_record_sha256 {id_sha}")
    try:
        idoc = json.loads(iraw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        die(f"--pq-identity-record {ip}: invalid JSON: {exc}")
    id_commit = str(idoc.get("source_commit", "")).strip().lower() if isinstance(idoc, dict) else ""
    if (
        not isinstance(idoc, dict)
        or idoc.get("schema") != PRESIGN_IDENTITY_SCHEMA
        or idoc.get("product") != expected_product
        or idoc.get("bundle_id") != spec["bundle_id"]
        or idoc.get("coordinate") != expected_coordinate
        or str(idoc.get("dmg_sha256", "")).strip().lower() != expected_dmg_sha256
        or idoc.get("bytes") != expected_dmg_bytes
        or isinstance(idoc.get("bytes"), bool)
        or not COMMIT40_RE.fullmatch(id_commit)
        or id_commit != rec_commit
    ):
        die(f"--pq-identity-record {ip}: fields do not match candidate identity/DMG/source_commit")

    # Mandatory underlying rig gate report check (bound to rig-observed offer digest + profile/lanes/steps)
    gp = pathlib.Path(gate_report_path)
    if not gp.is_file() or gp.is_symlink():
        die(f"--pq-gate-report missing or not a regular file: {gp}")
    graw = gp.read_bytes()
    if sha256_bytes(graw) != gate_sha:
        die(f"--pq-gate-report {gp}: sha256 {sha256_bytes(graw)} != receipt gate_report_sha256 {gate_sha}")
    try:
        gdoc = json.loads(graw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        die(f"--pq-gate-report {gp}: invalid JSON: {exc}")
    if not isinstance(gdoc, dict) or gdoc.get("result") != "PASS":
        die(f"--pq-gate-report {gp}: gate report result is not 'PASS'")
    if gdoc.get("failure") is not None:
        die(f"--pq-gate-report {gp}: gate report records non-null failure: {gdoc.get('failure')!r}")
    gprofile = gdoc.get("profile")
    if gprofile != profile:
        die(f"--pq-gate-report {gp}: profile {gprofile!r} != receipt profile {profile!r}")

    obs = gdoc.get("observations")
    if not isinstance(obs, dict):
        die(f"--pq-gate-report {gp}: missing observations object")
    commit_key = spec["gate_commit_key"]
    obs_commit_raw = obs.get(commit_key)
    if obs_commit_raw is None and profile != "paired":
        obs_commit_raw = obs.get("product_commit")
    obs_commit = str(obs_commit_raw or "").strip().lower()
    commit_info = _verify_gate_commit_binding(
        obs_commit=obs_commit,
        source_commit=id_commit,
        harness_pin_path=spec["harness_pin_path"],
        git_repo=git_repo,
        explicit_git_repo=explicit_git_repo,
        obs=obs,
        commit_key=commit_key,
        label=f"--pq-gate-report {gp}",
    )
    rec_gate_commit_raw = doc.get("gate_commit")
    if rec_gate_commit_raw is not None:
        rec_gate_commit = str(rec_gate_commit_raw).strip().lower()
        if not COMMIT40_RE.fullmatch(rec_gate_commit) or rec_gate_commit != commit_info["gate_commit"]:
            die(
                f"private-gate receipt {path}: gate_commit {rec_gate_commit!r} "
                f"!= gate report commit {commit_info['gate_commit']!r}"
            )
    elif commit_info["harness_pin_only_delta"]:
        die(
            f"private-gate receipt {path}: missing gate_commit required for harness-pin-only "
            f"gate commit {commit_info['gate_commit']!r}"
        )
    rec_diff_only = doc.get("gate_commit_diff_only")
    if commit_info["harness_pin_only_delta"]:
        if rec_diff_only != commit_info["gate_commit_diff_only"]:
            die(
                f"private-gate receipt {path}: gate_commit_diff_only {rec_diff_only!r} "
                f"!= {commit_info['gate_commit_diff_only']!r}"
            )
    elif rec_diff_only is not None:
        die(
            f"private-gate receipt {path}: unexpected gate_commit_diff_only {rec_diff_only!r} "
            f"when gate_commit equals source_commit"
        )

    obs_dmgs = obs.get("rig_dmg_sha256")
    if not isinstance(obs_dmgs, dict):
        die(f"--pq-gate-report {gp}: missing observations.rig_dmg_sha256")
    got_dmg_sha = str(obs_dmgs.get(spec["gate_dmg_key"], "")).strip().lower()
    if got_dmg_sha != expected_dmg_sha256:
        die(
            f"--pq-gate-report {gp}: observations.rig_dmg_sha256.{spec['gate_dmg_key']} "
            f"{got_dmg_sha!r} != candidate DMG {expected_dmg_sha256!r}"
        )

    obs_offers = obs.get("rig_offer_sha256")
    if not isinstance(obs_offers, dict):
        die(f"--pq-gate-report {gp}: missing observations.rig_offer_sha256 (rig-observed offer digest required)")
    got_offer_sha = str(obs_offers.get(spec["gate_offer_key"], "")).strip().lower()
    if not SHA256_RE.fullmatch(got_offer_sha):
        die(
            f"--pq-gate-report {gp}: missing or malformed observations.rig_offer_sha256.{spec['gate_offer_key']}"
        )
    if got_offer_sha != expected_offer_sha256:
        die(
            f"--pq-gate-report {gp}: observations.rig_offer_sha256.{spec['gate_offer_key']} "
            f"{got_offer_sha!r} != candidate offer {expected_offer_sha256!r} "
            f"(gate ran against a different offer)"
        )

    glanes = gdoc.get("lanes")
    if not (isinstance(glanes, list) and len(glanes) >= 1):
        die(f"--pq-gate-report {gp}: lanes must be a non-empty list")
    gate_lane_names: list[str] = []
    for idx, row in enumerate(glanes, start=1):
        if not isinstance(row, dict):
            die(f"--pq-gate-report {gp}: lanes[{idx}] must be an object")
        lname = str(row.get("lane") or "").strip()
        if not lname or lname in gate_lane_names:
            die(f"--pq-gate-report {gp}: lanes[{idx}] missing or duplicate 'lane' name {lname!r}")
        ec = row.get("exit_code")
        if row.get("result") != "PASS" or ec != 0 or isinstance(ec, bool):
            die(f"--pq-gate-report {gp}: lane {lname!r} did not pass (result={row.get('result')!r}, exit_code={ec!r})")
        gate_lane_names.append(lname)
    if not req_lanes.issubset(set(gate_lane_names)):
        missing = sorted(req_lanes - set(gate_lane_names))
        die(f"--pq-gate-report {gp}: missing required lane(s) for profile {profile!r}: {missing}")
    if receipt_lane_names != gate_lane_names:
        die(
            f"--pq-gate-report {gp}: lane list {gate_lane_names!r} "
            f"!= receipt checked_lanes {receipt_lane_names!r}"
        )

    gsteps = gdoc.get("steps")
    if not (isinstance(gsteps, list) and len(gsteps) >= 1):
        die(f"--pq-gate-report {gp}: steps must be a non-empty list")
    step_names: list[str] = []
    for idx, row in enumerate(gsteps, start=1):
        if not isinstance(row, dict):
            die(f"--pq-gate-report {gp}: steps[{idx}] must be an object")
        sname = str(row.get("step") or "").strip()
        ec = row.get("exit_code")
        if not sname or sname in step_names:
            die(f"--pq-gate-report {gp}: steps[{idx}] missing or duplicate 'step' name {sname!r}")
        if ec != 0 or isinstance(ec, bool):
            die(f"--pq-gate-report {gp}: step {sname!r} failed (exit_code={ec!r})")
        step_names.append(sname)
    if not req_steps.issubset(set(step_names)):
        missing = sorted(req_steps - set(step_names))
        die(f"--pq-gate-report {gp}: missing required step(s) for profile {profile!r}: {missing}")

    delivery = gdoc.get("remote_delivery")
    if (
        not isinstance(delivery, dict)
        or delivery.get("result") != "PASS"
        or delivery.get("exit_code") != 0
        or isinstance(delivery.get("exit_code"), bool)
    ):
        die(f"--pq-gate-report {gp}: remote_delivery must have result='PASS' and exit_code=0")

    result = {
        "mode": "private-origin",
        "path": str(path),
        "sha256": receipt_sha,
        "profile": profile,
        "source_commit": id_commit,
        "gate_commit": commit_info["gate_commit"],
        "observed_offer_sha256": got_offer_sha,
        "identity_record_sha256": id_sha,
        "gate_report_sha256": gate_sha,
        "checked_lanes": gate_lane_names,
        "checked_steps": step_names,
    }
    if commit_info["harness_pin_only_delta"]:
        result["gate_commit_diff_only"] = commit_info["gate_commit_diff_only"]
    return result


def verify_standard_gate_inputs(
    *,
    expected_product: str,
    expected_coordinate: str,
    expected_dmg_sha256: str,
    expected_dmg_bytes: int,
    identity_record_path: str,
    gate_report_path: str,
    git_repo: Optional[pathlib.Path] = None,
    explicit_git_repo: bool = False,
) -> dict[str, Any]:
    """Verify exact pre-sign identity record and passing ja1r gate report for routine
    Mac PQ releases where the on-demand private-origin TLS gate is not invoked."""
    spec = MAC_PRODUCT_SPEC[expected_product]

    ip = pathlib.Path(identity_record_path)
    if not ip.is_file() or ip.is_symlink():
        die(f"--pq-identity-record missing or not a regular file: {ip}")
    iraw = ip.read_bytes()
    id_sha = sha256_bytes(iraw)
    try:
        idoc = json.loads(iraw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        die(f"--pq-identity-record {ip}: invalid JSON: {exc}")
    id_commit = str(idoc.get("source_commit", "")).strip().lower() if isinstance(idoc, dict) else ""
    if (
        not isinstance(idoc, dict)
        or idoc.get("schema") != PRESIGN_IDENTITY_SCHEMA
        or idoc.get("product") != expected_product
        or idoc.get("bundle_id") != spec["bundle_id"]
        or idoc.get("coordinate") != expected_coordinate
        or str(idoc.get("dmg_sha256", "")).strip().lower() != expected_dmg_sha256
        or idoc.get("bytes") != expected_dmg_bytes
        or isinstance(idoc.get("bytes"), bool)
        or not COMMIT40_RE.fullmatch(id_commit)
    ):
        die(f"--pq-identity-record {ip}: fields do not match candidate identity/DMG/source_commit")

    gp = pathlib.Path(gate_report_path)
    if not gp.is_file() or gp.is_symlink():
        die(f"--pq-gate-report missing or not a regular file: {gp}")
    graw = gp.read_bytes()
    gate_sha = sha256_bytes(graw)
    try:
        gdoc = json.loads(graw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        die(f"--pq-gate-report {gp}: invalid JSON: {exc}")
    if not isinstance(gdoc, dict) or gdoc.get("result") != "PASS":
        die(f"--pq-gate-report {gp}: gate report result is not 'PASS'")
    if gdoc.get("failure") is not None:
        die(f"--pq-gate-report {gp}: gate report records non-null failure: {gdoc.get('failure')!r}")
    profile = gdoc.get("profile")
    if not isinstance(profile, str) or profile not in spec["allowed_gate_profiles"]:
        die(
            f"--pq-gate-report {gp}: profile {profile!r} not allowed for {expected_product} "
            f"(expected one of {spec['allowed_gate_profiles']})"
        )

    obs = gdoc.get("observations")
    if not isinstance(obs, dict):
        die(f"--pq-gate-report {gp}: missing observations object")
    commit_key = spec["gate_commit_key"]
    obs_commit_raw = obs.get(commit_key)
    if obs_commit_raw is None and profile != "paired":
        obs_commit_raw = obs.get("product_commit")
    obs_commit = str(obs_commit_raw or "").strip().lower()
    commit_info = _verify_gate_commit_binding(
        obs_commit=obs_commit,
        source_commit=id_commit,
        harness_pin_path=spec["harness_pin_path"],
        git_repo=git_repo,
        explicit_git_repo=explicit_git_repo,
        obs=obs,
        commit_key=commit_key,
        label=f"--pq-gate-report {gp}",
    )

    obs_dmgs = obs.get("rig_dmg_sha256")
    if not isinstance(obs_dmgs, dict):
        die(f"--pq-gate-report {gp}: missing observations.rig_dmg_sha256")
    got_dmg_sha = str(obs_dmgs.get(spec["gate_dmg_key"], "")).strip().lower()
    if got_dmg_sha != expected_dmg_sha256:
        die(
            f"--pq-gate-report {gp}: observations.rig_dmg_sha256.{spec['gate_dmg_key']} "
            f"{got_dmg_sha!r} != candidate DMG {expected_dmg_sha256!r}"
        )

    req_lanes = set(GATE_PROFILE_REQUIREMENTS[profile]["lanes"])
    req_steps = set(GATE_PROFILE_REQUIREMENTS[profile]["steps"])

    glanes = gdoc.get("lanes")
    if not (isinstance(glanes, list) and len(glanes) >= 1):
        die(f"--pq-gate-report {gp}: lanes must be a non-empty list")
    gate_lane_names: list[str] = []
    for idx, row in enumerate(glanes, start=1):
        if not isinstance(row, dict):
            die(f"--pq-gate-report {gp}: lanes[{idx}] must be an object")
        lname = str(row.get("lane") or "").strip()
        if not lname or lname in gate_lane_names:
            die(f"--pq-gate-report {gp}: lanes[{idx}] missing or duplicate 'lane' name {lname!r}")
        ec = row.get("exit_code")
        if row.get("result") != "PASS" or ec != 0 or isinstance(ec, bool):
            die(f"--pq-gate-report {gp}: lane {lname!r} did not pass (result={row.get('result')!r}, exit_code={ec!r})")
        gate_lane_names.append(lname)
    if not req_lanes.issubset(set(gate_lane_names)):
        missing = sorted(req_lanes - set(gate_lane_names))
        die(f"--pq-gate-report {gp}: missing required lane(s) for profile {profile!r}: {missing}")

    gsteps = gdoc.get("steps")
    if not (isinstance(gsteps, list) and len(gsteps) >= 1):
        die(f"--pq-gate-report {gp}: steps must be a non-empty list")
    step_names: list[str] = []
    for idx, row in enumerate(gsteps, start=1):
        if not isinstance(row, dict):
            die(f"--pq-gate-report {gp}: steps[{idx}] must be an object")
        sname = str(row.get("step") or "").strip()
        ec = row.get("exit_code")
        if not sname or sname in step_names:
            die(f"--pq-gate-report {gp}: steps[{idx}] missing or duplicate 'step' name {sname!r}")
        if ec != 0 or isinstance(ec, bool):
            die(f"--pq-gate-report {gp}: step {sname!r} failed (exit_code={ec!r})")
        step_names.append(sname)
    if not req_steps.issubset(set(step_names)):
        missing = sorted(req_steps - set(step_names))
        die(f"--pq-gate-report {gp}: missing required step(s) for profile {profile!r}: {missing}")

    delivery = gdoc.get("remote_delivery")
    if (
        not isinstance(delivery, dict)
        or delivery.get("result") != "PASS"
        or delivery.get("exit_code") != 0
        or isinstance(delivery.get("exit_code"), bool)
    ):
        die(f"--pq-gate-report {gp}: remote_delivery must have result='PASS' and exit_code=0")

    result = {
        "mode": "standard-rig",
        "profile": profile,
        "source_commit": id_commit,
        "gate_commit": commit_info["gate_commit"],
        "identity_record_sha256": id_sha,
        "gate_report_sha256": gate_sha,
        "checked_lanes": gate_lane_names,
        "checked_steps": step_names,
    }
    if commit_info["harness_pin_only_delta"]:
        result["gate_commit_diff_only"] = commit_info["gate_commit_diff_only"]
    return result


def verify_published_release_receipt(
    receipt_path_str: str,
    *,
    expected_product: str,
    expected_version: str,
    expected_build: int,
    expected_dmg_name: str,
    expected_dmg_sha256: str,
    expected_dmg_bytes: int,
) -> dict[str, Any]:
    """Verify a prior published release receipt for --activate-served or --renew."""
    spec = MAC_PRODUCT_SPEC[expected_product]
    path = pathlib.Path(receipt_path_str)
    if not path.is_file() or path.is_symlink():
        die(f"--published-receipt missing or not a regular file: {path}")
    raw = path.read_bytes()
    try:
        doc = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        die(f"--published-receipt {path}: invalid JSON: {exc}")
    if (
        not isinstance(doc, dict)
        or doc.get("surface") != spec["surface"]
        or str(doc.get("version", "")).strip() != expected_version
        or parse_positive_build(doc.get("build"), f"{path} build") != expected_build
    ):
        die(f"--published-receipt {path}: does not match {expected_product} {expected_version}-r{expected_build}")
    artifacts = doc.get("artifacts")
    art = artifacts.get(expected_dmg_name) if isinstance(artifacts, dict) else None
    if not isinstance(art, dict):
        die(f"--published-receipt {path}: missing artifacts[{expected_dmg_name!r}]")
    if str(art.get("sha256", "")).strip().lower() != expected_dmg_sha256 or art.get("bytes") != expected_dmg_bytes:
        die(f"--published-receipt {path}: artifact digest/bytes differ from served DMG")
    return {"path": str(path), "sha256": sha256_bytes(raw)}


def _run_pq_publish(
    args: argparse.Namespace,
    *,
    fixture_mode: bool,
    s3_endpoint: Optional[str],
    public_base_url: str,
    now_flag: Optional[int],
    sparkle_pub_b64: str,
) -> None:
    if args.staging:
        die("ML-DSA-65 authorization is release-only and cannot be used with --staging")
    if args.renew and args.activate_served:
        die("--renew and --activate-served are mutually exclusive")
    if not args.pq_offer or not args.pq_trust_bundle or not args.pq_signer:
        die("PQ publish requires --pq-offer, --pq-trust-bundle, and --pq-signer")

    pointer_only = bool(args.renew or args.activate_served)
    if pointer_only:
        if not args.published_receipt:
            die(
                "--activate-served and --renew require --published-receipt "
                "(prior publication receipt matching the unchanged already-served DMG)"
            )
    else:
        missing_flags = [
            flag
            for flag, val in (
                ("--pq-identity-record", args.pq_identity_record),
                ("--pq-gate-report", args.pq_gate_report),
            )
            if not val
        ]
        if missing_flags:
            die(
                f"new ML-DSA-65 candidate publish requires {', '.join(missing_flags)} "
                "(pre-sign identity record and passing rig gate report; --pq-private-gate-receipt "
                "is optional for on-demand private-origin runs); "
                "use --activate-served or --renew only for unchanged already-served releases"
            )
    config = APP_CONFIG[args.app]
    product = APP_TO_PRODUCT[args.app]
    spec = MAC_PRODUCT_SPEC[product]
    parse_semver3(args.version, "version")

    if pointer_only:
        if not (args.build or "").strip():
            die("--build is required with --renew and --activate-served")
        bundle_version = parse_positive_build(args.build, "--build")
        if args.app == "journal":
            identity = build_identity("journal", short_version=args.version, bundle_version=bundle_version, staging=False)
        else:
            identity = build_identity("sol", short_version=args.version, staging=False)
    else:
        if args.app == "journal":
            if not (args.build or "").strip():
                die("--build is required for journal publishes")
            bundle_version = read_info_plist(args.version, config["plist_path"], args.build)
            bundle_version = parse_positive_build(bundle_version, "CFBundleVersion")
            identity = build_identity("journal", short_version=args.version, bundle_version=bundle_version, staging=False)
        else:
            bundle_version = read_info_plist(args.version, config["plist_path"], args.build)
            bundle_version = parse_positive_build(bundle_version, "CFBundleVersion")
            identity = build_identity("sol", short_version=args.version, staging=False)

    coordinate = f"{args.version}-r{bundle_version}"
    enclosure_url = f"{public_base_url.rstrip('/')}/{identity.dmg_key}"
    appcast_url = f"{public_base_url.rstrip('/')}/{identity.appcast_key}"
    checkout_dir = _resolve_checkout_dir(args)
    root_pub_path, _, root_kid = load_root_pin(
        args.pq_root_pub,
        fixture_mode=fixture_mode,
        fallback_checkout=checkout_dir,
    )
    signer_path, signer_sha256 = validate_signer_binary(
        args.pq_signer,
        args.pq_signer_sha256,
        fixture_mode=fixture_mode,
    )

    expected_dmg_sha: Optional[str] = None
    if args.expected_dmg_sha256:
        expected_dmg_sha = args.expected_dmg_sha256.strip().lower()
        if not SHA256_RE.fullmatch(expected_dmg_sha):
            die(f"--expected-dmg-sha256 must be 64 lowercase hex characters, got {args.expected_dmg_sha256!r}")

    allow_revoked = set(args.allow_revoked_peer or [])
    if LINUX_PRODUCT in allow_revoked:
        die(f"--allow-revoked-peer cannot exempt {LINUX_PRODUCT}")
    unknown_peers = allow_revoked - set(PEER_PRODUCTS)
    if unknown_peers:
        die(f"--allow-revoked-peer contains unknown product(s): {sorted(unknown_peers)}")

    cand_offer_path = pathlib.Path(args.pq_offer)
    cand_bundle_path = pathlib.Path(args.pq_trust_bundle)
    if not cand_offer_path.is_file() or cand_offer_path.is_symlink():
        die(f"--pq-offer missing or not a regular file: {cand_offer_path}")
    if not cand_bundle_path.is_file() or cand_bundle_path.is_symlink():
        die(f"--pq-trust-bundle missing or not a regular file: {cand_bundle_path}")
    cand_offer_bytes = cand_offer_path.read_bytes()
    cand_bundle_bytes = cand_bundle_path.read_bytes()
    cand_trust_info = inspect_trust_bundle_cbor(cand_bundle_bytes, label=str(cand_bundle_path))

    now_unix = now_flag if now_flag is not None else int(time.time())

    # Preflight S3 (never calls preflight_wrangler in PQ mode — all writes are S3 SigV4 CAS!).
    preflight_r2(fixture_mode=fixture_mode, s3_endpoint=s3_endpoint)
    client = create_r2_client(fixture_mode=fixture_mode, s3_endpoint=s3_endpoint)

    with tempfile.TemporaryDirectory(prefix="publish-pq-") as td:
        tmp_dir = pathlib.Path(td)

        # Optional policy/transition bundle reproducibility check.
        if args.pq_policy or args.pq_transition:
            if not args.pq_policy:
                die("--pq-transition requires --pq-policy")
            pol_p = pathlib.Path(args.pq_policy)
            tr_ps = [pathlib.Path(x) for x in args.pq_transition]
            verify_bundle_reproducibility(
                signer_path,
                root_pub_path=root_pub_path,
                policy_path=pol_p,
                transition_paths=tr_ps,
                expected_bundle_bytes=cand_bundle_bytes,
                tmp_dir=tmp_dir,
            )

        # Verify candidate trust bundle cryptographically.
        verify_with_signer(
            signer_path,
            root_pub_path=root_pub_path,
            bundle_path=cand_bundle_path,
            now_unix=now_flag,
            label="verify candidate trust.cbor",
        )

        # Obtain DMG, length, sha256, and Ed25519 signature.
        dmg_path = os.path.abspath(args.dmg if args.dmg else identity.dmg_name)
        existing_appcast_obj = s3_get_object(client, identity.appcast_key, max_bytes=16 * 1024 * 1024)
        notes = ""
        if pointer_only:
            if existing_appcast_obj is None:
                die(f"{identity.appcast_key}: live appcast.xml not found (required for --renew / --activate-served)")
            live_top = parse_top_default_appcast_item(
                existing_appcast_obj[0],
                expected_origin=public_base_url,
                source=identity.appcast_key,
            )
            if live_top["coordinate"] != coordinate or live_top["path"] != identity.dmg_key:
                die(
                    f"{identity.appcast_key}: top item is {live_top['coordinate']} ({live_top['path']}), "
                    f"expected {coordinate} ({identity.dmg_key})"
                )
            signature = live_top["ed_signature"]
            length = live_top["length"]
            if not os.path.isfile(dmg_path):
                # Download served DMG from S3 into tmp_dir for full local Ed25519 + SHA-256 verification.
                dl_path = tmp_dir / identity.dmg_name
                try:
                    resp = client.get_object(Bucket=R2_BUCKET, Key=identity.dmg_key)
                except Exception as exc:
                    die(f"failed fetching served DMG {identity.dmg_key}: {exc}")
                body = resp["Body"]
                total = 0
                try:
                    with dl_path.open("wb") as out_fh:
                        while True:
                            chunk = body.read(1024 * 1024)
                            if not chunk:
                                break
                            total += len(chunk)
                            if total > length:
                                die(f"{identity.dmg_key}: served bytes exceed appcast length {length}")
                            out_fh.write(chunk)
                finally:
                    close = getattr(body, "close", None)
                    if callable(close):
                        close()
                if total != length:
                    die(f"{identity.dmg_key}: served length {total} != appcast length {length}")
                dmg_path = str(dl_path)
            else:
                if os.path.getsize(dmg_path) != length:
                    die(f"{dmg_path}: size {os.path.getsize(dmg_path)} != live appcast length {length}")
            dmg_sha256 = hash_file_sha256(dmg_path)
            if expected_dmg_sha is not None and dmg_sha256 != expected_dmg_sha:
                die(f"{dmg_path}: sha256 {dmg_sha256} != --expected-dmg-sha256 {expected_dmg_sha}")
            verify_dmg_ed25519(dmg_path, signature, sparkle_pub_b64)
            # Always prove the served R2 DMG bytes match our verified local bytes.
            prove_existing_journal_dmg(
                client,
                r2_key=identity.dmg_key,
                expected_length=length,
                expected_sha256=dmg_sha256,
            )
            private_gate_info: Optional[dict[str, Any]] = None
            published_receipt_info: Optional[dict[str, Any]] = verify_published_release_receipt(
                args.published_receipt,
                expected_product=product,
                expected_version=args.version,
                expected_build=bundle_version,
                expected_dmg_name=identity.dmg_name,
                expected_dmg_sha256=dmg_sha256,
                expected_dmg_bytes=length,
            )
        else:
            published_receipt_info = None
            key_path = os.environ.get("SOLSTONE_SPARKLE_KEY_PATH", DEFAULT_KEY_PATH)
            key = load_private_key(key_path)
            signature, length = sign_dmg(key, dmg_path)
            dmg_sha256 = hash_file_sha256(dmg_path)
            if expected_dmg_sha is not None and dmg_sha256 != expected_dmg_sha:
                die(f"{dmg_path}: sha256 {dmg_sha256} != --expected-dmg-sha256 {expected_dmg_sha}")
            if args.pq_git_repo is not None:
                pq_git_repo = pathlib.Path(args.pq_git_repo) if args.pq_git_repo.strip() else None
                pq_git_repo_explicit = True
            elif args.app == "sol" and args.source_checkout:
                pq_git_repo = pathlib.Path(args.source_checkout)
                pq_git_repo_explicit = False
            else:
                pq_git_repo = pathlib.Path.cwd()
                pq_git_repo_explicit = False
            if args.pq_private_gate_receipt is not None:
                private_gate_info = verify_private_gate_receipt(
                    args.pq_private_gate_receipt,
                    expected_product=product,
                    expected_coordinate=coordinate,
                    expected_dmg_sha256=dmg_sha256,
                    expected_dmg_bytes=length,
                    expected_offer_sha256=sha256_bytes(cand_offer_bytes),
                    identity_record_path=args.pq_identity_record,
                    gate_report_path=args.pq_gate_report,
                    git_repo=pq_git_repo,
                    explicit_git_repo=pq_git_repo_explicit,
                )
            else:
                private_gate_info = verify_standard_gate_inputs(
                    expected_product=product,
                    expected_coordinate=coordinate,
                    expected_dmg_sha256=dmg_sha256,
                    expected_dmg_bytes=length,
                    identity_record_path=args.pq_identity_record,
                    gate_report_path=args.pq_gate_report,
                    git_repo=pq_git_repo,
                    explicit_git_repo=pq_git_repo_explicit,
                )
            verify_dmg_ed25519(dmg_path, signature, sparkle_pub_b64)
            notes = extract_release_notes(identity.changelog_key, config["changelog_path"])

        # Step 1: Live trust.cbor & peer retention check (no --allow-trust-genesis!).
        live_trust_obj = s3_get_object(client, TRUST_KEY, max_bytes=MAX_BUNDLE_BYTES)
        if live_trust_obj is None:
            die(f"{TRUST_KEY}: live trust bundle not found (HTTP 404); genesis is forbidden in Mac publisher")
        live_trust_bytes, live_trust_etag = live_trust_obj
        live_trust_info = inspect_trust_bundle_cbor(live_trust_bytes, label=f"live {TRUST_KEY}")
        live_trust_file = tmp_dir / "live-trust.cbor"
        live_trust_file.write_bytes(live_trust_bytes)
        verify_with_signer(
            signer_path,
            root_pub_path=root_pub_path,
            bundle_path=live_trust_file,
            now_unix=now_flag,
            label="verify live trust.cbor",
        )

        # Live Linux offer MUST exist (HTTP 200) and verify under both live and candidate trust.cbor.
        linux_obj = s3_get_object(client, LINUX_OFFER_KEY, max_bytes=MAX_OFFER_BYTES)
        if linux_obj is None:
            die(f"{LINUX_OFFER_KEY}: live Linux offer missing (HTTP 404); refusing shared trust.cbor operation")
        linux_file = tmp_dir / "live-linux-offer.cose"
        linux_file.write_bytes(linux_obj[0])
        verify_with_signer(
            signer_path,
            root_pub_path=root_pub_path,
            bundle_path=live_trust_file,
            offer_path=linux_file,
            product=LINUX_PRODUCT,
            now_unix=now_flag,
            label="verify live Linux offer under live trust.cbor",
        )

        live_rank = (live_trust_info["root_generation"], live_trust_info["generation"])
        cand_rank = (cand_trust_info["root_generation"], cand_trust_info["generation"])

        peers_checked: dict[str, str] = {}
        if live_trust_bytes == cand_bundle_bytes:
            trust_plan = "noop"
            active_trust_file = live_trust_file
            active_trust_info = live_trust_info
            active_trust_bytes = live_trust_bytes
            if allow_revoked:
                die(f"--allow-revoked-peer unused because live {TRUST_KEY} already matches candidate")
        elif live_rank > cand_rank:
            if live_trust_info["root_generation"] < cand_trust_info["root_generation"]:
                die("live trust.cbor root_generation regressed relative to candidate")
            trust_plan = "preserved-newer-live"
            active_trust_file = live_trust_file
            active_trust_info = live_trust_info
            active_trust_bytes = live_trust_bytes
            if allow_revoked:
                die(f"--allow-revoked-peer unused when preserving newer live {TRUST_KEY}")
        elif live_rank == cand_rank:
            die(
                f"{TRUST_KEY}: conflicting trust bundles at rank {cand_rank}: "
                f"live={live_trust_info['sha256']} candidate={cand_trust_info['sha256']}"
            )
        else:
            if cand_trust_info["root_generation"] < live_trust_info["root_generation"]:
                die(
                    f"{TRUST_KEY}: candidate root_generation {cand_trust_info['root_generation']} "
                    f"< live {live_trust_info['root_generation']}"
                )
            if cand_trust_info["generation"] <= live_trust_info["generation"]:
                die(
                    f"{TRUST_KEY}: candidate policy generation {cand_trust_info['generation']} "
                    f"must strictly exceed live {live_trust_info['generation']}"
                )
            verify_with_signer(
                signer_path,
                root_pub_path=root_pub_path,
                bundle_path=cand_bundle_path,
                offer_path=linux_file,
                product=LINUX_PRODUCT,
                now_unix=now_flag,
                label="verify live Linux offer under candidate trust.cbor",
            )
            used_allow_revoked: set[str] = set()
            for peer in PEER_PRODUCTS:
                if peer == product:
                    continue
                peer_key = f"{PQ_PREFIX}{peer}/{LANE_RELEASE}/offer.cose"
                peer_obj = s3_get_object(client, peer_key, max_bytes=MAX_OFFER_BYTES)
                if peer_obj is None:
                    peers_checked[peer] = "absent-404"
                    continue
                peer_bytes, _ = peer_obj
                peer_file = tmp_dir / f"peer-{peer}.cose"
                peer_file.write_bytes(peer_bytes)
                peer_kid = extract_offer_kid_hex(peer_bytes, label=peer_key)
                if peer in allow_revoked:
                    if peer_kid not in cand_trust_info["revoked_kids"]:
                        die(
                            f"--allow-revoked-peer {peer}: signing kid {peer_kid} is NOT in "
                            "candidate policy.revoked (cannot bypass non-revocation failure)"
                        )
                    used_allow_revoked.add(peer)
                    peers_checked[peer] = f"allowed-revoked:{peer_kid[:12]}"
                    continue
                verify_with_signer(
                    signer_path,
                    root_pub_path=root_pub_path,
                    bundle_path=live_trust_file,
                    offer_path=peer_file,
                    product=peer,
                    now_unix=now_flag,
                    label=f"verify live peer {peer} under live trust.cbor",
                )
                verify_with_signer(
                    signer_path,
                    root_pub_path=root_pub_path,
                    bundle_path=cand_bundle_path,
                    offer_path=peer_file,
                    product=peer,
                    now_unix=now_flag,
                    label=f"verify live peer {peer} under candidate trust.cbor",
                )
                peers_checked[peer] = "verified-both"
            unused = allow_revoked - used_allow_revoked
            if unused:
                die(f"--allow-revoked-peer specified for peer(s) without a live offer: {sorted(unused)}")
            trust_plan = "promote"
            active_trust_file = cand_bundle_path
            active_trust_info = cand_trust_info
            active_trust_bytes = cand_bundle_bytes

        # Strict CBOR + signer verification of candidate offer against active trust bundle & staged DMG bytes.
        offer_info = inspect_mac_offer_cbor(
            cand_offer_bytes,
            trust_info=active_trust_info,
            expected_product=product,
            expected_version=args.version,
            expected_build=bundle_version,
            expected_path=identity.dmg_key,
            expected_length=length,
            expected_sha256=dmg_sha256,
            now_unix=now_unix,
            label=str(cand_offer_path),
        )
        stage_root = tmp_dir / "staged"
        stage_file_for_signer(stage_root, identity.dmg_key, dmg_path)
        for req_arch in spec["required_grant_arches"]:
            verify_with_signer(
                signer_path,
                root_pub_path=root_pub_path,
                bundle_path=active_trust_file,
                offer_path=cand_offer_path,
                product=product,
                staged_dir=stage_root,
                host_arch=req_arch,
                now_unix=now_flag,
                label=f"verify candidate {product} offer ({req_arch})",
            )

        # Desktop prerequisite: live solstone-journal-macos offer must exist, verify freshly,
        # and match live journal-macos/appcast.xml top item before promoting desktop!
        companion_info: Optional[dict[str, Any]] = None
        if product == "solstone-macos":
            jnl_offer_key = f"{PQ_PREFIX}solstone-journal-macos/{LANE_RELEASE}/offer.cose"
            jnl_offer_obj = s3_get_object(client, jnl_offer_key, max_bytes=MAX_OFFER_BYTES)
            if jnl_offer_obj is None:
                die(
                    f"{jnl_offer_key}: missing (HTTP 404); activate solstone-journal-macos "
                    "before publishing solstone-macos with ML-DSA-65"
                )
            jnl_offer_bytes, _ = jnl_offer_obj
            jnl_offer_file = tmp_dir / "live-journal-offer.cose"
            jnl_offer_file.write_bytes(jnl_offer_bytes)
            jnl_appcast_key = f"{APP_CONFIG['journal']['prod_prefix']}/appcast.xml"
            jnl_appcast_obj = s3_get_object(client, jnl_appcast_key, max_bytes=16 * 1024 * 1024)
            if jnl_appcast_obj is None:
                die(f"{jnl_appcast_key}: missing (HTTP 404); cannot verify desktop companion feed")
            jnl_top = parse_top_default_appcast_item(
                jnl_appcast_obj[0],
                expected_origin=public_base_url,
                source=jnl_appcast_key,
            )
            jnl_info = inspect_mac_offer_cbor(
                jnl_offer_bytes,
                trust_info=active_trust_info,
                expected_product="solstone-journal-macos",
                expected_version=jnl_top["short_version"],
                expected_build=jnl_top["build"],
                expected_path=jnl_top["path"],
                expected_length=jnl_top["length"],
                now_unix=now_unix,
                label=jnl_offer_key,
            )
            verify_with_signer(
                signer_path,
                root_pub_path=root_pub_path,
                bundle_path=active_trust_file,
                offer_path=jnl_offer_file,
                product="solstone-journal-macos",
                host_arch="aarch64",
                now_unix=now_flag,
                label="verify live solstone-journal-macos companion offer",
            )
            # Also verify the served companion DMG exists, matches target SHA-256/length,
            # and validates under the live journal appcast's sparkle:edSignature.
            jnl_dmg_tmp = tmp_dir / "live-companion-journal.dmg"
            jnl_dmg_obj = s3_get_object(client, jnl_top["path"], max_bytes=jnl_top["length"])
            if jnl_dmg_obj is None:
                die(f"{jnl_top['path']}: served companion DMG missing (HTTP 404)")
            jnl_dmg_bytes = jnl_dmg_obj[0]
            if len(jnl_dmg_bytes) != jnl_top["length"] or sha256_bytes(jnl_dmg_bytes) != jnl_info["target_sha256"]:
                die(f"{jnl_top['path']}: served companion DMG bytes do not match live journal offer digest/length")
            jnl_dmg_tmp.write_bytes(jnl_dmg_bytes)
            verify_dmg_ed25519(str(jnl_dmg_tmp), jnl_top["ed_signature"], sparkle_pub_b64)
            jnl_dmg_tmp.unlink()
            companion_info = {
                "product": "solstone-journal-macos",
                "coordinate": jnl_info["coordinate"],
                "offer_sha256": jnl_info["sha256"],
                "target_path": jnl_info["target_path"],
                "target_length": jnl_info["target_length"],
                "target_sha256": jnl_info["target_sha256"],
                "expires": jnl_info["expires"],
            }

        # Check current product offer pointer & run promote-check.
        offer_pointer_key = f"{PQ_PREFIX}{product}/{LANE_RELEASE}/offer.cose"
        offer_imm_key = f"{PQ_PREFIX}{product}/{LANE_RELEASE}/offers/{offer_info['sha256']}.cose"
        cur_offer_obj = s3_get_object(client, offer_pointer_key, max_bytes=MAX_OFFER_BYTES)
        if args.renew and cur_offer_obj is None:
            die(f"{offer_pointer_key}: --renew requires an existing live offer (use --activate-served for first activation)")
        cur_offer_bytes: Optional[bytes] = None
        cur_offer_etag: Optional[str] = None
        cur_offer_file: Optional[pathlib.Path] = None
        if cur_offer_obj is not None:
            cur_offer_bytes, cur_offer_etag = cur_offer_obj
            cur_offer_file = tmp_dir / "current-offer.cose"
            cur_offer_file.write_bytes(cur_offer_bytes)
        promote_res = run_promote_check(
            signer_path,
            root_pub_path=root_pub_path,
            bundle_path=active_trust_file,
            product=product,
            candidate_path=cand_offer_path,
            current_path=cur_offer_file,
            now_unix=now_flag,
        )
        p_action = promote_res.get("result")
        if p_action == "noop":
            if cur_offer_bytes != cand_offer_bytes:
                die(f"promote-check returned noop for {offer_pointer_key} but remote bytes differ")
            offer_plan = "noop"
        elif p_action == "promote":
            exp_prev = promote_res.get("expected_previous")
            actual_prev = None if cur_offer_bytes is None else sha256_bytes(cur_offer_bytes)
            if exp_prev != actual_prev:
                die(f"promote-check expected_previous {exp_prev!r} != fetched live sha256 {actual_prev!r}")
            offer_plan = "promote"
        else:
            die(f"promote-check returned unexpected action: {promote_res!r}")

        # Prepare appcast XML (read-only validation before any writes!).
        appcast_bytes_to_put: Optional[bytes] = None
        appcast_etag: Optional[str] = None
        appcast_plan = "skipped"
        if not pointer_only:
            if existing_appcast_obj is None:
                if not args.first_publish:
                    die(
                        f"{appcast_url}: appcast not found (HTTP 404); "
                        "pass --first-publish only when intentionally creating a new feed"
                    )
                tree = seed_appcast(config, identity.feed_prefix, base_url=public_base_url)
            else:
                appcast_etag = existing_appcast_obj[1]
                try:
                    tree = ET.ElementTree(ET.fromstring(existing_appcast_obj[0]))
                except ET.ParseError as exc:
                    die(f"{identity.appcast_key}: invalid existing XML: {exc}")
            update_channel_identity(tree, config)
            item = build_item(
                config,
                args.version,
                bundle_version,
                signature,
                length,
                enclosure_url,
                notes,
                item_title=identity.appcast_item_title,
            )
            inserted = merge_item(
                tree,
                item,
                bundle_version,
                allow_idempotent_top=True,
                idempotent_spec={
                    "version": args.version,
                    "bundle_version": bundle_version,
                    "signature": signature,
                    "length": length,
                    "enclosure_url": enclosure_url,
                },
            )
            if inserted:
                appcast_bytes_to_put = serialize_appcast(tree)
                appcast_plan = "promote"
            else:
                appcast_plan = "noop"

            # On dry-run, also verify existing remote DMG bytes if already present.
            if args.dry_run:
                try:
                    head = client.head_object(Bucket=R2_BUCKET, Key=identity.dmg_key)
                except Exception as exc:
                    if not is_not_found_error(exc):
                        die(f"R2 head_object failed for {identity.dmg_key}: {exc}")
                else:
                    prove_existing_journal_dmg(
                        client,
                        r2_key=identity.dmg_key,
                        expected_length=length,
                        expected_sha256=dmg_sha256,
                        head=head,
                    )

        if args.dry_run:
            receipt = {
                "schema": "solstone-macos-pq-publish-receipt/1",
                "dry_run": True,
                "mode": "renew" if args.renew else ("activate-served" if args.activate_served else "publish"),
                "fixture_mode": fixture_mode,
                "product": product,
                "lane": LANE_RELEASE,
                "coordinate": coordinate,
                "root_kid": root_kid,
                "signer_sha256": signer_sha256,
                "dmg": {"key": identity.dmg_key, "length": length, "sha256": dmg_sha256, "action": "dry-run"},
                "trust": {
                    "key": TRUST_KEY,
                    "sha256": active_trust_info["sha256"],
                    "root_generation": active_trust_info["root_generation"],
                    "generation": active_trust_info["generation"],
                    "action": trust_plan,
                    "peers_checked": peers_checked,
                },
                "offer": {
                    "key": offer_pointer_key,
                    "immutable_key": offer_imm_key,
                    "sha256": offer_info["sha256"],
                    "sequence": offer_info["sequence"],
                    "kid": offer_info["kid"],
                    "expires": offer_info["expires"],
                    "action": offer_plan,
                },
                "appcast": {"key": identity.appcast_key, "action": appcast_plan},
                "companion": companion_info,
                "private_gate": private_gate_info,
            }
            _write_receipt(args.receipt_out, receipt)
            print(json.dumps(receipt, sort_keys=True))
            return

        # Step 2: Immutable DMG create-only (skipped on --renew / --activate-served) + readback.
        dmg_action = "skipped"
        if not pointer_only:
            dmg_action = s3_put_immutable_file(
                client,
                local_path=dmg_path,
                identity=identity,
                content_type=CT_DMG,
                length=length,
                sha256=dmg_sha256,
            )
            verify_public_readback(public_base_url, identity.dmg_key, dmg_sha256, length)

        # Step 3: Immutable PQ objects (policies/, transitions/, offers/) + readback.
        policy_key = f"{PQ_PREFIX}policies/{active_trust_info['policy_sha256']}.cose"
        policy_action = s3_put_immutable_bytes(
            client,
            r2_key=policy_key,
            data=active_trust_info["policy_bytes"],
            content_type=CT_COSE,
            expected_sha256=active_trust_info["policy_sha256"],
        )
        verify_public_readback(
            public_base_url,
            policy_key,
            active_trust_info["policy_sha256"],
            len(active_trust_info["policy_bytes"]),
        )
        transition_results: list[dict[str, str]] = []
        for t_bytes, t_sha in zip(active_trust_info["transitions_bytes"], active_trust_info["transitions_sha256"]):
            t_key = f"{PQ_PREFIX}transitions/{t_sha}.cbor"
            t_act = s3_put_immutable_bytes(
                client,
                r2_key=t_key,
                data=t_bytes,
                content_type=CT_CBOR,
                expected_sha256=t_sha,
            )
            verify_public_readback(public_base_url, t_key, t_sha, len(t_bytes))
            transition_results.append({"key": t_key, "sha256": t_sha, "action": t_act})

        offer_imm_action = s3_put_immutable_bytes(
            client,
            r2_key=offer_imm_key,
            data=cand_offer_bytes,
            content_type=CT_COSE,
            expected_sha256=offer_info["sha256"],
        )
        verify_public_readback(public_base_url, offer_imm_key, offer_info["sha256"], len(cand_offer_bytes))

        # Step 4: Shared trust.cbor CAS + readback.
        trust_action = trust_plan
        if trust_plan == "promote":
            s3_put_cas(
                client,
                r2_key=TRUST_KEY,
                data=active_trust_bytes,
                content_type=CT_CBOR,
                expected_etag=live_trust_etag,
                cache_control=NO_STORE_CACHE,
            )
            verify_public_readback(
                public_base_url,
                TRUST_KEY,
                active_trust_info["sha256"],
                len(active_trust_bytes),
            )
            trust_action = "promoted"

        # Step 6: Per-product offer.cose CAS + readback (Step 5 companion verified above before writes).
        offer_action = offer_plan
        if offer_plan == "promote":
            s3_put_cas(
                client,
                r2_key=offer_pointer_key,
                data=cand_offer_bytes,
                content_type=CT_COSE,
                expected_etag=cur_offer_etag,
                cache_control=NO_STORE_CACHE,
            )
            verify_public_readback(
                public_base_url,
                offer_pointer_key,
                offer_info["sha256"],
                len(cand_offer_bytes),
            )
            offer_action = "promoted"

        # Step 7: appcast.xml CAS + readback (skipped on --renew / --activate-served!).
        appcast_action = appcast_plan
        appcast_sha256: Optional[str] = None
        if appcast_plan == "promote":
            assert appcast_bytes_to_put is not None
            appcast_sha256 = sha256_bytes(appcast_bytes_to_put)
            s3_put_cas(
                client,
                r2_key=identity.appcast_key,
                data=appcast_bytes_to_put,
                content_type=CT_XML,
                expected_etag=appcast_etag,
                cache_control=NO_STORE_CACHE,
            )
            verify_public_readback(
                public_base_url,
                identity.appcast_key,
                appcast_sha256,
                len(appcast_bytes_to_put),
            )
            appcast_action = "promoted"
        elif existing_appcast_obj is not None:
            appcast_sha256 = sha256_bytes(existing_appcast_obj[0])

        receipt = {
            "schema": "solstone-macos-pq-publish-receipt/1",
            "dry_run": False,
            "mode": "renew" if args.renew else ("activate-served" if args.activate_served else "publish"),
            "fixture_mode": fixture_mode,
            "product": product,
            "lane": LANE_RELEASE,
            "coordinate": coordinate,
            "root_kid": root_kid,
            "signer_sha256": signer_sha256,
            "dmg": {"key": identity.dmg_key, "length": length, "sha256": dmg_sha256, "action": dmg_action},
            "policy": {"key": policy_key, "sha256": active_trust_info["policy_sha256"], "action": policy_action},
            "transitions": transition_results,
            "trust": {
                "key": TRUST_KEY,
                "sha256": active_trust_info["sha256"],
                "root_generation": active_trust_info["root_generation"],
                "generation": active_trust_info["generation"],
                "action": trust_action,
                "peers_checked": peers_checked,
            },
            "offer": {
                "key": offer_pointer_key,
                "immutable_key": offer_imm_key,
                "immutable_action": offer_imm_action,
                "sha256": offer_info["sha256"],
                "sequence": offer_info["sequence"],
                "kid": offer_info["kid"],
                "expires": offer_info["expires"],
                "action": offer_action,
            },
            "appcast": {
                "key": identity.appcast_key,
                "url": appcast_url,
                "sha256": appcast_sha256,
                "action": appcast_action,
            },
            "companion": companion_info,
            "private_gate": private_gate_info,
            "published_receipt": published_receipt_info,
            "signature": signature,
        }
        _write_receipt(args.receipt_out, receipt)
        print(f"published {args.version} ({coordinate})")
        print(f"appcast: {appcast_url} ({appcast_action})")
        print(f"enclosure: {enclosure_url} ({dmg_action})")
        print(f"offer: {public_base_url.rstrip('/')}/{offer_pointer_key} ({offer_action})")
        print(f"trust: {public_base_url.rstrip('/')}/{TRUST_KEY} ({trust_action})")
        print(f"length: {length}")
        print(f"signature: {signature}")


STAGING_REFUSED_FLAGS = (
    ("renew", "--renew"),
    ("activate_served", "--activate-served"),
    ("first_publish", "--first-publish"),
    ("pq_private_gate_receipt", "--pq-private-gate-receipt"),
    ("pq_identity_record", "--pq-identity-record"),
    ("pq_gate_report", "--pq-gate-report"),
    ("published_receipt", "--published-receipt"),
    ("allow_revoked_peer", "--allow-revoked-peer"),
    ("pq_policy", "--pq-policy"),
    ("pq_transition", "--pq-transition"),
    ("pq_signer", "--pq-signer"),
    ("pq_signer_sha256", "--pq-signer-sha256"),
    ("pq_root_pub", "--pq-root-pub"),
    ("source_checkout", "--source-checkout"),
    ("support_checkout", "--support-checkout"),
    ("pq_git_repo", "--pq-git-repo"),
)


def _staging_put_bytes(client, bucket: str, key: str, data: bytes, content_type: str) -> None:
    try:
        client.put_object(Bucket=bucket, Key=key, Body=data, ContentType=content_type, CacheControl=NO_STORE_CACHE)
    except Exception as exc:
        die(f"staging put_object failed for {bucket}/{key}: {exc}")


def _staging_put_file(client, bucket: str, key: str, local_path: str, content_type: str) -> None:
    try:
        client.upload_file(
            local_path,
            bucket,
            key,
            ExtraArgs={"ContentType": content_type, "CacheControl": NO_STORE_CACHE},
        )
    except Exception as exc:
        die(f"staging upload failed for {bucket}/{key}: {exc}")


def _run_staging_publish(
    args: argparse.Namespace,
    *,
    fixture_mode: bool,
    s3_endpoint: Optional[str],
    public_base_url: str,
    now_flag: Optional[int],
) -> None:
    """Publish a candidate to the staging site exactly as it would go live.

    The staging site has the live key layout on its own origin, so an installed
    app pointed at a staging feed reads this candidate's own trust bundle and
    offer. Every object is overwritable and uncached: a discarded candidate is
    simply replaced by the next one. The appcast is written last, so a
    half-staged candidate is never offered.
    """
    for attr, flag in STAGING_REFUSED_FLAGS:
        val = getattr(args, attr)
        if val or val == "":
            die(
                f"{flag} cannot be used with --staging: staging is pre-gate; "
                "renew, activate and gate inputs belong to the live publish"
            )
    if not args.pq_offer or not args.pq_trust_bundle:
        die(
            "--staging requires --pq-offer and --pq-trust-bundle: an installed app reads the "
            "candidate's offer from the staging site, so a staged item without one cannot update"
        )
    base_url = public_base_url if fixture_mode else STAGING_BASE_URL
    bucket = STAGING_R2_BUCKET

    config = APP_CONFIG[args.app]
    product = APP_TO_PRODUCT[args.app]
    if args.app == "journal":
        if not (args.build or "").strip():
            die("--build is required for journal publishes")
        bundle_version = read_info_plist(args.version, config["plist_path"], args.build)
        identity = build_identity(args.app, short_version=args.version, bundle_version=bundle_version, staging=True)
    else:
        bundle_version = read_info_plist(args.version, config["plist_path"])
        identity = build_identity(args.app, short_version=args.version, staging=True)

    dmg_path = os.path.abspath(args.dmg if args.dmg else identity.dmg_name)
    key = load_private_key(os.environ.get("SOLSTONE_SPARKLE_KEY_PATH", DEFAULT_KEY_PATH))
    signature, length = sign_dmg(key, dmg_path)
    dmg_sha256 = hash_file_sha256(dmg_path)
    if args.expected_dmg_sha256:
        exp = args.expected_dmg_sha256.strip().lower()
        if not SHA256_RE.fullmatch(exp) or dmg_sha256 != exp:
            die(f"{dmg_path}: sha256 {dmg_sha256} != --expected-dmg-sha256 {args.expected_dmg_sha256}")

    trust_bytes = pathlib.Path(args.pq_trust_bundle).read_bytes()
    offer_bytes = pathlib.Path(args.pq_offer).read_bytes()
    trust_info = inspect_trust_bundle_cbor(trust_bytes, label=args.pq_trust_bundle)
    now_unix = now_flag if now_flag is not None else int(time.time())
    inspect_mac_offer_cbor(
        offer_bytes,
        trust_info=trust_info,
        expected_product=product,
        expected_version=args.version,
        expected_build=bundle_version,
        expected_path=identity.dmg_key,
        expected_length=length,
        expected_sha256=dmg_sha256,
        now_unix=now_unix,
        label=args.pq_offer,
    )

    notes = extract_release_notes(identity.changelog_key, config["changelog_path"])
    tree = seed_appcast(config, identity.feed_prefix, base_url=base_url)
    update_channel_identity(tree, config)
    item = build_item(
        config,
        args.version,
        bundle_version,
        signature,
        length,
        f"{base_url.rstrip('/')}/{identity.dmg_key}",
        notes,
        item_title=identity.appcast_item_title,
    )
    merge_item(tree, item, bundle_version)
    appcast_bytes = serialize_appcast(tree)
    offer_key = f"{PQ_PREFIX}{product}/{LANE_RELEASE}/offer.cose"
    if args.dry_run:
        print(f"dry-run staging ok: {args.version}")
        return

    client = create_r2_client(fixture_mode=fixture_mode, s3_endpoint=s3_endpoint)
    _staging_put_file(client, bucket, identity.dmg_key, dmg_path, CT_DMG)
    _staging_put_bytes(client, bucket, TRUST_KEY, trust_bytes, CT_CBOR)
    _staging_put_bytes(client, bucket, offer_key, offer_bytes, CT_COSE)
    _staging_put_bytes(client, bucket, identity.appcast_key, appcast_bytes, CT_XML)

    objects = {
        identity.dmg_key: (dmg_sha256, length),
        TRUST_KEY: (sha256_bytes(trust_bytes), len(trust_bytes)),
        offer_key: (sha256_bytes(offer_bytes), len(offer_bytes)),
        identity.appcast_key: (sha256_bytes(appcast_bytes), len(appcast_bytes)),
    }
    for r2_key, (digest, size) in objects.items():
        verify_public_readback(base_url, r2_key, digest, size)

    _write_receipt(
        args.receipt_out,
        {
            "schema": "solstone-macos-staged/1",
            "product": product,
            "version": args.version,
            "build": bundle_version,
            "base_url": base_url,
            "dmg_key": identity.dmg_key,
            "dmg_sha256": dmg_sha256,
            "dmg_length": length,
            "ed_signature": signature,
            "offer_key": offer_key,
            "offer_sha256": sha256_bytes(offer_bytes),
            "trust_sha256": sha256_bytes(trust_bytes),
            "appcast_key": identity.appcast_key,
            "appcast_sha256": sha256_bytes(appcast_bytes),
        },
    )
    print(f"staged {args.version}")
    print(f"appcast: {base_url.rstrip('/')}/{identity.appcast_key}")
    print(f"enclosure: {base_url.rstrip('/')}/{identity.dmg_key}")
    print(f"offer: {base_url.rstrip('/')}/{offer_key}")


def resolve_mode_and_endpoints(args: argparse.Namespace) -> tuple[bool, Optional[str], str, Optional[int], str]:
    has_override = bool(args.s3_endpoint or args.public_base_url or args.now is not None or args.sparkle_pub_key_b64)
    if args.fixture_mode:
        if not args.s3_endpoint or not args.public_base_url:
            die("--fixture-mode requires both --s3-endpoint and --public-base-url (loopback HTTP URLs)")
        if not LOOPBACK_URL_RE.fullmatch(args.s3_endpoint):
            die(f"--s3-endpoint must be a loopback http://127.0.0.1:<port> or http://[::1]:<port> URL, got {args.s3_endpoint!r}")
        if not LOOPBACK_URL_RE.fullmatch(args.public_base_url):
            die(
                f"--public-base-url must be a loopback http://127.0.0.1:<port> or http://[::1]:<port> URL, "
                f"got {args.public_base_url!r}"
            )
        pub_key = args.sparkle_pub_key_b64 or SPARKLE_PUBLIC_ED_KEY_B64
        decode_ed25519_b64(pub_key, 32, "--sparkle-pub-key-b64")
        return True, args.s3_endpoint.rstrip("/"), args.public_base_url.rstrip("/"), args.now, pub_key

    if has_override:
        die("--s3-endpoint, --public-base-url, --now, and --sparkle-pub-key-b64 are forbidden outside --fixture-mode")
    return False, None, BASE_URL, None, SPARKLE_PUBLIC_ED_KEY_B64


def main() -> None:
    parser = argparse.ArgumentParser(description="Publish a Sparkle 2 appcast release.")
    parser.add_argument("version", help='CFBundleShortVersionString, e.g. "1.1.0"')
    parser.add_argument("--app", choices=sorted(APP_CONFIG), required=True, help="App feed to publish")
    parser.add_argument("--build", help="CFBundleVersion; required for journal publishes, --renew, and --activate-served")
    parser.add_argument("--staging", action="store_true", help="Publish the candidate, its offer and trust bundle to the staging site")
    parser.add_argument("--first-publish", action="store_true", help="Seed a new appcast feed if none exists")
    parser.add_argument("--dmg", help="Explicit path to DMG file (defaults to ./<canonical-dmg-name>)")
    parser.add_argument("--source-checkout", help="Path to desktop source checkout for pre-bridge inspection")
    parser.add_argument("--support-checkout", help="Path to shared macOS support checkout (defaults to $MACOS_SUPPORT_ROOT)")
    parser.add_argument("--pq-offer", help="Signed ML-DSA-65 offer.cose path (release lane only)")
    parser.add_argument("--pq-trust-bundle", help="Signed trust.cbor bundle path")
    parser.add_argument("--pq-policy", help="Optional policy.cose path to verify bundle reproducibility")
    parser.add_argument("--pq-transition", action="append", default=[], help="Optional root transition CBOR (repeatable)")
    parser.add_argument("--pq-root-pub", help="Raw 1,952-byte ML-DSA-65 root public key (pinned in production mode)")
    parser.add_argument("--pq-signer", help="Path to solpbc-update-sign binary")
    parser.add_argument("--pq-signer-sha256", help="Expected SHA-256 of --pq-signer (required in production mode)")
    parser.add_argument(
        "--pq-private-gate-receipt",
        help="PASS private exact-binary gate receipt (required for new ML-DSA-65 candidate publishes)",
    )
    parser.add_argument(
        "--pq-identity-record",
        help="Optional pre-sign build identity record JSON verified against the private-gate receipt digest",
    )
    parser.add_argument(
        "--pq-gate-report",
        help="Optional underlying gate report JSON verified against the private-gate receipt digest",
    )
    parser.add_argument(
        "--pq-git-repo",
        help="Optional git checkout used to verify harness-pin-only gate commit descendants",
    )
    parser.add_argument(
        "--published-receipt",
        help="Optional prior published release receipt verified on --activate-served or --renew",
    )
    parser.add_argument("--expected-dmg-sha256", help="Expected SHA-256 of the DMG being published")
    parser.add_argument(
        "--allow-revoked-peer",
        action="append",
        default=[],
        help="Peer product whose live offer is signed by a leaf listed in candidate policy.revoked (repeatable)",
    )
    parser.add_argument("--renew", action="store_true", help="Quietly renew offer.cose without touching appcast.xml or DMG")
    parser.add_argument(
        "--activate-served",
        action="store_true",
        help="Publish initial offer.cose for an already-served release without touching appcast.xml or DMG",
    )
    parser.add_argument("--dry-run", action="store_true", help="Run all local and read-only origin checks with zero writes")
    parser.add_argument("--receipt-out", help="Optional path to write a JSON publication receipt")
    parser.add_argument("--fixture-mode", action="store_true", help="Enable isolated loopback S3 and test-authority mode")
    parser.add_argument("--s3-endpoint", help="Loopback S3 endpoint URL (requires --fixture-mode)")
    parser.add_argument("--public-base-url", help="Loopback public base URL (requires --fixture-mode)")
    parser.add_argument("--now", type=int, help="Override Unix timestamp in seconds (requires --fixture-mode)")
    parser.add_argument("--sparkle-pub-key-b64", help="Override Sparkle Ed25519 public key (requires --fixture-mode)")
    args = parser.parse_args()

    fixture_mode, s3_endpoint, public_base_url, now_flag, sparkle_pub_b64 = resolve_mode_and_endpoints(args)

    if args.staging:
        _run_staging_publish(
            args,
            fixture_mode=fixture_mode,
            s3_endpoint=s3_endpoint,
            public_base_url=public_base_url,
            now_flag=now_flag,
        )
        return

    pq_mode = any(
        (
            args.pq_offer,
            args.pq_trust_bundle,
            args.pq_policy,
            args.pq_transition,
            args.pq_signer,
            args.pq_signer_sha256,
            args.allow_revoked_peer,
            args.renew,
            args.activate_served,
        )
    )
    if pq_mode:
        _run_pq_publish(
            args,
            fixture_mode=fixture_mode,
            s3_endpoint=s3_endpoint,
            public_base_url=public_base_url,
            now_flag=now_flag,
            sparkle_pub_b64=sparkle_pub_b64,
        )
        return

    if args.pq_root_pub and not fixture_mode:
        load_root_pin(args.pq_root_pub, fixture_mode=False)

    config = APP_CONFIG[args.app]
    if args.app == "journal":
        if not (args.build or "").strip():
            die("--build is required for journal publishes")
        bundle_version = read_info_plist(args.version, config["plist_path"], args.build)
        identity = build_identity(
            args.app,
            short_version=args.version,
            bundle_version=bundle_version,
            staging=args.staging,
        )
    else:
        identity = build_identity(args.app, short_version=args.version, staging=args.staging)
        bundle_version = read_info_plist(args.version, config["plist_path"])

    checkout_dir: Optional[pathlib.Path] = None
    if not args.staging:
        checkout_dir = _resolve_checkout_dir(args)
        if checkout_dir is None:
            flag = "--source-checkout" if args.app == "sol" else "--support-checkout (or $MACOS_SUPPORT_ROOT)"
            die(f"first-bridge guard: {flag} is required for native-only production publishes")

    if not fixture_mode:
        preflight_wrangler()
    preflight_r2(fixture_mode=fixture_mode, s3_endpoint=s3_endpoint)

    key_path = os.environ.get("SOLSTONE_SPARKLE_KEY_PATH", DEFAULT_KEY_PATH)
    dmg_path = os.path.abspath(args.dmg if args.dmg else identity.dmg_name)
    key = load_private_key(key_path)
    signature, length = sign_dmg(key, dmg_path)
    dmg_sha256 = hash_file_sha256(dmg_path) if (args.app == "journal" or args.expected_dmg_sha256 or fixture_mode) else ""
    if args.expected_dmg_sha256:
        exp = args.expected_dmg_sha256.strip().lower()
        if not SHA256_RE.fullmatch(exp) or dmg_sha256 != exp:
            die(f"{dmg_path}: sha256 {dmg_sha256} != --expected-dmg-sha256 {args.expected_dmg_sha256}")

    if not args.staging:
        assert checkout_dir is not None
        guard_client = create_r2_client(fixture_mode=fixture_mode, s3_endpoint=s3_endpoint)
        enforce_first_bridge_guard(
            guard_client,
            app=args.app,
            dmg_path=dmg_path,
            checkout_dir=checkout_dir,
            fixture_mode=fixture_mode,
            root_pub_arg=args.pq_root_pub,
        )

    notes = extract_release_notes(identity.changelog_key, config["changelog_path"])
    appcast_url = f"{public_base_url.rstrip('/')}/{identity.appcast_key}"
    enclosure_url = f"{public_base_url.rstrip('/')}/{identity.dmg_key}"
    tree = fetch_appcast(appcast_url)
    if tree is None:
        if not args.first_publish:
            die(
                f"{appcast_url}: appcast not found (HTTP 404); "
                "pass --first-publish only when intentionally creating a new feed"
            )
        if fixture_mode:
            tree = seed_appcast(config, identity.feed_prefix, base_url=public_base_url)
        else:
            tree = seed_appcast(config, identity.feed_prefix)
    update_channel_identity(tree, config)
    item = build_item(
        config,
        args.version,
        bundle_version,
        signature,
        length,
        enclosure_url,
        notes,
        item_title=identity.appcast_item_title,
    )
    merge_item(tree, item, bundle_version)
    if args.dry_run:
        print(f"dry-run native-only ok: {args.version}")
        return

    with tempfile.NamedTemporaryFile(delete=False) as tmp:
        serialized = serialize_appcast(tree)
        tmp.write(serialized)
        tmp_path = tmp.name
    try:
        if fixture_mode:
            s3 = create_r2_client(fixture_mode=True, s3_endpoint=s3_endpoint)
            s3_put_immutable_file(
                s3,
                local_path=dmg_path,
                identity=identity,
                content_type=CT_DMG,
                length=length,
                sha256=dmg_sha256,
            )
            cur_ac = s3_get_object(s3, identity.appcast_key, max_bytes=16 * 1024 * 1024)
            s3_put_cas(
                s3,
                r2_key=identity.appcast_key,
                data=serialized,
                content_type=CT_XML,
                expected_etag=cur_ac[1] if cur_ac else None,
            )
        elif args.app == "journal":
            upload_journal_dmg_create_or_reuse(
                dmg_path,
                identity,
                CT_DMG,
                length,
                dmg_sha256,
            )
            upload(tmp_path, identity.appcast_key, CT_XML)
        else:
            upload(dmg_path, identity.dmg_key, CT_DMG)
            upload(tmp_path, identity.appcast_key, CT_XML)
    finally:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
    if fixture_mode:
        verify_public_readback(public_base_url, identity.appcast_key, sha256_bytes(serialized), len(serialized))
        verify_public_readback(public_base_url, identity.dmg_key, dmg_sha256, length)
    else:
        head_check(appcast_url)
        head_check(enclosure_url)
    print(f"published {args.version}")
    print(f"appcast: {appcast_url}")
    print(f"enclosure: {enclosure_url}")
    print(f"length: {length}")
    print(f"signature: {signature}")


if __name__ == "__main__":
    main()
