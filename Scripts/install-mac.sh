#!/bin/sh
set -eu
umask 077

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
build="$repo/ios/build-mac"
installed=/Applications/PouBrowser.app
lock="$build/install-lock"

require_quit() {
    if /usr/bin/pgrep -f '/(PouBrowser|Ruhe)\.app/Contents/MacOS/(PouBrowser|Ruhe)( |$)' >/dev/null; then
        printf 'Bitte PouBrowser zuerst beenden.\n' >&2
        exit 1
    elif [ "$?" -ne 1 ]; then
        printf 'PouBrowser-Prozesse konnten nicht geprüft werden.\n' >&2
        exit 1
    fi
}

require_quit
mkdir -p "$build"
mkdir "$lock"
trap 'rmdir "$lock"' EXIT

/usr/bin/xcodebuild -project "$repo/ios/Ruhe.xcodeproj" -scheme Ruhe -configuration Release \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$build/NativeBuild" \
    -clonedSourcePackagesDirPath "$build/SourcePackages" -disableAutomaticPackageResolution \
    -skipPackageUpdates -skipPackagePluginValidation build

source_app="$build/NativeBuild/Build/Products/Release/PouBrowser.app"
staging=$(mktemp -d /Applications/.PouBrowser.XXXXXXXX)
candidate="$staging/PouBrowser.app"
/usr/bin/ditto "$source_app" "$candidate"
/usr/bin/codesign --verify --deep --strict \
    -R='anchor apple generic and identifier "com.nowaddlearound.poubrowser" and certificate leaf[subject.OU] = "L2TPUYTB82" and certificate leaf[field.1.2.840.113635.100.6.1.2] exists' \
    "$candidate"

require_quit
previous=
if [ -e "$installed" ]; then
    previous=$(mktemp -d "$HOME/PouBrowser-Vorversion.XXXXXXXX")/PouBrowser.app
    mv "$installed" "$previous"
    printf 'Vorherige App gesichert unter %s\n' "$previous"
fi
if ! mv "$candidate" "$installed"; then
    if [ -n "$previous" ] && [ ! -e "$installed" ]; then
        mv "$previous" "$installed"
    fi
    exit 1
fi
rmdir "$staging"
desktop_link="$HOME/Desktop/PouBrowser.app"
if [ -L "$desktop_link" ] || [ ! -e "$desktop_link" ]; then
    ln -sfn "$installed" "$desktop_link"
else
    printf 'Hinweis: %s ist kein Symlink und wurde nicht überschrieben.\n' "$desktop_link" >&2
fi
printf 'Installiert unter %s\n' "$installed"
