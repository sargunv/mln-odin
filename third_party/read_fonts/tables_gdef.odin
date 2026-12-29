package mln_third_party_read_fonts

// the [GDEF] table
//
// [GDEF]: https://docs.microsoft.com/en-us/typography/opentype/spec/gdef
//
// The tables themselves are in generated_gdef.odin.

import font_types "mln:third_party/font_types"

@(private = "file")
gdef_select_offset :: proc(
	self: ^Gdef,
	original: font_types.Nullable(font_types.Offset16),
	extended: font_types.Nullable(font_types.Offset32),
	extended_ok: bool,
) -> (
	value: Header_Offset,
	err: Read_Error,
) {
	return header_offset_select(
		original,
		extended if extended_ok else nil,
		font_types.major_minor_compatible_tuple2(gdef_version(self), 1, 4),
	)
}

// `ok` is false when the selected offset is null.
@(private = "file")
gdef_resolve_selected :: proc(
	self: ^Gdef,
	$T: typeid,
	original: font_types.Nullable(font_types.Offset16),
	extended: font_types.Nullable(font_types.Offset32),
	extended_ok: bool,
) -> (
	value: T,
	err: Read_Error,
	ok: bool,
) {
	offset, select_err := gdef_select_offset(self, original, extended, extended_ok)
	if select_err != nil {
		return {}, select_err, true
	}
	return header_offset_resolve(offset, T, gdef_offset_data(self))
}

// Resolves the table, preferring its 32-bit offset when nonzero.
//
// `ok` is false when the selected offset is null.
gdef_glyph_class_def :: proc(self: ^Gdef) -> (value: Class_Def, err: Read_Error, ok: bool) {
	return gdef_resolve_selected(
		self,
		Class_Def,
		gdef_glyph_class_def_offset(self),
		gdef_glyph_class_def2_offset(self),
	)
}

// Resolves only the original 16-bit offset.
//
// `ok` is false for a null offset.
gdef_original_glyph_class_def :: proc(self: ^Gdef) -> (value: Class_Def, err: Read_Error, ok: bool) {
	return nullable_resolve(gdef_glyph_class_def_offset(self), Class_Def, gdef_offset_data(self))
}

// Resolves the table, preferring its 32-bit offset when nonzero.
//
// `ok` is false when the selected offset is null.
gdef_attach_list :: proc(self: ^Gdef) -> (value: Attach_List, err: Read_Error, ok: bool) {
	return gdef_resolve_selected(self, Attach_List, gdef_attach_list_offset(self), gdef_attach_list2_offset(self))
}

// Resolves only the original 16-bit offset.
//
// `ok` is false for a null offset.
gdef_original_attach_list :: proc(self: ^Gdef) -> (value: Attach_List, err: Read_Error, ok: bool) {
	return nullable_resolve(gdef_attach_list_offset(self), Attach_List, gdef_offset_data(self))
}

// Resolves the table, preferring its 32-bit offset when nonzero.
//
// `ok` is false when the selected offset is null.
gdef_mark_attach_class_def :: proc(self: ^Gdef) -> (value: Class_Def, err: Read_Error, ok: bool) {
	return gdef_resolve_selected(
		self,
		Class_Def,
		gdef_mark_attach_class_def_offset(self),
		gdef_mark_attach_class_def2_offset(self),
	)
}

// Resolves only the original 16-bit offset.
//
// `ok` is false for a null offset.
gdef_original_mark_attach_class_def :: proc(self: ^Gdef) -> (value: Class_Def, err: Read_Error, ok: bool) {
	return nullable_resolve(gdef_mark_attach_class_def_offset(self), Class_Def, gdef_offset_data(self))
}

// Resolves the table, preferring its 32-bit offset when nonzero.
//
// `ok` is false when the selected offset is null.
gdef_mark_glyph_sets_def :: proc(self: ^Gdef) -> (value: Mark_Glyph_Sets, err: Read_Error, ok: bool) {
	return gdef_resolve_selected(
		self,
		Mark_Glyph_Sets,
		gdef_mark_glyph_sets_def_offset(self) or_else {},
		gdef_mark_glyph_sets_def2_offset(self),
	)
}

// Resolves only the original 16-bit offset.
//
// `ok` is false for an absent or null offset.
gdef_original_mark_glyph_sets_def :: proc(self: ^Gdef) -> (value: Mark_Glyph_Sets, err: Read_Error, ok: bool) {
	return nullable_resolve(gdef_mark_glyph_sets_def_offset(self) or_else {}, Mark_Glyph_Sets, gdef_offset_data(self))
}

// LigCaretList or LigCaretList2, selected by the GDEF header.
//
// `Lig_Caret_List` has 16-bit offsets, and `Lig_Caret_List2` 24-bit ones.
Selected_Lig_Caret_List :: union #no_nil {
	Lig_Caret_List,
	Lig_Caret_List2,
}

// Returns the coverage of the ligature glyphs.
selected_lig_caret_list_coverage :: proc(self: ^Selected_Lig_Caret_List) -> (value: Coverage_Table, err: Read_Error) {
	switch &t in self {
	case Lig_Caret_List:
		return lig_caret_list_coverage(&t)
	case Lig_Caret_List2:
		return lig_caret_list2_coverage(&t)
	}
	return
}

// Returns the number of ligature glyphs.
selected_lig_caret_list_lig_glyph_count :: proc(self: ^Selected_Lig_Caret_List) -> u32 {
	switch &t in self {
	case Lig_Caret_List:
		return u32(lig_caret_list_lig_glyph_count(&t))
	case Lig_Caret_List2:
		return font_types.uint24_to_u32(lig_caret_list2_lig_glyph_count(&t))
	}
	return 0
}

// Returns the caret tables of the ligature glyphs, in coverage order.
selected_lig_caret_list_lig_glyphs :: proc(self: ^Selected_Lig_Caret_List) -> Layout_Offset_Array(Lig_Glyph) {
	switch &t in self {
	case Lig_Caret_List:
		return lig_caret_list_lig_glyphs(&t)
	case Lig_Caret_List2:
		return lig_caret_list2_lig_glyphs(&t)
	}
	return {}
}

// Resolves the ligature caret list, preferring LigCaretList2 when its
// offset is nonzero.
//
// `ok` is false when the selected offset is null.
gdef_lig_caret_list :: proc(self: ^Gdef) -> (value: Selected_Lig_Caret_List, err: Read_Error, ok: bool) {
	offset, select_err := gdef_select_offset(self, gdef_lig_caret_list_offset(self), gdef_lig_caret_list2_offset(self))
	if select_err != nil {
		return {}, select_err, true
	}
	if header_offset_is_null(offset) {
		return {}, nil, false
	}
	data := gdef_offset_data(self)
	switch o in offset {
	case Header_Offset_Original:
		table, resolve_err := offset_resolve(font_types.Offset32(o), Lig_Caret_List, data)
		if resolve_err != nil {
			return {}, resolve_err, true
		}
		return table, nil, true
	case Header_Offset_Extended:
		table, resolve_err := offset_resolve(font_types.Offset32(o), Lig_Caret_List2, data)
		if resolve_err != nil {
			return {}, resolve_err, true
		}
		return table, nil, true
	}
	return {}, nil, false
}

// Resolves the original 16-bit offset without applying precedence.
//
// `ok` is false for a null offset.
gdef_original_lig_caret_list :: proc(self: ^Gdef) -> (value: Lig_Caret_List, err: Read_Error, ok: bool) {
	return nullable_resolve(gdef_lig_caret_list_offset(self), Lig_Caret_List, gdef_offset_data(self))
}
