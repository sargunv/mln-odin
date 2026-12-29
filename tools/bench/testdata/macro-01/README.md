# Goldens of the macro scenarios

`update.txt` is what `macro/update` draws from `Random`, one line each: the 20
layers of `overlay_layer` from the seed 2, as JSON, then three images of
`marker` from the seed 5, each its name and its 24 rows of pixels in
hexadecimal. A Rust program wrote it with tools/bench's own procs.
