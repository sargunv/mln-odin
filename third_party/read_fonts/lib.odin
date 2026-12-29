// Package read_fonts reads OpenType, Type 1 and CFF fonts. It has the code of
// the read-fonts crate 0.47.0 (MIT or Apache-2.0).
//
// There are two levels. A table type, such as `Cmap` or `Glyf`, gives raw
// access to the data as the OpenType specification
// (https://learn.microsoft.com/en-us/typography/opentype/spec/) describes it; a
// `Font_Ref` or a `Tables` finds the tables of a font. A `Font` (the
// `model_*.odin` files) is a font at a location in its design space, with its
// character map, metrics, outlines, bitmaps and color glyphs. Scaling, hinting
// and shaping are skrifa's and harfrust's.
//
// A `Font_Data`, a table and a record borrow the font's bytes, and are valid
// until these are freed. Reading a table allocates nothing.
//
// Each table has a `<table>_min_byte_range`, the range of the bytes that it has
// at least, and a `<table>_min_table_bytes`, those bytes.
//
// Reading a type goes through proc groups:
//
// - `font_read_read_with_args($T, data, args)` reads a `T` at the start of
//   `data`, and `font_read_read` one that needs no arguments. `args` is what
//   the size or the format of a `T` depends on, a number or a struct.
// - `font_read_at_read_at($T, data, offset, args)` reads a `T` that resolves
//   offsets against all of `data`.
// - `compute_size($T, args)` is the size of a `T`, and
//   `var_size_read_len_at($T, data, pos)` that of the `T` at `pos`, if it says
//   its own.
// - `top_level_table_tag($T)` is a table's tag, and
//   `table_provider_data_for_tag` the data of a font's table.
//
// A field that a version or a format of a table may lack is `(value, ok)`; an
// offset that may be null and may fail to resolve is `(value, err, ok)`. An
// iterator is advanced with its `_next` proc. Offsets and lengths are `int`;
// one that no font can hold reads as out of bounds.
package mln_third_party_read_fonts

import "base:intrinsics"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

// `start..<end`.
Range :: struct($T: typeid) {
	start: T,
	end:   T,
}

// Whether no value lies in the range.
range_is_empty :: proc "contextless" (r: Range($T)) -> bool {
	return !(r.start < r.end)
}

// The number of values, 0 when `end <= start`.
range_len :: proc "contextless" (r: Range($T)) -> T {
	return r.end - r.start if r.end > r.start else 0
}

// `a - b`, or 0 when `b > a`.
@(private)
usize_saturating_sub :: #force_inline proc "contextless" (a, b: int) -> int {
	return a - b if a > b else 0
}

// `a + b`, or `max(int)` when it overflows.
@(private)
usize_saturating_add :: #force_inline proc "contextless" (a, b: int) -> int {
	return intrinsics.saturating_add(a, b)
}

// `a * b`, or `max(int)` when it overflows.
@(private)
usize_saturating_mul :: #force_inline proc "contextless" (a, b: int) -> int {
	product, overflow := intrinsics.overflow_mul(a, b)
	if overflow || product < 0 {
		return max(int)
	}
	return product
}

// `value`, or 0 when it is negative or does not fit.
@(private)
try_into_usize :: #force_inline proc "contextless" (value: $T) -> int where intrinsics.type_is_integer(T) {
	when intrinsics.type_is_unsigned(T) {
		if u64(value) > u64(max(int)) {
			return 0
		}
		return int(value)
	} else {
		if value < 0 || i64(value) > i64(max(int)) {
			return 0
		}
		return int(value)
	}
}

@(private)
transforms_subtract :: proc "contextless" (lhs: $T, rhs: $U) -> int {
	return usize_saturating_sub(try_into_usize(lhs), try_into_usize(rhs))
}

@(private)
transforms_add :: proc "contextless" (lhs: $T, rhs: $U) -> int {
	return intrinsics.saturating_add(try_into_usize(lhs), try_into_usize(rhs))
}

@(private)
transforms_add_multiply :: proc "contextless" (a: $T, b: $U, c_: $V) -> int {
	return usize_saturating_mul(intrinsics.saturating_add(try_into_usize(a), try_into_usize(b)), try_into_usize(c_))
}

@(private)
transforms_half :: proc "contextless" (val: $T) -> int {
	return try_into_usize(val) / 2
}

@(private)
transforms_subtract_add_two :: proc "contextless" (lhs: $T, rhs: $U) -> int {
	return intrinsics.saturating_add(usize_saturating_sub(try_into_usize(lhs), try_into_usize(rhs)), 2)
}

// Each table has `<t>_resolve_offset($R, self, offset)`, which resolves an
// offset from the start of the table, and `<t>_offset_data(self)`, which
// returns the table's raw data.

// Reference to the content of a font or font collection file.
File :: union #no_nil {
	// A single font.
	Font_Ref,
	// A collection of fonts.
	Collection,
}

// Creates a new reference to a file representing a font or font collection.
file_make :: proc(data: []u8) -> (file: File, err: Read_Error) {
	if collection, collection_err := collection_make(data); collection_err == nil {
		return collection, nil
	}
	font := font_ref_make(data) or_return
	return font, nil
}

