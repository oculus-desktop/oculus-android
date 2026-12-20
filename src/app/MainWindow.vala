/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public class OculusAndroid.MainWindow : Gtk.ApplicationWindow {
    private const uint START_TRIES = 60;

    private SystemService? system = null;
    private SessionService? session = null;

    private Gtk.Stack stack;
    private Gtk.Label busy_label;
    private Gtk.ProgressBar download_bar;
    private Menu switch_menu;
    private Gtk.ListBox list;
    private Gtk.CheckButton gapps;
    private Gtk.Button install_button;
    private Gtk.Button play_button;
    private Gtk.ListBox folders;
    private Gtk.MenuButton menu_button;
    private Gtk.Stack pages;
    private Gtk.StackSwitcher switcher;
    private Gtk.Label heading;
    private Gtk.HeaderBar header;
    private Store store;
    public Fdroid.Repo? repo { get; construct; }
    private Granite.Toast toast;
    /* An .apk opened before Android was ready */
    private File? waiting_apk = null;

    public MainWindow (Gtk.Application application, Fdroid.Repo? repo = null) {
        Object (application: application, repo: repo, title: "Apps for Android", default_width: 620, default_height: 560);
    }

    construct {
        install_button = new Gtk.Button.with_label ("Install APK…");
        install_button.clicked.connect (() => choose_apk.begin ());
        play_button = new Gtk.Button.with_label ("Get from Google Play…");
        play_button.clicked.connect (ask_play_link);

        var menu = new Menu ();
        switch_menu = new Menu ();
        menu.append ("Stop Android", "win.stop");
        menu.append_section (null, switch_menu);
        menu.append ("Turn Off Apps for Android", "win.disable");
        menu.append ("Erase Android Apps and Data…", "win.erase");
        menu_button = new Gtk.MenuButton () {
            icon_name = "open-menu-symbolic",
            menu_model = menu,
            primary = true,
            tooltip_text = "Menu"
        };
        add_simple_action ("stop", () => run.begin ("stop"));
        add_simple_action ("disable", () => run.begin ("disable"));
        add_simple_action ("erase", ask_erase);
        add_simple_action ("switch", ask_switch);

        header = new Gtk.HeaderBar ();
        header.pack_start (install_button);
        header.pack_start (play_button);
        header.pack_end (menu_button);
        titlebar = header;

        stack = new Gtk.Stack ();
        stack.add_named (new Granite.Placeholder ("Apps for Android Isn't Available") {
            description = "This system doesn't include the parts Android apps need. Update the system and try again."
        }, "unavailable");
        stack.add_named (setup_page (), "setup");

        var spinner = new Gtk.Spinner () { spinning = true, width_request = 32, height_request = 32 };
        busy_label = new Gtk.Label ("") { wrap = true, justify = CENTER };
        var busy = new Gtk.Box (VERTICAL, 12) { valign = CENTER, margin_start = 24, margin_end = 24 };
        busy.append (spinner);
        busy.append (busy_label);
        download_bar = new Gtk.ProgressBar () { halign = CENTER, width_request = 280, show_text = true, visible = false };
        busy.append (download_bar);
        stack.add_named (busy, "busy");

        list = new Gtk.ListBox () { selection_mode = NONE, valign = START };
        list.add_css_class (Granite.STYLE_CLASS_RICH_LIST);
        list.set_placeholder (new Gtk.Label ("No apps yet") { margin_top = 24, margin_bottom = 24 });
        store = new Store (repo ?? new Fdroid.Repo ());
        store.message.connect (report);
        store.needs_parent.connect (offer_to_ask);
        store.installed_changed.connect (() => refill.begin ());
        pages = new Gtk.Stack ();
        pages.add_titled (new Gtk.ScrolledWindow () { child = list, hscrollbar_policy = NEVER }, "installed", "Installed");
        pages.add_titled (store, "fdroid", "F-Droid");
        pages.notify["visible-child-name"].connect (() => {
            if (pages.visible_child_name == "fdroid") {
                store.open ();
            }
        });
        pages.add_titled (folders_page (), "folders", "Shared Folders");
        pages.notify["visible-child-name"].connect (() => {
            if (pages.visible_child_name == "folders") {
                refill_folders.begin ();
            }
        });
        switcher = new Gtk.StackSwitcher () { stack = pages };
        heading = new Gtk.Label ("Apps for Android");
        heading.add_css_class ("title");
        stack.add_named (pages, "apps");

        var stopped = new Granite.Placeholder ("Android Is Stopped");
        var start_button = stopped.append_button (new ThemedIcon ("media-playback-start"), "Start Android",
                                                  "See and manage your Android apps");
        start_button.clicked.connect (() => run.begin ("start"));
        stack.add_named (stopped, "stopped");

        toast = new Granite.Toast ("");
        var overlay = new Gtk.Overlay () { child = stack };
        overlay.add_overlay (toast);
        child = overlay;

        show_page ("busy");
        busy_label.label = "Loading…";
        connect_services.begin ();
    }

    private void add_simple_action (string name, owned SimpleCallback callback) {
        var action = new SimpleAction (name, null);
        action.activate.connect (() => callback ());
        add_action (action);
    }

    private delegate void SimpleCallback ();

    private Gtk.Widget setup_page () {
        var vanilla = new Gtk.CheckButton.with_label ("Plain Android") { active = true };
        gapps = new Gtk.CheckButton.with_label ("Android with Google apps") { group = vanilla };
        var note = new Gtk.Label ("Google apps need you to register this device with Google after setup.") {
            wrap = true, xalign = 0, margin_start = 28
        };
        note.add_css_class (Granite.STYLE_CLASS_DIM_LABEL);

        var button = new Gtk.Button.with_label ("Set Up") { halign = END };
        button.add_css_class (Granite.STYLE_CLASS_SUGGESTED_ACTION);
        button.clicked.connect (() => run.begin ("enable"));

        var title = new Gtk.Label ("Set Up Apps for Android") { xalign = 0 };
        title.add_css_class (Granite.STYLE_CLASS_H2_LABEL);
        var box = new Gtk.Box (VERTICAL, 12) {
            halign = CENTER, valign = CENTER, margin_start = 24, margin_end = 24, width_request = 380
        };
        box.append (title);
        box.append (new Gtk.Label ("This downloads Android, about 1 to 1.4 GB. An administrator has to approve it.") {
            wrap = true, xalign = 0, max_width_chars = 46
        });
        box.append (vanilla);
        box.append (gapps);
        box.append (note);
        box.append (button);
        return box;
    }

    private Gtk.Widget folders_page () {
        folders = new Gtk.ListBox () { selection_mode = NONE };
        folders.add_css_class (Granite.STYLE_CLASS_RICH_LIST);
        folders.set_placeholder (new Gtk.Label ("No shared folders") { margin_top = 24, margin_bottom = 24 });
        var note = new Gtk.Label ("Android apps can read and change what is in these folders. In Android they are in "
                                  + "the Shared folder.") {
            wrap = true, xalign = 0, margin_top = 12, margin_start = 12, margin_end = 12
        };
        var share = new Gtk.Button.with_label ("Share a Folder…") { halign = START, margin_start = 12, margin_bottom = 12 };
        share.clicked.connect (() => share_folder.begin ());
        var box = new Gtk.Box (VERTICAL, 12);
        box.append (note);
        box.append (new Gtk.ScrolledWindow () { child = folders, hscrollbar_policy = NEVER, vexpand = true });
        box.append (share);
        return box;
    }

    private async void share_folder () {
        File folder;
        try {
            folder = yield new Gtk.FileDialog () { title = "Share a Folder" }.select_folder (this, null);
        } catch (Error e) {
            debug ("%s", e.message);
            return;
        }
        try {
            yield system.share_folder (yield session.host_path (folder.get_path ()));
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            report (e.message);
        }
        yield refill_folders ();
    }

    private async void refill_folders () {
        Packages.Folder[] shared;
        try {
            shared = yield system.list_folders ();
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            report (e.message);
            return;
        }
        folders.remove_all ();
        foreach (var folder in shared) {
            var name = folder.name;
            var title = new Gtk.Label (name) { xalign = 0, ellipsize = END };
            var path = new Gtk.Label (folder.path) { xalign = 0, ellipsize = MIDDLE };
            path.add_css_class (Granite.STYLE_CLASS_DIM_LABEL);
            var labels = new Gtk.Box (VERTICAL, 2) { hexpand = true, valign = CENTER };
            labels.append (title);
            labels.append (path);
            var remove = new Gtk.Button.with_label ("Stop Sharing") { valign = CENTER };
            remove.update_property (Gtk.AccessibleProperty.LABEL, "Stop sharing %s".printf (name), -1);
            remove.clicked.connect (() => unshare.begin (name));
            var row = new Gtk.Box (HORIZONTAL, 12);
            row.append (labels);
            row.append (remove);
            folders.append (row);
        }
    }

    private async void unshare (string name) {
        try {
            yield system.unshare_folder (name);
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            report (e.message);
        }
        yield refill_folders ();
    }

    private void show_page (string name) {
        stack.visible_child_name = name;
        download_bar.visible = false;
        switch_menu.remove_all ();
        if (system != null && system.variant != "") {
            switch_menu.append (system.variant == "Gapps" ? "Switch to Plain Android…"
                : "Switch to Android with Google Apps…", "win.switch");
        }
        var ready = name == "apps";
        install_button.visible = ready;
        play_button.visible = ready && system != null && system.variant == "Gapps";
        menu_button.visible = ready || name == "stopped";
        header.title_widget = ready ? (Gtk.Widget) switcher : heading;
    }

    private async void connect_services () {
        try {
            system = yield Bus.get_proxy<SystemService> (
                BusType.SYSTEM,
                "com.oculusdesktop.Services.com.oculusdesktop.Android.setup", "/com/oculusdesktop/Android1");
            // Setting up downloads Android, which takes longer than a call usually waits
            ((DBusProxy) system).g_default_timeout = int.MAX;
            session = yield Bus.get_proxy<SessionService> (BusType.SESSION, "com.oculusdesktop.AndroidBridge",
                                                           "/com/oculusdesktop/AndroidBridge");
            ((DBusProxy) session).g_default_timeout = 300000;
            system.progress.connect ((percent) => {
                download_bar.fraction = percent / 100.0;
                download_bar.visible = stack.visible_child_name == "busy";
            });
            // A property that can't be read is null: the service isn't there
            if (((DBusProxy) system).get_cached_property ("Variant") == null) {
                show_page ("unavailable");
                return;
            }
        } catch (Error e) {
            warning ("%s", e.message);
            show_page ("unavailable");
            return;
        }

        if (system.variant == "") {
            show_page ("setup");
        } else {
            yield run ("start");
        }
    }

    /* Runs a task, saying what went wrong and going back to where the app is */
    private async void run (string task) {
        try {
            switch (task) {
                case "enable": yield enable_android (); break;
                case "switch": yield switch_variant (); break;
                case "start": yield start (); break;
                case "stop": yield stop (); break;
                case "disable": yield disable_android (); break;
                case "erase": yield erase (); break;
            }
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            warning ("%s: %s", task, e.message);
            show_failure (task, e.message);
            show_page (system.variant == "" ? "setup" : "stopped");
        }
    }

    /* A task that failed: unlike a notification, this stays until it is read, and its details can be copied */
    private void show_failure (string task, string details) {
        unowned string title;
        switch (task) {
            case "enable": title = "Android Couldn't Be Set Up"; break;
            case "switch": title = "The Android Version Couldn't Be Changed"; break;
            case "start": title = "Android Couldn't Be Started"; break;
            case "stop": title = "Android Couldn't Be Stopped"; break;
            case "disable": title = "Android Couldn't Be Turned Off"; break;
            default: title = "Android Couldn't Be Erased"; break;
        }
        var dialog = new Granite.MessageDialog.with_image_from_icon_name (title,
            "Try again. If it keeps failing, the details below say why.", "dialog-error", Gtk.ButtonsType.CLOSE) {
            transient_for = this, modal = true
        };
        dialog.show_error_details (details);
        dialog.response.connect (() => dialog.destroy ());
        dialog.present ();
    }

    private void report (string message) {
        toast.title = message;
        toast.send_notification ();
    }

    private async void enable_android () throws Error {
        busy_label.label = "Downloading and setting up Android…";
        show_page ("busy");
        yield system.enable (gapps.active ? "Gapps" : "Vanilla");
        yield start ();
    }

    private void ask_switch () {
        var to_gapps = system.variant != "Gapps";
        var dialog = new Granite.MessageDialog (
            to_gapps ? "Switch to Android with Google Apps?" : "Switch to Plain Android?",
            "Android is downloaded again, about 1 GB, and the version you have now is removed. Your apps and files are "
            + "kept, but apps that need what the other version has may stop working.",
            new ThemedIcon ("dialog-question"), Gtk.ButtonsType.CANCEL) { transient_for = this, modal = true };
        var button = (Gtk.Button) dialog.add_button ("Switch", Gtk.ResponseType.ACCEPT);
        button.add_css_class (Granite.STYLE_CLASS_SUGGESTED_ACTION);
        dialog.response.connect ((response) => {
            dialog.destroy ();
            if (response == Gtk.ResponseType.ACCEPT) {
                run.begin ("switch");
            }
        });
        dialog.present ();
    }

    private async void switch_variant () throws Error {
        var variant = system.variant == "Gapps" ? "Vanilla" : "Gapps";
        busy_label.label = "Switching Android…";
        show_page ("busy");
        try {
            yield session.stop_session ();
        } catch (Error e) {
            debug ("%s", e.message);
        }
        yield system.enable (variant);
        yield start ();
    }

    private async void start () throws Error {
        busy_label.label = "Starting Android…";
        show_page ("busy");
        yield session.start_session ();
        for (uint i = 0; ; i++) {
            try {
                fill (yield session.list_apps ());
                break;
            } catch (Error e) {
                // Android takes a while to answer
                if (i == START_TRIES) {
                    throw e;
                }
                Timeout.add_seconds (2, start.callback);
                yield;
            }
        }
        show_page ("apps");
        if (waiting_apk != null) {
            var apk = waiting_apk;
            waiting_apk = null;
            offer_install (apk);
        }
    }

    private async void stop () throws Error {
        yield session.stop_session ();
        show_page ("stopped");
    }

    private async void disable_android () throws Error {
        try {
            yield session.stop_session ();
        } catch (Error e) {
            debug ("%s", e.message);
        }
        yield system.disable ();
        show_page ("setup");
    }

    private async void erase () throws Error {
        busy_label.label = "Erasing Android…";
        show_page ("busy");
        try {
            yield session.stop_session ();
        } catch (Error e) {
            debug ("%s", e.message);
        }
        yield system.reset ();
        show_page ("setup");
    }

    public void show_folders () {
        pages.visible_child_name = "folders";
    }

    public void show_store () {
        pages.visible_child_name = "fdroid";
    }

    private async void refill () {
        try {
            fill (yield session.list_apps ());
        } catch (Error e) {
            debug ("%s", e.message);
        }
    }

    private void fill (Packages.App[] apps) {
        store.session = session;
        store.set_installed (apps);
        list.remove_all ();
        foreach (var app in apps) {
            var package = app.package;
            var name = new Gtk.Label (app.name) { xalign = 0, ellipsize = END };
            var id = new Gtk.Label (package) { xalign = 0, ellipsize = END };
            id.add_css_class (Granite.STYLE_CLASS_DIM_LABEL);
            var labels = new Gtk.Box (VERTICAL, 2) { hexpand = true, valign = CENTER };
            labels.append (name);
            labels.append (id);

            var open = new Gtk.Button.with_label ("Open") { valign = CENTER };
            open.update_property (Gtk.AccessibleProperty.LABEL, "Open %s".printf (app.name), -1);
            open.clicked.connect (() => act.begin (package, false));
            var remove = new Gtk.Button.from_icon_name ("edit-delete-symbolic") {
                valign = CENTER, tooltip_text = "Uninstall %s".printf (app.name)
            };
            var title = app.name;
            remove.clicked.connect (() => confirm ("Uninstall %s?".printf (title), "Its data in Android is deleted.",
                                                   "Uninstall", () => act.begin (package, true)));

            var row = new Gtk.Box (HORIZONTAL, 12);
            row.append (labels);
            row.append (open);
            row.append (remove);
            list.append (row);
        }
    }

    private async void act (string package, bool uninstall) {
        try {
            if (uninstall) {
                yield session.uninstall (package);
                fill (yield session.list_apps ());
            } else {
                yield session.launch (package);
            }
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            report (e.message);
        }
    }

    private void confirm (string title, string detail, string action, owned SimpleCallback callback) {
        var dialog = new Granite.MessageDialog.with_image_from_icon_name (title, detail, "dialog-warning",
                                                                          Gtk.ButtonsType.CANCEL) {
            transient_for = this, modal = true
        };
        var button = dialog.add_button (action, Gtk.ResponseType.ACCEPT);
        button.add_css_class (Granite.STYLE_CLASS_DESTRUCTIVE_ACTION);
        dialog.response.connect ((response) => {
            if (response == Gtk.ResponseType.ACCEPT) {
                callback ();
            }
            dialog.destroy ();
        });
        dialog.present ();
    }

    private void ask_erase () {
        confirm ("Erase Android Apps and Data?", "All your Android apps, and the files kept inside Android, are deleted. "
                 + "This can't be undone.", "Erase", () => run.begin ("erase"));
    }

    private async void choose_apk () {
        var filter = new Gtk.FileFilter () { name = "Android packages" };
        filter.add_mime_type ("application/vnd.android.package-archive");
        filter.add_suffix ("apk");
        var filters = new ListStore (typeof (Gtk.FileFilter));
        filters.append (filter);
        try {
            offer_install (yield new Gtk.FileDialog () { filters = filters }.open (this, null));
        } catch (Error e) {
            debug ("%s", e.message);
        }
    }

    /* Says what is about to be installed and asks: a file from the web can be opened with one click */
    public void offer_install (File apk) {
        if (stack.visible_child_name != "apps") {
            waiting_apk = apk;
            return;
        }
        var dialog = new Granite.MessageDialog.with_image_from_icon_name (
            "Install “%s”?".printf (apk.get_basename ()),
            "Android apps can use your network and what you share with Android. Only install apps you trust.",
            "package-x-generic", Gtk.ButtonsType.CANCEL) {
            transient_for = this, modal = true
        };
        var button = dialog.add_button ("Install", Gtk.ResponseType.ACCEPT);
        button.add_css_class (Granite.STYLE_CLASS_SUGGESTED_ACTION);
        dialog.response.connect ((response) => {
            if (response == Gtk.ResponseType.ACCEPT) {
                install.begin (apk);
            }
            dialog.destroy ();
        });
        dialog.present ();
    }

    private async void install (File apk) {
        install_button.sensitive = false;
        try {
            var fd = Posix.open (apk.get_path (), Posix.O_RDONLY);
            if (fd < 0) {
                throw new IOError.FAILED ("The file can't be read");
            }
            yield session.install_apk (new UnixInputStream (fd, true));
            fill (yield session.list_apps ());
            report ("Installed");
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            var package = Packages.from_refusal (e.message);
            var parent = false;
            if (package != null) {
                try {
                    parent = yield session.can_ask ();
                } catch (Error e2) {
                    debug ("%s", e2.message);
                }
            }
            if (parent) {
                offer_to_ask (package, apk.get_basename ());
            } else {
                report (e.message);
            }
        }
        install_button.sensitive = true;
    }

    private async void ask_parent (string package, string name) {
        try {
            yield session.ask_to_install (package, name);
            report ("Asked a parent. You are told when they answer.");
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            report (e.message);
        }
    }

    private void offer_to_ask (string package, string name) {
        var dialog = new Granite.MessageDialog.with_image_from_icon_name (
            "“%s” needs a parent's permission".printf (name),
            "When a parent agrees, install it here again.", "dialog-password", Gtk.ButtonsType.CANCEL) {
            transient_for = this, modal = true
        };
        var button = dialog.add_button ("Ask a Parent", Gtk.ResponseType.ACCEPT);
        button.add_css_class (Granite.STYLE_CLASS_SUGGESTED_ACTION);
        dialog.response.connect ((response) => {
            if (response == Gtk.ResponseType.ACCEPT) {
                ask_parent.begin (package, name);
            }
            dialog.destroy ();
        });
        dialog.present ();
    }

    private void ask_play_link () {
        var entry = new Gtk.Entry () { placeholder_text = "Play Store link or package name", activates_default = true };
        var dialog = new Granite.MessageDialog.with_image_from_icon_name (
            "Get from Google Play", "The app's page opens inside Android. Press Install there.", "system-software-install",
            Gtk.ButtonsType.CANCEL) {
            transient_for = this, modal = true
        };
        dialog.custom_bin.append (entry);
        // Google Play installs nothing for a supervised account until a parent agreed to that app
        var ask = dialog.add_button ("Ask a Parent", Gtk.ResponseType.APPLY);
        ask.visible = false;
        ask.sensitive = false;
        session.can_ask.begin ((obj, res) => {
            try {
                ask.visible = session.can_ask.end (res);
            } catch (Error e) {
                debug ("%s", e.message);
            }
        });
        var button = dialog.add_button ("Open", Gtk.ResponseType.ACCEPT);
        button.add_css_class (Granite.STYLE_CLASS_SUGGESTED_ACTION);
        dialog.set_default_response (Gtk.ResponseType.ACCEPT);
        button.sensitive = false;
        entry.changed.connect (() => {
            button.sensitive = Packages.from_play_link (entry.text) != null;
            ask.sensitive = button.sensitive;
        });
        dialog.response.connect ((response) => {
            var package = Packages.from_play_link (entry.text);
            if (response == Gtk.ResponseType.APPLY && package != null) {
                ask_parent.begin (package, package);
            }
            if (response == Gtk.ResponseType.ACCEPT && package != null) {
                session.open_play_store.begin (package, (obj, res) => {
                    try {
                        session.open_play_store.end (res);
                    } catch (Error e) {
                        DBusError.strip_remote_error (e);
                        report (e.message);
                    }
                });
            }
            dialog.destroy ();
        });
        dialog.present ();
    }
}
