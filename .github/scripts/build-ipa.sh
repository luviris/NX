#!/bin/bash
set -euo pipefail

app_name="${APP_NAME:-NX}"
derived="$GITHUB_WORKSPACE/DerivedData/Release"
xcodegen generate --spec project.yml
xcodebuild -project "${app_name}.xcodeproj" -scheme "$app_name" -configuration Release \
  -destination 'generic/platform=iOS' -sdk iphoneos -derivedDataPath "$derived" \
  NX_BUNDLE_IDENTIFIER="$NX_BUNDLE_ID" CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO CODE_SIGNING_IDENTITY="" build

package_dir=$(mktemp -d "$RUNNER_TEMP/nx-package.XXXXXX")
mkdir -p "$package_dir/Payload" "$GITHUB_WORKSPACE/build/ipa"
cp -R "$derived/Build/Products/Release-iphoneos/${app_name}.app" "$package_dir/Payload/"
# Strip debug sample assets from Release IPA bundles.
rm -f "$package_dir/Payload/${app_name}.app/crossing.mp4" "$package_dir/Payload/${app_name}.app"/lake[0-5].jpg
if [ -d "$derived/Build/Products/Release-iphoneos/${app_name}.app.dSYM" ]; then
  (cd "$derived/Build/Products/Release-iphoneos" && zip -qr "$GITHUB_WORKSPACE/build/ipa/${app_name}.app.dSYM.zip" "${app_name}.app.dSYM")
fi
python3 -B .github/scripts/ipa_build.py verify "$package_dir/Payload/${app_name}.app"
(cd "$package_dir" && zip -qr "$GITHUB_WORKSPACE/build/ipa/$IPA_NAME" Payload)
