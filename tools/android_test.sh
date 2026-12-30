set -e
adb shell settings put global hide_error_dialogs 1  # the emulator's own home screen is often too slow, and its dialog would cover the app
sleep 40
cd apps/android/app/build/outputs/apk
adb install -r debug/app-debug.apk
adb install -r androidTest/debug/app-debug-androidTest.apk
adb shell am instrument -w app.onyx.client.test/androidx.test.runner.AndroidJUnitRunner | tee /tmp/said
cd - >/dev/null
adb pull /sdcard/Android/data/app.onyx.client/files/shots android-shots || true
adb logcat -d -b crash | tail -60
adb logcat -d -b main,system -s AndroidRuntime:E chromium:W ActivityManager:W libc:F lowmemorykiller:I | tail -30
grep -q "^OK (" /tmp/said
