# Copyright 2026 Oculus Desktop
# SPDX-License-Identifier: GPL-3.0-or-later
"""Parental controls for Android apps: the container service (root) applies the session account's malcontent policy
through the Oculus device manager, the device owner inside Android. If an account with restrictions can't be given
them, its container is stopped."""
import base64
import hashlib
import json
import logging
import os
import pwd
import re
import select
import stat
import subprocess
import tempfile
import threading
import time

from gi.repository import GLib

import tools.helpers.lxc
from tools.services import oculus_apk, oculus_policy

PACKAGE = "com.oculusdesktop.dpc"
APK = "/usr/share/oculus-android/dpc.apk"
STATE = "/var/lib/waydroid/oculus"
BOOT_SECONDS = 600  # a first boot on a slow machine takes minutes; nothing is usable before it ends
DNS = "/usr/lib/waydroid/tools/services/oculus_dns.py"
DNS_ADDRESS = "192.168.240.1"  # waydroid-net's address for the host
DNS_PORT = 5453
# Looks every TICK seconds for an approved install; the list of apps less often
TICK = 2
LIST_TICKS = 15
# How long after Android starts installs stay open for its stores to update what is already installed
UPDATE_SECONDS = 15 * 60
MAX_APK = 2 * 1024 * 1024 * 1024

_manager = None
_watch = 0
_ticker = 0
_forwarder = None
# Held while Android is being told something: a command sent into a frozen container never comes back
_busy = threading.RLock()
_waydroid_freeze = None


def _freeze_when_done(args):
    """Waydroid's freeze of an idle container, which Android can ask for at any moment."""
    if not _busy.acquire(blocking=False):
        logging.info("Android went idle while parental controls were being applied: freezing afterwards")
        _busy.acquire()
    try:
        _waydroid_freeze(args)
    finally:
        _busy.release()


def _guard_freeze():
    global _waydroid_freeze
    from tools.actions import container_manager
    if _waydroid_freeze is None:
        _waydroid_freeze = container_manager.freeze
        container_manager.freeze = _freeze_when_done


def read_policy(uid):
    """Raises if malcontent can't be asked: the caller must not take that as "no restrictions"."""
    import gi
    gi.require_version("Malcontent", "0")
    from gi.repository import Gio, Malcontent

    manager = Malcontent.Manager.new(Gio.bus_get_sync(Gio.BusType.SYSTEM, None))
    app_filter = manager.get_app_filter(uid, Malcontent.ManagerGetValueFlags.NONE, None)
    values = app_filter.serialize().unpack()
    is_allowlist, entries = values.get("AppFilter", (False, []))
    return oculus_policy.Policy.from_filter(is_allowlist, entries, values.get("AllowUserInstallation", True))


def _android(args, command, stdin=None, timeout=60):
    attach = ["lxc-attach", "-P", tools.config.defaults["lxc"], "-n", "waydroid", "--clear-env"]
    attach += tools.helpers.lxc.android_env_attach_options(args)
    done = subprocess.run(attach + ["--"] + command, stdin=stdin or subprocess.DEVNULL, capture_output=True,
                          timeout=timeout)
    return done.stdout.decode(errors="replace") + done.stderr.decode(errors="replace")


def _load(name, default):
    try:
        with open(os.path.join(STATE, name)) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def _save(name, value):
    os.makedirs(STATE, mode=0o700, exist_ok=True)
    path = os.path.join(STATE, name)
    with open(path + ".new", "w") as f:
        json.dump(value, f)
    os.replace(path + ".new", path)


def _installed(args):
    """The packages that aren't part of Android itself. Raises rather than answer with none."""
    out = _android(args, ["/system/bin/pm", "list", "packages", "-3"])
    found = {line[8:].strip() for line in out.splitlines() if line.startswith("package:")}
    if PACKAGE not in found:
        raise RuntimeError("could not list the packages: " + out.strip()[:200])
    return found


def _list_apps(args, uid):
    """Keeps what a parent is shown: written by root from Android's own answer, so the account can't edit it."""
    out = _android(args, ["/system/bin/content", "call", "--uri", "content://" + PACKAGE, "--method", "list"])
    found = re.search(r"[{ ]apps=([A-Za-z0-9+/=]+)", out)
    if not found:
        raise RuntimeError("could not list the apps: " + out.strip()[:200])
    apps = [a for a in json.loads(base64.b64decode(found.group(1)))
            if oculus_policy.valid_package(a.get("package")) and a["package"] != PACKAGE]
    name = "apps-{}.json".format(uid)
    if apps != _load(name, None):
        _save(name, apps)


