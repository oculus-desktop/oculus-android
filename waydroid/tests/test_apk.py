# SPDX-License-Identifier: GPL-3.0-or-later
import io
import os
import struct
import sys
import unittest
import zipfile

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from oculus_apk import apk_package, manifest_package  # noqa: E402


def manifest(package, utf8=True, element="manifest"):
    """The smallest binary XML Android's tools would write: a string pool and the first element."""
    strings = [element, "package", package]
    data, offsets = b"", []
    for text in strings:
        offsets.append(len(data))
        if utf8:
            raw = text.encode()
            data += bytes([len(text), len(raw)]) + raw + b"\0"
        else:
            data += struct.pack("<H", len(text)) + text.encode("utf-16-le") + b"\0\0"
    data += b"\0" * (-len(data) % 4)
    start = 28 + 4 * len(strings)
    pool = struct.pack("<HHIIIIII", 1, 28, start + len(data), len(strings), 0, 0x100 if utf8 else 0, start, 0)
    pool += struct.pack("<3I", *offsets) + data
    attribute = struct.pack("<IIIHBBI", 0xFFFFFFFF, 1, 2, 8, 0, 3, 2)
    body = struct.pack("<IIHHHHHH", 0xFFFFFFFF, 0, 20, 20, 1, 0, 0, 0) + attribute
    element_chunk = struct.pack("<HHIII", 0x102, 16, 16 + len(body), 1, 0xFFFFFFFF) + body
    return struct.pack("<HHI", 3, 8, 8 + len(pool) + len(element_chunk)) + pool + element_chunk


def apk(data, name="AndroidManifest.xml"):
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w") as z:
        z.writestr(name, data)
    out.seek(0)
    return out


class ApkTest(unittest.TestCase):
    def test_reads_the_package(self):
        for utf8 in (True, False):
            self.assertEqual(apk_package(apk(manifest("org.x.game", utf8))), "org.x.game")

    def test_refuses_what_is_not_an_apk(self):
        for bad in [io.BytesIO(b"not a zip"), apk(b"<manifest/>"), apk(manifest("org.x.game"), "other.xml"),
                    apk(manifest("org.x.game", element="application"))]:
            with self.assertRaises(ValueError):
                apk_package(bad)

    def test_truncated_manifests_do_not_crash(self):
        whole = manifest("org.x.game")
        for length in range(len(whole) - 1):
            try:
                manifest_package(whole[:length])
            except ValueError:
                pass


if __name__ == "__main__":
    unittest.main()
