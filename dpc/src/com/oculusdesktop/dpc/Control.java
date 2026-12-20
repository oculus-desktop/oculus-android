/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

package com.oculusdesktop.dpc;

import android.app.admin.DevicePolicyManager;
import android.content.ComponentName;
import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.database.Cursor;
import android.net.Uri;
import android.os.Binder;
import android.os.Bundle;
import android.os.UserManager;
import android.util.Base64;

import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.TreeMap;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * Commands from the host's Waydroid service, which decides the policy: this only carries it out. A content provider
 * call, because it tells who is calling: only root inside the container is accepted, not the adb user (shell). A
 * broadcast would not tell the two apart.
 */
public class Control extends ContentProvider {
    @Override
    public Bundle call(String method, String arg, Bundle extras) {
        if (Binder.getCallingUid() != android.os.Process.ROOT_UID) {
            throw new SecurityException("root only");
        }
        long identity = Binder.clearCallingIdentity();
        try {
            DevicePolicyManager dpm = getContext().getSystemService(DevicePolicyManager.class);
            ComponentName admin = new ComponentName(getContext(), Admin.class);
            switch (method) {
                case "block-installs":
                    dpm.addUserRestriction(admin, UserManager.DISALLOW_INSTALL_APPS);
                    break;
                case "allow-installs":
                    dpm.clearUserRestriction(admin, UserManager.DISALLOW_INSTALL_APPS);
                    break;
                case "suspend":
                case "unsuspend":
                    // A package that isn't installed comes back as failed: blocking it needs no work
                    dpm.setPackagesSuspended(admin, new String[] {arg}, method.equals("suspend"));
                    break;
                case "release":
                    release(dpm, admin);
                    break;
                case "lock-network":
                    // "Automatic" private DNS falls back to the host's resolver, which filters; a chosen provider or a
                    // VPN would go around it
                    dpm.setGlobalPrivateDnsModeOpportunistic(admin);
                    dpm.addUserRestriction(admin, UserManager.DISALLOW_CONFIG_PRIVATE_DNS);
                    dpm.addUserRestriction(admin, UserManager.DISALLOW_CONFIG_VPN);
                    break;
                case "unlock-network":
                    unlockNetwork(dpm, admin);
                    break;
                case "status":
                    break;
                case "list":
                    Bundle apps = new Bundle();
                    apps.putString("apps", list());
                    return apps;
                default:
                    throw new IllegalArgumentException(method);
            }
            Bundle out = new Bundle();
            out.putBoolean("owner", dpm.isDeviceOwnerApp(getContext().getPackageName()));
            return out;
        } finally {
            Binder.restoreCallingIdentity(identity);
        }
    }

    private void unlockNetwork(DevicePolicyManager dpm, ComponentName admin) {
        dpm.clearUserRestriction(admin, UserManager.DISALLOW_CONFIG_PRIVATE_DNS);
        dpm.clearUserRestriction(admin, UserManager.DISALLOW_CONFIG_VPN);
    }

    /* The apps a person can open, as base64 JSON: `content call` prints a bundle as text */
    private String list() {
        PackageManager packages = getContext().getPackageManager();
        Intent launcher = new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER);
        Map<String, String> found = new TreeMap<>();
        for (ResolveInfo entry : packages.queryIntentActivities(launcher, 0)) {
            ApplicationInfo app = entry.activityInfo.applicationInfo;
            found.put(app.packageName, packages.getApplicationLabel(app).toString());
        }
        JSONArray all = new JSONArray();
        for (Map.Entry<String, String> app : found.entrySet()) {
            try {
                all.put(new JSONObject().put("package", app.getKey()).put("name", app.getValue()));
            } catch (JSONException e) {
                throw new IllegalStateException(e);
            }
        }
        return Base64.encodeToString(all.toString().getBytes(StandardCharsets.UTF_8), Base64.NO_WRAP);
    }

    /* Suspensions and restrictions outlive the ownership, so they are undone first */
    private void release(DevicePolicyManager dpm, ComponentName admin) {
        for (ApplicationInfo app : getContext().getPackageManager().getInstalledApplications(0)) {
            dpm.setPackagesSuspended(admin, new String[] {app.packageName}, false);
        }
        dpm.clearUserRestriction(admin, UserManager.DISALLOW_INSTALL_APPS);
        unlockNetwork(dpm, admin);
        dpm.clearDeviceOwnerApp(getContext().getPackageName());
    }

    @Override public boolean onCreate() { return true; }
    @Override public Cursor query(Uri u, String[] p, String s, String[] a, String o) { return null; }
    @Override public String getType(Uri u) { return null; }
    @Override public Uri insert(Uri u, ContentValues v) { return null; }
    @Override public int delete(Uri u, String s, String[] a) { return 0; }
    @Override public int update(Uri u, ContentValues v, String s, String[] a) { return 0; }
}
