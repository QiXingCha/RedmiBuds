#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
temp="$(mktemp -d "$PWD/.build/scan.XXXXXX")"
trap 'rm -rf "$temp"' EXIT
swiftc -O -whole-module-optimization -parse-as-library -module-name BudsCore \
    -emit-module-path "$temp/BudsCore.swiftmodule" -emit-object Sources/BudsCore/*.swift -o "$temp/BudsCore.o"
swiftc -O -whole-module-optimization -I "$temp" "$temp/BudsCore.o" \
    Sources/RedmiBuds/AdvertisementFilter.swift Scripts/ScanBenchmark.swift -o "$temp/scan"
"$temp/scan"
