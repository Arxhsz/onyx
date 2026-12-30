#!/bin/zsh
# Runs on the Mac: drive the app in the iPhone 18 Pro simulator against the test server on port 8797.
cd ${0:A:h} || exit 1
while pgrep -x xcodebuild >/dev/null; do sleep 5; done  # one build at a time on this Mac
SIM=${SIM:?Set SIM to a simulator: xcrun simctl list devices}
rm -rf /tmp/homeagent
/usr/libexec/PlistBuddy -c 'Clear dict' TestInfo.plist >/dev/null 2>&1
cp Info.plist TestInfo.plist
/usr/libexec/PlistBuddy -c 'Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true' TestInfo.plist
rm -f /tmp/homeagent-cut
say -o /tmp/homeagent-speech.wav --data-format=LEI16@22050 "Build me a small website about lighthouses. Keep it simple and fast."
python3 cut_proxy.py > proxy.log 2>&1 &
PROXY=$!
sleep 1
curl -s -m 5 http://localhost:8797/status; echo
xcodebuild -jobs 4 -project HomeAgentTest.xcodeproj -scheme Drive -destination "id=$SIM" -derivedDataPath buildtest \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG ENABLE_TESTABILITY=YES ${(z)ONLY:+-only-testing:UITests/${^${(s:,:)ONLY}}} test > test.log 2>&1
kill $PROXY
grep -E 'error:|^Test Case|[*] TEST' test.log | sort -u | head -40
ls /tmp/homeagent
