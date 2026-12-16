#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$repo"

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

passed=0

run_swift() {
    name=$1
    shift
    bin="$scratch/$name"
    sources=""
    while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
        sources="$sources $1"
        shift
    done
    [ "$#" -gt 0 ] && shift
    # shellcheck disable=SC2086
    swiftc -parse-as-library -enable-bare-slash-regex ios/Ruhe/Language.swift $sources -o "$bin"
    CFFIXED_USER_HOME="$scratch/home-$name" "$bin" "$@"
    passed=$((passed + 1))
    printf 'PASS %s\n' "$name"
}

run_swift bookmark-folders ios/Ruhe/BookmarkFile.swift ios/Ruhe/BrowserLink.swift ios/Ruhe/HistoryRange.swift ios/Ruhe/Library.swift ios/Ruhe/SyncFile.swift Scripts/test-bookmark-folders.swift
run_swift browser-links ios/Ruhe/BrowserLink.swift Scripts/test-browser-links.swift
run_swift browser-popup ios/Ruhe/BrowserPopup.swift Scripts/test-browser-popup.swift
run_swift browser-profiles ios/Ruhe/NamedBrowserProfile.swift Scripts/test-browser-profiles.swift
run_swift browser-tab-groups ios/Ruhe/BrowserTabGroup.swift Scripts/test-browser-tab-groups.swift
run_swift browser-window-restoration ios/Ruhe/BrowserWindowRoute.swift ios/Ruhe/NamedBrowserProfile.swift Scripts/test-browser-window-restoration.swift
run_swift chrome-web-store ios/Ruhe/ChromeWebStore.swift ios/Ruhe/WebExtensionCRX.swift ios/Ruhe/WebExtensionPackage.swift ios/Ruhe/WebExtensionZIP.swift Scripts/test-chrome-web-store.swift
run_swift chromium-history ios/Ruhe/BookmarkFile.swift ios/Ruhe/BrowserLink.swift ios/Ruhe/ChromiumHistory.swift ios/Ruhe/HistoryRange.swift ios/Ruhe/Library.swift ios/Ruhe/SyncFile.swift Scripts/test-chromium-history.swift
run_swift closed-tabs ios/Ruhe/BrowserLink.swift ios/Ruhe/BrowserTabGroup.swift ios/Ruhe/ClosedTabs.swift ios/Ruhe/HistoryRange.swift Scripts/test-closed-tabs.swift
run_swift dev-console ios/Ruhe/DevConsole.swift Scripts/test-dev-console.swift
run_swift dev-network ios/Ruhe/BrowserLink.swift ios/Ruhe/DevNetworkSnapshot.swift ios/Ruhe/WebsiteOrigin.swift Scripts/test-dev-network.swift
run_swift download-history ios/Ruhe/BrowserLink.swift ios/Ruhe/DownloadPartial.swift ios/Ruhe/DownloadReceipt.swift ios/Ruhe/DownloadRetryRequest.swift ios/Ruhe/WebsiteOrigin.swift Scripts/test-download-history.swift
run_swift extension-shortcuts ios/Ruhe/ExtensionShortcut.swift Scripts/test-extension-shortcuts.swift
run_swift extension-update ios/Ruhe/ChromeWebStore.swift ios/Ruhe/WebExtensionCRX.swift ios/Ruhe/WebExtensionPackage.swift ios/Ruhe/WebExtensionUpdate.swift ios/Ruhe/WebExtensionZIP.swift Scripts/test-extension-update.swift
run_swift filter-sources ios/Ruhe/FilterSources.swift Scripts/test-filter-sources.swift
run_swift mac-address-suggestions ios/Ruhe/BookmarkFile.swift ios/Ruhe/BrowserLink.swift ios/Ruhe/HistoryRange.swift ios/Ruhe/Library.swift ios/Ruhe/SyncFile.swift Scripts/test-mac-address-suggestions.swift
run_swift mac-page-failure ios/Ruhe/MacPageFailure.swift Scripts/test-mac-page-failure.swift
run_swift mac-site-icons ios/Ruhe/BookmarkFile.swift ios/Ruhe/BrowserLink.swift ios/Ruhe/HistoryRange.swift ios/Ruhe/Library.swift ios/Ruhe/SyncFile.swift Scripts/test-mac-site-icons.swift
run_swift page-pdf ios/Ruhe/PagePDF.swift Scripts/test-page-pdf.swift -- "$scratch/page.pdf"
run_swift password-csv ios/Ruhe/BrowserLink.swift ios/Ruhe/PasswordCSV.swift ios/Ruhe/PasswordCredential.swift ios/Ruhe/WebsiteOrigin.swift Scripts/test-password-csv.swift
run_swift password-origin ios/Ruhe/BrowserLink.swift ios/Ruhe/PasswordCredential.swift ios/Ruhe/WebsiteOrigin.swift Scripts/test-password-origin.swift
run_swift password-transfer ios/Ruhe/BrowserLink.swift ios/Ruhe/PasswordCredential.swift ios/Ruhe/PasswordTransfer.swift ios/Ruhe/WebsiteOrigin.swift Scripts/test-password-transfer.swift
run_swift profile-website-data ios/Ruhe/ProfileWebsiteData.swift Scripts/test-profile-website-data.swift
run_swift search-engines ios/Ruhe/BrowserLink.swift ios/Ruhe/SearchEngine.swift ios/Ruhe/WebsiteOrigin.swift Scripts/test-search-engines.swift
run_swift shared-tabs ios/Ruhe/BrowserLink.swift ios/Ruhe/SharedTabFile.swift ios/Ruhe/SyncFile.swift Scripts/test-shared-tabs.swift
run_swift site-connection ios/Ruhe/BrowserLink.swift ios/Ruhe/SiteConnection.swift ios/Ruhe/SitePermissions.swift ios/Ruhe/WebsiteOrigin.swift Scripts/test-site-connection.swift
run_swift sync-file ios/Ruhe/BrowserLink.swift ios/Ruhe/SyncFile.swift Scripts/test-sync-file.swift
run_swift tab-hover ios/Ruhe/TabHoverPlacement.swift Scripts/test-tab-hover.swift
run_swift tracking-protection ios/Ruhe/TrackingProtection.swift Scripts/test-tracking-protection.swift

sh Scripts/test-extension-package.sh
passed=$((passed + 1))
printf 'PASS extension-package\n'

if command -v node >/dev/null 2>&1; then
    node Scripts/test-click-media.cjs
    passed=$((passed + 1))
    printf 'PASS click-media\n'
    node Scripts/test-element-inspector.cjs
    passed=$((passed + 1))
    printf 'PASS element-inspector\n'
else
    printf 'SKIP click-media, element-inspector (node not installed)\n'
fi

printf 'All %d Mac tests passed.\n' "$passed"
