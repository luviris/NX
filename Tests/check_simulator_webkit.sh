#!/bin/bash
# Preflight for NX Beta on the iOS 18.5 simulator only. No device access.
set -euo pipefail

app="${1:?Usage: bash Tests/check_simulator_webkit.sh path/to/NX.app}"
info="$app/Info.plist"
if [[ "$(plutil -extract CFBundleIdentifier raw "$info")" != org.nx.app.beta ||
      "$(plutil -extract DTPlatformName raw "$info")" != iphonesimulator ]]; then
    echo "Expected an NX Beta simulator bundle" >&2
    exit 2
fi

# Xcode Debug builds can put the WebKit imports in the debug dylib.
executable="$(plutil -extract CFBundleExecutable raw "$info")"
shopt -s nullglob
for binary in "$app/$executable" "$app"/*.debug.dylib; do
    loads="$(xcrun otool -l "$binary")"
    if awk '
        $1 == "cmd" { required = ($2 == "LC_LOAD_DYLIB") }
        required && $1 == "name" && $2 == "/usr/lib/swift/libswiftWebKit.dylib" { missing = 1 }
        END { exit !missing }
    ' <<< "$loads"; then
        echo "${binary##*/} requires libswiftWebKit.dylib, missing on the iOS 18.5 simulator." >&2
        echo "Use the simulator-only deployment target in README.md. Keep the release target unchanged." >&2
        exit 1
    fi
done
echo "NX Beta simulator WebKit dependency check passed"
