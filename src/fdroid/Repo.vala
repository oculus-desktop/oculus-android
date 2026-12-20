/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The F-Droid repository. Everything is checked against its signing key: entry.jar is signed, it gives the checksum
 * of the index, and the index gives the checksum of every package and icon. */
namespace OculusAndroid.Fdroid {
    [CCode (cname = "oa_jar_read_signed", cheader_filename = "jar.h")]
    private extern Bytes jar_read_signed (Bytes jar, string name, string fingerprint) throws Error;

    /* What the Android images run */
    private const int64 SDK = 33;
    private const int64 MAX_ENTRY = 4 * 1024 * 1024;
    private const int64 MAX_INDEX = 256 * 1024 * 1024;
    private const int64 MAX_APK = 2LL * 1024 * 1024 * 1024;
    private const int64 MAX_ICON = 2 * 1024 * 1024;

    public class Remote : Object {
        public string name;
        public string sha256;
        public int64 size;
    }

    public class App : Object {
        public string package;
        public string name;
        public string summary;
        public string description;
        public string[] categories = {};
        public string[] anti_features = {};
        public int64 updated;
        public string version_name;
        public int64 version_code;
        public Remote apk;
        public Remote? icon;
    }

    public delegate void Progress (double fraction);

    public class Repo : Object {
        /* https://f-droid.org/docs/Release_Channels_and_Signing_Keys/ */
        public const string URL = "https://f-droid.org/repo";
        public const string FINGERPRINT = "43238d512c1e5eb2d6569f4a3afbf5523418b82e0a3ed1552770abb9a9c9ccab";

        public string url { get; construct; }
        public string fingerprint { get; construct; }
        public string cache { get; construct; }

        private Soup.Session http = new Soup.Session () { timeout = 60, user_agent = "OculusAndroid" };

        public Repo (string url = URL, string fingerprint = FINGERPRINT, string? cache = null) {
            Object (url: url, fingerprint: fingerprint,
                    cache: cache ?? Path.build_filename (Environment.get_user_cache_dir (), "fdroid"));
        }

        /* The apps on offer. @online: ask the repository; otherwise what was fetched before. */
        public async App[] load (bool online) throws Error {
            DirUtils.create_with_parents (Path.build_filename (cache, "icons"), 0700);
            var entry_path = Path.build_filename (cache, "entry.jar");
            var index_path = Path.build_filename (cache, "index-v2.json");

            uint8[] jar;
            if (online) {
                var fresh = File.new_for_path (entry_path + ".new");
                yield download (url + "/entry.jar", fresh, MAX_ENTRY, null, null);
                FileUtils.get_data (fresh.get_path (), out jar);
            } else {
                FileUtils.get_data (entry_path, out jar);
            }
            var entry = object_of (jar_read_signed (new Bytes (jar), "entry.json", fingerprint));
            var timestamp = entry.get_int_member_with_default ("timestamp", 0);
            var index = remote (entry.has_member ("index") ? entry.get_object_member ("index") : null);
            if (timestamp <= 0 || index == null) {
                throw new IOError.INVALID_DATA ("The repository's index is not understood");
            }
            // A signature stays valid for ever: don't let an old index bring back old versions
            var newest_path = Path.build_filename (cache, "timestamp");
            string newest = "0";
            if (FileUtils.test (newest_path, EXISTS)) {
                FileUtils.get_contents (newest_path, out newest);
            }
            if (timestamp < int64.parse (newest)) {
                throw new IOError.INVALID_DATA ("The repository offered an older list than before");
            }

            if (!(yield matches (File.new_for_path (index_path), index.sha256))) {
                if (!online) {
                    throw new IOError.NOT_FOUND ("Nothing was fetched yet");
                }
                var fresh = File.new_for_path (index_path + ".new");
                yield download (url + path_of (index.name), fresh, int64.min (index.size, MAX_INDEX), index.sha256,
                                null);
                FileUtils.rename (fresh.get_path (), index_path);
            }
            if (online) {
                FileUtils.rename (entry_path + ".new", entry_path);
                FileUtils.set_contents (newest_path, timestamp.to_string ());
            }
            return yield parse (index_path);
        }

        /* The package, downloaded and checked. The caller deletes it. */
        public async File fetch (App app, owned Progress? progress) throws Error {
            var file = File.new_for_path (Path.build_filename (cache, app.apk.sha256 + ".apk"));
            yield download (url + path_of (app.apk.name), file, int64.min (app.apk.size, MAX_APK), app.apk.sha256,
                            (owned) progress);
            return file;
        }

        public async File? icon (App app) {
            if (app.icon == null) {
                return null;
            }
            var file = File.new_for_path (Path.build_filename (cache, "icons", app.icon.sha256));
            if (file.query_exists ()) {
                return file;
            }
            try {
                var fresh = File.new_for_path (file.get_path () + ".new");
                yield download (url + path_of (app.icon.name), fresh, int64.min (app.icon.size, MAX_ICON),
                                app.icon.sha256, null);
                fresh.move (file, FileCopyFlags.OVERWRITE);
                return file;
            } catch (Error e) {
                debug ("Icon of %s: %s", app.package, e.message);
                return null;
            }
        }

