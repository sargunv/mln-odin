`frames.txt` holds the frames that mln-rs's worker codec (crates/core/engine/src/worker/worker_codec) makes of fixed
jobs of the tile testdata/test/fixtures/map/issue12432/0-0-0.mvt and of their replies, a line each: the frame's name,
the length and the FNV-1a hash of its bytes, the FNV-1a hash of its payloads one after another, and their lengths. The
stage times in a reply's header are zeroed. worker_worker_codec_test.odin makes the same frames.

The oracle, the Rust program that wrote these files, is not in this tree.