def _remove_intruders(args, policy, before, installed):
    for package in sorted(oculus_policy.intruders(policy, before, installed)):
        logging.info("Removing %s, which no parent agreed to", package)
        _android(args, ["/system/bin/pm", "uninstall", package])


def _installs(args, uid, policy, starting=False):
    """Opens installs while an approved app is waited for, and for a while after Android starts so that installed apps
    can update; removes anything else that arrives, and closes again. Returns whether installs are open."""
    done_name, window = "done-{}.json".format(uid), "window-{}.json".format(uid)
    done = set(_load(done_name, []))
    record = _load(window, None)
    installed = _installed(args)
    # Installed once is done; an approval that was withdrawn can be given again
    now = (done | installed) & policy.approved
    if now != done:
        _save(done_name, sorted(now))
    pending = policy.pending(installed, now)
    until = record["until"] if record else 0
    if starting:
        until = time.time() + UPDATE_SECONDS
    opened = bool(pending) or (policy.installs_blocked and time.time() < until)
    if opened:
        # Written before installs open, so that nothing arrives unseen
        record = {"before": record["before"] if record else sorted(installed), "until": until}
        _save(window, record)
        _control(args, "allow-installs")
    else:
        _control(args, "block-installs" if policy.installs_blocked else "allow-installs")
    if record is None:
        return opened
    if policy.installs_blocked:
        if not opened:
            installed = _installed(args)
        _remove_intruders(args, policy, record["before"], installed)
    if not opened:
        os.unlink(os.path.join(STATE, window))
    return opened


def _copy(fd):
    """Root's own copy of the caller's package: lxc-attach takes over the file it is given as input, and the caller
    could change theirs after it was looked at."""
    info = os.fstat(fd)
    # Anything else could keep the service waiting
    if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_APK:
        raise ValueError("Not an app package")
    os.makedirs(STATE, mode=0o700, exist_ok=True)
    copy = tempfile.TemporaryFile(dir=STATE)
    try:
        offset = 0
        while True:
            chunk = os.pread(fd, 1 << 20, offset)
            if not chunk:
                return copy
            offset += len(chunk)
            if offset > MAX_APK:
                raise ValueError("Not an app package")
            copy.write(chunk)
    except BaseException:
        copy.close()
        raise


def update(args, uid, fd):
    """Installs a newer version of an app that is installed already, which the restriction on installing would refuse.
    Returns "updated", or "not-installed" for the caller to treat as a new install. Raises if Android turns it down."""
    with _copy(fd) as apk:
        package = oculus_apk.apk_package(apk)
        with _busy:
            frozen = tools.helpers.lxc.status(args) == "FROZEN"
            if frozen:
                tools.helpers.lxc.unfreeze(args)
            try:
                before = _installed(args)
                if package not in before or package == PACKAGE:
                    return "not-installed"
                policy = read_policy(uid)
                apk.flush()
                size = os.fstat(apk.fileno()).st_size
                # pm reads the descriptor itself, from wherever it stands
                os.lseek(apk.fileno(), 0, os.SEEK_SET)
                _control(args, "allow-installs")
                try:
                    out = _android(args, ["/system/bin/pm", "install", "-r", "-S", str(size)], apk, 600)
                finally:
                    # An open window keeps them open; its own look removes what shouldn't have come
                    if policy.installs_blocked and not os.path.exists(os.path.join(STATE, "window-{}.json".format(uid))):
                        _control(args, "block-installs")
                        _remove_intruders(args, policy, before, _installed(args))
                if "Success" not in out:
                    raise ValueError("Android didn't install the update: " + out.strip()[:200])
                return "updated"
            finally:
                if frozen:
                    tools.helpers.lxc.freeze(args)


def _web_filtered(uid):
    import gi
    gi.require_version("Malcontent", "0")
    from gi.repository import Gio, Malcontent

    manager = Malcontent.Manager.new(Gio.bus_get_sync(Gio.BusType.SYSTEM, None))
    return manager.get_web_filter(uid, Malcontent.ManagerGetValueFlags.NONE, None).is_enabled()


def _unfilter():
    global _forwarder
    if _forwarder is None:
        # Also what a service that was killed left behind
        subprocess.run(["nft", "delete", "table", "inet", "oculus_android"], capture_output=True, timeout=30)
        return
    subprocess.run(["nft", "delete", "table", "inet", "oculus_android"], capture_output=True, timeout=30)
    _forwarder.terminate()
    try:
        _forwarder.wait(timeout=5)
    except subprocess.TimeoutExpired:
        _forwarder.kill()
    _forwarder = None


