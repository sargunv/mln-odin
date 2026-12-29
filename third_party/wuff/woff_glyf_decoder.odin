package mln_third_party_wuff

import "base:runtime"
import "core:encoding/endian"

// simple glyph flags
@(private = "file")
GLYF_ON_CURVE: u8 : 1 << 0
@(private = "file")
GLYF_X_SHORT: u8 : 1 << 1
@(private = "file")
GLYF_Y_SHORT: u8 : 1 << 2
@(private = "file")
GLYF_REPEAT: u8 : 1 << 3
@(private = "file")
GLYF_THIS_X_IS_SAME: u8 : 1 << 4
@(private = "file")
GLYF_THIS_Y_IS_SAME: u8 : 1 << 5
@(private = "file")
OVERLAP_SIMPLE: u8 : 1 << 6

@(private = "file")
NUM_SUB_STREAMS: int : 7
@(private = "file")
FLAG_OVERLAP_SIMPLE_BITMAP: u16 : 1 << 0
// 98% of Google Fonts have no glyph above 5k bytes. Largest glyph ever observed was 72k bytes
@(private = "file")
DEFAULT_GLYPH_BUF_SIZE: int : 5120

@(private = "file")
FLAG_ARG_1_AND_2_ARE_WORDS: u16 : 1 << 0
@(private = "file")
FLAG_WE_HAVE_A_SCALE: u16 : 1 << 3
@(private = "file")
FLAG_MORE_COMPONENTS: u16 : 1 << 5
@(private = "file")
FLAG_WE_HAVE_AN_X_AND_Y_SCALE: u16 : 1 << 6
@(private = "file")
FLAG_WE_HAVE_A_TWO_BY_TWO: u16 : 1 << 7
@(private = "file")
FLAG_WE_HAVE_INSTRUCTIONS: u16 : 1 << 8

@(private)
Glyf_And_Loca_Data :: struct {
	// The number of glyphs in the glyf table
	num_glyphs:    u16,
	// The x_min of the bounding box of each glyph. Used to reconstruct hmtx table
	x_mins:        [dynamic]i16, // Owned.
	// Encoded Open Type "glyf" table
	glyf_table:    [dynamic]u8, // Owned.
	// Checksum for "glyf" table
	glyf_checksum: u32,
	// Encoded Open Type "loca" table
	loca_table:    [dynamic]u8, // Owned.
	// Checksum for "loca" table
	loca_checksum: u32,
}

// Frees `self`'s tables.
@(private)
glyf_and_loca_data_destroy :: proc(self: ^Glyf_And_Loca_Data) {
	delete(self.x_mins)
	delete(self.glyf_table)
	delete(self.loca_table)
	self^ = {}
}

// Decode a WOFF2 transformed glyf table
//
// <https://www.w3.org/TR/WOFF2/#glyf_table_format>
//
// Returns memory from `allocator`; free it with `glyf_and_loca_data_destroy`.
// Nothing is returned on error.
@(private)
transform_glyf_table :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	glyf_and_loca: Glyf_And_Loca_Data,
	err: Wuff_Err,
) {
	return glyf_decoder_transform(glyf_decoder_make(data, allocator) or_return)
}

@(private)
Glyf_Decoder :: struct {
	// State
	n_contour_stream:   []u8, // Borrowed: valid while the transformed table is.
	n_points_stream:    []u8, // Borrowed: valid while the transformed table is.
	flag_stream:        []u8, // Borrowed: valid while the transformed table is.
	glyph_stream:       []u8, // Borrowed: valid while the transformed table is.
	composite_stream:   []u8, // Borrowed: valid while the transformed table is.
	bbox_bitmap:        []u8, // Borrowed: valid while the transformed table is.
	bbox_stream:        []u8, // Borrowed: valid while the transformed table is.
	instruction_stream: []u8, // Borrowed: valid while the transformed table is.
	// nil when the table has none. Borrowed: valid while the transformed table
	// is.
	overlap_bitmap:     []u8,
	glyph_buf:          [dynamic]u8, // Owned.

	// Output data
	num_glyphs:         u16,
	index_format:       u16,
	// What the decoder's scratch and output come from.
	allocator:          runtime.Allocator,
}

