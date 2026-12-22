#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d /tmp/Aevum.XXXXXX)
trap 'rm -rf "$d"' EXIT
derived="$d/DerivedData"
mkdir "$d/src"
cp -R Aevum AevumWidgets Aevum.xcodeproj "$d/src/"
( cd "$d/src"
xcodebuild -project Aevum.xcodeproj -scheme Aevum -configuration Release \
 -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$derived" \
 CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO COMPILER_INDEX_STORE_ENABLE=NO build
)
bash Scripts/package.sh "$derived/Build/Products/Release-iphoneos/Aevum.app"
