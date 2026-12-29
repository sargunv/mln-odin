# percent_encoding goldens

What percent-encoding 2.3.2, the version mln-rs's `Cargo.lock` pins, decodes
from each input. `golden_test.odin` decodes the same inputs with this package
and compares every result exactly.

`inputs.txt` holds one input per line, escaped: `\\` is a backslash and `\xHH`
a byte outside printable ASCII. The inputs are:

- hand-written edge cases: `%` at the end, `%` with one hex digit, `%%`,
  `%zz`, signs and spaces after `%`, `+` (not decoded), escapes of UTF-8 in
  either case, broken UTF-8 (overlong forms, surrogates, code points past
  U+10FFFF, truncated sequences), raw non-ASCII text and raw invalid bytes
  beside escapes, and long inputs;
- every byte escaped in upper and lower case, and `%` followed by every pair
  from a set of hex digits, near-digits and other bytes, alone and inside
  other text;
- 400 pseudo-random (xorshift64) strings over an alphabet rich in `%`, hex
  digits and UTF-8 fragments;
- every quoted URL (a lowercase scheme, then `://`) in the `.rs` and `.json`
  files of mln-rs's `crates`, `ffi`, `src`, `tools/render-test`,
  `tools/bench` and `tools/expression-test`: the whole URL, the part after the
  scheme, and its path with the query, fragment and leading `/` stripped, as
  mln-rs's file sources pass it.

`expected.txt` holds one line per input, tab-separated:

1. the decoded bytes (`percent_decode(..).collect()`) in lowercase hex, or `-`
   when empty;
2. `borrowed` or `owned`, the `Cow<[u8]>` that `From<PercentDecode>` makes;
3. `decode_utf8()`: `ok`, or `err <valid_up_to> <error_len>` (`none` when the
   input ends inside a sequence). The Odin code returns no `Utf8Error`, so the
   test compares only `ok` against `err`;
4. and 5. the fresh iterator's `size_hint()` lower and upper bounds.

The oracle also checks that `collect`, the `Cow` and `decode_utf8` agree, and
that `percent_decode_str` decodes a UTF-8 input as `percent_decode` does.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another percent-encoding
version.
