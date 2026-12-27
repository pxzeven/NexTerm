#!/bin/bash
# NexTerm verification-core tests (macOS only: needs swiftc + CryptoKit).
# Usage: ./Tests/run-tests.sh
set -euo pipefail
cd "$(dirname "$0")/.."

if ! command -v swiftc >/dev/null 2>&1; then
  echo "ERROR: swiftc not found. Install Xcode Command Line Tools." >&2
  exit 1
fi

OUT="$(mktemp -d)/update-verification-tests"
echo "Compiling UpdateVerification + tests…"
swiftc -O -target "$(uname -m)-apple-macos13.0" \
  Sources/UpdateVerification.swift \
  Tests/UpdateVerificationTests.swift \
  -o "$OUT"
echo "Running…"
"$OUT"
