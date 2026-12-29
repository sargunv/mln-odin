package mln_third_party_image_webp

// Prediction of a block of a lossy frame from the pixels above and to the left
// (RFC 6386, 12). It happens in a small square, `ws`, with the block and those
// pixels.

// Fills the row above and the column to the left of a macroblock of `size`,
// which starts at (1, 1) of `ws`, from the plane where it starts at `at`. The
// pixels outside the frame are 127 above it and 129 beside it.
@(private)
gather_borders :: proc(ws: []u8, ws_stride, size: int, plane: []u8, stride, at: int, has_left, has_above: bool) {
	above := ws[1:][:size]
	if has_above {
		copy(above, plane[at - stride:][:size])
	} else {
		for &pixel in above {
			pixel = 127
		}
	}
	for y in 0 ..< size {
		ws[(y + 1) * ws_stride] = plane[at + y * stride - 1] if has_left else 129
	}
	switch {
	case !has_above:
		ws[0] = 127
	case !has_left:
		ws[0] = 129
	case:
		ws[0] = plane[at - stride - 1]
	}
}

// Predicts the macroblock of `size` at (1, 1) of `ws`. `mode` is not `B`.
@(private)
predict_macroblock :: proc(ws: []u8, stride, size: int, mode: Macroblock_Mode, has_left, has_above: bool) {
	switch mode {
	case .V:
		for y in 1 ..= size {
			copy(ws[y * stride + 1:][:size], ws[1:][:size])
		}
	case .H:
		for y in 1 ..= size {
			row := ws[y * stride:][:size + 1]
			for &pixel in row[1:] {
				pixel = row[0]
			}
		}
	case .TM:
		predict_true_motion(ws, stride, size, 1, 1)
	case .DC, .B:
		sum, count := u32(0), u32(0)
		if has_left {
			for y in 1 ..= size {
				sum += u32(ws[y * stride])
			}
			count += u32(size)
		}
		if has_above {
			for pixel in ws[1:][:size] {
				sum += u32(pixel)
			}
			count += u32(size)
		}
		mean := u8((sum + count / 2) / count) if count > 0 else 128
		for y in 1 ..= size {
			for &pixel in ws[y * stride + 1:][:size] {
				pixel = mean
			}
		}
	}
}

// Each pixel is the one to the left plus the one above less the one above the
// left.
@(private = "file")
predict_true_motion :: proc(ws: []u8, stride, size, x0, y0: int) {
	above := ws[(y0 - 1) * stride + x0 - 1:][:size + 1]
	for y in y0 ..< y0 + size {
		row := ws[y * stride + x0 - 1:][:size + 1]
		change := i32(row[0]) - i32(above[0])
		for &pixel, x in row[1:] {
			pixel = u8(clamp(i32(above[1 + x]) + change, 0, 255))
		}
	}
}

@(private)
average_2 :: #force_inline proc(a, b: u8) -> u8 {
	return u8((u16(a) + u16(b) + 1) >> 1)
}

@(private)
average_3 :: #force_inline proc(before, middle, after: u8) -> u8 {
	return u8((u16(before) + 2 * u16(middle) + u16(after) + 2) >> 2)
}

