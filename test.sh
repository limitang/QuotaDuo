#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
xcrun --sdk macosx swiftc -parse-as-library Sources/StatusLineQuota.swift \
    Sources/AntigravityQuota.swift Tests/QuotaTests.swift -o build/QuotaTests
build/QuotaTests
