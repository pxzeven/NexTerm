#!/bin/bash
# NexTerm test suites (macOS only: needs swiftc from Xcode CLT).
# Usage: ./Tests/run-tests.sh
#
# Each suite is a standalone swiftc build (no Xcode project, no
# SPM, no dependencies), compiled with only the sources it covers:
#   update-verification  Sources/UpdateVerification.swift
#   terminal-parser      Sources/Terminal.swift          (+ Cocoa)
#   myanmar-rendering    Sources/Terminal.swift
#                        Sources/MyanmarText.swift       (+ Cocoa)
#   agent-history        Sources/Sidebar.swift
#                        Sources/ScriptInterpreter.swift (+ Cocoa)
#   script-interpreter   Sources/ScriptInterpreter.swift
#   pty                  Sources/pty.c + bridging header
# All suites run even if one fails; exit is nonzero if any suite
# fails to compile or any check fails.

set -uo pipefail
cd "$(dirname "$0")/.."

if ! command -v swiftc >/dev/null 2>&1; then
  echo "ERROR: swiftc not found. Install Xcode Command Line Tools." >&2
  exit 1
fi

TARGET="$(uname -m)-apple-macos13.0"
TMPDIR_SUITES="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_SUITES"' EXIT

SUITES_RUN=0
SUITES_FAILED=0
FAILED_NAMES=""

# run_suite <name> <swiftc args...>
run_suite() {
  local name="$1"
  shift
  local bin="$TMPDIR_SUITES/$name"
  SUITES_RUN=$((SUITES_RUN + 1))
  echo
  echo "=== Suite: $name ==="
  echo "Compiling..."
  if ! swiftc -O -target "$TARGET" "$@" -o "$bin"; then
    echo "FAIL  $name (compile error)"
    SUITES_FAILED=$((SUITES_FAILED + 1))
    FAILED_NAMES="$FAILED_NAMES $name"
    return
  fi
  echo "Running..."
  if "$bin"; then
    echo "PASS  suite $name"
  else
    echo "FAIL  suite $name"
    SUITES_FAILED=$((SUITES_FAILED + 1))
    FAILED_NAMES="$FAILED_NAMES $name"
  fi
}

run_suite update-verification \
  Sources/UpdateVerification.swift \
  Tests/UpdateVerificationTests.swift

run_suite terminal-parser \
  Sources/Terminal.swift \
  Tests/TerminalParserTests.swift \
  -framework Cocoa

run_suite myanmar-rendering \
  Sources/Terminal.swift \
  Sources/MyanmarText.swift \
  Tests/MyanmarRenderingTests.swift \
  -framework Cocoa

run_suite agent-history \
  Sources/Sidebar.swift \
  Sources/ScriptInterpreter.swift \
  Tests/AgentHistoryTests.swift \
  -framework Cocoa

run_suite script-interpreter \
  Sources/ScriptInterpreter.swift \
  Tests/ScriptInterpreterTests.swift

run_suite pty \
  -parse-as-library \
  -import-objc-header Sources/pty.h \
  Sources/pty.c \
  Tests/PTYTests.swift

echo
echo "======================================="
if [ "$SUITES_FAILED" -eq 0 ]; then
  echo "All $SUITES_RUN suites passed."
else
  echo "$SUITES_FAILED of $SUITES_RUN suites FAILED:$FAILED_NAMES"
  exit 1
fi
