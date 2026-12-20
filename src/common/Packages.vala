/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* Android package names and what `waydroid app list` prints */
namespace OculusAndroid.Packages {
    /* A folder of the account's that Android can see, as Shared/<name> */
    public struct Folder {
        public string name;
        public string path;
    }

    public struct App {
        public string package;
        public string name;
    }

    /* The same rule as waydroid/oculus_policy.py. Nothing that passes can be read as an option or a second word. */
    public bool valid (string package) {
        return package.length <= 255
            && Regex.match_simple ("\\A[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+\\z", package);
    }

    /* A package name, or a link to an app's page on Google Play; null for anything else */
    public string? from_play_link (string text) {
        var link = text.strip ();
        foreach (unowned var prefix in new string[] { "market://details?", "https://play.google.com/store/apps/details?" }) {
            if (link.has_prefix (prefix)) {
                foreach (unowned var part in link.substring (prefix.length).split ("&")) {
                    if (part.has_prefix ("id=")) {
                        return valid (part.substring (3)) ? part.substring (3) : null;
                    }
                }
                return null;
            }
        }
        return valid (link) ? link : null;
    }

    /* The package named by waydroid's refusal to install without a parent's permission, or null */
    public string? from_refusal (string message) {
        const string START = "Installing apps needs a parent's permission (";
        if (!message.has_prefix (START) || !message.has_suffix (")")) {
            return null;
        }
        var package = message.substring (START.length, message.length - START.length - 1);
        return valid (package) ? package : null;
    }

    public App[] parse_list (string output) {
        App[] apps = {};
        string? name = null;
        foreach (unowned var line in output.split ("\n")) {
            if (line.has_prefix ("Name: ")) {
                name = line.substring (6).strip ();
            } else if (line.has_prefix ("packageName: ") && name != null) {
                var package = line.substring (13).strip ();
                if (valid (package)) {
                    apps += App () { package = package, name = name };
                }
                name = null;
            }
        }
        return apps;
    }
}
