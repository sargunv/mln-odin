#+build !darwin
#+private
package mln_engine

import image_webp "mln:third_party/image_webp"

// The systems have no decoder that all their versions share.
platform_decode_webp :: image_webp.decode_bitstream