// Predicts the 4x4 block at (`x0`, `y0`) of `ws`.
@(private)
predict_subblock :: proc(ws: []u8, stride, x0, y0: int, mode: Subblock_Mode) {
	if mode == .TM {
		predict_true_motion(ws, stride, 4, x0, y0)
		return
	}

	// The pixels around the block, from the lowest one to its left, through the
	// one above that, `e[4]`, to the last of the eight above it.
	e: [13]u8 = ---
	above := ws[(y0 - 1) * stride + x0 - 1:][:9]
	for i in 0 ..< 4 {
		e[i] = ws[(y0 + 3 - i) * stride + x0 - 1]
	}
	copy(e[4:], above)

	b: [4][4]u8 = ---
	switch mode {
	case .TM: // Above.
	case .DC:
		sum := u16(4)
		for i in 0 ..< 4 {
			sum += u16(e[i]) + u16(e[5 + i])
		}
		b = u8(sum >> 3)
	case .VE:
		for x in 0 ..< 4 {
			b[0][x] = average_3(e[4 + x], e[5 + x], e[6 + x])
		}
		b[1], b[2], b[3] = b[0], b[0], b[0]
	case .HE:
		b[0] = average_3(e[4], e[3], e[2])
		b[1] = average_3(e[3], e[2], e[1])
		b[2] = average_3(e[2], e[1], e[0])
		b[3] = average_3(e[1], e[0], e[0])
	case .LD:
		for y in 0 ..< 4 {
			for x in 0 ..< 4 {
				i := 5 + x + y
				b[y][x] = average_3(e[i], e[i + 1], e[min(i + 2, 12)])
			}
		}
	case .RD:
		for y in 0 ..< 4 {
			for x in 0 ..< 4 {
				i := 3 - y + x
				b[y][x] = average_3(e[i], e[i + 1], e[i + 2])
			}
		}
	case .VR:
		b[3][0] = average_3(e[1], e[2], e[3])
		b[2][0] = average_3(e[2], e[3], e[4])
		b[1][0] = average_3(e[3], e[4], e[5])
		b[1][1] = average_3(e[4], e[5], e[6])
		b[1][2] = average_3(e[5], e[6], e[7])
		b[1][3] = average_3(e[6], e[7], e[8])
		for x in 0 ..< 4 {
			b[0][x] = average_2(e[4 + x], e[5 + x])
		}
		b[2][1], b[2][2], b[2][3] = b[0][0], b[0][1], b[0][2]
		b[3][1], b[3][2], b[3][3] = b[1][0], b[1][1], b[1][2]
	case .VL:
		for x in 0 ..< 4 {
			b[0][x] = average_2(e[5 + x], e[6 + x])
			b[1][x] = average_3(e[5 + x], e[6 + x], e[7 + x])
		}
		b[2][0], b[2][1], b[2][2] = b[0][1], b[0][2], b[0][3]
		b[3][0], b[3][1], b[3][2] = b[1][1], b[1][2], b[1][3]
		b[2][3] = average_3(e[9], e[10], e[11])
		b[3][3] = average_3(e[10], e[11], e[12])
	case .HD:
		for y in 0 ..< 4 {
			b[y][0] = average_2(e[3 - y], e[4 - y])
			b[y][1] = average_3(e[3 - y], e[4 - y], e[5 - y])
		}
		b[0][2] = average_3(e[4], e[5], e[6])
		b[0][3] = average_3(e[5], e[6], e[7])
		for y in 1 ..< 4 {
			b[y][2], b[y][3] = b[y - 1][0], b[y - 1][1]
		}
	case .HU:
		b[0][0] = average_2(e[3], e[2])
		b[0][1] = average_3(e[3], e[2], e[1])
		b[0][2] = average_2(e[2], e[1])
		b[0][3] = average_3(e[2], e[1], e[0])
		b[1][0], b[1][1] = b[0][2], b[0][3]
		b[1][2] = average_2(e[1], e[0])
		b[1][3] = average_3(e[1], e[0], e[0])
		b[2][0], b[2][1] = b[1][2], b[1][3]
		b[2][2], b[2][3] = e[0], e[0]
		b[3] = e[0]
	}
	for &row, y in b {
		copy(ws[(y0 + y) * stride + x0:][:4], row[:])
	}
}

@(private)
add_residual :: proc(ws: []u8, stride, x0, y0: int, block: ^[16]i32) {
	for y in 0 ..< 4 {
		row := ws[(y0 + y) * stride + x0:][:4]
		for &pixel, x in row {
			pixel = u8(clamp(block[y * 4 + x] + i32(pixel), 0, 255))
		}
	}
}
