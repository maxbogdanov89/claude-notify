"""Black-box tests: the real server process, spoken to over real sockets."""

import json
import os
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import time
import types
import unittest
from unittest import mock

from helpers import SERVER, ServerProcess, WSClient, load_server_module

TOKEN = "test-token-123"
EXTENSION = "chrome-extension://abcdefghijklmnopabcdefghijklmnop"


class Health(unittest.TestCase):
    def test_reports_clients_host_and_version(self):
        with ServerProcess(TOKEN) as server:
            health = server.health()
        self.assertEqual(health["clients"], 0)
        self.assertEqual(health["host"], socket.gethostname())
        self.assertTrue(health["auth"])
        self.assertRegex(health["version"], r"^\d+\.\d+\.\d+$")

    def test_unknown_path_is_404(self):
        with ServerProcess() as server:
            self.assertEqual(server.request("GET", "/nope")[0], 404)


class Broadcast(unittest.TestCase):
    def test_every_connected_browser_gets_the_notification(self):
        message = {"title": "Claude Code", "body": "Task finished",
                   "subtitle": "shop", "event": "done"}
        with ServerProcess(TOKEN) as server:
            first = WSClient(server.port, TOKEN, EXTENSION)
            second = WSClient(server.port, TOKEN)
            try:
                self.assertTrue(first.upgraded and second.upgraded)
                self.assertEqual(first.read_json()["event"], "hello")
                self.assertEqual(second.read_json()["event"], "hello")
                self.assertEqual(server.health()["clients"], 2)

                status, reply = server.notify(message, TOKEN)
                self.assertEqual((status, reply["delivered"]), (200, 2))
                self.assertEqual(first.read_json(), message)
                self.assertEqual(second.read_json(), message)
            finally:
                first.close()
                second.close()

    def test_handshake_answers_with_the_rfc_accept_key(self):
        from helpers import load_server_module
        with ServerProcess() as server:
            client = WSClient(server.port)
            try:
                expected = load_server_module().ws_accept_key(client.key)
                self.assertIn("Sec-WebSocket-Accept: " + expected, client.headers)
            finally:
                client.close()

    def test_notify_without_browsers_still_succeeds(self):
        with ServerProcess() as server:
            status, reply = server.notify({"body": "nobody home"})
        self.assertEqual((status, reply["delivered"]), (200, 0))


class Auth(unittest.TestCase):
    def test_post_without_or_with_a_wrong_token_is_401(self):
        with ServerProcess(TOKEN) as server:
            self.assertEqual(server.notify({"body": "x"})[0], 401)
            self.assertEqual(server.notify({"body": "x"}, "wrong")[0], 401)
            self.assertEqual(server.notify({"body": "x"}, TOKEN)[0], 200)

    def test_websocket_with_a_wrong_token_is_closed_with_4401(self):
        with ServerProcess(TOKEN) as server:
            client = WSClient(server.port, "wrong", EXTENSION)
            try:
                opcode, payload = client.read_frame()
                self.assertEqual(opcode, 0x8)
                self.assertEqual(struct.unpack(">H", payload[:2])[0], 4401)
            finally:
                client.close()
            # A refused socket must never be counted as a client, or it would be broadcast to.
            self.assertEqual(server.health()["clients"], 0)

    def test_no_token_configured_admits_any_local_client(self):
        with ServerProcess("") as server:
            self.assertFalse(server.health()["auth"])
            self.assertEqual(server.notify({"body": "x"})[0], 200)


class Origin(unittest.TestCase):
    """A loopback port is reachable from every browser tab; only the extension may use it."""

    def test_web_page_cannot_open_a_websocket(self):
        with ServerProcess() as server:
            client = WSClient(server.port, origin="https://evil.example")
            try:
                self.assertIn(" 403 ", client.status_line)
            finally:
                client.close()

    def test_web_page_cannot_post_a_notification(self):
        with ServerProcess() as server:
            status, _ = server.request(
                "POST", "/notify", b'{"body":"phish"}',
                {"Content-Type": "text/plain", "Origin": "https://evil.example"})
        self.assertEqual(status, 403)

    def test_null_origin_is_refused(self):
        with ServerProcess() as server:
            status, _ = server.request("GET", "/health", headers={"Origin": "null"})
        self.assertEqual(status, 403)

    def test_responses_carry_no_cors_header(self):
        with ServerProcess() as server:
            with socket.create_connection(("127.0.0.1", server.port)) as s:
                s.sendall(b"GET /health HTTP/1.1\r\nHost: x\r\n\r\n")
                reply = s.recv(4096).decode()
        self.assertNotIn("Access-Control-Allow-Origin", reply)


