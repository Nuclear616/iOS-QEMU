#!/bin/bash
# Usage: tour.sh prepare
#        tour.sh record <DerivedData> <output folder>
#        tour.sh pad <DerivedData> <output folder>
#        tour.sh files <DerivedData> <output folder>
# Records a video of the app in the simulator while Tour.swift goes through it. "prepare" makes what the app needs to
# set an iPhone with iPhone OS 1 up, and comes before xcodegen. "pad" checks the app on an iPad which gets turned.
# "files" changes the files of a device.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [ "$1" = prepare ]; then
    mkdir -p build/tour
    python3 guest/make-catalog.py upstream-lighttouchmac/LightTouchMac/Resources/firmware-catalog.json \
        build/tour/firmware-catalog.json
    python3 guest/make-cydia.py --version-1 build/cydia-packages build/tour/cydia-1.tar.gz
    # That version runs none of the programs.
    echo '{}' > build/tour/guest-tools.json
    cp /etc/ssl/cert.pem build/tour/cacert.pem
    # An authority in the format of the engine: the sizes of the key and of the certificate, and then both
    openssl req -x509 -newkey rsa:2048 -nodes -subj "/CN=Test" -days 30 -keyout build/authority.pem \
        -outform DER -out build/authority.der 2> /dev/null
    openssl rsa -in build/authority.pem -outform DER -out build/authority-key.der 2> /dev/null
    python3 -c '
import struct
key, certificate = (open(f"build/authority{name}.der", "rb").read() for name in ("-key", ""))
with open("build/tour/authority.key", "wb") as file:
    file.write(struct.pack(">II", len(key), len(certificate)) + key + certificate)'
    exit
fi

DATA="$2"
OUT="$3"
mkdir -p "$OUT"
if [ "$1" = pad ]; then
    type="$(xcrun simctl list devicetypes | grep -o "iPad Pro 11-inch ([^)]*)" | tail -n 1)"
    device="$(xcrun simctl create Pad "$type")"
    xcrun simctl bootstatus "$device" -b > /dev/null
    echo "PAD $type"
    xcrun simctl io "$device" recordVideo --codec h264 --force "$OUT/pad.mov" 2> build/pad-recorder.log &
    recorder=$!
    result=0
    TEST_RUNNER_PAD_PICTURES="$(cd "$OUT" && pwd)" xcodebuild test-without-building -project test/ui/UITest.xcodeproj \
        -scheme Tour -configuration Release -derivedDataPath "$DATA" -destination "id=$device" \
        -only-testing:Tour/Tour/testPad > build/pad.log 2>&1 || result=$?
    kill -INT "$recorder"
    wait "$recorder" || true
    cp build/pad.log "$OUT/pad.log"
    cp "$(xcrun simctl get_app_container "$device" test.ui data)"/Documents/Devices/*/emulator.log "$OUT/pad-engine.txt" || true
    find ~/Library/Logs/DiagnosticReports -name "UITest*" -newer "$0" -exec cp {} "$OUT/" \; || true
    grep -aE "PAD_TEST|error:|failed" build/pad.log | cut -c1-300 | head -n 20 || true
    grep -aq "PAD_TEST passed" build/pad.log || { tail -n 30 build/pad.log | cut -c1-300; result=1; }
    grep -c ENGINE "$OUT/pad-engine.txt" || true
    # The simulator knows no battery, which counts as plugged in and full.
    grep -a "ENGINE power in 100" "$OUT/pad-engine.txt" || { echo "The device was not told about the battery."; result=1; }
    for side in 1 2 3 4; do
        grep -aq "ENGINE held $side" "$OUT/pad-engine.txt" || { echo "The device was not turned to side $side."; result=1; }
    done
    xcrun simctl delete "$device"
    exit "$result"
fi
if [ "$1" = files ]; then
    device="$(xcrun simctl create Files "iPhone 16")"
    xcrun simctl bootstatus "$device" -b > /dev/null
    xcrun simctl status_bar "$device" override --time 9:41 || true
    result=0
    TEST_RUNNER_PAD_PICTURES="$(cd "$OUT" && pwd)" xcodebuild test-without-building -project test/ui/UITest.xcodeproj \
        -scheme Tour -configuration Release -derivedDataPath "$DATA" -destination "id=$device" \
        -only-testing:Tour/Tour/testFiles > "$OUT/files.log" 2>&1 || result=$?
    grep -aE "FILES_TEST|^SHOWN|error:|failed" "$OUT/files.log" | cut -c1-300 | head -n 60 || true
    find ~/Library/Logs/DiagnosticReports -name "UITest*" -newer "$0" -exec cp {} "$OUT/" \; || true
    xcrun simctl delete "$device"
    exit "$result"
fi
device="$(xcrun simctl create Tour "iPhone 16")"
xcrun simctl bootstatus "$device" -b > /dev/null
xcrun simctl status_bar "$device" override --time 9:41 || true
xcrun simctl io "$device" recordVideo --codec h264 --force "$OUT/tour.mov" 2> build/tour-recorder.log &
recorder=$!
for _ in $(seq 60); do grep -q "Recording started" build/tour-recorder.log && break; sleep 1; done
echo "TOUR $(python3 -c 'import time; print(time.time())') Recording" | tee "$OUT/tour.txt"
result=0
xcodebuild test-without-building -project test/ui/UITest.xcodeproj -scheme Tour -configuration Release \
    -derivedDataPath "$DATA" -destination "id=$device" -only-testing:Tour/Tour/testTour > build/tour.log 2>&1 || result=$?
kill -INT "$recorder"
wait "$recorder" || true
grep -a "^TOUR" build/tour.log | tee -a "$OUT/tour.txt" || true
if [ "$result" != 0 ]; then
    grep -aE "error:|failed" build/tour.log | cut -c1-300 | head -n 20 || true
    tail -n 20 build/tour.log | cut -c1-300
fi
xcrun simctl delete "$device"
exit "$result"
