package mln_third_party_harfrust

// Reading and searching the coverage and class definition tables of
// ot_lookup_coverage.odin.

import "base:intrinsics"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Returns memory from `allocator`; free it with `coverage_array_destroy`.
@(private)
coverage_array_make :: proc(
	offsets: Offsets,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Coverage_Array,
	err: Exhausted,
) {
	offsets := offsets
	count := offsets_len(&offsets)
	// Charge the offset array whether or not it is cached. The matchers walk it
	// either way, and only the input is bounded by `MAX_CONTEXT_LENGTH`, so a long
	// lookahead or backtrack aliased across subtables would otherwise be walked at
	// every covered glyph for free.
	budget_work(budget, count) or_return
	if count > MAX_CONTEXT_LENGTH {
		return Coverage_Array_Uncached(offsets), .None
	}
	budget_alloc(budget, Coverage, count) or_return
	coverages := make([]Coverage, count, allocator)
	for &coverage, index in coverages {
		coverage = read_coverage(&offsets, index)
	}
	return Coverage_Array_Cached(coverages), .None
}

@(private)
coverage_array_len :: proc(self: ^Coverage_Array) -> int {
	switch &array in self {
	case Coverage_Array_Cached:
		return len(array)
	case Coverage_Array_Uncached:
		return offsets_len((^Offsets)(&array))
	}
	return 0
}

// Values for a match function that looks up a coverage for each position.
@(private)
coverage_array_match_values :: proc(self: ^Coverage_Array) -> Match_Values {
	return {count = coverage_array_len(self)}
}

@(private)
coverage_array_is_empty :: proc(self: ^Coverage_Array) -> bool {
	return coverage_array_len(self) == 0
}

// Missing or unreadable coverages cover no glyphs, in either form.
@(private)
coverage_array_get :: #force_inline proc(self: ^Coverage_Array, index: int) -> Coverage {
	switch &array in self {
	case Coverage_Array_Cached:
		return array[index] if index >= 0 && index < len(array) else nil
	case Coverage_Array_Uncached:
		return read_coverage((^Offsets)(&array), index)
	}
	return nil
}

// The coverage at `index` of `offsets`, which is empty if it is null or
// can't be read. Kept out of line so that the cached arrays of short
// contexts, which are nearly all of them, inline into the matchers.
@(private = "file")
read_coverage :: #force_no_inline proc(offsets: ^Offsets, index: int) -> Coverage {
	data, ok := offsets_data(offsets, index)
	if !ok {
		return nil
	}
	return coverage_make(read_fonts.font_read_read(read_fonts.Coverage_Table, data))
}

// The range of `gid` among sorted ranges of glyphs, whose first and last
// glyphs `bounds` gives; `ok` is false if none holds it.
@(private = "file")
find_range :: #force_inline proc(
	ranges: []$T,
	gid: $G,
	$bounds: proc(range: T) -> (start: G, end: G),
) -> (
	range: T,
	ok: bool,
) {
	index := support.binary_search_by(ranges, gid, proc(range: T, gid: G) -> slice.Ordering {
		start, end := bounds(range)
		if end < gid {
			return .Less
		}
		if start > gid {
			return .Greater
		}
		return .Equal
	}) or_return
	return ranges[index], true
}

@(private = "file")
range_record_bounds :: proc(r: read_fonts.Range_Record) -> (start: u32, end: u32) {
	return u32(read_fonts.range_record_start_glyph_id(r)), u32(read_fonts.range_record_end_glyph_id(r))
}

@(private = "file")
range_record2_bounds :: proc(r: read_fonts.Range_Record2) -> (start: u32, end: u32) {
	return font_types.glyph_id24_to_u32(
		read_fonts.range_record2_start_glyph_id(r),
	), font_types.glyph_id24_to_u32(read_fonts.range_record2_end_glyph_id(r))
}

@(private = "file")
class_range_record_bounds :: proc(r: read_fonts.Class_Range_Record) -> (start: u32, end: u32) {
	return u32(read_fonts.class_range_record_start_glyph_id(r)), u32(read_fonts.class_range_record_end_glyph_id(r))
}

