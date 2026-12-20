/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using OculusAndroid;

string dir;

delegate void Body () throws Error;

/* Runs an async load to its end, serving requests meanwhile */
Fdroid.App[] load (Fdroid.Repo repo, bool online) throws Error {
    var loop = new MainLoop ();
    AsyncResult? result = null;
    repo.load.begin (online, (obj, res) => {
        result = res;
        loop.quit ();
    });
    loop.run ();
    return repo.load.end (result);
}

Fdroid.App find (Fdroid.App[] apps, string package) {
    foreach (var app in apps) {
        if (app.package == package) {
            return app;
        }
    }
    error ("No %s", package);
}

void refused (Fdroid.Repo repo, bool online, string because) {
    try {
        load (repo, online);
        error ("Accepted: %s", because);
    } catch (Error e) {
        assert_true (because in e.message);
    }
}

void copy (string from, string to) throws Error {
    File.new_for_path (from).copy (File.new_for_path (to), FileCopyFlags.OVERWRITE);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/fdroid/repository", () => {
        try {
            dir = DirUtils.make_tmp ("fdroid-XXXXXX");
            var script = Path.build_filename (Environment.get_variable ("FIXTURE_SCRIPTS"), "make-fdroid-fixture.py");
            var make = new Subprocess (NONE, "python3", "-I", script, dir);
            make.wait_check ();
            string fingerprint;
            FileUtils.get_contents (dir + "/fingerprint", out fingerprint);

            var server = new Soup.Server ("server-header", "test");
            server.add_handler ("/repo", (s, message, path) => {
                uint8[] data;
                try {
                    FileUtils.get_data (dir + path, out data);
                    message.set_status (200, null);
                    message.set_response ("application/octet-stream", COPY, data);
                } catch (FileError e) {
                    message.set_status (404, null);
                }
            });
            server.listen_local (0, IPV4_ONLY);
            var url = server.get_uris ().data.to_string () + "repo";
            var repo = new Fdroid.Repo (url, fingerprint, dir + "/cache");

            refused (repo, false, "No such file");
            var apps = load (repo, true);
            assert_cmpint (apps.length, CompareOperator.EQ, 2);
            var notes = find (apps, "org.example.notes");
            // Not the beta, the one for a newer Android, or the one for another processor
            assert_cmpint ((int) notes.version_code, CompareOperator.EQ, 3);
            assert_cmpstr (notes.description, CompareOperator.EQ, "Write things down.\n\nFree & open.");
            assert_cmpint (load (repo, false).length, CompareOperator.EQ, 2);

            var loop = new MainLoop ();
            AsyncResult? result = null;
            repo.fetch.begin (notes, null, (obj, res) => { result = res; loop.quit (); });
            loop.run ();
            string content;
            FileUtils.get_contents (repo.fetch.end (result).get_path (), out content);
            assert_cmpstr (content, CompareOperator.EQ, "notes three");

            // A package swapped on the server is not kept
            FileUtils.set_contents (dir + "/repo/org.example.notes_3.apk", "notes thref");
            repo.fetch.begin (notes, null, (obj, res) => { result = res; loop.quit (); });
            loop.run ();
            try {
                repo.fetch.end (result);
                error ("Accepted a changed package");
            } catch (Error e) {
                assert_true ("checksum" in e.message);
            }

            refused (new Fdroid.Repo (url, string.nfill (64, '0'), dir + "/other"), true, "expected key");
            string[,] bad = { { "contents", "contents were changed" }, { "manifest", "manifest was changed" },
                              { "signature", "expected key" }, { "unsigned", "expected key" } };
            for (var i = 0; i < bad.length[0]; i++) {
                copy ("%s/bad-%s.jar".printf (dir, bad[i, 0]), dir + "/repo/entry.jar");
                refused (repo, true, bad[i, 1]);
            }
            // A list older than one already seen
            FileUtils.set_contents (dir + "/cache/timestamp", "9999");
            refused (repo, false, "older list");

            var installed = new Fdroid.Installed (dir + "/installed.ini");
            installed.record ("org.example.notes", 3);
            assert_cmpint ((int) new Fdroid.Installed (dir + "/installed.ini").version ("org.example.notes"),
                           CompareOperator.EQ, 3);
            installed.forget ("org.example.notes");
            assert_cmpint ((int) installed.version ("org.example.notes"), CompareOperator.EQ, 0);
        } catch (Error e) {
            error ("%s", e.message);
        }
    });
    return Test.run ();
}
