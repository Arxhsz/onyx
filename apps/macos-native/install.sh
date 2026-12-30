#!/bin/zsh
# Run this in Terminal on the Mac: signs Onyx with your own Apple certificate, puts it in Applications and opens it.
# macOS may ask to use the certificate; that window is macOS's own.
cd "$(dirname "$0")" || exit 1
app=build/Release/Onyx.app
[[ -d $app ]] || ./build.sh Release || exit 1
who=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
if [[ -n $who ]] && codesign --force --sign "$who" "$app"; then echo "Signed with your certificate."
else codesign --force --sign - "$app"; echo "Signed for this Mac only. After an update macOS may ask again for permissions and the Keychain."; fi
codesign --verify "$app" || exit 1
osascript -e 'if application id "app.onyx.mac" is running then tell application id "app.onyx.mac" to quit' 2>/dev/null
sleep 1
rm -rf /Applications/Onyx.app.new
cp -Rc "$app" /Applications/Onyx.app.new || exit 1
if [[ -d /Applications/Onyx.app ]]; then
  [[ $(defaults read /Applications/Onyx.app/Contents/Info CFBundleIdentifier) == app.onyx.mac ]] || { echo "Another app called Onyx is in Applications. Nothing was replaced."; exit 1; }
  rm -rf /Applications/Onyx.app
fi
mv /Applications/Onyx.app.new /Applications/Onyx.app && open /Applications/Onyx.app && echo "Onyx is in Applications."
