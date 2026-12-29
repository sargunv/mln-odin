package mln_third_party_read_fonts

// Header-selected lookup lists and offset arrays of more than one width.

import font_types "mln:third_party/font_types"

// An offset array whose serialized offsets have one of the layout widths: 16,
// 24 or 32 bits.
Layout_Offset_Array :: union($T: typeid) #no_nil {
	Array_Of_Offsets(T, font_types.Offset16, struct {}),
	Array_Of_Offsets(T, font_types.Offset24, struct {}),
	Array_Of_Offsets(T, font_types.Offset32, struct {}),
}

// Returns the number of offsets.
layout_offset_array_len :: proc(self: ^Layout_Offset_Array($T)) -> int {
	switch &array in self {
	case Array_Of_Offsets(T, font_types.Offset16, struct {}):
		return array_of_offsets_len(&array)
	case Array_Of_Offsets(T, font_types.Offset24, struct {}):
		return array_of_offsets_len(&array)
	case Array_Of_Offsets(T, font_types.Offset32, struct {}):
		return array_of_offsets_len(&array)
	}
	return 0
}

// Returns `true` if there are no offsets.
layout_offset_array_is_empty :: proc(self: ^Layout_Offset_Array($T)) -> bool {
	return layout_offset_array_len(self) == 0
}

// Resolves the offset at `index`.
layout_offset_array_get :: proc(self: ^Layout_Offset_Array($T), index: int) -> (value: T, err: Read_Error) {
	switch &array in self {
	case Array_Of_Offsets(T, font_types.Offset16, struct {}):
		return array_of_offsets_get(&array, index)
	case Array_Of_Offsets(T, font_types.Offset24, struct {}):
		return array_of_offsets_get(&array, index)
	case Array_Of_Offsets(T, font_types.Offset32, struct {}):
		return array_of_offsets_get(&array, index)
	}
	return
}

// Each offset's target, resolved as it is encountered. Exactly one of the three
// iterators is set, by width.
Layout_Offset_Array_Iter :: struct($T: typeid) {
	one:   Maybe(Array_Of_Offsets_Iter(T, font_types.Offset16, struct {})),
	two:   Maybe(Array_Of_Offsets_Iter(T, font_types.Offset24, struct {})),
	three: Maybe(Array_Of_Offsets_Iter(T, font_types.Offset32, struct {})),
}

// Iterates over the resolved offsets.
layout_offset_array_iter :: proc(self: ^Layout_Offset_Array($T)) -> Layout_Offset_Array_Iter(T) {
	it: Layout_Offset_Array_Iter(T)
	switch &array in self {
	case Array_Of_Offsets(T, font_types.Offset16, struct {}):
		it.one = array_of_offsets_iter(&array)
	case Array_Of_Offsets(T, font_types.Offset24, struct {}):
		it.two = array_of_offsets_iter(&array)
	case Array_Of_Offsets(T, font_types.Offset32, struct {}):
		it.three = array_of_offsets_iter(&array)
	}
	return it
}

layout_offset_array_iter_next :: proc(it: ^Layout_Offset_Array_Iter($T)) -> (value: T, err: Read_Error, ok: bool) {
	if one, has_one := &it.one.?; has_one {
		return array_of_offsets_iter_next(one)
	}
	if two, has_two := &it.two.?; has_two {
		return array_of_offsets_iter_next(two)
	}
	if three, has_three := &it.three.?; has_three {
		return array_of_offsets_iter_next(three)
	}
	return
}

// As `Layout_Offset_Array_Iter`, but a null offset is not an error: its
// `present` is false.
Layout_Offset_Array_Iter_As_Nullable :: struct($T: typeid) {
	inner: Layout_Offset_Array_Iter(T),
}

// Iterates over the resolved offsets, with `present` false for a null one.
layout_offset_array_iter_as_nullable :: proc(
	self: ^Layout_Offset_Array($T),
) -> Layout_Offset_Array_Iter_As_Nullable(T) {
	return {inner = layout_offset_array_iter(self)}
}

