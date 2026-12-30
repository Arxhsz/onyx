set -e
adb shell settings put global hide_error_dialogs 1  # the emulator's own home screen is often too slow, and its dialog would cover the app
sleep 40
cd apps/android/app/build/outputs/apk
adb install -r debug/app-debug.apk
adb install -r androidTest/debug/app-debug-androidTest.apk
shots=/sdcard/Android/data/app.onyx.client/files/shots
(while sleep 6; do timeout 20 adb pull $shots "$OLDPWD/android-shots" >/dev/null 2>&1; done) &  # so the pictures are here even when the emulator dies
keep=$!
timeout 900 adb shell am instrument -w app.onyx.client.test/androidx.test.runner.AndroidJUnitRunner | tee /tmp/said || true
kill $keep || true
cd - >/dev/null
adb devices; free -m | head -2
timeout 60 adb pull $shots android-shots || true
timeout 30 adb logcat -d -b crash | tail -60
timeout 30 adb logcat -d -b main,system -s AndroidRuntime:E chromium:W ActivityManager:W libc:F lowmemorykiller:I | tail -30
grep -q "^OK (" /tmp/said
