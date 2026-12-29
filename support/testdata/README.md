# support test data

These golden files hold what Rust 1.99.1, the toolchain `rust-toolchain.toml`
pins, prints and computes. The `port__` tests in `numeric_test.odin`,
`rust_fmt_test.odin`, `sort_unstable_test.odin`, `sort_stable_test.odin` and
`rust_std_test.odin` regenerate the same inputs from the same seeds, hash the Odin
code's results the same way, and compare.

Two Rust programs that are not in this tree made the files. One made
`rust_fmt_floats.golden`, `rust_fmt_strings.golden`, `sort_unstable.golden` and
`numeric_libm.golden`, and the values that `str_test.odin` and
`duration_test.odin` hold inline; the other made `sort_stable.golden` and
`rust_std.golden`. Neither has a dependency.

## Shared scheme

- Random inputs come from splitmix64. Each section below gives its seed.
- Each hash is FNV-1a 64 over the little-endian bytes of the values, or over the
  text, with a `\n` after each line.
- Bad lines fail the test. Lines starting with `#` are comments.

## rust_fmt_floats.golden

These lines hold the `{}` (Display) and `{:?}` (Debug) text of 257,658 values.

- 91 `sample` lines give the exact text for chosen values. These include
  `-0`, NaN, both infinities, the smallest subnormal, `MAX`, `EPSILON` and the
  Debug exponent thresholds.
- `pow10` lines give the bits of Rust's `"1e{k}".parse()` for every k from
  f64's -323 to 308 and f32's -45 to 38. The Odin code does not have to parse
  decimal text the way Rust does to rebuild these inputs.
- `block` lines hash the Display and the Debug lines of 4096 values in a row
  from each category, in order.

The f64 categories:

- `pow2`: 2^e for e in -1074..=1023, with its neighbours one bit below and
  above, and the negations of all three.
- `pow10`: each parsed 10^k, its neighbours one bit below and above, and their
  negations.
- `random_bits`: 100,000 uniformly random bit patterns (seed `0x5EED_0001`).
  These include NaNs with payloads, subnormals and infinities.
- `decimal`: 50,000 short decimals m/10^k or m*10^k (seed `0x5EED_0002`).
  Their shortest round-trip digits are short, so they reach Grisu's tie and
  fallback cases.
- `threshold`: 500 values on each side of 1e-4, 1e16, 1e21, 1e-5 and 1e15.
  These are where Debug switches to exponent form.
- `integers`: 2^53 ± 500, then 5,000 random `u64` and 5,000 random shifted
  `i64` values, converted (seed `0x5EED_0003`).

The f32 categories are analogous:

| Category      | f32 inputs                                     |
| ------------- | ---------------------------------------------- |
| `pow2`        | e in -149..=127                                |
| `pow10`       | k in -45..=38                                  |
| `random_bits` | 50,000 values (seed `0x5EED_0011`)             |
| `decimal`     | 20,000 values (seed `0x5EED_0012`)             |
| `threshold`   | 1e-4, 1e16 and 1e-5                            |
| `integers`    | 2^24 ± 500, then 3,000 + 3,000 (`0x5EED_0013`) |

## rust_fmt_strings.golden

- `escape` lines cover every Unicode scalar value. Each one is a range whose
  chars `{:?}` prints as `\u{hex}` (`u`), or one char with a backslash escape
  (`b`). Every char outside these lines prints as itself. The same lines
  check `{:?}` of every `char`, which escapes the same chars but for the
  quotes: `'` prints as `\'` and `"` as itself (`impl Debug for char`).
- `mixed` hashes the Debug text of 5,000 random strings of 0 to 40 chars (seed
  `0x5EED_0021`). Each char is drawn from one of these groups:
  - printable ASCII, 40% of draws;
  - `" \ \n \r \t \0`, U+0001, U+001F, DEL, `'` and `~`, 15%;
  - two-byte UTF-8, 15%;
  - three-byte UTF-8 without surrogates, 15%;
  - astral chars, 15%.
