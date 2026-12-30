package mln_third_party_harfrust

// Building and applying the positioning subtables of ot_lookup_gpos.odin.
//
// Each kind serves the original format and its extended counterpart, which
// differ only in the widths of glyph IDs, counts and offsets. A subtable
// borrows from the font its table was read from. `ok` of an `_apply` is false
// if the subtable did not apply.

import "base:intrinsics"
import "core:container/small_array"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Adds `record` to the position of glyph `idx`, returning whether it
// changed anything. A truncated record changes nothing.
@(private = "file")
apply_value :: #force_inline proc(ctx: ^Apply_Context, idx: int, record: ^read_fonts.Value_Record) -> bool {
	bytes_ := read_fonts.value_record_bytes(record^) or_return
	// Most kerning adjusts only the advance.
	if record.format == {.X_Advance} {
		if len(bytes_) != 2 {
			return false
		}
		value := i16be_at(bytes_, 0)
		if !direction_is_horizontal(ctx.buffer.direction) {
			return false
		}
		x_advance := scale_scale_x(&ctx.scale, i32(value))
		if idx >= len(ctx.buffer.pos) {
			return false
		}
		pos := &ctx.buffer.pos[idx]
		pos.x_advance = intrinsics.saturating_add(pos.x_advance, x_advance)
		return value != 0
	}
	return apply_value_fields(ctx, idx, bytes_, record.format, read_fonts.value_record_offset_data(record^))
}

// The big-endian `i16` at `pos`, which the caller has checked is in bounds.
@(private = "file")
i16be_at :: #force_inline proc(bytes_: []u8, pos: int) -> i16 {
	return i16(u16(bytes_[pos]) << 8 | u16(bytes_[pos + 1]))
}

// The fields of a value record, read in turn, and what resolving their device
// offsets needs.
@(private = "file")
Value_Fields :: struct {
	// The fields left. Borrowed from the font.
	bytes:  []u8,
	// Whether a value read so far changes anything.
	worked: bool,
	// What device offsets are relative to.
	base:   read_fonts.Font_Data,
	ot:     ^Ot_Data, // Borrowed: valid for the record.
	buffer: ^Buffer, // Borrowed: valid for the record. Its operations pay for the deltas.
}

// The next field, or 0 past the last.
@(private = "file")
value_fields_next :: proc(self: ^Value_Fields) -> i16 {
	if len(self.bytes) < 2 {
		return 0
	}
	defer self.bytes = self.bytes[2:]
	return i16be_at(self.bytes, 0)
}

// Reads the next value, which counts only if it applies in this
// direction.
@(private = "file")
value_fields_value :: proc(self: ^Value_Fields, applies: bool) -> (value: i32, ok: bool) {
	field := value_fields_next(self)
	self.worked ||= applies && field != 0
	return i32(field), applies
}

// Reads the next device offset and resolves its delta, if it applies in
// this direction. Only variation indices contribute; device tables are
// for hinting, which shaping doesn't do. A delta that the operation
// budget can no longer pay for fails shaping and is left out.
@(private = "file")
value_fields_delta :: proc(self: ^Value_Fields, applies: bool) -> (value: f32, ok: bool) {
	device := int(u16(value_fields_next(self)))
	if !applies {
		return 0, false
	}
	VARIATION_INDEX_FORMAT :: 0x8000
	if device == 0 {
		return 0, true
	}
	format, format_err := read_fonts.font_data_read_at(self.base, u16, device + 4)
	if format_err != nil || format != VARIATION_INDEX_FORMAT {
		return 0, true
	}
	outer, outer_err := read_fonts.font_data_read_at(self.base, u16, device)
	if outer_err != nil {
		return 0, false
	}
	inner, inner_err := read_fonts.font_data_read_at(self.base, u16, device + 2)
	if inner_err != nil {
		return 0, false
	}
	// Keep the delta fractional so it is rounded once, when scaled.
	value, ok = ot_data_compute_delta(
		self.ot,
		read_fonts.Delta_Set_Index{outer = outer, inner = inner},
		&self.buffer.max_ops,
	)
	if !ok {
		self.buffer.successful = false
		return 0, false
	}
	self.worked ||= value != 0
	return value, true
}

// Applies a value record of any format. Device offsets in it are relative
// to `base`.
@(private = "file")
apply_value_fields :: #force_no_inline proc(
	ctx: ^Apply_Context,
	idx: int,
	bytes_: []u8,
	format: read_fonts.Value_Format,
	base: read_fonts.Font_Data,
) -> bool {
	scale := &ctx.scale
	is_horizontal := direction_is_horizontal(ctx.buffer.direction)
	if idx >= len(ctx.buffer.pos) {
		return false
	}
	pos := &ctx.buffer.pos[idx]
	fields := Value_Fields {
		bytes = bytes_,
		base  = base,
	}
	if .X_Placement in format {
		if value, ok := value_fields_value(&fields, true); ok {
			pos.x_offset = intrinsics.saturating_add(pos.x_offset, scale_scale_x(scale, value))
		}
	}
	if .Y_Placement in format {
		if value, ok := value_fields_value(&fields, true); ok {
			pos.y_offset = intrinsics.saturating_add(pos.y_offset, scale_scale_y(scale, value))
		}
	}
	if .X_Advance in format {
		if value, ok := value_fields_value(&fields, is_horizontal); ok {
			pos.x_advance = intrinsics.saturating_add(pos.x_advance, scale_scale_x(scale, value))
		}
	}
	if .Y_Advance in format {
		if value, ok := value_fields_value(&fields, !is_horizontal); ok {
			pos.y_advance = intrinsics.saturating_sub(pos.y_advance, scale_scale_y(scale, value))
		}
	}
	if format & read_fonts.VALUE_FORMAT_ANY_DEVICE_OR_VARIDX == {} {
		return fields.worked
	}
	if ctx.layout.ot.var_store == nil {
		return fields.worked
	}
	fields.ot = ctx.layout.ot
	fields.buffer = ctx.buffer
	if .X_Placement_Device in format {
		if value, ok := value_fields_delta(&fields, true); ok {
			pos.x_offset = intrinsics.saturating_add(pos.x_offset, scale_x_f(scale, value))
		}
	}
	if .Y_Placement_Device in format {
		if value, ok := value_fields_delta(&fields, true); ok {
			pos.y_offset = intrinsics.saturating_add(pos.y_offset, scale_y_f(scale, value))
		}
	}
	if .X_Advance_Device in format {
		if value, ok := value_fields_delta(&fields, is_horizontal); ok {
			pos.x_advance = intrinsics.saturating_add(pos.x_advance, scale_x_f(scale, value))
		}
	}
	if .Y_Advance_Device in format {
		if value, ok := value_fields_delta(&fields, !is_horizontal); ok {
			pos.y_advance = intrinsics.saturating_sub(pos.y_advance, scale_y_f(scale, value))
		}
	}
	return fields.worked
}

@(private)
single_pos1_make :: proc(table: ^read_fonts.Single_Pos_Format1) -> (value: Single_Pos1, ok: bool) {
	return Single_Pos1 {
			value = read_fonts.value_record_make(
				read_fonts.single_pos_format1_offset_data(table),
				read_fonts.single_pos_format1_value_record_byte_range(table).start,
				read_fonts.single_pos_format1_value_format(table),
			),
		},
		true
}

@(private)
single_pos1_make_wide :: proc(table: ^read_fonts.Single_Pos_Format3) -> (value: Single_Pos1, ok: bool) {
	return Single_Pos1 {
			value = read_fonts.value_record_make(
				read_fonts.single_pos_format3_offset_data(table),
				read_fonts.single_pos_format3_value_record_byte_range(table).start,
				read_fonts.single_pos_format3_value_format(table),
			),
		},
		true
}

@(private)
single_pos1_apply :: proc(self: ^Single_Pos1, ctx: ^Apply_Context, _index: u32) -> (ok: bool) {
	apply_value(ctx, ctx.buffer.idx, &self.value)
	ctx.buffer.idx += 1
	return true
}

