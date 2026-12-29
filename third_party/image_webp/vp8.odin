package mln_third_party_image_webp

// Lossy images, a VP8 key frame: https://www.rfc-editor.org/rfc/rfc6386. The
// sections that comments name are of that document.

@(private = "file")
MAX_SEGMENTS :: 4
@(private = "file")
MAX_PARTITIONS :: 8

// How a macroblock is predicted, or its chroma, which is never `B`.
@(private)
Macroblock_Mode :: enum u8 {
	DC = 0, // From the mean of the row above and the column to the left.
	V  = 1, // Each row is the row above.
	H  = 2, // Each column is the column to the left.
	TM = 3, // Continues the gradients of both.
	B  = 4, // Each 4x4 block of luma has its own `Subblock_Mode`.
}

@(private)
Subblock_Mode :: enum u8 {
	DC = 0,
	TM = 1,
	VE = 2,
	HE = 3,
	LD = 4,
	RD = 5,
	VR = 6,
	VL = 7,
	HD = 8,
	HU = 9,
}

@(private = "file")
Macroblock :: struct {
	subblock_modes:   [16]Subblock_Mode, // Only for the luma mode `B`.
	luma_mode:        Macroblock_Mode,
	chroma_mode:      Macroblock_Mode,
	segment:          u8, // Below `MAX_SEGMENTS`.
	has_coefficients: bool,
}

// What a macroblock tells the ones below it and to its right.
@(private = "file")
Macroblock_Context :: struct {
	// Of the four blocks along the shared edge.
	subblock_modes: [4]Subblock_Mode,
	// 1 for each block there that had coefficients: of the luma's own block Y2,
	// then 4 of luma and 2 of each chroma plane.
	y2:             u8,
	luma:           [4]u8,
	blue, red:      [2]u8,
}

@(private = "file")
Quantizer :: struct {
	dc, ac: i32,
}

@(private = "file")
Segment :: struct {
	y2, luma, chroma: Quantizer,
	is_delta:         bool, // The two levels are added to the frame's.
	quantizer_level:  i32,
	filter_level:     i32,
}

// The kinds of coefficient blocks, in the order of their probabilities.
@(private)
Block_Kind :: enum {
	Luma_Without_DC, // Whose first coefficients are in the Y2 block.
	Y2,
	Chroma,
	Luma,
}

@(private = "file")
Vp8_Decoder :: struct {
	header:              Arithmetic_Decoder, // The first partition: headers and modes.
	partitions:          [MAX_PARTITIONS]Arithmetic_Decoder, // The coefficients, by rows in turn.
	partition_count:     int,
	frame:               Vp8_Frame,
	mb_wide, mb_high:    int, // The frame's size in macroblocks.
	segments_enabled:    bool,
	has_segment_map:     bool,
	segments:            [MAX_SEGMENTS]Segment, // The first is the frame's if they aren't enabled.
	segment_probs:       [MAX_SEGMENTS - 1]u8,
	filter_is_simple:    bool,
	filter_level:        i32,
	sharpness:           u8,
	filter_deltas:       bool,
	key_frame_delta:     i32,
	subblock_mode_delta: i32,
	token_probs:         Token_Probs,
	skip_prob:           Maybe(u8), // That a macroblock isn't marked as one without coefficients.
	above:               []Macroblock_Context, // Owned.
	left:                Macroblock_Context,
	macroblocks:         []Macroblock, // Owned.
}

// The coefficients of a macroblock's blocks, transformed: 16 of luma and 4 of
// each chroma plane.
@(private = "file")
Residual :: struct {
	blocks:  [24][16]i32,
	nonzero: [24]bool,
}