@(private = "file")
class_range_record2_bounds :: proc(r: read_fonts.Class_Range_Record2) -> (start: u32, end: u32) {
	return font_types.glyph_id24_to_u32(
		read_fonts.class_range_record2_start_glyph_id(r),
	), font_types.glyph_id24_to_u32(read_fonts.class_range_record2_end_glyph_id(r))
}

// Takes the two results of the proc that reads the table: an unreadable one
// makes a coverage without glyphs. The result borrows from the font.
@(private)
coverage_make :: proc(table: read_fonts.Coverage_Table, err: read_fonts.Read_Error) -> Coverage {
	if err != nil {
		return nil
	}
	table := table
	switch &format in table {
	case read_fonts.Coverage_Format1:
		return read_fonts.coverage_format1_glyph_array(&format)
	case read_fonts.Coverage_Format2:
		return read_fonts.coverage_format2_range_records(&format)
	case read_fonts.Coverage_Format3:
		return read_fonts.coverage_format3_glyph_array(&format)
	case read_fonts.Coverage_Format4:
		return read_fonts.coverage_format4_range_records(&format)
	}
	return nil
}

// A coverage that must be present; `ok` is false if it can't be read.
@(private)
coverage_required :: proc(
	table: read_fonts.Coverage_Table,
	err: read_fonts.Read_Error,
) -> (
	coverage: Coverage,
	ok: bool,
) {
	coverage = coverage_make(table, err)
	return coverage, coverage != nil
}

@(private)
coverage_is_none :: proc "contextless" (self: ^Coverage) -> bool {
	return self^ == nil
}

// `gid` in 16 bits. Unlike font_types' `glyph_id16_try_from_glyph_id`, a miss
// leaves no error text in temp memory.
@(private = "file")
glyph_id16_of :: #force_inline proc(gid: font_types.Glyph_Id) -> (glyph: font_types.Glyph_Id16, ok: bool) {
	raw := u32(gid)
	if raw > u32(max(u16)) {
		return {}, false
	}
	return font_types.Glyph_Id16(u16(raw)), true
}

// The coverage index of `gid`; `ok` is false if it isn't covered.
@(private)
coverage_get :: #force_inline proc(self: ^Coverage, gid: font_types.Glyph_Id) -> (index: u32, ok: bool) {
	switch coverage in self {
	case []font_types.Big_Endian(font_types.Glyph_Id16):
		gid16 := glyph_id16_of(gid) or_return
		position := support.binary_search_by(
			coverage,
			gid16,
			proc(glyph: font_types.Big_Endian(font_types.Glyph_Id16), gid: font_types.Glyph_Id16) -> slice.Ordering {
				return slice.cmp(font_types.big_endian_get(glyph), gid)
			},
		) or_return
		return u32(position), true
	case []read_fonts.Range_Record:
		gid16 := glyph_id16_of(gid) or_return
		range := find_range(coverage, u32(gid16), range_record_bounds) or_return
		// Subtract first so the index can't overflow on the way.
		sum, overflow := intrinsics.overflow_add(
			read_fonts.range_record_start_coverage_index(range),
			u16(gid16) - u16(read_fonts.range_record_start_glyph_id(range)),
		)
		return (0 if overflow else u32(sum)), !overflow
	case []font_types.Big_Endian(font_types.Glyph_Id24), []read_fonts.Range_Record2:
		return coverage_get_wide(self, gid)
	}
	return 0, false
}

// The 24-bit formats share one call, which keeps the inlined lookups of the
// original formats as small as they were.
@(private = "file")
coverage_get_wide :: #force_no_inline proc(self: ^Coverage, gid: font_types.Glyph_Id) -> (index: u32, ok: bool) {
	#partial switch coverage in self {
	case []font_types.Big_Endian(font_types.Glyph_Id24):
		return glyphs24_index(coverage, gid)
	case []read_fonts.Range_Record2:
		return ranges24_index(coverage, gid)
	case:
		return 0, false
	}
}

// The number of bits in the length of the array searched.
@(private = "file")
length_bits :: proc "contextless" (length: int) -> u32 {
	return 32 - intrinsics.count_leading_zeros(u32(length))
}

// The cost of looking up a glyph: the number of bits in the length of the
// array searched.
@(private)
coverage_cost :: proc(self: ^Coverage) -> u32 {
	switch coverage in self {
	case []font_types.Big_Endian(font_types.Glyph_Id16):
		return length_bits(len(coverage))
	case []read_fonts.Range_Record:
		return length_bits(len(coverage))
	case []font_types.Big_Endian(font_types.Glyph_Id24):
		return length_bits(len(coverage))
	case []read_fonts.Range_Record2:
		return length_bits(len(coverage))
	}
	return 0
}

