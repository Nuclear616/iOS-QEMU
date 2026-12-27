#!/usr/bin/env bash
# Build probe.c for the iPhone 5 in three kinds: plain, with the entitlement for debugging, and linked with the library.
# usage.c as well.
# Usage: test/app/probe.sh <qemu-source-directory> <output directory>
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CONTRIB="$(cd "${1:?Pass the checked-out samhenrigold/qemu-ios source directory}" && pwd)/contrib"
mkdir -p "${2:?Pass the output directory}"
OUTPUT="$(cd "$2" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/sdk/usr/lib"
ln -s "$(xcrun --sdk iphoneos --show-sdk-path)/usr/include" "$WORK/sdk/usr/include"
export ARMV6_SDK="$WORK/sdk" TMPDIR="$WORK" GUEST_ARCH=armv7
. "$CONTRIB/armv6-toolchain/armv6.sh"

stub() { # <name> <path on the device> <symbols>
  printf -- "--- !tapi-tbd\ntbd-version: 4\ntargets: [ armv7-ios ]\ninstall-name: '%s'\ncompatibility-version: 0\nexports:\n  - targets: [ armv7-ios ]\n    symbols: [ %s ]\n...\n" \
    "$2" "$3" > "$WORK/sdk/usr/lib/lib$1.tbd"
}
cc6 "$HERE/probe.c" "$WORK/probe.o" -isystem "$(xcrun clang -print-resource-dir)/include" -D_FORTIFY_SOURCE=0
stub mis /usr/lib/libmis.dylib _MISValidateSignatureAndCopyInfo
stub CoreFoundation /System/Library/Frameworks/CoreFoundation.framework/CoreFoundation "_CFStringCreateWithCString, _CFShow"
stub appsync /private/var/root/libappsync.dylib _none
stub System /usr/lib/libSystem.B.dylib \
  "$(xcrun nm -u "$WORK/probe.o" | awk '{ print $NF }' | grep -v "^_MIS\|^_CF" | paste -sd, - | sed 's/,/, /g'), dyld_stub_binder"

cc6 "$HERE/usage.c" "$WORK/usage.o" -isystem "$(xcrun clang -print-resource-dir)/include" -D_FORTIFY_SOURCE=0
stub System /usr/lib/libSystem.B.dylib \
  "$(xcrun nm -u "$WORK/probe.o" "$WORK/usage.o" | awk 'NF == 1 && /^_/' | grep -v "^_MIS\|^_CF" | sort -u | paste -sd, - | sed 's/,/, /g'), dyld_stub_binder"
link6 -execute "$OUTPUT/usage" "$WORK/usage.o" -e __start
ldid -S "$OUTPUT/usage"

printf '%s' '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>get-task-allow</key><true/></dict></plist>' \
  > "$WORK/debug.xml"
for kind in plain debug link; do
  mkdir -p "$OUTPUT/$kind"
  file="$OUTPUT/$kind/installd"
  link6 -execute "$file" "$WORK/probe.o" -e __start -lmis -lCoreFoundation \
    $([ "$kind" = link ] && echo "-needed-lappsync")
  ldid "-S$([ "$kind" = debug ] && echo "$WORK/debug.xml")" "$file"
  xcrun otool -L "$file"
done

# The library as in guest-tools.sh, but for the folder that it is tried in
cp "$HERE/../../engine/lighttouch/guest/appsync-rebind.h" "$CONTRIB/appsync/"
grep -q appsync-rebind "$CONTRIB/appsync/appsync.c" || echo '#include "appsync-rebind.h"' >> "$CONTRIB/appsync/appsync.c"
cc6 "$CONTRIB/appsync/appsync.c" "$WORK/appsync.o" -D_FORTIFY_SOURCE=0
link6 -dylib "$OUTPUT/libappsync.dylib" "$WORK/appsync.o" -install_name /private/var/root/libappsync.dylib \
  -undefined dynamic_lookup -not_for_dyld_shared_cache
ldid -S "$OUTPUT/libappsync.dylib"
