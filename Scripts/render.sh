#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
temp="$(mktemp -d "$PWD/.build/render.XXXXXX")"
trap 'rm -rf "$temp"' EXIT
swiftc -O -parse-as-library Scripts/Render.swift Sources/RedmiBuds/ProductRenderer.swift \
    Sources/BudsCore/Choreography.swift -o "$temp/render"
if [[ $# == 1 && "$1" == --artwork ]]; then
    "$temp/render" --artwork Resources
else
    "$temp/render" "$@"
fi
