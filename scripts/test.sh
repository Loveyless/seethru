#!/usr/bin/env bash
# Runs unit tests.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=lib/sdk.sh
source "$(dirname "$0")/lib/sdk.sh"
# With the Command Line Tools the Testing macros live in a subdirectory the compiler does not search, and without them
# the test target does not compile at all. Loading the plugin explicitly is what makes this work without Xcode; Xcode's
# toolchain finds it on its own.
PLUGIN="$(dirname "$(xcrun --find swift)")/../lib/swift/host/plugins/testing/libTestingMacros.dylib"
PLUGIN_ARGS=()
[[ -e "$PLUGIN" ]] && PLUGIN_ARGS=(-Xswiftc -load-plugin-library -Xswiftc "$PLUGIN")
exec swift test ${SDK_FLAGS[@]+"${SDK_FLAGS[@]}"} ${PLUGIN_ARGS[@]+"${PLUGIN_ARGS[@]}"} "$@"
