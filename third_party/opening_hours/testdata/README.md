# opening_hours goldens

What opening-hours 2.1.6 (with opening-hours-syntax 2.1.6, compact-calendar 2.1.6
and chrono 0.4.45, the versions mln-rs's `Cargo.lock` pins, built without default
features as mln-rs builds it) evaluates for a corpus of expressions over a grid of
instants. `golden_test.odin` runs the same inputs through this package and compares
the text.

The expressions are every distinct one of `../opening_hours_syntax/testdata/inputs.txt`
that parses (mln-rs's own expressions, the string literals of opening-hours-syntax's
and opening-hours' tests, opening-hours' `sample.txt`, hand-written cases over every
grammar rule, and their mutations that still parse). They are written with the
corpus escaping: `\\` is a backslash and `\xHH` a control byte.

| File | What it holds | Tests |
| --- | --- | --- |
| `instants.txt` | The grid, one `YYYY-MM-DD HH:MM` per line: each hour at :00, :29, :30 and :59 on 30 dates spanning month and year ends, leap days, years with an ISO week 53, the summer bounds of solar events (03-20, 09-22), Easter days, and the days next to `DATE_START` (1900-01-01) and `DATE_END` (10000-01-01). 96 instants per date, in date order. | `port__golden__state_and_is_open__part_*`, `port__golden__schedule_at` |
| `eval.txt` | Per expression: the expression, the runs of `state()` over the grid (`<count><kind><comment>`, kind `O`/`C`/`U`, comment `-` for none or an index into the line's comment table) and the comment table, tab-separated. `is_open()` is checked to be the `O` kind at every instant. | `port__golden__state_and_is_open__part_*` |
| `schedules.txt` | Per expression: the expression, then for each date of the grid the ranges of `schedule_at(date).into_iter()` (`HH:MM-HH:MM<kind><comment>`, comma-separated; dates space-separated) and the comment table. | `port__golden__schedule_at` |
| `cases.txt` | The cases of opening-hours' `src/tests/eval_state.rs` (its `state` cases, then its `is_open`/`is_closed`/`is_unknown` expressions at their instant): instant, expression, the kind and comment of `state()`, and `is_open()` as 0 or 1. | `port__golden__eval_state_cases` |

The default context has no holidays, so `PH` and `SH` selectors never match, as in
mln-rs.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
builds with debug assertions and overflow checks off, as mln-rs's release builds
do.

The files need making again when mln-rs moves to another opening-hours,
opening-hours-syntax, compact-calendar or chrono version, or when the syntax
corpus changes.
