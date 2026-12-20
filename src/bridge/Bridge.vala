/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The sandbox bridge (docs/adr/0016-sandbox-bridges.md) of the Android app: a few fixed things `waydroid` does for
 * the account, and nothing else. Parental controls are enforced by waydroid itself, below this. */
[DBus (name = "com.oculusdesktop.AndroidBridge")]
public class OculusAndroid.Bridge : Object {
    private const string APP_ID = "com.oculusdesktop.Android";
    private const string WAYDROID = "/usr/bin/waydroid";
    private const int64 MAX_APK = 2LL * 1024 * 1024 * 1024;

    private DBusConnection connection;

    internal Bridge (DBusConnection connection) {
        this.connection = connection;
    }

    private async void check (BusName sender) throws Error {
        if ((yield CallerInfo.app_id (connection, sender)) != APP_ID) {
            throw new DBusError.ACCESS_DENIED ("Only the Android app can use this");
        }
    }

    private static void check_package (string package) throws Error {
        if (!Packages.valid (package)) {
            throw new DBusError.INVALID_ARGS ("Not a package name");
        }
    }

    /* waydroid reports most failures on standard error and still exits 0 */
    private static async string waydroid (string[] arguments) throws Error {
        string[] argv = { WAYDROID };
        foreach (unowned var argument in arguments) {
            argv += argument;
        }
        var process = new Subprocess.newv (argv, SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_MERGE);
        string output;
        yield process.communicate_utf8_async (null, null, out output, null);
        foreach (unowned var line in output.split ("\n")) {
            var at = line.index_of ("ERROR: ");
            if (at >= 0) {
                throw new DBusError.FAILED (line.substring (at + 7));
            }
            if ("WayDroid session is stopped" in line) {
                throw new DBusError.FAILED ("Android isn't running");
            }
        }
        if (!process.get_successful ()) {
            throw new DBusError.FAILED ("Android could not do that");
        }
        return output;
    }

    public async void start_session (BusName sender) throws Error {
        yield check (sender);
        // It runs as long as the session does, so it is not waited for
        new Subprocess.newv ({ "/usr/bin/systemd-run", "--user", "--collect", "--quiet",
                               "--unit=oculus-android-session", WAYDROID, "session", "start" }, SubprocessFlags.NONE);
    }

    public async void stop_session (BusName sender) throws Error {
        yield check (sender);
        yield waydroid ({ "session", "stop" });
    }

    /* Pairs of package and name */
    public async Packages.App[] list_apps (BusName sender) throws Error {
        yield check (sender);
        return Packages.parse_list (yield waydroid ({ "app", "list" }));
    }

    public async void launch (string package, BusName sender) throws Error {
        yield check (sender);
        check_package (package);
        yield waydroid ({ "app", "launch", package });
    }

    public async void uninstall (string package, BusName sender) throws Error {
        yield check (sender);
        check_package (package);
        yield waydroid ({ "app", "remove", package });
    }

    /* Opens the app's page in the Play Store inside Android; installing it is the user's press of a button there */
    public async void open_play_store (string package, BusName sender) throws Error {
        yield check (sender);
        check_package (package);
        yield waydroid ({ "app", "intent", "android.intent.action.VIEW", "market://details?id=" + package });
    }

    /* Where a folder the person picked really is. Only what the file chooser handed to the sandbox is accepted, so the
     * app can't name a folder nobody chose. */
    private async string real_path (string path) throws Error {
        var documents = Path.build_filename (Environment.get_user_runtime_dir (), "doc") + "/";
        if (!path.has_prefix (documents)) {
            throw new DBusError.INVALID_ARGS ("Choose the folder with the file chooser");
        }
        var parts = path.substring (documents.length).split ("/");
        if (parts.length != 2) {
            throw new DBusError.INVALID_ARGS ("Choose the folder with the file chooser");
        }
        var reply = yield (yield Bus.get (BusType.SESSION)).call (
            "org.freedesktop.portal.Documents", "/org/freedesktop/portal/documents",
            "org.freedesktop.portal.Documents", "GetHostPaths",
            new Variant ("(@as)", new Variant.strv ({ parts[0] })), new VariantType ("(a{say})"),
            DBusCallFlags.NONE, -1);
        var found = reply.get_child_value (0).lookup_value (parts[0], VariantType.BYTESTRING);
        if (found == null) {
            throw new DBusError.FAILED ("That folder can't be shared");
        }
        return found.get_bytestring ();
    }

    /* The app asks its setup service to share what the person picked, by where it is on the host */
    public async string host_path (string path, BusName sender) throws Error {
        yield check (sender);
        return yield real_path (path);
    }

    /* Whether this account has a parent who can be asked */
    public async bool can_ask (BusName sender) throws Error {
        yield check (sender);
        try {
            var reply = yield (yield family ()).call (
                "com.oculusdesktop.Family1", "/com/oculusdesktop/Family1", "com.oculusdesktop.Family1", "CanAsk",
                null, new VariantType ("(b)"), DBusCallFlags.NONE, -1);
            return reply.get_child_value (0).get_boolean ();
        } catch (Error e) {
            debug ("No family service: %s", e.message);
            return false;
        }
    }

    /* Asks a parent to allow installing an app; the family service tells the account what they answered */
    public async void ask_to_install (string package, string name, BusName sender) throws Error {
        yield check (sender);
        check_package (package);
        yield (yield family ()).call (
            "com.oculusdesktop.Family1", "/com/oculusdesktop/Family1", "com.oculusdesktop.Family1",
            "AskAndroidInstall", new Variant ("(ss)", package, name), null, DBusCallFlags.NONE, -1);
    }

    private static async DBusConnection family () throws Error {
        return yield Bus.get (BusType.SYSTEM);
    }

    /* The APK is handed over open: the sandbox's paths mean nothing here */
    public async void install_apk (UnixInputStream apk, BusName sender) throws Error {
        yield check (sender);
        FileIOStream copy;
        var file = File.new_tmp ("oculus-android-XXXXXX.apk", out copy);
        try {
            var target = copy.output_stream;
            int64 total = 0;
            while (true) {
                var chunk = yield apk.read_bytes_async (1 << 20);
                if (chunk.get_size () == 0) {
                    break;
                }
                total += chunk.get_size ();
                if (total > MAX_APK) {
                    throw new DBusError.LIMITS_EXCEEDED ("The package is too large");
                }
                size_t written;
                yield target.write_all_async (chunk.get_data (), Priority.DEFAULT, null, out written);
            }
            yield copy.close_async ();
            yield waydroid ({ "app", "install", file.get_path () });
        } finally {
            FileUtils.unlink (file.get_path ());
        }
    }
}
