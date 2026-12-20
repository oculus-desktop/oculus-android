# Copyright 2026 Oculus Desktop
# SPDX-License-Identifier: GPL-3.0-or-later
"""The DNS server Android is pointed at when its account has a web filter. It runs as that account and asks the
host's name service, where malcontent applies the account's block lists and safe search. Addresses only: other
record types are answered as empty, so that Android goes by the addresses."""
import socket
import socketserver
import struct
import sys
import threading

A, AAAA = 1, 28
FAMILIES = {A: socket.AF_INET, AAAA: socket.AF_INET6}


def resolve(name, family):
    """The addresses, [] if the name has none of this family, or None if it doesn't exist."""
    try:
        found = socket.getaddrinfo(name, None, family, socket.SOCK_STREAM)
    except socket.gaierror as e:
        if e.errno == socket.EAI_NONAME:
            return None
        if e.errno == getattr(socket, "EAI_NODATA", -5):
            return []
        raise
    return list(dict.fromkeys(entry[4][0] for entry in found))


def question(query):
    """(name, type, the question's bytes). Raises ValueError for anything but one plain question."""
    if len(query) < 17 or query[2] & 0xf8 or struct.unpack_from("!H", query, 4)[0] != 1:
        raise ValueError("not a query")
    at, labels = 12, []
    while True:
        if at >= len(query):
            raise ValueError("cut short")
        length = query[at]
        at += 1
        if not length:
            break
        if length > 63 or at + length > len(query) or at > 12 + 255:
            raise ValueError("bad name")
        labels.append(query[at:at + length].decode("ascii"))
        at += length
    if at + 4 > len(query) or any("." in label or "\0" in label for label in labels):
        raise ValueError("bad question")
    kind = struct.unpack_from("!H", query, at)[0]
    return ".".join(labels), kind, query[12:at + 4]


def answer(query, lookup=resolve, limit=512):
    """The reply to a query, or None to say nothing."""
    try:
        name, kind, asked = question(query)
    except ValueError:
        return None
    code, addresses = 0, []
    if kind in FAMILIES and name:
        try:
            addresses = lookup(name, FAMILIES[kind])
            if addresses is None:
                code, addresses = 3, []
        except (OSError, UnicodeError):
            code, addresses = 2, []
    records, count = b"", 0
    for address in addresses:
        data = socket.inet_pton(FAMILIES[kind], address.split("%")[0])
        record = struct.pack("!HHHIH", 0xc00c, kind, 1, 60, len(data)) + data
        if 12 + len(asked) + len(records) + len(record) > limit:
            break
        records += record
        count += 1
    # A reply, with recursion as asked and available
    flags = 0x8080 | (query[2] & 0x01) << 8 | code
    return query[:2] + struct.pack("!HHHHH", flags, 1, count, 0, 0) + asked + records


class Datagrams(socketserver.BaseRequestHandler):
    def handle(self):
        query, sock = self.request
        reply = answer(query)
        if reply:
            sock.sendto(reply, self.client_address)


class Stream(socketserver.StreamRequestHandler):
    timeout = 10

    def handle(self):
        size = self.rfile.read(2)
        if len(size) == 2:
            reply = answer(self.rfile.read(struct.unpack("!H", size)[0]), limit=65535)
            if reply:
                self.wfile.write(struct.pack("!H", len(reply)) + reply)


class FreeBind:
    """The address is waydroid0's, which may not be up yet."""
    daemon_threads = True
    allow_reuse_address = True

    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IP, getattr(socket, "IP_FREEBIND", 15), 1)
        super().server_bind()


class Udp(FreeBind, socketserver.ThreadingUDPServer):
    allow_reuse_address = False


class Tcp(FreeBind, socketserver.ThreadingTCPServer):
    pass


def main(address, port):
    udp, tcp = Udp((address, port), Datagrams), Tcp((address, port), Stream)
    threading.Thread(target=tcp.serve_forever, daemon=True).start()
    print("ready", flush=True)
    udp.serve_forever()


if __name__ == "__main__":
    main(sys.argv[1], int(sys.argv[2]))
