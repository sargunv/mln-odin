package mln_third_party_image_webp

// The transforms of a lossless image, undone after its pixels are read.

@(private)
Transform_Kind :: enum u8 {
	Predictor      = 0, // Pixels are the differences from a prediction.
	Color          = 1, // Red and blue lack what green predicts of them.
	Subtract_Green = 2, // Red and blue lack green.
	Color_Indexing = 3, // Pixels are indices into a table of colors.
}

@(private)
Transform :: struct {
	kind:       Transform_Kind,
	// The size of the blocks that `data` has a pixel for is `1 << block_bits`.
	// For color indexing, the bits of the number of indices in one pixel.
	block_bits: uint,
	data:       []Pixel, // The blocks' parameters, or the table of colors. Owned.
}

// The number of blocks of `1 << bits` pixels that `size` pixels take.
@(private)
subsample_size :: proc(size: int, bits_: uint) -> int {
	return (size + 1 << bits_ - 1) >> bits_
}

@(private)
color_indexing_block_bits :: proc(color_count: int) -> uint {
	switch {
	case color_count <= 2:
		return 3
	case color_count <= 4:
		return 2
	case color_count <= 16:
		return 1
	}
	return 0
}

// Undoes the transform. The image, `width` pixels wide, is at the start of
// `pixels`, where a color-indexed one becomes as wide as the picture, whose
// pixels fill `pixels`.
@(private)
transform_apply :: proc(self: Transform, pixels: []Pixel, width, height: int) {
	image := pixels[:width * height]
	switch self.kind {
	case .Predictor:
		apply_predictor(image, width, height, self.block_bits, self.data)
	case .Color:
		apply_color(image, width, self.block_bits, self.data)
	case .Subtract_Green:
		for &pixel in image {
			pixel += {pixel.g, 0, pixel.g, 0}
		}
	case .Color_Indexing:
		apply_color_indexing(pixels, len(pixels) / height, height, self.block_bits, self.data)
	}
}

@(private = "file")
apply_predictor :: proc(pixels: []Pixel, width, height: int, block_bits: uint, blocks: []Pixel) {
	// The first row and column have predictors of their own.
	pixels[0].a += 255
	for x in 1 ..< width {
		pixels[x] += pixels[x - 1]
	}

	blocks_wide := subsample_size(width, block_bits)
	for y in 1 ..< height {
		// `above[x + 1]` is the pixel above `x`: the row has a pixel more on
		// both sides, the last one of which is the first of this row.
		row_start := y * width
		pixels[row_start] += pixels[row_start - width]
		block_row := blocks[(y >> block_bits) * blocks_wide:][:blocks_wide]
		for block, block_x in block_row {
			start := row_start + max(block_x << block_bits, 1)
			end := row_start + min((block_x + 1) << block_bits, width)
			if start >= end {
				continue
			}
			row := pixels[start:end]
			above := pixels[start - width - 1:][:len(row) + 2]
			apply_predictor_run(block.g, row, above, pixels[start - 1])
		}
	}
}

