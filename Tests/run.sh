#!/bin/zsh
# Checks the rules that decide what may be removed and what MacDoc says happened.
# Works on made-up folders and readings only: ./Tests/run.sh
set -euo pipefail
cd "$(dirname "$0")/.."
./build.sh --fetch-only
OUT=$(mktemp -d); trap 'rm -rf "$OUT"' EXIT
S=(vendor/Sparkle-*/)
# The tests have their own starting point, so the app's is taken out.
sed 's/^@main$//' App.swift > "$OUT/App.swift"
swiftc -swift-version 5 -F "${S[1]}" -framework Sparkle -Xlinker -rpath -Xlinker "$PWD/${S[1]}" \
  "$OUT/App.swift" $(ls *.swift | grep -v '^App.swift$') Tests/main.swift -o "$OUT/tests"
"$OUT/tests"
