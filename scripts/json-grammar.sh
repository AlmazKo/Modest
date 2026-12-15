#!/bin/sh
# Regenerates Modest's JSON parser into Resources/grammars/json from the upstream grammar in Vendor/tree-sitter-json,
# with one change: `_value` is inlined instead of being a supertype. Upstream wraps every value in a hidden one-child
# `_value` node; on a 28 MB JSON file those wrappers were 2.6 million of the tree's 10.9 million nodes, 250 MB of
# its 1125 MB. Nothing Modest queries names `_value`. fetch-grammars.sh lays the result over the fetched grammar.
# Run it again when the JSON grammar or tree-sitter is bumped; it needs Node (npx) and the network once.
set -e
cd "$(dirname "$0")/.."
cli=0.27.2   # the tree-sitter release in fetch-grammars.sh: the parser and its headers must match the runtime
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python3 - Vendor/tree-sitter-json/src/grammar.json "$work/grammar.json" <<'PY'
import json, sys
g = json.load(open(sys.argv[1]))
g["supertypes"] = [s for s in g.get("supertypes", []) if s != "_value"]
g["inline"] = sorted(set(g.get("inline", [])) | {"_value"})
json.dump(g, open(sys.argv[2], "w"), indent=2)
PY
(cd "$work" && npx -y "tree-sitter-cli@$cli" generate grammar.json)
out=Resources/grammars/json
rm -rf "$out"
mkdir -p "$out/tree_sitter"
cp "$work/src/parser.c" "$out/"
cp "$work/src/tree_sitter/"*.h "$out/tree_sitter/"
echo "generated $out with tree-sitter-cli $cli"
