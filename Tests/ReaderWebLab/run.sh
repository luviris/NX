#!/bin/bash
# Local HTML + the production reader on a dedicated beta simulator.
set -euo pipefail
cd "$(dirname "$0")/../.."
out="$PWD/build/reader-web-lab"
app="$out/ReaderLab.app"
bundle=org.nx.app.beta.readerlab
if [[ "${1:-}" != --run-only && "${1:-}" != --device-id ]]; then
    mkdir -p "$app/Fixture" "$PWD/DerivedData/ModuleCache.noindex"
    cp Tests/ReaderWebLab/timeline.html Sources/App/NativeReader/Samples/lake0.jpg "$app/Fixture/"
    cp Sources/App/NativeReader/Samples/crossing.mp4 "$app/Fixture/"
    python3 -B - "$app/Info.plist" "$bundle" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as f:
    plistlib.dump(dict(CFBundleIdentifier=sys.argv[2], CFBundleName="NX 阅读验证",
                       CFBundleExecutable="ReaderLab", CFBundlePackageType="APPL",
                       CFBundleVersion="1", CFBundleShortVersionString="1.0",
                       MinimumOSVersion="16.0", UILaunchScreen={}, UIDeviceFamily=[1, 2]), f)
PY
    # These two UI components share files with the web client's dependencies.
    # Take only their top-level declarations. Fail compilation if either moves.
    {
        echo 'import SwiftUI'
        echo 'import UIKit'
        echo 'import ImageIO'
        echo 'import CryptoKit'
        sed -n '/^enum AppThemeAccent: /,/^}$/p' Sources/App/Models/AppModels.swift
        sed -n '/^enum AppColorSchemePreference: /,/^}$/p' Sources/App/Models/AppModels.swift
        sed -n '/^final class ImageMemoryCache: /,/^}$/p' Sources/App/Views/NativeImageViewerView.swift
        sed -n '/^struct ZoomableImageScrollView: UIViewRepresentable {$/,/^}$/p' \
            Sources/App/Views/NativeImageViewerView.swift
    } > "$out/SharedUI.swift"
    xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 -whole-module-optimization -Onone -D NX_READER_SILENT \
        -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -target "$(uname -m)-apple-ios16.0-simulator" \
        -module-cache-path "$PWD/DerivedData/ModuleCache.noindex" Sources/App/NativeReader/*.swift \
        "$out/SharedUI.swift" Tests/ReaderWebLab/*.swift \
        -o "$app/ReaderLab"
    codesign --force --sign - "$app"
fi
if [[ "${1:-}" == --build-only ]]; then exit 0; fi

pin="$PWD/.nx-beta-simulator-udid"
if [[ -e "$pin" || -L "$pin" ]]; then
    device_set="$HOME/Library/Developer/CoreSimulator/Devices"
else
    # Fresh checkouts keep the original isolated lab until explicitly configured.
    pin=""
    device_set="$out/Devices"
    mkdir -p "$device_set"
fi
lab_simulator() { xcrun simctl --set "$device_set" "$@"; }
name="NX Beta - iPhone 15 Pro"
type_id=com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro
device="$(lab_simulator list devices available --json | python3 -B -c '
import json, pathlib, sys, uuid
matches = [d for group in json.load(sys.stdin)["devices"].values()
           for d in group if d["name"] == sys.argv[1]]
if sys.argv[3]:
    try:
        target = str(uuid.UUID(pathlib.Path(sys.argv[3]).read_text().strip())).upper()
    except (OSError, ValueError):
        sys.exit("Invalid NX Beta simulator UDID file")
    matches = [d for d in matches if d["udid"] == target]
    if not matches:
        sys.exit("Pinned NX Beta simulator missing, unavailable or renamed")
if len(matches) > 1:
    sys.exit("Multiple matching NX Beta simulators")
if matches and matches[0]["deviceTypeIdentifier"] != sys.argv[2]:
    sys.exit("Unexpected NX Beta simulator type")
print(matches[0]["udid"] if matches else "")
' "$name" "$type_id" "$pin")"
if [[ "${1:-}" == --device-id ]]; then
    [[ -n "$device" ]] || exit 1
    echo "$device"
    exit 0
fi
if [[ -z "$device" ]]; then
    device="$(lab_simulator create "$name" "$type_id")"
fi
lab_simulator bootstatus "$device" -b
lab_simulator install "$device" "$app"
data="$(lab_simulator get_app_container "$device" "$bundle" data)"
report="$data/Documents/result.json"
touch "$out/start"
lab_simulator launch --terminate-running-process "$device" "$bundle"
for i in {1..45}; do
    if [[ -s "$report" && "$report" -nt "$out/start" ]]; then
        cp "$report" "$out/result.json"
        if [[ "${LAB_SCREENSHOT:-0}" == 1 ]]; then
            lab_simulator io "$device" screenshot "$out/result.png"
        fi
        cat "$out/result.json"
        echo
        python3 -B - "$out/result.json" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    result = json.load(f)
if result["errors"] or result["frames"] != 36 or result["burstCount"] != 30 or result["displayChanges"] != 2:
    raise SystemExit("Reader lab failed")
PY
        exit 0
    fi
    sleep 1
done
echo "Timed out waiting for the local page and native list" >&2
exit 1
