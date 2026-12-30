#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
./scripts/check-boundaries
./scripts/swiftpm build -c release "$@"
bin=$(./scripts/swiftpm build -c release --show-bin-path "$@")
xcrun swift -module-cache-path "$PWD/.build/cache/clang" scripts/Icon.swift

./scripts/package "$bin/PeekInside"
