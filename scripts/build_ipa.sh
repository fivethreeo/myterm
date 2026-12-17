#!/bin/sh
set -eu

case "${1:-1}" in
    *[!0-9]*) printf 'Usage: sh scripts/build_ipa.sh [build-number]\n' >&2; exit 1 ;;
esac
if [ "$#" -gt 1 ]; then
    printf 'Usage: sh scripts/build_ipa.sh [build-number]\n' >&2
    exit 1
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
xcodebuild -project MyTerm.xcodeproj -scheme MyTerm \
    -destination 'generic/platform=iOS' -sdk iphoneos -configuration Release \
    -derivedDataPath build -skipPackagePluginValidation \
    CODE_SIGNING_ALLOWED=NO "CURRENT_PROJECT_VERSION=${1:-1}" build

package=$(mktemp -d "$root/build/myterm-ipa.XXXXXX")
trap 'rm -rf -- "$package"' EXIT
mkdir "$package/Payload"
app="$package/Payload/MyTerm.app"
ditto build/Build/Products/Release-iphoneos/MyTerm.app "$app"

# SideStore reads App Group entitlements from the binaries before re-signing.
codesign --force --sign - "$app/PlugIns/MyTermActivity.appex"
codesign --force --sign - --entitlements MyTerm/Share.entitlements "$app/PlugIns/MyTermShare.appex"
codesign --force --sign - --entitlements MyTerm/Share.entitlements "$app"
codesign --verify --deep --strict "$app"

(cd "$package" && zip -qry MyTerm.ipa Payload)
unzip -tq "$package/MyTerm.ipa"
mv "$package/MyTerm.ipa" build/MyTerm.ipa
printf '%s\n' "$root/build/MyTerm.ipa"
