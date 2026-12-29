package mln_third_party_read_fonts

// The [gvar (Glyph Variations)](https://learn.microsoft.com/en-us/typography/opentype/spec/gvar)
// table
//
// The table itself is in generated_gvar.odin. `gvar_*` read the original table,
// `gvar_extended_*` the extended one, and `selected_gvar_*` whichever of the
// two a font has.
//
// Everything here borrows the font's bytes and allocates nothing.

import "base:intrinsics"
import "core:slice"
import font_types "mln:third_party/font_types"

// Variation data specialized for the glyph variations table.
Glyph_Variation_Data :: Tuple_Variation_Data(Glyph_Delta)

// Glyph variations from GVAR or the original gvar table.
Selected_Gvar :: union #no_nil {
	// The original `gvar` table.
	Gvar,
	// The `GVAR` table (ISO/IEC 14496-22:2026).
	Gvar_Extended,
}

// Returns the number of glyphs with variation data.
selected_gvar_glyph_count :: proc(self: ^Selected_Gvar) -> u32 {
	switch &table in self^ {
	case Gvar:
		return u32(gvar_glyph_count(&table))
	case Gvar_Extended:
		return font_types.uint24_to_u32(gvar_extended_glyph_count(&table))
	}
	return 0
}

// Returns `axis_count` from the selected table.
selected_gvar_axis_count :: proc(self: ^Selected_Gvar) -> u16 {
	switch &table in self^ {
	case Gvar:
		return gvar_axis_count(&table)
	case Gvar_Extended:
		return gvar_extended_axis_count(&table)
	}
	return 0
}

// Returns `shared_tuple_count` from the selected table.
selected_gvar_shared_tuple_count :: proc(self: ^Selected_Gvar) -> u16 {
	switch &table in self^ {
	case Gvar:
		return gvar_shared_tuple_count(&table)
	case Gvar_Extended:
		return gvar_extended_shared_tuple_count(&table)
	}
	return 0
}

// Returns `shared_tuples_offset` from the selected table.
selected_gvar_shared_tuples_offset :: proc(self: ^Selected_Gvar) -> font_types.Offset32 {
	switch &table in self^ {
	case Gvar:
		return gvar_shared_tuples_offset(&table)
	case Gvar_Extended:
		return gvar_extended_shared_tuples_offset(&table)
	}
	return 0
}

// Returns `flags` from the selected table.
selected_gvar_flags :: proc(self: ^Selected_Gvar) -> Gvar_Flags {
	switch &table in self^ {
	case Gvar:
		return gvar_flags(&table)
	case Gvar_Extended:
		return gvar_extended_flags(&table)
	}
	return {}
}

// Returns `glyph_variation_data_array_offset` from the selected table.
selected_gvar_glyph_variation_data_array_offset :: proc(self: ^Selected_Gvar) -> u32 {
	switch &table in self^ {
	case Gvar:
		return gvar_glyph_variation_data_array_offset(&table)
	case Gvar_Extended:
		return gvar_extended_glyph_variation_data_array_offset(&table)
	}
	return 0
}

// Returns `glyph_variation_data_offsets` from the selected table.
selected_gvar_glyph_variation_data_offsets :: proc(self: ^Selected_Gvar) -> Computed_Array(U16_Or32, Gvar_Flags) {
	switch &table in self^ {
	case Gvar:
		return gvar_glyph_variation_data_offsets(&table)
	case Gvar_Extended:
		return gvar_extended_glyph_variation_data_offsets(&table)
	}
	return {}
}

// Returns `offset_data` from the selected table.
selected_gvar_offset_data :: proc(self: ^Selected_Gvar) -> Font_Data {
	switch &table in self^ {
	case Gvar:
		return gvar_offset_data(&table)
	case Gvar_Extended:
		return gvar_extended_offset_data(&table)
	}
	return {}
}

// An entry of the glyph variation data offset array: the offset in bytes,
// whether the table stores it as a `u32` or as a `u16` of half its value.
U16_Or32 :: distinct u32

