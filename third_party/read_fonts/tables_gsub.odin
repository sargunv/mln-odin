package mln_third_party_read_fonts

// the [GSUB] table
//
// [GSUB]: https://docs.microsoft.com/en-us/typography/opentype/spec/gsub
//
// The tables themselves are in generated_gsub.odin.

import font_types "mln:third_party/font_types"

// The offset to the script list, original or extended.
@(private)
gsub_selected_script_list_offset :: proc(self: ^Gsub) -> (value: Header_Offset, err: Read_Error) {
	return gsub_select_offset(self, gsub_script_list_offset(self), gsub_script_list2_offset(self))
}

// The offset to the feature list, original or extended.
@(private)
gsub_selected_feature_list_offset :: proc(self: ^Gsub) -> (value: Header_Offset, err: Read_Error) {
	return gsub_select_offset(self, gsub_feature_list_offset(self), gsub_feature_list2_offset(self))
}

// The offset to the lookup list, original or extended.
@(private)
gsub_selected_lookup_list_offset :: proc(self: ^Gsub) -> (value: Header_Offset, err: Read_Error) {
	return gsub_select_offset(self, gsub_lookup_list_offset(self), gsub_lookup_list2_offset(self))
}

@(private = "file")
gsub_select_offset :: proc(
	self: ^Gsub,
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
		font_types.major_minor_compatible_tuple2(gsub_version(self), 1, 2),
	)
}

// Resolves the table, preferring the 32-bit offset when it is nonzero.
gsub_script_list :: proc(self: ^Gsub) -> (value: Script_List, err: Read_Error) {
	offset := gsub_selected_script_list_offset(self) or_return
	return offset_resolve(header_offset_offset(offset), Script_List, gsub_offset_data(self))
}

// Resolves the original 16-bit offset without applying precedence.
gsub_original_script_list :: proc(self: ^Gsub) -> (value: Script_List, err: Read_Error, ok: bool) {
	return nullable_resolve(gsub_script_list_offset(self), Script_List, gsub_offset_data(self))
}

// Resolves the table, preferring the 32-bit offset when it is nonzero.
gsub_feature_list :: proc(self: ^Gsub) -> (value: Feature_List, err: Read_Error) {
	offset := gsub_selected_feature_list_offset(self) or_return
	return offset_resolve(header_offset_offset(offset), Feature_List, gsub_offset_data(self))
}

// Resolves the original 16-bit offset without applying precedence.
gsub_original_feature_list :: proc(self: ^Gsub) -> (value: Feature_List, err: Read_Error, ok: bool) {
	return nullable_resolve(gsub_feature_list_offset(self), Feature_List, gsub_offset_data(self))
}

// Resolves the lookup list, preferring LookupList2 when its offset is nonzero.
gsub_lookup_list :: proc(self: ^Gsub) -> (value: Substitution_Lookup_List, err: Read_Error) {
	data := gsub_offset_data(self)
	switch offset in gsub_selected_lookup_list_offset(self) or_return {
	case Header_Offset_Original:
		return offset_resolve(font_types.Offset32(offset), Lookup_List, data)
	case Header_Offset_Extended:
		return offset_resolve(font_types.Offset32(offset), Lookup_List2, data)
	}
	return
}

// Resolves the original 16-bit lookup-list offset.
gsub_original_lookup_list :: proc(
	self: ^Gsub,
) -> (
	value: Original_Substitution_Lookup_List,
	err: Read_Error,
	ok: bool,
) {
	return nullable_resolve(gsub_lookup_list_offset(self), Original_Substitution_Lookup_List, gsub_offset_data(self))
}

// The GSUB lookup list selected by the header. Its lookups are
// `Substitution_Lookup`s: `selected_lookup_list_lookups(list,
// Substitution_Lookup)`.
Substitution_Lookup_List :: Selected_Lookup_List

// A lookup list with the original 16-bit offsets, to `Substitution_Lookup`s.
Original_Substitution_Lookup_List :: Lookup_List

// A lookup list with 32-bit offsets, to `Substitution_Lookup`s.
Substitution_Lookup_List2 :: Lookup_List2

// A GSUB sequence context.
Substitution_Sequence_Context :: Sequence_Context

// A GSUB chained sequence context.
Substitution_Chain_Context :: Chained_Sequence_Context

// The subtables from a GSUB lookup.
//
// This type is a convenience that removes the need to dig into the
// `Substitution_Lookup` union in order to access subtables, and it also
// abstracts away the distinction between extension and non-extension lookups.
//
// Each variant is the `Subtables` of its table and of the extension that wraps
// it.
Substitution_Subtables :: union #no_nil {
	Substitution_Subtables_Single,
	Substitution_Subtables_Multiple,
	Substitution_Subtables_Alternate,
	Substitution_Subtables_Ligature,
	Substitution_Subtables_Contextual,
	Substitution_Subtables_Chain_Contextual,
	Substitution_Subtables_Reverse,
	Substitution_Subtables_Empty_Extension,
}

Substitution_Subtables_Single :: Subtables(Single_Subst, Extension_Subst_Format1(Single_Subst))

Substitution_Subtables_Multiple :: Subtables(Multiple_Subst, Extension_Subst_Format1(Multiple_Subst))

Substitution_Subtables_Alternate :: Subtables(Alternate_Subst, Extension_Subst_Format1(Alternate_Subst))

