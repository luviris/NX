#!/bin/bash
# Only build a local fixture with its own beta test container.
set -eu
cd "$(dirname "$0")/.."
app="$PWD/build/NXSmoke.app"
# A local runtime may require a newer WebKit overlay. Keep the app target unchanged.
minimum="${NX_SMOKE_IOS:-17.0}"
mkdir -p "$app" "$PWD/DerivedData/SmokeModules"
sources=()
while IFS= read -r -d '' path; do
    sources+=("$path")
done < <(find Sources/App -name '*.swift' ! -name NXApp.swift -print0)
xcrun --sdk iphonesimulator swiftc -module-cache-path "$PWD/DerivedData/SmokeModules" \
    -target "$(uname -m)-apple-ios${minimum}-simulator" -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
    -swift-version 5 -parse-as-library -j 4 "${sources[@]}" Tests/WebKitRecoverySmoke.swift -o "$app/NXSmoke"
cp Sources/Resources/Scripts/nx_inject.js Tests/recovery_fixture.js "$app"
python3 -B - "$app" "$minimum" <<'PY'
from pathlib import Path
import plistlib, sys
info = dict(CFBundleDisplayName="NX Beta Smoke", CFBundleName="NXSmoke", CFBundleExecutable="NXSmoke",
            CFBundleIdentifier="org.nx.app.beta.webkitsmoke", CFBundlePackageType="APPL",
            CFBundleVersion="1", CFBundleShortVersionString="1.0",
            MinimumOSVersion=sys.argv[2], UILaunchScreen={})
(Path(sys.argv[1]) / "Info.plist").write_bytes(plistlib.dumps(info))
PY
codesign --force --sign - "$app"