// Decodes the frame in `data`, whose size must be `width` and `height`.
// Returns memory from `allocator`; free it with `vp8_frame_destroy`.
@(private)
vp8_decode_frame :: proc(
	data: []u8,
	width, height: int,
	allocator := context.allocator,
) -> (
	frame: Vp8_Frame,
	err: Decoding_Error,
) {
	self := new(Vp8_Decoder, allocator)
	defer free(self, allocator)
	defer vp8_frame_destroy(&self.frame, allocator)
	defer delete(self.above, allocator)
	defer delete(self.macroblocks, allocator)

	first_partition_size, rest := vp8_read_frame_tag(data, width, height) or_return
	if len(rest) < first_partition_size {
		return {}, UNEXPECTED_EOF
	}
	self.header = arithmetic_decoder_make(rest[:first_partition_size])
	vp8_read_header(self, rest[first_partition_size:]) or_return

	self.mb_wide, self.mb_high = (width + 15) / 16, (height + 15) / 16
	mb_count := self.mb_wide * self.mb_high
	planes := make([]u8, mb_count * (256 + 64 + 64), allocator)
	self.frame = {
		width       = width,
		height      = height,
		luma_stride = self.mb_wide * 16,
		planes      = planes,
		luma        = planes[:mb_count * 256],
		blue        = planes[mb_count * 256:][:mb_count * 64],
		red         = planes[mb_count * (256 + 64):],
	}
	self.above = make([]Macroblock_Context, self.mb_wide, allocator)
	self.macroblocks = make([]Macroblock, mb_count, allocator)

	for mb_y in 0 ..< self.mb_high {
		partition := &self.partitions[mb_y % self.partition_count]
		self.left = {}
		for mb_x in 0 ..< self.mb_wide {
			mb := &self.macroblocks[mb_y * self.mb_wide + mb_x]
			is_skipped := vp8_read_macroblock_header(self, mb, mb_x) or_return
			residual: Residual = ---
			residual.nonzero = {}
			if is_skipped {
				vp8_skip_residual(self, mb^, mb_x)
			} else {
				vp8_read_residual(self, partition, mb, mb_x, &residual) or_return
			}
			vp8_predict_luma(self, mb^, mb_x, mb_y, &residual)
			vp8_predict_chroma(
				self.frame.blue,
				self.mb_wide,
				mb.chroma_mode,
				mb_x,
				mb_y,
				residual.blocks[16:20],
				residual.nonzero[16:20],
			)
			vp8_predict_chroma(
				self.frame.red,
				self.mb_wide,
				mb.chroma_mode,
				mb_x,
				mb_y,
				residual.blocks[20:],
				residual.nonzero[20:],
			)
		}
	}
	// Predictions are made from pixels that aren't filtered yet.
	for mb_y in 0 ..< self.mb_high {
		for mb_x in 0 ..< self.mb_wide {
			vp8_filter_macroblock(self, self.macroblocks[mb_y * self.mb_wide + mb_x], mb_x, mb_y)
		}
	}

	frame = self.frame
	self.frame = {}
	return frame, nil
}

// Reads what comes before the first partition: its size and the frame's.
@(private = "file")
vp8_read_frame_tag :: proc(
	data: []u8,
	width, height: int,
) -> (
	first_partition_size: int,
	rest: []u8,
	err: Decoding_Error,
) {
	r := Cursor {
		data = data,
	}
	stated_width, stated_height := cursor_vp8_size(&r) or_return
	if stated_width != width || stated_height != height {
		return 0, nil, INCONSISTENT_SIZES
	}
	tag := int(data[0]) | int(data[1]) << 8 | int(data[2]) << 16
	return tag >> 5, data[r.position:], nil
}

