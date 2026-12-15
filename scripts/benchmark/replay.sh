#!/bin/bash
# Replay the Modest suite in a fresh directory. Keep only the reports.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
if [[ $# -gt 1 || ( $# -eq 1 && $1 != --private ) ]]; then
    echo "Usage: $0 [--private]" >&2
    exit 2
fi
app=${APP:-/Applications/Modest.app}
test -x "$app/Contents/MacOS/Modest" || { echo "Missing $app" >&2; exit 1; }
unset MODEST_PARSE_BUDGET_US MODEST_AUTOSAVE
mkdir -p output
lab=$(mktemp -d "$PWD/output/bench-lab.XXXXXX")
echo "$lab"
work=$(mktemp -d "$lab/work.XXXXXX")
trap 'rm -rf "$work"' EXIT
f=$work/fixtures
python3 scripts/benchmark/fixtures/unpack.py "$@" "$f" | tee "$lab/corpus.txt"
git rev-parse HEAD >> "$lab/corpus.txt"
python3 scripts/benchmark/editor-matrix.py "$f" "$lab/editor-matrix.csv" --app "$app"
python3 scripts/benchmark-editors.py --fixtures "$f/startup" --runs 5 --output "$lab/startup" --app "Modest=$app"
python3 scripts/benchmark/opening.py "$f/opening/sqlite3.c" "$lab/opening" --xml "$f/opening/records.xml" --app "$app" --modest-only
python3 scripts/benchmark/input.py "$app" "$f/eof/sqlite3.c" > "$lab/internal.csv"
MODEST_PARSE_BUDGET_US=1000 python3 scripts/benchmark/input.py "$app" "$f/eof/sqlite3.c" --runs 5 > "$lab/input-1ms.csv"
xcrun swiftc -O scripts/tree-memory/tabs.swift -o "$work/tabs"
xcrun swiftc -O Sources/{TextBuffer,Encoding,Search}.swift scripts/tree-memory/query-bench.swift -o "$work/search"
sample() {
    local name=$1
    shift
    echo "$name"
    "$work/tabs" "$app" "$@" > "$lab/$name.txt" 2> "$lab/$name.log"
}
sample cycles "$f/tabs/large.json"
sample small --small "$f/small"
sample seven --tabs "$f"/sessions/*.jsonl
for file in "$f"/sessions/*.jsonl "$f"/synthetic/*; do
    sample "read-${file##*/}" --read "$file"
done
for id in 01 02; do
    "$work/search" "$f/sessions/$id.jsonl" > "$lab/queries-$id.csv"
done
echo "Complete $lab"