// Frees `self.glyph_buf`.
@(private)
glyf_decoder_destroy :: proc(self: ^Glyf_Decoder) {
	delete(self.glyph_buf)
	self^ = {}
}

// The decoder of the transformed glyf table `data`, which it borrows.
// Returns memory from `allocator`; free it with `glyf_decoder_destroy` (or
// pass it to `glyf_decoder_transform`). Nothing is returned on error.
@(private)
glyf_decoder_make :: proc(data: []u8, allocator := context.allocator) -> (decoder: Glyf_Decoder, err: Wuff_Err) {
	input := data
	_ = buf_try_get_u16(&input) or_return // first 2 bytes are reserved
	flags: u16 = buf_try_get_u16(&input) or_return
	has_overlap_bitmap: bool = (flags & FLAG_OVERLAP_SIMPLE_BITMAP) != 0
	num_glyphs := buf_try_get_u16(&input) or_return
	index_format := buf_try_get_u16(&input) or_return

	offset: int = (2 + NUM_SUB_STREAMS) * 4
	if offset > len(data) {
		return {}, .Generic_Error
	}

	// Invariant from here on: data_size >= offset
	n_contour_stream := read_stream(&input, data, &offset) or_return
	n_points_stream := read_stream(&input, data, &offset) or_return
	flag_stream := read_stream(&input, data, &offset) or_return
	glyph_stream := read_stream(&input, data, &offset) or_return
	composite_stream := read_stream(&input, data, &offset) or_return
	unsplit_bbox_stream := read_stream(&input, data, &offset) or_return
	instruction_stream := read_stream(&input, data, &offset) or_return

	// Safe because num_glyphs is bounded
	bitmap_length: int = ((int(num_glyphs) + 31) >> 5) << 2
	if bitmap_length > len(unsplit_bbox_stream) {
		return {}, .Generic_Error
	}
	bbox_bitmap, bbox_stream := unsplit_bbox_stream[:bitmap_length], unsplit_bbox_stream[bitmap_length:]

	overlap_bitmap: []u8 = nil
	if has_overlap_bitmap {
		overlap_bitmap_length := (int(num_glyphs) + 7) >> 3
		if overlap_bitmap_length > len(data) - offset {
			return {}, .Generic_Error
		}
		overlap_bitmap = data[offset:(offset + (overlap_bitmap_length))]
	}

	decoder = {
		n_contour_stream   = n_contour_stream,
		n_points_stream    = n_points_stream,
		flag_stream        = flag_stream,
		glyph_stream       = glyph_stream,
		composite_stream   = composite_stream,
		bbox_bitmap        = bbox_bitmap,
		bbox_stream        = bbox_stream,
		instruction_stream = instruction_stream,
		overlap_bitmap     = overlap_bitmap,
		// Scratch buffer to decode glyphs into.
		glyph_buf          = make([dynamic]u8, 0, DEFAULT_GLYPH_BUF_SIZE, allocator),
		num_glyphs         = num_glyphs,
		index_format       = index_format,
		allocator          = allocator,
	}
	return decoder, nil
}

// The next substream of `data`, whose size the cursor `input` gives, starting
// at `offset^`.
@(private = "file")
read_stream :: proc "contextless" (input: ^[]u8, data: []u8, offset: ^int) -> (stream: []u8, err: Wuff_Err) {
	substream_size: int = int(buf_try_get_u32(input) or_return)
	if substream_size > len(data) - offset^ {
		return nil, .Generic_Error
	}
	start := offset^
	offset^ += substream_size

	return data[start:(start + substream_size)], nil
}

