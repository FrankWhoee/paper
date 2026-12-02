#!/bin/bash
# Loopback sync tests: a hub and two phones in one process, each with its own
# temp folder, talking over real TLS connections on this machine.
# Needs to bind local ports and use Bonjour, so run it outside any sandbox.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${TMPDIR:-/tmp}/paper-synctest"
swiftc -swift-version 5 shared/Sync.swift tests/synctest.swift -o "$OUT"
"$OUT"
