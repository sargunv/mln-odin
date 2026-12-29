# Goldens of the comparison

What tools/bench's own `compare`, `report` and `environment` modules write of
comparisons that a Rust program, which is not in this tree, builds:

- `counts.json`, `rounds.json`: `serde_json::to_string` of a comparison without
  and with rounds; `counts.txt`, `rounds.txt`: `compare::text` of the same. In
  `rounds`, the changes of `requests` and `lost` are +infinity and -infinity,
  which JSON writes as null.
- `samples.json`: `serde_json::to_string` of a `Samples`.

`analysis.txt` is what tools/bench's own `min_rounds`, `match_baseline`,
`accumulate_layout_noise`, `compare_scenario` and `judge_times` make of runs
drawn from its `Random`, floats as their bits; a Rust program wrote it, and
`compare_analyze_test.odin` draws the same runs.