- 24 `sample` lines give exact Debug text for chosen strings: combining marks,
  zero-width and format chars, private use, unassigned, line separators,
  emoji and others.

`unicode_tables_generated.odin` holds the tables these escapes need, which
`tools/unicode_tables` writes from the Unicode Character Database.

Tables of the same file back `str.odin`'s `rust_char_is_*` predicates.

## sort_unstable.golden

A `sort` line hashes `sort_unstable_by_key` on one element type (profile) and
one key distribution (dist), at every size of this list, in order:

0 through 40, then 48, 55, 64, 65, 70, 96, 100, 127, 128, 129, 200, 255, 256,
257, 500, 1000, 1024, 2000, 4096, 10000 and 20000.

Each element holds its key and its input index (idx). The hash covers the idx
pair of every key call, in call order, followed by the final idx order, folded
to 32 bits as `h ^ (h >> 32)`. It therefore pins the order of equal keys and the
sequence of comparisons, not only the sorted result. The program that wrote the
file checks that `sort_unstable_by` with `Ord::cmp` makes the same calls.

The profiles choose ipnsort's strategies by the Rust element type:

| Profile | Element type                                  | Rust traits          |
| ------- | --------------------------------------------- | -------------------- |
| `c8`    | `{u32 key, u32 idx}`                          | `Copy`               |
| `n8`    | `{u32 key, u32 idx}`                          | `Clone` only         |
| `f8`    | `{Cell<u32> key, u32 idx}`                    | not `Freeze`         |
| `c16`   | `{u64, u64}`                                  | `Copy`, 16 bytes     |
| `c24`   | `{u64, u64}` plus 1 `u64` of padding         | `Copy`, 24 bytes     |
| `c88`   | `{u64, u64}` plus 9 `u64`s of padding         | `Copy`, 88 bytes     |
| `c128`  | `{u64, u64}` plus 14 `u64`s of padding        | `Copy`, 128 bytes    |

The distributions are `wide`, `few`, `sqrt`, `equal`, `ascending`,
`descending`, `strict_desc`, `organ`, `saw`, `noisy` and `adversary`.
`adversary` is McIlroy's killer comparator, run through `sort_unstable_by`, and
it drives ipnsort into heapsort. Keys come from seed
`0x5EED_1000 ^ (dist_index << 32) ^ n`.

A `select` line hashes `select_nth_unstable_by_key` on `c8` and `c128`. It
selects at 0, n/3, n/2 and n-1 in turn, each from fresh input, into one hash
per size.

## numeric_libm.golden

