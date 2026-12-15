#!/bin/sh
# Run inside the team's temporary signing session. Never embed the signing profile in the app.
set -eu
: "${DEVELOPER_ID_APPLICATION:?Developer ID Application identity required}"
: "${APPLE_TEAM_ID:?Apple team ID required}"
case "$DEVELOPER_ID_APPLICATION" in
  "Developer ID Application: "*"($APPLE_TEAM_ID)") ;;
  *) echo "Expected Developer ID Application for the selected team" >&2; exit 1 ;;
esac
app="${1:?Pass the staged .app with embedded runtime}"
out="${2:?Pass a new output directory}"
shift 2
test "$#" -gt 0 || { echo "Supply notarytool authentication options" >&2; exit 1; }
test -f "$app/Contents/Resources/runtime/bin/python3.12"
test ! -e "$app/Contents/Resources/public.cer"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
mkdir "$out"
mkdir "$out/image"
ditto "$app" "$out/image/轻声.app"
app="$out/image/轻声.app"
ln -s /Applications "$out/image/Applications"
dmg="$out/HushType-$version.dmg"
# Sign extension modules, their libraries, the interpreter, and then the outer application.
find "$app/Contents/Resources/runtime" -type f \( -name '*.so' -o -name '*.dylib' -o -name 'python3.12' \) \
  -exec codesign --force --timestamp --options runtime --sign "$DEVELOPER_ID_APPLICATION" {} +
codesign --force --timestamp --options runtime --entitlements Config/Mac.entitlements --sign "$DEVELOPER_ID_APPLICATION" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
"$app/Contents/Resources/runtime/bin/python3.12" -I -B -c 'import numpy, sherpa_onnx'
hdiutil create -quiet -format UDZO -volname "轻声 HushType" -srcfolder "$out/image" "$dmg"
codesign --force --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$dmg"
xcrun notarytool submit "$dmg" "$@" --wait --output-format json > "$out/notary.json"
test "$(plutil -extract status raw "$out/notary.json")" = Accepted
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
hdiutil verify "$dmg"
spctl -a -vv -t open --context context:primary-signature "$dmg"
(cd "$out" && shasum -a 256 "HushType-$version.dmg" > "HushType-$version.dmg.sha256" && shasum -a 256 -c "HushType-$version.dmg.sha256")
