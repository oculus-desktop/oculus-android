/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

namespace OculusAndroid {
    public int main (string[] args) {
        var loop = new MainLoop ();
        int status = 0;
        Bus.own_name (BusType.SESSION, "com.oculusdesktop.AndroidBridge", BusNameOwnerFlags.NONE,
            (connection) => {
                try {
                    connection.register_object ("/com/oculusdesktop/AndroidBridge", new Bridge (connection));
                } catch (IOError e) {
                    critical ("Registering: %s", e.message);
                    status = 1;
                    loop.quit ();
                }
            },
            null,
            () => {
                status = 1;
                loop.quit ();
            });
        loop.run ();
        return status;
    }
}
