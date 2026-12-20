# SPDX-License-Identifier: GPL-3.0-or-later
import configparser
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from oculus_nvidia import choose, configure, find_extension, link_host  # noqa: E402

OPEN = "NVRM version: NVIDIA UNIX Open Kernel Module for x86_64  620.85.02"
NVIDIA = [("/dev/dri/renderD128", "nvidia")]


def config(text):
    parsed = configparser.ConfigParser()
    parsed.optionxform = str
    parsed.read_string(text)
    return parsed


class NvidiaTest(unittest.TestCase):
    def test_only_an_nvidia_only_computer(self):
        self.assertEqual(choose(NVIDIA, "Y", "620.85.02", OPEN), "/dev/dri/renderD128")
        for nodes, modeset, version, text in [
                ([], "Y", "620.85.02", OPEN),
                (NVIDIA + [("/dev/dri/renderD129", "amdgpu")], "Y", "620.85.02", OPEN),
                (NVIDIA, "N", "620.85.02", OPEN),
                (NVIDIA, "Y", "570.1", OPEN),
                (NVIDIA, "Y", "", OPEN),
                (NVIDIA, "Y", "620.85.02", "NVRM version: NVIDIA UNIX x86_64 Kernel Module")]:
            self.assertIsNone(choose(nodes, modeset, version, text), (nodes, modeset, version, text))

    def test_only_the_system_installation_of_oculus(self):
        with tempfile.TemporaryDirectory() as temporary:
            top = os.path.realpath(temporary)
            deploy = os.path.join(top, "runtime", "com.oculusdesktop.Android.Nvidia", "x86_64", "27.0")
            os.makedirs(os.path.join(deploy, "abc", "files", "extra", "host"), mode=0o755)
            os.symlink("abc", os.path.join(deploy, "active"))
            server = os.path.join(deploy, "abc", "files", "extra", "host", "virgl_test_server")
            origin = os.path.join(deploy, "abc", "deploy")
            for path, content in ((server, b"x"), (origin, b"oculus\0abc")):
                with open(path, "wb") as f:
                    f.write(content)
                os.chmod(path, 0o755)
            found = find_extension(top, os.getuid())
            self.assertEqual(found, os.path.join(deploy, "active", "files", "extra"))
            self.assertIsNone(find_extension(top, os.getuid() + 1))
            os.chmod(server, 0o777)
            self.assertIsNone(find_extension(top, os.getuid()))
            os.chmod(server, 0o755)
            with open(origin, "wb") as f:
                f.write(b"other\0abc")
            self.assertIsNone(find_extension(top, os.getuid()))
            link = os.path.join(top, "link")
            link_host(found, link)
            self.assertEqual(os.readlink(link), os.path.join(found, "host"))
            link_host(None, link)
            self.assertFalse(os.path.lexists(link))

    def test_on_then_off_again(self):
        start = ("[waydroid]\narch = x86_64\nsuspend_action = freeze\n[properties]\nro.hardware.gralloc = default\n"
                 "ro.hardware.egl = swiftshader\nmine = 1\n")
        cp = config(start)
        self.assertTrue(configure(cp, "/dev/dri/renderD128"))
        self.assertEqual(cp["properties"]["ro.hardware.egl"], "angle")
        self.assertNotIn("ro.hardware.gralloc", cp["properties"])
        self.assertEqual(cp["waydroid"]["suspend_action"], "none")
        self.assertFalse(configure(cp, "/dev/dri/renderD128"))
        self.assertTrue(configure(cp, None))
        # What was there before is back
        self.assertEqual(dict(cp["properties"]),
                         {"ro.hardware.gralloc": "default", "ro.hardware.egl": "swiftshader", "mine": "1"})
        self.assertEqual(dict(cp["waydroid"]), {"arch": "x86_64", "suspend_action": "freeze"})
        self.assertFalse(cp.has_section("oculus_nvidia_saved"))

    def test_someone_elses_settings_stay(self):
        cp = config("[waydroid]\ndrm_device = /dev/dri/renderD129\n[properties]\nro.hardware.egl = swiftshader\n")
        self.assertFalse(configure(cp, None))


if __name__ == "__main__":
    unittest.main()
