// walk <file>: every subtree of the parsed JSON, hidden ones too: how many of each symbol, inline or on the heap, and why not inline.
// Build from the repository root: clang -O2 -I Vendor/tree-sitter/lib/include -I Vendor/tree-sitter/lib/src \
//   Vendor/tree-sitter/lib/src/lib.c Vendor/tree-sitter-json/src/parser.c scripts/tree-memory/walk.c -o /tmp/walk
// Another grammar: its parser.c (and scanner.c) and its tree_sitter_<lang>() in place of JSON's.
#include <stdio.h>
#include <stdlib.h>
#include "tree_sitter/api.h"
#include "subtree.h"
#include "tree.h"
const TSLanguage *tree_sitter_json(void);

int main(int argc, char **argv) {
    FILE *f = fopen(argv[1], "rb"); fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
    char *src = malloc(n); fread(src, 1, n, f); fclose(f);
    TSParser *parser = ts_parser_new();
    const TSLanguage *lang = tree_sitter_json();
    ts_parser_set_language(parser, lang);
    TSTree *tree = ts_parser_parse_string(parser, NULL, src, (uint32_t)n);
    static long long heap[1024], inl[1024], leafHeap[1024], bigLookahead[1024], children[1024];
    Subtree *stack = malloc(sizeof(Subtree) * 1000000); int top = 0;
    stack[top++] = tree->root;
    while (top) {
        Subtree s = stack[--top];
        TSSymbol sym = ts_subtree_symbol(s);
        if (s.data.is_inline) { inl[sym]++; continue; }
        heap[sym]++;
        uint32_t cc = s.ptr->child_count;
        children[sym] += cc;
        if (cc == 0) { leafHeap[sym]++; if (s.ptr->lookahead_bytes >= 16) bigLookahead[sym]++; }
        Subtree *ch = ts_subtree_children(s);
        for (uint32_t i = 0; i < cc; i++) stack[top++] = ch[i];
    }
    printf("symbol                      heap      (leaves, lookahead>=16)   inline     avg children\n");
    for (int i = 0; i < (int)ts_language_symbol_count(lang) + 64 && i < 1024; i++) {
        if (heap[i] + inl[i] < 1000) continue;
        printf("%-24s %10lld  (%10lld, %10lld)  %10lld   %.1f\n", ts_language_symbol_name(lang, i), heap[i], leafHeap[i], bigLookahead[i], inl[i], heap[i] ? (double)children[i] / heap[i] : 0);
    }
    printf("sizeof(SubtreeHeapData) = %zu, sizeof(Subtree) = %zu\n", sizeof(SubtreeHeapData), sizeof(Subtree));
    return 0;
}
