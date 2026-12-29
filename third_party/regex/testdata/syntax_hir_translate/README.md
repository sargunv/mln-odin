# regex-syntax translator goldens

What regex-syntax 0.8.12, the version mln-rs's `Cargo.lock` pins, builds or
reports when its `Parser` parses a pattern and translates it to its
high-level IR, read by `syntax_hir_translate_test.odin`
(`port__hir__translate__hirs_equal_the_crates`,
`port__hir__translate__errors_equal_the_crates`) and `syntax_error_test.odin`
(`port__error__display_equals_the_crates`).

Formats (tab-separated; a string is `x` followed by the hex of its UTF-8
bytes; ranges are `[a-b,...]` with the bounds in lowercase hex when there are
at most 16 of them, else `<count>:<FNV-1a 64 of the ranges, each bound a
little-endian u32>`; `_` is `None`):

- Options: `-` for the defaults, or comma-separated tokens, in this order:
  `w` (ignore_whitespace), `o` (octal), `n<decimal>` (nest_limit), `b`
  (utf8 off), `i` (case_insensitive), `m` (multi_line), `s`
  (dot_matches_new_line), `R` (crlf), `U` (swap_greed), `u` (unicode off)
  and `l<hex byte>` (line_terminator).
- `hirs.tsv`: the patterns that parse and translate. Columns: pattern,
  options, and the `Hir` in prefix order, space-separated: each node's token
  (`E`, `L<hex bytes>`, `U<ranges>`, `B<ranges>`, `K<look repr>`,
  `R<min>,<max|_>,<g|l>`, `P<index>,<_|string>`, `C<n>`, `A<n>`) and its
  properties `{minimum_len,maximum_len,look_set,look_set_prefix,
  look_set_suffix,look_set_prefix_any,look_set_suffix_any (bits in hex),
  is_utf8,explicit_captures_len,static_explicit_captures_len,is_literal,
  is_alternation_literal}`, then its children (the dump of
  `testdata/syntax_hir/hirs.tsv`).
- `errors.tsv`: the patterns that fail. Columns: pattern, options, stage
  (`parse` for an `ast::Error`, `translate` for an `hir::Error`, `compile`
  for a pattern whose syntax is fine but whose `regex::Regex` is too big to
  build), the error kind's variant name, the span and the auxiliary span (or
  `-`) as `offset,line,column-offset,line,column`, and the error's `Display`
  text. A `compile` row's kind is `CompiledTooBig`, its spans `-` and its
  text regex's `Error` text.

The corpus: every pattern literal of the tests in regex-syntax's
`src/hir/translate.rs`, with octal on and, for the tests that translate bytes,
with UTF-8 off; the three fuzz regressions' patterns; the patterns of
`testdata/syntax_ast/{asts,errors}.tsv` and
`testdata/syntax_ast_parse/{asts,errors}.tsv` with their parser options (leaving
out rows with `e`, which `regex_syntax::ParserBuilder` lacks), each also with
UTF-8 off; and hand-written probes: classes, escapes, flags, dots, look-arounds
and repetitions under every option set, multi-line patterns for the error
formatter (spans across lines, line number padding, `\r\n`, auxiliary spans,
spans after a final line ending), every translator error, nest limits, huge
counted repetitions and patterns too big to compile. Wherever the options are
ones `regex::RegexBuilder` has, the oracle asserts that regex 1.13.2's
`Error::Syntax` text is regex-syntax's `Display`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another regex-syntax or regex
version.