// impl(SubtableDigests)
@(private)
single_pos1_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Single_Pos1 {
	return false
}

// impl(SubtableDigests)
@(private)
single_pos1_digest_second :: proc(self: ^Single_Pos1, _budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	return SET_DIGEST_FULL, .None
}

// impl(SubtableDigests)
@(private)
single_pos1_cache_cost :: proc(self: ^Single_Pos1) -> u32 {
	return 0
}

@(private)
single_pos2_make :: proc(table: ^read_fonts.Single_Pos_Format2) -> (value: Single_Pos2, ok: bool) {
	return Single_Pos2 {
			values = read_fonts.value_record_make(
				read_fonts.single_pos_format2_offset_data(table),
				read_fonts.single_pos_format2_value_records_byte_range(table).start,
				read_fonts.single_pos_format2_value_format(table),
			),
			count = u32(read_fonts.single_pos_format2_value_count(table)),
		},
		true
}

@(private)
single_pos2_make_wide :: proc(table: ^read_fonts.Single_Pos_Format4) -> (value: Single_Pos2, ok: bool) {
	return Single_Pos2 {
			values = read_fonts.value_record_make(
				read_fonts.single_pos_format4_offset_data(table),
				read_fonts.single_pos_format4_value_records_byte_range(table).start,
				read_fonts.single_pos_format4_value_format(table),
			),
			count = font_types.uint24_to_u32(read_fonts.single_pos_format4_value_count(table)),
		},
		true
}

@(private)
single_pos2_apply :: proc(self: ^Single_Pos2, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
	// A glyph covered past the end of the values has none.
	if index >= self.count {
		return false
	}
	values := self.values
	value := read_fonts.value_record_make(
		read_fonts.value_record_offset_data(values),
		int(values.offset) + read_fonts.value_record_byte_len(values) * int(index),
		values.format,
	)
	apply_value(ctx, ctx.buffer.idx, &value)
	ctx.buffer.idx += 1
	return true
}

// impl(SubtableDigests)
@(private)
single_pos2_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Single_Pos2 {
	return false
}

// impl(SubtableDigests)
@(private)
single_pos2_digest_second :: proc(self: ^Single_Pos2, _budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	return SET_DIGEST_FULL, .None
}

// impl(SubtableDigests)
@(private)
single_pos2_cache_cost :: proc(self: ^Single_Pos2) -> u32 {
	return 0
}

// Returns the second glyph's index in the buffer, the index to resume
// from after the pair, and the glyph, searching the first time. Without
// one, marks the buffer unsafe to concatenate as far as the search went.
@(private = "file")
second_glyph_get :: #force_inline proc(
	self: ^Second_Glyph,
	ctx: ^Apply_Context,
) -> (
	second_index: int,
	buf_idx: int,
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	if self^ == nil {
		self^ = second_glyph_search(ctx)
	}
	return second_glyph_resolve(self^, ctx)
}

// The second glyph, if the search found one.
@(private = "file")
second_glyph_resolve :: #force_inline proc(
	self: Second_Glyph,
	ctx: ^Apply_Context,
) -> (
	second_index: int,
	buf_idx: int,
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	switch second in self {
	case Second_Glyph_Found:
		return second.index, second.buf_idx, second.glyph, true
	case Second_Glyph_Missing:
		buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, second.unsafe_to)
	case Second_Glyph_Failed:
	}
	return
}

@(private = "file")
second_glyph_search :: #force_inline proc(ctx: ^Apply_Context) -> Second_Glyph {
	iter := skipping_iterator_make(ctx, false)
	if !skipping_iterator_reset(&iter, iter.buffer.idx) {
		buffer_index_failed(iter.buffer)
	}
	unsafe_to := 0
	if !skipping_iterator_next(&iter, &unsafe_to) {
		return Second_Glyph_Missing{unsafe_to = unsafe_to}
	}
	index := iter.buf_idx
	buf_idx := iter.buf_idx
	if index >= len(iter.buffer.info) {
		return Second_Glyph_Failed{}
	}
	return Second_Glyph_Found{index = index, buf_idx = buf_idx, glyph = glyph_info_as_glyph(&iter.buffer.info[index])}
}

// Applies the two value records of a pair at `second_index`, then moves
// past the pair.
@(private = "file")
apply_pair :: #force_inline proc(
	ctx: ^Apply_Context,
	second_index: int,
	buf_idx: int,
	value1: ^read_fonts.Value_Record,
	value2: ^read_fonts.Value_Record,
) -> (
	ok: bool,
) {
	buf_idx := buf_idx
	has_value2 := !read_fonts.value_record_is_empty(value2^)
	worked1 := !read_fonts.value_record_is_empty(value1^) && apply_value(ctx, ctx.buffer.idx, value1)
	worked2 := has_value2 && apply_value(ctx, second_index, value2)
	if worked1 || worked2 {
		buffer_unsafe_to_break(ctx.buffer, ctx.buffer.idx, second_index + 1)
	} else {
		// Even a zero-valued record is a hazard: a different second glyph
		// could select a non-zero one.
		buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, second_index + 1)
	}
	if has_value2 {
		buf_idx += 1
		// https://github.com/harfbuzz/harfbuzz/issues/3824
		// https://github.com/harfbuzz/harfbuzz/issues/3888#issuecomment-1326781116
		buffer_unsafe_to_break(ctx.buffer, ctx.buffer.idx, buf_idx + 1)
	}
	ctx.buffer.idx = buf_idx
	return true
}

// Returns memory from `allocator`; free it with `pair_pos1_destroy`.
@(private)
pair_pos1_make :: proc(
	table: ^read_fonts.Pair_Pos_Format1,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Pair_Pos1,
	err: Exhausted,
) {
	range := read_fonts.pair_pos_format1_pair_set_offsets_byte_range(table)
	return pair_pos1_from_parts(
		offsets_make(read_fonts.pair_pos_format1_offset_data(table), range, GPOS_NARROW),
		read_fonts.pair_pos_format1_value_format1(table),
		read_fonts.pair_pos_format1_value_format2(table),
		GPOS_NARROW,
		budget,
		allocator,
	)
}

// As `pair_pos1_make`.
@(private)
pair_pos1_make_wide :: proc(
	table: ^read_fonts.Pair_Pos_Format3,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Pair_Pos1,
	err: Exhausted,
) {
	range := read_fonts.pair_pos_format3_pair_set_offsets_byte_range(table)
	return pair_pos1_from_parts(
		offsets_make(read_fonts.pair_pos_format3_offset_data(table), range, GPOS_WIDE),
		read_fonts.pair_pos_format3_value_format1(table),
		read_fonts.pair_pos_format3_value_format2(table),
		GPOS_WIDE,
		budget,
		allocator,
	)
}

@(private = "file")
pair_pos1_from_parts :: proc(
	pair_sets: Offsets,
	format1: read_fonts.Value_Format,
	format2: read_fonts.Value_Format,
	width: int,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Pair_Pos1,
	err: Exhausted,
) {
	pair_sets := pair_sets
	record_len :=
		width + read_fonts.value_format_record_byte_len(format1) + read_fonts.value_format_record_byte_len(format2)
	count := offsets_len(&pair_sets)
	budget_work(budget, count) or_return
	budget_alloc(budget, Set_Digest, count) or_return
	digests := make([]Set_Digest, count, allocator)
	defer if err != .None {
		delete(digests, allocator)
	}
	for &digest, index in digests {
		data, present := offsets_data(&pair_sets, index)
		if !present {
			digest = SET_DIGEST_FULL
			continue
		}
		digest = pair_set_digest(data, width, record_len, budget) or_return
	}
	return Pair_Pos1 {
			pair_sets = pair_sets,
			pair_set_digests = digests,
			format1 = format1,
			format2 = format2,
			width = u8(width),
		},
		.None
}

