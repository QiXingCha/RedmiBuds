#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# 仅收录构建、测试、文档所需的文件，也适用于尚未初始化 Git 的目录。
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
mkdir -p dist
stage="$(mktemp -d "$PWD/dist/.source.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
root="Redmi-Buds"
files=(.gitignore .github/workflows/ci.yml .github/ISSUE_TEMPLATE/bug_report.md
       Package.swift README.md CONTRIBUTING.md LICENSE
       Docs/Usage.md Docs/Preview.webp Docs/Compact.webp Docs/Volume.webp
       Resources/Info.plist Resources/Buds.metal Resources/Glacier.png
       Sources/BudsCore/*.swift Sources/RedmiBuds/*.swift
       Tests/BudsCoreTests/*.swift Tests/DiscoveryTests/*.swift
       Scripts/Icon.swift Scripts/Render.swift Scripts/ScanBenchmark.swift
       Scripts/build.sh Scripts/package.sh Scripts/benchmark-scan.sh
       Scripts/render.sh Scripts/export-source.sh)
for dir in .github .github/workflows .github/ISSUE_TEMPLATE Docs Resources Sources Sources/{BudsCore,RedmiBuds} \
           Tests Tests/{BudsCoreTests,DiscoveryTests} Scripts; do
    if [[ -L "$dir" ]]; then
        printf '导出目录不能是符号链接 %s\n' "$dir" >&2
        exit 1
    fi
done
for file in "${files[@]}"; do
    if [[ ! -f "$file" || -L "$file" ]]; then
        printf '缺少文件或遇到符号链接，已停止导出 %s\n' "$file" >&2
        exit 1
    fi
    mkdir -p "$stage/$root/$(dirname "$file")"
    cp "$file" "$stage/$root/$file"
done
archive="Redmi-Buds-$version-source.zip"
(cd "$stage" && zip -Xqr "$archive" "$root" && unzip -tq "$archive")
mv "$stage/$archive" "dist/$archive"
printf '源码包已通过校验 %s/dist/%s\n' "$PWD" "$archive"