These lines show which Odin call computes each Rust float method bit for bit.
They were made on macOS (Apple's libm).

- An `fn` line hashes one method over 22 special inputs and 20,000 generated
  inputs, in f64 or f32. The generated inputs are seeded with FNV-1a 64 of
  `"<ty>:<name>"`, in each method's natural domain. NaN results are hashed as
  the canonical quiet NaN, since NaN payloads are not part of the contract.
- An `int` line hashes integer helpers:
  - `as` casts from f64 and f32 to every integer type;
  - `TryFrom` between 17 integer type pairs;
  - `saturating_mul` on 8 types;
  - `rem_euclid` and `div_euclid` on i32 and i64;
  - `total_cmp` on f64 and f32.

## sort_stable.golden

A `stable` line hashes Rust's stable `sort_by_key` (driftsort) on one profile
and one distribution, at every size of this list, in order:

0 through 40, then 48, 55, 63, 64, 65, 70, 96, 100, 127, 128, 129, 200, 255,
256, 257, 500, 1000, 1024, 2000, 4096, 4097, 10000 and 20000.

The hash is `sort_unstable.golden`'s, followed by a `u32` that is 1 when the
sort panicked, before the fold. The program that wrote the file checks that
`sort_by` with `Ord::cmp` makes the same calls. Keys come from seed `0x5EED_3000
^ (dist_index << 32) ^ n`.

The distributions are `sort_unstable.golden`'s plus `random`: `sort_by` with a
comparator that answers `Less` when the next draw of a generator seeded
`0x5EED_3100 ^ n` is even, else `Greater`. Rust panics on it where its merges
notice, and the Odin code returns `false` there. `adversary` also runs through
`sort_by`.

The profiles choose driftsort's strategies by the Rust element type:

| Profile | Element type                           | Rust traits            |
| ------- | -------------------------------------- | ---------------------- |
| `c8`    | `{u32 key, u32 idx}`                   | `Copy`                 |
| `f8`    | `{Cell<u32> key, u32 idx}`             | not `Freeze`           |
| `c16`   | `{u64, u64}`                           | `Copy`, 16 bytes       |
| `c24`   | `{u64, u64}` plus 1 `u64` of padding   | `Copy`, 24 bytes       |
| `n24`   | `{u32 key, u32 idx, Range<usize>}`     | `Clone` only, 24 bytes |
| `c128`  | `{u64, u64}` plus 14 `u64`s of padding | `Copy`, 128 bytes      |

`n24` is read-fonts' Subrs index entry, `(u32, Range<usize>)`.

A `stable_big` line hashes one `c128` sort of 130,000 elements, more than
Rust's 8 MB full scratch allocation holds.

An `unstable` line hashes `sort_unstable_by_key` on `n24`, as
`sort_unstable.golden`'s `sort` lines do, without the `random` distribution:
there Rust panics and the Odin code's `sort_unstable` sorts on.

## rust_std.golden

These lines were made on macOS.

- `bsearch` hashes `binary_search_by` over Rust's probes and results. For each
  size, keys are `2 * below(max(n / 3, 1))` from seed
  `0x5EED_4000 ^ (sorted << 32) ^ n`, sorted or not. Every query from 0 to
  `2 * max(n / 3, 1) + 1` adds the idx of each element probed, then 1 and the
  index when found, else 0 and the insertion index.
- `class` lines give the ranges of chars `char::is_alphabetic`,
  `is_numeric`, `is_alphanumeric`, `is_whitespace` and `is_control` accept.
  A range runs across the surrogates when both sides are in it. The Odin code has
  no `is_numeric` or `is_control`, so no test reads those lines.
- `char_escape_debug` hashes `char::escape_debug` of every char of one block
  of 4096 code points, a line each.
- `str_escape_debug_mixed` hashes `str::escape_debug` of 5,000 random strings
  of 0 to 40 chars (seed `0x5EED_0031`), drawn as `rust_fmt_strings.golden`'s
  are but for the weights: printable ASCII 35%, the escapes 15%, combining
  marks U+0300 to U+036F 10%, two-byte 12%, three-byte 14%, astral 14%.
  `str_escape_debug_sample` lines give the exact text for chosen strings. The Odin
  code has no `str::escape_debug`, so no test reads either.
- `path` lines give `Path::join`'s result, and `path_parts` lines the file name,
  stem, extension and `with_extension` of every text of up to five of `/`, `.` and
  `a`, and of 12 names; `-` is `None`. `path_parent` lines give the parents of the
  same paths, and the `path_equal` line hashes whether each two of them are equal.
- `as_secs_f32` lines give the bits of `Duration::as_secs_f32`, and the
  `as_secs_f32_random` line hashes those of 200,000 random durations (seed
  `0x5EED_6000`), each shifted right by 1 to 63 bits.
- `os_error` lines give `io::Error::from_raw_os_error(code)`'s `Display`.
  `io_message` lines give the text of the errors std makes for `read_exact`,
  `write_all`, a negative seek and a path with a NUL byte.
- `sin_cos` lines hash `f64::sin_cos` and `f32::sin_cos` over 24 special
  inputs and 50,000 generated ones (seeds `0x5EED_5000` and `0x5EED_5001`):
  one in eight raw bits, the rest with an exponent from -30 to 60 and random
  mantissa and sign. NaN results hash as the canonical quiet NaN.
