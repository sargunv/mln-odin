# The demo app's goldens

What the app of mln-rs's `examples/common/src/app` does and shows, for the tests
of `app_test.odin` and `app_schema_test.odin`. Written by a Rust program, built
with optimizations on macOS on Apple silicon: coordinates come from its libm.

`sessions/<name>.jsonl` is a session with an app and a map of 512 by 512 pixels
that nothing is fetched for. There is one of each demo, `app` of changing styles
and demos, and `panels` of the toolbar's panels. A line is a step:

- `step`: what is done, such as `{"op": "edit", ...}` for a control. Nothing
  comes from the network: a step that answers a fetch has the text.
- `did`: what the app then asked its host for, what it did to its video players
  and what it logged, in order.
- `shown`: what can be seen that wasn't so after the step before, by name; null
  when it is gone. The names are those of the app's state (its controls, the
  popup, the camera) and of the map's: its layers and sources, their data, its
  images, and hashes of the frames that a demo gives them.

`json.jsonl` has a type, a text and what the type makes of the text: the JSON it
is written as again, or the error.

Some of a session is this tree's answer, compared by hand with mln-rs's code since
the Rust program is gone: what `highway-shields` loads since mln-rs 56767f181, and
the style, the layer's icons and the missing images of `forecast` since 14d080f50.
