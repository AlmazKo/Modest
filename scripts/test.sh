#!/bin/bash
# Keep the integration app's defaults and recent documents separate from the installed editor.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || ( $# -eq 1 && $1 != --sanitizers ) ]]; then
    echo "Usage: $0 [--sanitizers]" >&2
    exit 2
fi
xcodegen generate
project=(-project Modest.xcodeproj -scheme Modest)
if [[ $# -eq 0 ]]; then
    xcodebuild "${project[@]}" -derivedDataPath build test
    xcodebuild "${project[@]}" -configuration Release -derivedDataPath build/integration \
        PRODUCT_BUNDLE_IDENTIFIER=app.modest.integration build
    python3 scripts/test-integration.py -v
    python3 scripts/test-render.py
fi

# ASan and TSan need separate test hosts. Keep their results in separate DerivedData trees.
run_sanitized_tests() (
    local kind=$1
    shift
    local dir="$PWD/build/sanitizers/$kind"
    local app="$dir/Build/Products/Debug/Modest.app"
    cleanup_test_host() {
        if [[ -d "$app" ]]; then
            /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" || true
            xcodebuild "${project[@]}" -derivedDataPath "$dir" -configuration Debug clean
        fi
    }
    trap cleanup_test_host EXIT
    xcodebuild "${project[@]}" -derivedDataPath "$dir" -parallel-testing-enabled NO \
        MODEST_APP_ID="app.modest.tests.$kind" "$@" test
)
run_sanitized_tests memory -enableAddressSanitizer YES -enableUndefinedBehaviorSanitizer YES
thread_tests=()
for suite in Autosave ExternalChanges Retention StreamingSave GrammarEdit HTMLPreview SQLite Model Directory; do
    thread_tests+=("-only-testing:ModestTests/${suite}Tests")
done
run_sanitized_tests threads -enableThreadSanitizer YES "${thread_tests[@]}"