// Applies, sharing the search for the second glyph with the lookup's
// other subtables.
@(private)
pair_pos1_apply :: #force_inline proc(
	self: ^Pair_Pos1,
	ctx: ^Apply_Context,
	index: u32,
	second: ^Second_Glyph,
) -> (
	ok: bool,
) {
	index := int(index)
	second_index, buf_idx, second_glyph := second_glyph_get(second, ctx) or_return
	wanted := u32(second_glyph)
	if index < len(self.pair_set_digests) && !set_digest_may_have(&self.pair_set_digests[index], wanted) {
		buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, second_index + 1)
		return false
	}

	// Binary search the pair set's records, which start with the second
	// glyph, directly in the bytes.
	data := offsets_data(&self.pair_sets, index) or_return
	bytes_ := data.bytes
	width := int(self.width)
	format1_len := read_fonts.value_format_record_byte_len(self.format1)
	record_len := width + format1_len + read_fonts.value_format_record_byte_len(self.format2)
	if len(bytes_) < width {
		return false
	}
	lo, hi := 0, int(read_uint(bytes_, 0, width))
	for lo < hi {
		// The bounds are at most 24-bit, so the plain midpoint can't
		// overflow.
		mid := (lo + hi) / 2
		offset := width + mid * record_len
		if offset + width > len(bytes_) {
			return false
		}
		glyph := read_uint(bytes_, offset, width)
		if glyph < wanted {
			lo = mid + 1
		} else if glyph > wanted {
			hi = mid
		} else {
			value1 := read_fonts.value_record_make(data, offset + width, self.format1)
			value2 := read_fonts.value_record_make(data, offset + width + format1_len, self.format2)
			return apply_pair(ctx, second_index, buf_idx, &value1, &value2)
		}
	}
	// The same hazard the digest reports, found the long way.
	buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, second_index + 1)
	return false
}

// impl(SubtableDigests)
@(private)
pair_pos1_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Pair_Pos1 {
	return true
}

// impl(SubtableDigests)
@(private)
pair_pos1_digest_second :: proc(self: ^Pair_Pos1, budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	budget_work(budget, len(self.pair_set_digests)) or_return
	for &pair_set in self.pair_set_digests {
		set_digest_union(&digest, &pair_set)
	}
	return digest, .None
}

// impl(SubtableDigests)
@(private)
pair_pos1_cache_cost :: proc(self: ^Pair_Pos1) -> u32 {
	return 0
}

// The second glyphs of a pair set whose count and glyphs are `width` bytes,
// or a full digest if it is truncated.
@(private = "file")
pair_set_digest :: proc(
	data: read_fonts.Font_Data,
	width: int,
	record_len: int,
	budget: ^Budget,
) -> (
	digest: Set_Digest,
	err: Exhausted,
) {
	bytes_ := data.bytes
	if len(bytes_) < width {
		return SET_DIGEST_FULL, .None
	}
	count := int(read_uint(bytes_, 0, width))
	size, size_overflow := intrinsics.overflow_mul(count, record_len)
	end, end_overflow := intrinsics.overflow_add(size, width)
	if size_overflow || end_overflow || end > len(bytes_) {
		return SET_DIGEST_FULL, .None
	}
	budget_work(budget, count) or_return
	for index in 0 ..< count {
		set_digest_add(&digest, read_uint(bytes_, width + index * record_len, width))
	}
	return digest, .None
}

@(private)
class_pairs_make :: proc(table: ^read_fonts.Pair_Pos_Format2) -> Class_Pairs {
	return class_pairs_from_parts(
		class_def_make(read_fonts.pair_pos_format2_class_def1(table)),
		class_def_make(read_fonts.pair_pos_format2_class_def2(table)),
		read_fonts.pair_pos_format2_class_value_records(table),
		read_fonts.pair_pos_format2_offset_data(table),
		read_fonts.pair_pos_format2_class2_count_byte_range(table).end,
		{read_fonts.pair_pos_format2_value_format1(table), read_fonts.pair_pos_format2_value_format2(table)},
		{read_fonts.pair_pos_format2_class1_count(table), read_fonts.pair_pos_format2_class2_count(table)},
	)
}

@(private)
class_pairs_make_wide :: proc(table: ^read_fonts.Pair_Pos_Format4) -> Class_Pairs {
	return class_pairs_from_parts(
		class_def_make(read_fonts.pair_pos_format4_class_def1(table)),
		class_def_make(read_fonts.pair_pos_format4_class_def2(table)),
		read_fonts.pair_pos_format4_class_value_records(table),
		read_fonts.pair_pos_format4_offset_data(table),
		read_fonts.pair_pos_format4_class2_count_byte_range(table).end,
		{read_fonts.pair_pos_format4_value_format1(table), read_fonts.pair_pos_format4_value_format2(table)},
		{read_fonts.pair_pos_format4_class1_count(table), read_fonts.pair_pos_format4_class2_count(table)},
	)
}

@(private = "file")
class_pairs_from_parts :: proc(
	class_def1: Class_Def,
	class_def2: Class_Def,
	records: read_fonts.Class_Value_Records,
	data: read_fonts.Font_Data,
	matrix_start: int,
	formats: [2]read_fonts.Value_Format,
	class_counts: [2]u16,
) -> Class_Pairs {
	return Class_Pairs {
		class_def1 = class_def1,
		class_def2 = class_def2,
		records = records,
		matrix_ = class_matrix_range(
			len(data.bytes),
			matrix_start,
			read_fonts.value_format_record_byte_len(formats[0]) + read_fonts.value_format_record_byte_len(formats[1]),
			class_counts[0],
			class_counts[1],
		),
		data = data,
		format1 = formats[0],
		format2 = formats[1],
		class1_count = class_counts[0],
		class2_count = class_counts[1],
	}
}

// `caches` is nil if `with_caches` is false. Returns memory from `allocator`.
@(private = "file")
pair_caches :: proc(
	with_caches: bool,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	caches: ^Pair_Pos2_Caches,
	err: Exhausted,
) {
	if !with_caches {
		return nil, .None
	}
	budget_alloc(budget, Pair_Pos2_Caches, 1) or_return
	caches = new(Pair_Pos2_Caches, allocator)
	caches.class1 = cache_make(16, 8, 256, u16)
	caches.class2 = cache_make(16, 8, 256, u16)
	return caches, .None
}

// The classes of the first and second glyph of a pair.
@(private = "file")
pair_classes :: #force_inline proc(
	class_def1: ^Class_Def,
	class_def2: ^Class_Def,
	caches: ^Pair_Pos2_Caches,
	first: font_types.Glyph_Id,
	second: font_types.Glyph_Id,
) -> (
	class1: u32,
	class2: u32,
) {
	if caches != nil {
		return glyph_class_cached(
			class_def1,
			first,
			&caches.class1,
		), glyph_class_cached(class_def2, second, &caches.class2)
	}
	return class_def_get(class_def1, first), class_def_get(class_def2, second)
}

// `ok` is false if the matrix does not fit in the subtable. Returns memory from
// `allocator`; free it with `pair_pos2_destroy`.
@(private)
pair_pos2_make :: proc(
	pairs: ^Class_Pairs,
	with_caches: bool,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Pair_Pos2,
	ok: bool,
	err: Exhausted,
) {
	if pairs.matrix_ == nil {
		return {}, false, .None
	}
	return Pair_Pos2 {
			class_def1 = pairs.class_def1,
			class_def2 = pairs.class_def2,
			caches = pair_caches(with_caches, budget, allocator) or_return,
			records = pairs.records,
		},
		true,
		.None
}

