Golden data of the engine's image tests.

`alpha.webp` is a lossless 256x256 WebP with every (color, alpha) pair: the pixel at (c, a) is
the straight RGBA8 `[c, 255 - c, c / 2, a]`. image_webp_reader_test.odin decodes it, and the WebP
tiles of crates/core/engine/testdata and tools/render-test/testdata, and compares the FNV-1a 64
hash of the pixels with that of image-webp 0.2.4's.

`jpeg_tile.png`, `jpeg_gray.png`, `jpeg_cmyk.png`, `jpeg_ycbcr.png` and `jpeg_ycck.png` are the RGB
pixels that zune-jpeg 0.5.15 decodes tile.jpeg, gray.jpeg and ycck.jpeg of crates/core/engine to;
ycck.jpeg's Adobe transform is set to 0 for `cmyk` and to 2 for `ycck`, and `ycbcr` has one of 1
after its frame header, too, so that it is YCbCr whose fourth component is ignored.
image_jpeg_reader_test.odin bounds the largest difference of a channel from them.

`corpus.tsv` holds small files, whole and broken, that image_image_test.odin
decodes. A line has the file's name; `ok`, with the size and, except for a JPEG,
the FNV-1a 64 hash of the straight RGBA8 pixels, or `err`, with the message; and
the file in base64. Both are what mln-rs's decode_image_straight gives with png
0.18.1, zune-jpeg 0.5.15 and image-webp 0.2.4. The `n_*` files have tRNS and
cICP chunks that are ignored or misplaced. Left out are the files that the Odin code
knowingly decodes otherwise: corrupt ones for which another message comes first,
a corrupt JPEG or WebP bitstream that `core:image/jpeg` or ImageIO and the crate
judge differently, a WebP that lacks its last bytes (always an error in the Odin
code), and the pixels of a JPEG whose subsampled components have a scan each
(zune-jpeg garbles them).

The oracle, the Rust program that wrote these files, is not in this tree.
