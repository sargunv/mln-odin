# Pike VM and meta Core goldens

These files hold regex-automata 0.4.19's results for its Pike VM and for a meta
regex over it. `automata_nfa_thompson_pikevm_test.odin` checks the Odin code
against them. The cases are the TOML tests in regex 1.13.2's `testdata/`, minus
those that don't compile, use leftmost-longest semantics or search for
overlapping matches. A few edge cases and patterns that mln-rs uses are added to
them.

- `suite.tsv`: the Pike VM's `is_match`, `find_iter` and `captures_iter`, as
  regex-automata's own Pike VM suite runs them.
- `slots.tsv`: the Pike VM's `search_slots`, run with 0, 1, 2 and 3 slots, the
  implicit groups' slot count and every group's slot count, each at most the
  regex's slot count. Every slot starts out as None.
- `meta.tsv`: a `meta::Regex` built as regex-automata's meta suite builds it:
  `is_match`, `find_iter`, `captures_iter`, `search_half`, then `search_slots`
  with the slot counts of `slots.tsv`.

## Rows

Each row is one case, with tab-separated columns:

1. The case's name.
2. Case insensitive (`1`/`0`).
3. Unicode (`1`/`0`).
4. UTF-8 (`1`/`0`).
5. The line terminator, as two hex digits.
6. Anchored: `n` (no), `y` (yes) or `p<N>` (pattern N).
7. The match kind: `first` (leftmost-first) or `all`.
8. The search: `leftmost` or `earliest`.
9. The match limit, or `-`.
10. The span's start.
11. The span's end.
12. The number of patterns, N.
13. N columns with the patterns, then the haystack.

The result columns follow:

- `suite.tsv`: `is_match` (`1`/`0`), the matches and the captures.
- `slots.tsv`: one column for each slot count.
- `meta.tsv`: `is_match`, the matches, the captures, the half match, then one
  column for each slot count.

Each value is written as follows:

- Matches are `pid:start-end`, separated by spaces, or `-` for none.
- Captures are `pid:` followed by every group of the pattern, `start-end` or
  `_`, separated by commas. Several captures are separated by spaces, or the
  value is `-` for none.
- A half match is `pid:offset`, or `-`.
- Slots are `len=pid:slot,...`, with `-` for no pattern and `_` for an absent
  slot.

Patterns and haystacks escape bytes as `\\`, `\t`, `\n`, `\r`, and `\xHH` for
bytes below 0x20 or from 0x7f up.

In `meta.tsv`, `*` marks a value that regex-automata leaves unspecified and that
the tests skip. A value is unspecified where the meta regex's result in the
crate differs from the same search run on the Pike VM alone. Two cases produce
these. In an earliest search, a match can end at any point the engine chooses.
In `search_slots`, slots beyond the matching pattern's, or slots after a failed
search, are left however the engine leaves them.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
