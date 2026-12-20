#!/bin/sh
# Pictures of the app's states against stand-in services, off-screen:  screenshots.sh BUILD_DIR OUTPUT_DIR
# Needs mutter, dbus-run-session and python3-gobject.
here=$(cd "$(dirname "$0")" && pwd) build=$(realpath "$1") out=$(realpath "$2")
# A repository signed with a throwaway key, served on this computer only
fixture=$(mktemp -d)
python3 -I "$here/make-fdroid-fixture.py" "$fixture" || exit 1
python3 -I -m http.server --bind 127.0.0.1 --directory "$fixture/repo" 8765 >"$out/http.log" 2>&1 &
server=$!
trap 'kill $server; rm -rf "$fixture"' EXIT
for state in "folders:Gapps"  "setup:" "apps:Gapps" "unavailable:none" "store:Gapps" "install:Gapps" "details:Gapps"; do
    name=${state%%:*} variant=${state#*:}
    "$here/../../.build/offscreen.sh" cairo dbus-run-session -- sh -c '
        export DBUS_SYSTEM_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS"
        [ "$3" = none ] || { python3 -I "$1/fake-services.py" "$3" & fake=$!; sleep 1; }
        case "$5" in
            store|install|details)
                timeout 20 "$2" "$4" http://127.0.0.1:8765 "$(cat "$6/fingerprint")" "$6/cache-$5" "$5" ;;
            folders) SCREENSHOT_PAGE=folders timeout 20 "$2" "$4" ;;
            *) timeout 20 "$2" "$4" ;;
        esac
        rc=$?
        [ -z "${fake:-}" ] || kill "$fake"
        exit $rc
    ' sh "$here" "$build/src/screenshot-app" "$variant" "$out/$name.png" "$name" "$fixture" >"$out/$name.log" 2>&1
    echo "$name: exit $?"
    grep -E "CRITICAL|ERROR|oculus-android.*WARNING" "$out/$name.log" | head -3
done
