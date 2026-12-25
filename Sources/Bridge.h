// C the Swift code calls: tree-sitter, and the entry point of each grammar compiled in from Vendor/.
#include <tree_sitter/api.h>

const TSLanguage *tree_sitter_json(void);
const TSLanguage *tree_sitter_yaml(void);
const TSLanguage *tree_sitter_swift(void);
const TSLanguage *tree_sitter_kotlin(void);
const TSLanguage *tree_sitter_java(void);
const TSLanguage *tree_sitter_python(void);
const TSLanguage *tree_sitter_javascript(void);
const TSLanguage *tree_sitter_typescript(void);
const TSLanguage *tree_sitter_tsx(void);
const TSLanguage *tree_sitter_go(void);
const TSLanguage *tree_sitter_rust(void);
const TSLanguage *tree_sitter_bash(void);
const TSLanguage *tree_sitter_toml(void);
const TSLanguage *tree_sitter_html(void);
const TSLanguage *tree_sitter_css(void);
const TSLanguage *tree_sitter_scss(void);
const TSLanguage *tree_sitter_dockerfile(void);
const TSLanguage *tree_sitter_xml(void);
const TSLanguage *tree_sitter_ini(void);
const TSLanguage *tree_sitter_properties(void);
const TSLanguage *tree_sitter_make(void);
const TSLanguage *tree_sitter_diff(void);
const TSLanguage *tree_sitter_lua(void);
const TSLanguage *tree_sitter_c(void);
const TSLanguage *tree_sitter_cpp(void);
const TSLanguage *tree_sitter_ruby(void);
const TSLanguage *tree_sitter_groovy(void);
const TSLanguage *tree_sitter_sql(void);
const TSLanguage *tree_sitter_c_sharp(void);
const TSLanguage *tree_sitter_php(void);
const TSLanguage *tree_sitter_scala(void);
const TSLanguage *tree_sitter_r(void);
const TSLanguage *tree_sitter_hcl(void);
const TSLanguage *tree_sitter_objc(void);
const TSLanguage *tree_sitter_http(void);
const TSLanguage *tree_sitter_proto(void);
const TSLanguage *tree_sitter_graphql(void);
const TSLanguage *tree_sitter_strings(void);
const TSLanguage *tree_sitter_nginx(void);
const TSLanguage *tree_sitter_wesl(void);

#import "ModelSource.h"

// Swift cannot call the variadic shm_open directly.
#include <sys/mman.h>
#include <fcntl.h>
static inline int modelSharedMemory(const char *name) {
    return shm_open(name, O_RDWR | O_CREAT | O_EXCL, 0600);
}