// Takes ownership of `self`. Returns memory from the decoder's allocator; free
// it with `glyf_and_loca_data_destroy`. Nothing is returned on error.
@(private)
glyf_decoder_transform :: proc(self: Glyf_Decoder) -> (glyf_and_loca: Glyf_And_Loca_Data, err: Wuff_Err) {
	self := self
	defer glyf_decoder_destroy(&self)
	allocator := self.allocator

	// Setup state
	glyf_checksum: u32 = 0
	glyf_table := make([dynamic]u8, 0, int(self.num_glyphs) * 12, allocator)
	defer if err != nil {
		delete(glyf_table)
	}
	loca_values := make([dynamic]u32, 0, int(self.num_glyphs) + 1, allocator)
	defer delete(loca_values)
	x_mins := make([dynamic]i16, int(self.num_glyphs), allocator)
	defer if err != nil {
		delete(x_mins)
	}

	// Iterate over each glyph
	for i in 0 ..< int(self.num_glyphs) {
		append(&loca_values, u32(len(glyf_table)))

		n_contours: u16 = buf_try_get_u16(&self.n_contour_stream) or_return
		glyph_has_bbox := (self.bbox_bitmap[i >> 3] & (u8(0x80) >> uint(i & 7))) != 0

		clear(&self.glyph_buf)
		if n_contours == 0xFFFF {
			// composite glyphs must have an explicit bbox
			if !glyph_has_bbox {
				return {}, .Generic_Error
			}
			glyf_decoder_parse_composite_glyph(&self) or_return
		} else if n_contours > 0 {
			// Note: while this look similar to the glyph_has_bbox code above, it's indexing into a different bitmap
			has_overlap_bit: bool =
				self.overlap_bitmap != nil && (self.overlap_bitmap[i >> 3] & (u8(0x80) >> uint(i & 7))) != 0
			glyf_decoder_parse_simple_glyph(&self, n_contours, glyph_has_bbox, has_overlap_bit) or_return
		} else if glyph_has_bbox {
			// n_contours == 0; empty glyph. Must NOT have a bbox.
			return {}, .Generic_Error
		}

		glyf_checksum += compute_checksum(self.glyph_buf[:])

		// Write glyph to output table and pad output
		//
		// TODO(user) Old code aligned glyphs ... but do we actually need to?
		// (definitely useful for loca)
		append(&glyf_table, ..self.glyph_buf[:])
		resize(&glyf_table, round4(len(glyf_table)))

		// Read the x_min of the glyph in case we need it to reconstruct 'hmtx'
		// The x_min value an i16 stored as bytes 2-4 in the glyph header.
		if n_contours > 0 {
			x_mins[i] = i16(endian.unchecked_get_u16be(self.glyph_buf[2:4]))
		}
	}

	// loca[n] will be equal the length of the glyph data ('glyf') table
	append(&loca_values, u32(len(glyf_table)))

	// Generate loca table
	loca_table, loca_checksum := generate_loca_table(loca_values[:], self.index_format, allocator) or_return

	glyf_and_loca = {
		num_glyphs    = self.num_glyphs,
		x_mins        = x_mins,
		loca_table    = loca_table,
		loca_checksum = loca_checksum,
		glyf_table    = glyf_table,
		glyf_checksum = glyf_checksum,
	}
	return glyf_and_loca, nil
}

// Parse glyph data into `self.glyph_buf`
@(private = "file")
glyf_decoder_parse_composite_glyph :: proc(self: ^Glyf_Decoder) -> (err: Wuff_Err) {
	// Compute the size on a copy of the cursor, so that the bytes counted here
	// are still there to copy below.
	ro_composite_stream := self.composite_stream
	composite_size, have_instructions := compute_size_of_composite(&ro_composite_stream) or_return

	instruction_size: u16 = 0
	if have_instructions {
		instruction_size = buf_try_get_variable_255_u16(&self.glyph_stream) or_return
	}

	size_needed: int = 12 + composite_size + int(instruction_size)
	if size_needed > cap(self.glyph_buf) {
		// A hint: it asks an empty buffer for what its capacity lacks, not for
		// `size_needed`. Appending does the rest.
		reserve(&self.glyph_buf, len(self.glyph_buf) + (size_needed - cap(self.glyph_buf)))
	}

	n_contours: i16 = -1 // All composite glyphs has n_contours = -1
	buf_put_i16(&self.glyph_buf, n_contours)

	buf_try_read_bytes_into(&self.bbox_stream, 8, &self.glyph_buf) or_return
	buf_try_read_bytes_into(&self.composite_stream, composite_size, &self.glyph_buf) or_return

	if have_instructions {
		buf_put_u16(&self.glyph_buf, instruction_size)
		buf_try_read_bytes_into(&self.instruction_stream, int(instruction_size), &self.glyph_buf) or_return
	}

	return nil
}

