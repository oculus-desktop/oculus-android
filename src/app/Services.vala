/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The two services on the host; this app can reach nothing else there */
namespace OculusAndroid {
    [DBus (name = "com.oculusdesktop.Android1")]
    public interface SystemService : Object {
        public abstract string variant { owned get; }
        public signal void progress (uint percent);
        public abstract async void enable (string variant) throws Error;
        public abstract async void disable () throws Error;
        public abstract async void reset () throws Error;
        public abstract async void share_folder (string path) throws Error;
        public abstract async void unshare_folder (string name) throws Error;
        public abstract async Packages.Folder[] list_folders () throws Error;
    }

    [DBus (name = "com.oculusdesktop.AndroidBridge")]
    public interface SessionService : Object {
        public abstract async void start_session () throws Error;
        public abstract async void stop_session () throws Error;
        public abstract async Packages.App[] list_apps () throws Error;
        public abstract async void launch (string package) throws Error;
        public abstract async void uninstall (string package) throws Error;
        public abstract async void open_play_store (string package) throws Error;
        public abstract async void install_apk (UnixInputStream apk) throws Error;
        public abstract async string host_path (string path) throws Error;
        public abstract async bool can_ask () throws Error;
        public abstract async void ask_to_install (string package, string name) throws Error;
    }
}
