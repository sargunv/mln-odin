package mln_engine

import "core:slice"

import mln_style "mln:style"

// Multiplies each color channel by alpha: `c = (c * a + 127) / 255` in
// integer arithmetic. Takes ownership of `src`, whose buffer the result
// keeps.
@(private, require_results)
premultiply :: proc(src: mln_style.Unassociated_Image) -> mln_style.Premultiplied_Image {
	size, data := mln_style.bitmap_image_into_parts(src)
	bytes_ := mln_style.alpha_mode_channels(mln_style.Premultiplied) * int(size.width) * int(size.height)
	for &px in slice.reinterpret([][4]u8, data[:min(len(data), bytes_)]) {
		a := u32(px[3])
		px[0] = u8((u32(px[0]) * a + 127) / 255)
		px[1] = u8((u32(px[1]) * a + 127) / 255)
		px[2] = u8((u32(px[2]) * a + 127) / 255)
	}
	return {size = size, data = data}
}

// Divides each color channel by alpha: for `a != 0`,
// `c = min((255 * c + (a / 2)) / a, 255)`.
//
// A channel greater than its alpha, such as the globe atmosphere's additive
// glow over a transparent pixel, has no straight-alpha equivalent; it
// saturates to 255, the nearest color that alpha can hold.
//
// Takes ownership of `src`, whose buffer the result keeps.
@(private, require_results)
unpremultiply :: proc(src: mln_style.Premultiplied_Image) -> mln_style.Unassociated_Image {
	size, data := mln_style.bitmap_image_into_parts(src)
	bytes_ := mln_style.alpha_mode_channels(mln_style.Unassociated) * int(size.width) * int(size.height)
	for &px in slice.reinterpret([][4]u8, data[:min(len(data), bytes_)]) {
		a := u32(px[3])
		if a != 0 {
			half := a / 2
			for &c in px[:3] {
				c = u8(min((255 * u32(c) + half) / a, 255))
			}
		}
	}
	return {size = size, data = data}
}
