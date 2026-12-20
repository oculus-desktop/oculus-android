#!/usr/bin/python3 -I
# Copyright 2026 Oculus Desktop
# SPDX-License-Identifier: GPL-3.0-or-later
"""On a computer whose display is on an NVIDIA GPU, sets Android up to render through waydroid-nvidia's Venus proxy
(the app's Nvidia extension, installed for everyone from Oculus); with the display on another GPU, Android renders on that
one. The display's GPU is the one switcheroo-control calls the default. Anywhere else undoes all that. Run as root before Waydroid's container service starts, so a
driver update or a changed graphics card is noticed. Android only renders in software without it."""
import configparser
import glob
import json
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


def switcheroo():
    """switcheroo-control's GPUs as JSON text; "" where it isn't running."""
    try:
        out = subprocess.run(["/usr/bin/busctl", "--system", "--json=short", "get-property", "net.hadess.SwitcherooControl",
                              "/net/hadess/SwitcherooControl", "net.hadess.SwitcherooControl", "GPUs"],
                             capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return ""
    return out.stdout if out.returncode == 0 else ""


def display_gpu(nodes, text, sysfs="/sys"):
    """(render node, driver) of the GPU the display is on: the one switcheroo-control calls the default, else the only
    GPU. None when it can't be told."""
    try:
        gpus = [{key: value["data"] for key, value in gpu.items()} for gpu in json.loads(text)["data"]]
    except (ValueError, KeyError, TypeError):
        gpus = []
    chosen = [gpu for gpu in gpus if gpu.get("Default")]
    if len(chosen) == 1:
        env = dict(zip(chosen[0].get("Environment", [])[::2], chosen[0].get("Environment", [])[1::2]))
        pci = env.get("DRI_PRIME", "")
        if pci.startswith("pci-"):
            address = "{}:{}:{}.{}".format(*pci[4:].split("_")) if pci.count("_") == 3 else ""
            for node, driver in nodes:
                device = os.path.realpath(os.path.join(sysfs, "class/drm", os.path.basename(node), "device"))
                if address and os.path.basename(device) == address:
                    return node, driver
        elif env.get("__GLX_VENDOR_LIBRARY_NAME") == "nvidia":
            found = [(node, driver) for node, driver in nodes if driver == "nvidia"]
            return found[0] if len(found) == 1 else None
        return None
    return nodes[0] if len(nodes) == 1 else None


def choose(nodes, modeset, version, description, display=None):
    """The NVIDIA render node to use, or None: only when the display is on it (`display`, from display_gpu)."""
    if not display or display[1] != "nvidia" or display not in nodes:
        return None
    try:
        major = int(version.split(".")[0])
    except ValueError:
        return None
    if modeset.strip() != "Y" or major < MINIMUM_DRIVER or "Open Kernel Module" not in description:
        return None
    return display[0]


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


def configure(config, node, venus=True):
    """Brings waydroid.cfg to what `node` needs: NVIDIA rendering (`venus`), the GPU to render on when it isn't Waydroid's
    first one, or None for neither; True if that changed it."""
    before = {name: dict(config[name]) for name in config.sections()}
    for section in ("waydroid", "properties"):
        if not config.has_section(section):
            config.add_section(section)
    waydroid, properties = config["waydroid"], config["properties"]
    # Leftovers of rendering in software (gralloc) would keep the guest from picking its allocator
    touched = [("waydroid", key) for key in KEYS] + [("properties", key) for key in (*PROPERTIES, "ro.hardware.gralloc")]
    if node and not venus and "nvidia_venus_socket" in waydroid:
        # Was rendering through NVIDIA's proxy: put back what was there first
        configure(config, None)
        waydroid = config["waydroid"]
        properties = config["properties"]
    if node:
        if waydroid.get(MARKER) != "1":
            config.remove_section(SAVED)
            config.add_section(SAVED)
            for section, key in touched:
                if key in config[section]:
                    config[SAVED][section + "." + key] = config[section][key]
        waydroid[MARKER] = "1"
        waydroid["drm_device"] = node
        if venus:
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


def apply(node, guest, config_path=CFG, copy=COPY, venus=True):
    config = configparser.ConfigParser()
    config.optionxform = str
    if not config.read(config_path):
        return False  # Android isn't set up
    if node and venus:
        shutil.copytree(guest, copy, dirs_exist_ok=True)
    changed = configure(config, node, venus)
    if changed:
        with open(config_path + ".new", "w") as f:
            config.write(f)
        os.replace(config_path + ".new", config_path)
        # Writes the container's mounts and properties again; the container isn't running yet
        subprocess.run(["/usr/bin/waydroid", "upgrade", "-o"], check=True, timeout=120)
    if not (node and venus):
        shutil.rmtree(os.path.dirname(copy), ignore_errors=True)
    return changed


def main():
    nodes = render_nodes()
    display = display_gpu(nodes, switcheroo()) if len(nodes) > 1 else (nodes[0] if nodes else None)
    extension = find_extension()
    node = None
    if extension:
        node = choose(nodes, _read("/sys/module/nvidia_drm/parameters/modeset"),
                      _read("/sys/module/nvidia/version"), _read("/proc/driver/nvidia/version"), display)
    link_host(extension if node else None)
    if node or not display or display == nodes[0]:
        apply(node, os.path.join(extension, "guest") if extension else None)
    else:
        # Not NVIDIA's, and not the first: Waydroid would otherwise render on a GPU the display isn't on
        apply(display[0], None, venus=False)


if __name__ == "__main__":
    sys.exit(main())
