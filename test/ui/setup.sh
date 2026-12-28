#!/bin/bash
# Usage: setup.sh <UITest.app> <catalog> <guest tools> <id>...
# Sets devices up in the simulator, with the firmware from Apple.
set -euo pipefail
APP="$1"
export SIMCTL_CHILD_UI_TEST_CATALOG="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
export SIMCTL_CHILD_UI_TEST_TOOLS="$(cd "$3" && pwd)"
shift 3
WORK="$(mktemp -d)"
export SIMCTL_CHILD_UI_TEST_BOOTROMS="$WORK/bootroms" SIMCTL_CHILD_UI_TEST_IPSW="$WORK/firmware.ipsw"
mkdir -p "$SIMCTL_CHILD_UI_TEST_BOOTROMS"
for file in n72ap_v1/bootrom_240_4 n45ap_v1/bootrom_s5l8900; do
    curl -fsSL -o "$SIMCTL_CHILD_UI_TEST_BOOTROMS/$(basename "$file")" \
        "https://github.com/devos50/qemu-ios/releases/download/$file"
done
device="$(xcrun simctl create SetupTest "iPhone 16")"
xcrun simctl bootstatus "$device" -b > /dev/null
xcrun simctl install "$device" "$APP"
failures=0
for id in "$@"; do
    curl -fsSL -o "$WORK/firmware.ipsw" "$(python3 -c '
import json, sys
entries = json.load(open(sys.argv[1]))["entries"]
print(next(e["source"]["url"] for e in entries if e["id"] == sys.argv[2]))' "$SIMCTL_CHILD_UI_TEST_CATALOG" "$id")"
    : > "$WORK/log"
    # Shows what the app does if it takes too long to open the disk.
    (
        until grep -aq "SETUP_TEST opens the disk" "$WORK/log"; do sleep 1; done
        for turn in 1 2 3 4; do
            sleep 8
            grep -aq "SETUP_TEST opened the disk\|SETUP_TEST failed" "$WORK/log" && exit
            pid="$(pgrep -f 'UITest.app/UITest' | tail -n 1)"
            sample "$pid" 2 -file "$WORK/sample" > /dev/null 2>&1 || true
            # Only the thread that does it
            python3 - "$WORK/sample" <<'PYTHON'
import re, sys
text = open(sys.argv[1], errors="replace").read().split("Call graph:")[-1]
for thread in re.split(r"\n(?= +\d+ Thread_)", text):
    if "StoredDisk" in thread or "DeviceDisk" in thread:
        print("\n".join(line[:200] for line in thread.split("\n")[:60]))
PYTHON
        done
        sleep 60
        kill "$pid" || true
    ) &
    watch=$!
    SIMCTL_CHILD_UI_TEST_SETUP="$id" xcrun simctl launch --console-pty --terminate-running-process \
        "$device" test.ui > "$WORK/log" 2>&1 || true
    kill "$watch" 2> /dev/null || true
    grep -a "SETUP_TEST memory\|SETUP_TEST takes\|SETUP_TEST opened" "$WORK/log" || true
    if grep -aq "SETUP_TEST opened the disk" "$WORK/log" && ! grep -aq "SETUP_TEST failed" "$WORK/log"; then
        echo "$id works"
    else
        echo "$id does not work:"
        tail -n 30 "$WORK/log"
        failures=$((failures + 1))
    fi
done
xcrun simctl delete "$device"
rm -rf "$WORK"
exit $((failures > 0))
