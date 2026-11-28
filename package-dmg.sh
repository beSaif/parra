#!/bin/zsh
set -eu
cd "${0:A:h}"
./build.sh --universal
xcrun lipo Parra.app/Contents/MacOS/Parra -verify_arch arm64 x86_64
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
ditto Parra.app "$stage/Parra.app"
ln -s /Applications "$stage/Applications"
mkdir -p dist
hdiutil create -ov -volname Parra -srcfolder "$stage" -format UDZO dist/Parra.dmg
if [[ -n "${PARRA_NOTARY_PROFILE:-}" ]]; then
    codesign --force --timestamp --sign "$PARRA_SIGN_IDENTITY" dist/Parra.dmg
    xcrun notarytool submit dist/Parra.dmg --keychain-profile "$PARRA_NOTARY_PROFILE" --wait
    xcrun stapler staple dist/Parra.dmg
    xcrun stapler validate dist/Parra.dmg
fi
hdiutil verify dist/Parra.dmg