@(private = "file")
glyf_decoder_parse_simple_glyph :: proc(
	self: ^Glyf_Decoder,
	n_contours: u16,
	glyph_has_bbox: bool,
	has_overlap_bit: bool,
) -> (
	err: Wuff_Err,
) {
	n_contours := int(n_contours)

	// simple glyph
	n_points_vec := make([dynamic]u16, 0, n_contours, self.allocator)
	defer delete(n_points_vec)
	total_n_points: u32 = 0
	for _ in 0 ..< n_contours {
		n_points_contour: u16 = buf_try_get_variable_255_u16(&self.n_points_stream) or_return
		append(&n_points_vec, n_points_contour)
		if u32_will_overflow(total_n_points, u32(n_points_contour)) {
			return .Generic_Error
		}
		total_n_points += u32(n_points_contour)
	}
	flag_size: int = int(total_n_points)
	if flag_size > len(self.flag_stream) {
		return .Generic_Error
	}

	points := make([dynamic]Point, 0, int(total_n_points), self.allocator)
	defer delete(points)
	triplet_bytes_consumed := decode_triplet(self.flag_stream[:flag_size], self.glyph_stream, &points) or_return

	buf_advance(&self.flag_stream, flag_size)
	buf_advance(&self.glyph_stream, triplet_bytes_consumed) // FIXME: pass glyph_stream directly to decode_triplet instead?

	instruction_size: u16 = buf_try_get_variable_255_u16(&self.glyph_stream) or_return
	if total_n_points >= (1 << 27) || u32(instruction_size) >= (1 << 30) {
		return .Generic_Error
	}

	// Reserve needed size to reduce allocations
	size_needed: int = 12 + 2 * n_contours + 5 * int(total_n_points) + int(instruction_size)
	if cap(self.glyph_buf) < size_needed {
		// A hint: it asks an empty buffer for what its capacity lacks, not for
		// `size_needed`. Appending does the rest.
		reserve(&self.glyph_buf, len(self.glyph_buf) + (size_needed - cap(self.glyph_buf)))
	}

	buf_put_i16(&self.glyph_buf, i16(n_contours))

	if glyph_has_bbox {
		buf_try_read_bytes_into(&self.bbox_stream, 8, &self.glyph_buf) or_return
	} else {
		write_bbox(points[:], &self.glyph_buf)
	}

	end_point: i32 = -1
	for countour in n_points_vec {
		end_point += i32(countour)
		if end_point >= 65536 {
			return .Generic_Error
		}
		buf_put_u16(&self.glyph_buf, u16(end_point))
	}

	buf_put_u16(&self.glyph_buf, instruction_size)
	buf_try_read_bytes_into(&self.instruction_stream, int(instruction_size), &self.glyph_buf) or_return

	write_glyph_points(points[:], has_overlap_bit, &self.glyph_buf)

	return nil
}

