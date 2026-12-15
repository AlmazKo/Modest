#!/bin/bash
# Keep the tiny generated corpus alongside the small-document diagnostics.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
mkdir -p output
lab=$(mktemp -d "$PWD/output/small-lab.XXXXXX")
echo "$lab"
app=${APP:-/Applications/Modest.app}
mkdir "$lab/files"
PYTHONPATH=scripts/benchmark python3 -B - "$lab/files" <<'PY'
from pathlib import Path
import sys
from small import document
for size in (50, 200, 500):
    for kind in ('txt', 'json', 'kt'):
        Path(sys.argv[1], f'{size}.{kind}').write_bytes(document(kind, size))
PY
xcrun swiftc -O Sources/{TextBuffer,Encoding}.swift scripts/benchmark/suspend.swift -o "$lab/suspend"
"$lab/suspend" "$lab"/files/*.{json,kt} > "$lab/suspend.csv"
xcrun swiftc -O Sources/{TextBuffer,Encoding}.swift scripts/benchmark/small-buffer.swift -o "$lab/buffer"
"$lab/buffer" "$lab"/files/*.{json,kt} > "$lab/buffer.csv"
for lang in json kotlin; do
    src=Vendor/tree-sitter-$lang/src
    clang -O2 -I Vendor/tree-sitter/lib/include -I Vendor/tree-sitter/lib/src -I "$src" \
        -Dtree_sitter_json=tree_sitter_$lang Vendor/tree-sitter/lib/src/lib.c \
        "$src"/*.c scripts/tree-memory/harness.c -o "$lab/$lang"
    ext=json
    if [[ $lang == kotlin ]]; then ext=kt; fi
    for size in 50 200 500; do
        (cd "$lab" && "./$lang" "files/$size.$ext" utf16) >> "$lab/trees.txt"
    done
done
python3 -B scripts/benchmark/small.py "$app" > "$lab/tabs.csv"
python3 -B scripts/benchmark/small-heap.py "$app" > "$lab/heap.csv"
echo Complete
