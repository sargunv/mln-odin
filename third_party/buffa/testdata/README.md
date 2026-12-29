# buffa goldens

What buffa 0.9.2, the version mln-rs's `Cargo.lock` pins, decodes with the
wire procs mln-rs reaches (fast-mvt's tile readers and engine's
`text/glyph_pbf.rs`), built with mln-rs's features: no default features, so
UTF-8 is checked by `core::str::from_utf8`, not `fast-utf8`.
`golden_test.odin` runs the same inputs through this package and compares
every result as text.

| File | What it holds | Test |
| --- | --- | --- |
| `cases.tsv` | Hand-written edge cases (`edge/`, every single byte `byte/`, truncated, boundary, ten- and eleven-byte varints `varint/`, tags `tag/`, length-delimited payloads and well- and ill-formed UTF-8 `str/`, fixed-width values `fixed/`, group bodies up to and past the recursion limit `group/`, glyph- and tile-shaped messages `message/`), then pseudo-random byte strings and protobuf-shaped messages, some cut short or with one byte changed (`random/`, xorshift64). Each row is the case's name, its bytes in hex, then one column per op of the `ops` row. | `port__golden__cases_decode_as_buffa` |
| `corpus.tsv` | Every `.pbf` and `.mvt` mln-rs tracks (glyph PBFs and vector tiles, read in place): its size, then the event count and FNV-1a 64 hash of its walk, and the bytes the walk left. | `port__golden__corpus_walks_as_buffa` |
| `scalars.tsv` | `WireType::from_u32` (`wire_type` rows), `check_wire_type` and the text of `wire_type_mismatch` for field numbers 1, 15, 16 and 2^29 − 1 and every pair of wire types (`check` rows), and the `Display` text of every `DecodeError` variant the Odin code has (`error` rows). | `port__golden__scalars_and_errors_as_buffa` |

## Ops

Each op of `cases.tsv` runs on a fresh cursor over the case's bytes and
writes its result, `|`, and the bytes the cursor has left (also after an
error: the slow varint path and `borrow_str` consume bytes before they fail).
A result that is an error is `!` and the error's label: the variant's name,
then its fields separated by spaces (`!WireTypeMismatch 1 2 0`).

| Op | Calls | Result |
| --- | --- | --- |
| `tag` | `Tag::decode` | `<field number>/<wire type>` |
| `check` | `Tag::decode`, then `check_wire_type` against each wire type 0–5 | the six results, `ok` or the error, joined by `,` |
| `varint`, `int32`, `int64`, `uint32`, `uint64`, `sint32`, `sint64`, `bool` | `decode_varint`, `decode_<type>` | the value in decimal, `true` or `false` |
| `float`, `double` | `decode_float`, `decode_double` | the value's bits in hex, 8 or 16 digits |
| `str`, `bytes` | `borrow_str`, `borrow_bytes` | `<offset of the borrowed bytes in the input>+<length>` |
| `count` | `count_varints` over the whole input | the count (the cursor is untouched) |
| `skip<w>`, `skip<w>@<d>` | `skip_field_depth(Tag::new(1, <wire type w>), depth d)`, `d` = `RECURSION_LIMIT` when absent | `ok` |
| `skip_field3` | `skip_field(Tag::new(1, StartGroup))` | `ok` |
| `walk` | the walk below, 4 levels deep | `<events>/<FNV-1a 64 in hex>` |

## The walk

A walk reads the message in the cursor field by field until the cursor is
empty, writing one line per event, and stops at the first error that leaves
the cursor where it cannot go on:

- `tag !<error text>` when `Tag::decode` fails (stop), else `tag <field>/<wire
  type> <check>`, `<check>` being `ok` or `!<error text>` of
  `check_wire_type(tag, LengthDelimited)`;
- Varint: `varint` and, each on a copy of the cursor, the results of
  `decode_int32`, `_int64`, `_uint32`, `_uint64`, `_sint32`, `_sint64` and
  `_bool` (` ` before each); then `decode_varint` moves the cursor, `varint
  !<error text>` when it fails (stop);
- Fixed64 / Fixed32: `double <bits>` / `float <bits>` (16 / 8 hex digits, or
  `!<error text>`) on a copy, then `skip_field_depth(tag, RECURSION_LIMIT)`,
  `skip !<error text>` when it fails (stop);
- LengthDelimited: `str <length or !<error text>> <bytes left on the copy>` of
  `borrow_str` on a copy, then `borrow_bytes` moves the cursor: `bytes
  !<error text>` (stop), else `bytes <length> <count_varints of the payload>`,
  and, while levels are left, `{`, the payload's walk one level down, `}`;
- StartGroup / EndGroup: `skip_field_depth(tag, levels left)`, `group ok` or
  `group !<error text>` (stop).

Errors in the walk are their `Display` text. The hash is FNV-1a 64 over each
line followed by `\n`.

## Oracle

The oracle, the Rust program that wrote these files, is built without debug
assertions or overflow checks, as mln-rs's release builds are.

The files need making again when mln-rs moves to another buffa version, or mln-rs's glyph PBFs and vector tiles change.
