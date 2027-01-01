#!/bin/bash
# Run only for an authorized public release. Sends the signed archive to Apple.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SIGN_IDENTITY:?Provide the Developer ID Application identity}"
: "${NOTARY_PROFILE:?Provide a keychain profile for notarytool}"
if [[ "$SIGN_IDENTITY" != "Developer ID Application:"* ]]; then
    echo "Expected a Developer ID Application identity" >&2
    exit 1
fi
export SIGN_IDENTITY
Scripts/build.sh
cd build
ditto -c -k --keepParent JetDive.app ForNotary.zip
xcrun notarytool submit ForNotary.zip --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple JetDive.app
xcrun stapler validate JetDive.app
spctl --assess --type execute --verbose=2 JetDive.app
ditto -c -k --keepParent JetDive.app JetDive-macOS.zip
shasum -a 256 JetDive-macOS.zip