@(private)
coverage_covers :: proc(self: ^Coverage, gid: font_types.Glyph_Id) -> bool {
	_, ok := coverage_get(self, gid)
	return ok
}

// The glyphs covered, or every glyph if the table is missing.
@(private)
coverage_digest :: proc(self: ^Coverage, budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	set: Set_Digest
	switch coverage in self {
	case []font_types.Big_Endian(font_types.Glyph_Id16):
		budget_work(budget, len(coverage)) or_return
		for glyph in coverage {
			set_digest_add(&set, u32(font_types.big_endian_get(glyph)))
		}
	case []read_fonts.Range_Record:
		budget_work(budget, len(coverage)) or_return
		for range in coverage {
			set_digest_add_range(&set, range_record_bounds(range))
		}
	case []font_types.Big_Endian(font_types.Glyph_Id24):
		budget_work(budget, len(coverage)) or_return
		for glyph in coverage {
			set_digest_add(&set, font_types.glyph_id24_to_u32(font_types.big_endian_get(glyph)))
		}
	case []read_fonts.Range_Record2:
		budget_work(budget, len(coverage)) or_return
		for range in coverage {
			set_digest_add_range(&set, range_record2_bounds(range))
		}
	case:
		return SET_DIGEST_FULL, .None
	}
	return set, .None
}

@(private = "file")
glyphs24_index :: proc(
	glyphs: []font_types.Big_Endian(font_types.Glyph_Id24),
	gid: font_types.Glyph_Id,
) -> (
	index: u32,
	ok: bool,
) {
	gid24 := font_types.glyph_id24_make_checked(u32(gid)) or_return
	position := support.binary_search_by(
		glyphs,
		gid24,
		proc(glyph: font_types.Big_Endian(font_types.Glyph_Id24), gid: font_types.Glyph_Id24) -> slice.Ordering {
			return slice.cmp(
				font_types.glyph_id24_to_u32(font_types.big_endian_get(glyph)),
				font_types.glyph_id24_to_u32(gid),
			)
		},
	) or_return
	return u32(position), true
}

@(private = "file")
ranges24_index :: proc(ranges: []read_fonts.Range_Record2, gid: font_types.Glyph_Id) -> (index: u32, ok: bool) {
	gid := u32(gid)
	range := find_range(ranges, gid, range_record2_bounds) or_return
	sum, overflow := intrinsics.overflow_add(
		font_types.uint24_to_u32(read_fonts.range_record2_start_coverage_index(range)),
		gid - font_types.glyph_id24_to_u32(read_fonts.range_record2_start_glyph_id(range)),
	)
	if overflow || sum > font_types.uint24_to_u32(font_types.UINT24_MAX) {
		return 0, false
	}
	return sum, true
}

// Takes the two results of the proc that reads the table: an unreadable one
// puts every glyph in class 0. The result borrows from the font.
@(private)
class_def_make :: proc(table: read_fonts.Class_Def, err: read_fonts.Read_Error) -> Class_Def {
	if err != nil {
		return nil
	}
	table := table
	switch &format in table {
	case read_fonts.Class_Def_Format1:
		return Class_Def_Array {
			start = u16(read_fonts.class_def_format1_start_glyph_id(&format)),
			classes = read_fonts.class_def_format1_class_value_array(&format),
		}
	case read_fonts.Class_Def_Format2:
		return read_fonts.class_def_format2_class_range_records(&format)
	case read_fonts.Class_Def_Format3:
		return Class_Def_Array24 {
			start = font_types.glyph_id24_to_u32(read_fonts.class_def_format3_start_glyph_id(&format)),
			classes = read_fonts.class_def_format3_class_value_array(&format),
		}
	case read_fonts.Class_Def_Format4:
		return read_fonts.class_def_format4_class_range_records(&format)
	}
	return nil
}

@(private)
class_def_is_none :: proc "contextless" (self: ^Class_Def) -> bool {
	return self^ == nil
}

