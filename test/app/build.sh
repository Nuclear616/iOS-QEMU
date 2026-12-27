#!/usr/bin/env bash
# Build hello.c, a small app for iPhone OS 2.0 and later, as an .ipa file to test the import of apps with.
# Usage: test/app/build.sh <qemu-source-directory> <output file>
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CONTRIB="$(cd "${1:?Pass the checked-out samhenrigold/qemu-ios source directory}" && pwd)/contrib"
OUTPUT="${2:?Pass the output file}"
mkdir -p "$(dirname "$OUTPUT")"
OUTPUT="$(cd "$(dirname "$OUTPUT")" && pwd)/$(basename "$OUTPUT")"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Payload/Hello.app"
mkdir -p "$WORK/sdk/usr/lib" "$APP"
ln -s "$(xcrun --sdk iphoneos --show-sdk-path)/usr/include" "$WORK/sdk/usr/include"
# With version 2.0, it also finds the headers of the compiler for the start of the program.
export ARMV6_SDK="$WORK/sdk" TMPDIR="$WORK" LEGACY_LINK=1 GUEST_API_VERSION=2.0

stub() { # <name> <path on the device> <symbols>
  printf -- "--- !tapi-tbd\ntbd-version: 4\ntargets: [ armv7-ios ]\ninstall-name: '%s'\nexports:\n  - targets: [ armv7-ios ]\n    symbols: [ %s ]\n...\n" \
    "$2" "$3" > "$WORK/sdk/usr/lib/lib$1.tbd"
}
stub System /usr/lib/libSystem.B.dylib "dyld_stub_binder, _exit, _dlsym"
stub objc /usr/lib/libobjc.A.dylib \
  "_objc_getClass, _sel_registerName, _objc_msgSend, _objc_allocateClassPair, _objc_registerClassPair, _class_addMethod"
frameworks=/System/Library/Frameworks
stub UIKit $frameworks/UIKit.framework/UIKit _UIApplicationMain
stub Foundation $frameworks/Foundation.framework/Foundation _NSHomeDirectory
stub CoreFoundation $frameworks/CoreFoundation.framework/CoreFoundation _CFStringCreateWithCString

for GUEST_ARCH in armv6 armv7; do
  export GUEST_ARCH
  . "$CONTRIB/armv6-toolchain/armv6.sh"
  cc6 "$HERE/hello.c" "$WORK/$GUEST_ARCH.o" -isystem "$(xcrun clang -print-resource-dir)/include"
  # As link6 does it, but without its start routine, whose calls get lazy pointers, which the dyld of version 2 can't
  # bind in a program like this.
  xcrun ld -arch armv7 -execute -no_pie -e __start -platform_version ios 9.0 9.0 -no_function_starts \
    -no_data_in_code_info -no_uuid -syslibroot "$ARMV6_SDK" -L"$ARMV6_SDK/usr/lib" -lSystem "$WORK/$GUEST_ARCH.o" \
    -lobjc -lUIKit -lFoundation -lCoreFoundation -o "$WORK/$GUEST_ARCH"
  machotool mkold "$WORK/$GUEST_ARCH" --subtype "$([ "$GUEST_ARCH" = armv7 ] && echo 9 || echo 6)" --legacy
done
xcrun lipo -create "$WORK/armv6" "$WORK/armv7" -output "$APP/Hello"
chmod 755 "$APP/Hello"
ldid -S -Icom.nuclear616.hello "$APP/Hello"
file "$APP/Hello"
cat > "$APP/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleDisplayName</key><string>Hello</string>
<key>CFBundleExecutable</key><string>Hello</string>
<key>CFBundleIdentifier</key><string>com.nuclear616.hello</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>Hello</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1.0</string>
<key>LSRequiresIPhoneOS</key><true/>
<key>MinimumOSVersion</key><string>2.0</string>
</dict></plist>
PLIST
printf 'APPL????' > "$APP/PkgInfo"
sips -z 57 57 "$HERE/../../Sources/Assets.xcassets/AppIcon.appiconset/icon.png" --out "$APP/Icon.png" > /dev/null
rm -f "$OUTPUT"
(cd "$WORK" && zip -qr "$OUTPUT" Payload)
unzip -l "$OUTPUT"
