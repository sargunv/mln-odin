package mln_third_party_font_types

// The bytes of a table whose start holds a header of type `H`.
//
// The length is checked once, when the reference is made, so reading the
// header's fields needs no further bounds checks. `H` is a struct of
// `Big_Endian` fields (alignment one); any bit pattern is a valid `H`.
Table_Data :: struct($H: typeid) {
	data: []u8, // Borrowed: valid until the font data is freed.
}

// Creates a reference to the given data, or `ok = false` if it is too short
// to hold the header.
table_data_make :: #force_inline proc($H: typeid, data: []u8) -> (value: Table_Data(H), ok: bool) {
	#assert(align_of(H) == 1, "a table header must be readable at any address")
	if len(data) < size_of(H) {
		return
	}
	return {data}, true
}

// Returns the header at the start of the data.
table_data_header :: #force_inline proc(self: Table_Data($H)) -> ^H {
	// `table_data_make` is the only constructor, and it checked that the
	// data holds at least `size_of(H)` bytes. `H` has an alignment of one, and
	// any bit pattern is a valid `H`.
	return (^H)(raw_data(self.data))
}
