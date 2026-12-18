#!/bin/bash
# Local ad-hoc Mac build and unsigned iPhone package. No signing identities required.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/build"
mkdir -p "$root"
work="$(mktemp -d "$root/package.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work"/{Voice.iconset,Payload}
xcrun swift scripts/icon.swift "$work"
iconutil --convert icns -o "$work/Voice.icns" "$work/Voice.iconset"
for sdk in macosx iphoneos; do
    if [ "$sdk" = macosx ]; then
        dest='platform=macOS,arch=arm64'
        product=Release
    else
        dest='generic/platform=iOS'
        product=Release-iphoneos
    fi
    xcodebuild -quiet -project Shengtu.xcodeproj -scheme Shengtu -sdk "$sdk" \
        -destination "$dest" -configuration Release -derivedDataPath "$root/Derived" \
        ARCHS=arm64 CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
    built="$root/Derived/Build/Products/$product/Shengtu.app"
    if [ "$sdk" = macosx ]; then
        app="$work/Shengtu.app"
        ditto "$built" "$app"
        mkdir -p "$app/Contents/Resources"
        cp "$work/Voice.icns" "$app/Contents/Resources/"
        plutil -replace CFBundleIconFile -string 'Voice.icns' "$app/Contents/Info.plist"
        xcrun strip -S "$app/Contents/MacOS/Shengtu"
        codesign --force --sign - --timestamp=none "$app"
        codesign --verify --strict "$app"
        ditto -c -k --keepParent --norsrc "$app" "$root/Shengtu-macOS-arm64.zip"
        ditto "$app" "$root/Shengtu.app"
    else
        app="$work/Payload/Shengtu.app"
        ditto "$built" "$app"
        cp "$work"/AppIcon*.png "$app/"
        plutil -replace CFBundleIcons -json '{"CFBundlePrimaryIcon":{"CFBundleIconFiles":["AppIcon60x60"]}}' "$app/Info.plist"
        test -s "$app/Metadata.appintents/extract.actionsdata"
        if codesign -d "$app/Shengtu" >/dev/null 2>&1; then codesign --remove-signature "$app/Shengtu"; fi
        xcrun strip -S "$app/Shengtu"
        (cd "$work" && /usr/bin/zip -q -r "Shengtu-iOS-unsigned.ipa" Payload)
        mv "$work/Shengtu-iOS-unsigned.ipa" "$root/"
    fi
done
(cd "$root" && shasum -a 256 Shengtu-macOS-arm64.zip Shengtu-iOS-unsigned.ipa > SHA256SUMS)
