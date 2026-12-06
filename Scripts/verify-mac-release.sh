#!/bin/sh
set -eu

if [ "$#" -ne 1 ] || [ ! -d "$1/Contents" ]; then
    printf 'Usage: %s <path/to/PouBrowser.app>\n' "$0" >&2
    exit 2
fi

app=$1
requirement='anchor apple generic and identifier "com.nowaddlearound.ruhe" and certificate leaf[subject.OU] = "L2TPUYTB82"'
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

/usr/bin/codesign --verify --deep --strict -R="$requirement" "$app"
/usr/bin/codesign --display --verbose=4 "$app" 2>"$scratch/signature"
/usr/bin/codesign --display --entitlements "$scratch/entitlements.plist" "$app"

if ! /usr/bin/grep -q '^CodeDirectory .*flags=.*(runtime)' "$scratch/signature" ||
   [ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$scratch/entitlements.plist")" != true ]; then
    printf 'PouBrowser release requires Hardened Runtime and App Sandbox.\n' >&2
    exit 1
fi

/usr/bin/xcrun stapler validate "$app"
printf 'Verified signed, sandboxed and notarized PouBrowser release.\n'