// Applies, sharing the search for the second glyph with the lookup's
// other subtables.
@(private)
pair_pos2_apply :: #force_inline proc(
	self: ^Pair_Pos2,
	ctx: ^Apply_Context,
	_index: u32,
	second: ^Second_Glyph,
) -> (
	ok: bool,
) {
	first := buffer_cur(ctx.buffer, 0)
	if first == nil {
		return false
	}
	first_glyph := glyph_info_as_glyph(first)
	second_index, buf_idx, second_glyph := second_glyph_get(second, ctx) or_return
	class1, class2 := pair_classes(&self.class_def1, &self.class_def2, self.caches, first_glyph, second_glyph)
	// Classes past 16 bits are outside any matrix.
	values: [2]read_fonts.Value_Record
	found := false
	if (class1 | class2) >> 16 == 0 {
		values, found = read_fonts.class_value_records_get(self.records, u16(class1), u16(class2))
	}
	if !found {
		// A class outside the matrix matches nothing, as in HarfBuzz.
		buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, second_index + 1)
		return false
	}
	return apply_pair(ctx, second_index, buf_idx, &values[0], &values[1])
}

// impl(SubtableDigests)
@(private)
pair_pos2_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Pair_Pos2 {
	return true
}

// impl(SubtableDigests)
@(private)
pair_pos2_digest_second :: proc(self: ^Pair_Pos2, _budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	return SET_DIGEST_FULL, .None
}

// impl(SubtableDigests)
@(private)
pair_pos2_cache_cost :: proc(self: ^Pair_Pos2) -> u32 {
	return 0
}

// The byte range of a class pair subtable's value matrix, or nil if it
// does not fit in the subtable's `len_` bytes.
//
// The extent is checked here because the generated range helpers add the
// matrix size to its start unchecked, which overflows on 32-bit targets.
@(private = "file")
class_matrix_range :: proc(
	len_: int,
	start: int,
	record_len: int,
	class1_count: u16,
	class2_count: u16,
) -> Maybe(support.Range(int)) {
	// 16-bit counts and a record of at most 32 bytes can't overflow a 64-bit
	// int.
	size := int(class1_count) * int(class2_count) * record_len
	end := start + size
	if end > len_ {
		return nil
	}
	return support.Range(int){start = start, end = end}
}

// Whether a pair subtable only adjusts the advance of its first glyph,
// which is how kerning is stored.
@(private = "file")
is_kerning :: proc(format1: read_fonts.Value_Format, format2: read_fonts.Value_Format) -> bool {
	return format1 == {.X_Advance} && format2 == {}
}

// Adds a kerning `value` to the current glyph's advance, then moves on to
// the second glyph of the pair.
@(private = "file")
apply_kerning :: #force_inline proc(ctx: ^Apply_Context, second_index: int, buf_idx: int, value: i16) -> (ok: bool) {
	x_advance := scale_scale_x(&ctx.scale, i32(value))
	worked := false
	if value != 0 && direction_is_horizontal(ctx.buffer.direction) && ctx.buffer.idx < len(ctx.buffer.pos) {
		pos := &ctx.buffer.pos[ctx.buffer.idx]
		pos.x_advance = intrinsics.saturating_add(pos.x_advance, x_advance)
		worked = true
	}
	if worked {
		buffer_unsafe_to_break(ctx.buffer, ctx.buffer.idx, second_index + 1)
	} else {
		// Even a zero kern is a hazard: a different second glyph could
		// select a non-zero one.
		buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, second_index + 1)
	}
	ctx.buffer.idx = buf_idx
	return true
}

// `ok` is false if the subtable holds more than kerning. Returns memory from
// `allocator`; free it with `pair_kern1_destroy`.
@(private)
pair_kern1_make :: proc(
	table: ^read_fonts.Pair_Pos_Format1,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Pair_Kern1,
	ok: bool,
	err: Exhausted,
) {
	if !is_kerning(
		read_fonts.pair_pos_format1_value_format1(table),
		read_fonts.pair_pos_format1_value_format2(table),
	) {
		return {}, false, .None
	}
	pairs := pair_pos1_make(table, budget, allocator) or_return
	return Pair_Kern1{pair_sets = pairs.pair_sets, pair_set_digests = pairs.pair_set_digests}, true, .None
}

@(private)
pair_kern1_apply :: #force_inline proc(
	self: ^Pair_Kern1,
	ctx: ^Apply_Context,
	index: u32,
	second: ^Second_Glyph,
) -> (
	ok: bool,
) {
	index := int(index)
	second_index, buf_idx, second_glyph := second_glyph_get(second, ctx) or_return
	wanted := u32(second_glyph)
	if index < len(self.pair_set_digests) && !set_digest_may_have(&self.pair_set_digests[index], wanted) {
		buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, second_index + 1)
		return false
	}
	// Each record is a second glyph in the high half and its kern in
	// the low half.
	data := offsets_data(&self.pair_sets, index) or_return
	count, count_err := read_fonts.font_data_read_at(data, u16, 0)
	if count_err != nil {
		return false
	}
	records, records_err := read_fonts.font_data_read_array(
		data,
		font_types.Big_Endian(u32),
		read_fonts.Range(int){start = 2, end = 2 + int(count) * 4},
	)
	if records_err != nil {
		return false
	}
	position, found := support.binary_search_by_key(records, wanted, proc(record: font_types.Big_Endian(u32)) -> u32 {
			return font_types.big_endian_get(record) >> 16
		})
	if found {
		value := i16(u16(font_types.big_endian_get(records[position])))
		return apply_kerning(ctx, second_index, buf_idx, value)
	}
	// The same hazard the digest reports, found the long way.
	buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, second_index + 1)
	return false
}

// impl(SubtableDigests)
@(private)
pair_kern1_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Pair_Kern1 {
	return true
}

// impl(SubtableDigests)
@(private)
pair_kern1_digest_second :: proc(self: ^Pair_Kern1, budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	budget_work(budget, len(self.pair_set_digests)) or_return
	for &pair_set in self.pair_set_digests {
		set_digest_union(&digest, &pair_set)
	}
	return digest, .None
}

// impl(SubtableDigests)
@(private)
pair_kern1_cache_cost :: proc(self: ^Pair_Kern1) -> u32 {
	return 0
}

// `ok` is false if the subtable holds more than kerning, or its matrix can't be
// read. Returns memory from `allocator`; free it with `pair_kern2_destroy`.
@(private)
pair_kern2_make :: proc(
	pairs: ^Class_Pairs,
	with_caches: bool,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Pair_Kern2,
	ok: bool,
	err: Exhausted,
) {
	if !is_kerning(pairs.format1, pairs.format2) {
		return {}, false, .None
	}
	range, has_matrix := pairs.matrix_.?
	if !has_matrix {
		return {}, false, .None
	}
	kerns, kerns_err := read_fonts.font_data_read_array(
		pairs.data,
		font_types.Big_Endian(i16),
		read_fonts.Range(int){start = range.start, end = range.end},
	)
	if kerns_err != nil {
		return {}, false, .None
	}
	return Pair_Kern2 {
			matrix_ = kerns,
			class_def1 = pairs.class_def1,
			class_def2 = pairs.class_def2,
			caches = pair_caches(with_caches, budget, allocator) or_return,
			class1_count = pairs.class1_count,
			class2_count = pairs.class2_count,
		},
		true,
		.None
}

@(private)
pair_kern2_apply :: #force_inline proc(
	self: ^Pair_Kern2,
	ctx: ^Apply_Context,
	_index: u32,
	second: ^Second_Glyph,
) -> (
	ok: bool,
) {
	first := buffer_cur(ctx.buffer, 0)
	if first == nil {
		return false
	}
	first_glyph := glyph_info_as_glyph(first)
	second_index, buf_idx, second_glyph := second_glyph_get(second, ctx) or_return
	class1, class2 := pair_classes(&self.class_def1, &self.class_def2, self.caches, first_glyph, second_glyph)
	if class1 >= u32(self.class1_count) || class2 >= u32(self.class2_count) {
		// A class outside the matrix matches nothing, as in HarfBuzz.
		buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, second_index + 1)
		return false
	}
	index := int(class1) * int(self.class2_count) + int(class2)
	if index >= len(self.matrix_) {
		return false
	}
	value := font_types.big_endian_get(self.matrix_[index])
	return apply_kerning(ctx, second_index, buf_idx, value)
}