def _start_forwarder(uid):
    """A child of the service rather than a unit of its own, which SELinux wouldn't let the service start."""
    global _forwarder
    if _forwarder is not None and _forwarder.poll() is None:
        return
    account = pwd.getpwuid(uid)
    started = subprocess.Popen(["/usr/bin/python3", "-I", DNS, DNS_ADDRESS, str(DNS_PORT)], user=uid,
                               group=account.pw_gid, extra_groups=[], env={}, cwd="/",
                               stdin=subprocess.DEVNULL, stdout=subprocess.PIPE)
    # It says so once it listens; if it can't, the line never comes
    ready = select.select([started.stdout], [], [], 10)[0] and started.stdout.readline() == b"ready\n"
    if not ready:
        started.kill()
        started.wait()
        raise RuntimeError("the DNS forwarder did not start")
    _forwarder = started


def _filter_web(uid):
    """Android looks names up through waydroid0, outside malcontent's per-account lookups: its lookups are sent to a
    forwarder running as the account, so that the account's block lists and safe search apply."""
    if not _web_filtered(uid):
        _unfilter()
        return
    _start_forwarder(uid)
    # Replaced as a whole. DNS over TLS is refused so that Android's "automatic" private DNS falls back
    rules = """table inet oculus_android
delete table inet oculus_android
table inet oculus_android {{
    chain lookups {{
        type nat hook prerouting priority dstnat - 5;
        iifname "waydroid0" meta l4proto {{ tcp, udp }} th dport 53 redirect to :{port}
    }}
    chain input {{
        type filter hook input priority filter - 5;
        iifname "waydroid0" tcp dport 853 reject with tcp reset
    }}
    chain forward {{
        type filter hook forward priority filter - 5;
        iifname "waydroid0" meta l4proto {{ tcp, udp }} th dport 853 reject
    }}
}}
""".format(port=DNS_PORT)
    done = subprocess.run(["nft", "-f", "-"], input=rules.encode(), capture_output=True, timeout=30)
    if done.returncode != 0:
        raise RuntimeError("nft refused the rules: " + done.stderr.decode(errors="replace").strip()[:300])


def _control(args, method, package=None):
    command = ["/system/bin/content", "call", "--uri", "content://" + PACKAGE, "--method", method]
    if package:
        command += ["--arg", package]
    out = _android(args, command)
    if "Result:" not in out:
        raise RuntimeError("device manager did not do {}: {}".format(method, out.strip()[:200]))


def _provision(args, uid):
    """Installs the device manager and makes it owner; reinstalls it when the system brings a newer one."""
    with open(APK, "rb") as apk:
        digest = hashlib.sha256(apk.read()).hexdigest()
    path = os.path.join(STATE, "manager-{}".format(uid))
    try:
        with open(path) as f:
            installed = f.read()
    except OSError:
        installed = ""
    owner = PACKAGE in _android(args, ["/system/bin/dpm", "list-owners"])
    # Each app in a window of its own, so that the desktop knows which one is in use
    _android(args, ["/system/bin/setprop", "persist.waydroid.multi_windows", "true"])
    if owner and installed == digest:
        return
    # From standard input: nothing is written to the account's data folder, which the account can rearrange
    with open(APK, "rb") as apk:
        out = _android(args, ["/system/bin/pm", "install", "-r", "-S", str(os.fstat(apk.fileno()).st_size)], apk)
    if "Success" not in out and not owner:
        raise RuntimeError("could not install the device manager: " + out.strip()[:200])
    if "Success" not in out:
        # The installed one still enforces; a restriction on installing doesn't stop root
        logging.error("Could not update the device manager: %s", out.strip()[:200])
        return
    if not owner:
        out = _android(args, ["/system/bin/dpm", "set-device-owner", PACKAGE + "/.Admin"])
        if "Success" not in out:
            raise RuntimeError("could not make it device owner: " + out.strip()[:200])
    os.makedirs(STATE, mode=0o700, exist_ok=True)
    with open(path, "w") as f:
        f.write(digest)


def apply(args, uid, policy, starting=False):
    with _busy:
        _apply(args, uid, policy, starting)


def _apply(args, uid, policy, starting):
    frozen = tools.helpers.lxc.status(args) == "FROZEN"
    if frozen:
        tools.helpers.lxc.unfreeze(args)
    try:
        _provision(args, uid)
        name = "suspended-{}.json".format(uid)
        suspended = _load(name, [])
        # Remember before suspending, so a half-applied policy can still be undone
        _save(name, sorted(set(suspended) | policy.blocked))
        window = _installs(args, uid, policy, starting)
        for method, package in oculus_policy.changes(policy, suspended, window):
            _control(args, method, package)
        _filter_web(uid)
        _control(args, "lock-network" if _web_filtered(uid) else "unlock-network")
        _list_apps(args, uid)
    finally:
        if frozen:
            tools.helpers.lxc.freeze(args)


