# Thompson compiler and meta builder goldens

What regex-syntax 0.8.11 and regex-automata 0.4.18, the versions mln-rs's
`Cargo.lock` pins, return when they compile patterns to forward Thompson NFAs
and build meta regexes, read by `automata_nfa_thompson_compiler_test.odin`:
`port__nfa__thompson__compiler__nfas_match_the_crates` (nfas.tsv),
`port__meta__regex__builder_syntax_errors_match_the_crates` and
`port__meta__regex__builder_matches_the_crates` (meta.tsv). The tests compare
each line exactly.

Patterns and error text escape `\` as `\\`, tab, newline and carriage return
as `\t`, `\n`, `\r`, and the other ASCII control bytes as `\xHH`.

## nfas.tsv

Columns: a configuration, the number of patterns `n`, the `n` patterns, then
the result of `util::syntax::parse_many_with(patterns, &syntax_config)`
followed by `thompson::Compiler::new().configure(nfa_config)
.build_many_from_hir(&hirs)`:

- the NFA, written as in testdata/nfa/README.md (`sa=... states=[...]`);
- `big:<length>:<hash>` for an NFA whose text is longer than 16 KiB: its
  length and 64-bit FNV-1a hash (16 lowercase hex digits);
- `err:<Display>` of a `thompson::BuildError`;
- `syntax:<Display>` (escaped) of a `regex_syntax::Error`.

The configurations (`thompson_config(which, utf8, limit, lineterm)` is
`thompson::Config::new()` with `.utf8(utf8).reverse(false)
.nfa_size_limit(limit).shrink(false).which_captures(which)` and a look matcher
with that line terminator, what `meta::Config::to_thompson_config` makes):

| Id | Syntax config | Thompson config |
| --- | --- | --- |
| `d` | `utf8(true)` | `thompson_config(All, true, Some(10 MiB), b'\n')`, regex's own |
| `i` | default | `thompson_config(Implicit, true, Some(10 MiB), b'\n')` |
| `n` | default | `thompson_config(None, true, Some(10 MiB), b'\n')` |
| `b` | `utf8(false)` | `thompson_config(All, false, Some(10 MiB), b'\n')`, as `regex::bytes` |
| `t` | default | `thompson_config(All, true, Some(10 MiB), 0)` |
| `u` | default | `thompson::Config::new()` |
| `l<N>` | default | `thompson_config(All, true, Some(N), b'\n')` |

The rows: hand-picked edge cases of the compiler (every HIR kind, greedy and
lazy repetitions, literal alternations that take the literal trie path,
classes of every UTF-8 length, looks, captures) and the patterns mln-rs
compiles, each in every configuration; byte patterns in `b`; sets of
patterns in `d` and `n`; size limits around what a few patterns need; then
every test of regex 1.13.1's testdata/*.toml (its `regex`, with
`case-insensitive` and `unicode = false` written as `(?i)` and `(?-u)`
prefixes, `utf8 = false` in `b`, else `d`; `unescape` tests left out).
Duplicate rows are written once.

## meta.tsv

Columns: the number of patterns `n`, the `n` patterns, then what
`meta::Builder::build_many` returns with regex's configuration
(`meta::Config::new().nfa_size_limit(Some(10 MiB))
.hybrid_cache_capacity(2 MiB).match_kind(LeftmostFirst).utf8_empty(true)`,
syntax `syntax::Config::default().utf8(true)`): `ok`, or `err`, the
`meta::BuildError`'s `Display`, its `pattern()` (or `-`), its `size_limit()`
(or `-`) and the escaped `Display` of its `syntax_error()` (or `-`), tab
separated.

The rows: the edge cases and mln-rs's patterns, sets with syntax errors in
later patterns, size limit cases, and the non-`utf8 = false` tests of regex's
testdata/*.toml. Rust's meta builder also skips the NFA for some literal
patterns and builds a reverse NFA, which the Odin code does not; a row whose
size-limit outcome the forward NFA alone would decide differently is left
out (none at the time of writing).

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
