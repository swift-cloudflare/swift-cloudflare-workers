#!/bin/sh
set -eu
cd "$(dirname "$0")"
if [ -d "$HOME/.swiftly/bin" ]; then PATH="$HOME/.swiftly/bin:$PATH"; fi
swift package --swift-sdk "${SWIFT_SDK:-swift-6.4.4-RELEASE_wasm}" js --product App -c release
rm -rf worker/generated
mkdir -p worker/generated
cd .build/plugins/PackageToJS/outputs/Package
cp instantiate.js runtime.js App.wasm "$OLDPWD/worker/generated/"
