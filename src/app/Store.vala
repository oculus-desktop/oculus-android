/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The F-Droid page: browse and search the repository, install and update. Installing goes through the same bridge call
 * as an .apk file, so parental controls apply to it the same way. */
public class OculusAndroid.Store : Gtk.Box {
    private const string ALL = "All categories";

    public signal void message (string text);
    /* Something was installed: the list of apps needs reading again */
    public signal void installed_changed ();
    /* An install was refused, and there is a parent who could allow it */
    public signal void needs_parent (string package, string name);

    private Fdroid.Repo repo;
    private Fdroid.Installed record = new Fdroid.Installed ();
    public SessionService? session = null;

    private Fdroid.App[] apps = {};
    private GenericSet<string> present = new GenericSet<string> (str_hash, str_equal);
    private HashTable<string, string> busy = new HashTable<string, string> (str_hash, str_equal);
    private GenericArray<Row> rows = new GenericArray<Row> ();
    private bool loading = false;
    private bool loaded = false;

    private Gtk.Stack stack;
    private Gtk.SearchEntry search;
    private Gtk.DropDown category;
    private Gtk.StringList categories;
    private GLib.ListStore model;
    private Fdroid.App? shown = null;
    private Gtk.Image detail_icon;
    private Gtk.Label detail_name;
    private Gtk.Label detail_summary;
    private Gtk.Label detail_info;
    private Gtk.Label detail_description;
    private Gtk.Button detail_button;

    private class Row : Gtk.Box {
        public Fdroid.App? app = null;
        public Gtk.Image icon = new Gtk.Image () { pixel_size = 40 };
        public Gtk.Label name_label = new Gtk.Label ("") { xalign = 0, ellipsize = END };
        public Gtk.Label summary = new Gtk.Label ("") { xalign = 0, ellipsize = END };
        public Gtk.Button button = new Gtk.Button () { valign = CENTER, width_request = 110 };

        construct {
            spacing = 12;
            margin_top = margin_bottom = 6;
            margin_start = margin_end = 6;
            summary.add_css_class (Granite.STYLE_CLASS_DIM_LABEL);
            var labels = new Gtk.Box (VERTICAL, 2) { hexpand = true, valign = CENTER };
            labels.append (name_label);
            labels.append (summary);
            append (icon);
            append (labels);
            append (button);
        }
    }

    public Store (Fdroid.Repo repo) {
        Object (orientation: Gtk.Orientation.VERTICAL);
        this.repo = repo;
        build ();
    }

    private void build () {
        stack = new Gtk.Stack () { vexpand = true };
        append (stack);

        var spinner = new Gtk.Spinner () { spinning = true, width_request = 32, height_request = 32 };
        var waiting = new Gtk.Box (VERTICAL, 12) { valign = CENTER };
        waiting.append (spinner);
        waiting.append (new Gtk.Label ("Getting the list of apps from F-Droid…"));
        stack.add_named (waiting, "loading");

        var failed = new Granite.Placeholder ("F-Droid Can't Be Reached");
        var retry = failed.append_button (new ThemedIcon ("view-refresh"), "Try Again", "Check the network connection");
        retry.clicked.connect (() => load.begin ());
        stack.add_named (failed, "failed");

        search = new Gtk.SearchEntry () { placeholder_text = "Search F-Droid", hexpand = true };
        search.search_changed.connect (filter);
        categories = new Gtk.StringList ({ ALL });
        category = new Gtk.DropDown (categories, null);
        category.notify["selected"].connect (filter);
        var bar = new Gtk.Box (HORIZONTAL, 6) { margin_top = 6, margin_bottom = 6, margin_start = 6, margin_end = 6 };
        bar.append (search);
        bar.append (category);

        model = new GLib.ListStore (typeof (Fdroid.App));
        var factory = new Gtk.SignalListItemFactory ();
        factory.setup.connect ((object) => {
            var row = new Row ();
            row.button.clicked.connect (() => act.begin (row.app));
            ((Gtk.ListItem) object).child = row;
        });
        factory.bind.connect ((object) => {
            var item = (Gtk.ListItem) object;
            var row = (Row) item.child;
            row.app = (Fdroid.App) item.item;
            row.name_label.label = row.app.name;
            row.summary.label = row.app.summary;
            rows.add (row);
            update (row.app, row.button);
            show_icon.begin (row.app, row.icon, row);
        });
        factory.unbind.connect ((object) => {
            rows.remove ((Row) ((Gtk.ListItem) object).child);
        });
        var view = new Gtk.ListView (new Gtk.NoSelection (model), factory) { single_click_activate = true };
        view.activate.connect ((position) => details ((Fdroid.App) model.get_item (position)));

        var browse = new Gtk.Box (VERTICAL, 0);
        browse.append (bar);
        browse.append (new Gtk.ScrolledWindow () { child = view, vexpand = true, hscrollbar_policy = NEVER });
        stack.add_named (browse, "browse");
        stack.add_named (details_page (), "details");
    }

