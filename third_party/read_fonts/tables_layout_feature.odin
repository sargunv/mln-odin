package mln_third_party_read_fonts

// Additional support for working with OpenType features.

// Returns the tag and feature at the given index.
feature_list_get :: proc(self: ^Feature_List, index: u16) -> (value: Tagged_Element(Layout_Feature), err: Read_Error) {
	records := feature_list_feature_records(self)
	if int(index) >= len(records) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	rec := records[index]
	feature := feature_record_feature(rec, feature_list_offset_data(self)) or_return
	return {tag = feature_record_feature_tag(rec), element = feature}, nil
}
