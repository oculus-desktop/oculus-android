# oculus-android

Optional Android apps for Oculus Desktop, on Waydroid. Design and test results: `../docs/android-apps-spikes.md`.

| Where | What |
|---|---|
| `waydroid/` | Parental controls inside Waydroid: two modules and `hooks.patch` against 1.6.3. Policy is malcontent's: `android/<package>` entries in the app filter, and `AllowUserInstallation`. |
| `dpc/` | The device manager inside Android that carries the policy out. `dpc/build.sh` builds it (JDK, build tools, API 33). |
| `service` | What the app does outside its sandbox (oculus-app-services): setup, erase, shared folders. |
| `src/bridge` | `com.oculusdesktop.AndroidBridge`: what the sandboxed app may ask of `waydroid`. |
| `src/app`, `com.oculusdesktop.Android.yml` | The sandboxed app: set up, list, open, remove, install APKs, Play links, turn off, erase. |
| `src/fdroid`, `src/app/Store.vala` | The F-Droid store: pinned repository key, checksummed downloads, no older lists. Updates are offered for apps installed from it. Tests use a locally signed stand-in (`tests/make-fdroid-fixture.py`); the real index of 2026-12-19 verified and parsed (4752 apps, 1 s, 449 MB peak memory). |
| `data/oculus-android.cil` | SELinux: without it Waydroid's service can't read the policy, and stops Android for everyone. |

    meson setup build && meson test -C build
    tests/screenshots.sh build OUTPUT_DIR    # on the host, off-screen, against stand-in services

In a toolbox, run as your own user (`podman exec --user`), or `build/` ends up owned by another.

## Release pieces

| Where | What |
|---|---|
| `packages/specs/oculus-waydroid/` | Waydroid rebuild: parental hooks and hardening patches. The spec itself comes from Fedora's source package (`scripts/apply-source-rpm.sh waydroid <srpm>`) |
| `packages/specs/oculus-android/` | This component's RPM; needs the signing key secrets, and a `27.0-1` tag of this repository |
| `flatpak-remote/android-images/` | The Android image extensions, and NVIDIA rendering (release files of `waydroid-nvidia`, untested on real hardware) |
| `oculus-app-services` | Runs the app's service and actions; the app is listed with `host_service: true` |
| `os-image` | Installs them, leaves Waydroid's service off |

Order: tag this repository, then packages, then os-image. `apps.yml` does not list the app yet.

## The parent's side

- **Apps:** the root service writes what Android says it has to `/var/lib/waydroid/oculus/apps-<uid>.json`; `oculus-familyd`
  adds them to the account's applications, and Screen Time blocks them as `android/<package>`.
- **Ask a Parent:** for a blocked app (from the desktop's notification) and to install one (F-Droid and Play links in the
  app). An approval is an `android-install/<package>` entry; installs open until that package is there, and anything
  else that arrives meanwhile is removed.
- **Web filter:** `oculus_dns.py` runs as the account and nftables sends Android's lookups to it.

Not written: the camera (see `docs/android-apps-spikes.md`) and translations.

## Attribution

The Android robot is reproduced or modified from work created and shared by Google and used according to terms described
in the [Creative Commons 3.0 Attribution License](https://creativecommons.org/licenses/by/3.0/). It is used in the app's
icon (`data/app/icons/`). Android is a trademark of Google LLC.
