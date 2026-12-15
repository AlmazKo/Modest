#!/bin/bash
# Keep the integration app's defaults and recent documents separate from the installed editor.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
project=(-project Modest.xcodeproj -scheme Modest)
xcodebuild "${project[@]}" -derivedDataPath build test
xcodebuild "${project[@]}" -configuration Release -derivedDataPath build/integration \
    PRODUCT_BUNDLE_IDENTIFIER=app.modest.integration build
python3 scripts/test-integration.py -v
python3 scripts/test-render.py
