#!/bin/sh
# Fetch the real filter-list catalog Oxide Android ships by default
# (FilterDownloader.kt defaultCatalogItems) into target/filter-lists/.
#
# Licences: these lists are third-party works (EasyList/EasyPrivacy and
# Fanboy lists are CC BY-SA / GPL; uBlock Origin uAssets and Brave lists
# are GPL-3.0; Phishing.Database has its own terms). Like Android, desktop
# must download them at runtime and NEVER bundle or commit them. target/
# is gitignored, which is why they land there. Do not copy them elsewhere
# in the repo.
#
# Note: brave_android_specific.txt is Android-specific. It is fetched and
# benchmarked here only for exact parity with the Android catalog; the
# desktop production catalog should drop it (its rules target Android
# app/webview surfaces).
set -eu

cd "$(dirname "$0")/.."
DEST="target/filter-lists"
mkdir -p "$DEST"

fetch() {
    url="$1"
    file="$2"
    fallback="${3:-}"
    tmp="$DEST/.$file.tmp"
    echo "fetching $file"
    echo "  $url"
    if ! curl -fsSL --retry 3 --connect-timeout 20 -o "$tmp" "$url"; then
        # easylist.to truncates through some proxies (observed 2026-12-20:
        # curl 18 mid-transfer); the Adblock Plus downloads host serves the
        # same compiled lists, so use it as a loud fallback, never silently.
        if [ -n "$fallback" ]; then
            echo "  primary failed, falling back to $fallback" >&2
            if ! curl -fsSL --retry 3 --connect-timeout 20 -o "$tmp" "$fallback"; then
                echo "ERROR: download failed (primary and fallback): $url" >&2
                rm -f "$tmp"
                exit 1
            fi
        else
            echo "ERROR: download failed: $url" >&2
            rm -f "$tmp"
            exit 1
        fi
    fi
    if [ ! -s "$tmp" ]; then
        echo "ERROR: downloaded file is empty: $url" >&2
        rm -f "$tmp"
        exit 1
    fi
    mv "$tmp" "$DEST/$file"
    bytes=$(wc -c < "$DEST/$file" | tr -d ' ')
    lines=$(wc -l < "$DEST/$file" | tr -d ' ')
    if command -v sha256sum >/dev/null 2>&1; then
        sha=$(sha256sum "$DEST/$file" | cut -d' ' -f1)
    else
        sha=$(shasum -a 256 "$DEST/$file" | cut -d' ' -f1)
    fi
    echo "  bytes=$bytes lines=$lines sha256=$sha"
}

fetch "https://easylist.to/easylist/easylist.txt" "easylist.txt" "https://easylist-downloads.adblockplus.org/easylist.txt"
fetch "https://easylist.to/easylist/easyprivacy.txt" "easyprivacy.txt" "https://easylist-downloads.adblockplus.org/easyprivacy.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters.txt" "ubo_filters.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-general.txt" "ubo_filters_general.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2020.txt" "ubo_filters_2020.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2021.txt" "ubo_filters_2021.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2022.txt" "ubo_filters_2022.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2023.txt" "ubo_filters_2023.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2024.txt" "ubo_filters_2024.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2025.txt" "ubo_filters_2025.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2026.txt" "ubo_filters_2026.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/privacy.txt" "ubo_privacy.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/resource-abuse.txt" "ubo_resource_abuse.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/quick-fixes.txt" "ubo_quick_fixes.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/unbreak.txt" "ubo_unbreak.txt"
fetch "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/badware.txt" "ubo_badware.txt"
fetch "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-unbreak.txt" "brave_unbreak.txt"
fetch "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-lists/brave-specific.txt" "brave_specific.txt"
fetch "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-lists/brave-social.txt" "brave_social.txt"
fetch "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-lists/brave-android-specific.txt" "brave_android_specific.txt"
fetch "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-lists/brave-firstparty.txt" "brave_firstparty.txt"
fetch "https://easylist.to/easylist/fanboy-annoyance.txt" "fanboy_annoyance.txt" "https://easylist-downloads.adblockplus.org/fanboy-annoyance.txt"
# Phishing.Database ACTIVE is a plain domain list, not adblock syntax.
# Android checks it on a separate path; the bench counts it but does not
# feed it to the adblock engine.
fetch "https://raw.githubusercontent.com/Phishing-Database/Phishing.Database/master/phishing-domains-ACTIVE.txt" "phishing_domains.txt"

echo "done: lists in $DEST (gitignored; never commit them)"
