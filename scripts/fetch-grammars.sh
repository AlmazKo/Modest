#!/bin/sh
# Fetches tree-sitter and the grammars Modest compiles in, at pinned versions, into Vendor/ (not in git:
# the generated parsers are tens of megabytes of C). XcodeGen runs this before generating the project;
# it does nothing when everything is already there. Add a language here, in project.yml and in CodeLanguage.
set -e
cd "$(dirname "$0")/.."
mkdir -p Vendor/queries

fetch() {  # <github owner/repo> <tag, or a full commit hash where there is no tag to pin>
    dir="Vendor/$(basename "$1")"
    if [ -f "$dir/.version" ] && [ "$(cat "$dir/.version")" = "$2" ]; then return; fi
    rm -rf "$dir"
    if [ ${#2} -eq 40 ]; then
        git init -q "$dir"
        git -C "$dir" fetch -q --depth 1 "https://github.com/$1.git" "$2"
        git -C "$dir" checkout -q FETCH_HEAD
    else
        git clone -q --depth 1 --branch "$2" "https://github.com/$1.git" "$dir"
    fi
    rm -rf "$dir/.git"
    echo "$2" > "$dir/.version"
    echo "fetched $1 $2"
}

fetch tree-sitter/tree-sitter            v0.27.2
fetch tree-sitter/tree-sitter-json       v0.24.8
fetch tree-sitter-grammars/tree-sitter-yaml v0.7.2
fetch alex-pinkus/tree-sitter-swift      0.7.4-with-generated-files
fetch fwcd/tree-sitter-kotlin            0.3.8
fetch tree-sitter/tree-sitter-java       v0.23.5
fetch tree-sitter/tree-sitter-python     v0.25.0
fetch tree-sitter/tree-sitter-javascript v0.25.0
fetch tree-sitter/tree-sitter-typescript v0.23.2
fetch tree-sitter/tree-sitter-go         v0.25.0
fetch tree-sitter/tree-sitter-rust       v0.24.2
fetch tree-sitter/tree-sitter-bash       v0.25.1
fetch tree-sitter-grammars/tree-sitter-toml v0.7.0
fetch tree-sitter/tree-sitter-html       v0.23.2
fetch tree-sitter/tree-sitter-css        v0.25.0
fetch tree-sitter-grammars/tree-sitter-scss v1.0.0
fetch camdencheek/tree-sitter-dockerfile v0.2.0
fetch tree-sitter-grammars/tree-sitter-xml v0.7.0
fetch justinmk/tree-sitter-ini           v1.4.0
fetch tree-sitter-grammars/tree-sitter-properties v0.3.0
fetch tree-sitter-grammars/tree-sitter-make v1.1.1
fetch the-mikedavis/tree-sitter-diff     v0.2.0
fetch tree-sitter-grammars/tree-sitter-lua v0.5.0
fetch tree-sitter/tree-sitter-c          v0.24.2
fetch tree-sitter/tree-sitter-cpp        v0.23.4
fetch tree-sitter/tree-sitter-ruby       v0.23.1
fetch murtaza64/tree-sitter-groovy       initial
# SQL's tags hold no generated parser; this is the gh-pages branch, which does (2026-11-10).
fetch DerekStride/tree-sitter-sql        2d088525f3f986108d969dab526a0d7129281e24

fetch tree-sitter/tree-sitter-c-sharp    v0.24.0
fetch tree-sitter/tree-sitter-php        v0.25.2
fetch tree-sitter/tree-sitter-scala      v0.26.14
fetch r-lib/tree-sitter-r                v1.3.0
fetch tree-sitter-grammars/tree-sitter-hcl v1.2.0

# Parsers kept in the repository replace the fetched ones (how each is made: scripts/json-grammar.sh).
cp Resources/grammars/json/parser.c Vendor/tree-sitter-json/src/parser.c
cp Resources/grammars/json/tree_sitter/*.h Vendor/tree-sitter-json/src/tree_sitter/

# One highlight query per language, as the app loads them. TypeScript's queries extend JavaScript's.
for lang in json yaml swift kotlin java python javascript go rust bash toml html css dockerfile ini properties make diff lua c ruby groovy sql php scala r; do
    cp "Vendor/tree-sitter-$lang/queries/highlights.scm" "Vendor/queries/$lang.scm"
done
cat Vendor/tree-sitter-javascript/queries/highlights.scm Vendor/tree-sitter-typescript/queries/highlights.scm > Vendor/queries/typescript.scm
cat Vendor/tree-sitter-javascript/queries/highlights.scm Vendor/tree-sitter-javascript/queries/highlights-jsx.scm \
    Vendor/tree-sitter-typescript/queries/highlights.scm > Vendor/queries/tsx.scm
cp Vendor/tree-sitter-c-sharp/queries/highlights.scm Vendor/queries/csharp.scm
cp Vendor/tree-sitter-xml/queries/xml/highlights.scm Vendor/queries/xml.scm
# C++ is C and more, SCSS is CSS and more: their queries go after the ones they build on.
cat Vendor/tree-sitter-c/queries/highlights.scm Vendor/tree-sitter-cpp/queries/highlights.scm > Vendor/queries/cpp.scm
cat Vendor/tree-sitter-css/queries/highlights.scm Vendor/tree-sitter-scss/queries/highlights.scm > Vendor/queries/scss.scm
# Queries kept in the repository replace the grammar's own.
cp Resources/queries/*.scm Vendor/queries/
