package mln_third_party_image_webp

// The conversion of a lossy frame to RGB. Its chroma planes have half the size
// of the luma plane; a pixel's chroma is interpolated between the four nearest
// samples, 9 parts of the nearest, 3 of each of the next two and 1 of the last.

// A decoded frame of whole macroblocks, of which the picture is the top left.
@(private)
Vp8_Frame :: struct {
	width:       int,
	height:      int,
	luma_stride: int, // Twice the stride of the chroma planes.
	planes:      []u8, // The memory of the three below. Owned.
	luma:        []u8,
	blue, red:   []u8, // The chroma planes, U and V.
}

@(private)
vp8_frame_destroy :: proc(self: ^Vp8_Frame, allocator := context.allocator) {
	delete(self.planes, allocator)
	self^ = {}
}

// Fills `pixels`, one for each of the picture, with opaque colors.
@(private)
vp8_frame_fill_pixels :: proc(self: Vp8_Frame, pixels: []Pixel) {
	stride := self.luma_stride / 2
	chroma_width := (self.width + 1) / 2
	for y in 0 ..< self.height {
		// The nearest row of chroma, and the next one on the other side of the
		// pixels' row. The first and the last row have only one.
		near := y / 2
		far := near - 1 if y % 2 == 0 else near + 1
		if y == 0 || y % 2 == 1 && y == self.height - 1 {
			far = near
		}
		fill_row(
			pixels[y * self.width:][:self.width],
			self.luma[y * self.luma_stride:][:self.width],
			self.blue[near * stride:][:chroma_width],
			self.blue[far * stride:][:chroma_width],
			self.red[near * stride:][:chroma_width],
			self.red[far * stride:][:chroma_width],
		)
	}
}

@(private = "file")
fill_row :: proc(row: []Pixel, luma, blue_near, blue_far, red_near, red_far: []u8) {
	last := len(blue_near) - 1
	// The first pixel has no sample to its left, and the last of an even width
	// none to its right.
	row[0] = color(
		luma[0],
		interpolate(blue_near[0], blue_near[0], blue_far[0], blue_far[0]),
		interpolate(red_near[0], red_near[0], red_far[0], red_far[0]),
	)
	if len(row) % 2 == 0 {
		row[len(row) - 1] = color(
			luma[len(row) - 1],
			interpolate(blue_near[last], blue_near[last], blue_far[last], blue_far[last]),
			interpolate(red_near[last], red_near[last], red_far[last], red_far[last]),
		)
	}
	// The others lie in pairs between two samples.
	for i in 0 ..< last {
		b0, b1, bf0, bf1 := blue_near[i], blue_near[i + 1], blue_far[i], blue_far[i + 1]
		r0, r1, rf0, rf1 := red_near[i], red_near[i + 1], red_far[i], red_far[i + 1]
		pair, pair_luma := row[i * 2 + 1:][:2], luma[i * 2 + 1:][:2]
		pair[0] = color(pair_luma[0], interpolate(b0, b1, bf0, bf1), interpolate(r0, r1, rf0, rf1))
		pair[1] = color(pair_luma[1], interpolate(b1, b0, bf1, bf0), interpolate(r1, r0, rf1, rf0))
	}
}

@(private)
interpolate :: #force_inline proc(nearest, near_1, near_2, far: u8) -> u8 {
	return u8((9 * u16(nearest) + 3 * u16(near_1) + 3 * u16(near_2) + u16(far) + 8) / 16)
}

@(private)
color :: #force_inline proc(luma, blue, red: u8) -> Pixel {
	// Fixed-point numbers with 6 bits after the point.
	scale :: #force_inline proc(value: u8, factor: i32) -> i32 {
		return (i32(value) * factor) >> 8
	}
	clip :: #force_inline proc(value: i32) -> u8 {
		return u8(clamp(value >> 6, 0, 255))
	}
	l := scale(luma, 19077)
	return {
		clip(l + scale(red, 26149) - 14234),
		clip(l - scale(blue, 6419) - scale(red, 13320) + 8708),
		clip(l + scale(blue, 33050) - 17685),
		255,
	}
}
