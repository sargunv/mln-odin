package mln_third_party_geo_index

// The coordinate types of an index are `f64` and `i32`. The proc group
// `indexable_num_type_index`, generated from the procs below, is what differs
// between them.

// The type's index in the array of types of flatbush and kdbush.
// impl(IndexableNum)
i32_type_index :: proc "contextless" ($T: typeid) -> u8 where T == i32 {
	return 5
}

// The type's index in the array of types of flatbush and kdbush.
// impl(IndexableNum)
f64_type_index :: proc "contextless" ($T: typeid) -> u8 where T == f64 {
	return 8
}
