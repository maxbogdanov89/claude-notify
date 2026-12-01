"""Black-box tests: the real server process, spoken to over real sockets."""

import json
import socket
import struct
import time
import unittest

from helpers import ServerProcess, WSClient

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
