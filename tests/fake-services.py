#!/usr/bin/env python3
"""Stand-ins for the two services on a private session bus. Argument: the variant ("" for not set up)."""
import os
import sys
from gi.repository import Gio, GLib

VARIANT = sys.argv[1]
NODE = Gio.DBusNodeInfo.new_for_xml("""<node>
 <interface name="com.oculusdesktop.Android1"><property name="Variant" type="s" access="read"/>
  <method name="ListFolders"><arg type="a(ss)" direction="out"/></method></interface>
 <interface name="com.oculusdesktop.AndroidBridge">
  <method name="StartSession"/>
  <method name="ListApps"><arg type="a(ss)" direction="out"/></method>
  <method name="InstallApk"><arg type="h" direction="in"/></method>
  <method name="CanAsk"><arg type="b" direction="out"/></method>
 </interface></node>""")


APPS = [("org.lineageos.jelly", "Browser"), ("com.android.calculator2", "Calculator")]


def call(connection, sender, path, interface, method, parameters, invocation):
    if method == "ListApps":
        invocation.return_value(GLib.Variant("(a(ss))", (APPS,)))
    elif method == "ListFolders":
        invocation.return_value(GLib.Variant("(a(ss))", ([("Pictures", "/home/ada/Pictures")],)))
    elif method == "CanAsk":
        invocation.return_value(GLib.Variant("(b)", (False,)))
    elif method == "InstallApk":
        fd = invocation.get_message().get_unix_fd_list().get(parameters.unpack()[0])
        with os.fdopen(fd, "rb") as apk:
            content = apk.read()
        print("installed", content, flush=True)
        # The fixture's packages hold their app's name
        APPS.append(("org.example." + content.decode().split()[0], content.decode()))
        invocation.return_value(None)
    else:
        invocation.return_value(None)


bus = Gio.bus_get_sync(Gio.BusType.SESSION)
for interface, path, name in ((NODE.interfaces[0], "/com/oculusdesktop/Android1",
                               "com.oculusdesktop.Services.com.oculusdesktop.Android.setup"),
                              (NODE.interfaces[1], "/com/oculusdesktop/AndroidBridge",
                               "com.oculusdesktop.AndroidBridge")):
    bus.register_object(path, interface, call, lambda *a: GLib.Variant("s", VARIANT), None)
    Gio.bus_own_name_on_connection(bus, name, Gio.BusNameOwnerFlags.NONE, None, None)
GLib.MainLoop().run()
