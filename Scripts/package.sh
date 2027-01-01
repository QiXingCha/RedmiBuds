#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./Scripts/build.sh "$@"
app="$PWD/dist/Build.noindex/Redmi Buds.app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
arch="$(lipo -archs "$app/Contents/MacOS/RedmiBuds" | tr ' ' '-')"
if [[ "${1:-}" == --universal ]]; then arch=universal; fi
image="$PWD/dist/Redmi-Buds-$version-$arch.dmg"
stage="$(mktemp -d "$PWD/.build/dmg.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/volume"
ditto --norsrc --noextattr "$app" "$stage/volume/Redmi Buds.app"
ln -s /Applications "$stage/volume/Applications"
codesign --verify --deep --strict "$stage/volume/Redmi Buds.app"
hdiutil create -quiet -fs HFS+ -volname "Redmi Buds" -srcfolder "$stage/volume" -format UDZO "$stage/Redmi Buds.dmg"
hdiutil verify -quiet "$stage/Redmi Buds.dmg"
mv "$stage/Redmi Buds.dmg" "$image"
(cd dist && shasum -a 256 "${image##*/}" > "${image##*/}.sha256" && shasum -a 256 -c "${image##*/}.sha256")
printf '安装包已通过校验 %s\n校验文件 %s.sha256\n' "$image" "$image"
