#!/usr/bin/env bash
# Installs a release APK on a connected device or emulator, starts it and fails
# if a plugin did not register or the app crashed.
#
#   tool/smoke_test.sh new.apk [previous-release.apk]
#
# With a previous APK it installs that first and then upgrades in place, which
# fails on a changed signing key or a lower version code. Without one it keeps
# whatever is installed, so on your own phone your library is left alone.
# With one, the app is UNINSTALLED first: use a test device or emulator.
set -euo pipefail

APP=dev.aloud.aloud
NEW="${1:?usage: smoke_test.sh new.apk [previous.apk]}"
PREVIOUS="${2:-}"

launch() {
  adb logcat -c
  adb shell wm dismiss-keyguard >/dev/null 2>&1 || true
  adb shell am start -W -S --activity-clear-task -n "$APP/.MainActivity"
  sleep 15
  adb logcat -d > smoke-logcat.txt
  if grep -E "Error registering plugin|MissingPluginException|Invalid component registrar|Could not instantiate .*Registrar|FATAL EXCEPTION" smoke-logcat.txt; then
    echo "SMOKE TEST FAILED: see the lines above (full log: smoke-logcat.txt)"
    exit 1
  fi
  if ! adb shell pidof "$APP" >/dev/null; then
    echo "SMOKE TEST FAILED: the app is not running (log: smoke-logcat.txt)"
    echo "--- Aloud / Flutter / Crash logcat lines ---"
    grep -iE "aloud|flutter|MainActivity|AndroidRuntime|FATAL|Fatal signal|SIGABRT|SIGSEGV|tombstone|ActivityTaskManager.*aloud|Start proc.*aloud" smoke-logcat.txt | head -n 150 || true
    echo "--- Processes ---"
    adb shell ps -A | grep -iE "aloud|flutter" || true
    exit 1
  fi
}

adb wait-for-device
if [ -n "$PREVIOUS" ]; then
  adb uninstall "$APP" >/dev/null 2>&1 || true
  adb install "$PREVIOUS"
  # Avoid leaving PermissionController's GrantPermissionsActivity on top of the
  # task after am force-stop, which swallows the post-upgrade launch intent.
  adb shell pm grant "$APP" android.permission.POST_NOTIFICATIONS >/dev/null 2>&1 || true
  adb shell wm dismiss-keyguard >/dev/null 2>&1 || true
  adb shell am start -W -n "$APP/.MainActivity"
  sleep 10
  adb shell am force-stop "$APP"
fi
adb install -r "$NEW"
launch
echo "Smoke test passed."
