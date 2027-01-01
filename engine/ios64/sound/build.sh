#!/usr/bin/env bash
# Builds the sound driver of 64-bit iOS. It needs only clang and a linker, no SDK.
# Usage: engine/ios64/sound/build.sh <output file>      (LLD: the linker, if not ld64.lld)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)" WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
library() { # <install name> <symbols>: what the linker has to know of one of the system's
  printf -- "--- !tapi-tbd\ntbd-version: 4\ntargets: [ arm64-ios ]\ninstall-name: '%s'\nexports:\n  - targets: [ arm64-ios ]\n    symbols: [ %s ]\n...\n" "$1" "$2"
}
library /usr/lib/libSystem.B.dylib "_mach_absolute_time, _mach_timebase_info, _memcmp, _memcpy, _memset, _sysctlbyname, _dyld_get_program_sdk_version, dyld_stub_binder" > "$WORK/libSystem.tbd"
library /System/Library/Frameworks/CoreFoundation.framework/CoreFoundation \
  "_kCFAllocatorDefault, _CFStringCreateWithCString, _CFUUIDGetConstantUUIDWithBytes, _CFEqual, _CFRelease" > "$WORK/CoreFoundation.tbd"
clang -target arm64-apple-ios9.0 -Os -std=gnu11 -ffreestanding -fno-stack-protector -fvisibility=hidden -Wall -Wno-multichar -c "$HERE/sound.c" -o "$WORK/sound.o"
${LLD:-ld64.lld} -arch arm64 -platform_version ios 9.0 9.0 -bundle -adhoc_codesign -o "$1" "$WORK/sound.o" "$WORK/libSystem.tbd" "$WORK/CoreFoundation.tbd"
