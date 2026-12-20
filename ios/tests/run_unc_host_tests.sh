#!/bin/sh
# Unit tests for the UNC match host (macOS, command line tools only): the listing, the route table, the browser ping answer and the
# same-router route rule. Run from anywhere: sh ios/tests/run_unc_host_tests.sh [out dir]
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
out=${1:-$(mktemp -d /tmp/unchost.XXXXXX)}
mkdir -p "$out"
cxx="clang++ -std=c++17 -Wall -Wextra -Werror -I$here"
$cxx "$here/tests/UNCHostTests.cpp" "$here/UNCProtocol.cpp" -o "$out/host_tests"
$cxx "$here/tests/UNCMatchHostTests.cpp" "$here/UNCProtocol.cpp" -o "$out/matchhost_tests"
$cxx "$here/tests/UNCLanTests.cpp" "$here/UNCProtocol.cpp" -o "$out/lan_tests"
for t in host_tests matchhost_tests lan_tests; do
  "$out/$t" >/dev/null 2>"$out/$t.log" || { echo "$t FAILED"; cat "$out/$t.log"; exit 1; }
  echo "$t ok"
done
