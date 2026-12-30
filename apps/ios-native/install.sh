#!/bin/zsh
# Runs on the Mac: sign Onyx with the team already in Xcode and install it on one iPhone.
cd ${0:A:h} || exit 1
while pgrep -x xcodebuild >/dev/null; do sleep 5; done  # one build at a time on this Mac
# built for this iPhone and not for any: otherwise the signing profile may only name the iPads
PHONE=${PHONE:?Set PHONE to the number of your iPhone: xcrun devicectl list devices}; TEAM=${TEAM:?Set TEAM to your Apple team, see Xcode, Settings, Accounts}
xcodebuild -project HomeAgent.xcodeproj -scheme HomeAgent -destination "id=$PHONE" -destination-timeout 60 -derivedDataPath build \
  DEVELOPMENT_TEAM=$TEAM -allowProvisioningUpdates -allowProvisioningDeviceRegistration build > sign.log 2>&1
rc=$?
grep -E 'error|errSec|BUILD|Provisioning Profile:' sign.log | head -30
[ $rc -eq 0 ] || exit $rc
xcrun devicectl device install app --device $PHONE build/Build/Products/Release-iphoneos/HomeAgent.app
