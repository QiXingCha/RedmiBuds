#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
options=(-c release)
if [[ $# -gt 0 ]]; then
    if [[ $# != 1 || "$1" != --universal ]]; then
        echo '请运行 ./Scripts/build.sh 或 ./Scripts/build.sh --universal' >&2
        exit 64
    fi
    options+=(--arch arm64 --arch x86_64)
fi
plutil -lint Resources/Info.plist
identifier="$(plutil -extract CFBundleIdentifier raw Resources/Info.plist)"
swift build "${options[@]}" --product RedmiBuds
bin="$(swift build "${options[@]}" --show-bin-path)"
# 每次在空目录组装，避免旧版资源或本地文件被一起签名、分发。
out="$PWD/dist/Build.noindex"
mkdir -p "$out"
stage="$(mktemp -d "$out/.stage.XXXXXX")"
target="$out/Redmi Buds.app"
cleanup() {
    if [[ -e "$stage/previous.app" && ! -e "$target" ]]; then
        mv "$stage/previous.app" "$target" || return 1
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
app="$stage/Redmi Buds.app"
exe="$app/Contents/MacOS/RedmiBuds"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc Scripts/Icon.swift Sources/RedmiBuds/BudsMark.swift -o "$stage/IconGenerator"
"$stage/IconGenerator" "$stage/AppIcon.iconset"
iconutil -c icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
install -m 755 "$bin/RedmiBuds" "$exe"
strip -S -x "$exe"
if [[ "${1:-}" == --universal ]]; then
    for arch in arm64 x86_64; do lipo "$exe" -verify_arch "$arch"; done
fi
if LC_ALL=C grep -aFq -e "$PWD/" -e '/Users/' "$exe"; then
    echo '可执行文件包含本机路径，请检查资源引用和调试符号。' >&2
    exit 1
fi
install -m 644 Resources/Glacier.png Resources/Buds.metal "$app/Contents/Resources/"
install -m 644 Resources/Info.plist "$app/Contents/"
codesign --force --sign - --identifier "$identifier" "$app"
codesign --verify --strict --verbose=2 "$app"
"$exe" --check-resources
if [[ -e "$target" ]]; then mv "$target" "$stage/previous.app"; fi
mv "$app" "$target"
printf '打包完成 %s\n' "$target"