// impl(ComputeSize)
u16_or32_compute_size :: proc($T: typeid, args: Gvar_Flags) -> (size: int, err: Read_Error) where T == U16_Or32 {
	if .Long_Offsets in args {
		return 4, nil
	}
	return 2, nil
}

// impl(FontRead)
u16_or32_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: Gvar_Flags,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	U16_Or32 {
	if .Long_Offsets in args {
		v := font_data_read_at(data, u32, 0) or_return
		return U16_Or32(v), nil
	}
	v := font_data_read_at(data, u16, 0) or_return
	return U16_Or32(u32(v) * 2), nil
}

// impl(FontReadAt)
u16_or32_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: Gvar_Flags,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	U16_Or32 {
	return impl_font_read_at(T, data, offset, args)
}

// The header's minimum size guarantees that the split succeeds.
@(private = "file")
glyph_variation_data_header_raw_tuple_header_data :: proc(self: ^Glyph_Variation_Data_Header) -> Font_Data {
	range := glyph_variation_data_header_tuple_variation_headers_byte_range(self)
	data, _ := font_data_split_off(glyph_variation_data_header_offset_data(self), range.start)
	return data
}

// The header's minimum size guarantees that the split succeeds.
@(private = "file")
glyph_variation_data_header_extended_raw_tuple_header_data :: proc(
	self: ^Glyph_Variation_Data_Header_Extended,
) -> Font_Data {
	range := glyph_variation_data_header_extended_tuple_variation_headers_byte_range(self)
	data, _ := font_data_split_off(glyph_variation_data_header_extended_offset_data(self), range.start)
	return data
}

// Offset from the start of this table to the shared tuple records.
//
// The table's minimum size guarantees that the read succeeds.
gvar_shared_tuples_offset :: proc(self: ^Gvar) -> font_types.Offset32 {
	offset, _ := font_data_read_at(
		gvar_offset_data(self),
		font_types.Offset32,
		gvar_shared_tuples_offset_byte_range(self).start,
	)
	return offset
}

// Offset from the start of this table to the shared tuple records.
//
// The table's minimum size guarantees that the read succeeds.
gvar_extended_shared_tuples_offset :: proc(self: ^Gvar_Extended) -> font_types.Offset32 {
	offset, _ := font_data_read_at(
		gvar_extended_offset_data(self),
		font_types.Offset32,
		gvar_extended_shared_tuples_offset_byte_range(self).start,
	)
	return offset
}

// The original table.

// Returns the shared tuples, including an empty array when both the
// count and offset are zero.
gvar_shared_tuples :: proc(self: ^Gvar) -> (value: Shared_Tuples, err: Read_Error) {
	selected := Selected_Gvar(self^)
	return selected_gvar_shared_tuples(&selected)
}

// Return the raw data for this gid.
//
// If there is no variation data for the glyph, returns `ok = false` and no
// error.
gvar_data_for_gid :: proc(self: ^Gvar, gid: font_types.Glyph_Id) -> (data: Font_Data, err: Read_Error, ok: bool) {
	selected := Selected_Gvar(self^)
	return selected_gvar_data_for_gid(&selected, gid)
}

gvar_glyph_variation_data_for_range :: proc(
	self: ^Gvar,
	offset_range: Range(int),
) -> (
	data: Font_Data,
	err: Read_Error,
) {
	selected := Selected_Gvar(self^)
	return selected_gvar_glyph_variation_data_for_range(&selected, offset_range)
}

gvar_as_bytes :: proc(self: ^Gvar) -> []u8 {
	return gvar_offset_data(self).bytes
}

@(private)
gvar_data_range_for_gid :: proc(self: ^Gvar, gid: font_types.Glyph_Id) -> (range: Range(int), err: Read_Error) {
	selected := Selected_Gvar(self^)
	return selected_gvar_data_range_for_gid(&selected, gid)
}

// Get the variation data for a specific glyph.
//
// Returns `ok = false` and no error if there is no variation data for this
// glyph, and returns an error if there is data but it is malformed.
gvar_glyph_variation_data :: proc(
	self: ^Gvar,
	gid: font_types.Glyph_Id,
) -> (
	value: Glyph_Variation_Data,
	err: Read_Error,
	ok: bool,
) {
	selected := Selected_Gvar(self^)
	return selected_gvar_glyph_variation_data(&selected, gid)
}