// impl(SubtableDigests)
@(private)
pair_kern2_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Pair_Kern2 {
	return true
}

// impl(SubtableDigests)
@(private)
pair_kern2_digest_second :: proc(self: ^Pair_Kern2, _budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	return SET_DIGEST_FULL, .None
}

// impl(SubtableDigests)
@(private)
pair_kern2_cache_cost :: proc(self: ^Pair_Kern2) -> u32 {
	return 0
}

@(private)
cursive_pos1_make :: proc(table: ^read_fonts.Cursive_Pos_Format1) -> (value: Cursive_Pos1, ok: bool) {
	range := read_fonts.cursive_pos_format1_entry_exit_record_byte_range(table)
	return Cursive_Pos1 {
			coverage = coverage_required(read_fonts.cursive_pos_format1_coverage(table)) or_return,
			anchors = offsets_make(read_fonts.cursive_pos_format1_offset_data(table), range, GPOS_NARROW),
		},
		true
}

@(private)
cursive_pos1_make_wide :: proc(table: ^read_fonts.Cursive_Pos_Format2) -> (value: Cursive_Pos1, ok: bool) {
	range := read_fonts.cursive_pos_format2_entry_exit_record_byte_range(table)
	return Cursive_Pos1 {
			coverage = coverage_required(read_fonts.cursive_pos_format2_coverage(table)) or_return,
			anchors = offsets_make(read_fonts.cursive_pos_format2_offset_data(table), range, GPOS_WIDE),
		},
		true
}

@(private)
cursive_pos1_apply :: proc(self: ^Cursive_Pos1, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
	index_this := int(index)
	entry_this := offsets_get(&self.anchors, read_fonts.Anchor_Table, index_this * 2) or_return

	iter := skipping_iterator_make(ctx, false)
	skipping_iterator_reset_fast(&iter, iter.buffer.idx)
	unsafe_from := 0
	if !skipping_iterator_prev(&iter, &unsafe_from) {
		buffer_unsafe_to_concat_from_outbuffer(ctx.buffer, unsafe_from, ctx.buffer.idx + 1)
		return false
	}
	i := iter.buf_idx
	if i >= len(iter.buffer.info) {
		return false
	}
	prev := glyph_info_as_glyph(&iter.buffer.info[i])
	index_prev := int(coverage_get(&self.coverage, prev) or_return)
	exit_prev, has_exit := offsets_get(&self.anchors, read_fonts.Anchor_Table, index_prev * 2 + 1)
	if !has_exit {
		buffer_unsafe_to_concat_from_outbuffer(iter.buffer, i, iter.buffer.idx + 1)
		return false
	}

	exit, exit_ok := ot_data_resolve_anchor(ctx.layout.ot, &exit_prev, &ctx.buffer.max_ops)
	entry, entry_ok := ot_data_resolve_anchor(ctx.layout.ot, &entry_this, &ctx.buffer.max_ops)
	if !exit_ok || !entry_ok {
		ctx.buffer.successful = false
		return false
	}
	exit = {scale_x_unrounded(&ctx.scale, exit.x), scale_y_unrounded(&ctx.scale, exit.y)}
	entry = {scale_x_unrounded(&ctx.scale, entry.x), scale_y_unrounded(&ctx.scale, entry.y)}
	// Round the difference, rather than subtracting rounded anchors.
	x_offset := scale_round(entry.x - exit.x)
	y_offset := scale_round(entry.y - exit.y)
	exit_x, exit_y := scale_round(exit.x), scale_round(exit.y)
	entry_x, entry_y := scale_round(entry.x), scale_round(entry.y)

	direction := ctx.buffer.direction
	j := ctx.buffer.idx
	buffer_unsafe_to_break(ctx.buffer, i, j + 1)

	pos := ctx.buffer.pos[:]
	// Both glyphs change together, so adjust copies and store them back.
	if i >= len(pos) || j >= len(pos) {
		return false
	}
	prev_pos := pos[i]
	this_pos := pos[j]
	add :: intrinsics.saturating_add
	sub :: intrinsics.saturating_sub
	switch direction {
	case .Left_To_Right:
		prev_pos.x_advance = add(exit_x, prev_pos.x_offset)
		d := add(entry_x, this_pos.x_offset)
		this_pos.x_advance = sub(this_pos.x_advance, d)
		this_pos.x_offset = sub(this_pos.x_offset, d)
	case .Right_To_Left:
		d := add(exit_x, prev_pos.x_offset)
		prev_pos.x_advance = sub(prev_pos.x_advance, d)
		prev_pos.x_offset = sub(prev_pos.x_offset, d)
		this_pos.x_advance = add(entry_x, this_pos.x_offset)
	case .Top_To_Bottom:
		prev_pos.y_advance = add(exit_y, prev_pos.y_offset)
		d := add(entry_y, this_pos.y_offset)
		this_pos.y_advance = sub(this_pos.y_advance, d)
		this_pos.y_offset = sub(this_pos.y_offset, d)
	case .Bottom_To_Top:
		d := add(exit_y, prev_pos.y_offset)
		prev_pos.y_advance = sub(prev_pos.y_advance, d)
		prev_pos.y_offset = sub(prev_pos.y_offset, d)
		this_pos.y_advance = entry_y
	case .Invalid:
	}
	pos[i] = prev_pos
	pos[j] = this_pos

	// Attach the child to its parent in the cross direction. The parent
	// stays on the baseline; right to left, the common Arabic case, the
	// later glyph is the parent.
	child, parent := i, j
	// The low 16 bits of the props are the lookup flags.
	if u16(ctx.lookup_props) & LOOKUP_FLAGS_RIGHT_TO_LEFT == 0 {
		child, parent = parent, child
		x_offset = sub(0, x_offset)
		y_offset = sub(0, y_offset)
	}

	// If the child was attached elsewhere, reverse that chain so it
	// now hangs off the new parent.
	reverse_cursive_minor_offset(pos, child, direction, parent) or_return

	child_pos := &pos[child]
	glyph_position_set_attach_type(child_pos, ATTACH_TYPE_CURSIVE)
	chain := parent - child
	glyph_position_set_attach_chain(child_pos, i16(chain))
	// A distance that doesn't fit the chain field leaves the glyph
	// unattached, as in HarfBuzz. So does -32768, whose reverse doesn't
	// fit: the chain is negated below and again when it is reversed.
	if int(glyph_position_attach_chain(child_pos)) != chain || chain == int(min(i16)) {
		glyph_position_set_attach_chain(child_pos, 0)
	}
	if direction_is_horizontal(direction) {
		child_pos.y_offset = y_offset
	} else {
		child_pos.x_offset = x_offset
	}
	child_chain := glyph_position_attach_chain(child_pos)
	ctx.buffer.scratch_flags |= {.Has_Gpos_Attachment}

	// If the parent was attached to the child, separate them.
	// https://github.com/harfbuzz/harfbuzz/issues/2469
	parent_pos := &pos[parent]
	if glyph_position_attach_chain(parent_pos) == -child_chain {
		glyph_position_set_attach_chain(parent_pos, 0)
		if direction_is_horizontal(direction) {
			parent_pos.y_offset = 0
		} else {
			parent_pos.x_offset = 0
		}
	}
	ctx.buffer.idx += 1
	return true
}

// impl(SubtableDigests)
@(private)
cursive_pos1_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Cursive_Pos1 {
	return false
}

// impl(SubtableDigests)
@(private)
cursive_pos1_digest_second :: proc(self: ^Cursive_Pos1, budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	return coverage_digest(&self.coverage, budget)
}

// impl(SubtableDigests)
@(private)
cursive_pos1_cache_cost :: proc(self: ^Cursive_Pos1) -> u32 {
	return 0
}

