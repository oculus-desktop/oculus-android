#!/usr/bin/python3 -I
# Copyright 2026 Oculus Desktop
# SPDX-License-Identifier: GPL-3.0-or-later
"""On a computer whose only GPU is NVIDIA, sets Android up to render through waydroid-nvidia's Venus proxy
(the app's Nvidia extension, installed for everyone from Oculus); anywhere else undoes that. Run as root before Waydroid's container service starts, so a
driver update or a changed graphics card is noticed. Android only renders in software without it."""
import configparser
import glob
import os
import shutil
import stat
import subprocess
import sys

CFG = "/var/lib/waydroid/waydroid.cfg"
FLATPAK = "/var/lib/flatpak"
EXTENSION = "com.oculusdesktop.Android.Nvidia"
# The render server for the host, where the account's unit (oculus-android-venus.service) starts it from
HOST_LINK = "/run/oculus-android-nvidia"
COPY = "/var/lib/waydroid/nv/guest"
# In a folder that only the account Android runs for can get into (see Waydroid's container service)
SOCKET = "/run/oculus-android-venus/open/venus.sock"
# What the Venus guest driver is known to work with
MINIMUM_DRIVER = 580
MARKER = "oculus_nvidia"
KEYS = ("drm_device", "nvidia_venus_socket", "suspend_action")
# What was there before, to be put back: "waydroid.<key>" and "properties.<key>"
SAVED = "oculus_nvidia_saved"
PROPERTIES = {
    "ro.hardware.vulkan": "virtio",
    "ro.hardware.egl": "angle",
    "mesa.vn.debug": "vtest",
    "mesa.vtest.socket.name": "/dev/venus/venus.sock",
    "debug.hwui.renderer": "skiavk",
    "debug.renderengine.backend": "skiaglthreaded",
    "debug.sf.nobootanimation": "1",
    "persist.waydroid.use_subsurface": "true",
    "ro.surface_flinger.max_frame_buffer_acquired_buffers": "3",
}


def render_nodes(sysfs="/sys"):
    """(device, kernel driver) of every render node."""
    nodes = []
    for path in sorted(glob.glob(os.path.join(sysfs, "class/drm/renderD*"))):
        driver = os.path.basename(os.path.realpath(os.path.join(path, "device/driver")))
        nodes.append(("/dev/dri/" + os.path.basename(path), driver))
    return nodes


def choose(nodes, modeset, version, description):
    """The NVIDIA render node to use, or None. With an Intel or AMD GPU too, Waydroid uses that one as it is."""
    if not nodes or any(driver != "nvidia" for _, driver in nodes):
        return None
    try:
        major = int(version.split(".")[0])
    except ValueError:
        return None
    if modeset.strip() != "Y" or major < MINIMUM_DRIVER or "Open Kernel Module" not in description:
        return None
    return nodes[0][0]


def _trusted(folder, top, owner):
    """Everything below `folder` is what a system installation wrote: inside `top`, owned by root, changed by nobody."""
    for directory, names, files in os.walk(folder):
        for name in names + files:
            path = os.path.join(directory, name)
            info = os.lstat(path)
            if stat.S_ISLNK(info.st_mode) or info.st_uid != owner or info.st_mode & 0o22:
                return False
    return os.path.realpath(folder).startswith(top + "/")


def find_extension(installation=FLATPAK, owner=0):
    """The extension's files, or None. Only one that Oculus's remote installed for everyone: Android runs its libraries,
    and the account its render server."""
    root = os.path.join(installation, "runtime", EXTENSION, "x86_64")
    try:
        branches = sorted(os.listdir(root), reverse=True)
    except OSError:
        return None
    for branch in branches:
        deploy = os.path.join(root, branch, "active")
        try:
            with open(os.path.join(deploy, "deploy"), "rb") as f:
                if f.read(7) != b"oculus\0":
                    continue
            # The path through `active`, so that an updated extension is picked up
            extra = os.path.join(deploy, "files", "extra")
            if os.path.isdir(os.path.join(extra, "host")) and _trusted(extra, os.path.realpath(installation), owner):
                return extra
        except OSError:
            continue
    return None


def link_host(extension, link=HOST_LINK):
    if os.path.islink(link):
        os.unlink(link)
    if extension:
        os.symlink(os.path.join(extension, "host"), link)


def configure(config, node):
    """Brings waydroid.cfg to what `node` (None: no NVIDIA rendering) needs; True if that changed it."""
    before = {name: dict(config[name]) for name in config.sections()}
    for section in ("waydroid", "properties"):
        if not config.has_section(section):
            config.add_section(section)
    waydroid, properties = config["waydroid"], config["properties"]
    # Leftovers of rendering in software (gralloc) would keep the guest from picking its allocator
    touched = [("waydroid", key) for key in KEYS] + [("properties", key) for key in (*PROPERTIES, "ro.hardware.gralloc")]
    if node:
        if waydroid.get(MARKER) != "1":
            config.remove_section(SAVED)
            config.add_section(SAVED)
            for section, key in touched:
                if key in config[section]:
                    config[SAVED][section + "." + key] = config[section][key]
        waydroid[MARKER] = "1"
        waydroid["drm_device"] = node
        waydroid["nvidia_venus_socket"] = SOCKET
        # A frozen container and the render server lose each other
        waydroid["suspend_action"] = "none"
        properties.pop("ro.hardware.gralloc", None)
        properties.update(PROPERTIES)
    elif waydroid.get(MARKER) == "1":
        saved = config[SAVED] if config.has_section(SAVED) else {}
        for section, key in touched:
            if section + "." + key in saved:
                config[section][key] = saved[section + "." + key]
            else:
                config[section].pop(key, None)
        waydroid.pop(MARKER)
        config.remove_section(SAVED)
    return before != {name: dict(config[name]) for name in config.sections()}


def _read(path):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return ""


def apply(node, guest, config_path=CFG, copy=COPY):
    config = configparser.ConfigParser()
    config.optionxform = str
    if not config.read(config_path):
        return False  # Android isn't set up
    if node:
        shutil.copytree(guest, copy, dirs_exist_ok=True)
    changed = configure(config, node)
    if changed:
        with open(config_path + ".new", "w") as f:
            config.write(f)
        os.replace(config_path + ".new", config_path)
        # Writes the container's mounts and properties again; the container isn't running yet
        subprocess.run(["/usr/bin/waydroid", "upgrade", "-o"], check=True, timeout=120)
    if not node:
        shutil.rmtree(os.path.dirname(copy), ignore_errors=True)
    return changed


def main():
    node = None
    extension = find_extension()
    if extension:
        node = choose(render_nodes(), _read("/sys/module/nvidia_drm/parameters/modeset"),
                      _read("/sys/module/nvidia/version"), _read("/proc/driver/nvidia/version"))
    link_host(extension if node else None)
    apply(node, os.path.join(extension, "guest") if extension else None)


if __name__ == "__main__":
    sys.exit(main())
