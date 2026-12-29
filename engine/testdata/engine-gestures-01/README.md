# engine-gestures-01: goldens of `gestures/recognizer.rs`

`scripts.txt`: scripts of gestures and what Rust's `GestureRecognizer` answers. `script <name>` starts a new recognizer
with the default options at time 0. Every other line is an operation and its arguments, separated by spaces, with
booleans as 0 and 1 and enums by their index: `at` moves the clock, `headroom` sets how far the camera may zoom, `axes`,
`drag`, `pinch`, `tap_drag`, `double_tap`, `two_finger_tap`, `box_zoom`, `deltas` and `metrics` set those options, and
the rest are inputs, ticks and `step_to` (`run_line` in `gestures_recognizer_test.odin` reads them). An anchor is
the last argument, `-` for none.

After an operation come its answers: a `>` line for each call to the camera, with the parts it sets, then a `=` line:
whether the input was used (for a tick, whether it returned `next_tick`), whether a pointer gesture is active, the next
tick, the drawn box and the events; or what `set_options` said. Numbers are the shortest
that read back the same, `huge` from 1e15 on.

The scripts are one for each rule that random scripts seldom reach, then the fewest found among 3000 random ones that
together fail for each wrong body tried of the recognizer, its options and its velocities. The oracle, the Rust program
that wrote these files, is optimized as mln-rs ships.
