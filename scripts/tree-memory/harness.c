// harness <file> [utf16]: parses a JSON file with the vendored tree-sitter and reports what the tree costs.
// Build from the repository root: clang -O2 -I Vendor/tree-sitter/lib/include -I Vendor/tree-sitter/lib/src \
//   Vendor/tree-sitter/lib/src/lib.c Vendor/tree-sitter-json/src/parser.c scripts/tree-memory/harness.c -o /tmp/harness
// Another grammar: its parser.c (and scanner.c) and its tree_sitter_<lang>() in place of JSON's.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <malloc/malloc.h>
#include <time.h>
#include "tree_sitter/api.h"
const TSLanguage *tree_sitter_json(void);

static long long live, peak, nlive, hist[64];
static int bucket(size_t s) { int b = (int)(s / 16); return b > 63 ? 63 : b; }
static void note(void *p, int sign) { if (!p) return; size_t s = malloc_size(p); live += sign * (long long)s; nlive += sign; hist[bucket(s)] += sign; if (live > peak) peak = live; }
static void *cm(size_t n) { void *p = malloc(n); note(p, 1); return p; }
static void *cc(size_t c, size_t n) { void *p = calloc(c, n); note(p, 1); return p; }
static void *cr(void *q, size_t n) { note(q, -1); void *p = realloc(q, n); note(p, 1); return p; }
static void cf(void *p) { note(p, -1); free(p); }

int main(int argc, char **argv) {
    ts_set_allocator(cm, cc, cr, cf);
    FILE *f = fopen(argv[1], "rb"); fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
    char *src = malloc(n); fread(src, 1, n, f); fclose(f);
    int utf16 = argc > 2;
    char *text = src; long len = n;
    if (utf16) { uint16_t *w = malloc(n * 2); for (long i = 0; i < n; i++) w[i] = (unsigned char)src[i]; text = (char *)w; len = n * 2; }
    TSParser *parser = ts_parser_new();
    ts_parser_set_language(parser, tree_sitter_json());
    long long base = live;
    clock_t t0 = clock();
    TSTree *tree = ts_parser_parse_string_encoding(parser, NULL, text, (uint32_t)len, utf16 ? TSInputEncodingUTF16LE : TSInputEncodingUTF8);
    double secs = (double)(clock() - t0) / CLOCKS_PER_SEC;
    long long afterParse = live;
    ts_parser_reset(parser);
    printf("%s, %s: %.1f MB source, parse %.2f s\n", argv[1], utf16 ? "UTF-16" : "UTF-8", n / 1e6, secs);
    printf("  live after parse: %.1f MB in %lld allocations (%.1fx the source); after parser reset %.1f MB; peak %.1f MB\n",
           (afterParse - base) / 1e6, nlive, (afterParse - base) / (double)n, (live - base) / 1e6, peak / 1e6);
    printf("  by size:"); for (int b = 0; b < 64; b++) if (hist[b] > 100000) printf(" %d-%dB:%lld", b * 16, b * 16 + 15, hist[b]); printf("\n");
    // visible nodes by type
    TSTreeCursor c = ts_tree_cursor_new(ts_tree_root_node(tree));
    static long long count[1024]; long long total = 0;
    for (;;) {
        TSNode node = ts_tree_cursor_current_node(&c); count[ts_node_symbol(node)]++; total++;
        if (ts_tree_cursor_goto_first_child(&c)) continue;
        while (!ts_tree_cursor_goto_next_sibling(&c)) { if (!ts_tree_cursor_goto_parent(&c)) goto done; }
    }
done:
    printf("  visible nodes: %lld (named+anonymous)\n  ", total);
    for (int s = 0; s < 1024; s++) if (count[s] > 100000) printf(" %s:%lld", ts_language_symbol_name(tree_sitter_json(), s), count[s]);
    printf("\n");
    ts_tree_cursor_delete(&c);
    ts_tree_delete(tree);
    printf("  after tree delete: %.1f MB live\n", (live - base) / 1e6);
    return 0;
}
