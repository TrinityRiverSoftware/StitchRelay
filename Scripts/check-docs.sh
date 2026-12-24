#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
output=${1:-"$PWD/.build/documentation"}
for product in StitchRelay StitchRelayUI; do
    xcodebuild docbuild -scheme "$product" -destination 'generic/platform=iOS' \
        -derivedDataPath "$output/$product" CODE_SIGNING_ALLOWED=NO \
        OTHER_DOCC_FLAGS="--warnings-as-errors"
    test -d "$output/$product/Build/Products/Debug-iphoneos/$product.doccarchive"
done
