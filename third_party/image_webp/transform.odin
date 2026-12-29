package mln_third_party_image_webp

// The inverse transforms of the coefficients of a 4x4 block (RFC 6386, 14).

// The inverse discrete cosine transform. A damaged file's numbers overflow 32
// bits on the way, so they are 64.
@(private)
idct4x4 :: proc(block: ^[16]i32) {
	SCALE_1 :: 20091 // The square root of 2 times cos(pi / 8), less 1, in 1/65536.
	SCALE_2 :: 35468 // The square root of 2 times sin(pi / 8), in 1/65536.

	butterfly :: #force_inline proc(i0, i1, i2, i3: i32) -> (o0, o1, o2, o3: i64) {
		x0, x1, x2, x3 := i64(i0), i64(i1), i64(i2), i64(i3)
		a := x0 + x2
		b := x0 - x2
		c := (x1 * SCALE_2) >> 16 - (x3 + (x3 * SCALE_1) >> 16)
		d := x1 + (x1 * SCALE_1) >> 16 + (x3 * SCALE_2) >> 16
		return a + d, b + c, b - c, a - d
	}

	for i in 0 ..< 4 {
		o0, o1, o2, o3 := butterfly(block[i], block[4 + i], block[8 + i], block[12 + i])
		block[i], block[4 + i], block[8 + i], block[12 + i] = i32(o0), i32(o1), i32(o2), i32(o3)
	}
	for y in 0 ..< 4 {
		i := y * 4
		o0, o1, o2, o3 := butterfly(block[i], block[i + 1], block[i + 2], block[i + 3])
		block[i] = i32((o0 + 4) >> 3)
		block[i + 1] = i32((o1 + 4) >> 3)
		block[i + 2] = i32((o2 + 4) >> 3)
		block[i + 3] = i32((o3 + 4) >> 3)
	}
}

// The inverse Walsh-Hadamard transform.
@(private)
iwht4x4 :: proc(block: ^[16]i32) {
	butterfly :: #force_inline proc(i0, i1, i2, i3: i32) -> (o0, o1, o2, o3: i32) {
		a, b, c, d := i0 + i3, i1 + i2, i1 - i2, i0 - i3
		return a + b, c + d, a - b, d - c
	}

	for i in 0 ..< 4 {
		block[i], block[4 + i], block[8 + i], block[12 + i] = butterfly(
			block[i],
			block[4 + i],
			block[8 + i],
			block[12 + i],
		)
	}
	for y in 0 ..< 4 {
		i := y * 4
		o0, o1, o2, o3 := butterfly(block[i], block[i + 1], block[i + 2], block[i + 3])
		block[i], block[i + 1], block[i + 2], block[i + 3] = (o0 + 3) >> 3, (o1 + 3) >> 3, (o2 + 3) >> 3, (o3 + 3) >> 3
	}
}