// Computes the scalar for each shared tuple at `coords`, in table order,
// and returns how many were written.
//
// A tuple that does not apply at `coords` is written as zero, which is
// the value it contributes. Only the peak is used: a glyph naming a
// shared tuple may state its own range alongside it, and that range is
// not shared.
//
// `out` may be shorter than the table has shared tuples, and an
// unreadable table writes nothing. A reader computes whatever is
// missing.
gvar_compute_scalars :: proc(self: ^Gvar, coords: []font_types.F2_Dot14, out: []font_types.Fixed) -> int {
	selected := Selected_Gvar(self^)
	return selected_gvar_compute_scalars(&selected, coords, out)
}

// Returns the phantom point deltas for the given variation coordinates
// and glyph identifier, if variation data exists for the glyph.
//
// The resulting array will contain four deltas: `[left, right, top, bottom]`.
// `ok` is false if the glyph has no variation data or can't be read.
gvar_phantom_point_deltas :: proc(
	self: ^Gvar,
	glyf: ^Glyf,
	loca: ^Loca,
	coords: []font_types.F2_Dot14,
	glyph_id: font_types.Glyph_Id,
) -> (
	deltas: [4]font_types.Point(font_types.Fixed),
	ok: bool,
) {
	return gvar_phantom_point_deltas_with_scalars(self, glyf, loca, coords, {}, glyph_id)
}

// Returns the phantom point deltas for `glyph_id` at `coords`, reusing
// `scalars`.
//
// `scalars` holds one entry per shared tuple, from
// `gvar_compute_scalars`. It may be empty or cover
// only some of them; the rest are computed here.
gvar_phantom_point_deltas_with_scalars :: proc(
	self: ^Gvar,
	glyf: ^Glyf,
	loca: ^Loca,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
	glyph_id: font_types.Glyph_Id,
) -> (
	deltas: [4]font_types.Point(font_types.Fixed),
	ok: bool,
) {
	selected := Selected_Gvar(self^)
	return selected_gvar_phantom_point_deltas_with_scalars(&selected, glyf, loca, coords, scalars, glyph_id)
}

// The extended table.

// Returns the shared tuples, including an empty array when both the
// count and offset are zero.
gvar_extended_shared_tuples :: proc(self: ^Gvar_Extended) -> (value: Shared_Tuples, err: Read_Error) {
	selected := Selected_Gvar(self^)
	return selected_gvar_shared_tuples(&selected)
}

// Return the raw data for this gid.
//
// If there is no variation data for the glyph, returns `ok = false` and no
// error.
gvar_extended_data_for_gid :: proc(
	self: ^Gvar_Extended,
	gid: font_types.Glyph_Id,
) -> (
	data: Font_Data,
	err: Read_Error,
	ok: bool,
) {
	selected := Selected_Gvar(self^)
	return selected_gvar_data_for_gid(&selected, gid)
}

gvar_extended_glyph_variation_data_for_range :: proc(
	self: ^Gvar_Extended,
	offset_range: Range(int),
) -> (
	data: Font_Data,
	err: Read_Error,
) {
	selected := Selected_Gvar(self^)
	return selected_gvar_glyph_variation_data_for_range(&selected, offset_range)
}

gvar_extended_as_bytes :: proc(self: ^Gvar_Extended) -> []u8 {
	return gvar_extended_offset_data(self).bytes
}

@(private)
gvar_extended_data_range_for_gid :: proc(
	self: ^Gvar_Extended,
	gid: font_types.Glyph_Id,
) -> (
	range: Range(int),
	err: Read_Error,
) {
	selected := Selected_Gvar(self^)
	return selected_gvar_data_range_for_gid(&selected, gid)
}