// Reads the frame's header (9.2 to 9.11), and finds the partitions, which
// `rest` has.
@(private = "file")
vp8_read_header :: proc(self: ^Vp8_Decoder, rest: []u8) -> Decoding_Error {
	r := &self.header
	color_space := arithmetic_decoder_read_literal(r, 1)
	_ = arithmetic_decoder_read_flag(r) // Whether the pixels need no clamping.
	if color_space != 0 {
		return invalid_color_space(color_space)
	}

	self.segments_enabled = arithmetic_decoder_read_flag(r)
	self.segment_probs = 255
	if self.segments_enabled {
		vp8_read_segments(self)
	}

	self.filter_is_simple = arithmetic_decoder_read_flag(r)
	self.filter_level = i32(arithmetic_decoder_read_literal(r, 6))
	self.sharpness = arithmetic_decoder_read_literal(r, 3)
	self.filter_deltas = arithmetic_decoder_read_flag(r)
	if self.filter_deltas && arithmetic_decoder_read_flag(r) {
		// By reference frame, of which a key frame is the first, and by mode, of
		// which `B` is the first.
		deltas: [8]i32
		for &delta in deltas {
			delta = arithmetic_decoder_read_optional_signed(r, 6)
		}
		self.key_frame_delta, self.subblock_mode_delta = deltas[0], deltas[4]
	}

	self.partition_count = 1 << arithmetic_decoder_read_literal(r, 2)
	if r.past_end {
		return CORRUPT_BITSTREAM
	}
	vp8_find_partitions(self, rest) or_return

	vp8_read_quantizers(self)
	_ = arithmetic_decoder_read_flag(r) // Whether later frames keep the probabilities.

	self.token_probs = DEFAULT_TOKEN_PROBS
	for &plane, i in self.token_probs {
		for &band, j in plane {
			for &probs, k in band {
				for &prob, t in probs {
					if arithmetic_decoder_read_bool(r, TOKEN_UPDATE_PROBS[i][j][k][t]) {
						prob = arithmetic_decoder_read_literal(r, 8)
					}
				}
			}
		}
	}
	if arithmetic_decoder_read_flag(r) {
		self.skip_prob = arithmetic_decoder_read_literal(r, 8)
	}
	return CORRUPT_BITSTREAM if r.past_end else nil
}

// 9.3
@(private = "file")
vp8_read_segments :: proc(self: ^Vp8_Decoder) {
	r := &self.header
	self.has_segment_map = arithmetic_decoder_read_flag(r)
	if has_levels := arithmetic_decoder_read_flag(r); has_levels {
		is_absolute := arithmetic_decoder_read_flag(r)
		for &segment in self.segments {
			segment.is_delta = !is_absolute
			segment.quantizer_level = arithmetic_decoder_read_optional_signed(r, 7)
		}
		for &segment in self.segments {
			segment.filter_level = arithmetic_decoder_read_optional_signed(r, 6)
		}
	}
	if self.has_segment_map {
		for &prob in self.segment_probs {
			if arithmetic_decoder_read_flag(r) {
				prob = arithmetic_decoder_read_literal(r, 8)
			}
		}
	}
}

// 9.5
@(private = "file")
vp8_find_partitions :: proc(self: ^Vp8_Decoder, data: []u8) -> Decoding_Error {
	last := self.partition_count - 1
	if len(data) < last * 3 {
		return UNEXPECTED_EOF
	}
	sizes, rest := data[:last * 3], data[last * 3:]
	for &partition, i in self.partitions[:last] {
		size := int(sizes[i * 3]) | int(sizes[i * 3 + 1]) << 8 | int(sizes[i * 3 + 2]) << 16
		if len(rest) < size {
			return UNEXPECTED_EOF
		}
		partition = arithmetic_decoder_make(rest[:size])
		rest = rest[size:]
	}
	self.partitions[last] = arithmetic_decoder_make(rest)
	return nil
}

