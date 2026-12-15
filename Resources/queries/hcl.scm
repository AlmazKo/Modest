(comment) @comment
(block (identifier) @keyword)
(attribute (identifier) @property)
(function_call (identifier) @function)
(get_attr (identifier) @property)
(string_lit) @string
(template_literal) @string
(heredoc_identifier) @string
(numeric_lit) @number
(bool_lit) @boolean
(null_lit) @constant
(template_interpolation_start) @punctuation.special
(template_interpolation_end) @punctuation.special