Substitution_Subtables_Ligature :: Subtables(Ligature_Subst, Extension_Subst_Format1(Ligature_Subst))

Substitution_Subtables_Contextual :: Subtables(
	Substitution_Sequence_Context,
	Extension_Subst_Format1(Substitution_Sequence_Context),
)

Substitution_Subtables_Chain_Contextual :: Subtables(
	Substitution_Chain_Context,
	Extension_Subst_Format1(Substitution_Chain_Context),
)

Substitution_Subtables_Reverse :: Subtables(
	Reverse_Chain_Single_Subst,
	Extension_Subst_Format1(Reverse_Chain_Single_Subst),
)

// An extension lookup did not have any subtables
Substitution_Subtables_Empty_Extension :: struct {}

substitution_lookup_lookup_flag :: proc(self: ^Substitution_Lookup) -> Lookup_Flag {
	lookup := substitution_lookup_of_unit_type(self)
	return layout_lookup_lookup_flag(&lookup)
}

// Different enumerations for GSUB and GPOS
substitution_lookup_lookup_type :: proc(self: ^Substitution_Lookup) -> u16 {
	lookup := substitution_lookup_of_unit_type(self)
	return layout_lookup_lookup_type(&lookup)
}

substitution_lookup_mark_filtering_set :: proc(self: ^Substitution_Lookup) -> (set: u16, ok: bool) {
	lookup := substitution_lookup_of_unit_type(self)
	return layout_lookup_mark_filtering_set(&lookup)
}

// Return the subtables for this lookup.
//
// This method handles both extension and non-extension lookups, and saves
// the caller needing to dig into the `Substitution_Lookup` union itself.
substitution_lookup_subtables :: proc(self: ^Substitution_Lookup) -> (value: Substitution_Subtables, err: Read_Error) {
	raw_lookup := substitution_lookup_of_unit_type(self)
	offsets := layout_lookup_subtable_offsets(&raw_lookup)
	data := layout_lookup_offset_data(&raw_lookup)
	switch other := layout_lookup_lookup_type(&raw_lookup); other {
	case 1:
		return subtables_make(Single_Subst, Extension_Subst_Format1(Single_Subst), offsets, data), nil
	case 2:
		return subtables_make(Multiple_Subst, Extension_Subst_Format1(Multiple_Subst), offsets, data), nil
	case 3:
		return subtables_make(Alternate_Subst, Extension_Subst_Format1(Alternate_Subst), offsets, data), nil
	case 4:
		return subtables_make(Ligature_Subst, Extension_Subst_Format1(Ligature_Subst), offsets, data), nil
	case 5:
		return subtables_make(
				Substitution_Sequence_Context,
				Extension_Subst_Format1(Substitution_Sequence_Context),
				offsets,
				data,
			),
			nil
	case 6:
		return subtables_make(
				Substitution_Chain_Context,
				Extension_Subst_Format1(Substitution_Chain_Context),
				offsets,
				data,
			),
			nil
	case 8:
		return subtables_make(
				Reverse_Chain_Single_Subst,
				Extension_Subst_Format1(Reverse_Chain_Single_Subst),
				offsets,
				data,
			),
			nil
	case 7:
		// look through subtable offsets to try and find a lookup type.
		// this is robust in the case where the first subtable offset is
		// malformed, but a later one is okay.
		lookup_type: u16
		found := false
		for off in offsets {
			ext := offset_resolve(font_types.big_endian_get(off), Extension_Subst_Format1(struct {}), data) or_continue
			lookup_type = extension_subst_format1_extension_lookup_type(&ext)
			found = true
			break
		}
		if !found {
			return Substitution_Subtables_Empty_Extension{}, nil
		}

		switch lookup_type {
		case 1:
			return subtables_make_extension(Single_Subst, Extension_Subst_Format1(Single_Subst), offsets, data), nil
		case 2:
			return subtables_make_extension(Multiple_Subst, Extension_Subst_Format1(Multiple_Subst), offsets, data),
				nil
		case 3:
			return subtables_make_extension(Alternate_Subst, Extension_Subst_Format1(Alternate_Subst), offsets, data),
				nil
		case 4:
			return subtables_make_extension(Ligature_Subst, Extension_Subst_Format1(Ligature_Subst), offsets, data),
				nil
		case 5:
			return subtables_make_extension(
					Substitution_Sequence_Context,
					Extension_Subst_Format1(Substitution_Sequence_Context),
					offsets,
					data,
				),
				nil
		case 6:
			return subtables_make_extension(
					Substitution_Chain_Context,
					Extension_Subst_Format1(Substitution_Chain_Context),
					offsets,
					data,
				),
				nil
		case 8:
			return subtables_make_extension(
					Reverse_Chain_Single_Subst,
					Extension_Subst_Format1(Reverse_Chain_Single_Subst),
					offsets,
					data,
				),
				nil
		case:
			return {}, Read_Error_Invalid_Format(i64(lookup_type))
		}
	case:
		return {}, Read_Error_Invalid_Format(i64(other))
	}
}

// Returns the coverage table of either format.
multiple_subst_coverage :: proc(self: ^Multiple_Subst) -> (value: Coverage_Table, err: Read_Error) {
	switch &t in self {
	case Multiple_Subst_Format1:
		return multiple_subst_format1_coverage(&t)
	case Multiple_Subst_Format2:
		return multiple_subst_format2_coverage(&t)
	}
	return
}
