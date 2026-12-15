#!/bin/bash
# Run both suites against the same instrumented executable.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build/coverage"
mkdir -p "$out"
rm -f "$out"/Build/ProfileData/*/Coverage.profdata "$out"/integration-*.profraw "$out/report.txt"
xcodegen generate
xcodebuild -project Modest.xcodeproj -scheme Modest -derivedDataPath "$out" \
    MODEST_APP_ID=app.modest.coverage -enableCodeCoverage YES test
bin="$out/Build/Products/Debug/Modest.app/Contents/MacOS"
export MODEST_TEST_APP="$bin/Modest"
export LLVM_PROFILE_FILE="$out/integration-%m.profraw"
python3 scripts/test-integration.py -v
xcrun llvm-profdata merge -sparse "$out"/Build/ProfileData/*/Coverage.profdata \
    "$out"/integration-*.profraw -o "$out/merged.profdata"
xcrun llvm-cov report "$bin/Modest.debug.dylib" -instr-profile="$out/merged.profdata" \
    "$PWD"/Sources/*.swift | tee "$out/report.txt"
