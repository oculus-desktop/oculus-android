# SPDX-License-Identifier: GPL-3.0-or-later
import os
import socket
import struct
import sys
import threading
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import oculus_dns  # noqa: E402


def query(name, kind=1, ident=b"\x12\x34"):
    labels = b"".join(bytes([len(part)]) + part.encode() for part in name.split("."))
    return ident + struct.pack("!HHHHH", 0x0100, 1, 0, 0, 0) + labels + b"\0" + struct.pack("!HH", kind, 1)


def parts(reply):
    ident, flags, questions, answers = struct.unpack_from("!2sHHH", reply)
    return ident, flags & 0xf, answers


class DnsTest(unittest.TestCase):
    def test_an_address(self):
        reply = oculus_dns.answer(query("a.example"), lambda name, family: ["192.0.2.1"])
        self.assertEqual(parts(reply), (b"\x12\x34", 0, 1))
        self.assertTrue(reply.endswith(socket.inet_aton("192.0.2.1")))

    def test_a_blocked_name_answers_as_the_host_does(self):
        self.assertEqual(parts(oculus_dns.answer(query("bad.example"), lambda n, f: None))[1:], (3, 0))

    def test_a_failure_is_not_an_answer(self):
        def fail(name, family):
            raise OSError("down")
        self.assertEqual(parts(oculus_dns.answer(query("a.example"), fail))[1:], (2, 0))

    def test_other_types_are_not_passed_on(self):
        def never(name, family):
            raise AssertionError("looked up")
        self.assertEqual(parts(oculus_dns.answer(query("a.example", kind=65), never))[1:], (0, 0))

    def test_nonsense_gets_nothing(self):
        for data in [b"", b"\0" * 16, query("a.example")[:-3], query("a.example")[:12] + b"\xc0\x0c\0\1\0\1"]:
            self.assertIsNone(oculus_dns.answer(data, lambda n, f: []), data)

    def test_replies_fit(self):
        many = ["192.0.2.%d" % i for i in range(200)]
        self.assertLessEqual(len(oculus_dns.answer(query("a.example"), lambda n, f: many)), 512)

    def test_served_over_udp(self):
        server = oculus_dns.Udp(("127.0.0.1", 0), oculus_dns.Datagrams)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
                client.settimeout(5)
                client.sendto(query("localhost"), server.server_address)
                self.assertIn(socket.inet_aton("127.0.0.1"), client.recv(512))
        finally:
            server.shutdown()
            server.server_close()


if __name__ == "__main__":
    unittest.main()
