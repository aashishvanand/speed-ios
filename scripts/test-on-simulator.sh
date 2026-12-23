#!/bin/sh
# Runs the CFSpeedKit tests on a simulator: test-on-simulator.sh iOS iPhone
#                                            test-on-simulator.sh tvOS "Apple TV"
#
# Uses whichever matching simulator is installed rather than a hard-coded
# model name, which changes between Xcode releases.
set -eu

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <platform> <device name prefix>" >&2
  exit 2
fi
platform=$1
device=$2
cd "$(dirname "$0")/../Packages/CFSpeedKit"

id=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
platform, device = sys.argv[1:]
devs = json.load(sys.stdin)["devices"]
ids = [d["udid"] for k, v in sorted(devs.items(), reverse=True) if f".{platform}-" in k
       for d in v if d["name"].startswith(device)]
if not ids:
    sys.exit(f"error: no available {platform} simulator named {device}")
print(ids[0])' "$platform" "$device")

# Boot first: a simulator still booting freezes the first seconds of the test
# run and trips the timing assertions. Shut it down after, so it doesn't slow
# whatever runs next, unless it was already running for someone else.
# (`simctl boot` succeeds on a running simulator too, so check first.)
if ! xcrun simctl list devices booted | grep -q "$id"; then
  xcrun simctl boot "$id"
  trap 'xcrun simctl shutdown "$id" || true' EXIT
fi
xcrun simctl bootstatus "$id" -b

# One test at a time: the runner tests measure real elapsed time, and running
# every suite at once starves them on a CI simulator.
xcodebuild test \
  -scheme CFSpeedKit \
  -parallel-testing-enabled NO \
  -destination "platform=$platform Simulator,id=$id"
