# SPDX-License-Identifier: GPL-3.0-or-later
import importlib.machinery
import importlib.util
import os
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True


def load(name):
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "service", name)
    loader = importlib.machinery.SourceFileLoader(name.replace("-", "_"), path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


enable = load("android-enable")
init = load("../data/oculus-android-init")
erase = load("android-erase")


try:
    setup = load("android-setup")
except ImportError:
    setup = None  # No PyGObject where the tests run


class ServiceTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = os.path.realpath(self.temporary.name)

    def add(self, extension, file):
        deploy = os.path.join(self.root, "flatpak", "runtime", enable.PREFIX + extension, "x86_64", "27.0")
        os.makedirs(os.path.join(deploy, "abc", "files", "extra"))
        os.symlink("abc", os.path.join(deploy, "active"))
        path = os.path.join(deploy, "active", "files", "extra", file)
        with open(path, "w") as f:
            f.write("image")
        os.chmod(path, 0o644)
        return path

    def find(self, extension="Vanilla", file="system.img", owner=None):
        return enable.find(extension, file, os.path.join(self.root, "flatpak"), os.getuid() if owner is None else owner)

    def test_images(self):
        path = self.add("Vanilla", "system.img")
        self.assertEqual(self.find(), path)
        self.assertIsNone(self.find(owner=os.getuid() + 1))
        self.assertIsNone(self.find("Gapps"))
        os.chmod(path, 0o666)
        self.assertIsNone(self.find())

    def test_a_link_out_of_the_installation(self):
        path = self.add("Vendor", "vendor.img")
        os.unlink(path)
        outside = os.path.join(self.root, "vendor.img")
        with open(outside, "w") as f:
            f.write("x")
        os.symlink(outside, path)
        self.assertIsNone(self.find("Vendor", "vendor.img"))

    def test_mounts_inside(self):
        table = os.path.join(self.root, "mountinfo")
        with open(table, "w") as f:
            f.write("1 2 0:3 / /var/lib/waydroid/rootfs\\040x rw - ext4 x rw\n")
        self.assertTrue(erase.mounted_inside("/var/lib/waydroid", table))
        self.assertFalse(erase.mounted_inside("/var/lib/way", table))

    @unittest.skipIf(setup is None, "PyGObject is not installed")
    def test_nvidia_only(self):
        def node(number, driver):
            device = os.path.join(self.root, "class", "drm", "renderD{}".format(number), "device")
            os.makedirs(device)
            os.symlink("/sys/bus/pci/drivers/" + driver, os.path.join(device, "driver"))

        self.assertFalse(setup.nvidia_only(self.root))
        node(128, "nvidia")
        self.assertTrue(setup.nvidia_only(self.root))
        node(129, "amdgpu")
        self.assertFalse(setup.nvidia_only(self.root))

    def test_erasing_does_not_follow_links(self):
        kept = os.path.join(self.root, "kept")
        os.makedirs(os.path.join(kept, "inner"))
        os.makedirs(os.path.join(self.root, "system", "deep"))
        os.symlink(kept, os.path.join(self.root, "system", "link"))
        os.symlink(kept, os.path.join(self.root, "system", "deep", "link"))
        erase.empty(os.path.join(self.root, "system"))
        self.assertEqual(os.listdir(os.path.join(self.root, "system")), [])
        self.assertEqual(os.listdir(kept), ["inner"])

    def test_wait_for(self):
        self.assertTrue(init.wait_for(self.root, seconds=0))
        self.assertFalse(init.wait_for(os.path.join(self.root, "binder-control"), seconds=1))


if __name__ == "__main__":
    unittest.main()
