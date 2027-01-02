# Golden data of the plugin ABI's JSON descriptors and wire messages

Written by a Rust program from Rust's `mln_plugin_abi`, serde 1.0.230 and
serde_json 1.0.157.

- `json.jsonl`: `[descriptor, input, "ok" | "err", text, extra]`: what
  `decode_json` makes of valid, edited and truncated descriptors. `text` is
  the value encoded again, or the error's text. `extra` is, for a layer, each
  property's `default_transitions` and `effective_transitions` as two digits,
  and for a projection the JSON of its `full_bounds`.
- `borrowed.tsv`: `codec, request, payload, result`, bytes in hexadecimal:
  what the borrowed decoders make of valid and damaged requests. `result` is
  the decoded fields encoded again (`=` when they are the request's bytes,
  then a push's blocks), or the error's text.
- `messages.tsv`: `type, bytes`: a message of every type that owns memory.
- `feature_id_hashes.tsv`: `bytes, hash`: `DefaultHasher` over a
  `WireFeatureId`.

A Rust program writes the others to its standard output, from pseudo-random
inputs.

- `values.tsv` (every `Wire` type) and `pods.tsv` (every codec of `pod.rs`):
  `type, input, text, encoded`: what the decoder makes of valid and damaged
  inputs. `text` is Rust's `{:?}` of the value, without the names of structs,
  `Some` and variants with a payload and without parentheses, or the error's
  text; `encoded` the value's bytes written again (`=` when they are the
  input) or `!`. The blend, which bytes 38 to 41 of an `EvaluationResultPod`
  hold with the two flags after it, and the sample count of a Direct3D 12
  pass were put into these rows by hand. The inputs of `WireShadowFrame`,
  `FrameMetaReply` and `TileInfoReply` were edited for the fields that came
  and went with mln-rs 426cf4e81 to 8ed253ce8, and decoded by Rust again.
- `json_ignored.tsv`: `descriptor, input, result`, the last two in
  hexadecimal: what `decode_json` makes of documents with a member the
  descriptor does not have: the value encoded again, or `!` and the error's
  text.
