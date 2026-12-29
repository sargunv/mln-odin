Golden data of the decoder's tests.

`corpus.tsv` holds small WebP files. A line has the file's name; its size and
the FNV-1a 64 hash of its straight RGBA8 pixels, or the text of its error; and
the file in base64. Both are what image-webp 0.2.4 gives.

The pictures are synthetic, noise, gradients, waves, shapes and palettes of 2 to
200 colors, and libwebp 1.6.0 encoded them with `cwebp`, `img2webp`, `webpmux`
and, for more than one partition, its API:

- `*.lossy.webp`: VP8 of several qualities, methods, filters and segment
  counts, with alpha (`_a`) of each compression and filter, or without (`_o`).
- `*.ll.webp` and `*.nll.webp`: VP8L of several efforts, and near lossless.
- `anim_*`: animations, whose first frame is decoded, some of them smaller than
  the canvas, blended (`+b`) or not (`-b`).
- `partitions_*`: VP8 with 2 and 8 partitions of coefficients.
- `small_*`: one of each kind for the test that damages files.
- `damaged_*`: files of the last two groups that are cut off, or have a few bits
  or bytes changed, and what is left of them or the error. Left out are those
  with two errors, of which this package and the crate find another one first.