// Get the variation data for a specific glyph.
//
// Returns `ok = false` and no error if there is no variation data for this
// glyph, and returns an error if there is data but it is malformed.
gvar_extended_glyph_variation_data :: proc(
	self: ^Gvar_Extended,
	gid: font_types.Glyph_Id,
) -> (
	value: Glyph_Variation_Data,
	err: Read_Error,
	ok: bool,
) {
	selected := Selected_Gvar(self^)
	return selected_gvar_glyph_variation_data(&selected, gid)
}

// Computes the scalar for each shared tuple at `coords`, in table order,
// and returns how many were written.
//
// A tuple that does not apply at `coords` is written as zero, which is
// the value it contributes. Only the peak is used: a glyph naming a
// shared tuple may state its own range alongside it, and that range is
// not shared.
//
// `out` may be shorter than the table has shared tuples, and an
// unreadable table writes nothing. A reader computes whatever is
// missing.
gvar_extended_compute_scalars :: proc(
	self: ^Gvar_Extended,
	coords: []font_types.F2_Dot14,
	out: []font_types.Fixed,
) -> int {
	selected := Selected_Gvar(self^)
	return selected_gvar_compute_scalars(&selected, coords, out)
}

// Returns the phantom point deltas for the given variation coordinates
// and glyph identifier, if variation data exists for the glyph.
//
// The resulting array will contain four deltas: `[left, right, top, bottom]`.
// `ok` is false if the glyph has no variation data or can't be read.
gvar_extended_phantom_point_deltas :: proc(
	self: ^Gvar_Extended,
	glyf: ^Glyf,
	loca: ^Loca,
	coords: []font_types.F2_Dot14,
	glyph_id: font_types.Glyph_Id,
) -> (
	deltas: [4]font_types.Point(font_types.Fixed),
	ok: bool,
) {
	return gvar_extended_phantom_point_deltas_with_scalars(self, glyf, loca, coords, {}, glyph_id)
}

// Returns the phantom point deltas for `glyph_id` at `coords`, reusing
// `scalars`.
//
// `scalars` holds one entry per shared tuple, from
// `gvar_extended_compute_scalars`. It may be empty or cover
// only some of them; the rest are computed here.
gvar_extended_phantom_point_deltas_with_scalars :: proc(
	self: ^Gvar_Extended,
	glyf: ^Glyf,
	loca: ^Loca,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
	glyph_id: font_types.Glyph_Id,
) -> (
	deltas: [4]font_types.Point(font_types.Fixed),
	ok: bool,
) {
	selected := Selected_Gvar(self^)
	return selected_gvar_phantom_point_deltas_with_scalars(&selected, glyf, loca, coords, scalars, glyph_id)
}

// Whichever of the two a font has.

// Returns the shared tuples, including an empty array when both the
// count and offset are zero.
selected_gvar_shared_tuples :: proc(self: ^Selected_Gvar) -> (value: Shared_Tuples, err: Read_Error) {
	count := selected_gvar_shared_tuple_count(self)
	axis_count := selected_gvar_axis_count(self)
	offset := selected_gvar_shared_tuples_offset(self)
	data := selected_gvar_offset_data(self)
	if count == 0 && offset == 0 {
		return shared_tuples_read(data, 0, axis_count)
	}
	return offset_resolve_with_args(offset, Shared_Tuples, data, Shared_Tuples_Args{count, axis_count})
}

// Return the raw data for this gid.
//
// If there is no variation data for the glyph, returns `ok = false` and no
// error.
selected_gvar_data_for_gid :: proc(
	self: ^Selected_Gvar,
	gid: font_types.Glyph_Id,
) -> (
	data: Font_Data,
	err: Read_Error,
	ok: bool,
) {
	range, range_err := selected_gvar_data_range_for_gid(self, gid)
	if range_err != nil || range_is_empty(range) {
		return {}, range_err, false
	}
	data, err = require_in_bounds(font_data_slice(selected_gvar_offset_data(self), range))
	return data, err, err == nil
}