class BadInput(unittest.TestCase):
    def test_invalid_json_is_400(self):
        with ServerProcess() as server:
            status, _ = server.request("POST", "/notify", b"{nope",
                                       {"Content-Type": "application/json"})
        self.assertEqual(status, 400)

    def test_json_that_is_not_an_object_is_400(self):
        with ServerProcess() as server:
            status, _ = server.request("POST", "/notify", b"[1, 2]",
                                       {"Content-Type": "application/json"})
        self.assertEqual(status, 400)

    def test_oversized_body_is_413(self):
        with ServerProcess() as server:
            body = json.dumps({"body": "x" * 70000}).encode()
            status, _ = server.request("POST", "/notify", body,
                                       {"Content-Type": "application/json"})
        self.assertEqual(status, 413)

    def test_oversized_client_frame_closes_with_1009(self):
        with ServerProcess() as server:
            client = WSClient(server.port)
            try:
                client.read_json()                                # hello
                client.send_frame(b"", declared_length=1 << 20)   # header claims 1 MiB
                opcode, payload = client.read_frame()
                self.assertEqual(opcode, 0x8)
                self.assertEqual(struct.unpack(">H", payload[:2])[0], 1009)
            finally:
                client.close()


class Protocol(unittest.TestCase):
    def test_ping_is_answered_with_a_pong_carrying_the_same_payload(self):
        with ServerProcess() as server:
            client = WSClient(server.port)
            try:
                client.read_json()
                client.send_frame(b"are you there", 0x9)
                self.assertEqual(client.read_frame(), (0xA, b"are you there"))
            finally:
                client.close()

    def test_close_is_echoed_and_the_client_is_forgotten(self):
        with ServerProcess() as server:
            client = WSClient(server.port)
            try:
                client.read_json()
                client.send_frame(struct.pack(">H", 1000), 0x8)
                self.assertEqual(client.read_frame()[0], 0x8)
            finally:
                client.close()
            self.assertEqual(wait_for_clients(server, 0), 0)


class DnsRebinding(unittest.TestCase):
    """A page whose domain was rebound to 127.0.0.1 still sends that domain as Host."""

    def raw_get(self, port, host):
        with socket.create_connection(("127.0.0.1", port), timeout=5) as sock:
            sock.sendall(("GET /health HTTP/1.1\r\nHost: %s\r\n\r\n" % host).encode())
            return sock.recv(4096).split(b"\r\n", 1)[0].decode()

    def test_foreign_host_is_refused(self):
        with ServerProcess(TOKEN) as server:
            self.assertIn(" 403 ", self.raw_get(server.port, "evil.example:%d" % server.port))
            self.assertIn(" 403 ", self.raw_get(server.port, "127.0.0.1.evil.example"))

    def test_loopback_names_on_any_port_are_allowed(self):
        with ServerProcess(TOKEN) as server:
            for host in ("127.0.0.1:1", "localhost:22323", "LOCALHOST", "[::1]:9"):
                self.assertIn(" 200 ", self.raw_get(server.port, host), host)


