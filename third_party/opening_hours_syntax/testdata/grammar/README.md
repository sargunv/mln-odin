# opening_hours_syntax recognizer goldens

What the parser pest_derive 2.9.7 generates for opening-hours-syntax 2.1.6's
`grammar.pest` (the versions mln-rs's `Cargo.lock` pins) returns when started
from each of the grammar's rules. `grammar_test.odin` runs the same inputs
through `grammar_parse` and compares the text.

| File | What it holds | Test |
| --- | --- | --- |
| `rules.txt` | One case per line: the start rule's name, the input (escaped as `../inputs.txt` is: `\\` is a backslash and `\xHH` a control byte), then the result in `../pairs.txt`'s format: `ok` and the pairs in pre-order (`depth,rule,start,end`), or `err`, the error position, the positive and negative rules, and the `{:?}` of pest's error text. Every rule, `EOI` first then in `Rule` order, starts on a fixed set of inputs, then on up to 16 distinct texts it matched in `../inputs.txt`'s accepted expressions, each also cut by its last character and followed by `" "`, `"x"` and `","`. | `port__grammar__golden_rules` |

`port__grammar__golden_input_opening_hours` compares the recognizer from
`input_opening_hours` (the start rule `parse` uses) with `../pairs.txt`, which
`../README.md` describes.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. Its
`expand` binary prints the parser pest_derive generates for the grammar, which
`grammar.odin` follows.

The files need making again after `../inputs.txt` changes, or when mln-rs moves
to another opening-hours-syntax or pest version.
