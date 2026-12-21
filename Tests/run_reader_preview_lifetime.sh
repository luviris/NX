#!/bin/bash
# Exercise the production SwiftUI wrapper on the pinned beta simulator with a local model.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build/reader-acceptance/preview-lifetime/test"
app="$out/PreviewLifetime.app"
bundle=org.nx.app.beta.previewlife.test
mkdir -p "$app" "$PWD/DerivedData/ModuleCache.noindex"

# Include only the wrapper and its conformance. No app services or app delegate.
{
    cat Tests/ReaderPreviewLifetime.swift
    echo
    sed -n '/^extension ReaderXWebLiveModel: ObservableObject/p; /^@MainActor$/,/^}$/p' Sources/App/NXApp.swift
} > "$out/PreviewLifetime.swift"
xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 \
    -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -target "$(uname -m)-apple-ios16.0-simulator" \
    -module-cache-path "$PWD/DerivedData/ModuleCache.noindex" \
    Sources/App/NativeReader/NXCompatibility.swift "$out/PreviewLifetime.swift" -o "$app/PreviewLifetime"
python3 -B - "$app/Info.plist" "$bundle" <<'PY'
import plistlib, sys
with open(sys.argv[1], "wb") as f:
    plistlib.dump(dict(CFBundleIdentifier=sys.argv[2], CFBundleName="NX 预览测试",
                       CFBundleExecutable="PreviewLifetime", CFBundlePackageType="APPL",
                       CFBundleVersion="1", CFBundleShortVersionString="1.0",
                       MinimumOSVersion="16.0", UILaunchScreen={}, UIDeviceFamily=[1, 2]), f)
PY
codesign --force --sign - "$app"

device="$(bash Tests/ReaderWebLab/run.sh --device-id)"
[[ -n "$device" && "$device" == "$(cat .nx-beta-simulator-udid)" ]]
xcrun simctl bootstatus "$device" -b
if xcrun simctl get_app_container "$device" "$bundle" app >/dev/null 2>&1; then
    echo "The preview test is already installed. Cannot reuse an existing test container." >&2
    exit 1
fi
xcrun simctl install "$device" "$app"
trap 'xcrun simctl uninstall "$device" "$bundle"' EXIT
data="$(xcrun simctl get_app_container "$device" "$bundle" data)"
xcrun simctl launch "$device" "$bundle"
for _ in {1..20}; do
    if [[ -s "$data/Documents/counts.json" ]]; then
        counts="$(cat "$data/Documents/counts.json")"
        echo "Model instances after opening, 12 redraws and reopening: $counts"
        [[ "$counts" == '[1,1,2]' ]]
        exit 0
    fi
    sleep 1
done
echo "Timed out waiting for preview lifetime results" >&2
exit 1
