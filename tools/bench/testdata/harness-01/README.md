# Goldens of the harness

What tools/bench's own `stats`, `report`, `scenario` and `environment` modules give for inputs that a Rust program,
which is not in this tree, draws or spells out:

- `stats.txt`: the sizes of two drawn samples, `median` and `range` of the
  first, `mann_whitney` of both, and `holm` of drawn p-values.
- `format.txt`: `format_value` of a number as a count, bytes and milliseconds.
- `benches.txt`: the metrics that drawn benches finish with.
- `table.txt`: `table`'s text of a few rows.
- `runs.txt`: for each run's JSON (`json`), serde_json's error, or the run
  written again and what its environment says of itself and against the first
  run's; then `runs_text` of the runs that were read, and of none.

Numbers in hexadecimal are the bits of an `f64`.