// Reverses the cursive chain from glyph `i` so that it ends at
// `new_parent`. `ok` is false only if `i` is outside `pos`.
@(private)
reverse_cursive_minor_offset :: proc(
	pos: []Glyph_Position,
	i: int,
	direction: Direction,
	new_parent: int,
) -> (
	ok: bool,
) {
	Link :: struct {
		i, j:        int,
		chain:       i16,
		attach_type: u8,
	}
	// HarfBuzz recurses along the chain and stops MAX_NESTING_LEVEL links
	// deep; the links are listed here instead of held on the call stack.
	links: small_array.Small_Array(MAX_NESTING_LEVEL + 1, Link)
	i := i
	for _ in 0 ..= MAX_NESTING_LEVEL {
		if i < 0 || i >= len(pos) {
			return false
		}
		this := &pos[i]
		chain := glyph_position_attach_chain(this)
		attach_type := glyph_position_attach_type(this)
		if chain == 0 || attach_type & ATTACH_TYPE_CURSIVE == 0 {
			break
		}
		// Clearing each link on the way also ends a looping chain.
		glyph_position_set_attach_chain(this, 0)
		j := i + int(chain)
		// A truncated chain can point outside the buffer, and the chain stops
		// at the new parent.
		if j < 0 || j >= len(pos) || j == new_parent {
			break
		}
		small_array.append(&links, Link{i, j, chain, attach_type})
		i = j
	}
	// Turn the links around from the far end, so that each glyph is read
	// before the link that leads to it rewrites it.
	horizontal := direction_is_horizontal(direction)
	#reverse for link in small_array.slice(&links) {
		this, next := &pos[link.i], &pos[link.j]
		if horizontal {
			next.y_offset = intrinsics.saturating_sub(0, this.y_offset)
		} else {
			next.x_offset = intrinsics.saturating_sub(0, this.x_offset)
		}
		glyph_position_set_attach_chain(next, -link.chain)
		glyph_position_set_attach_type(next, link.attach_type)
	}
	return true
}

// Attaches the current glyph, a mark, to the glyph at `base_pos`.
@(private = "file")
attach_mark :: proc(
	ctx: ^Apply_Context,
	base_anchor: ^read_fonts.Anchor_Table,
	mark_anchor: ^read_fonts.Anchor_Table,
	base_pos: int,
) -> (
	ok: bool,
) {
	base, base_ok := ot_data_resolve_anchor(ctx.layout.ot, base_anchor, &ctx.buffer.max_ops)
	mark, mark_ok := ot_data_resolve_anchor(ctx.layout.ot, mark_anchor, &ctx.buffer.max_ops)
	if !base_ok || !mark_ok {
		ctx.buffer.successful = false
		return false
	}
	x_offset := apply_context_scale_x(ctx, base.x - mark.x)
	y_offset := apply_context_scale_y(ctx, base.y - mark.y)
	// Resolve the base first so a bad index leaves the buffer untouched.
	base_offset := cross_offset(ctx.buffer, base_pos, false) or_return
	buffer_unsafe_to_break(ctx.buffer, base_pos, ctx.buffer.idx + 1)
	horizontal := direction_is_horizontal(ctx.buffer.direction)
	idx := ctx.buffer.idx
	pos := buffer_cur_pos(ctx.buffer)
	// A distance that doesn't fit the chain field leaves the mark
	// unattached, as in HarfBuzz.
	chain, fits := support.try_int_cast(i16, base_pos - idx)
	if !fits {
		if pos == nil {
			return false
		}
		glyph_position_set_attach_chain(pos, 0)
		ctx.buffer.idx += 1
		return true
	}
	if pos == nil {
		return false
	}
	pos.x_offset = x_offset
	pos.y_offset = y_offset
	if horizontal {
		pos.y_offset = intrinsics.saturating_add(pos.y_offset, base_offset)
	} else {
		pos.x_offset = intrinsics.saturating_add(pos.x_offset, base_offset)
	}
	glyph_position_set_attach_type(pos, ATTACH_TYPE_MARK)
	glyph_position_set_attach_chain(pos, chain)
	ctx.buffer.scratch_flags |= {.Has_Gpos_Attachment}
	ctx.buffer.idx += 1
	return true
}


// Whether a mark may attach to the glyph at `idx`; false if there is none.
@(private = "file")
Accept_Fn :: #type proc(buffer: ^Buffer, idx: int) -> bool

// Searches back from the current glyph for the base a mark attaches to,
// remembering the result for the marks that follow.
@(private = "file")
find_mark_base :: proc(ctx: ^Apply_Context, accept: Accept_Fn, coverage: ^Coverage) -> (base_pos: int, ok: bool) {
	if ctx.last_base_until > u32(ctx.buffer.idx) {
		ctx.last_base_until = 0
		ctx.last_base = -1
	}
	last_base_until := ctx.last_base_until
	last_base := ctx.last_base
	// Search without `skipping_iterator_prev` to avoid O(n^2) behavior.
	iter := skipping_iterator_make(ctx, false)
	iter.lookup_props = u32(LOOKUP_FLAGS_IGNORE_MARKS)
	j := iter.buffer.idx
	for ; j > int(last_base_until); j -= 1 {
		matched := skipping_iterator_match_at(&iter, j - 1, 0)
		// https://github.com/harfbuzz/harfbuzz/issues/4124
		if matched == .Match &&
		   !accept(iter.buffer, j - 1) &&
		   (j - 1 >= len(iter.buffer.info) ||
				   !coverage_covers(coverage, glyph_info_as_glyph(&iter.buffer.info[j - 1]))) {
			matched = .Skip
		}
		if matched != .Skip {
			last_base = i32(j) - 1 if matched == .Match else -1
			break
		}
	}
	// The memo only amortizes the search while the buffer index moves
	// forward. A contextual lookup recursing here out of order drops it,
	// and the search starts over; charge the glyphs searched, as HarfBuzz
	// does, so that a font cannot repeat that without bound.
	buffer_charge_ops(ctx.buffer, ctx.buffer.idx - j) or_return
	ctx.last_base_until = u32(ctx.buffer.idx)
	ctx.last_base = last_base
	if last_base == -1 {
		buffer_unsafe_to_concat_from_outbuffer(ctx.buffer, 0, ctx.buffer.idx + 1)
		return 0, false
	}
	return int(last_base), true
}

// Whether a mark may attach to the base at `idx`: only the first glyph of
// a multiple substitution is a base, unless a mark breaks the sequence.
// https://github.com/harfbuzz/harfbuzz/issues/740
// https://github.com/harfbuzz/harfbuzz/issues/1020
@(private = "file")
accept_base :: proc(buffer: ^Buffer, idx: int) -> bool {
	if idx >= len(buffer.info) {
		return false
	}
	info := &buffer.info[idx]
	if !glyph_info_multiplied(info) || glyph_info_lig_comp(info) == 0 || idx == 0 {
		return true
	}
	prev := &buffer.info[idx - 1]
	return(
		glyph_info_is_mark(prev) ||
		!glyph_info_multiplied(prev) ||
		glyph_info_lig_id(info) != glyph_info_lig_id(prev) ||
		glyph_info_lig_comp(info) != glyph_info_lig_comp(prev) + 1 \
	)
}

// Whether a mark may attach to the ligature at `idx`: the first glyph of
// a multiple substitution may have been ligated with what precedes it.
// https://github.com/harfbuzz/harfbuzz/issues/4969
@(private = "file")
accept_ligature :: proc(buffer: ^Buffer, idx: int) -> bool {
	if idx >= len(buffer.info) {
		return false
	}
	info := &buffer.info[idx]
	return !glyph_info_multiplied(info) || glyph_info_lig_comp(info) == 0
}

@(private = "file")
marks_make :: proc(data: read_fonts.Font_Data, count: u32, width: int) -> Marks {
	return Marks{data = data, count = count, width = u8(width)}
}

