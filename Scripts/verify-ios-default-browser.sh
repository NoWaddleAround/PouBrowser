#!/bin/sh
set -eu

mode=device
if [ "${1:-}" = "--app-store" ]; then
    mode=app-store
    shift
fi

if [ "$#" -ne 1 ] || [ ! -f "$1/Info.plist" ]; then
    printf 'Usage: %s [--app-store] <path/to/signed/PouBrowser.app>\n' "$0" >&2
    exit 2
fi

app=$(CDPATH= cd -- "$1" && pwd -P)
if [ "$(/usr/bin/plutil -extract CFBundleSupportedPlatforms.0 raw "$app/Info.plist")" != iPhoneOS ]; then
    printf 'Expected an iPhoneOS device build of PouBrowser.\n' >&2
    exit 1
fi

if [ ! -f "$app/embedded.mobileprovision" ]; then
    printf 'The signed iPhoneOS app must include its provisioning profile.\n' >&2
    exit 1
fi

bundle_id=com.nowaddlearound.ruhe
team_id=L2TPUYTB82
requirement="anchor apple generic and identifier \"$bundle_id\" and certificate leaf[subject.OU] = \"$team_id\""
/usr/bin/codesign --verify --deep --strict -R="$requirement" "$app"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
/usr/bin/codesign --display --xml --entitlements - "$app" > "$scratch/entitlements.plist"
/usr/bin/codesign --display --extract-certificates="$scratch/signer-" "$app"
# Decode metadata for preflight. Xcode and iOS validate the authoritative profile.
/usr/bin/security cms -D -i "$app/embedded.mobileprovision" -o "$scratch/profile.plist"

/usr/bin/python3 - "$app/Info.plist" "$scratch/entitlements.plist" "$scratch/profile.plist" \
    "$scratch/signer-0" "$mode" "$bundle_id" "$team_id" <<'PY'
from datetime import datetime, timezone
from pathlib import Path
import plistlib
import sys

def plist(path, label):
    try:
        with open(path, 'rb') as file:
            data = plistlib.load(file)
    except (OSError, plistlib.InvalidFileException, ValueError):
        sys.exit(f'Could not read the {label} property list.')
    if not isinstance(data, dict):
        sys.exit(f'The {label} property list must contain a dictionary.')
    return data

info_path, entitlements_path, profile_path, certificate_path, mode, bundle_id, team_id = sys.argv[1:]
info = plist(info_path, 'app Info')
entitlements = plist(entitlements_path, 'signed entitlements')
profile = plist(profile_path, 'provisioning profile')
allowed = profile.get('Entitlements')
if not isinstance(allowed, dict):
    sys.exit('The provisioning profile is missing its entitlements dictionary.')

if info.get('CFBundleIdentifier') != bundle_id:
    sys.exit('The app bundle identifier does not match PouBrowser.')

schemes = {scheme for url_type in info.get('CFBundleURLTypes', [])
           for scheme in url_type.get('CFBundleURLSchemes', [])}
if not {'http', 'https'} <= schemes:
    sys.exit('PouBrowser must register both HTTP and HTTPS.')

restricted_keys = {
    'NSPhotoLibraryUsageDescription', 'NSLocationAlwaysUsageDescription',
    'NSLocationAlwaysAndWhenInUseUsageDescription', 'NSHomeKitUsageDescription',
    'NSBluetoothAlwaysUsageDescription', 'NSHealthShareUsageDescription',
    'NSHealthUpdateUsageDescription',
}
if present := restricted_keys.intersection(info):
    sys.exit('Restricted default-browser Info.plist keys: ' + ', '.join(sorted(present)))

browser = 'com.apple.developer.web-browser'
if entitlements.get(browser) is not True:
    sys.exit('The device signature lacks the managed default-browser entitlement.')
if allowed.get(browser) is not True:
    sys.exit('The embedded profile does not authorize the managed default-browser entitlement.')

app_identifier = entitlements.get('application-identifier')
if (not isinstance(app_identifier, str) or not app_identifier.endswith('.' + bundle_id)
        or allowed.get('application-identifier') != app_identifier):
    sys.exit('The signed and provisioned app identifiers do not match.')

team_key = 'com.apple.developer.team-identifier'
teams = profile.get('TeamIdentifier')
if (entitlements.get(team_key) != team_id or allowed.get(team_key) != team_id
        or not isinstance(teams, list) or team_id not in teams):
    sys.exit('The provisioning team does not match the PouBrowser signing team.')

expires = profile.get('ExpirationDate')
if not isinstance(expires, datetime):
    sys.exit('The provisioning profile has no expiry date.')
if (expires.replace(tzinfo=timezone.utc) if expires.tzinfo is None else expires) <= datetime.now(timezone.utc):
    sys.exit('The provisioning profile has expired.')

try:
    certificate = Path(certificate_path).read_bytes()
except OSError:
    sys.exit('Could not read the leaf signing certificate.')
certificates = profile.get('DeveloperCertificates')
if not certificate or not isinstance(certificates, list) or certificate not in certificates:
    sys.exit('The provisioning profile does not authorize the signing certificate.')

devices = profile.get('ProvisionedDevices')
if mode == 'app-store':
    if (entitlements.get('get-task-allow', False) is not False
            or allowed.get('get-task-allow', False) is not False
            or 'ProvisionedDevices' in profile or profile.get('ProvisionsAllDevices', False) is not False
            or allowed.get('beta-reports-active') is not True):
        sys.exit('App Store exports require App Store distribution signing without a device list.')
elif not isinstance(devices, list) or not devices:
    sys.exit('Development and Ad Hoc device builds require a provisioned device list.')

print(f'PouBrowser iOS default-browser signature and provisioning metadata preflight passed ({mode}).')
PY
