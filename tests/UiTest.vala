/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The app's window driven like a person would: stand-ins for the two services on a private bus, and a repository
 * signed with a throwaway key served on this computer. Nothing reaches Android, the computer's services or F-Droid. */

using OculusAndroid;

[DBus (name = "com.oculusdesktop.Android1")]
public class FakeSystem : Object {
    public string variant { owned get; internal set; default = ""; }
    public signal void progress (uint percent);

    internal string[] calls = {};
    internal string? failure = null;
    internal DBusConnection bus;

    internal void change_variant (string value) {
        variant = value;
        var changed = new VariantBuilder (new VariantType ("a{sv}"));
        changed.add ("{sv}", "Variant", new Variant.string (value));
        try {
            bus.emit_signal (null, "/com/oculusdesktop/Android1", "org.freedesktop.DBus.Properties",
                             "PropertiesChanged", new Variant ("(sa{sv}as)", "com.oculusdesktop.Android1", changed,
                                                               null));
        } catch (Error e) {
            error ("%s", e.message);
        }
    }

    private void fail () throws Error {
        if (failure != null) {
            throw new IOError.FAILED (failure);
        }
    }

    public void enable (string variant) throws Error {
        calls += "enable " + variant;
        fail ();
        change_variant (variant);
    }

    public void disable () throws Error {
        calls += "disable";
        fail ();
        change_variant ("");
    }

    public void reset () throws Error {
        calls += "reset";
        fail ();
        change_variant ("");
    }

    public void share_folder (string path) throws Error {
        calls += "share " + path;
    }

    internal string[] folders = { "Music", "Pictures" };

    public void unshare_folder (string name) throws Error {
        calls += "unshare " + name;
        fail ();
        string[] left = {};
        foreach (unowned var folder in folders) {
            if (folder != name) {
                left += folder;
            }
        }
        folders = left;
    }

    public Packages.Folder[] list_folders () throws Error {
        Packages.Folder[] found = {};
        foreach (unowned var name in folders) {
            found += Packages.Folder () { name = name, path = "/home/someone/" + name };
        }
        return found;
    }
}

[DBus (name = "com.oculusdesktop.AndroidBridge")]
public class FakeSession : Object {
    internal string[] calls = {};
    internal HashTable<string, string> failures = new HashTable<string, string> (str_hash, str_equal);
    internal bool parent = false;
    /* What `waydroid app list` would give */
    internal string[] packages = {};
    internal string[] names = {};
    /* The package an installed file turns into, or empty when Android turns it down without a word */
    internal string becomes = "";
    internal string received = "";

    internal void add (string package, string name) {
        packages += package;
        names += name;
    }

    internal void clear () {
        packages = {};
        names = {};
    }

    private void call (string name, string argument = "") throws Error {
        calls += argument == "" ? name : name + " " + argument;
        var failure = failures[name];
        if (failure != null) {
            throw new IOError.FAILED (failure);
        }
    }

    public void start_session () throws Error {
        call ("start");
    }

    public void stop_session () throws Error {
        call ("stop");
    }

    public Packages.App[] list_apps () throws Error {
        call ("list");
        Packages.App[] apps = {};
        for (int i = 0; i < packages.length; i++) {
            apps += Packages.App () { package = packages[i], name = names[i] };
        }
        return apps;
    }

    public void launch (string package) throws Error {
        call ("launch", package);
    }

    public void uninstall (string package) throws Error {
        call ("uninstall", package);
        string[] left_packages = {};
        string[] left_names = {};
        for (int i = 0; i < packages.length; i++) {
            if (packages[i] != package) {
                left_packages += packages[i];
                left_names += names[i];
            }
        }
        packages = left_packages;
        names = left_names;
    }

    public void open_play_store (string package) throws Error {
        call ("play", package);
    }

    public void install_apk (UnixInputStream apk) throws Error {
        var data = new uint8[4096];
        size_t length;
        apk.read_all (data[0:4095], out length);
        received = (string) data;
        call ("install");
        if (becomes != "") {
            add (becomes, "Installed App");
        }
    }

