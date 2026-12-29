package mln_third_party_rusqlite

// A value to bind to a statement parameter. nil binds NULL; a bool binds the
// integer 0 or 1; a string binds TEXT and a `[]u8` a BLOB, both even when
// empty. Convert a narrower integer to `i64` at the call. Bound text and blobs
// are copied.
To_Sql :: union {
	i64,
	f64,
	bool,
	string,
	[]u8,
}

// `v`'s value, or NULL.
maybe_to_sql :: proc(v: Maybe($T)) -> To_Sql {
	if x, ok := v.?; ok {
		return x
	}
	return nil
}
