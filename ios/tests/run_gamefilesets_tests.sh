#!/bin/sh
# Unit tests for the game files (macOS, Foundation only): the sets of game files and the import layout check.
# Run from anywhere: sh ios/tests/run_gamefilesets_tests.sh [out dir]
# CFLAGS=-DBO2_RUNTIME_DLCZM_NAMES=0 tests the rule of game frameworks that do not accept dlczmN_load_zm.ff (the default is 1).
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
out=${1:-$(mktemp -d /tmp/gamefilesets.XXXXXX)}
mkdir -p "$out"
sources="$here/GameFileSets.m $here/GameFileImport.m $here/GameFileCheck.m"
clang -fobjc-arc -Wall -Wno-unused-function $CFLAGS -I"$here" -framework Foundation \
  $sources "$here/tests/GameFileSetsTests.m" -o "$out/gamefilesets_tests"
clang -fobjc-arc -Wall -Wno-unused-function $CFLAGS -I"$here" -framework Foundation \
  $sources "$here/tests/GameFileImportTests.m" -o "$out/gamefileimport_tests"
"$out/gamefilesets_tests"
"$out/gamefileimport_tests"
