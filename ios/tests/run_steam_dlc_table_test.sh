#!/bin/sh
# Unit test for the runtime's DLC table (runtime/win32/steam_dlc_table.h), against the launcher's pack table.
# The header exists only in a conversion tree that carries ios/release-0.8.23.patch (setup.sh's source stage makes one).
# Usage: sh ios/tests/run_steam_dlc_table_test.sh <conversion tree> [out dir]
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
tree=${1:-}
if [ -z "$tree" ] || [ ! -f "$tree/runtime/win32/steam_dlc_table.h" ]; then
  echo "skipped: pass the conversion tree that setup.sh's source stage patched (<work>/conversion);" >&2
  echo "         it has no runtime/win32/steam_dlc_table.h here" >&2
  exit 0
fi
out=${2:-$(mktemp -d /tmp/steamdlctable.XXXXXX)}
mkdir -p "$out"
${CXX:-clang++} -std=c++17 -Wall -Wno-unused-function $CXXFLAGS -I"$tree/runtime/win32" -I"$here" \
  "$here/tests/steam_dlc_table_test.cpp" -o "$out/steam_dlc_table_test"
"$out/steam_dlc_table_test"