layout_offset_array_iter_as_nullable_next :: proc(
	it: ^Layout_Offset_Array_Iter_As_Nullable($T),
) -> (
	value: T,
	err: Read_Error,
	present: bool,
	ok: bool,
) {
	value, err, ok = layout_offset_array_iter_next(&it.inner)
	if !ok {
		return
	}
	if _, is_null := err.(Read_Error_Null_Offset); is_null {
		return {}, nil, false, true
	}
	return value, err, true, true
}

// The lookup list of a GSUB or GPOS table: the original LookupList, with 16-bit
// offsets, or the LookupList2 of a version 1.2 header, with 32-bit offsets.
//
// The type of the lookups is a parameter of `lookups`.
Selected_Lookup_List :: union #no_nil {
	Lookup_List,
	Lookup_List2,
}

// Returns the number of lookups.
selected_lookup_list_lookup_count :: proc(self: ^Selected_Lookup_List) -> u16 {
	switch &table in self {
	case Lookup_List:
		return lookup_list_lookup_count(&table)
	case Lookup_List2:
		return lookup_list2_lookup_count(&table)
	}
	return 0
}

// Returns the offsets to the lookups.
selected_lookup_list_lookups :: proc(self: ^Selected_Lookup_List, $T: typeid) -> Layout_Offset_Array(T) {
	switch &table in self {
	case Lookup_List:
		return lookup_list_lookups(&table, T)
	case Lookup_List2:
		return lookup_list2_lookups(&table, T)
	}
	return {}
}

// Returns the data the lookup offsets are relative to.
selected_lookup_list_offset_data :: proc(self: ^Selected_Lookup_List) -> Font_Data {
	switch &table in self {
	case Lookup_List:
		return lookup_list_offset_data(&table)
	case Lookup_List2:
		return lookup_list2_offset_data(&table)
	}
	return {}
}

// The offset a header field resolves through, for headers that carry both an
// original 16-bit offset and an extended 32-bit one.
//
// The extended offset applies when the header version has it and it is nonzero;
// otherwise the original one does.
@(private)
Header_Offset :: union #no_nil {
	Header_Offset_Original,
	Header_Offset_Extended,
}

@(private)
Header_Offset_Original :: distinct font_types.Offset32

@(private)
Header_Offset_Extended :: distinct font_types.Offset32

// Chooses between the two offsets of a header field. An extended header
// too short to hold its extended offset is an error.
//
@(private)
header_offset_select :: proc(
	original: font_types.Nullable(font_types.Offset16),
	extended: Maybe(font_types.Nullable(font_types.Offset32)),
	has_extended: bool,
) -> (
	value: Header_Offset,
	err: Read_Error,
) {
	if has_extended {
		field, has_field := extended.?
		if !has_field {
			return {}, Read_Error_Out_Of_Bounds{}
		}
		if field.offset != 0 {
			return Header_Offset_Extended(field.offset), nil
		}
	}
	return Header_Offset_Original(font_types.Offset32(u32(original.offset))), nil
}

@(private)
header_offset_offset :: proc(self: Header_Offset) -> font_types.Offset32 {
	switch offset in self {
	case Header_Offset_Original:
		return font_types.Offset32(offset)
	case Header_Offset_Extended:
		return font_types.Offset32(offset)
	}
	return 0
}

@(private)
header_offset_is_null :: proc(self: Header_Offset) -> bool {
	return header_offset_offset(self) == 0
}

// Resolves the offset, or returns `some = false` if it is null.
@(private)
header_offset_resolve :: proc(
	self: Header_Offset,
	$T: typeid,
	data: Font_Data,
) -> (
	value: T,
	err: Read_Error,
	ok: bool,
) {
	if header_offset_is_null(self) {
		return
	}
	value, err = offset_resolve(header_offset_offset(self), T, data)
	return value, err, true
}
