/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* Who the session bridge lets in. It is served on a private bus, and this test is not the Android app: it must be
 * turned away from everything before anything is done. */

using OculusAndroid;

private DBusConnection connection;
/* Kept until the process ends: letting go of it would wait for connections that are never dropped */
private TestDBus? test_bus = null;

/* A stand-in for /proc, holding one process */
private string? proc_dir = null;

private void proc_up (void* fixture) {
    try {
        proc_dir = DirUtils.make_tmp ("caller-XXXXXX");
    } catch (FileError e) {
        error ("%s", e.message);
    }
}

private void proc_down (void* fixture) {
    // GLib also calls this for a case that a filtered run leaves out, which was never set up
    if (proc_dir == null) {
        return;
    }
    var process = Path.build_filename (proc_dir, "42", "root");
    FileUtils.unlink (Path.build_filename (process, ".flatpak-info"));
    DirUtils.remove (process);
    DirUtils.remove (Path.get_dirname (process));
    DirUtils.remove (proc_dir);
    proc_dir = null;
}

private void test_caller_files () {
    try {
        unowned var dir = proc_dir;
        var process = Path.build_filename (dir, "42", "root");
        DirUtils.create_with_parents (process, 0700);
        var info = Path.build_filename (process, ".flatpak-info");
        assert_null (CallerInfo.app_id_of_pid (42, dir));
        FileUtils.set_contents (info, "[Application]\nname=com.oculusdesktop.Android\n");
        assert_cmpstr (CallerInfo.app_id_of_pid (42, dir), CompareOperator.EQ, "com.oculusdesktop.Android");
        foreach (unowned var bad in new string[] { "[Application]\nname=not an id\n", "[Instance]\nname=a.b.c\n", "x" }) {
            FileUtils.set_contents (info, bad);
            assert_null (CallerInfo.app_id_of_pid (42, dir));
        }
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private void denied (string method, Variant? arguments, UnixFDList? files = null) {
    var loop = new MainLoop ();
    AsyncResult? result = null;
    connection.call_with_unix_fd_list.begin (
        connection.unique_name, "/com/oculusdesktop/AndroidBridge", "com.oculusdesktop.AndroidBridge", method,
        arguments, null, DBusCallFlags.NONE, -1, files, null, (object, res) => {
            result = res;
            loop.quit ();
        });
    loop.run ();
    try {
        UnixFDList unused;
        connection.call_with_unix_fd_list.end (result, out unused);
        error ("%s was let through", method);
    } catch (Error e) {
        if (!(e is DBusError.ACCESS_DENIED)) {
            error ("%s: %s", method, e.message);
        }
    }
}

private void test_others_are_turned_away () {
    foreach (unowned var method in new string[] { "StartSession", "StopSession", "ListApps", "CanAsk" }) {
        denied (method, null);
    }
    foreach (unowned var method in new string[] { "Launch", "Uninstall", "OpenPlayStore" }) {
        denied (method, new Variant ("(s)", "org.example.app"));
    }
    denied ("HostPath", new Variant ("(s)", "/run/user/1000/doc/abc/Pictures"));
    denied ("AskToInstall", new Variant ("(ss)", "org.example.app", "An App"));
    try {
        var files = new UnixFDList ();
        var fd = Posix.open ("/dev/null", Posix.O_RDONLY);
        var handle = files.append (fd);
        Posix.close (fd);
        denied ("InstallApk", new Variant ("(h)", handle), files);
    } catch (Error e) {
        error ("%s", e.message);
    }
}

public int main (string[] args) {
    Test.init (ref args);
    var suite = new TestSuite ("caller");
    suite.add (new TestCase ("files", proc_up, (fixture) => test_caller_files (), proc_down));
    TestSuite.get_root ().add_suite ((owned) suite);

    // The package build may have no bus to start
    if (Environment.find_program_in_path ("dbus-daemon") != null) {
        test_bus = new TestDBus (TestDBusFlags.NONE);
        test_bus.up ();
        try {
            connection = Bus.get_sync (BusType.SESSION);
            connection.exit_on_close = false;
            connection.register_object ("/com/oculusdesktop/AndroidBridge", new Bridge (connection));
        } catch (Error e) {
            error ("%s", e.message);
        }
        Test.add_func ("/bridge/others-are-turned-away", test_others_are_turned_away);
    }

    var status = Test.run ();
    if (test_bus != null) {
        test_bus.stop ();
    }
    return status;
}
