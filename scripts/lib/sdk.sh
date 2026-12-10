# Picks an SDK the Command Line Tools can build against and exposes the flags in SDK_FLAGS.
#
# The macOS 27 SDK declares @State (and the rest of the SwiftUI property wrappers) as macros implemented by the
# SwiftUIMacros plugin, and the Testing macros live in a similar plugin. Those plugins ship with Xcode, not with the
# Command Line Tools, so a CLT-only machine cannot compile a SwiftUI target — or run the tests — against that SDK.
# The same CLT install usually keeps the previous SDK around, where they are still plain property wrappers, so fall
# back to the newest SDK that does not need the plugin. Set SDK=<path> to choose one yourself.
SDK_FLAGS=()
if [[ -z "${SDK:-}" ]]; then
  DEV="$(xcode-select -p)"
  if [[ ! -e "$(dirname "$(xcrun --find swift)")/../lib/swift/host/plugins/libSwiftUIMacros.dylib" ]]; then
    while IFS= read -r sdk; do
      iface="$(ls "$sdk"/System/Library/Frameworks/SwiftUICore.framework/Versions/A/Modules/SwiftUICore.swiftmodule/*apple-macos.swiftinterface 2>/dev/null | head -1)"
      [[ -n "$iface" ]] || continue
      if ! grep -q "macro State(" "$iface"; then
        SDK="$sdk"
        echo "note: using $(basename "$sdk" .sdk) — the default SDK needs Xcode for SwiftUI macros"
        break
      fi
    done < <(find "$DEV/SDKs" -maxdepth 1 -name "MacOSX*.sdk" -type d | sort -rV)
  fi
fi
[[ -n "${SDK:-}" ]] && SDK_FLAGS+=(--sdk "$SDK")
