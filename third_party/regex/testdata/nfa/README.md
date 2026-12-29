# Thompson NFA goldens

What regex-syntax 0.8.11 and regex-automata 0.4.18, the versions mln-rs's
`Cargo.lock` pins, return for UTF-8 range sequences, look-around assertions
and hand-built Thompson NFAs, read by `syntax_utf8_test.odin`
(`port__utf8__sequences_match_the_crates`), `automata_util_look_test.odin`
(`port__util__look__looks_and_sets_match_the_crates`) and
`automata_nfa_thompson_builder_test.odin`
(`port__nfa__thompson__builder__scripts_match_the_crates`). The tests compare
each line exactly.

## utf8_sequences.tsv

Columns: start and end scalar value (lowercase hex), then what
`Utf8Sequences::new(start, end)` yields: the sequences separated by spaces,
each sequence's byte ranges `hh-hh` separated by commas. The ranges are the
encoding boundaries (1 to 4 bytes, around the surrogates), the ranges of
Unicode classes (`\w`, `\d`, `\s`, `\pL`, `\p{Greek}`, `.`, ...) and of
mln-rs's patterns (the regex plugin's, the street-names probe's,
tools/bench's), then deterministic random ranges up to 2000 rows.

## look.tsv

- `look<TAB>repr<TAB>reversed repr<TAB>char`: each `Look`, its
  `reversed()` and its `as_char()` (hex).
- `set<TAB>bits<TAB>Debug<TAB>len<TAB>iter`: a `LookSet` by its bits (hex),
  its `Debug` text, `len()` and the reprs `iter()` yields, comma-separated.
  The test also round-trips each set through `write_repr`/`read_repr`.
- `match<TAB>line terminator<TAB>haystack<TAB>look<TAB>bits`:
  `LookMatcher::matches` of the look (repr, hex) with the line terminator
  (hex byte) set, over the haystack (hex bytes, also invalid UTF-8) at every
  position from 0 to its length, `1` or `0` each.

## builder.tsv

Columns: a script of `thompson::Builder` calls on a new builder, space
separated, and the results, `;` separated, one per call: `ok:<value>`,
`err:<Display>` (followed by `: <Display of the source>` for capture group
errors) or `panic:<message>` where Rust panics (the Odin code returns a misuse
error with that message), each followed by `@<Builder::memory_usage()>`.

The calls (`<n>` a decimal state ID, `<hh>` a hex byte):

| Call | Builder method | Value |
| --- | --- | --- |
| `P` | `start_pattern` | pattern ID |
| `F<n>` | `finish_pattern(n)` | pattern ID |
| `E` | `add_empty` | state ID |
| `U<n>,...` | `add_union(vec)` (`U` alone: empty) | state ID |
| `V<n>,...` | `add_union_reverse(vec)` | state ID |
| `R<hh>-<hh>><n>` | `add_range(Transition)` | state ID |
| `S<hh>-<hh>><n>,...` | `add_sparse(vec)` (`S` alone: empty) | state ID |
| `K<repr>><n>` | `add_look(n, look)`, repr in hex | state ID |
| `C<index>[=<name>]` | `add_capture_start(StateID::ZERO, index, name)` | state ID |
| `D<index>` | `add_capture_end(StateID::ZERO, index)` | state ID |
| `X` | `add_fail` | state ID |
| `M` | `add_match` | state ID |
| `H<from>><to>` | `patch(from, to)` | empty |
| `L<n>`, `L_` | `set_size_limit(Some(n))`, `set_size_limit(None)` | empty |
| `u1`, `u0` | `set_utf8` | empty |
| `r1`, `r0` | `set_reverse` | empty |
| `T<hh>` | `set_look_matcher` with that line terminator | empty |
| `Z` | `clear` | empty |
| `B<a>,<u>` | `build(a, u)` | the NFA |

An NFA is written as `sa=<start_anchored> su=<start_unanchored>
sp=[<start_pattern of each pattern>] pl=<pattern_len> cap=<has_capture>
emp=<has_empty> u8=<is_utf8> rev=<is_reverse>
asa=<is_always_start_anchored> lt=<line terminator> any=<look_set_any bits>
pre=<look_set_prefix_any bits> mem=<memory_usage()>
gi=<group_info pattern_len>/<all_group_len>/<slot_len> states=[...]`, the
states comma-separated: `rhh-hh>n` (byte range), `s(hh-hh>n ...)` (sparse),
`d` (dense), `k<repr>>n` (look), `u(n ...)` (union), `b<alt1>/<alt2>`
(binary union), `c<next>/<pattern>/<group>/<slot>` (capture), `f` (fail) and
`m<pattern>` (match).

The scripts: by hand, the `Builder` docs' examples, every kind of state,
unions of each size, empty chains, looks in and out of prefixes, captures
(duplicate, named first, missing, discontiguous, invalid and unmatched
indices), size limits, configuration and misuse; then 500 deterministic
random scripts. The random scripts only reference states that exist and
only point unconditional epsilon transitions (empty states and
single-alternate unions) forward, so building neither indexes out of bounds
nor loops.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