// 9.6 and 14.1
@(private = "file")
vp8_read_quantizers :: proc(self: ^Vp8_Decoder) {
	dc :: proc(level: i32) -> i32 {
		return i32(DC_QUANTIZERS[clamp(level, 0, 127)])
	}
	ac :: proc(level: i32) -> i32 {
		return i32(AC_QUANTIZERS[clamp(level, 0, 127)])
	}

	r := &self.header
	frame_level := i32(arithmetic_decoder_read_literal(r, 7))
	luma_dc_delta := arithmetic_decoder_read_optional_signed(r, 4)
	y2_dc_delta := arithmetic_decoder_read_optional_signed(r, 4)
	y2_ac_delta := arithmetic_decoder_read_optional_signed(r, 4)
	chroma_dc_delta := arithmetic_decoder_read_optional_signed(r, 4)
	chroma_ac_delta := arithmetic_decoder_read_optional_signed(r, 4)
	for &segment in self.segments {
		level := frame_level
		if self.segments_enabled {
			level = segment.quantizer_level + (frame_level if segment.is_delta else 0)
		}
		segment.luma = {dc(level + luma_dc_delta), ac(level)}
		segment.y2 = {dc(level + y2_dc_delta) * 2, max(ac(level + y2_ac_delta) * 155 / 100, 8)}
		segment.chroma = {min(dc(level + chroma_dc_delta), 132), ac(level + chroma_ac_delta)}
	}
}

// Reads a macroblock's segment and modes (10 and 11).
@(private = "file")
vp8_read_macroblock_header :: proc(
	self: ^Vp8_Decoder,
	mb: ^Macroblock,
	mb_x: int,
) -> (
	is_skipped: bool,
	err: Decoding_Error,
) {
	r := &self.header
	if self.segments_enabled && self.has_segment_map {
		mb.segment = arithmetic_decoder_read_tree(r, &SEGMENT_TREE, &self.segment_probs)
	}
	if prob, ok := self.skip_prob.?; ok {
		is_skipped = arithmetic_decoder_read_bool(r, prob)
	}

	mb.luma_mode = Macroblock_Mode(arithmetic_decoder_read_tree(r, &LUMA_MODE_TREE, &LUMA_MODE_PROBS))
	above := &self.above[mb_x]
	switch mb.luma_mode {
	case .B:
		for y in 0 ..< 4 {
			for x in 0 ..< 4 {
				probs := &SUBBLOCK_MODE_PROBS[above.subblock_modes[x]][self.left.subblock_modes[y]]
				mode := Subblock_Mode(arithmetic_decoder_read_tree(r, &SUBBLOCK_MODE_TREE, probs))
				mb.subblock_modes[y * 4 + x] = mode
				above.subblock_modes[x] = mode
				self.left.subblock_modes[y] = mode
			}
		}
	case .DC, .V, .H, .TM:
		@(static, rodata) // The mode of a block that predicts the same way.
		as_subblock := [Macroblock_Mode]Subblock_Mode {
			.DC = .DC,
			.V  = .VE,
			.H  = .HE,
			.TM = .TM,
			.B  = .DC,
		}
		above.subblock_modes = as_subblock[mb.luma_mode]
		self.left.subblock_modes = as_subblock[mb.luma_mode]
	}
	mb.chroma_mode = Macroblock_Mode(arithmetic_decoder_read_tree(r, &CHROMA_MODE_TREE, &CHROMA_MODE_PROBS))
	return is_skipped, CORRUPT_BITSTREAM if r.past_end else nil
}

@(private = "file")
vp8_skip_residual :: proc(self: ^Vp8_Decoder, mb: Macroblock, mb_x: int) {
	for ctx in ([2]^Macroblock_Context{&self.above[mb_x], &self.left}) {
		ctx.luma, ctx.blue, ctx.red = 0, 0, 0
		// A macroblock without a Y2 block leaves its neighbors that of the last
		// one that had it.
		if mb.luma_mode != .B {
			ctx.y2 = 0
		}
	}
}

