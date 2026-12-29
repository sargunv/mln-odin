# httpdate goldens

What httpdate 1.0.3, the version mln-rs's `Cargo.lock` pins, returns from
`parse_http_date`, the function engine's `storage/chrono.rs` calls on the
`Expires`, `Last-Modified`, `Date` and `Retry-After` header values.
`golden_test.odin` (`port__date__dates_parse_as_httpdate`) parses every input
with this package and compares the results exactly.

- `inputs.txt`: one input per line. `\\` is a backslash and `\xHH` a byte
  (written for bytes below 0x20 and 0x7f); everything else, UTF-8 included,
  is as is.
- `expected.txt`: per line of `inputs.txt`, `ok<TAB><seconds since the epoch>`
  or `err<TAB><the error's Display>`.

The inputs, in order:

| Inputs | What they hold |
| --- | --- |
| httpdate's tests | The strings of `src/lib.rs`'s and `src/date.rs`'s tests. |
| mln-rs's dates | The dates in engine's `storage/chrono.rs`, `storage/http_header.rs`, `storage/http_transport.rs`, `storage/tests/online_file_source.rs` and tools/bench's `support/network.rs`, and `Retry-After` delay-seconds values. |
| Boundaries | The epoch, the second before it, 9999-12-31 23:59:59, the 2038 rollover, RFC 850's 2069/2070 edge, Feb 29 in leap and common years (1900/2100-style centuries, 2000/2400), day 0, 32, 99, the 31st of 30-day months, hour 24, minute 60, second 60, each in all three formats with its weekday and with each of the six wrong ones. |
| Month ends | The first and last day of every month, and the day after, in leap and common years from 1970 to 9999, in all three formats. |
| RFC 850 years | Every two-digit year (mapped to 1970..=2069), with its weekday and a wrong one. |
| Whitespace, case and shape | Each format with Rust's `trim` whitespace (\t \n \x0b \x0c \r space), other controls and non-ASCII spaces around it, inner whitespace changed, lower and upper case, non-ASCII digits, truncations and extensions; then hand-written variants of names, zones, separators, digits just outside `0`..`9`, lengths and fields. |
| Random | 1500 pseudo-random (xorshift64) seconds, half over 1970..=9999 and half over RFC 850's 1970..=2069, in all three formats. |
| Mutations | 4000 valid dates in a random format with one byte replaced, inserted, deleted or swapped. |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another httpdate version.
