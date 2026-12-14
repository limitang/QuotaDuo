#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
stage=$(mktemp -d "$PWD/build/stage.XXXXXX")
app="$stage/Quota Duo.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
export MACOSX_DEPLOYMENT_TARGET=13.0
xcrun --sdk macosx swiftc -parse-as-library -O Sources/*.swift -o "$app/Contents/MacOS/QuotaDuo"
cp Info.plist "$app/Contents/"
cp -R Resources/. "$app/Contents/Resources/"
if [[ -n "${SIGN_ID:-}" ]]; then
    codesign --force --sign "$SIGN_ID" "$app"
    codesign --verify --deep --strict "$app"
fi
"$app/Contents/MacOS/QuotaDuo" --verify-colors
if [[ -e "build/Quota Duo.app" ]]; then
    mv "build/Quota Duo.app" "$stage/previous.app"
fi
mv "$app" build/
echo "Built build/Quota Duo.app"