// Reads the coefficients of a macroblock (13) and transforms them.
@(private = "file")
vp8_read_residual :: proc(
	self: ^Vp8_Decoder,
	r: ^Arithmetic_Decoder,
	mb: ^Macroblock,
	mb_x: int,
	residual: ^Residual,
) -> Decoding_Error {
	above, left := &self.above[mb_x], &self.left
	segment := &self.segments[mb.segment]
	residual.blocks = 0

	luma_kind := Block_Kind.Luma
	if mb.luma_mode != .B {
		luma_kind = .Luma_Without_DC
		y2: [16]i32
		has_any := vp8_read_coefficients(r, &y2, &self.token_probs[.Y2], 0, above.y2 + left.y2, segment.y2)
		above.y2, left.y2 = u8(has_any), u8(has_any)
		iwht4x4(&y2)
		for dc, i in y2 {
			residual.blocks[i][0] = dc
		}
	}

	read_blocks :: proc(
		r: ^Arithmetic_Decoder,
		blocks: [][16]i32,
		nonzero: []bool,
		above, left: []u8,
		probs: ^[8][3][TOKEN_PROB_COUNT]u8,
		first: int,
		quantizer: Quantizer,
	) -> (
		any_nonzero: bool,
	) {
		for &l, y in left {
			for &a, x in above {
				i := y * len(above) + x
				block := &blocks[i]
				has_any := vp8_read_coefficients(r, block, probs, first, a + l, quantizer)
				a, l = u8(has_any), u8(has_any)
				if has_any || block[0] != 0 {
					idct4x4(block)
					nonzero[i] = true
					any_nonzero = true
				}
			}
		}
		return any_nonzero
	}

	luma_probs := &self.token_probs[luma_kind]
	first := 1 if luma_kind == .Luma_Without_DC else 0
	has_luma := read_blocks(
		r,
		residual.blocks[:16],
		residual.nonzero[:16],
		above.luma[:],
		left.luma[:],
		luma_probs,
		first,
		segment.luma,
	)
	chroma_probs := &self.token_probs[.Chroma]
	has_blue := read_blocks(
		r,
		residual.blocks[16:20],
		residual.nonzero[16:20],
		above.blue[:],
		left.blue[:],
		chroma_probs,
		0,
		segment.chroma,
	)
	has_red := read_blocks(
		r,
		residual.blocks[20:],
		residual.nonzero[20:],
		above.red[:],
		left.red[:],
		chroma_probs,
		0,
		segment.chroma,
	)
	mb.has_coefficients = has_luma || has_blue || has_red
	return CORRUPT_BITSTREAM if r.past_end else nil
}

// Reads the coefficients of a block from the one with index `first` on, and
// returns whether it had any, zeros included. `complexity`, 0 to 2, is how many
// of the blocks above and to the left had some.
@(private = "file")
vp8_read_coefficients :: proc(
	decoder: ^Arithmetic_Decoder,
	block: ^[16]i32,
	probs: ^[8][3][TOKEN_PROB_COUNT]u8,
	first: int,
	complexity: u8,
	quantizer: Quantizer,
) -> (
	has_any: bool,
) {
	// A copy that stays in registers.
	r := decoder^
	defer decoder^ = r
	complexity := complexity
	after_zero := false // The block doesn't end after a zero, and no bit says so.
	for i in first ..< 16 {
		p := &probs[COEFFICIENT_BANDS[i]][complexity]
		if !after_zero && !arithmetic_decoder_read_bool(&r, p[0]) {
			break
		}
		has_any = true
		if !arithmetic_decoder_read_bool(&r, p[1]) {
			after_zero = true
			complexity = 0
			continue
		}
		after_zero = false

		value := i32(1)
		complexity = 1
		if arithmetic_decoder_read_bool(&r, p[2]) {
			complexity = 2
			value = vp8_read_large_coefficient(&r, p)
		}
		if arithmetic_decoder_read_sign(&r) {
			value = -value
		}
		block[ZIGZAG[i]] = value * (quantizer.dc if i == 0 else quantizer.ac)
	}
	return has_any
}

