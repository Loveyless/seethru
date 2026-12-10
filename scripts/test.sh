#!/usr/bin/env bash
# Runs unit tests.
set -euo pipefail
cd "$(dirname "$0")/.."
DEV="$(xcode-select -p)"
# shellcheck source=lib/sdk.sh
source "$(dirname "$0")/lib/sdk.sh"
if [[ ${#SDK_FLAGS[@]} -gt 0 ]]; then
  # The chosen SDK brings a Testing the compiler can find on its own. The -F flags below would point at the CLT copy
  # instead, whose macros then cannot be loaded.
  exec swift test "${SDK_FLAGS[@]}" "$@"
fi
if [[ "$DEV" == "/Library/Developer/CommandLineTools" ]]; then
  # With only the Command Line Tools installed SwiftPM cannot find the Testing framework by itself, so point it at the
  # CLT copy.
  F="$DEV/Library/Developer"
  exec swift test -Xswiftc -F"$F/Frameworks" -Xlinker -F"$F/Frameworks" \
    -Xlinker -rpath -Xlinker "$F/Frameworks" -Xlinker -rpath -Xlinker "$F/usr/lib" "$@"
fi
exec swift test "$@"
