/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public class OculusAndroid.Application : Gtk.Application {
    public Application () {
        Object (application_id: "com.oculusdesktop.Android", flags: ApplicationFlags.HANDLES_OPEN);
    }

    protected override void startup () {
        base.startup ();
        Granite.init ();

        var quit_action = new SimpleAction ("quit", null);
        quit_action.activate.connect (() => quit ());
        add_action (quit_action);
        set_accels_for_action ("app.quit", { "<Control>q" });
        set_accels_for_action ("window.close", { "<Control>w" });
    }

    protected override void activate () {
        window ().present ();
    }

    /* Opening an .apk file */
    protected override void open (File[] files, string hint) {
        var main = window ();
        main.present ();
        main.offer_install (files[0]);
    }

    private MainWindow window () {
        return (active_window as MainWindow) ?? new MainWindow (this);
    }

    public static int main (string[] args) {
        return new Application ().run (args);
    }
}