// The class of `gid`.
@(private)
class_def_get :: #force_inline proc(self: ^Class_Def, gid: font_types.Glyph_Id) -> u32 {
	switch &class_def in self {
	case Class_Def_Array:
		glyph := u32(gid)
		start := u32(class_def.start)
		if glyph < start || int(glyph - start) >= len(class_def.classes) {
			return 0
		}
		return u32(font_types.big_endian_get(class_def.classes[glyph - start]))
	case []read_fonts.Class_Range_Record:
		gid16, narrow := glyph_id16_of(gid)
		if !narrow {
			return 0
		}
		range, ok := find_range(class_def, u32(gid16), class_range_record_bounds)
		return u32(read_fonts.class_range_record_class(range)) if ok else 0
	case Class_Def_Array24, []read_fonts.Class_Range_Record2:
		return class_def_get_wide(self, gid)
	}
	return 0
}

@(private = "file")
class_def_get_wide :: #force_no_inline proc(self: ^Class_Def, gid: font_types.Glyph_Id) -> u32 {
	#partial switch &class_def in self {
	case Class_Def_Array24:
		return array24_class(class_def.start, class_def.classes, gid)
	case []read_fonts.Class_Range_Record2:
		return ranges24_class(class_def, gid)
	case:
		return 0
	}
}

// The cost of looking up a glyph, which decides which subtable gets the
// glyph-info class cache.
@(private)
class_def_cost :: proc(self: ^Class_Def) -> u32 {
	switch class_def in self {
	case Class_Def_Array, Class_Def_Array24:
		return 1
	case []read_fonts.Class_Range_Record:
		return length_bits(len(class_def))
	case []read_fonts.Class_Range_Record2:
		return length_bits(len(class_def))
	}
	return 0
}

// Adds the glyphs of `class` to `digest`. Class 0 holds every glyph not
// listed, so it adds all of them.
@(private)
class_def_add_class_to :: proc(
	self: ^Class_Def,
	digest: ^Set_Digest,
	class: u32,
	budget: ^Budget,
) -> (
	err: Exhausted,
) {
	if class == 0 {
		digest^ = SET_DIGEST_FULL
		return .None
	}
	switch &class_def in self {
	case Class_Def_Array:
		budget_work(budget, len(class_def.classes)) or_return
		for value, index in class_def.classes {
			if u32(font_types.big_endian_get(value)) == class {
				set_digest_add(digest, u32(intrinsics.saturating_add(class_def.start, u16(index))))
			}
		}
	case []read_fonts.Class_Range_Record:
		budget_work(budget, len(class_def)) or_return
		for range in class_def {
			if u32(read_fonts.class_range_record_class(range)) == class {
				start, end := class_range_record_bounds(range)
				budget_work(budget, max(int(end) - int(start), 0) + 1) or_return
				for glyph in start ..= end {
					set_digest_add(digest, glyph)
				}
			}
		}
	case Class_Def_Array24:
		budget_work(budget, len(class_def.classes)) or_return
		for value, index in class_def.classes {
			if font_types.uint24_to_u32(font_types.big_endian_get(value)) == class {
				set_digest_add(digest, intrinsics.saturating_add(class_def.start, u32(index)))
			}
		}
	case []read_fonts.Class_Range_Record2:
		budget_work(budget, len(class_def)) or_return
		for range in class_def {
			if u32(read_fonts.class_range_record2_class(range)) == class {
				start, end := class_range_record2_bounds(range)
				budget_work(budget, max(int(end) - int(start), 0) + 1) or_return
				for glyph in start ..= end {
					set_digest_add(digest, glyph)
				}
			}
		}
	}
	return .None
}

@(private = "file")
array24_class :: proc(
	start: u32,
	classes: []font_types.Big_Endian(font_types.Uint24),
	gid: font_types.Glyph_Id,
) -> u32 {
	glyph := u32(gid)
	if glyph < start || int(glyph - start) >= len(classes) {
		return 0
	}
	return font_types.uint24_to_u32(font_types.big_endian_get(classes[glyph - start]))
}

@(private = "file")
ranges24_class :: proc(ranges: []read_fonts.Class_Range_Record2, gid: font_types.Glyph_Id) -> u32 {
	range, ok := find_range(ranges, u32(gid), class_range_record2_bounds)
	return u32(read_fonts.class_range_record2_class(range)) if ok else 0
}
