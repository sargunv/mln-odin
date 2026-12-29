# What mln-rs answers and finds

`json_calls.txt` is what `port__style__json__answers_as_rust` of `style`
runs. Each pair of lines is a call of the style's JSON-text API (an operation
and its arguments, separated by tabs) and, after `= `, its answer: the JSON
text it reads, `none`, `ok`, or an error's kind and message. The calls go on
from one style to the next: every root property read, set to values it takes and
refuses, and read back; texts that aren't JSON; state and its defaults;
transitions finer than a millisecond; layers of every built-in type added, moved
and refused; and layer properties, filters, zoom ranges and extension members.

`diffs.txt` is what `port__style__diff__finds_what_rust_finds` compares
`style_diff_between` with. Each pair of lines is an old and a new style, separated by a
tab, and the changes from one to the other. A style is its layers, sources and
images, each an id's letter and the variant of the item with that id, such as
`a0 b2|c1|a0`; an old style `none` is a renderer with nothing yet.

A Rust program writes both.