        private static string path_of (string name) throws Error {
            if (!name.has_prefix ("/") || ".." in name) {
                throw new IOError.INVALID_DATA ("The repository named a file outside itself");
            }
            return Uri.escape_string (name, "/", false);
        }

        /* Into @file, at most @limit bytes; with @sha256 the file is only kept if it is that one */
        private async void download (string address, File file, int64 limit, string? sha256, owned Progress? progress)
                throws Error {
            var message = new Soup.Message ("GET", address);
            if (message == null) {
                throw new IOError.INVALID_DATA ("Not an address: %s", address);
            }
            var input = yield http.send_async (message, Priority.DEFAULT, null);
            if (message.status_code != 200) {
                throw new IOError.FAILED ("The repository answered %u", message.status_code);
            }
            var output = yield file.replace_async (null, false, FileCreateFlags.PRIVATE);
            var sum = new Checksum (ChecksumType.SHA256);
            bool good = false;
            try {
                int64 total = 0;
                while (true) {
                    var chunk = yield input.read_bytes_async (1 << 16);
                    if (chunk.get_size () == 0) {
                        break;
                    }
                    total += chunk.get_size ();
                    if (total > limit) {
                        throw new IOError.INVALID_DATA ("The repository sent more than it announced");
                    }
                    sum.update (chunk.get_data (), chunk.get_size ());
                    size_t written;
                    yield output.write_all_async (chunk.get_data (), Priority.DEFAULT, null, out written);
                    if (progress != null) {
                        progress ((double) total / limit);
                    }
                }
                yield output.close_async ();
                if (sha256 != null && sum.get_string () != sha256.down ()) {
                    throw new IOError.INVALID_DATA ("A download doesn't match the repository's checksum");
                }
                good = true;
            } finally {
                if (!good) {
                    FileUtils.unlink (file.get_path ());
                }
            }
        }

        private async bool matches (File file, string sha256) {
            try {
                var input = yield file.read_async ();
                var sum = new Checksum (ChecksumType.SHA256);
                while (true) {
                    var chunk = yield input.read_bytes_async (1 << 20);
                    if (chunk.get_size () == 0) {
                        return sum.get_string () == sha256.down ();
                    }
                    sum.update (chunk.get_data (), chunk.get_size ());
                }
            } catch (Error e) {
                return false;
            }
        }

        private static Json.Object object_of (Bytes bytes) throws Error {
            var parser = new Json.Parser ();
            parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
            var root = parser.get_root ();
            if (root == null || root.get_node_type () != OBJECT) {
                throw new IOError.INVALID_DATA ("The repository's index is not understood");
            }
            return root.get_object ();
        }

        /* Parsing tens of megabytes would stop the window */
        private async App[] parse (string path) throws Error {
            App[] apps = {};
            Error? failure = null;
            var thread = new Thread<void> ("fdroid-index", () => {
                try {
                    var parser = new Json.Parser ();
                    parser.load_from_mapped_file (path);
                    apps = read_index (parser.get_root (), Intl.get_language_names ());
                } catch (Error e) {
                    failure = e;
                }
                Idle.add (parse.callback);
            });
            yield;
            thread.join ();
            if (failure != null) {
                throw failure;
            }
            return apps;
        }
    }

    private Json.Object? child (Json.Object? object, string name) {
        if (object == null || !object.has_member (name) || object.get_member (name).get_node_type () != OBJECT) {
            return null;
        }
        return object.get_object_member (name);
    }

    private string[] strings (Json.Object object, string name) {
        string[] found = {};
        if (object.has_member (name) && object.get_member (name).get_node_type () == ARRAY) {
            foreach (var node in object.get_array_member (name).get_elements ()) {
                var text = node.get_string ();
                if (text != null) {
                    found += text;
                }
            }
        }
        return found;
    }

    private Remote? remote (Json.Object? file) {
        if (file == null) {
            return null;
        }
        var name = file.get_string_member_with_default ("name", "");
        var sha256 = file.get_string_member_with_default ("sha256", "");
        var size = file.get_int_member_with_default ("size", 0);
        if (name == "" || !Regex.match_simple ("\\A[0-9a-fA-F]{64}\\z", sha256) || size <= 0) {
            return null;
        }
        return new Remote () { name = name, sha256 = sha256.down (), size = size };
    }

    /* The entry of a per-language table that suits the user best */
    private unowned Json.Node? localized (Json.Object? table, string[] languages) {
        if (table == null || table.get_size () == 0) {
            return null;
        }
        var keys = table.get_members ();
        foreach (unowned var language in languages) {
            var tag = language.split (".")[0].replace ("_", "-");
            if (table.has_member (tag)) {
                return table.get_member (tag);
            }
            foreach (unowned var key in keys) {
                if (key.has_prefix (tag + "-")) {
                    return table.get_member (key);
                }
            }
        }
        return table.has_member ("en-US") ? table.get_member ("en-US") : table.get_member (keys.data);
    }

