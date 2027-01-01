#!/bin/bash
# Usage: pictures.sh <UITest.app> <output folder>
# Takes pictures of the pages in the simulator, without anything in the app and with some iOS versions.
set -euo pipefail
APP="$1"
OUT="$2"
mkdir -p "$OUT"

picture() {  # <name> <device> <arguments for the app>...
    local name="$1" device="$2"
    shift 2
    xcrun simctl terminate "$device" test.ui > /dev/null 2>&1 || true
    xcrun simctl launch "$device" test.ui "$@" > /dev/null
    sleep 4
    xcrun simctl io "$device" screenshot "$OUT/$name.png" > /dev/null 2>&1
    # Still the empty launch screen
    if [ "$(stat -f %z "$OUT/$name.png")" -lt 60000 ]; then
        sleep 8
        xcrun simctl io "$device" screenshot "$OUT/$name.png" > /dev/null 2>&1
    fi
}

for kind in iPhone iPad; do
    device="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
print([d["udid"] for system in sorted(devices) if ".iOS-" in system for d in devices[system]
       if d["name"].startswith(sys.argv[1])][-1])' "$kind")"
    xcrun simctl bootstatus "$device" -b > /dev/null
    xcrun simctl status_bar "$device" override --time 9:41 || true
    xcrun simctl install "$device" "$APP"
    picture "$kind-1-empty" "$device"
    picture "$kind-8-jit" "$device" -jit 1 -jitMethod builtIn
    picture "$kind-9-jit-pair" "$device" -jit 1 -jitMethod builtIn -canPair 1
    picture "$kind-10-jit-stikdebug" "$device" -jit 1 -jitMethod stikDebug
    picture "$kind-11-jit-cellular" "$device" -jit 1 -jitMethod builtIn -cellular 1
    files="$(xcrun simctl get_app_container "$device" test.ui data)/Documents"
    for id in n81ap-10B500 n90ap-10B329 k48ap-7B500; do
        mkdir -p "$files/Devices/$id/base"
        echo '{}' > "$files/Devices/$id/base/device.lock.json"
    done
    mkdir -p "$files/QEMUFiles/nand/cs0"
    touch "$files/QEMUFiles/bootrom_240_4" "$files/QEMUFiles/nor.bin"
    export SIMCTL_CHILD_UI_TEST_JIT=1
    picture "$kind-2-home" "$device"
    picture "$kind-3-versions" "$device" -page 1
    picture "$kind-4-version" "$device" -page 1 -expanded 2
    picture "$kind-5-devices" "$device" -page 1 -order device
    picture "$kind-6-device" "$device" -page 1 -order device -expanded m68ap
    picture "$kind-7-settings" "$device" -page 2
    picture "$kind-7-settings-speed" "$device" -page 2 -settings speed
    picture "$kind-7-settings-cellular" "$device" -page 2 -settings cellular
    picture "$kind-13-themes" "$device" -page 2 -settings themes
    picture "$kind-13-customize" "$device" -page 2 -settings themes -customize 1
    themes="liquidGlass ios18"
    [ "$kind" = iPhone ] && themes="red darkBlue graphite forest wood aqua terminal ios7 ios18 liquidGlass"
    for theme in $themes; do
        picture "$kind-13-$theme-home" "$device" -theme $theme -appearance light
        picture "$kind-13-$theme-versions" "$device" -page 1 -expanded 2 -theme $theme -appearance light
        picture "$kind-13-$theme-settings" "$device" -page 2 -theme $theme -appearance light
        case "$theme" in ios*|liquidGlass)
            picture "$kind-13-$theme-customize" "$device" -page 2 -settings themes -customize 1 -theme $theme -appearance light
            picture "$kind-13-$theme-dark-home" "$device" -theme $theme -appearance dark
            picture "$kind-13-$theme-dark-cellular" "$device" -page 2 -settings cellular -theme $theme -appearance dark
        esac
    done
    picture "$kind-14-glass-sunset" "$device" -theme liquidGlass -backdrop sunset
    picture "$kind-14-glass-aurora" "$device" -page 2 -theme liquidGlass -backdrop aurora -icons tinted -accent 16723285
    picture "$kind-14-standard-purple" "$device" -page 2 -accent 11489758 -lettering rounded
    picture "$kind-14-ios18-ocean" "$device" -page 1 -theme ios18 -backdrop ocean -lettering serif
    unset SIMCTL_CHILD_UI_TEST_JIT
    # The buttons around the screens of an iPhone 3G, 5 and 8
    for panel in 320x480 640x1136 750x1334; do
        SIMCTL_CHILD_UI_TEST_PANEL=$panel picture "$kind-12-screen-$panel" "$device"
    done
    xcrun simctl shutdown "$device"
done
