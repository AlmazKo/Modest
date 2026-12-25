(comment) @comment
[(keyword) "location" "if" "map"] @keyword
[(numeric_literal) (time) (size) (cpumask)] @number
[(boolean) (auto) (constant) (level) (connection_method)] @constant
[(string_literal) (quoted_string_literal) (file) (mask) (location_route)] @string
[(var) (variable)] @property
((value) @property (#match? @property "^[$]"))
((value) @string (#match? @string "^(/|[a-z]+://)"))