    public string host_path (string path) throws Error {
        return path;
    }

    public bool can_ask () throws Error {
        call ("can-ask");
        return parent;
    }

    public void ask_to_install (string package, string name) throws Error {
        call ("ask", package + " " + name);
    }
}

/* Kept until the process ends: letting go of it would wait for connections that are never dropped */
private TestDBus? test_bus = null;
private Gtk.Application app;
private MainWindow? window;
private DBusConnection connection;
private FakeSystem? host;
private FakeSession session;
private uint host_id;
private uint session_id;
private string root;
private string fixture;
private string url;
private string fingerprint;

private delegate bool Condition ();

private void wait_until (owned Condition condition, string what) {
    var deadline = get_monotonic_time () + 20 * TimeSpan.SECOND;
    while (!condition ()) {
        if (get_monotonic_time () > deadline) {
            error ("Timed out: %s", what);
        }
        if (!MainContext.default ().iteration (false)) {
            Thread.usleep (2000);
        }
    }
}

private void settle () {
    var deadline = get_monotonic_time () + 200 * TimeSpan.MILLISECOND;
    wait_until (() => get_monotonic_time () > deadline, "settling");
}

private void collect (Gtk.Widget widget, Type type, GenericArray<Gtk.Widget> found) {
    if (widget.get_type ().is_a (type)) {
        found.add (widget);
    }
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        collect (child, type, found);
    }
}

private GenericArray<Gtk.Widget> all (Gtk.Widget from, Type type) {
    var found = new GenericArray<Gtk.Widget> ();
    collect (from, type, found);
    return found;
}

private bool shows (Gtk.Widget from, string text) {
    var labels = all (from, typeof (Gtk.Label));
    foreach (unowned var widget in labels.data) {
        if (((Gtk.Label) widget).label.contains (text) && widget.get_mapped ()) {
            return true;
        }
    }
    return false;
}

/* The buttons shown with this label, which may be the label of the button or one inside it */
private GenericArray<Gtk.Button> buttons (Gtk.Widget from, string label) {
    var found = new GenericArray<Gtk.Button> ();
    var candidates = all (from, typeof (Gtk.Button));
    foreach (unowned var widget in candidates.data) {
        var button = (Gtk.Button) widget;
        if (!button.get_mapped ()) {
            continue;
        }
        var matches = button.label == label;
        if (button.label == null) {
            var inside = all (button, typeof (Gtk.Label));
            foreach (unowned var child in inside.data) {
                matches = matches || ((Gtk.Label) child).label == label;
            }
        }
        if (matches) {
            found.add (button);
        }
    }
    return found;
}

private void press (Gtk.Widget from, string label, int which = 0) {
    wait_until (() => buttons (from, label).length > which, "the button " + label);
    var found = buttons (from, label);
    assert_true (found[which].sensitive);
    found[which].clicked ();
}

private Gtk.Stack stack_with (string page) {
    var stacks = all (window, typeof (Gtk.Stack));
    foreach (unowned var widget in stacks.data) {
        var stack = (Gtk.Stack) widget;
        if (stack.get_child_by_name (page) != null) {
            return stack;
        }
    }
    error ("No page %s", page);
}

private bool on (string page) {
    return stack_with ("setup").visible_child_name == page;
}

private void reach (string page) {
    wait_until (() => on (page), "the page " + page);
}

private Granite.MessageDialog? dialog () {
    foreach (unowned var toplevel in Gtk.Window.list_toplevels ()) {
        if (toplevel is Granite.MessageDialog && toplevel.visible) {
            return (Granite.MessageDialog) toplevel;
        }
    }
    return null;
}

private Granite.MessageDialog asked (string title) {
    wait_until (() => dialog () != null, "the dialog " + title);
    var found = dialog ();
    assert_true (title in found.primary_text);
    return found;
}

private void answer (Gtk.ResponseType response) {
    dialog ().response (response);
    assert_true (dialog () == null);
}