class Robustness(unittest.TestCase):
    def test_a_browser_that_stops_reading_does_not_block_the_others(self):
        with ServerProcess(TOKEN) as server:
            stuck = WSClient(server.port, TOKEN, EXTENSION, rcvbuf=4096)
            good = WSClient(server.port, TOKEN, EXTENSION)
            try:
                good.read_json()
                body = "x" * 60000
                deadline = time.time() + 20
                while server.health()["clients"] == 2 and time.time() < deadline:
                    # Answers once the stuck browser is dropped, after SEND_TIMEOUT at most.
                    self.assertEqual(server.notify({"body": body}, TOKEN, timeout=15)[0], 200)
                    self.assertEqual(good.read_json()["body"], body)
                self.assertEqual(server.health()["clients"], 1)
                server.notify({"body": "still here"}, TOKEN)
                self.assertEqual(good.read_json()["body"], "still here")
            finally:
                stuck.close()
                good.close()

    def test_idle_connections_cannot_lock_anyone_out(self):
        module = load_server_module()
        with ServerProcess(TOKEN) as server:
            idle = [socket.create_connection(("127.0.0.1", server.port))
                    for _ in range(module.MAX_PENDING * 2)]
            try:
                time.sleep(0.3)
                # Each new connection pushes out the oldest idle one, so the real request
                # still gets its answer while every idle socket is held open.
                self.assertEqual(server.notify({"body": "through"}, TOKEN)[0], 200)
                self.assertEqual(server.health()["clients"], 0)
            finally:
                for sock in idle:
                    sock.close()

    def test_a_body_that_never_ends_is_cut_off(self):
        module = load_server_module()
        with ServerProcess(TOKEN) as server:
            with socket.create_connection(("127.0.0.1", server.port)) as sock:
                sock.settimeout(0.5)
                head = ("POST /notify HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                        "Authorization: Bearer %s\r\nContent-Length: 1000\r\n\r\n" % TOKEN)
                sock.sendall(head.encode())
                started = time.time()
                reply = b""
                while not reply and time.time() - started < module.REQUEST_SECONDS + 5:
                    try:
                        sock.sendall(b"x")      # one byte at a time, never the whole body
                        reply = sock.recv(100)
                    except socket.timeout:
                        continue
                    except OSError:
                        break
        self.assertIn(b" 408 ", reply)

    def test_a_request_head_that_never_ends_is_cut_off(self):
        module = load_server_module()
        with ServerProcess(TOKEN) as server:
            with socket.create_connection(("127.0.0.1", server.port)) as sock:
                sock.settimeout(0.5)
                started = time.time()
                sock.sendall(b"GET /health HTTP/1.1\r\n")
                closed = False
                while not closed and time.time() - started < module.REQUEST_SECONDS + 5:
                    try:
                        sock.sendall(b"X")       # one byte at a time, never the blank line
                        closed = sock.recv(1) == b""
                    except socket.timeout:
                        continue
                    except OSError:
                        closed = True
                elapsed = time.time() - started
        self.assertTrue(closed)
        self.assertGreaterEqual(elapsed, module.REQUEST_SECONDS - 1)

    def test_pings_are_control_frames(self):
        """A text frame would reach the extension as a notification; a ping never does."""
        module = load_server_module()
        sent = []

        class Recorder:
            last_seen = time.monotonic()

            def send(self, data):
                sent.append(data)

        calls = []

        def fake_sleep(seconds):
            calls.append(seconds)
            if len(calls) > 1:
                raise StopIteration

        module.clients.append(Recorder())
        with mock.patch.object(module, "time", types.SimpleNamespace(
                sleep=fake_sleep, monotonic=time.monotonic)):
            with self.assertRaises(StopIteration):
                module.pinger()
        self.assertEqual(sent, [module.ws_frame(b"", 0x9)])
        self.assertEqual(calls[0], module.PING_SECONDS)

    def test_a_silent_browser_is_dropped_by_the_pinger(self):
        """Through an SSH forward a sleeping laptop's socket still accepts bytes (sshd
        does), so silence, not a failed send, is what marks it gone."""
        module = load_server_module()
        sent, closed = [], []

        class Browser:
            addr = ("127.0.0.1", 1)

            def __init__(self, silent_for):
                self.last_seen = time.monotonic() - silent_for

            def send(self, data):
                sent.append(self)

            def close(self):
                closed.append(self)

        alive, gone = Browser(5), Browser(module.STALE_SECONDS + 1)
        module.clients[:] = [alive, gone]
        calls = []

        def fake_sleep(seconds):
            calls.append(seconds)
            if len(calls) > 1:
                raise StopIteration

        with mock.patch.object(module, "time",
                               types.SimpleNamespace(sleep=fake_sleep,
                                                     monotonic=time.monotonic,
                                                     strftime=time.strftime)):
            with self.assertRaises(StopIteration):
                module.pinger()
        self.assertEqual((sent, closed, module.clients), ([alive], [gone], [alive]))

    def test_keepalive_text_from_the_browser_is_ignored(self):
        with ServerProcess(TOKEN) as server:
            client = WSClient(server.port, TOKEN, EXTENSION)
            try:
                client.read_json()
                for _ in range(3):
                    client.send_frame(b'{"event":"keepalive"}')
                server.notify({"body": "after keepalives"}, TOKEN)
                self.assertEqual(client.read_json()["body"], "after keepalives")
                self.assertEqual(server.health()["clients"], 1)
            finally:
                client.close()


class PidFile(unittest.TestCase):
    def test_written_after_bind_and_removed_on_sigterm(self):
        with tempfile.TemporaryDirectory() as tmp:
            pid_file = os.path.join(tmp, "server.pid")
            with ServerProcess(TOKEN, ["--pid-file", pid_file]) as server:
                with open(pid_file) as fh:
                    self.assertEqual(int(fh.read()), server.proc.pid)
                server.proc.send_signal(signal.SIGTERM)
                try:
                    server.proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    self.fail("still running 5 s after SIGTERM; log:\n" + server.read_log())
            self.assertFalse(os.path.exists(pid_file))

    def test_a_server_that_loses_the_port_leaves_the_pid_file_alone(self):
        with tempfile.TemporaryDirectory() as tmp:
            pid_file = os.path.join(tmp, "server.pid")
            with ServerProcess(TOKEN, ["--pid-file", pid_file]) as server:
                loser = subprocess.run(
                    [sys.executable, SERVER, "--config", server.config,
                     "--pid-file", pid_file],
                    capture_output=True, timeout=10)
                self.assertEqual(loser.returncode, 1)
                with open(pid_file) as fh:
                    self.assertEqual(int(fh.read()), server.proc.pid)

def wait_for_clients(server, expected, timeout=2.0):
    """The server forgets a client right after the close handshake, on its own thread."""
    deadline = time.time() + timeout
    while True:
        n = server.health()["clients"]
        if n == expected or time.time() > deadline:
            return n
        time.sleep(0.05)


if __name__ == "__main__":
    unittest.main()
