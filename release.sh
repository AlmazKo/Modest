#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

out="$PWD/build/distribution"
app="$out/Build/Products/Release/Modest.app"
identity=${MODEST_SIGN_ID:-Developer ID Application}
verify_universal() {
  local archs arch
  archs=$(lipo -archs "$1")
    for arch in arm64 x86_64; do
      case " $archs " in *" $arch "*) ;; *) echo "Missing $arch" >&2; exit 1 ;; esac
    done
}

version() {
  /usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist"
}

notarize() {
  xcrun notarytool submit "$1" --keychain-profile "${MODEST_NOTARY_PROFILE:?Set MODEST_NOTARY_PROFILE to your keychain profile}" --wait
}

case "${1:-}" in
  prepare)
    xcodegen generate
    xcodebuild -project Modest.xcodeproj -scheme Modest -configuration Release \
      -destination 'generic/platform=macOS' -derivedDataPath "$out" \
      'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO ENABLE_HARDENED_RUNTIME=YES build
    verify_universal "$app/Contents/MacOS/Modest"
    codesign --force --sign "$identity" --options runtime --timestamp "$app"
    codesign --verify --deep --strict --all-architectures "$app"
    ;;
  notarize-app)
    codesign --verify --deep --strict --all-architectures \
      -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
    stage=$(mktemp -d "$out/notary.XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    ditto -c -k --keepParent "$app" "$stage/Modest.zip"
    notarize "$stage/Modest.zip"
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute "$app"
    ;;
  package)
    codesign --verify --deep --strict --all-architectures \
      -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
    version=$(version)
    stage=$(mktemp -d "$out/stage.XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    ditto "$app" "$stage/Modest.app"
    ln -s /Applications "$stage/Applications"
    dmg="$out/Modest-$version.dmg"
    hdiutil create -ov -volname "Modest-$version" -srcfolder "$stage" -fs HFS+ -format UDZO "$dmg"
    codesign --force --sign "$identity" --timestamp "$dmg"
    hdiutil verify "$dmg"
    codesign --verify --strict "$dmg"
    ;;
  notarize-dmg)
    dmg="$out/Modest-$(version).dmg"
    codesign --verify --strict "$dmg"
    notarize "$dmg"
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
    spctl --assess --type open --context context:primary-signature "$dmg"
    ;;
  cask)
    version=$(version)
    dmg="$out/Modest-$version.dmg"
    xcrun stapler validate "$dmg"
    spctl --assess --type open --context context:primary-signature "$dmg"
    stage=$(mktemp -d "$out/cask.XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    mkdir "$stage/volume"
    hdiutil attach -readonly -nobrowse -mountpoint "$stage/volume" "$dmg" >/dev/null
    trap 'hdiutil detach "$stage/volume" >/dev/null && rm -rf "$stage"' EXIT
    packaged="$stage/volume/Modest.app"
    xcrun stapler validate "$packaged"
    spctl --assess --type execute "$packaged"
    verify_universal "$packaged/Contents/MacOS/Modest"
    [[ $(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$packaged/Contents/Info.plist") == "$version" ]]
    [[ "$version" =~ ^[0-9]+([.][0-9]+)*$ ]]
    checksum=$(shasum -a 256 "$dmg")
    sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/${checksum%% *}/g" \
      Casks/modest.rb.in > "$stage/modest.rb"
    ruby -c "$stage/modest.rb"
    mkdir -p "$out/Casks"
    mv "$stage/modest.rb" "$out/Casks/modest.rb"
    echo "DMG: $dmg"
    echo "Cask: $out/Casks/modest.rb"
    ;;
  *) echo "Usage: $0 prepare|notarize-app|package|notarize-dmg|cask" >&2; exit 2 ;;
esac
