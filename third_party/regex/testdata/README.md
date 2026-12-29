# regex goldens

What regex 1.13.2 (with regex-syntax 0.8.12 and regex-automata 0.4.19, the
versions mln-rs's `Cargo.lock` pins, default features) returns, for the
differential tests of this package.

## replace.tsv

`regex_string_test.odin` (`port__regex__string__replace_all_and_name_equal_the_crates`)
compiles each row's pattern with `regex_make` and compares, exactly:

- `match<TAB>pattern<TAB>haystack<TAB><TAB>result`: `Regex::is_match(haystack)`,
  `true` or `false`.
- `replace<TAB>pattern<TAB>haystack<TAB>template<TAB>result`: the result of
  `Regex::replace_all(haystack, template)` (the `&str` replacer, with its
  `$`-interpolation).
- `name<TAB>pattern<TAB>haystack<TAB>group name<TAB>result`: `Regex::captures`
  then `Captures::name(group name)`; the result is `none` when `captures`
  found no match, `unset` when the group took no part in the match, else `=`
  followed by the group's text.
- `new<TAB>pattern<TAB><TAB><TAB>result`: what `Regex::new(pattern)` returns,
  `ok`, or `err=` followed by the error's `Display` text.

Fields escape `\` as `\\`, tab, newline and carriage return as `\t`, `\n`, `\r`,
and the other ASCII control bytes as `\xHH`; everything else, UTF-8 included, is
as is. Only patterns that compile have `match`, `replace` and `name` rows; every
pattern of the cases below has one `new` row (in order, each once), and so do
the patterns of the toml tests marked `compiles = false` and hand-written error
probes: every kind of syntax error the parser and the translator report, error
spans across lines, nesting at and past the nest limit, and patterns too big to
compile (CompiledTooBig). A `new` row is left out where building the forward
Thompson NFA alone, as the Odin code does, decides differently from `Regex::new`:
regex-automata's meta strategy also builds a reverse NFA, which can pass the
size limit where the forward one does not, and builds no NFA for some literal
patterns. The oracle prints those patterns (`\pL{500}`: Rust says
CompiledTooBig, the Odin code compiles it).

The cases, in order, each once:

| Cases | What they hold |
| --- | --- |
| regex's tests | Every test of regex 1.13.2's `testdata/*.toml` that a default `Regex` can express: one pattern; no `anchored`, `bounds`, `line-terminator` or `unescape`; `match-kind` leftmost-first and `search-kind` leftmost (or unset); not `utf8 = false` or `compiles = false`. `case-insensitive = true` and `unicode = false` become `(?i)` and `(?-u)` prefixes. |
| mln-rs's patterns | The regex plugin's test patterns (`^I-\d+`, `Route (\d+)` with `US-$1`), the street-names probe's abbreviations (`\bStreet$` with `St`, …) over street names and its `(?i)` queries, tools/bench's `^[A-Z][a-z]+\s+(St\|Ave\|Blvd)$`, tools/c-abi-test's result-line pattern with its named groups over PASS, FAIL and IGNORE lines, and render-test filters over test ids. |

Each case has a `match` row, then its `replace` rows. The templates of every
case: `$0`, `$1`, `${1}x`, `$1x`, `$name` and `${name}`
for each named group (with the name `name` when the pattern has none), `$$`,
`$`, `${`, `$10`, the literal `<>`, the empty string, and four edge cases of
reference parsing (`${+1}`, `$01`, `${9223372036854775808}`,
`${18446744073709551616}`), then the case's own (the mln-rs patterns'
replacements). Each named group of a case also gets a `name` row.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
