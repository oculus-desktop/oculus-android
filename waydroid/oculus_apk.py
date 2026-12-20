# Copyright 2026 Oculus Desktop
# SPDX-License-Identifier: GPL-3.0-or-later
"""The package name an APK declares, from its binary AndroidManifest.xml. No Waydroid imports: unit tested by itself.

It names what a parent is asked about and what may be updated. It is not what enforces either: Android parses the APK
itself, and whatever arrives that wasn't agreed to is removed."""
import struct
import zipfile

STRING_POOL, XML, START_ELEMENT = 0x0001, 0x0003, 0x0102
UTF8 = 0x100
# A manifest is a few hundred kilobytes at most; this is what a hostile one may cost
MAX_MANIFEST = 4 * 1024 * 1024


def _length(data, at, utf8):
    """A string's length as the pool writes it: one unit, or two with the top bit set on the first."""
    width, high = (1, 0x80) if utf8 else (2, 0x8000)
    read = (lambda i: data[i]) if utf8 else (lambda i: struct.unpack_from("<H", data, i)[0])
    value = read(at)
    if value & high:
        return ((value & (high - 1)) << (8 * width)) | read(at + width), at + 2 * width
    return value, at + width


def _strings(data, at, header, size):
    count, _, flags, start = struct.unpack_from("<IIII", data, at + 8)
    if count > size // 4:
        raise ValueError("bad string pool")
    offsets = struct.unpack_from("<{}I".format(count), data, at + header)

    def string(index):
        here = at + start + offsets[index]
        if flags & UTF8:
            _, here = _length(data, here, True)
            length, here = _length(data, here, True)
            return data[here:here + length].decode("utf-8", "replace")
        length, here = _length(data, here, False)
        return data[here:here + 2 * length].decode("utf-16-le", "replace")

    return string


def manifest_package(data):
    """Raises ValueError if this isn't a binary manifest with a package."""
    try:
        kind, header, total = struct.unpack_from("<HHI", data, 0)
        if kind != XML:
            raise ValueError("not a binary XML file")
        at, string = header, None
        while at + 8 <= min(total, len(data)):
            kind, header, size = struct.unpack_from("<HHI", data, at)
            if size < 8:
                raise ValueError("bad chunk")
            if kind == STRING_POOL and string is None:
                string = _strings(data, at, header, size)
            elif kind == START_ELEMENT:
                # The first element is <manifest>; its "package" attribute has no namespace
                body = at + header
                name, first, width, count = struct.unpack_from("<IHHH", data, body + 4)
                if string is None or string(name) != "manifest":
                    raise ValueError("not a manifest")
                for i in range(count):
                    namespace, key, raw = struct.unpack_from("<III", data, body + first + i * width)
                    if namespace == 0xFFFFFFFF and string(key) == "package" and raw != 0xFFFFFFFF:
                        return string(raw)
                break
            at += size
    except (struct.error, IndexError) as e:
        raise ValueError("truncated manifest") from e
    raise ValueError("no package")


def apk_package(file):
    """`file` is a path or a seekable file."""
    try:
        with zipfile.ZipFile(file) as apk:
            info = apk.getinfo("AndroidManifest.xml")
            if info.file_size > MAX_MANIFEST:
                raise ValueError("manifest too large")
            return manifest_package(apk.read(info))
    except (KeyError, zipfile.BadZipFile, OSError) as e:
        raise ValueError("not an APK") from e
