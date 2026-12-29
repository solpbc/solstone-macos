# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (c) 2026 sol pbc

import json
import os
from pathlib import Path
import plistlib
import socket
import struct
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
HOST = ROOT / "Sources/solstone-browser-host"
HELLO = b'{"type":"hello","protocol":1,"version":"1.2.0","brand":"chrome","inst":"example"}'
ACK = (b'{"type":"hello_ack","capture":"unavailable","delivery":"unknown","freshness_ms":0,'
       b'"destination_generation":null,"period_id":null,"custody":{"full":false,"stale":false},"version":"1.2.0"}')


def frame(body):
    return struct.pack("<I", len(body)) + body


def read_exact(peer, size):
    data = bytearray()
    while len(data) < size:
        chunk = peer.recv(size - len(data))
        if not chunk:
            raise EOFError(data)
        data.extend(chunk)
    return bytes(data)


class BrowserRelayTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory()
        cls.addClassCleanup(scratch.cleanup)
        contents = Path(scratch.name) / "Relay.app/Contents"
        cls.binary = contents / "MacOS/Relay"
        cls.binary.parent.mkdir(parents=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Relay"}))
        authority = Path("vendor/contracts/native-browser/authority.json")
        resource = contents / "Resources" / authority
        resource.parent.mkdir(parents=True)
        resource.write_bytes((ROOT / authority).read_bytes())
        chrome = json.loads(resource.read_bytes())["hosts_and_ids"]["production"]["chrome_id"]
        cls.origin = f"chrome-extension://{chrome}/"

        endpoint = Path(scratch.name) / "Endpoint.swift"
        endpoint.write_text("""
import Foundation
enum NativeHostEndpoint {
    static func connect(path: String) -> (descriptor: Int32?, error: Int32) {
        (Int32(ProcessInfo.processInfo.environment["TEST_SOCKET"]!), 0)
    }
}
""")
        subprocess.run([
            "xcrun", "swiftc", "-swift-version", "6", "-DSOLSTONE_BROWSER_INTAKE_PREVIEW",
            HOST / "BrowserHostMain.swift", HOST / "NativeHostArgv.swift",
            HOST / "NativeHostFrameCodec.swift", endpoint, "-o", cls.binary,
        ], check=True, timeout=120)

    def launch(self, reply=None, *, fail_write=False):
        self.app, host = socket.socketpair()
        self.browser, stdio = socket.socketpair()
        self.addCleanup(self.app.close)
        self.addCleanup(self.browser.close)
        self.app.settimeout(3)
        self.browser.settimeout(3)
        reader, writer = os.pipe()
        self.input = os.fdopen(writer, "wb", buffering=0)
        self.addCleanup(self.input.close)
        with host, stdio, os.fdopen(reader, "rb") as stdin, open(os.devnull, "rb") as read_only:
            self.input.write(frame(HELLO))
            if reply is not None:
                self.app.sendall(frame(reply))
            self.child = subprocess.Popen(
                [self.binary, self.origin], stdin=stdin, stdout=read_only if fail_write else stdio,
                pass_fds=(host.fileno(),), env=dict(os.environ, TEST_SOCKET=str(host.fileno())),
            )
            self.addCleanup(self.reap, self.child)
        size, = struct.unpack("<I", read_exact(self.app, 4))
        self.assertLessEqual(size, 512)
        context = json.loads(read_exact(self.app, size))
        self.assertEqual(context["type"], "local_hello")
        self.assertEqual(context["brand"], "chromium")
        self.assertEqual(context["mode"], "production")

    def reap(self, child):
        if child.poll() is None:
            child.kill()
        child.wait(timeout=3)

    def expect_exit(self):
        self.assertEqual(self.child.wait(timeout=3), 0)
        self.assertEqual(self.app.recv(1), b"")
        self.assertEqual(self.browser.recv(1), b"")

    def test_both_directions_and_stdin_eof(self):
        self.launch(ACK)
        self.assertEqual(read_exact(self.browser, len(frame(ACK))), frame(ACK))
        self.assertEqual(read_exact(self.app, len(frame(HELLO))), frame(HELLO))
        more = (frame(b'{"type":"site_rule","id":7,"host":"news.example","out":true}') +
                frame(b'{"type":"site_rule","id":8,"host":"news.example","out":false}'))
        self.input.write(more)
        self.assertEqual(read_exact(self.app, len(more)), more)
        self.input.close()
        self.expect_exit()

    def test_terminal_reply_precedes_ready_input(self):
        for reply in (b'{"type":"bye","reason":"update"}',
                      b'{"type":"unsupported","protocol":1,"behind":"app"}'):
            with self.subTest(reply=reply):
                self.launch(reply)
                self.assertEqual(read_exact(self.browser, len(frame(reply))), frame(reply))
                self.expect_exit()

    def test_failed_reply_stops_before_ready_input(self):
        self.launch(ACK, fail_write=True)
        self.expect_exit()

    def test_app_eof(self):
        self.launch()
        self.assertEqual(read_exact(self.app, len(frame(HELLO))), frame(HELLO))
        self.app.shutdown(socket.SHUT_WR)
        self.expect_exit()

    def test_sigterm_after_handshake(self):
        self.launch()
        self.assertEqual(read_exact(self.app, len(frame(HELLO))), frame(HELLO))
        self.child.terminate()
        self.expect_exit()


if __name__ == "__main__":
    unittest.main()
