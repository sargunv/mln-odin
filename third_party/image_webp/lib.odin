/*
Package image_webp decodes WebP images: lossy (VP8), lossless (VP8L), either
with alpha, and the first frame of an animation. It is the decoder of the
image-webp crate 0.2.5 (MIT OR Apache-2.0) and gives the same pixels.

`decoder_make` reads a file's header, and `decoder_read_image` decodes its
image into straight RGBA8 pixels. The image's bitstream goes through
`decode_bitstream`, this package's own decoder, or through one that the caller
gives, such as the system's.

The files:

  decoder.odin                  the chunks of a file
  bitstream.odin                one image: its VP8 or VP8L data and its alpha
  lossless*.odin, huffman.odin  VP8L
  vp8*.odin, transform.odin,
  loop_filter.odin, yuv.odin    VP8
*/
package mln_third_party_image_webp

// What is wrong with a file: a text for people, constant or in temp memory.
Decoding_Error :: Maybe(string)

@(private)
UNEXPECTED_EOF :: "IO Error: failed to fill whole buffer"
@(private)
INCONSISTENT_SIZES :: "Inconsistent image sizes"
@(private)
CHUNK_MISSING :: "An expected chunk was missing"
@(private)
CORRUPT_BITSTREAM :: "Corrupt bitstream"
@(private)
IMAGE_TOO_LARGE :: "Image too large"
@(private)
INVALID_CHUNK_SIZE :: "Invalid chunk size"

// A pixel's red, green, blue and alpha.
@(private)
Pixel :: [4]u8
