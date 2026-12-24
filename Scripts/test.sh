#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -swift-version 5 -module-cache-path "$PWD/.build/modules" Sources/{Profile,Engine,ChatGPT}.swift Tests/Checks.swift -o .build/checks
.build/checks "$PWD/.build/xray" "$@"
export GOCACHE="$PWD/.build/go-build" GOWORK=off GOTOOLCHAIN=local
(cd VPN && go test -timeout 20s ./...)
