# Data model golden

What the runner's data model makes of generated inputs: the JSON of `cli.rs`,
`manifest.rs` and `report.rs` (the run file and the results that `--jobs`
workers share), and the texts and errors of `manifest.rs`, `options.rs`,
`operations.rs`, `cli.rs`, `compare.rs`, `overlays.rs`, `report.rs` and
`watchdog.rs`. The `port__model__*` tests in `../report_test.odin` replay every
row of `model.jsonl`.

Written by a Rust program, which compiles those files (on macOS: its error texts
and libm).

A row is `[section, input, "ok" | "err", output]`:

- `arguments`, `test_case`, `test_result`: the JSON that `serde_json::from_slice`
  reads as the type, and the JSON that `to_vec` writes of it, or the error.
- `results_pretty`: the results of a run, and `to_vec_pretty`'s JSON of them.
- `manifest`: the text of a manifest `m.json`, and how many tests `load` finds or
  its error, without the directory of the files. Beside it are the files that the
  test writes.
- `options`: a style's `metadata.test`, and a line of what `parse_options` reads,
  or its error.
- `operations`: an operation, and 1 or `parse_operations`' error.
- `command_line`: the arguments, and the JSON of what `parse_arguments` reads,
  `help` or its error.
- `json_equal`, `json_diff`: a pair of JSON values, and the function's result.
- `overlays`: a style, and what `overlays::add` makes of it for both overlays.
- `lines`, `summary`, `report`: the results of a run, and `TestResult::line` of
  each, `Statistics::summary` and `report::report` of an output directory that
  doesn't exist.
- `duration`: the bits of an `f64`, and the nanoseconds that
  `Duration::try_from_secs_f64` rounds it to, or its error.
- `timed_out`: a limit in nanoseconds and what the test was doing, and
  `TestTimedOut::message`.
- `path_equal`: a pair of paths, and whether `Path`'s `==` holds.
