# regex-syntax HIR goldens

What regex-syntax 0.8.11, the version mln-rs's `Cargo.lock` pins, builds
and reports for its high-level IR, its Unicode classes and its character
predicates, read by `syntax_hir_test.odin`
(`port__hir__smart_constructors_match_regex_syntax`,
`port__hir__class_operations_match_regex_syntax`) and
`syntax_unicode_test.odin` (`port__unicode__classes_match_regex_syntax`,
`port__lib__predicates_match_regex_syntax`).

Formats (tab-separated; a string is `x` followed by the hex of its UTF-8
bytes; ranges are `[a-b,...]` with the bounds in lowercase hex; `_` is
`None`):

- `classes.tsv`: every Unicode class query the translator can make, each
  with four flag sets. A query is `o` (a one-letter name, `\pX`), `b` (a
  binary property, general category or script name, `\p{name}`), `v` (a
  property name and value, `\p{name=value}`) or `p` (a Perl class, `d`, `s`
  or `w`). The corpus: every ASCII letter and digit as a one-letter name;
  every property name and alias, general category and script by every name;
  every value of every property by its canonical name and alias, and each
  property's first value by every alias of the property's name; and names
  with spacing, `is` prefixes, case, unknown names and values, and the
  special cases (`any`, `assigned`, `ascii`, `cf`, `sc`, `lc`, `age`).
  Columns: kind, name, value (`-` for none), flags (`-`, `i` for `(?i)`, `n`
  for `\P`/`\D`/`\S`/`\W`, `in` for both), and what the parser builds for
  the pattern: `err:<hir::ErrorKind Debug>`, `class:<range count>:<FNV-1a 64
  of the ranges, each bound a little-endian u32>`, `literal:<string>` or
  `fail` (an empty class).
- `hirs.tsv`: programs of a construction language and the `Hir` the smart
  constructors build from them. The language: `E` empty, `F` fail,
  `L<hex bytes>` literal, `U[ranges]` and `B[ranges]` classes, `K<n>` the
  look-around whose repr is `1 << n`, `D<n>` dot (0 AnyChar, 1 AnyByte,
  `2:<hex>` AnyCharExcept, 3 AnyCharExceptLF, 4 AnyCharExceptCRLF, `5:<hex>`
  AnyByteExcept, 6 AnyByteExceptLF, 7 AnyByteExceptCRLF),
  `R<min>,<max|_>,<g|l>(e)` repetition, `P<index>,<_|string>(e)` capture,
  `C(e e ...)` concatenation and `A(e e ...)` alternation. The programs are
  106 hand-written ones (literal merging, flattening, singleton and class
  alternations, common prefixes, repetitions of empty-matching expressions,
  captures, every dot and look-around) and 3000 random ones (xorshift64*,
  seed 0x9E3779B97F4A7C15; every fourth is an alternation of concatenations
  with a common prefix). The dump is the `Hir` in prefix order: each node's
  token (`E`, `L<hex>`, `U[ranges]`, `B[ranges]`, `K<repr>`,
  `R<min>,<max|_>,<g|l>`, `P<index>,<_|string>`, `C<n>`, `A<n>`) and its
  properties `{minimum_len,maximum_len,look_set,look_set_prefix,
  look_set_suffix,look_set_prefix_any,look_set_suffix_any (bits in hex),
  is_utf8,explicit_captures_len,static_explicit_captures_len,is_literal,
  is_alternation_literal}`, then its children. The oracle asserts that
  building a program twice gives equal `Hir`s and that a clone equals the
  original.
- `class_ops.tsv`: 800 random Unicode (`u`) and 400 random byte (`b`) class
  pairs (seed 0xD1B54A32D192ED03). Columns: kind, the ranges of A and of B as
  given to `new`, then A with B's ranges pushed, A union B, A intersect B, A
  minus B, A symmetric-difference B, A negated, A case-folded, and
  `is_ascii,minimum_len,maximum_len,literal,to_byte_class` (or
  `to_unicode_class`) of A.
- `lib.tsv`: `is_meta_character`, `is_escapeable_character` and
  `is_word_byte` over 0..=255 as 0/1 flags; the ranges of codepoints where
  `is_word_character` holds, as a count and FNV-1a 64 as in `classes.tsv`;
  `Properties::memory_usage` of an empty `Hir`; and the `Debug` of four
  `LookSet`s as `<bits in hex>=<string>`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another regex-syntax version.
