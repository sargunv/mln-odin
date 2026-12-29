# opening_hours filter goldens

What opening-hours 2.1.6's date and time filters (`src/filter/date_filter.rs`,
`src/filter/time_filter.rs`) and date helpers (`src/utils/dates.rs`) answer, with
opening-hours-syntax 2.1.6, compact-calendar 2.1.6 and chrono 0.4.45 (the versions
mln-rs's `Cargo.lock` pins), built without default features as mln-rs builds it.
The tests in `../../utils_dates_test.odin` run the same inputs through this package
and compare the text exactly.

The selectors are those of every distinct expression of
`../../../opening_hours_syntax/testdata/inputs.txt` that parses, each distinct
selector once (expressions are written with the corpus escaping: `\\` is a
backslash and `\xHH` a control byte). Dates are written `<year>-<MM>-<DD>`, the
year in plain decimal; extended times `HH:MM`, up to `48:00`.

| File | What it holds |
| --- | --- |
| `filter_dates.txt` | The dates the date filters run on, one per line: month and year ends, leap days, years with an ISO week 53, the summer bounds, Easter days, the days next to `DATE_START` and `DATE_END`, and the days around the holidays. |
| `holidays.txt` | The holiday calendars of the date filters' context: `public` and `school` (its `holidays`), `unknown_public` and `unknown_school` (its `holidays_unknown`), each a name and its dates. |
| `date_filters.txt` | Per selector: the expression, the rule's index, the selector (`day` for the rule's day selector, `year.<i>`, `monthday.<i>`, `week.<i>` or `weekday.<i>` for the i-th of its lists) and, for each date of `filter_dates.txt`, `<filter><overrides_kind_to_unknown>:<next_change_hint>` (0 or 1, 0 or 1, a date or `-` for none), tab- and space-separated. |
| `time_dates.txt` | The dates the time filters run on, around the summer bounds of solar events (03-20 and 09-22). |
| `time_filters.txt` | Per time selector: the expression, the rule's index, `is_immutable_full_day` (0 or 1) and, for each date of `time_dates.txt`, `<as_naive>|<time_selector_intervals_at>|<time_selector_intervals_at_next_day>`, each a comma-separated list of `HH:MM-HH:MM` ranges or `_` for none. The context is the default one. |
| `easter.txt` | `easter(year)` for each year from 1583 to 2600 and the edges of i32 and chrono's year range: the year and the date, `-` for none (`!` would be a Rust panic, which the Odin code answers with none). |
| `days_in_month.txt` | `count_days_in_month(date)` on the 1st, 15th, 28th and last day of every month of a few years, and at the ends of chrono's range. |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
runs a copy of opening-hours 2.1.6 whose `filter` and `utils` modules
are made public, and builds with debug assertions and overflow
checks off, as mln-rs's release builds do.

The files need making again when mln-rs moves to another opening-hours,
opening-hours-syntax, compact-calendar or chrono version, or when the syntax
corpus changes.
