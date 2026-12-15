// survey <file>: what a grammar's tree costs and what of it is hidden nodes that inlining their rules would remove.
// Build: clang -O2 -DLANG_FN=tree_sitter_kotlin -I Vendor/tree-sitter/lib/include -I Vendor/tree-sitter/lib/src \
//   Vendor/tree-sitter/lib/src/lib.c <grammar>/src/parser.c [<grammar>/src/scanner.c] scripts/tree-memory/survey.c -o /tmp/survey
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <malloc/malloc.h>
#include "tree_sitter/api.h"
#include "subtree.h"
#include "tree.h"
const TSLanguage *LANG_FN(void);

static long long live;
static void *cm(size_t n) { void *p = malloc(n); live += malloc_size(p); return p; }
static void *cc(size_t c, size_t n) { void *p = calloc(c, n); live += malloc_size(p); return p; }
static void *cr(void *q, size_t n) { if (q) live -= malloc_size(q); void *p = realloc(q, n); live += malloc_size(p); return p; }
static void cf(void *p) { if (p) live -= malloc_size(p); free(p); }
static size_t rounded(size_t n) { return (n + 15) / 16 * 16; }

int main(int argc, char **argv) {
    ts_set_allocator(cm, cc, cr, cf);
    FILE *f = fopen(argv[1], "rb"); fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
    char *src = malloc(n); fread(src, 1, n, f); fclose(f);
    TSParser *parser = ts_parser_new();
    const TSLanguage *lang = LANG_FN();
    ts_parser_set_language(parser, lang);
    long long before = live;
    TSTree *tree = ts_parser_parse_string(parser, NULL, src, (uint32_t)n);
    ts_parser_reset(parser);
    long long treeBytes = live - before;
    static long long bytes[4096], count[4096];
    long long heapNodes = 0, wrapBytes = 0, wrapCount = 0, hiddenBytes = 0, repeatBytes = 0;
    Subtree *stack = malloc(sizeof(Subtree) * 4000000); int top = 0;
    stack[top++] = tree->root;
    while (top) {
        Subtree s = stack[--top];
        if (s.data.is_inline) continue;
        heapNodes++;
        TSSymbol sym = ts_subtree_symbol(s);
        uint32_t cc = s.ptr->child_count;
        size_t b = rounded(sizeof(SubtreeHeapData) + cc * sizeof(Subtree));
        if (sym < 4096) { bytes[sym] += b; count[sym]++; }
        if (cc > 0 && !s.ptr->visible) {
            const char *name = ts_language_symbol_name(lang, sym);
            if (strstr(name, "_repeat")) repeatBytes += b;
            else { hiddenBytes += b; if (cc == 1) { wrapBytes += b; wrapCount++; } }
        }
        Subtree *ch = ts_subtree_children(s);
        for (uint32_t i = 0; i < cc; i++) stack[top++] = ch[i];
    }
    printf("%s: %.2f MB source, tree %.1f MB (x%.1f), %lld heap nodes\n", argv[1], n / 1e6, treeBytes / 1e6, (double)treeBytes / n, heapNodes);
    printf("  hidden one-child wrappers: %lld nodes, %.1f MB (%.0f%% of the tree)\n", wrapCount, wrapBytes / 1e6, 100.0 * wrapBytes / treeBytes);
    printf("  all hidden non-repeat nodes: %.1f MB (%.0f%%); repeat nodes: %.1f MB (%.0f%%)\n", hiddenBytes / 1e6, 100.0 * hiddenBytes / treeBytes, repeatBytes / 1e6, 100.0 * repeatBytes / treeBytes);
    // the heaviest hidden symbols
    for (int k = 0; k < 6; k++) {
        int best = -1; long long bb = 0;
        for (int i = 0; i < 4096 && i < (int)ts_language_symbol_count(lang); i++) {
            const char *nm = ts_language_symbol_name(lang, i);
            if (!nm || ts_language_symbol_type(lang, i) != TSSymbolTypeAuxiliary && nm[0] != '_') continue;
            if (bytes[i] > bb) { bb = bytes[i]; best = i; }
        }
        if (best < 0 || bb == 0) break;
        printf("    %-36s %9lld nodes %7.1f MB\n", ts_language_symbol_name(lang, best), count[best], bb / 1e6);
        bytes[best] = 0;
    }
    return 0;
}
