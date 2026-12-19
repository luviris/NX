#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 5 -whole-module-optimization -Onone \
  -parse-as-library \
  Sources/App/NativeReader/{ReaderStore,ReaderSamples,ReaderDatabase,ReaderProgress,ReaderImport,ReaderXWebSource,ReaderXWebTransaction,ReaderXWrites,ReaderXOAuth}.swift \
  Tests/NXProductionTests.swift \
  -o "$out/nx-production-tests"
"$out/nx-production-tests"
