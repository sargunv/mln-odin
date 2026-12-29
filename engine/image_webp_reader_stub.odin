#+build !darwin
package mln_engine

import mln_style "mln:style"

// Fails: this platform has no decoder.
@(private)
platform_decode_webp :: proc(data: []u8, size: mln_style.Size, rgba: []u8) -> (err: Maybe(string)) {
	return "Unsupported feature: WebP on this platform"
}