    private string text (Json.Object metadata, string name, string[] languages) {
        unowned var node = localized (child (metadata, name), languages);
        return node != null ? node.get_string () ?? "" : "";
    }

    /* F-Droid's descriptions have a little HTML; show them as plain text */
    public string plain (string html) {
        try {
            var text = new Regex ("<\\s*(br|/p|/li|/h[1-6])[^>]*>").replace (html, -1, 0, "\n");
            text = new Regex ("<[^>]*>").replace (text, -1, 0, "");
            return text.replace ("&lt;", "<").replace ("&gt;", ">").replace ("&quot;", "\"").replace ("&#39;", "'")
                      .replace ("&amp;", "&").strip ();
        } catch (RegexError e) {
            return "";
        }
    }

    /* The newest stable version Android here can run, signed by the app's usual signer: another signature can't
     * update what is installed */
    private bool choose_version (App app, Json.Object versions, string? preferred_signer) {
        foreach (unowned var id in versions.get_members ()) {
            var version = child (versions, id);
            var manifest = child (version, "manifest");
            var apk = remote (child (version, "file"));
            if (manifest == null || apk == null || strings (version, "releaseChannels").length > 0) {
                continue;
            }
            var code = manifest.get_int_member_with_default ("versionCode", 0);
            var sdk = child (manifest, "usesSdk");
            var needs = sdk != null ? sdk.get_int_member_with_default ("minSdkVersion", 1) : 1;
            var native = strings (manifest, "nativecode");
            var signer = child (manifest, "signer");
            if (code <= app.version_code || needs > SDK
                || (native.length > 0 && !("x86_64" in native) && !("x86" in native))
                || (preferred_signer != null && signer != null && !(preferred_signer in strings (signer, "sha256")))) {
                continue;
            }
            app.version_code = code;
            app.version_name = manifest.get_string_member_with_default ("versionName", code.to_string ());
            app.apk = apk;
            var anti = child (version, "antiFeatures");
            string[] features = {};
            if (anti != null) {
                foreach (unowned var feature in anti.get_members ()) {
                    features += feature;
                }
            }
            app.anti_features = features;
        }
        return app.apk != null;
    }

    public App[] read_index (Json.Node? root, string[] languages) throws Error {
        var packages = root != null && root.get_node_type () == OBJECT ? child (root.get_object (), "packages") : null;
        if (packages == null) {
            throw new IOError.INVALID_DATA ("The repository's index is not understood");
        }
        App[] apps = {};
        foreach (unowned var package in packages.get_members ()) {
            var entry = child (packages, package);
            var metadata = child (entry, "metadata");
            var versions = child (entry, "versions");
            if (!Packages.valid (package) || metadata == null || versions == null) {
                continue;
            }
            var app = new App () {
                package = package,
                name = plain (text (metadata, "name", languages)),
                summary = plain (text (metadata, "summary", languages)),
                description = plain (text (metadata, "description", languages)),
                categories = strings (metadata, "categories"),
                updated = metadata.get_int_member_with_default ("lastUpdated", 0)
            };
            var preferred = metadata.has_member ("preferredSigner")
                ? metadata.get_string_member ("preferredSigner") : null;
            if (!choose_version (app, versions, preferred)) {
                continue;
            }
            if (app.name == "") {
                app.name = package;
            }
            unowned var icon = localized (child (metadata, "icon"), languages);
            app.icon = icon != null && icon.get_node_type () == OBJECT ? remote (icon.get_object ()) : null;
            apps += app;
        }
        return apps;
    }

    /* The versions installed from the store. Android doesn't report them, so they are remembered here. */
    public class Installed : Object {
        private string path;
        private KeyFile file = new KeyFile ();

        public Installed (string? path = null) {
            this.path = path ?? Path.build_filename (Environment.get_user_data_dir (), "fdroid-installed.ini");
            try {
                file.load_from_file (this.path, NONE);
            } catch (Error e) {
                debug ("%s", e.message);
            }
        }

        public int64 version (string package) {
            try {
                return file.get_int64 ("versions", package);
            } catch (KeyFileError e) {
                return 0;
            }
        }

        public void record (string package, int64 version) {
            file.set_int64 ("versions", package, version);
            save ();
        }

        public void forget (string package) {
            try {
                file.remove_key ("versions", package);
                save ();
            } catch (KeyFileError e) {
                debug ("%s", e.message);
            }
        }

        private void save () {
            try {
                DirUtils.create_with_parents (Path.get_dirname (path), 0700);
                file.save_to_file (path);
            } catch (Error e) {
                warning ("%s", e.message);
            }
        }
    }
}
