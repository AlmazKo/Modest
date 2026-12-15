; Modest's own JSON highlights, used instead of the grammar's. The grammar's file names the key pattern
; before the string pattern; the later pattern wins for the same node, so keys came out as strings.

(string) @string

(pair
  key: (_) @string.special.key)

(number) @number

[
  (null)
  (true)
  (false)
] @constant.builtin

(escape_sequence) @escape

(comment) @comment
