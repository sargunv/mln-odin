package mln_third_party_mlt_core

import "base:intrinsics"


@(private = "file")
LANES :: 8

// Parameters derived from the vertex set of a feature collection, used to
// normalize coordinates before space-filling-curve key computation.
Curve_Params :: struct {
	shift: u32,
	bits:  u32,
}

// Bit interleaving

// Interleave the lower 16 bits of `x` and `y` into a 32-bit Morton code.
//
// Even bit positions (0, 2, 4, …) encode `x`; odd positions (1, 3, 5, …)
// encode `y`. Spatially adjacent `(x, y)` pairs produce numerically
// adjacent codes, giving Z-order locality when used as a sort key.
@(require_results)
interleave_bits :: #force_inline proc(coord: [2]u32) -> u32 {
	// Spread each input's lower 16 bits into every other bit position, then
	// OR the two together: x occupies even positions (0, 2, 4, …) and y
	// occupies odd positions (1, 3, 5, …).
	sx := coord.x & 0xFFFF
	sx = (sx | (sx << 8)) & 0x00FF_00FF
	sx = (sx | (sx << 4)) & 0x0F0F_0F0F
	sx = (sx | (sx << 2)) & 0x3333_3333
	sx = (sx | (sx << 1)) & 0x5555_5555

	sy := coord.y & 0xFFFF
	sy = (sy | (sy << 8)) & 0x00FF_00FF
	sy = (sy | (sy << 4)) & 0x0F0F_0F0F
	sy = (sy | (sy << 2)) & 0x3333_3333
	sy = (sy | (sy << 1)) & 0x5555_5555

	return sx | (sy << 1)
}

// Compute a Z-order (Morton) sort key from signed integer coordinates.
//
// `shift` is applied to both axes before bit-interleaving to move the
// coordinate origin into the non-negative range. It should be computed once
// across the entire feature set (typically `abs(min)` when `min < 0`, else `0`)
// so that the keys are comparable across features.
//
// Each shifted component is truncated to 16 bits before interleaving, so
// the returned key fits in a `u32` (32 interleaved bits). This is
// sufficient for any tile coordinate system with extent ≤ 65 535.
@(require_results)
morton_sort_key :: #force_inline proc(c_: [2]i32, params: Curve_Params) -> u32 {
	assert(params.bits >= 1)
	// shift brings value into [0, extent]; masked to 16 bits immediately after
	sx := u32(i64(c_.x) + i64(params.shift)) & 0xFFFF
	sy := u32(i64(c_.y) + i64(params.shift)) & 0xFFFF
	return interleave_bits({sx, sy})
}

// Encoder

// Compute `ZOrderCurve` parameters from the vertex value range.
//
// Returns a `Morton` whose `bits` and `shift` match Java's
// `SpaceFillingCurve` implementation.
morton_from_vertices :: proc(vertices: []i32) -> (morton: Morton, err: Mlt_Error) {
	min_v := i32(0)
	max_v := i32(0)
	if len(vertices) > 0 {
		min_v = vertices[0]
		max_v = vertices[0]
		for v in vertices[1:] {
			min_v = min(min_v, v)
			max_v = max(max_v, v)
		}
	}
	shift: u32 = min_v < 0 ? u32(-i64(min_v)) : 0
	tile_extent := i64(max_v) + i64(shift)
	// max_v + shift lies in 0 ..= max(u32), so the conversion keeps it whole.
	extent := u32(tile_extent)
	// ceil(log2(extent + 1)), matching Java's Math.ceil(Math.log(...) /
	// Math.log(2)). Capped at 16: Morton codes are u32, so each axis may use at
	// most 16 bits.
	required_bits := extent == 0 ? 0 : 32 - u32(intrinsics.count_leading_zeros(extent))
	if required_bits > 16 {
		return {}, Mlt_Error_Vertex_Morton_Not_Compatible_With_Extent{extent = extent, required_bits = required_bits}
	}
	return morton_make(required_bits, shift)
}

