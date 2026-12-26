#!/bin/sh
set -eu
cd "$(dirname "$0")"
if [ -d "$HOME/.swiftly/bin" ]; then PATH="$HOME/.swiftly/bin:$PATH"; fi
PRODUCT=App
# Both need the same `--traits`, if you use any. Otherwise the second one changes Package.resolved.
swift package --swift-sdk "${SWIFT_SDK:-swift-6.4.4-RELEASE_wasm}" js --product "$PRODUCT" -c release
swift package --allow-writing-to-package-directory cloudflare-worker --product "$PRODUCT"
