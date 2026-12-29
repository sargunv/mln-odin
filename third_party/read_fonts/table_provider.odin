package mln_third_party_read_fonts

// Access to the tables of a font, or of a font-like object.
//
// A provider `P` has a proc in the group `table_provider_data_for_tag`, which
// finds the data of a table by its tag. The procs here and in
// table_provider_2.odin read a table through it, for any provider.
//
// A top-level table `T`, as opposed to a subtable, has a constant `<TABLE>_TAG`
// and a proc of the group `top_level_table_tag(T)`.

import font_types "mln:third_party/font_types"

// Whether `err` says that the table `tag` is missing. Only then does a reader that prefers an extended table (`HHEA`) fall
// back to the original one (`hhea`): an extended table with another fault is that fault.
@(private)
is_missing_table :: proc(err: Read_Error, tag: font_types.Tag) -> bool {
	missing, is_missing := err.(Read_Error_Table_Is_Missing)
	return is_missing && font_types.Tag(missing) == tag
}

// The table's data, or a `Read_Error_Table_Is_Missing`.
table_provider_expect_data_for_tag :: proc(self: ^$P, tag: font_types.Tag) -> (data: Font_Data, err: Read_Error) {
	found, ok := table_provider_data_for_tag(self, tag)
	if !ok {
		return {}, Read_Error_Table_Is_Missing(tag)
	}
	return found, nil
}

// Reads the top-level table `T`.
table_provider_expect_table :: proc(self: ^$P, $T: typeid) -> (value: T, err: Read_Error) {
	data := table_provider_expect_data_for_tag(self, top_level_table_tag(T)) or_return
	return font_read_read(T, data)
}
