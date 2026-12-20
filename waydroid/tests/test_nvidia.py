# SPDX-License-Identifier: GPL-3.0-or-later
import configparser
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from oculus_nvidia import choose, configure, display_gpu, find_extension, link_host  # noqa: E402

OPEN = "NVRM version: NVIDIA UNIX Open Kernel Module for x86_64  620.85.02"
NVIDIA = [("/dev/dri/renderD128", "nvidia")]


def config(text):
    parsed = configparser.ConfigParser()
    parsed.optionxform = str
    parsed.read_string(text)
    return parsed


class NvidiaTest(unittest.TestCase):
    def test_only_with_the_display_on_nvidia(self):
        node = ("/dev/dri/renderD128", "nvidia")
        self.assertEqual(choose([node], "Y", "620.85.02", OPEN, node), "/dev/dri/renderD128")
        for nodes, modeset, version, text, display in [
                ([node], "Y", "620.85.02", OPEN, None),
                ([node], "Y", "620.85.02", OPEN, ("/dev/dri/renderD129", "i915")),
                ([node], "N", "620.85.02", OPEN, node),
                ([node], "Y", "570.1", OPEN, node),
                ([node], "Y", "", OPEN, node),
                ([node], "Y", "620.85.02", "NVRM version: NVIDIA UNIX x86_64 Kernel Module", node)]:
            self.assertIsNone(choose(nodes, modeset, version, text, display), (nodes, modeset, version, text, display))

    def test_the_display_is_on_the_default_gpu(self):
        def gpus(intel_default):
            return json.dumps({"type": "aa{sv}", "data": [
                {"Name": {"type": "s", "data": "Intel"},
                 "Environment": {"type": "as", "data": ["DRI_PRIME", "pci-0000_00_02_0", "VK_LOADER_DRIVERS_SELECT", "*intel*"]},
                 "Default": {"type": "b", "data": intel_default}},
                {"Name": {"type": "s", "data": "NVIDIA"},
                 "Environment": {"type": "as", "data": ["__GLX_VENDOR_LIBRARY_NAME", "nvidia", "__NV_PRIME_RENDER_OFFLOAD", "1"]},
                 "Default": {"type": "b", "data": not intel_default}}]})

        nodes = [("/dev/dri/renderD128", "i915"), ("/dev/dri/renderD129", "nvidia")]
        with tempfile.TemporaryDirectory() as sysfs:
            for name, address in (("renderD128", "0000:00:02.0"), ("renderD129", "0000:02:00.0")):
                pci = os.path.join(sysfs, "bus", "pci", "devices", address)
                os.makedirs(pci)
                os.makedirs(os.path.join(sysfs, "class", "drm", name))
                os.symlink(pci, os.path.join(sysfs, "class", "drm", name, "device"))
            # This computer: the monitors are on the NVIDIA card, which switcheroo-control calls the default
            self.assertEqual(display_gpu(nodes, gpus(False), sysfs), nodes[1])
            self.assertEqual(display_gpu(nodes, gpus(True), sysfs), nodes[0])
            self.assertIsNone(display_gpu(nodes, "", sysfs))
            self.assertIsNone(display_gpu(nodes, "{}", sysfs))
            self.assertEqual(display_gpu(nodes[:1], "", sysfs), nodes[0])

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

    def test_rendering_on_another_gpu_without_nvidia(self):
        cp = config("[waydroid]\narch = x86_64\n[properties]\nro.hardware.egl = mesa\n")
        self.assertTrue(configure(cp, "/dev/dri/renderD129", False))
        self.assertEqual(cp["waydroid"]["drm_device"], "/dev/dri/renderD129")
        self.assertNotIn("nvidia_venus_socket", cp["waydroid"])
        self.assertEqual(cp["properties"]["ro.hardware.egl"], "mesa")
        self.assertTrue(configure(cp, None))
        self.assertEqual(dict(cp["waydroid"]), {"arch": "x86_64"})
        # The display moved from the NVIDIA GPU: its proxy settings go
        self.assertTrue(configure(cp, "/dev/dri/renderD128"))
        self.assertTrue(configure(cp, "/dev/dri/renderD129", False))
        self.assertEqual(dict(cp["waydroid"]), {"arch": "x86_64", "oculus_nvidia": "1", "drm_device": "/dev/dri/renderD129"})
        self.assertEqual(dict(cp["properties"]), {"ro.hardware.egl": "mesa"})

    def test_someone_elses_settings_stay(self):
        cp = config("[waydroid]\ndrm_device = /dev/dri/renderD129\n[properties]\nro.hardware.egl = swiftshader\n")
        self.assertFalse(configure(cp, None))


if __name__ == "__main__":
    unittest.main()
