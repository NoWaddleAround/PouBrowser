#!/bin/sh
set -eu

if [ "$#" -ne 1 ] || [ ! -d "$1/Contents" ]; then
    printf 'Usage: %s <path/to/PouBrowser.app>\n' "$0" >&2
    exit 2
fi

app=$1
requirement='anchor apple generic and identifier "com.nowaddlearound.poubrowser" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "L2TPUYTB82"'
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

if ! /usr/bin/codesign --verify --deep --strict -R="$requirement" "$app"; then
    printf 'PouBrowser release requires a valid Developer ID Application signature for the configured team.\n' >&2
    exit 1
fi
/usr/bin/codesign --display --verbose=4 "$app" 2>"$scratch/signature"
/usr/bin/codesign --display --xml --entitlements - "$app" >"$scratch/entitlements.plist"

if ! /usr/bin/grep -Eq '^CodeDirectory .*flags=0x[0-9a-fA-F]+\(([^)]*,)?runtime([,)]|$)' "$scratch/signature"; then
    printf 'PouBrowser release requires Hardened Runtime.\n' >&2
    exit 1
fi

for entitlement in com.apple.security.app-sandbox com.apple.security.network.client \
    com.apple.security.files.user-selected.read-write com.apple.security.files.downloads.read-write \
    com.apple.security.files.bookmarks.app-scope com.apple.security.print
do
    if [ "$(/usr/libexec/PlistBuddy -c "Print :$entitlement" "$scratch/entitlements.plist" 2>/dev/null || true)" != true ]; then
        printf 'PouBrowser release is missing the signed entitlement %s.\n' "$entitlement" >&2
        exit 1
    fi
done

for entitlement in com.apple.security.get-task-allow get-task-allow; do
    if [ "$(/usr/libexec/PlistBuddy -c "Print :$entitlement" "$scratch/entitlements.plist" 2>/dev/null || true)" = true ]; then
        printf 'PouBrowser release allows debugging through %s.\n' "$entitlement" >&2
        exit 1
    fi
done

info="$app/Contents/Info.plist"
url_types=$(/usr/bin/plutil -extract CFBundleURLTypes raw -expect array -o - "$info")
: >"$scratch/schemes"
index=0
while [ "$index" -lt "$url_types" ]; do
    /usr/libexec/PlistBuddy -c "Print :CFBundleURLTypes:$index:CFBundleURLSchemes" "$info" >>"$scratch/schemes"
    index=$((index + 1))
done
for scheme in http https; do
    if ! /usr/bin/grep -Eq "^[[:space:]]*$scheme[[:space:]]*$" "$scratch/schemes"; then
        printf 'PouBrowser release does not register %s links.\n' "$scheme" >&2
        exit 1
    fi
done

/usr/bin/xcrun stapler validate "$app"
/usr/bin/syspolicy_check distribution "$app"
printf 'Verified Developer ID, signed browser entitlements, URL schemes, notarization and distribution policy.\n'
