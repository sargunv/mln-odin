# regex-syntax AST goldens

What regex-syntax 0.8.11, the version mln-rs's `Cargo.lock` pins, builds
and reports for a corpus of patterns, read by `syntax_ast_test.odin`:
`port__ast__visitor__visit_traces_equal_the_crates`,
`port__ast__error_kinds_display_as_the_crates` and
`port__ast__parse_errors_have_the_crates_spans`.

The corpus, each pattern with its parser options, once:

| Patterns | What they hold |
| --- | --- |
| mln-rs's | The patterns of the regex plugin's tests and showcase, the bench, tools/c-abi-test and render-test filters. |
| Hand-written | Every node, item, flag, escape, class form, set operation and repetition; whitespace mode with comments; octal and empty-min-range escapes; groups, classes and repetitions nested 1, 2, 10, 100, 249 and 250 deep (the default nest limit is 250); 120 nested set operations; a 300-way alternation, a 500-literal concatenation and a 200-item class; and malformed patterns for each parse error. |
| regex-syntax's tests | The string literals that `src/ast/parse.rs`'s tests hand to `parser`, `parser_octal`, `parser_empty_min_range`, `parser_nest_limit` and `parser_ignore_whitespace`, with those options. |
| regex's tests | Every `regex` of regex 1.13.1's `testdata/*.toml`. |

Formats (tab-separated; a string is `x` followed by the hex of its UTF-8
bytes; a span is `offset,line,column-offset,line,column`; options are `-`, or
`w` ignore_whitespace, `o` octal, `e` empty_min_range and `n<limit>`
nest_limit):

- `asts.tsv`: one line per pattern that parses (`parse_with_comments`):
  pattern, options, the dump (the comment count, each comment's span and
  text, then the `Ast` in prefix order: each node's Rust variant name and
  fields, child counts before children), the trace of `ast::visit` with a
  visitor recording every call (`start`, `pre`/`post` with the node's kind,
  `span()` with `is_one_line`/`is_empty`, `is_empty()` and its kind's
  methods: `Flags::flag_state` of each flag, `Literal::byte`,
  `ClassUnicode::is_negated`, `RepetitionRange::is_valid`,
  `Group::is_capturing`/`capture_index`/`flags`; `alt`, `cat`; `ipre`/`ipost`
  with the class item's kind, span and methods; `bpre`/`bin`/`bpost` with the
  operation's kind, span and both sides' `span()`; `finish`), and the index
  of the middle call: a visitor that fails at that call stops the visit with
  exactly the calls before it and that one (the oracle asserts it).
- `errors.tsv`: one line per pattern that fails: pattern, options, the
  `ErrorKind` (Debug name; `:<span>` for the original span of the duplicate
  and repeated-negation kinds, `:<limit>` for `NestLimitExceeded`), the
  error's span, its `auxiliary_span()` (`-` for none) and the kind's Display.
- `error_kinds.tsv`: every `ErrorKind`, `NestLimitExceeded` with the limits
  0, 1, 250 and `u32::MAX`, and its Display.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another regex-syntax version.