def _enforce(args, uid, starting=False):
    try:
        policy = read_policy(uid)
    except Exception:
        logging.exception("Could not read parental controls")
        _stop(args)
        return
    try:
        apply(args, uid, policy, starting)
    except Exception:
        logging.exception("Could not apply parental controls")
        try:
            filtered = _web_filtered(uid)
        except Exception:
            filtered = True
        if policy.restricted or filtered:
            _stop(args)


def _stop(args):
    from tools.actions import container_manager
    logging.error("Stopping Android: this account's restrictions can't be applied")
    container_manager.stop(args)


def _keyboard_default(args):
    """Android thinks a physical keyboard is attached, but is set to show its own on-screen one as well. That is turned
    off the first time Android starts; from then on the setting is the user's."""
    def settings(*command):
        return _android(args, ["/system/bin/settings"] + list(command)).strip()

    try:
        # The mark is in Android's settings, so it goes when Android's data is erased
        if settings("get", "secure", "oculus_keyboard_default") != "null":
            return
        settings("put", "secure", "show_ime_with_hard_keyboard", "0")
        if settings("get", "secure", "show_ime_with_hard_keyboard") == "0":
            settings("put", "secure", "oculus_keyboard_default", "1")
    except (OSError, subprocess.TimeoutExpired) as e:
        logging.warning("The on-screen keyboard setting was not changed: {}".format(e))


def _refresh_folders(uid):
    """Folders shared before Android started are invisible to its apps until mounted again."""
    from gi.repository import Gio

    def done(bus, result):
        try:
            bus.call_finish(result)
        except GLib.Error as e:
            logging.warning("Shared folders were not mounted again: {}".format(e.message))

    Gio.bus_get_sync(Gio.BusType.SYSTEM, None).call(
        "com.oculusdesktop.AppServices", "/com/oculusdesktop/AppServices", "com.oculusdesktop.AppServices",
        "RefreshMounts",
        GLib.Variant("(u)", (uid,)), None, Gio.DBusCallFlags.NONE, 120000, None, done)


def start(args, session):
    """Called once the container runs: applies the policy when Android is up, and again when it changes."""
    global _manager, _watch
    import gi
    gi.require_version("Malcontent", "0")
    from gi.repository import Gio, Malcontent

    uid = int(session["user_id"])
    stop()
    _guard_freeze()

    def changed(manager, changed_uid):
        if changed_uid == uid:
            _enforce(args, uid)

    _manager = Malcontent.Manager.new(Gio.bus_get_sync(Gio.BusType.SYSTEM, None))
    _manager.connect("app-filter-changed", changed)
    _manager.connect("web-filter-changed", changed)
    waited = [0]

    def booted():
        global _watch
        waited[0] += 2
        up = tools.helpers.lxc.status(args) == "RUNNING" and \
            _android(args, ["/system/bin/getprop", "sys.boot_completed"]).strip() == "1"
        if not up and waited[0] < BOOT_SECONDS:
            return True
        _watch = 0
        if up:
            _keyboard_default(args)
        _enforce(args, uid, True)
        _keep_watching(args, uid)
        _refresh_folders(uid)
        return False

    _watch = GLib.timeout_add_seconds(2, booted)


def _keep_watching(args, uid):
    global _ticker
    ticks = [0]

    def tick():
        ticks[0] += 1
        # Not waited for: whoever holds it is already looking after Android
        if not _busy.acquire(blocking=False):
            return True
        try:
            if tools.helpers.lxc.status(args) != "RUNNING":
                return True
            if os.path.exists(os.path.join(STATE, "window-{}.json".format(uid))):
                _installs(args, uid, read_policy(uid))
            if _forwarder is not None and _forwarder.poll() is not None:
                _filter_web(uid)
            if ticks[0] % LIST_TICKS == 0:
                _list_apps(args, uid)
        except Exception:
            logging.exception("Could not look after installs")
            _enforce(args, uid)
        finally:
            _busy.release()
        return True

    _ticker = GLib.timeout_add_seconds(TICK, tick)


def stop():
    global _manager, _watch, _ticker
    if _ticker:
        GLib.source_remove(_ticker)
        _ticker = 0
    _unfilter()
    if _watch:
        GLib.source_remove(_watch)
        _watch = 0
    _manager = None