// Reads the rest of a coefficient of 2 or more.
@(private = "file")
vp8_read_large_coefficient :: #force_inline proc(r: ^Arithmetic_Decoder, p: ^[TOKEN_PROB_COUNT]u8) -> i32 {
	if !arithmetic_decoder_read_bool(r, p[3]) {
		if !arithmetic_decoder_read_bool(r, p[4]) {
			return 2
		}
		return 3 + i32(arithmetic_decoder_read_bool(r, p[5]))
	}
	category: int
	if !arithmetic_decoder_read_bool(r, p[6]) {
		category = int(arithmetic_decoder_read_bool(r, p[7]))
	} else if !arithmetic_decoder_read_bool(r, p[8]) {
		category = 2 + int(arithmetic_decoder_read_bool(r, p[9]))
	} else {
		category = 4 + int(arithmetic_decoder_read_bool(r, p[10]))
	}
	extra := i32(0)
	for prob in LARGE_COEFFICIENT_PROBS[category] {
		if prob == 0 {
			break
		}
		extra = extra << 1 | i32(arithmetic_decoder_read_bool(r, prob))
	}
	return LARGE_COEFFICIENT_BASES[category] + extra
}

// Predicts the luma of a macroblock and adds the residual (12.2 and 12.3).
@(private = "file")
vp8_predict_luma :: proc(self: ^Vp8_Decoder, mb: Macroblock, mb_x, mb_y: int, residual: ^Residual) {
	// The macroblock below a row and beside a column of the pixels around it,
	// with four more above to the right.
	STRIDE :: 1 + 16 + 4
	ws: [STRIDE * (1 + 16)]u8 = ---
	plane, stride := self.frame.luma, self.frame.luma_stride
	at := (mb_y * stride + mb_x) * 16
	gather_borders(ws[:], STRIDE, 16, plane, stride, at, mb_x > 0, mb_y > 0)

	if mb.luma_mode != .B {
		predict_macroblock(ws[:], STRIDE, 16, mb.luma_mode, mb_x > 0, mb_y > 0)
		for &block, i in residual.blocks[:16] {
			if residual.nonzero[i] {
				add_residual(ws[:], STRIDE, 1 + i % 4 * 4, 1 + i / 4 * 4, &block)
			}
		}
	} else {
		above_right: [4]u8 = 127
		if mb_y > 0 {
			if mb_x == self.mb_wide - 1 {
				above_right = ws[16]
			} else {
				copy(above_right[:], plane[at - stride + 16:][:4])
			}
		}
		// The blocks of the lower rows have the same four pixels there.
		for y in 0 ..< 4 {
			copy(ws[y * 4 * STRIDE + 17:][:4], above_right[:])
		}
		for mode, i in mb.subblock_modes {
			x, y := 1 + i % 4 * 4, 1 + i / 4 * 4
			predict_subblock(ws[:], STRIDE, x, y, mode)
			if residual.nonzero[i] {
				add_residual(ws[:], STRIDE, x, y, &residual.blocks[i])
			}
		}
	}

	for y in 0 ..< 16 {
		copy(plane[at + y * stride:][:16], ws[(1 + y) * STRIDE + 1:][:16])
	}
}

// Predicts one chroma plane of a macroblock and adds the residual.
@(private = "file")
vp8_predict_chroma :: proc(
	plane: []u8,
	mb_wide: int,
	mode: Macroblock_Mode,
	mb_x, mb_y: int,
	blocks: [][16]i32,
	nonzero: []bool,
) {
	STRIDE :: 1 + 8
	ws: [STRIDE * (1 + 8)]u8 = ---
	stride := mb_wide * 8
	at := (mb_y * stride + mb_x) * 8
	gather_borders(ws[:], STRIDE, 8, plane, stride, at, mb_x > 0, mb_y > 0)
	predict_macroblock(ws[:], STRIDE, 8, mode, mb_x > 0, mb_y > 0)
	for &block, i in blocks {
		if nonzero[i] {
			add_residual(ws[:], STRIDE, 1 + i % 2 * 4, 1 + i / 2 * 4, &block)
		}
	}
	for y in 0 ..< 8 {
		copy(plane[at + y * stride:][:8], ws[(1 + y) * STRIDE + 1:][:8])
	}
}

