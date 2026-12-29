package mln_third_party_read_fonts

// Font data sources.

import "mln:support"

// Source for font data. Destroy it with `source_destroy`.
Source :: union #no_nil {
	// A nice flat buffer.
	Blob,
	// Lazy loader with per-table data provided by a function.
	Table_Function,
}

// Destroy the result with `source_destroy`.
source_clone :: proc(self: Source) -> Source {
	switch v in self {
	case Blob:
		return blob_clone(v)
	case Table_Function:
		return table_function_clone(v)
	}
	return self
}

// Leaves `self` an empty blob.
source_destroy :: proc(self: ^Source) {
	switch &v in self {
	case Blob:
		blob_destroy(&v)
	case Table_Function:
		table_function_destroy(&v)
	}
	self^ = Blob{}
}

// A blob source. Takes ownership of `value` (convert other values with
// `blob_from_dynamic`, or use a `[]u8` or `^Blob_Owner` as the blob).
source_from_blob :: proc(value: Blob) -> Source {
	return value
}

// A table function source over `value` (`table_function_make`). Takes ownership
// of `value`; the table cache comes from `allocator`.
source_from_arc :: proc(value: ^support.Arc_Closure(Table_Fn), allocator := context.allocator) -> Source {
	return table_function_make(value, allocator)
}
