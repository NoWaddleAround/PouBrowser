#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
build="$repo/ios/build-mac"
current="$build/Current"
bundle_id=com.nowaddlearound.poubrowser.native-test

if [ "$#" -gt 1 ]; then
    printf 'Usage: %s [path/to/PouBrowser.app]\n' "$0" >&2
    exit 2
fi

if [ "$#" -eq 1 ]; then
    source_app=$(CDPATH= cd -- "$1" && pwd -P)
else
    xcodebuild -project "$repo/ios/Ruhe.xcodeproj" -scheme Ruhe -configuration Debug \
        -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$build/NativeBuild" \
        -clonedSourcePackagesDirPath "$build/SourcePackages" -disableAutomaticPackageResolution \
        CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS= PRODUCT_BUNDLE_IDENTIFIER="$bundle_id" build
    source_app="$build/NativeBuild/Build/Products/Debug/PouBrowser.app"
fi

if [ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$source_app/Contents/Info.plist")" != "$bundle_id" ] ||
   ! /usr/bin/vtool -show-build "$source_app/Contents/MacOS/PouBrowser" | awk '$1 == "platform" && $2 == "MACOS" { native = 1 } END { exit !native }'; then
    printf 'Expected a native PouBrowser build with bundle ID %s.\n' "$bundle_id" >&2
    exit 1
fi

if [ -e "$current" ] && [ ! -L "$current" ]; then
    printf 'Expected %s to be a symbolic link.\n' "$current" >&2
    exit 1
fi

mkdir -p "$build/Versions"
version=$(mktemp -d "$build/Versions/build.XXXXXX")
/usr/bin/ditto "$source_app" "$version/PouBrowser.app"
/usr/bin/codesign --verify --deep --strict "$version/PouBrowser.app"

# Swap the link only after the new bundle has passed verification.
ln -s "Versions/${version##*/}" "$version/current-link"
mv -fh "$version/current-link" "$current"
printf '%s\n' "$current/PouBrowser.app"