private string toast () {
    var toasts = all (window, typeof (Granite.Toast));
    return ((Granite.Toast) toasts[0]).title;
}

private void said (string text) {
    wait_until (() => toast () == text, "the message " + text + ", not " + toast ());
}

private bool called (string[] calls, string call) {
    return call in calls;
}

private void open_window (Fdroid.Repo? repo = null) {
    if (window != null) {
        window.destroy ();
    }
    window = new MainWindow (app, repo);
    window.present ();
}

private string apk_file (string name, string content) {
    var path = Path.build_filename (root, name);
    try {
        FileUtils.set_contents (path, content);
    } catch (FileError e) {
        error ("%s", e.message);
    }
    return path;
}

/* Every case starts with nothing downloaded or on record, and stand-ins that have heard nothing and hold what a
 * computer not yet set up holds */
private void ui_up (void* fixture) {
    foreach (unowned var name in new string[] { "data", "config", "xdg-cache", "cache", "empty-cache" }) {
        var file = File.new_for_path (Path.build_filename (root, name));
        if (file.query_exists ()) {
            delete_tree (file);
        }
    }

    host = new FakeSystem ();
    host.bus = connection;
    session = new FakeSession ();
    session.add ("org.lineageos.jelly", "Browser");
    session.add ("com.android.calculator2", "Calculator");
    try {
        host_id = connection.register_object ("/com/oculusdesktop/Android1", host);
        session_id = connection.register_object ("/com/oculusdesktop/AndroidBridge", session);
        own (connection, "com.oculusdesktop.Services.com.oculusdesktop.Android.setup");
        own (connection, "com.oculusdesktop.AndroidBridge");
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private void ui_down (void* fixture) {
    // GLib also calls this for a case that a filtered run leaves out, which was never set up
    if (host == null) {
        return;
    }

    Gtk.Window[] open = {};
    foreach (unowned var toplevel in Gtk.Window.list_toplevels ()) {
        open += toplevel;
    }
    foreach (unowned var toplevel in open) {
        toplevel.destroy ();
    }
    window = null;
    // What the window had under way ends before its services go
    settle ();
    connection.unregister_object (host_id);
    connection.unregister_object (session_id);
    host = null;
}

/* Set up with Google apps, as ui_up otherwise */
private void gapps_up (void* fixture) {
    ui_up (fixture);
    host.change_variant ("Gapps");
}

/* And the window open on the list of installed apps */
private void apps_up (void* fixture) {
    gapps_up (fixture);
    open_window ();
    reach ("apps");
    wait_until (() => shows (window, "Calculator"), "the installed apps");
}

/* The store open, its list fetched */
private void store_up (void* fixture) {
    gapps_up (fixture);
    open_window (new Fdroid.Repo (url, fingerprint, root + "/cache"));
    reach ("apps");
    window.show_store ();
    wait_until (() => row_button ("Notes") != null, "the list");
}

private void test_setup () {
    open_window ();
    reach ("setup");
    // A file opened before Android is there waits for it
    window.offer_install (File.new_for_path (apk_file ("early.apk", "early")));
    assert_true (dialog () == null);

    host.failure = "Not enough room on the disk";
    press (window, "Set Up");
    var failed = asked ("Android Couldn't Be Set Up");
    reach ("setup");
    var expander = (Gtk.Expander) all (failed, typeof (Gtk.Expander))[0];
    expander.expanded = true;
    wait_until (() => shows (failed, "Not enough room on the disk"), "the details");
    answer (Gtk.ResponseType.CLOSE);
    assert_true (called (host.calls, "enable Vanilla"));

    host.failure = null;
    var choices = all (window, typeof (Gtk.CheckButton));
    ((Gtk.CheckButton) choices[1]).active = true;
    press (window, "Set Up");
    reach ("apps");
    assert_true (called (host.calls, "enable Gapps"));
    assert_true (called (session.calls, "start"));
    assert_true (shows (window, "Browser"));
    assert_true (shows (window, "org.lineageos.jelly"));
    // Google apps bring the Play Store with them
    assert_cmpuint (buttons (window, "Get from Google Play…").length, CompareOperator.EQ, 1);
    // The waiting file is asked about now
    asked ("early.apk");
    answer (Gtk.ResponseType.CANCEL);
    assert_false (called (session.calls, "install"));
}

private void test_download_progress () {
    var bar = (Gtk.ProgressBar) all (window, typeof (Gtk.ProgressBar))[0];
    // Only the busy page shows how far a download is
    host.progress (25);
    settle ();
    assert_false (bar.visible);
    var stack = stack_with ("setup");
    stack.visible_child_name = "busy";
    host.progress (50);
    wait_until (() => bar.visible, "the progress bar");
    assert_cmpfloat (bar.fraction, CompareOperator.EQ, 0.5);
    stack.visible_child_name = "apps";
}

private void test_installed_apps () {
    press (window, "Open");
    wait_until (() => called (session.calls, "launch org.lineageos.jelly"), "the launch");

    session.failures["launch"] = "Android isn't running";
    press (window, "Open", 1);
    said ("Android isn't running");
    session.failures.remove ("launch");

    var remove = all (window, typeof (Gtk.Button));
    Gtk.Button? trash = null;
    foreach (unowned var widget in remove.data) {
        if (widget.tooltip_text == "Uninstall Calculator") {
            trash = (Gtk.Button) widget;
        }
    }
    trash.clicked ();
    asked ("Uninstall Calculator?");
    answer (Gtk.ResponseType.CANCEL);
    assert_false (called (session.calls, "uninstall com.android.calculator2"));
    trash.clicked ();
    asked ("Uninstall Calculator?");
    answer (Gtk.ResponseType.ACCEPT);
    wait_until (() => !shows (window, "Calculator"), "the list without it");
    assert_true (called (session.calls, "uninstall com.android.calculator2"));
    assert_true (shows (window, "Browser"));
}

private void test_apk_files () {
    session.becomes = "org.example.opened";
    window.offer_install (File.new_for_path (apk_file ("good.apk", "a good package")));
    asked ("good.apk");
    answer (Gtk.ResponseType.ACCEPT);
    said ("Installed");
    assert_cmpstr (session.received, CompareOperator.EQ, "a good package");
    assert_true (shows (window, "Installed App"));
    session.becomes = "";

    window.offer_install (File.new_for_path (Path.build_filename (root, "gone.apk")));
    asked ("gone.apk");
    answer (Gtk.ResponseType.ACCEPT);
    said ("The file can't be read");

    // Refused, and nobody to ask
    session.failures["install"] = "Installing apps needs a parent's permission (org.x.game)";
    window.offer_install (File.new_for_path (apk_file ("game.apk", "game")));
    asked ("game.apk");
    answer (Gtk.ResponseType.ACCEPT);
    said ("Installing apps needs a parent's permission (org.x.game)");
    assert_true (dialog () == null);

    // Refused, with a parent to ask
    session.parent = true;
    window.offer_install (File.new_for_path (apk_file ("game.apk", "game")));
    asked ("game.apk");
    answer (Gtk.ResponseType.ACCEPT);
    asked ("needs a parent's permission");
    answer (Gtk.ResponseType.ACCEPT);
    said ("Asked a parent. You are told when they answer.");
    assert_true (called (session.calls, "ask org.x.game game.apk"));

    session.failures["ask"] = "The family service is not there";
    window.offer_install (File.new_for_path (apk_file ("game.apk", "game")));
    asked ("game.apk");
    answer (Gtk.ResponseType.ACCEPT);
    asked ("needs a parent's permission");
    answer (Gtk.ResponseType.ACCEPT);
    said ("The family service is not there");
    session.failures.remove_all ();
    session.parent = false;
}

private void test_google_play () {
    press (window, "Get from Google Play…");
    var play = asked ("Get from Google Play");
    var entry = (Gtk.Entry) all (play, typeof (Gtk.Entry))[0];
    var open = play.get_widget_for_response (Gtk.ResponseType.ACCEPT);
    var ask = play.get_widget_for_response (Gtk.ResponseType.APPLY);
    assert_false (open.sensitive);
    entry.text = "Candy Crush";
    assert_false (open.sensitive);
    entry.text = "https://play.google.com/store/apps/details?id=org.x.game";
    assert_true (open.sensitive);
    settle ();
    assert_false (ask.visible);
    answer (Gtk.ResponseType.ACCEPT);
    wait_until (() => called (session.calls, "play org.x.game"), "the Play Store");

    session.failures["play"] = "Android could not do that";
    press (window, "Get from Google Play…");
    play = asked ("Get from Google Play");
    ((Gtk.Entry) all (play, typeof (Gtk.Entry))[0]).text = "org.x.other";
    answer (Gtk.ResponseType.ACCEPT);
    said ("Android could not do that");
    session.failures.remove_all ();

    session.parent = true;
    press (window, "Get from Google Play…");
    play = asked ("Get from Google Play");
    ask = play.get_widget_for_response (Gtk.ResponseType.APPLY);
    wait_until (() => ask.visible, "asking a parent");
    assert_false (ask.sensitive);
    ((Gtk.Entry) all (play, typeof (Gtk.Entry))[0]).text = "org.x.puzzle";
    assert_true (ask.sensitive);
    answer (Gtk.ResponseType.APPLY);
    wait_until (() => called (session.calls, "ask org.x.puzzle org.x.puzzle"), "the question");
    assert_false (called (session.calls, "play org.x.puzzle"));
    session.parent = false;
}

private void test_shared_folders () {
    window.show_folders ();
    wait_until (() => shows (window, "/home/someone/Pictures"), "the folders");
    press (window, "Stop Sharing", 1);
    wait_until (() => !shows (window, "/home/someone/Pictures"), "the folder gone");
    assert_true (called (host.calls, "unshare Pictures"));
    assert_true (shows (window, "/home/someone/Music"));

    host.failure = "Only an administrator can do that";
    press (window, "Stop Sharing");
    said ("Only an administrator can do that");
    assert_true (shows (window, "/home/someone/Music"));
}

private void test_menu () {
    window.activate_action ("stop", null);
    reach ("stopped");
    assert_true (called (session.calls, "stop"));

    session.failures["start"] = "Android did not start";
    press (window, "Start Android");
    asked ("Android Couldn't Be Started");
    answer (Gtk.ResponseType.CLOSE);
    reach ("stopped");
    session.failures.remove_all ();
    press (window, "Start Android");
    reach ("apps");

    session.failures["stop"] = "It would not stop";
    window.activate_action ("stop", null);
    asked ("Android Couldn't Be Stopped");
    answer (Gtk.ResponseType.CLOSE);
    session.failures.remove_all ();

    host.calls = {};
    window.activate_action ("switch", null);
    asked ("Switch to Plain Android?");
    answer (Gtk.ResponseType.CANCEL);
    assert_cmpint (host.calls.length, CompareOperator.EQ, 0);
    window.activate_action ("switch", null);
    asked ("Switch to Plain Android?");
    answer (Gtk.ResponseType.ACCEPT);
    wait_until (() => called (host.calls, "enable Vanilla"), "the other Android");
    reach ("apps");
    // Plain Android has no Play Store
    assert_cmpuint (buttons (window, "Get from Google Play…").length, CompareOperator.EQ, 0);
    window.activate_action ("switch", null);
    asked ("Switch to Android with Google Apps?");
    answer (Gtk.ResponseType.CANCEL);

    host.failure = "Still in use";
    window.activate_action ("disable", null);
    asked ("Android Couldn't Be Turned Off");
    answer (Gtk.ResponseType.CLOSE);
    reach ("stopped");
    window.activate_action ("erase", null);
    asked ("Erase Android Apps and Data?");
    answer (Gtk.ResponseType.ACCEPT);
    asked ("Android Couldn't Be Erased");
    answer (Gtk.ResponseType.CLOSE);
    host.failure = null;

    host.calls = {};
    window.activate_action ("erase", null);
    asked ("Erase Android Apps and Data?");
    answer (Gtk.ResponseType.CANCEL);
    assert_cmpint (host.calls.length, CompareOperator.EQ, 0);
    window.activate_action ("erase", null);
    asked ("Erase Android Apps and Data?");
    answer (Gtk.ResponseType.ACCEPT);
    reach ("setup");
    assert_true (called (host.calls, "reset"));

    press (window, "Set Up");
    reach ("apps");
    window.activate_action ("disable", null);
    reach ("setup");
    assert_true (called (host.calls, "disable"));
}

private Gtk.Widget store () {
    return all (window, typeof (Store))[0];
}

private Gtk.ListView apps_view () {
    var views = all (store (), typeof (Gtk.ListView));
    foreach (unowned var view in views.data) {
        if (view.get_ancestor (typeof (Gtk.DropDown)) == null) {
            return (Gtk.ListView) view;
        }
    }
    error ("No list");
}

private string offered () {
    var model = apps_view ().model;
    string[] names = {};
    for (uint i = 0; i < model.get_n_items (); i++) {
        names += ((Fdroid.App) model.get_item (i)).name;
    }
    return string.joinv (",", names);
}

/* The button of the app's row in the list */
private Gtk.Button? row_button (string name) {
    var labels = all (apps_view (), typeof (Gtk.Label));
    foreach (unowned var widget in labels.data) {
        if (((Gtk.Label) widget).label == name && widget.get_mapped ()) {
            var row = widget.get_parent ().get_parent ();
            return (Gtk.Button) row.get_last_child ();
        }
    }
    return null;
}

private void row_says (string name, string label) {
    wait_until (() => row_button (name) != null && row_button (name).label == label, name + ": " + label);
}

private void test_store_cannot_be_reached () {
    open_window (new Fdroid.Repo (url + "-nothing", fingerprint, root + "/empty-cache"));
    reach ("apps");
    window.show_store ();
    wait_until (() => shows (window, "F-Droid Can't Be Reached"), "the failure");
    press (window, "Try Again");
    wait_until (() => shows (window, "F-Droid Can't Be Reached"), "the failure again");
}

private void test_store_browse () {
    open_window (new Fdroid.Repo (url, fingerprint, root + "/cache"));
    reach ("apps");
    window.show_store ();
    wait_until (() => row_button ("Notes") != null, "the list");
    // The most recently updated first
    assert_cmpstr (offered (), CompareOperator.EQ, "Blocks,Notes");
    row_says ("Notes", "Install");

    var search = (Gtk.SearchEntry) all (store (), typeof (Gtk.SearchEntry))[0];
    search.text = "puzzle";
    wait_until (() => offered () == "Blocks", "the search");
    search.text = "example.notes";
    wait_until (() => offered () == "Notes", "the search by package");
    search.text = "";
    wait_until (() => offered () == "Blocks,Notes", "everything again");
    var category = (Gtk.DropDown) all (store (), typeof (Gtk.DropDown))[0];
    assert_cmpuint (category.model.get_n_items (), CompareOperator.EQ, 3);
    category.selected = 2; // System, after All and Games
    wait_until (() => offered () == "Notes", "the category");
    category.selected = 0;
    wait_until (() => offered () == "Blocks,Notes", "every category");

    apps_view ().activate (1);
    wait_until (() => shows (store (), "Write things down."), "the details");
    assert_true (shows (store (), "Version 3.0 · "));
    assert_true (shows (store (), "org.example.notes"));
    var back = all (store (), typeof (Gtk.Button));
    foreach (unowned var widget in back.data) {
        if (widget.tooltip_text == "Back") {
            ((Gtk.Button) widget).clicked ();
        }
    }
    wait_until (() => row_button ("Notes") != null, "the list again");
}

private void test_store_install () {
    session.calls = {};
    session.becomes = "org.example.notes";
    row_button ("Notes").clicked ();
    said ("Notes is installed");
    assert_cmpstr (session.received, CompareOperator.EQ, "notes three");
    row_says ("Notes", "Open");
    // The download is not left behind
    var cache = root + "/cache";
    assert_cmpint ((int) new Fdroid.Installed ().version ("org.example.notes"), CompareOperator.EQ, 3);
    try {
        var folder = Dir.open (cache);
        string? name;
        while ((name = folder.read_name ()) != null) {
            assert_false (name.has_suffix (".apk"));
        }
    } catch (FileError e) {
        error ("%s", e.message);
    }
    session.becomes = "";

    row_button ("Notes").clicked ();
    wait_until (() => called (session.calls, "launch org.example.notes"), "opening it");
    session.failures["launch"] = "Android isn't running";
    session.parent = false;
    row_button ("Notes").clicked ();
    said ("Android isn't running");
    session.failures.remove_all ();
}

private void test_store_update_and_refusal () {
    // An older version is on record: the one offered is an update, and comes first
    new Fdroid.Installed ().record ("org.example.notes", 2);
    session.add ("org.example.notes", "Notes");
    open_window (new Fdroid.Repo (url, fingerprint, root + "/cache"));
    reach ("apps");
    window.show_store ();
    row_says ("Notes", "Update");
    assert_cmpstr (offered (), CompareOperator.EQ, "Notes,Blocks");

    // Android says nothing and the app is not there
    row_says ("Blocks", "Install");
    row_button ("Blocks").clicked ();
    said ("Android didn't install Blocks");
    row_says ("Blocks", "Install");

    session.parent = true;
    row_button ("Blocks").clicked ();
    asked ("“Blocks” needs a parent's permission");
    answer (Gtk.ResponseType.ACCEPT);
    wait_until (() => called (session.calls, "ask org.example.blocks Blocks"), "the question");
    session.parent = false;
}

private void test_store_without_network () {
    // What was fetched before is shown, and why
    open_window (new Fdroid.Repo (url + "-nothing", fingerprint, root + "/cache"));
    reach ("apps");
    window.show_store ();
    said ("Showing the last list. The repository answered 404");
    wait_until (() => row_button ("Blocks") != null, "the last list");
}

private void test_no_setup_service () {
    try {
        host.bus.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ReleaseName",
                              new Variant ("(s)", "com.oculusdesktop.Services.com.oculusdesktop.Android.setup"), null,
                              DBusCallFlags.NONE, -1);
    } catch (Error e) {
        error ("%s", e.message);
    }
    open_window ();
    reach ("unavailable");
    assert_cmpuint (buttons (window, "Install APK…").length, CompareOperator.EQ, 0);
}

private void own (DBusConnection bus, string name) throws Error {
    bus.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                   new Variant ("(su)", name, 0), null, DBusCallFlags.NONE, -1);
}

