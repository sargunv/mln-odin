package mln_third_party_blazediff

// Anti-aliasing detection based on "Anti-aliased Pixel and Intensity Slope
// Detector" by V. Vysniauskas (2009). Examines the 3x3 neighborhood to find
// gradient patterns.

// Whether the pixel has more than 2 identical neighbors (not an
// anti-aliased edge). Boundary pixels get +1 implicit match.
@(private = "file")
has_many_siblings :: proc "contextless" (image_u32: []u32, x, y, width, height: u32) -> bool {
	pos := int(y) * int(width) + int(x)
	val := image_u32[pos]
	count := 1 if x == 0 || x == width - 1 || y == 0 || y == height - 1 else 0

	x0 := x - 1 if x > 0 else 0
	y0 := y - 1 if y > 0 else 0
	x1 := min(x + 1, width - 1)
	y1 := min(y + 1, height - 1)

	for ny in y0 ..= y1 {
		for nx in x0 ..= x1 {
			if nx == x && ny == y {
				continue
			}
			idx := int(ny) * int(width) + int(nx)
			if image_u32[idx] == val {
				count += 1
				if count > 2 {
					return true
				}
			}
		}
	}

	return count > 2
}

// Whether the pixel at `x`, `y` of `image1` looks like anti-aliasing, judged
// by its neighborhood in both images.
is_antialiased :: proc(image1, image2: ^Image, x, y: u32) -> bool {
	a32 := words(image1.data[:])
	defer words_destroy(a32, image1.data[:])
	b32 := words(image2.data[:])
	defer words_destroy(b32, image2.data[:])
	return is_antialiased_px({a32, image1.width, image1.height}, {b32, image2.width, image2.height}, x, y)
}

@(private)
is_antialiased_px :: proc "contextless" (image1, image2: Px, x, y: u32) -> bool {
	a32 := image1.data
	b32 := image2.data

	width := image1.width
	height := image1.height

	// Neighborhood bounds
	x0 := x - 1 if x > 0 else 0
	y0 := y - 1 if y > 0 else 0
	x1 := min(x + 1, width - 1)
	y1 := min(y + 1, height - 1)

	pos := int(y) * int(width) + int(x)
	center_pixel := a32[pos]

	// Start with 1 if on boundary
	zeroes := 1 if x == x0 || x == x1 || y == y0 || y == y1 else 0

	min_delta := 0.0
	max_delta := 0.0
	min_x, min_y, max_x, max_y: u32

	// Examine 8 adjacent pixels, row by row.
	for ny in y0 ..= y1 {
		for nx in x0 ..= x1 {
			if nx == x && ny == y {
				continue
			}

			idx := int(ny) * int(width) + int(nx)
			adj_pixel := a32[idx]

			// Identical pixels have a zero delta by definition. Everything
			// else goes through the canonical kernel, which blends
			// semi-transparent pixels against the checkerboard using the
			// **centre** pixel's offset.
			delta := 0.0 if adj_pixel == center_pixel else brightness_delta(center_pixel, adj_pixel, pos)

			// Branch on the delta, not on pixel equality: two different
			// pixels can still yield a zero brightness delta.
			if delta == 0.0 {
				zeroes += 1
				// More than 2 equal siblings: definitely not anti-aliasing.
				if zeroes > 2 {
					return false
				}
			} else if delta < min_delta {
				min_delta = delta
				min_x = nx
				min_y = ny
			} else if delta > max_delta {
				max_delta = delta
				max_x = nx
				max_y = ny
			}
		}
	}

	// No contrast gradient means not antialiased
	if min_delta == 0.0 || max_delta == 0.0 {
		return false
	}

	// If either the darkest or the brightest sibling has 3+ equal siblings
	// in both images (definitely not anti-aliased), this pixel is
	// anti-aliased.
	if has_many_siblings(a32, min_x, min_y, width, height) && has_many_siblings(b32, min_x, min_y, width, height) {
		return true
	}
	return has_many_siblings(a32, max_x, max_y, width, height) && has_many_siblings(b32, max_x, max_y, width, height)
}
