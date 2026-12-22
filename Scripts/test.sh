#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
swiftc -module-cache-path "$d/cache" Aevum/Shared/WidgetSharing.swift Tests/WidgetSharingTests.swift -o "$d/widget"
"$d/widget"
bash Tests/test-pdf-import.sh
