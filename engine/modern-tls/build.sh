#!/bin/bash
# Usage: build.sh <work folder> <prefix>
# Builds lib/libmodern-tls.a and include/modern-tls.h, with CC, AR and RANLIB, for example for iOS. Mbed TLS 3.6 is in
# the library. All its functions get names of their own, as the emulators have Mbed TLS 2.28 as well.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="$1"
PREFIX="$2"
CC="${CC:-cc}" AR="${AR:-ar}" RANLIB="${RANLIB:-ranlib}"
VERSION=v3.6.8
COMMIT=82e69999f91126589a28b70dd75b69fbcabe2711
SOURCE="$WORK/mbedtls-3"
if [[ "$(git -C "$SOURCE" rev-parse HEAD 2> /dev/null)" != "$COMMIT" ]]; then
  rm -rf "$SOURCE"
  mkdir -p "$WORK"
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$VERSION" --recurse-submodules --shallow-submodules \
    https://github.com/Mbed-TLS/mbedtls "$SOURCE"
  test "$(git -C "$SOURCE" rev-parse HEAD)" = "$COMMIT"
fi
cd "$SOURCE"
python3 scripts/config.py set MBEDTLS_THREADING_C
python3 scripts/config.py set MBEDTLS_THREADING_PTHREAD
# There is nothing to store.
python3 scripts/config.py unset MBEDTLS_PSA_CRYPTO_STORAGE_C
python3 scripts/config.py unset MBEDTLS_PSA_ITS_FILE_C

build() {
  make -C library clean > /dev/null
  make -j"${NCPU:-4}" -C library static CC="$CC" AR="$AR" RL="$RANLIB" CFLAGS="-O2 $1" > "$WORK/mbedtls-3.log" 2>&1 ||
    { tail -n 40 "$WORK/mbedtls-3.log"; exit 1; }
}
build ""
# On Apple's systems, the names begin with an underscore.
nm -g library/*.a 2> /dev/null | awk 'NF == 3 && $2 ~ /^[A-TV-Z]$/ {print $3}' | sed 's/^_//' | sort -u |
  sed 's/.*/#define & modern_&/' > "$WORK/names.h"
test "$(wc -l < "$WORK/names.h")" -gt 500
build "-include $WORK/names.h"

mkdir -p "$PREFIX/lib" "$PREFIX/include"
$CC -O2 -Wall -Wextra -include "$WORK/names.h" -I include -c "$HERE/modern-tls.c" -o library/modern-tls.o
rm -f "$PREFIX/lib/libmodern-tls.a"
$AR rcs "$PREFIX/lib/libmodern-tls.a" library/*.o
$RANLIB "$PREFIX/lib/libmodern-tls.a"
cp "$HERE/modern-tls.h" "$PREFIX/include/"
# Whatever kept its name could be taken for that of the other version.
if nm -g "$PREFIX/lib/libmodern-tls.a" 2> /dev/null | awk 'NF == 3 && $2 != "U" {print $3}' | grep -Ev '^_?modern_'; then
  echo "These names are not its own." >&2
  exit 1
fi
