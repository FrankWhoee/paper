#!/bin/bash
# Tests for File → Publish to Site (app/Publish.swift). No network or UI needed.
#   tests/publish.sh                          unit tests in a temp folder
#   tests/publish.sh ~/Documents/Paper <site>  also re-publish the real essays
#                                              into a temp folder and compare
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${TMPDIR:-/tmp}/paper-publishtest"
# Top-level code is only allowed in a file named main.swift.
mkdir -p "$OUT.src" && cp tests/publishtest.swift "$OUT.src/main.swift"
swiftc -swift-version 5 shared/Sync.swift app/Publish.swift "$OUT.src/main.swift" -o "$OUT"
"$OUT" "$@"