// Appends the flags and the coordinates of a simple glyph's points.
@(private = "file")
write_glyph_points :: proc(points: []Point, has_overlap_bit: bool, dst: ^[dynamic]u8) {
	// Write flags
	last_flag: u8 = max(u8) // not a valid flag so next flag will never be equal to it
	repeat_count: u8 = 0
	last_x: i32 = 0
	last_y: i32 = 0
	for point, i in points {
		// Compute flag value
		flag: u8 = 0
		if point.on_curve {
			flag |= GLYF_ON_CURVE
		}
		if has_overlap_bit && i == 0 {
			flag |= OVERLAP_SIMPLE
		}

		// Handle x
		dx: i32 = point.x - last_x
		if dx == 0 {
			flag |= GLYF_THIS_X_IS_SAME
		} else if dx > -256 && dx < 256 {
			flag |= GLYF_X_SHORT | (dx > 0 ? GLYF_THIS_X_IS_SAME : 0)
		}

		// Handle y
		dy: i32 = point.y - last_y
		if dy == 0 {
			flag |= GLYF_THIS_Y_IS_SAME
		} else if dy > -256 && dy < 256 {
			flag |= GLYF_Y_SHORT | (dy > 0 ? GLYF_THIS_Y_IS_SAME : 0)
		}

		// Compare flag value with previous value and write previous value if appropriate.
		//
		// To keep writes to the output buffer strictly append-only we don't write flags immediately.
		// Instead, we keep track of the "last_flag" along with an associated "repeat_count" until we
		// know that this flag will not be repeated.

		// If the current flag is the same as the previous one and we have not yet reached the repeat count
		// limit (limit is 255 so it fits in one byte), then we increment the repeat count.
		if flag == last_flag && repeat_count < 255 {
			repeat_count += 1
		} else {
			// Else if either:
			//   - The current flag is not the same as the previous one.
			//   - We have hit the repeat count limit

			// If the previous flag has a repeat count associated with it then
			// set the GLYF_REPEAT flag on that flag and write 2 bytes:
			//
			//   1. The previous flag
			//   2. The repeat count
			//
			// Note: it is important that we delay setting the GLYF_REPEAT until this point
			// otherwise the "if flag == last_flag" will fail to detect repeats.
			if last_flag != max(u8) {
				if repeat_count > 0 {
					append(dst, last_flag | GLYF_REPEAT)
					append(dst, repeat_count)
				} else {
					// If the repeat count is 0 then just write the previous flag
					append(dst, last_flag)
				}
			}

			// Reset the repeat count to 0
			repeat_count = 0
		}

		// Store values from this iteration
		last_x = point.x
		last_y = point.y
		last_flag = flag
	}

	// Write final flag
	if last_flag != max(u8) {
		if repeat_count > 0 {
			append(dst, last_flag | GLYF_REPEAT)
			append(dst, repeat_count)
		} else {
			append(dst, last_flag)
		}
	}

	// Write x coordinates
	last_x = 0
	for point in points {
		dx: i32 = point.x - last_x
		switch {
		case dx == 0:
		case dx > -256 && dx < 256:
			append(dst, u8(abs(dx)))
		case:
			// will always fit for valid input, but overflow is harmless
			buf_put_i16(dst, i16(dx))
		}
		last_x += dx
	}

	// Write y coordinates
	last_y = 0
	for point in points {
		dy: i32 = point.y - last_y
		switch {
		case dy == 0:
		case dy > -256 && dy < 256:
			append(dst, u8(abs(dy)))
		case:
			buf_put_i16(dst, i16(dy))
		}
		last_y += dy
	}
}

// Appends the bounding box of the coordinates, all zeros when there are none.
@(private = "file")
write_bbox :: proc(points: []Point, dst: ^[dynamic]u8) {
	x_min: i32 = 0
	y_min: i32 = 0
	x_max: i32 = 0
	y_max: i32 = 0

	if len(points) != 0 {
		x_min = points[0].x
		x_max = points[0].x
		y_min = points[0].y
		y_max = points[0].y
	}
	for point in points {
		x, y := point.x, point.y
		x_min = min(x, x_min)
		x_max = max(x, x_max)
		y_min = min(y, y_min)
		y_max = max(y, y_max)
	}

	buf_put_i16(dst, i16(x_min))
	buf_put_i16(dst, i16(y_min))
	buf_put_i16(dst, i16(x_max))
	buf_put_i16(dst, i16(y_max))
}

@(private = "file")
compute_size_of_composite :: proc(composite_stream: ^[]u8) -> (size: int, have_instructions: bool, err: Wuff_Err) {
	bytes_read: int = 0
	we_have_instructions: bool = false
	flags: u16 = FLAG_MORE_COMPONENTS
	for flags & FLAG_MORE_COMPONENTS != 0 {
		flags = buf_try_get_u16(composite_stream) or_return
		we_have_instructions |= (flags & FLAG_WE_HAVE_INSTRUCTIONS) != 0
		arg_size: int = 2 // glyph index
		if flags & FLAG_ARG_1_AND_2_ARE_WORDS != 0 {
			arg_size += 4
		} else {
			arg_size += 2
		}
		if flags & FLAG_WE_HAVE_A_SCALE != 0 {
			arg_size += 2
		} else if flags & FLAG_WE_HAVE_AN_X_AND_Y_SCALE != 0 {
			arg_size += 4
		} else if flags & FLAG_WE_HAVE_A_TWO_BY_TWO != 0 {
			arg_size += 8
		}
		if len(composite_stream^) < arg_size {
			return 0, false, .Generic_Error
		}
		buf_advance(composite_stream, arg_size)

		// 2 bytes for the flags + arg_size
		bytes_read += 2 + arg_size
	}

	return bytes_read, we_have_instructions, nil
}

