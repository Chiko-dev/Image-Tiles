#!/usr/bin/env bash
# Drives the real release APK and the integration test on an emulator.
set -euo pipefail
mkdir -p shots
adb install -r app-release.apk
adb push test/fixtures/drawing.png /sdcard/Pictures/drawing.png
adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE \
  -d file:///sdcard/Pictures/drawing.png >/dev/null || true
sleep 5
id=$(adb shell content query --uri content://media/external/images/media --projection _id |
  tr -d '\r' | sed -n 's/.*_id=\([0-9]*\).*/\1/p' | tail -1)
echo "shared image id: $id"
adb logcat -c
adb shell am start -W -a android.intent.action.VIEW -t image/png \
  -d "content://media/external/images/media/$id" --grant-read-uri-permission \
  -n dev.chiko.image_tiles/.MainActivity
sleep 12
adb exec-out screencap -p > shots/release-opened-from-other-app.png
adb logcat -d | grep -E "FATAL|E/flutter|AndroidRuntime" || echo "no crashes logged"
adb shell pidof dev.chiko.image_tiles
adb uninstall dev.chiko.image_tiles

(sleep 1; while true; do adb exec-out screencap -p > shots/next.png 2>/dev/null &&
  mv shots/next.png shots/test-last.png; sleep 3; done) &
watcher=$!
flutter test integration_test/app_test.dart -d emulator-5554 || { kill $watcher; exit 1; }
kill $watcher || true
