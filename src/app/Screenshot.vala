/* Test aid: shows the window against whatever services are on the bus and saves it as a PNG. With a repository it
 * shows the F-Droid page, and can press the first Install there or open the first app.
 *   screenshot-app OUTPUT.png [REPOSITORY_URL FINGERPRINT CACHE_DIR [install|details]] */
/* The first button with this label */
Gtk.Button? find (Gtk.Widget widget, string label) {
    var button = widget as Gtk.Button;
    if (button != null && button.label == label && button.get_mapped ()) {
        return button;
    }
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find (child, label);
        if (found != null) {
            return found;
        }
    }
    return null;
}

Gtk.ListView? find_view (Gtk.Widget widget) {
    if (widget is Gtk.ListView && !(widget.get_ancestor (typeof (Gtk.DropDown)) != null)) {
        return (Gtk.ListView) widget;
    }
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_view (child);
        if (found != null) {
            return found;
        }
    }
    return null;
}

int main (string[] args) {
    var app = new Gtk.Application ("com.oculusdesktop.Android.Screenshot", ApplicationFlags.NON_UNIQUE);
    var output = args[1];
    app.activate.connect (() => {
        Granite.init ();
        var repo = args.length > 4 ? new OculusAndroid.Fdroid.Repo (args[2], args[3], args[4]) : null;
        var window = new OculusAndroid.MainWindow (app, repo);
        window.present ();
        if (repo != null) {
            Timeout.add_seconds (1, () => {
                window.show_store ();
                return Source.REMOVE;
            });
        }
        if (Environment.get_variable ("SCREENSHOT_PAGE") == "folders") {
            Timeout.add_seconds (2, () => {
                window.show_folders ();
                return Source.REMOVE;
            });
        }
        var action = args.length > 5 ? args[5] : "";
        if (action != "") {
            Timeout.add_seconds (2, () => {
                if (action == "install") {
                    var button = find (window, "Install");
                    if (button != null) {
                        button.clicked ();
                    }
                } else if (action == "details") {
                    var view = find_view (window);
                    if (view != null) {
                        view.activate (0);
                    }
                }
                return Source.REMOVE;
            });
        }
        Timeout.add_seconds (4, () => {
            var paintable = new Gtk.WidgetPaintable (window);
            var snapshot = new Gtk.Snapshot ();
            paintable.snapshot (snapshot, window.get_width (), window.get_height ());
            var node = snapshot.free_to_node ();
            window.get_renderer ().render_texture (node, null).save_to_png (output);
            app.quit ();
            return Source.REMOVE;
        });
    });
    return app.run ({ args[0] });
}