@(private = "file")
decode_triplet :: proc(flags_in: []u8, in_: []u8, result: ^[dynamic]Point) -> (consumed: int, err: Wuff_Err) {
	with_sign :: #force_inline proc "contextless" (flag: i32, baseval: i32) -> i32 {
		// Precondition: 0 <= baseval < 65536 (to avoid integer overflow)
		return (flag & 1) != 0 ? baseval : -baseval
	}

	safe_add :: #force_inline proc "contextless" (a: i32, b: i32) -> (sum: i32, err: Wuff_Err) {
		if ((a > 0) && (b > max(i32) - a)) || ((a < 0) && (b < min(i32) - a)) {
			return 0, .Generic_Error
		}
		return a + b, nil
	}

	x: i32 = 0
	y: i32 = 0

	if len(flags_in) > len(in_) {
		return 0, .Generic_Error
	}

	triplet_index: int = 0

	for flag in flags_in {
		on_curve: bool = (flag >> 7) == 0
		flag := i32(flag & 0x7f)

		n_data_bytes: int
		if flag < 84 {
			n_data_bytes = 1
		} else if flag < 120 {
			n_data_bytes = 2
		} else if flag < 124 {
			n_data_bytes = 3
		} else {
			n_data_bytes = 4
		}

		if triplet_index + n_data_bytes > len(in_) {
			return 0, .Generic_Error
		}

		dx: i32
		dy: i32
		if flag < 10 {
			dx = 0
			dy = with_sign(flag, ((flag & 14) << 7) + i32(in_[triplet_index]))
		} else if flag < 20 {
			dx = with_sign(flag, (((flag - 10) & 14) << 7) + i32(in_[triplet_index]))
			dy = 0
		} else if flag < 84 {
			b0: i32 = flag - 20
			b1: i32 = i32(in_[triplet_index])
			dx = with_sign(flag, 1 + (b0 & 0x30) + (b1 >> 4))
			dy = with_sign(flag >> 1, 1 + ((b0 & 0x0c) << 2) + (b1 & 0x0f))
		} else if flag < 120 {
			b0: i32 = flag - 84
			dx = with_sign(flag, 1 + ((b0 / 12) << 8) + i32(in_[triplet_index]))
			dy = with_sign(flag >> 1, 1 + (((b0 % 12) >> 2) << 8) + i32(in_[triplet_index + 1]))
		} else if flag < 124 {
			b2: i32 = i32(in_[triplet_index + 1])
			dx = with_sign(flag, (i32(in_[triplet_index]) << 4) + (b2 >> 4))
			dy = with_sign(flag >> 1, ((b2 & 0x0f) << 8) + i32(in_[triplet_index + 2]))
		} else {
			dx = with_sign(flag, (i32(in_[triplet_index]) << 8) + i32(in_[triplet_index + 1]))
			dy = with_sign(flag >> 1, (i32(in_[triplet_index + 2]) << 8) + i32(in_[triplet_index + 3]))
		}
		triplet_index += n_data_bytes
		x = safe_add(x, dx) or_return
		y = safe_add(y, dy) or_return

		append(result, Point{x = x, y = y, on_curve = on_curve})
	}

	return triplet_index, nil
}

// Generate a loca table given a slice of loca offsets and an index format
//
// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6loca.html>
//
// Returns memory from `allocator`; free it with `delete`. Nothing is
// returned on error.
@(private)
generate_loca_table :: proc(
	loca_values: []u32,
	index_format: u16,
	allocator := context.allocator,
) -> (
	loca_table: [dynamic]u8,
	checksum: u32,
	err: Wuff_Err,
) {
	loca_size := len(loca_values)
	offset_size: int = index_format != 0 ? 4 : 2
	if (uint(loca_size) << 2) >> 2 != uint(loca_size) {
		return nil, 0, .Generic_Error
	}

	loca_content := make([dynamic]u8, 0, loca_size * offset_size, allocator)
	if index_format != 0 {
		for value in loca_values {
			// loca long version. The actual local offset is stored.
			buf_put_u32(&loca_content, value)
		}
	} else {
		for value in loca_values {
			// loca short version. The actual local offset divided by 2 is stored.
			// Right shift is a cheap divide by 2
			buf_put_u16(&loca_content, u16(value >> 1))
		}
	}

	checksum = compute_checksum(loca_content[:])

	return loca_content, checksum, nil
}