// The fonts contained in the file.
File_Fonts_Iter :: struct {
	// The single font, yielded once.
	one:     Font_Ref,
	has_one: bool,
	// The collection's fonts.
	two:     Collection_Iter,
	has_two: bool,
}

// Returns an iterator over the fonts contained in the file.
file_fonts :: proc(self: ^File) -> (it: File_Fonts_Iter) {
	switch &file in self {
	case Font_Ref:
		it.one = file
		it.has_one = true
	case Collection:
		it.two = collection_iter(&file)
		it.has_two = true
	}
	return
}

// The next font: the collection's fonts, then the single one.
file_fonts_next :: proc(it: ^File_Fonts_Iter) -> (font: Font_Ref, err: Read_Error, ok: bool) {
	if it.has_two {
		font, err, ok = collection_iter_next(&it.two)
		if ok {
			return
		}
		it.has_two = false
	}
	if it.has_one {
		it.has_one = false
		return it.one, nil, true
	}
	return
}

// Reference to the content of a font collection file.
Collection :: struct {
	data:    Font_Data,
	offsets: []font_types.Big_Endian(u32), // Borrowed: valid until the font data is freed.
}

// Creates a new reference to a font collection.
collection_make :: proc(data: []u8) -> (collection: Collection, err: Read_Error) {
	data := Font_Data{data}
	header := font_read_read(TTC_Header, data) or_return
	if ttc_header_ttc_tag(&header) != font_types.TTC_HEADER_TAG {
		return {}, Read_Error_Invalid_Ttc(ttc_header_ttc_tag(&header))
	}
	count := int(ttc_header_num_fonts(&header))
	size, mul_overflow := intrinsics.overflow_mul(count, 4)
	legacy_end, add_overflow := intrinsics.overflow_add(size, 12)
	if mul_overflow || add_overflow {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	version := ttc_header_version(&header)
	offsets: []font_types.Big_Endian(u32)
	if (version.major == 1 || version.major == 2) && version.minor >= 1 {
		// ISO/IEC 14496-22:2026 places the extended directory list
		// after the original list and, for version 2.1, the three DSIG
		// fields.
		count_pos, count_overflow := intrinsics.overflow_add(legacy_end, 12 if version.major == 2 else 0)
		if count_overflow {
			return {}, Read_Error_Out_Of_Bounds{}
		}
		count2 := font_data_read_at(data, u32, count_pos) or_return
		start, start_overflow := intrinsics.overflow_add(count_pos, 4)
		if start_overflow {
			return {}, Read_Error_Out_Of_Bounds{}
		}
		size2, size_overflow := intrinsics.overflow_mul(int(count2), 4)
		end, end_overflow := intrinsics.overflow_add(start, size2)
		if size_overflow || end_overflow {
			return {}, Read_Error_Out_Of_Bounds{}
		}
		offsets = font_data_read_array(data, font_types.Big_Endian(u32), {start, end}) or_return
	} else {
		offsets = font_data_read_array(data, font_types.Big_Endian(u32), {12, legacy_end}) or_return
	}
	return {data, offsets}, nil
}

// Returns the number of fonts in the collection.
collection_len :: proc(self: ^Collection) -> u32 {
	return u32(len(self.offsets))
}

// Returns true if the collection is empty.
collection_is_empty :: proc(self: ^Collection) -> bool {
	return collection_len(self) == 0
}

// Returns the font in the collection at the specified index.
collection_get :: proc(self: ^Collection, index: u32) -> (font: Font_Ref, err: Read_Error) {
	if int(index) >= len(self.offsets) {
		return {}, Read_Error_Invalid_Collection_Index(index)
	}
	offset := int(font_types.big_endian_get(self.offsets[index]))
	table_dir_data := require_in_bounds(font_data_split_off(self.data, offset)) or_return
	table_directory := font_read_read(Table_Directory, table_dir_data) or_return
	return font_ref_with_table_directory(self.data, table_directory, index, true)
}

// The fonts in the collection.
Collection_Iter :: struct {
	collection: Collection,
	index:      u32,
	count:      u32,
}

// Returns an iterator over the fonts in the collection.
collection_iter :: proc(self: ^Collection) -> Collection_Iter {
	return {collection = self^, count = collection_len(self)}
}

collection_iter_next :: proc(it: ^Collection_Iter) -> (font: Font_Ref, err: Read_Error, ok: bool) {
	if it.index >= it.count {
		return
	}
	ix := it.index
	it.index += 1
	font, err = collection_get(&it.collection, ix)
	return font, err, true
}

@(private)
table_directory_is_sorted :: proc(self: ^Table_Directory) -> bool {
	last_tag := font_types.Tag([4]u8{})

	for rec in table_directory_table_records(self) {
		tag := table_record_tag(rec)
		if font_types.tag_cmp(tag, last_tag) != .Greater {
			return false
		}

		last_tag = tag
	}

	return true
}

// Reference to an in-memory font, whose tables are read from a borrowed slice.
Font_Ref :: struct {
	data:                   Font_Data,
	table_directory:        Table_Directory,
	// The index of this font in a TrueType collection
	ttc_index:              u32,
	// Whether this font is a member of a TrueType collection.
	in_ttc:                 bool,
	// Whether the table directory is sorted and thus we can use binary search for
	// finding table records. In principle, fonts are required to have a sorted
	// table directory, but certain fonts don't seem to follow that requirement.
	table_directory_sorted: bool,
}

// Creates a new reference to an in-memory font backed by the given data.
//
// The data must be a single font (not a font collection) and must begin with a
// table directory to be considered valid.
//
// To load a font from a font collection, use `font_ref_from_index` instead.
font_ref_make :: proc(data: []u8) -> (font: Font_Ref, err: Read_Error) {
	data := Font_Data{data}
	table_directory := font_read_read(Table_Directory, data) or_return
	return font_ref_with_table_directory(data, table_directory, 0, false)
}

// Creates a new reference to an in-memory font at the specified index
// backed by the given data.
//
// The data slice must begin with either a table directory or a ttc header
// to be considered valid.
//
// In other words, this accepts either font collection (ttc) or single
// font (ttf/otf) files. If a single font file is provided, the index
// parameter must be 0.
font_ref_from_index :: proc(data: []u8, index: u32) -> (font: Font_Ref, err: Read_Error) {
	file := file_make(data) or_return
	switch &f in file {
	case Font_Ref:
		if index == 0 {
			return f, nil
		}
		return {}, Read_Error_Invalid_Collection_Index(index)
	case Collection:
		return collection_get(&f, index)
	}
	return
}

// If the font is in a TrueType collection (ttc) file, returns the index
// of the font in that collection.
font_ref_ttc_index :: proc(self: ^Font_Ref) -> (index: u32, ok: bool) {
	if self.in_ttc {
		return self.ttc_index, true
	}
	return {}, false
}

// Returns the data for the table with the specified tag, if present.
font_ref_table_data :: proc(self: ^Font_Ref, tag: font_types.Tag) -> (data: Font_Data, ok: bool) {
	records := table_directory_table_records(&self.table_directory)
	idx: int
	found: bool
	if self.table_directory_sorted {
		idx, found = support.binary_search_by(
			records,
			tag,
			proc(rec: Table_Record, tag: font_types.Tag) -> slice.Ordering {
				return font_types.tag_cmp(font_types.big_endian_get(rec.tag), tag)
			},
		)
	} else {
		for rec, i in records {
			if font_types.big_endian_get(rec.tag) == tag {
				idx, found = i, true
				break
			}
		}
	}
	if !found || idx >= len(records) {
		return
	}
	record := records[idx]
	start := offset32_to_usize(font_types.Offset32(table_record_offset(record)))
	if start == 0 {
		return
	}
	len_ := int(table_record_length(record))
	end, overflow := intrinsics.overflow_add(start, len_)
	if overflow {
		return
	}
	return font_data_slice(self.data, {start, end})
}

// Every font in some font data.
Font_Ref_Fonts_Iter :: struct {
	data:  []u8, // Borrowed: valid until the font data is freed.
	idx:   u32,
	count: u32,
}

// Returns an iterator over all of the available fonts in
// the given font data.
font_ref_fonts :: proc(data: []u8) -> Font_Ref_Fonts_Iter {
	count: u32
	if file, err := file_make(data); err == nil {
		switch &f in file {
		case Font_Ref:
			count = 1
		case Collection:
			count = collection_len(&f)
		}
	}
	return {data = data, count = count}
}

font_ref_fonts_next :: proc(it: ^Font_Ref_Fonts_Iter) -> (font: Font_Ref, err: Read_Error, ok: bool) {
	if it.idx >= it.count {
		return
	}
	idx := it.idx
	it.idx += 1
	font, err = font_ref_from_index(it.data, idx)
	return font, err, true
}

// `ttc_index` counts only with `in_ttc`.
@(private = "file")
font_ref_with_table_directory :: proc(
	data: Font_Data,
	table_directory: Table_Directory,
	ttc_index: u32,
	in_ttc: bool,
) -> (
	font: Font_Ref,
	err: Read_Error,
) {
	table_directory := table_directory
	sfnt_version := table_directory_sfnt_version(&table_directory)
	if sfnt_version != font_types.TT_SFNT_VERSION &&
	   sfnt_version != font_types.CFF_SFNT_VERSION &&
	   sfnt_version != font_types.TRUE_SFNT_VERSION {
		return {}, Read_Error_Invalid_Sfnt(sfnt_version)
	}
	return {
			data = data,
			table_directory = table_directory,
			ttc_index = ttc_index if in_ttc else 0,
			in_ttc = in_ttc,
			table_directory_sorted = table_directory_is_sorted(&table_directory),
		},
		nil
}

// impl(TableProvider)
font_ref_data_for_tag :: proc(self: ^Font_Ref, tag: font_types.Tag) -> (data: Font_Data, ok: bool) {
	return font_ref_table_data(self, tag)
}
