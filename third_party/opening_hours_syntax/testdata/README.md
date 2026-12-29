# opening_hours_syntax goldens

What opening-hours-syntax 2.1.6, pest 2.9.7 and chrono 0.4.45, the versions
mln-rs's `Cargo.lock` pins, produce for a corpus of opening-hours expressions
and for the date and time operations the package ports. `golden_test.odin`
runs the same inputs through this package and compares the text.

| File | What it holds | Tests |
| --- | --- | --- |
| `inputs.txt` | One expression per line: mln-rs's own expressions, the string literals of opening-hours-syntax's and opening-hours' tests and opening-hours' `sample.txt`, hand-written cases over every grammar rule, and seeded one-character mutations of them. `\\` is a backslash and `\xHH` a control byte. | all but `port__golden__ops` |
| `pairs.txt` | A `rules` header with pest's rule names in `Rule` order, then per input the grammar's result: `ok` and its pairs in pre-order (`depth,rule,start,end`), or `err`, the error position, the positive and negative rules, and the `{:?}` of pest's error text. | `port__parser__golden_rule_names`, `port__parser__golden_build`, `port__pest_error__golden_syntax_errors` |
| `expected.txt` | Per input `opening_hours_syntax::parse`'s result: `ok`, `is_constant` and the expression's `{:?}`, or `err`, `is_implementation_error`, and the `{:?}` of the error's `{:?}` and of its text. | `port__parser__golden_build`, `port__pest_error__golden_syntax_errors`, `port__parser__golden_parse` |
| `ops.txt` | `op`, arguments and result of chrono's `NaiveDate`, `NaiveDateTime`, `DateTime::from_timestamp`, `Weekday` and `TimeDelta` operations from the edges of chrono's range to ordinary dates, and of `ExtendedTime`, `Month`, `YearRange`, `WeekRange`, `DateOffset::apply` and `VariableTime`'s orders. | `port__golden__ops` |

`port__parser__golden_build` rebuilds the recognizer's token queue from
`pairs.txt`, so the tree builder is checked independently of the recognizer;
`port__parser__golden_parse` checks both end to end.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
builds with debug assertions and overflow checks off, as mln-rs's release builds
do.

The files need making again when mln-rs moves to another opening-hours-syntax,
pest or chrono version, or when its own opening-hours expressions change.