// Adds the prediction by the predictor `mode` to the pixels of `row`, which
// follow `first_left`. `above[i + 1]` is the pixel above `row[i]`.
@(private = "file")
apply_predictor_run :: proc(mode: u8, row: []Pixel, above: []Pixel, first_left: Pixel) {
	top_left := above[:len(row)]
	top := above[1:][:len(row)]
	top_right := above[2:][:len(row)]
	left := first_left
	switch mode {
	case 0:
		for &pixel in row {
			pixel.a += 255
		}
	case 1:
		for &pixel in row {
			left += pixel
			pixel = left
		}
	case 2:
		for &pixel, i in row {
			pixel += top[i]
		}
	case 3:
		// Where the row above ends, its next pixel is this row's first.
		for &pixel, i in row {
			pixel += top_right[i]
		}
	case 4:
		for &pixel, i in row {
			pixel += top_left[i]
		}
	case 5:
		for &pixel, i in row {
			left = pixel + average(average(left, top_right[i]), top[i])
			pixel = left
		}
	case 6:
		for &pixel, i in row {
			left = pixel + average(left, top_left[i])
			pixel = left
		}
	case 7:
		for &pixel, i in row {
			left = pixel + average(left, top[i])
			pixel = left
		}
	case 8:
		for &pixel, i in row {
			pixel += average(top_left[i], top[i])
		}
	case 9:
		for &pixel, i in row {
			pixel += average(top[i], top_right[i])
		}
	case 10:
		for &pixel, i in row {
			left = pixel + average(average(left, top_left[i]), average(top[i], top_right[i]))
			pixel = left
		}
	case 11:
		for &pixel, i in row {
			// Whichever of the left and the top pixel is nearer to `left + top -
			// top_left`.
			l, t, tl := widen(left), widen(top[i]), widen(top_left[i])
			left_distance, top_distance := i16(0), i16(0)
			for c in 0 ..< 4 {
				left_distance += abs(t[c] - tl[c])
				top_distance += abs(l[c] - tl[c])
			}
			left = pixel + (left if left_distance < top_distance else top[i])
			pixel = left
		}
	case 12:
		for &pixel, i in row {
			left = pixel + narrow(widen(left) + widen(top[i]) - widen(top_left[i]))
			pixel = left
		}
	case 13:
		for &pixel, i in row {
			mean := (widen(left) + widen(top[i])) / 2
			left = pixel + narrow(mean + (mean - widen(top_left[i])) / 2)
			pixel = left
		}
	}
}

// The mean of two pixels, rounded down.
@(private = "file")
average :: #force_inline proc(a, b: Pixel) -> (mean: Pixel) {
	for c in 0 ..< 4 {
		mean[c] = (a[c] & b[c]) + (a[c] ~ b[c]) >> 1
	}
	return mean
}

@(private = "file")
widen :: #force_inline proc(pixel: Pixel) -> [4]i16 {
	return {i16(pixel.r), i16(pixel.g), i16(pixel.b), i16(pixel.a)}
}

@(private = "file")
narrow :: #force_inline proc(values: [4]i16) -> (pixel: Pixel) {
	for value, i in values {
		pixel[i] = u8(clamp(value, 0, 255))
	}
	return pixel
}

@(private = "file")
apply_color :: proc(pixels: []Pixel, width: int, block_bits: uint, blocks: []Pixel) {
	delta :: #force_inline proc(factor, color: u8) -> u8 {
		return u8((i32(i8(factor)) * i32(i8(color))) >> 5)
	}

	blocks_wide := subsample_size(width, block_bits)
	for y in 0 ..< len(pixels) / width {
		row := pixels[y * width:][:width]
		block_row := blocks[(y >> block_bits) * blocks_wide:][:blocks_wide]
		for block, block_x in block_row {
			start := block_x << block_bits
			for &pixel in row[start:min(start + 1 << block_bits, width)] {
				red_to_blue, green_to_blue, green_to_red := block.r, block.g, block.b
				pixel.r += delta(green_to_red, pixel.g)
				pixel.b += delta(green_to_blue, pixel.g) + delta(red_to_blue, pixel.r)
			}
		}
	}
}

// Replaces indices, in the green of a pixel, by the colors of the table. An
// index past its end is transparent black.
@(private = "file")
apply_color_indexing :: proc(pixels: []Pixel, width, height: int, block_bits: uint, table: []Pixel) {
	colors: [256]Pixel
	copy(colors[:], table)
	if block_bits == 0 {
		for &pixel in pixels {
			pixel = colors[pixel.g]
		}
		return
	}

	// Pixels of several indices, the first in the lowest bits. From the last
	// row to the first and in a row from right to left, a pixel is written no
	// earlier than the indices at its place were read.
	indices_per_pixel := 1 << block_bits
	bits_per_index := 8 >> block_bits
	index_mask := u8(1 << uint(bits_per_index) - 1)
	packed_width := subsample_size(width, block_bits)
	for y := height - 1; y >= 0; y -= 1 {
		packed := pixels[y * packed_width:][:packed_width]
		row := pixels[y * width:][:width]
		#reverse for pixel, i in packed {
			indices := pixel.g
			for &target in row[i * indices_per_pixel:min((i + 1) * indices_per_pixel, width)] {
				target = colors[indices & index_mask]
				indices >>= uint(bits_per_index)
			}
		}
	}
}
