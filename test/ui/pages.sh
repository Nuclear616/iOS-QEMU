#!/bin/bash
# Usage: pages.sh <UITest.app> <output folder> <address>[+<what to search for>]...
# Lets the app open web pages for a device in the simulator, and gets what the device would show. The address "youtube"
# is for what its YouTube app shows, and one after "youtube:" for the videos on that page.
set -euo pipefail
APP="$1"
OUT="$2"
shift 2
mkdir -p "$OUT"
device="$(xcrun simctl create PagesTest "iPhone 16")"
xcrun simctl bootstatus "$device" -b > /dev/null
xcrun simctl install "$device" "$APP"
SIMCTL_CHILD_UI_TEST_PAGES="$*" xcrun simctl launch --console-pty --terminate-running-process "$device" test.ui \
    > build/pages.log 2>&1 &
launch=$!
for _ in $(seq 400); do
    kill -0 "$launch" 2> /dev/null || break
    sleep 1
    if [ ! -e "$OUT/plays-1.png" ] && grep -aq "PAGES_TEST plays" build/pages.log; then
        for number in 1 2 3; do sleep 7; xcrun simctl io "$device" screenshot "$OUT/plays-$number.png" 2> /dev/null || true; done
    fi
done
kill "$launch" 2> /dev/null || true
cp "$(xcrun simctl get_app_container "$device" test.ui data)"/Documents/Pages/* "$OUT/" || true
xcrun simctl delete "$device"
grep -a "PAGES_TEST" build/pages.log || true
grep -aq "PAGES_TEST passed" build/pages.log || { tail -n 40 build/pages.log | cut -c1-300; exit 1; }
