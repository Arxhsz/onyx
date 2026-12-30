#!/bin/zsh
# Runs on the Mac: compile for a real iPhone without signing.
cd ${0:A:h} || exit 1
while pgrep -x xcodebuild >/dev/null; do sleep 5; done  # one build at a time on this Mac
xcodebuild -jobs 4 -project HomeAgent.xcodeproj -scheme HomeAgent -destination generic/platform=iOS -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO build > build.log 2>&1
grep -E '^/.*(error|warning):|BUILD' build.log | sort -u | sed 's|.*/HomeAgent/HomeAgent/||' | head -40
