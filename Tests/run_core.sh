#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 5 -whole-module-optimization -Onone \
  Sources/App/Models/{NXAppearanceTypes,AppModels,NXLibraryIndex,NXSettingsIndex}.swift \
  Sources/App/Services/{AITranslationEndpoint,BingTranslate,GoogleTranslate,KeychainStore,MediaRequestCredentials,HLSPlaylistHelper}.swift \
  Sources/App/Services/{DriveFolderResolver,BrowsingStorage,MediaTransferRecovery,TransferSlots}.swift \
  Sources/App/Services/{PlaybackPolicy,PageRecoveryPolicy,NXDiagnostics,NXPerformance}.swift \
  Sources/App/Web/{XWebUserAgent,XExploreTitle}.swift \
  Sources/App/NativeReader/{ClipboardLaunchPolicy,VideoChromeAutoHidePolicy,NXMediaPolicy,ReaderModels,ReaderStore,ReaderSamples,ReaderDatabase,ReaderProgress,ReaderImport,ReaderXWebRegistry,ReaderXWebSource,ReaderXWebParsing,ReaderXWebTransaction,ReaderXWrites}.swift \
  Tests/{CoreRegressionTests,OptimizationRegressionTests,ReaderRegressionTests,ReaderArchiveProbe,ReaderResponseTests,ReaderXWebTests,ReaderWriteTests}.swift \
  -o "$out/nx-core-tests"
"$out/nx-core-tests"