// The anchor of the mark at `index` and its class.
@(private = "file")
marks_get :: proc(self: ^Marks, index: int) -> (anchor: read_fonts.Anchor_Table, class: int, ok: bool) {
	if index >= int(self.count) {
		return
	}
	width := int(self.width)
	pos := width + index * (2 + width)
	mark_class, class_err := read_fonts.font_data_read_at(self.data, u16, pos)
	if class_err != nil {
		return
	}
	bytes_ := self.data.bytes
	if pos + 2 + width > len(bytes_) {
		return
	}
	// The offset isn't nullable, so a zero offset is read as given.
	offset := int(read_uint(bytes_, pos + 2, width))
	table, table_err := read_fonts.font_read_read(
		read_fonts.Anchor_Table,
		read_fonts.font_data_split_off(self.data, offset) or_return,
	)
	if table_err != nil {
		return
	}
	return table, int(mark_class), true
}

// The rows after a count of `count_width` bytes at the start of `data`,
// with offsets of `width` bytes; `ok` is false if they are truncated.
@(private = "file")
anchor_rows_read :: proc(
	data: read_fonts.Font_Data,
	count_width: int,
	columns: u16,
	width: int,
) -> (
	rows: Anchor_Rows,
	ok: bool,
) {
	bytes_ := data.bytes
	if len(bytes_) < count_width {
		return {}, false
	}
	row_count := read_uint(bytes_, 0, count_width)
	count, overflow := intrinsics.overflow_mul(int(row_count), int(columns))
	if overflow {
		return {}, false
	}
	return Anchor_Rows {
			offsets = Offsets{data = data, offsets = uints_at(data, count_width, count, width) or_return},
			rows = row_count,
			columns = columns,
		},
		true
}

// The anchor in `row` for mark class `column`; `ok` is false if its offset
// is null.
@(private = "file")
anchor_rows_get :: proc(self: ^Anchor_Rows, row: int, column: int) -> (anchor: read_fonts.Anchor_Table, ok: bool) {
	if row >= int(self.rows) || column >= int(self.columns) {
		return {}, false
	}
	return offsets_get(&self.offsets, read_fonts.Anchor_Table, row * int(self.columns) + column)
}

@(private)
mark_base_pos1_make :: proc(table: ^read_fonts.Mark_Base_Pos_Format1) -> (value: Mark_Base_Pos1, ok: bool) {
	classes := read_fonts.mark_base_pos_format1_mark_class_count(table)
	marks: Maybe(Marks)
	if array, err := read_fonts.mark_base_pos_format1_mark_array(table); err == nil {
		marks = marks_make(
			read_fonts.mark_array_offset_data(&array),
			u32(read_fonts.mark_array_mark_count(&array)),
			GPOS_NARROW,
		)
	}
	bases: Maybe(Anchor_Rows)
	if array, err := read_fonts.mark_base_pos_format1_base_array(table); err == nil {
		if rows, read := anchor_rows_read(
			read_fonts.base_array_offset_data(&array),
			GPOS_NARROW,
			classes,
			GPOS_NARROW,
		); read {
			bases = rows
		}
	}
	return Mark_Base_Pos1 {
			base_coverage = coverage_make(read_fonts.mark_base_pos_format1_base_coverage(table)),
			marks = marks,
			bases = bases,
		},
		true
}

@(private)
mark_base_pos1_make_wide :: proc(table: ^read_fonts.Mark_Base_Pos_Format2) -> (value: Mark_Base_Pos1, ok: bool) {
	classes := read_fonts.mark_base_pos_format2_mark_class_count(table)
	marks: Maybe(Marks)
	if array, err := read_fonts.mark_base_pos_format2_mark_array(table); err == nil {
		marks = marks_make(
			read_fonts.mark_array2_offset_data(&array),
			font_types.uint24_to_u32(read_fonts.mark_array2_mark_count(&array)),
			GPOS_WIDE,
		)
	}
	bases: Maybe(Anchor_Rows)
	if array, err := read_fonts.mark_base_pos_format2_base_array(table); err == nil {
		if rows, read := anchor_rows_read(read_fonts.base_array2_offset_data(&array), GPOS_WIDE, classes, GPOS_WIDE);
		   read {
			bases = rows
		}
	}
	return Mark_Base_Pos1 {
			base_coverage = coverage_make(read_fonts.mark_base_pos_format2_base_coverage(table)),
			marks = marks,
			bases = bases,
		},
		true
}

@(private)
mark_base_pos1_apply :: proc(self: ^Mark_Base_Pos1, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
	mark_index := int(index)
	if self.base_coverage == nil {
		return false
	}
	base_pos := find_mark_base(ctx, accept_base, &self.base_coverage) or_return
	// Checking the base's GDEF class is too strict, so it isn't done.
	if base_pos >= len(ctx.buffer.info) {
		return false
	}
	base := glyph_info_as_glyph(&ctx.buffer.info[base_pos])
	base_index, covered := coverage_get(&self.base_coverage, base)
	if !covered {
		buffer_unsafe_to_concat_from_outbuffer(ctx.buffer, base_pos, ctx.buffer.idx + 1)
		return false
	}
	marks := self.marks.? or_return
	mark_anchor, class := marks_get(&marks, mark_index) or_return
	bases := self.bases.? or_return
	base_anchor := anchor_rows_get(&bases, int(base_index), class) or_return
	return attach_mark(ctx, &base_anchor, &mark_anchor, base_pos)
}

// impl(SubtableDigests)
@(private)
mark_base_pos1_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Mark_Base_Pos1 {
	return false
}

// impl(SubtableDigests)
@(private)
mark_base_pos1_digest_second :: proc(self: ^Mark_Base_Pos1, budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	return coverage_digest(&self.base_coverage, budget)
}

// impl(SubtableDigests)
@(private)
mark_base_pos1_cache_cost :: proc(self: ^Mark_Base_Pos1) -> u32 {
	return 0
}

@(private)
mark_lig_pos1_make :: proc(table: ^read_fonts.Mark_Lig_Pos_Format1) -> (value: Mark_Lig_Pos1, ok: bool) {
	marks: Maybe(Marks)
	if array, err := read_fonts.mark_lig_pos_format1_mark_array(table); err == nil {
		marks = marks_make(
			read_fonts.mark_array_offset_data(&array),
			u32(read_fonts.mark_array_mark_count(&array)),
			GPOS_NARROW,
		)
	}
	ligatures: Maybe(Offsets)
	if array, err := read_fonts.mark_lig_pos_format1_ligature_array(table); err == nil {
		ligatures = offsets_make(
			read_fonts.ligature_array_offset_data(&array),
			read_fonts.ligature_array_ligature_attach_offsets_byte_range(&array),
			GPOS_NARROW,
		)
	}
	return Mark_Lig_Pos1 {
			ligature_coverage = coverage_make(read_fonts.mark_lig_pos_format1_ligature_coverage(table)),
			marks = marks,
			ligatures = ligatures,
			mark_class_count = read_fonts.mark_lig_pos_format1_mark_class_count(table),
			width = u8(GPOS_NARROW),
		},
		true
}

@(private)
mark_lig_pos1_make_wide :: proc(table: ^read_fonts.Mark_Lig_Pos_Format2) -> (value: Mark_Lig_Pos1, ok: bool) {
	marks: Maybe(Marks)
	if array, err := read_fonts.mark_lig_pos_format2_mark_array(table); err == nil {
		marks = marks_make(
			read_fonts.mark_array2_offset_data(&array),
			font_types.uint24_to_u32(read_fonts.mark_array2_mark_count(&array)),
			GPOS_WIDE,
		)
	}
	ligatures: Maybe(Offsets)
	if array, err := read_fonts.mark_lig_pos_format2_ligature_array(table); err == nil {
		ligatures = offsets_make(
			read_fonts.ligature_array2_offset_data(&array),
			read_fonts.ligature_array2_ligature_attach_offsets_byte_range(&array),
			GPOS_WIDE,
		)
	}
	return Mark_Lig_Pos1 {
			ligature_coverage = coverage_make(read_fonts.mark_lig_pos_format2_ligature_coverage(table)),
			marks = marks,
			ligatures = ligatures,
			mark_class_count = read_fonts.mark_lig_pos_format2_mark_class_count(table),
			width = u8(GPOS_WIDE),
		},
		true
}

