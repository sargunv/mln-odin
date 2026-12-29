# unicode_bidi goldens

What unicode-bidi 0.3.18, the version mln-rs's `Cargo.lock` pins, with its
default features (`std`, `hardcoded-data`) as mln-rs's workspace enables them,
answers through the API mln-rs reaches (mln_engine's `text/bidi.rs`,
`tools/unicode-tables`): `UNICODE_VERSION`, `bidi_class`, `BidiInfo::new` with
its `original_classes`, `levels` and `paragraphs`, and `BidiInfo::visual_runs`.
The tests compare every answer exactly:

- `char_data_test.odin`'s `port__char_data__bidi_class_equals_the_crates`
  reads `bidi_class.tsv`;
- `lib_test.odin`'s `port__lib__visual_runs_equal_the_crates` reads
  `bidi.tsv`;
- `prepare_test.odin`'s `port__prepare__stages_equal_the_crates` reads
  `stages.tsv`: the level-resolution stages `BidiInfo::new` runs per
  paragraph, one by one.

Lines starting with `#` are comments; fields are separated by tabs.

## bidi_class.tsv

One `version` row (`UNICODE_VERSION`'s major, minor and update numbers), then
every maximal run of consecutive code points, from U+0000 to U+10FFFF with the
surrogates left out (they are not `char`s), whose characters share one class:
`<first> <last> <class>`, code points in lowercase hex, the class by its Rust
variant name (the Odin member's name).

## bidi.tsv

One `version` row, then one block per case, then the random strings.

A case's block:

- `case <label> <default level> <text>`: where the text comes from, the
  `default_para_level` passed to `BidiInfo::new` (`none`, `0` or `1`), and the
  text's code points in lowercase hex separated by spaces (empty for `""`);
- `classes <rle>` and `levels <rle>`: `original_classes` and `levels`, one per
  byte, run-length encoded as `value*count` items separated by commas (a class
  by its name, a level by its number);
- one `para <start> <end> <level>` row per paragraph;
- one `line <paragraph> <start> <end> <levels> <runs>` row per line passed to
  `visual_runs` (with the paragraph of that index): the levels it returns
  (all of them, run-length encoded) and its runs in visual order as
  `start-end` byte ranges separated by commas; or `line <paragraph> <start>
  <end> panic` where `visual_runs` panics (the Odin code returns `ok = false`).

The lines of a case are each paragraph whole and, when it has two characters
or more, its halves, split at the start of character `n / 2` of its `n`
(edge cases list other lines, among them lines that make Rust panic). The
cases are:

- `bidi-character-test:<line>`: 3,000 lines sampled evenly (line
  `k * N / 3000` of the file's `N` test lines, for `k` from 0) from Unicode
  16.0.0's `BidiCharacterTest.txt`, with their paragraph direction as the
  default level (0: `0`, 1: `1`, 2: `none`);
- `engine:<path>`: the strings of `crates/core/engine/src/text/bidi.rs`'s
  tests that are not plain ASCII or that hold a line feed, with no default
  level, as the engine passes them;
- `render-test:<path>`: every string in the render tests' JSON files
  (`tools/render-test/testdata/**/*.json` and `*.geojson`: keys and values)
  that holds a character of class R, AL or AN or an explicit or isolate
  control, with no default level;
- `edge`: texts at the edges of the algorithm (empty text, paragraph
  separators, unmatched and nested isolates, embeddings past the maximum
  depth, a line of level 126 only, empty lines, lines inside a character,
  whitespace at line ends, bracket pairs, the bracket stack's limit of 63
  openers within one level run and across the level runs of a sequence,
  numbers and marks).

The random strings:

- `alphabet <code points>`: the first character of each class (in
  `BidiClass`'s order: `AL`, `AN`, `B`, ... `WS`), then every bracket of
  `BidiBrackets.txt` (both columns, in its order, without repeats);
- `random <seed> <count> <chunk> <bound>`: the strings are drawn with
  xorshift64 (`x ^= x << 13; x ^= x >> 7; x ^= x << 17`, starting from the
  seed, in hex); for each string, in order: its length is `next % bound`
  characters, its default level `next % 3` (0: `none`, 1: `0`, 2: `1`), and
  each character `alphabet[next % len(alphabet)]`;
- one `hash <chunk> <first> <count> <fnv>` row per chunk of `chunk` strings:
  the FNV-1a 64 hash (in hex) of the blocks the strings `first ..< first +
  count` would have as cases labelled `random:<index>`, with the default
  lines.

## stages.tsv

What the crate's private stages answer, which `BidiInfo::new` runs on each
paragraph (`compute_bidi_info_for_para`): `explicit::compute`,
`prepare::isolating_run_sequences`, then `implicit::resolve_weak` and
`implicit::resolve_neutral` on each isolating run sequence in turn, and
`implicit::resolve_levels`. One `version` row, then one block per case, then
the random strings.

A case's block is its `case` row, as in `bidi.tsv`, then for each paragraph
of `InitialInfo::new` (every paragraph, also the pure left-to-right ones
`BidiInfo::new` skips), with classes and levels run-length encoded as in
`bidi.tsv` over the paragraph's bytes and runs as `start-end` byte ranges
(paragraph-relative) separated by commas:

- `para <start> <end> <level> <isolates>`: the paragraph's range and level,
  and `1` when it holds an isolate initiator (`RLI`, `LRI` or `FSI` among its
  classes: the `has_isolate_controls` flag), else `0`;
- `explicit <levels> <classes> <runs>`: the levels, processing classes and
  level runs `explicit::compute` leaves, starting from every level at the
  paragraph's and the processing classes equal to the original ones;
- `seq <k> <runs> <sos> <eos>`: each isolating run sequence, in the order
  `isolating_run_sequences` returns them;
- `weak <k> <classes>` and `neutral <k> <classes>`: the processing classes
  after `resolve_weak`, then `resolve_neutral`, of sequence `k`;
- `resolved <levels> <max level>`: the levels and the maximum level
  `resolve_levels` returns.

The cases are the `case` rows of `bidi.tsv`, in its order, then `stage-edge`
cases: bracket pairs after an isolate, whose preceding strong type
`resolve_neutral` looks for across the isolate (`iter_backwards_from` walks each
earlier level run of the sequence from its start, not its end). The random
strings follow `bidi.tsv`'s rules (`alphabet`, `random` and `hash` rows, the
alphabet copied from `bidi.tsv`) with their own seed and length bound; their
hashes cover the blocks above.

The stage modules are private, so the file comes from a copy of unicode-bidi
0.3.18 with `explicit`, `implicit` and `prepare` made public and nothing else
changed, and is made after `bidi.tsv`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
It also reads `BidiCharacterTest.txt`, which is not one of the UCD files that
`tools/unicode_tables` reads.

The files need making again when mln-rs moves to another unicode-bidi version
(with the Unicode version `tools/unicode_tables` pins for it, `main.odin`'s
`UNICODE_BIDI_VERSION`), or when the engine's tests or the render tests gain
bidi strings.
