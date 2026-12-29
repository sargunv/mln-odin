# regex-syntax parser goldens

What regex-syntax 0.8.12's AST parser, the version mln-rs's `Cargo.lock`
pins, builds and reports for a corpus of patterns that reach the parser's
paths `../syntax_ast`'s corpus leaves thin. `syntax_ast_parse_test.odin`
(`port__ast__parse__asts_equal_the_crates` and
`port__ast__parse__errors_equal_the_crates`) parses both corpora with
`syntax_ast_parse.odin` and compares exactly.

The corpus, each pattern with its parser options, once:

| Patterns | What they hold |
| --- | --- |
| Capture names | Unicode letters, combining marks (Other_Alphabetic and not), decimal, letter and other numbers in the first and later positions; `_`, `.`, `[`, `]`; every malformed or unclosed name; duplicates in and out of sorted order. |
| Whitespace mode | Unicode White_Space chars and a Pattern_White_Space char that is not one; spaces and comments inside hex escapes, counted repetitions, special word boundaries, Unicode classes, bracketed classes and groups; `x` turned on and off by flags and groups; EOF after each construct. |
| Positions | Patterns across `\n` and `\r\n` lines whose errors or nodes carry line and column numbers. |
| Counted repetitions | `u32` limits and overflow, leading zeros, spaces, empty and missing bounds, with and without `empty_min_range`. |
| Escapes | Hex escapes in every form, surrogates and out-of-range values; octal escapes with `octal`; special word boundaries; Unicode class names with `!=`, `:` and `=`; unrecognized escapes. |
| Classes | ASCII class openings that back up, set operators at every position, literal `-` and `]` openings, ranges over escapes and non-literals. |
| Groups and repetitions | Flags, look-around prefixes, unbalanced parentheses, alternations, and repetition operators without an operand. |
| Nest limits | Each node kind under `nest_limit` 0 to 3. |

Formats (tab-separated; a string is `x` followed by the hex of its UTF-8
bytes; a span is `offset,line,column-offset,line,column`; options are `-`, or
`w` ignore_whitespace, `o` octal, `e` empty_min_range and `n<limit>`
nest_limit):

- `asts.tsv`: one line per pattern that parses (`parse_with_comments`):
  pattern, options and the dump of `../syntax_ast/README.md` (the comment
  count, each comment's span and text, then the `Ast` in prefix order).
- `errors.tsv`: one line per pattern that fails: pattern, options, the
  `ErrorKind` (Debug name; `:<span>` for the original span of the duplicate
  and repeated-negation kinds, `:<limit>` for `NestLimitExceeded`), the
  error's span, its `auxiliary_span()` (`-` for none) and the kind's Display.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another regex-syntax version.
