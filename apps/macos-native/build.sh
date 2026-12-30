#!/bin/zsh
# Builds Onyx.app: ./build.sh Debug|Release. One Xcode build at a time on this Mac, and never on a nearly full disk.
cd "$(dirname "$0")" || exit 1
kind=${1:-Release}
free=$(df -m . | awk 'NR==2 {print $4}')  # a build takes about 500 MB
[[ $free -lt 1300 ]] && { echo "Only $free MB free; not building."; exit 1; }
for i in {1..60}; do pgrep -x xcodebuild >/dev/null || break; echo "another build is running"; sleep 10; done
pgrep -x xcodebuild >/dev/null && { echo "gave up waiting"; exit 1; }
python3 make_project.py || exit 1
out=$(nice xcodebuild -jobs 4 -project Onyx.xcodeproj -target Onyx -configuration $kind SYMROOT="$PWD/build" OBJROOT="$PWD/build/obj" build 2>&1 | grep -E "error:|BUILD|warning: unre" | sort -u | head -40)
echo "$out"
[[ $out == *"BUILD SUCCEEDED"* ]] || exit 1
app="build/$kind/Onyx.app"
[[ -d $app ]] || exit 1
rm -rf "$app/Contents/Resources/engine"
[[ -d engine ]] || cp -Rc ~/Applications/Onyx.app/Contents/Resources/engine engine || cp -Rc /Applications/Onyx.app/Contents/Resources/engine engine || exit 1  # the installed app has one
cp -Rc engine "$app/Contents/Resources/engine" || exit 1   # a clone, so it takes no extra space here
codesign --force --sign - "$app" && codesign --verify "$app" && echo "built $app"