selected_gvar_glyph_variation_data_for_range :: proc(
	self: ^Selected_Gvar,
	offset_range: Range(int),
) -> (
	data: Font_Data,
	err: Read_Error,
) {
	base := int(selected_gvar_glyph_variation_data_array_offset(self))
	start, start_overflow := intrinsics.overflow_add(base, offset_range.start)
	end, end_overflow := intrinsics.overflow_add(base, offset_range.end)
	if start_overflow || end_overflow {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	return require_in_bounds(font_data_slice(selected_gvar_offset_data(self), {start, end}))
}

selected_gvar_as_bytes :: proc(self: ^Selected_Gvar) -> []u8 {
	return selected_gvar_offset_data(self).bytes
}

@(private)
selected_gvar_data_range_for_gid :: proc(
	self: ^Selected_Gvar,
	gid: font_types.Glyph_Id,
) -> (
	range: Range(int),
	err: Read_Error,
) {
	start_index := int(gid)
	end_index, index_overflow := intrinsics.overflow_add(start_index, 1)
	if index_overflow {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	base := selected_gvar_glyph_variation_data_array_offset(self)
	offsets := selected_gvar_glyph_variation_data_offsets(self)
	start_offset := computed_array_get(&offsets, start_index) or_return
	end_offset := computed_array_get(&offsets, end_index) or_return
	start, start_overflow := intrinsics.overflow_add(base, u32(start_offset))
	end, end_overflow := intrinsics.overflow_add(base, u32(end_offset))
	if start_overflow || end_overflow {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	return {int(start), int(end)}, nil
}

// Get the variation data for a specific glyph.
//
// Returns `ok = false` and no error if there is no variation data for this
// glyph, and returns an error if there is data but it is malformed.
selected_gvar_glyph_variation_data :: proc(
	self: ^Selected_Gvar,
	gid: font_types.Glyph_Id,
) -> (
	value: Glyph_Variation_Data,
	err: Read_Error,
	ok: bool,
) {
	shared_tuples, shared_err := selected_gvar_shared_tuples(self)
	if shared_err != nil {
		return {}, shared_err, false
	}
	data, data_err, has_data := selected_gvar_data_for_gid(self, gid)
	if !has_data {
		return {}, data_err, false
	}
	axis_count := selected_gvar_axis_count(self)
	switch _ in self^ {
	case Gvar:
		value, err = glyph_variation_data_make(data, axis_count, shared_tuples)
	case Gvar_Extended:
		value, err = glyph_variation_data_make_extended(data, axis_count, shared_tuples)
	}
	return value, err, err == nil
}

// Computes the scalar for each shared tuple at `coords`, in table order,
// and returns how many were written.
//
// A tuple that does not apply at `coords` is written as zero, which is
// the value it contributes. Only the peak is used: a glyph naming a
// shared tuple may state its own range alongside it, and that range is
// not shared.
//
// `out` may be shorter than the table has shared tuples, and an
// unreadable table writes nothing. A reader computes whatever is
// missing.
selected_gvar_compute_scalars :: proc(
	self: ^Selected_Gvar,
	coords: []font_types.F2_Dot14,
	out: []font_types.Fixed,
) -> int {
	shared, shared_err := selected_gvar_shared_tuples(self)
	if shared_err != nil {
		slice.fill(out, NOT_COMPUTED)
		return 0
	}
	tuples := shared_tuples_tuples(&shared)
	axis_count := int(selected_gvar_axis_count(self))
	count := min(len(out), int(selected_gvar_shared_tuple_count(self)))
	for i in 0 ..< count {
		// An unreadable tuple ends the run. Entries already written
		// stay valid; the caller computes the rest.
		tuple, tuple_err := computed_array_get(&tuples, i)
		if tuple_err != nil {
			return i
		}
		scalar := font_types.FIXED_ZERO
		if tuple_len(&tuple) == axis_count {
			scalar = scalar_for(&tuple, nil, coords) or_else font_types.FIXED_ZERO
		}
		out[i] = scalar
	}
	// Mark the tail so a slice longer than the table is safe to read.
	slice.fill(out[count:], NOT_COMPUTED)
	return count
}

// Returns the phantom point deltas for the given variation coordinates
// and glyph identifier, if variation data exists for the glyph.
//
// The resulting array will contain four deltas: `[left, right, top, bottom]`.
// `ok` is false if the glyph has no variation data or can't be read.
selected_gvar_phantom_point_deltas :: proc(
	self: ^Selected_Gvar,
	glyf: ^Glyf,
	loca: ^Loca,
	coords: []font_types.F2_Dot14,
	glyph_id: font_types.Glyph_Id,
) -> (
	deltas: [4]font_types.Point(font_types.Fixed),
	ok: bool,
) {
	return selected_gvar_phantom_point_deltas_with_scalars(self, glyf, loca, coords, {}, glyph_id)
}

// Returns the phantom point deltas for `glyph_id` at `coords`, reusing
// `scalars`.
//
// `scalars` holds one entry per shared tuple, from
// `selected_gvar_compute_scalars`. It may be empty or cover
// only some of them; the rest are computed here.
selected_gvar_phantom_point_deltas_with_scalars :: proc(
	self: ^Selected_Gvar,
	glyf: ^Glyf,
	loca: ^Loca,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
	glyph_id: font_types.Glyph_Id,
) -> (
	deltas: [4]font_types.Point(font_types.Fixed),
	ok: bool,
) {
	// For any given glyph, there's only one outline that contributes to
	// metrics deltas (via "phantom points"). For simple glyphs, that is
	// the glyph itself. For composite glyphs, it is the last component
	// in the tree that has the USE_MY_METRICS flag set or, if there are
	// none, the composite glyph itself.
	//
	// This searches for the glyph that meets that criteria and also
	// returns the point count (for composites, this is the component
	// count), so that we know where the deltas for phantom points start
	// in the variation data.
	metrics_glyph_id, point_count, find_err := find_glyph_and_point_count(glyf, loca, glyph_id, 0)
	if find_err != nil {
		return
	}
	var_data, _, has_var_data := selected_gvar_glyph_variation_data(self, metrics_glyph_id)
	if !has_var_data {
		return
	}
	// Note that phantom points can never belong to a contour so we don't have
	// to handle the IUP case here.
	active := tuple_variation_data_active_tuples_at_with_scalars(&var_data, coords, scalars)
	for tuple, scalar in active_tuple_variation_iter_next(&active) {
		tuple := tuple
		tuple_deltas := tuple_variation_deltas(&tuple)
		for tuple_delta in tuple_delta_iter_next(&tuple_deltas) {
			ix := int(tuple_delta.position) - point_count
			if ix >= 0 && ix < len(deltas) {
				font_types.point_add_assign(
					&deltas[ix],
					glyph_delta_apply_scalar(font_types.Fixed, tuple_delta, scalar),
				)
			}
		}
	}
	return deltas, true
}

// The variation data of one glyph.

// Reads the layout of the original table.
@(private)
glyph_variation_data_make :: proc(
	data: Font_Data,
	axis_count: u16,
	shared_tuples: Shared_Tuples,
) -> (
	value: Glyph_Variation_Data,
	err: Read_Error,
) {
	return glyph_variation_data_make_with_format(data, axis_count, shared_tuples, false)
}

// Reads the layout of the extended table, with a 24-bit offset to the
// serialized data.
@(private)
glyph_variation_data_make_extended :: proc(
	data: Font_Data,
	axis_count: u16,
	shared_tuples: Shared_Tuples,
) -> (
	value: Glyph_Variation_Data,
	err: Read_Error,
) {
	return glyph_variation_data_make_with_format(data, axis_count, shared_tuples, true)
}

@(private = "file")
glyph_variation_data_make_with_format :: proc(
	data: Font_Data,
	axis_count: u16,
	shared_tuples: Shared_Tuples,
	extended: bool,
) -> (
	value: Glyph_Variation_Data,
	err: Read_Error,
) {
	shared_tuples := shared_tuples
	count: Tuple_Variation_Count
	header_data, serialized: Font_Data
	if extended {
		header := font_read_read(Glyph_Variation_Data_Header_Extended, data) or_return
		count = glyph_variation_data_header_extended_tuple_variation_count(&header)
		header_data = glyph_variation_data_header_extended_raw_tuple_header_data(&header)
		serialized = glyph_variation_data_header_extended_serialized_data(&header) or_return
	} else {
		header := font_read_read(Glyph_Variation_Data_Header, data) or_return
		count = glyph_variation_data_header_tuple_variation_count(&header)
		header_data = glyph_variation_data_header_raw_tuple_header_data(&header)
		serialized = glyph_variation_data_header_serialized_data(&header) or_return
	}

	// if there are shared point numbers, get them now
	shared_point_numbers: Maybe(Packed_Point_Numbers)
	if tuple_variation_count_shared_point_numbers(count) {
		packed, rest := packed_point_numbers_split_off_front(serialized)
		shared_point_numbers, serialized = packed, rest
	}

	return {
			tuple_count = count,
			axis_count = axis_count,
			shared_tuples = shared_tuples_tuples(&shared_tuples),
			shared_point_numbers = shared_point_numbers,
			header_data = header_data,
			serialized_data = serialized,
		},
		nil
}

// Delta information for a single point or component in a glyph.
Glyph_Delta :: struct {
	// The point or component index.
	position: u16,
	// The x delta.
	x_delta:  i32,
	// The y delta.
	y_delta:  i32,
}

// Applies a tuple scalar to this delta.
glyph_delta_apply_scalar :: proc($D: typeid, self: Glyph_Delta, scalar: font_types.Fixed) -> font_types.Point(D) {
	scalar_d := point_coord_from_fixed(D, scalar)
	return font_types.point_mul_scalar(
		font_types.Point(D){point_coord_from_i32(D, self.x_delta), point_coord_from_i32(D, self.y_delta)},
		scalar_d,
	)
}

// impl(TupleDelta)
glyph_delta_is_point :: proc($T: typeid) -> bool where T == Glyph_Delta {
	return true
}

// impl(TupleDelta)
glyph_delta_make :: proc($T: typeid, position: u16, x, y: i32) -> T where T == Glyph_Delta {
	return Glyph_Delta{position = position, x_delta = x, y_delta = y}
}

// Given a glyph identifier, searches for the glyph that contains the actual
// metrics for rendering.
//
// For simple glyphs, that is simply the requested glyph. For composites, it
// depends on the USE_MY_METRICS flag.
//
// Returns the resulting glyph identifier and the number of points (or
// components) in that glyph. This count represents the start of the phantom
// points.
@(private)
find_glyph_and_point_count :: proc(
	glyf: ^Glyf,
	loca: ^Loca,
	glyph_id: font_types.Glyph_Id,
	recurse_depth: int,
) -> (
	found_id: font_types.Glyph_Id,
	point_count: int,
	err: Read_Error,
) {
	if recurse_depth > MAX_RECURSION_DEPTH {
		return 0, 0, Read_Error_Malformed_Data("nesting too deep in composite glyph")
	}
	found := require_in_bounds(loca_get(loca, glyph_id, glyf)) or_return
	glyph, has_glyph := loca_glyph_into_glyph(found).?
	if !has_glyph {
		// Empty glyphs might still contain gvar data that
		// only affects phantom points
		return glyph_id, 0, nil
	}
	switch &g in glyph {
	case Simple_Glyph:
		// Simple glyphs always use their own metrics
		return glyph_id, simple_glyph_num_points(&g), nil
	case Composite_Glyph:
		// For composite glyphs, recurse into the glyph referenced by the
		// *last* component that has the USE_MY_METRICS flag set.
		// Otherwise, return the composite glyph itself and the number of
		// components as the point count.
		// https://learn.microsoft.com/en-us/typography/opentype/spec/gvar#point-numbers-and-processing-for-composite-glyphs
		count := 0
		inherit_metrics: Maybe(font_types.Glyph_Id)
		components := composite_glyph_component_glyphs_and_flags(&g)
		for component_id, flags in composite_glyph_component_glyphs_and_flags_next(&components) {
			count += 1
			if .Use_My_Metrics in flags {
				inherit_metrics = component_id
			}
		}
		if component, ok := inherit_metrics.?; ok {
			return find_glyph_and_point_count(glyf, loca, component, recurse_depth + 1)
		}
		return glyph_id, count, nil
	}
	return
}
