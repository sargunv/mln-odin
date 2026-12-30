# example-common-lab-01: goldens of `lab/`

`json.jsonl`: what serde makes of JSON texts, read and written again as one of the types of `lab/schema.rs`, a case per
line: the `type`, the `input`, and the `output` or the `error`'s text. `app_schema_test.odin` reads them.

`lab.jsonl`: what a `Lab` with no active showcase and its map show after each of a list of steps, one per line: the
`step` (`run_step` in `app_test.odin`, and `Session::step` of the oracle, name them; `settings` and `jump` are the
host's own changes of the map), what a query's features become (`inspected`), the step's `effects`, the Lab's `snapshot`
without its showcases, its `revision`, whether it `can_hover`, the style's `layers` and `sources`, the map's `tile`
tolerance and shift, and its `camera`: its position, limits, detents and elasticity. A member that didn't change since
the step before is left out.

The oracle, the Rust program that wrote these files, holds the cases and the steps.