// Encode a single `(x, y)` coordinate pair to its Z-order (Morton) code.
//
// `bits` (≤ 16) bits are used per axis; `shift` is added to each
// component before interleaving so that negative coordinates map to non-negative values.
morton_encode_morton :: #force_inline proc(self: Morton, x: i32, y: i32) -> (code: u32, err: Mlt_Error) {
	// x + shift can fall below u32's range or go past its top.
	wx := i64(x) + i64(self.shift)
	if wx < 0 || wx > i64(max(u32)) {
		return 0, Mlt_Error_Try_From_Int_Error{too_small = wx < 0}
	}
	sx := u32(wx)
	wy := i64(y) + i64(self.shift)
	if wy < 0 || wy > i64(max(u32)) {
		return 0, Mlt_Error_Try_From_Int_Error{too_small = wy < 0}
	}
	sy := u32(wy)
	for i in 0 ..< self.bits {
		// bits are capped at 16, so 2*i+1 ≤ 31 - no shift overflow.
		code |= ((sx >> i) & 1) << (2 * i)
		code |= ((sy >> i) & 1) << (2 * i + 1)
	}
	return code, nil
}

// Decode a single Morton code to a position, applying `shift`.
@(private = "file")
morton_decode_one :: #force_inline proc(self: Morton, morton_code: u32) -> [2]i32 {
	x := u32(0)
	y := u32(0)
	for i in 0 ..< self.bits {
		bit_mask := u32(1) << (2 * i)
		x |= (morton_code & bit_mask) >> i
		y |= ((morton_code >> 1) & bit_mask) >> i
	}
	return {i32(x - self.shift), i32(y - self.shift)}
}

// Decode delta-encoded Morton codes to flat `[x0, y0, x1, y1, ...]`, charging `dec` for the output.
//
// Each input value is a signed delta (stored as u32; the sum wraps) relative to
// the previous Morton code. The sequential prefix sum is computed in chunks of
// 8 into a stack-allocated buffer, which is then decoded a chunk at a time.
//
// Returns memory from `allocator`; free with `delete`.
morton_decode_delta :: proc(
	self: Morton,
	data: []u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]i32,
	err: Mlt_Error,
) {
	alloc_size := len(data) * 2
	out = decoder_alloc(i32, dec, alloc_size, allocator) or_return

	prev := i32(0)
	num_chunks := len(data) / LANES
	chunks := data[:num_chunks * LANES]
	remainder := data[num_chunks * LANES:]

	for c in 0 ..< num_chunks {
		chunk := chunks[c * LANES:(c + 1) * LANES]
		// Sequential prefix sum into a stack buffer - no heap allocation.
		buf: [LANES]u32
		for d, i in chunk {
			prev += i32(d)
			buf[i] = u32(prev)
		}
		morton_decode_chunk(self, buf, &out)
	}

	// Scalar tail for any codes that didn't fill a full chunk.
	for d in remainder {
		prev += i32(d)
		coord := morton_decode_one(self, u32(prev))
		append(&out, coord.x)
		append(&out, coord.y)
	}

	// Never fails: two coordinates per code fill alloc_size exactly.
	if adjust_err := decoder_adjust_alloc(dec, out[:], alloc_size); adjust_err != nil {
		delete(out)
		return nil, adjust_err
	}
	return out, nil
}

// Decode a chunk of exactly 8 resolved Morton codes into the output buffer.
//
// Each code has already been resolved to its absolute value (no delta pending).
// Even-indexed bits encode x, odd-indexed bits encode y.
@(private = "file")
morton_decode_chunk :: #force_inline proc(self: Morton, buf: [LANES]u32, out: ^[dynamic]i32) {
	// Odd bits become even after shifting right by 1, giving the y component.
	codes_y: [LANES]u32
	for lane in 0 ..< LANES {
		codes_y[lane] = buf[lane] >> 1
	}

	x_vec: [LANES]u32
	y_vec: [LANES]u32

	for i in 0 ..< self.bits {
		// Mask for the bit position 2*i in the original Morton code.
		bit_mask := u32(1) << (2 * i)
		// Extract bit 2*i from each code and shift it down to position i.
		for lane in 0 ..< LANES {
			x_vec[lane] |= (buf[lane] & bit_mask) >> i
			y_vec[lane] |= (codes_y[lane] & bit_mask) >> i
		}
	}

	xs := x_vec - self.shift
	ys := y_vec - self.shift

	for lane in 0 ..< LANES {
		append(out, i32(xs[lane]))
		append(out, i32(ys[lane]))
	}
}