    private Gtk.Widget details_page () {
        var back = new Gtk.Button.from_icon_name ("go-previous-symbolic") { halign = START, tooltip_text = "Back" };
        back.clicked.connect (() => stack.visible_child_name = "browse");
        detail_icon = new Gtk.Image () { pixel_size = 64 };
        detail_name = new Gtk.Label ("") { xalign = 0, wrap = true };
        detail_name.add_css_class (Granite.STYLE_CLASS_H2_LABEL);
        detail_summary = new Gtk.Label ("") { xalign = 0, wrap = true };
        var titles = new Gtk.Box (VERTICAL, 2) { hexpand = true, valign = CENTER };
        titles.append (detail_name);
        titles.append (detail_summary);
        detail_button = new Gtk.Button () { valign = CENTER, width_request = 110 };
        detail_button.clicked.connect (() => act.begin (shown));
        var top = new Gtk.Box (HORIZONTAL, 12);
        top.append (detail_icon);
        top.append (titles);
        top.append (detail_button);

        detail_info = new Gtk.Label ("") { xalign = 0, wrap = true };
        detail_info.add_css_class (Granite.STYLE_CLASS_DIM_LABEL);
        detail_description = new Gtk.Label ("") { xalign = 0, wrap = true, selectable = true };

        var box = new Gtk.Box (VERTICAL, 12) { margin_top = 12, margin_bottom = 12, margin_start = 12, margin_end = 12 };
        box.append (back);
        box.append (top);
        box.append (detail_info);
        box.append (detail_description);
        return new Gtk.ScrolledWindow () { child = box, hscrollbar_policy = NEVER };
    }

    /* Fetches the list the first time the page is looked at */
    public void open () {
        if (!loaded && !loading) {
            load.begin ();
        }
    }

    private async void load () {
        loading = true;
        stack.visible_child_name = "loading";
        try {
            try {
                apps = yield repo.load (true);
            } catch (Error e) {
                warning ("F-Droid: %s", e.message);
                var why = e.message;
                apps = yield repo.load (false);
                message ("Showing the last list. %s".printf (why));
            }
            loaded = true;
            var names = new GenericSet<string> (str_hash, str_equal);
            foreach (var app in apps) {
                foreach (unowned var name in app.categories) {
                    names.add (name);
                }
            }
            var sorted = new GenericArray<string> ();
            names.foreach ((name) => sorted.add (name));
            sorted.sort (strcmp);
            categories.splice (1, categories.get_n_items () - 1, {});
            foreach (unowned var name in sorted.data) {
                categories.append (name);
            }
            filter ();
            stack.visible_child_name = "browse";
        } catch (Error e) {
            warning ("F-Droid: %s", e.message);
            stack.visible_child_name = "failed";
        }
        loading = false;
    }

    private bool has_update (Fdroid.App app) {
        var have = record.version (app.package);
        return app.package in present && have > 0 && app.version_code > have;
    }