// Filters the edges of a macroblock, the outer ones only above and to the left
// (15).
@(private = "file")
vp8_filter_macroblock :: proc(self: ^Vp8_Decoder, mb: Macroblock, mb_x, mb_y: int) {
	strength, ok := vp8_filter_strength(self, mb)
	if !ok {
		return
	}
	filter_subblocks := mb.luma_mode == .B || mb.has_coefficients
	stride := self.frame.luma_stride
	at := (mb_y * stride + mb_x) * 16

	if self.filter_is_simple {
		if mb_x > 0 {
			filter_edge_simple(self.frame.luma, at, 1, stride, 16, strength.macroblock_limit)
		}
		if filter_subblocks {
			for x := 4; x < 16; x += 4 {
				filter_edge_simple(self.frame.luma, at + x, 1, stride, 16, strength.subblock_limit)
			}
		}
		if mb_y > 0 {
			filter_edge_simple(self.frame.luma, at, stride, 1, 16, strength.macroblock_limit)
		}
		if filter_subblocks {
			for y := 4; y < 16; y += 4 {
				filter_edge_simple(self.frame.luma, at + y * stride, stride, 1, 16, strength.subblock_limit)
			}
		}
		return
	}

	filter_plane :: proc(
		plane: []u8,
		at, stride, size: int,
		strength: Filter_Strength,
		has_left, has_above, filter_subblocks: bool,
	) {
		if has_left {
			filter_edge(plane, at, 1, stride, size, strength, true)
		}
		if filter_subblocks {
			for x := 4; x < size; x += 4 {
				filter_edge(plane, at + x, 1, stride, size, strength, false)
			}
		}
		if has_above {
			filter_edge(plane, at, stride, 1, size, strength, true)
		}
		if filter_subblocks {
			for y := 4; y < size; y += 4 {
				filter_edge(plane, at + y * stride, stride, 1, size, strength, false)
			}
		}
	}
	filter_plane(self.frame.luma, at, stride, 16, strength, mb_x > 0, mb_y > 0, filter_subblocks)
	chroma_stride := stride / 2
	chroma_at := (mb_y * chroma_stride + mb_x) * 8
	filter_plane(self.frame.blue, chroma_at, chroma_stride, 8, strength, mb_x > 0, mb_y > 0, filter_subblocks)
	filter_plane(self.frame.red, chroma_at, chroma_stride, 8, strength, mb_x > 0, mb_y > 0, filter_subblocks)
}

// How strongly a macroblock is filtered, or false if it isn't (9.6 and 15.2).
@(private = "file")
vp8_filter_strength :: proc(self: ^Vp8_Decoder, mb: Macroblock) -> (strength: Filter_Strength, ok: bool) {
	level := self.filter_level
	if level == 0 {
		return {}, false
	}
	if self.segments_enabled {
		segment := &self.segments[mb.segment]
		level = segment.filter_level + (level if segment.is_delta else 0)
	}
	level = clamp(level, 0, 63)
	if self.filter_deltas {
		level += self.key_frame_delta
		if mb.luma_mode == .B {
			level += self.subblock_mode_delta
		}
		level = clamp(level, 0, 63)
	}
	if level == 0 {
		return {}, false
	}

	interior_limit := u8(level)
	if self.sharpness > 0 {
		interior_limit = min(interior_limit >> (2 if self.sharpness > 4 else 1), 9 - self.sharpness)
	}
	interior_limit = max(interior_limit, 1)
	return {
			macroblock_limit = u8(level + 2) * 2 + interior_limit,
			subblock_limit = u8(level) * 2 + interior_limit,
			interior_limit = interior_limit,
			hev_threshold = 2 if level >= 40 else 1 if level >= 15 else 0,
		},
		true
}
