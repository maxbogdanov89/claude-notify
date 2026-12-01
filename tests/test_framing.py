"""Unit tests for the server's WebSocket framing and config parsing."""

import os
import socket
import struct
import tempfile
import unittest

from helpers import load_server_module

srv = load_server_module()


def masked(payload, opcode=0x1, mask=b"\x01\x02\x03\x04"):
    n = len(payload)
    head = bytearray([0x80 | opcode])
    if n < 126:
        head.append(0x80 | n)
    elif n < 65536:
        head.append(0x80 | 126)
        head += struct.pack(">H", n)
    else:
        head.append(0x80 | 127)
        head += struct.pack(">Q", n)
    return bytes(head) + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(payload))


class FrameEncoding(unittest.TestCase):
    def test_short_payload_uses_7_bit_length(self):
        frame = srv.ws_frame(b"hi")
        self.assertEqual(frame, b"\x81\x02hi")

    def test_126_switches_to_16_bit_length(self):
        frame = srv.ws_frame(b"x" * 126)
        self.assertEqual(frame[1], 126)
        self.assertEqual(struct.unpack(">H", frame[2:4])[0], 126)
        self.assertEqual(len(frame), 4 + 126)

    def test_65536_switches_to_64_bit_length(self):
        frame = srv.ws_frame(b"x" * 65536)
        self.assertEqual(frame[1], 127)
        self.assertEqual(struct.unpack(">Q", frame[2:10])[0], 65536)

    def test_server_frames_are_never_masked(self):
        for size in (0, 125, 126, 70000):
            self.assertFalse(srv.ws_frame(b"x" * size)[1] & 0x80)

    def test_opcode_and_fin_bit(self):
        self.assertEqual(srv.ws_frame(b"", 0x9)[0], 0x89)

    def test_close_frame_carries_code_and_reason(self):
        frame = srv.ws_close_frame(4401, "invalid token")
        self.assertEqual(frame[0], 0x88)
        self.assertEqual(struct.unpack(">H", frame[2:4])[0], 4401)
        self.assertEqual(frame[4:], b"invalid token")

    def test_accept_key_matches_rfc6455_example(self):
        # RFC 6455, section 1.3.
        self.assertEqual(srv.ws_accept_key("dGhlIHNhbXBsZSBub25jZQ=="),
                         "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")


class FrameDecoding(unittest.TestCase):
    def setUp(self):
        self.a, self.b = socket.socketpair()

    def tearDown(self):
        self.a.close()
        self.b.close()

    def test_unmasks_client_frames(self):
        self.a.sendall(masked(b"hello"))
        self.assertEqual(srv.ws_read_frame(self.b), (0x1, b"hello"))

    def test_16_bit_length(self):
        payload = os.urandom(300)
        self.a.sendall(masked(payload, 0x2))
        self.assertEqual(srv.ws_read_frame(self.b), (0x2, payload))

    def test_empty_ping(self):
        self.a.sendall(masked(b"", 0x9))
        self.assertEqual(srv.ws_read_frame(self.b), (0x9, b""))

    def test_peer_gone_returns_none(self):
        self.a.sendall(b"\x81")
        self.a.close()
        self.assertIsNone(srv.ws_read_frame(self.b))

    def test_oversized_frame_is_refused_before_reading_it(self):
        # Claim 1 GiB; only the header is sent, so reading the payload would block forever.
        self.a.sendall(b"\x81\xff" + struct.pack(">Q", 1 << 30) + b"\x00\x00\x00\x00")
        with self.assertRaises(srv.FrameTooBig):
            srv.ws_read_frame(self.b)


class Config(unittest.TestCase):
    def test_parses_shell_style_values(self):
        with tempfile.NamedTemporaryFile("w", suffix=".env", delete=False) as fh:
            fh.write('# comment\n\nWS_PORT="1234"\nTOKEN=\'abc\'\nTITLE=plain\nBROKEN\n')
        try:
            self.assertEqual(srv.load_config(fh.name),
                             {"WS_PORT": "1234", "TOKEN": "abc", "TITLE": "plain"})
        finally:
            os.unlink(fh.name)

    def test_missing_file_is_empty(self):
        self.assertEqual(srv.load_config("/nonexistent/config.env"), {})


class Token(unittest.TestCase):
    def test_no_token_configured_admits_everyone(self):
        self.assertTrue(srv.token_matches("", ""))
        self.assertTrue(srv.token_matches("", "anything"))

    def test_token_must_match_exactly(self):
        self.assertTrue(srv.token_matches("s3cret", "s3cret"))
        self.assertFalse(srv.token_matches("s3cret", ""))
        self.assertFalse(srv.token_matches("s3cret", None))
        self.assertFalse(srv.token_matches("s3cret", "s3cre"))


if __name__ == "__main__":
    unittest.main()