@(private)
mark_lig_pos1_apply :: proc(self: ^Mark_Lig_Pos1, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
	mark_index := int(index)
	if self.ligature_coverage == nil {
		return false
	}
	lig_pos := find_mark_base(ctx, accept_ligature, &self.ligature_coverage) or_return
	// Checking the ligature's GDEF class is too strict, so it isn't done.
	if lig_pos >= len(ctx.buffer.info) {
		return false
	}
	lig_info := &ctx.buffer.info[lig_pos]
	lig_id := glyph_info_lig_id(lig_info)
	lig_index, covered := coverage_get(&self.ligature_coverage, glyph_info_as_glyph(lig_info))
	if !covered {
		buffer_unsafe_to_concat_from_outbuffer(ctx.buffer, lig_pos, ctx.buffer.idx + 1)
		return false
	}
	// Each component of a ligature has a row of anchors.
	ligatures := self.ligatures.? or_return
	components := anchor_rows_read(
		offsets_data(&ligatures, int(lig_index)) or_return,
		GPOS_NARROW,
		self.mark_class_count,
		int(self.width),
	) or_return
	comp_count := components.rows
	if comp_count == 0 {
		buffer_unsafe_to_concat_from_outbuffer(ctx.buffer, lig_pos, ctx.buffer.idx + 1)
		return false
	}
	// A mark from the same ligature attaches to its own component;
	// otherwise it attaches to the last one.
	mark := buffer_cur(ctx.buffer, 0)
	if mark == nil {
		return false
	}
	mark_id := glyph_info_lig_id(mark)
	mark_comp := u32(glyph_info_lig_comp(mark))
	comp_index := (min(mark_comp, comp_count) if lig_id != 0 && lig_id == mark_id && mark_comp > 0 else comp_count) - 1
	marks := self.marks.? or_return
	mark_anchor, class := marks_get(&marks, mark_index) or_return
	base_anchor := anchor_rows_get(&components, int(comp_index), class) or_return
	return attach_mark(ctx, &base_anchor, &mark_anchor, lig_pos)
}

// impl(SubtableDigests)
@(private)
mark_lig_pos1_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Mark_Lig_Pos1 {
	return false
}

// impl(SubtableDigests)
@(private)
mark_lig_pos1_digest_second :: proc(self: ^Mark_Lig_Pos1, budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	return coverage_digest(&self.ligature_coverage, budget)
}

// impl(SubtableDigests)
@(private)
mark_lig_pos1_cache_cost :: proc(self: ^Mark_Lig_Pos1) -> u32 {
	return 0
}

@(private)
mark_mark_pos1_make :: proc(table: ^read_fonts.Mark_Mark_Pos_Format1) -> (value: Mark_Mark_Pos1, ok: bool) {
	classes := read_fonts.mark_mark_pos_format1_mark_class_count(table)
	marks1: Maybe(Marks)
	if array, err := read_fonts.mark_mark_pos_format1_mark1_array(table); err == nil {
		marks1 = marks_make(
			read_fonts.mark_array_offset_data(&array),
			u32(read_fonts.mark_array_mark_count(&array)),
			GPOS_NARROW,
		)
	}
	marks2: Maybe(Anchor_Rows)
	if array, err := read_fonts.mark_mark_pos_format1_mark2_array(table); err == nil {
		if rows, read := anchor_rows_read(
			read_fonts.mark2_array_offset_data(&array),
			GPOS_NARROW,
			classes,
			GPOS_NARROW,
		); read {
			marks2 = rows
		}
	}
	return Mark_Mark_Pos1 {
			mark2_coverage = coverage_make(read_fonts.mark_mark_pos_format1_mark2_coverage(table)),
			marks1 = marks1,
			marks2 = marks2,
		},
		true
}

@(private)
mark_mark_pos1_make_wide :: proc(table: ^read_fonts.Mark_Mark_Pos_Format2) -> (value: Mark_Mark_Pos1, ok: bool) {
	classes := read_fonts.mark_mark_pos_format2_mark_class_count(table)
	marks1: Maybe(Marks)
	if array, err := read_fonts.mark_mark_pos_format2_mark1_array(table); err == nil {
		marks1 = marks_make(
			read_fonts.mark_array2_offset_data(&array),
			font_types.uint24_to_u32(read_fonts.mark_array2_mark_count(&array)),
			GPOS_WIDE,
		)
	}
	marks2: Maybe(Anchor_Rows)
	// The mark2 count is 16 bits in both formats.
	if array, err := read_fonts.mark_mark_pos_format2_mark2_array(table); err == nil {
		if rows, read := anchor_rows_read(
			read_fonts.mark2_array2_offset_data(&array),
			GPOS_NARROW,
			classes,
			GPOS_WIDE,
		); read {
			marks2 = rows
		}
	}
	return Mark_Mark_Pos1 {
			mark2_coverage = coverage_make(read_fonts.mark_mark_pos_format2_mark2_coverage(table)),
			marks1 = marks1,
			marks2 = marks2,
		},
		true
}

@(private)
mark_mark_pos1_apply :: proc(self: ^Mark_Mark_Pos1, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
	mark1_index := int(index)
	// Search back for a mark, stopping at the first glyph that isn't one.
	iter := skipping_iterator_make(ctx, false)
	skipping_iterator_reset_fast(&iter, iter.buffer.idx)
	iter.lookup_props = ctx.lookup_props &~ u32(LOOKUP_FLAGS_IGNORE_FLAGS)
	unsafe_from := 0
	if !skipping_iterator_prev(&iter, &unsafe_from) {
		buffer_unsafe_to_concat_from_outbuffer(iter.buffer, unsafe_from, iter.buffer.idx + 1)
		return false
	}
	mark2_pos := iter.buf_idx
	if mark2_pos >= len(ctx.buffer.info) {
		return false
	}
	mark2 := ctx.buffer.info[mark2_pos]
	if !glyph_info_is_mark(&mark2) {
		buffer_unsafe_to_concat_from_outbuffer(ctx.buffer, mark2_pos, ctx.buffer.idx + 1)
		return false
	}
	cur := buffer_cur(ctx.buffer, 0)
	if cur == nil {
		return false
	}
	id1, comp1 := glyph_info_lig_id(cur), glyph_info_lig_comp(cur)
	id2, comp2 := glyph_info_lig_id(&mark2), glyph_info_lig_comp(&mark2)
	matches: bool
	if id1 == id2 {
		// Marks of the same base, or of the same ligature component.
		matches = id1 == 0 || comp1 == comp2
	} else {
		// One of the marks may itself be a ligature.
		matches = (id1 > 0 && comp1 == 0) || (id2 > 0 && comp2 == 0)
	}
	if !matches {
		buffer_unsafe_to_concat_from_outbuffer(ctx.buffer, mark2_pos, ctx.buffer.idx + 1)
		return false
	}
	mark2_index := int(coverage_get(&self.mark2_coverage, glyph_info_as_glyph(&mark2)) or_return)
	marks1 := self.marks1.? or_return
	mark1_anchor, class := marks_get(&marks1, mark1_index) or_return
	marks2 := self.marks2.? or_return
	mark2_anchor := anchor_rows_get(&marks2, mark2_index, class) or_return
	return attach_mark(ctx, &mark2_anchor, &mark1_anchor, mark2_pos)
}

// impl(SubtableDigests)
@(private)
mark_mark_pos1_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Mark_Mark_Pos1 {
	return false
}

// impl(SubtableDigests)
@(private)
mark_mark_pos1_digest_second :: proc(self: ^Mark_Mark_Pos1, budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	return coverage_digest(&self.mark2_coverage, budget)
}

// impl(SubtableDigests)
@(private)
mark_mark_pos1_cache_cost :: proc(self: ^Mark_Mark_Pos1) -> u32 {
	return 0
}