private void delete_tree (File file) {
    try {
        if (file.query_file_type (FileQueryInfoFlags.NOFOLLOW_SYMLINKS) == FileType.DIRECTORY) {
            var children = file.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
            FileInfo? info;
            while ((info = children.next_file ()) != null) {
                delete_tree (file.get_child (info.get_name ()));
            }
        }
        file.delete ();
    } catch (Error e) {
        warning ("%s", e.message);
    }
}

public int main (string[] args) {
    Test.init (ref args);
    if (Environment.get_variable ("DISPLAY") == null && Environment.get_variable ("WAYLAND_DISPLAY") == null) {
        return 77;
    }

    // Everything the app reads or writes is in here; set before GLib looks any of it up
    try {
        root = DirUtils.make_tmp ("android-ui-XXXXXX");
    } catch (FileError e) {
        error ("%s", e.message);
    }
    Environment.set_variable ("HOME", root + "/home", true);
    Environment.set_variable ("XDG_DATA_HOME", root + "/data", true);
    Environment.set_variable ("XDG_CACHE_HOME", root + "/xdg-cache", true);
    Environment.set_variable ("XDG_CONFIG_HOME", root + "/config", true);
    Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
    Environment.set_variable ("GDK_DEBUG", "no-portals", true);
    Environment.set_variable ("LANGUAGE", "en", true);


    // One private bus stands for both the session's and the system's
    test_bus = new TestDBus (TestDBusFlags.NONE);
    // Starting a test bus forgets the display
    var x11 = Environment.get_variable ("DISPLAY");
    var wayland = Environment.get_variable ("WAYLAND_DISPLAY");
    test_bus.up ();
    if (x11 != null) {
        Environment.set_variable ("DISPLAY", x11, true);
    }
    if (wayland != null) {
        Environment.set_variable ("WAYLAND_DISPLAY", wayland, true);
    }
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", test_bus.get_bus_address (), true);

    int status = 1;
    try {
        fixture = root + "/fixture";
        var script = Path.build_filename (Environment.get_variable ("FIXTURE_SCRIPTS"), "make-fdroid-fixture.py");
        new Subprocess (NONE, "python3", "-I", script, fixture).wait_check ();
        FileUtils.get_contents (fixture + "/fingerprint", out fingerprint);
        var server = new Soup.Server ("server-header", "test");
        server.add_handler ("/repo", (s, message, path) => {
            uint8[] data;
            try {
                FileUtils.get_data (fixture + path, out data);
                message.set_status (200, null);
                message.set_response ("application/octet-stream", COPY, data);
            } catch (FileError e) {
                message.set_status (404, null);
            }
        });
        server.listen_local (0, IPV4_ONLY);
        url = server.get_uris ().data.to_string () + "repo";

        connection = GLib.Bus.get_sync (BusType.SESSION);
        connection.exit_on_close = false;

        app = new Gtk.Application ("com.oculusdesktop.Android.UiTest", ApplicationFlags.NON_UNIQUE);
        app.register ();
        // Granite looks for a settings portal and accounts that the private bus does not have, and says so in the
        // background. That is let pass; from then on a critical is a failure.
        Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR);
        Granite.init ();
        // Asking for the settings is what starts the search
        assert_nonnull (Granite.Settings.get_default ());
        settle ();
        Log.set_always_fatal (LogLevelFlags.LEVEL_CRITICAL);

        var suite = new TestSuite ("ui");
        suite.add (new TestCase ("setup", ui_up, (fixture) => test_setup (), ui_down));
        suite.add (new TestCase ("download-progress", apps_up, (fixture) => test_download_progress (), ui_down));
        suite.add (new TestCase ("installed-apps", apps_up, (fixture) => test_installed_apps (), ui_down));
        suite.add (new TestCase ("apk-files", apps_up, (fixture) => test_apk_files (), ui_down));
        suite.add (new TestCase ("google-play", apps_up, (fixture) => test_google_play (), ui_down));
        suite.add (new TestCase ("shared-folders", apps_up, (fixture) => test_shared_folders (), ui_down));
        suite.add (new TestCase ("menu", apps_up, (fixture) => test_menu (), ui_down));
        suite.add (new TestCase ("store-unreachable", gapps_up, (fixture) => test_store_cannot_be_reached (), ui_down));
        suite.add (new TestCase ("store-browse", gapps_up, (fixture) => test_store_browse (), ui_down));
        suite.add (new TestCase ("store-install", store_up, (fixture) => test_store_install (), ui_down));
        suite.add (new TestCase ("store-update", gapps_up, (fixture) => test_store_update_and_refusal (), ui_down));
        suite.add (new TestCase ("store-offline", store_up, (fixture) => test_store_without_network (), ui_down));
        suite.add (new TestCase ("no-setup-service", ui_up, (fixture) => test_no_setup_service (), ui_down));
        TestSuite.get_root ().add_suite ((owned) suite);
        status = Test.run ();
    } catch (Error e) {
        error ("%s", e.message);
    }

    test_bus.stop ();
    delete_tree (File.new_for_path (root));
    return status;
}