    /* Updates first, then names that match, then the most recently updated */
    private void filter () {
        var words = search.text.strip ().casefold ();
        var wanted = category.selected == 0 ? null : categories.get_string (category.selected);
        var found = new GenericArray<Fdroid.App> ();
        foreach (var app in apps) {
            if ((wanted == null || wanted in app.categories)
                && (words == "" || words in app.name.casefold () || words in app.summary.casefold ()
                    || words in app.package.casefold ())) {
                found.add (app);
            }
        }
        found.sort_with_data ((a, b) => {
            var order = (int) has_update (b) - (int) has_update (a);
            if (order == 0 && words != "") {
                order = (int) (words in b.name.casefold ()) - (int) (words in a.name.casefold ());
            }
            return order != 0 ? order : (a.updated < b.updated ? 1 : a.updated > b.updated ? -1 : 0);
        });
        Object[] items = {};
        foreach (var app in found.data) {
            items += app;
        }
        model.splice (0, model.n_items, items);
    }

    public void set_installed (Packages.App[] installed) {
        present.remove_all ();
        foreach (var app in installed) {
            present.add (app.package);
        }
        foreach (var app in apps) {
            if (!(app.package in present) && !(app.package in busy) && record.version (app.package) > 0) {
                record.forget (app.package);
            }
        }
        refresh ();
    }

    private void refresh () {
        foreach (var row in rows.data) {
            update (row.app, row.button);
        }
        if (shown != null) {
            update (shown, detail_button);
        }
    }

    private void update (Fdroid.App app, Gtk.Button button) {
        var state = busy[app.package];
        var label = state ?? (has_update (app) ? "Update" : app.package in present ? "Open" : "Install");
        button.label = label;
        button.sensitive = state == null;
        button.update_property (Gtk.AccessibleProperty.LABEL, "%s %s".printf (label, app.name), -1);
    }

    private async void show_icon (Fdroid.App app, Gtk.Image image, Row? row) {
        image.icon_name = "application-x-executable";
        var file = yield repo.icon (app);
        // The row may show another app by now
        if (file != null && (row == null ? shown == app : row.app == app)) {
            image.set_from_file (file.get_path ());
        }
    }

    private void details (Fdroid.App app) {
        shown = app;
        detail_name.label = app.name;
        detail_summary.label = app.summary;
        var info = "Version %s · %s · %s".printf (app.version_name, format_size (app.apk.size), app.package);
        if (app.anti_features.length > 0) {
            info += "\nF-Droid warns about: %s".printf (string.joinv (", ", app.anti_features));
        }
        detail_info.label = info;
        detail_description.label = app.description;
        update (app, detail_button);
        show_icon.begin (app, detail_icon, null);
        stack.visible_child_name = "details";
    }

    private async void act (Fdroid.App app) {
        if (session == null || app.package in busy) {
            return;
        }
        File? apk = null;
        try {
            if (app.package in present && !has_update (app)) {
                yield session.launch (app.package);
                return;
            }
            busy[app.package] = "Downloading…";
            refresh ();
            var last = -1;
            apk = yield repo.fetch (app, (fraction) => {
                var percent = (int) (fraction * 100);
                if (percent != last) {
                    last = percent;
                    busy[app.package] = "%d%%".printf (percent);
                    refresh ();
                }
            });
            busy[app.package] = "Installing…";
            refresh ();
            var fd = Posix.open (apk.get_path (), Posix.O_RDONLY);
            if (fd < 0) {
                throw new IOError.FAILED ("The download can't be read");
            }
            yield session.install_apk (new UnixInputStream (fd, true));
            // waydroid says nothing when Android turns an app down: look for it
            var there = false;
            foreach (var installed in yield session.list_apps ()) {
                there = there || installed.package == app.package;
            }
            if (!there) {
                throw new IOError.FAILED ("Android didn't install %s".printf (app.name));
            }
            record.record (app.package, app.version_code);
            present.add (app.package);
            message ("%s is installed".printf (app.name));
            installed_changed ();
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            var parent = false;
            try {
                parent = yield session.can_ask ();
            } catch (Error e2) {
                debug ("%s", e2.message);
            }
            if (parent) {
                needs_parent (app.package, app.name);
            } else {
                message (e.message);
            }
        }
        if (apk != null) {
            FileUtils.unlink (apk.get_path ());
        }
        busy.remove (app.package);
        refresh ();
    }
}
