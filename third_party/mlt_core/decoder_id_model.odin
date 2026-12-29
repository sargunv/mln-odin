package mln_third_party_mlt_core

// ID column representation of a lazily decoded layer: either raw bytes or
// decoded, in a `Lazy_Parsed` union. A decoded layer holds `Parsed_Id`
// directly (no union wrapper).
Id :: Lazy_Parsed(Raw_Id, Parsed_Id)

// Unparsed ID data as read directly from the tile (borrows from input bytes)
Raw_Id :: struct {
	presence: Raw_Presence,
	value:    Raw_Id_Value,
}

// A sequence of raw ID values, either 32-bit or 64-bit unsigned integers
Raw_Id_Value :: union #no_nil {
	Raw_Id_Value_Id32,
	Raw_Id_Value_Id64,
}

Raw_Id_Value_Id32 :: distinct Raw_Stream
Raw_Id_Value_Id64 :: distinct Raw_Stream

// Decoded ID column.
//
// A transparent type over `Present_Values(u64)`. All feature-access procs
// (`present_values_get`, `_feature_count`, `_dense_values`, `_materialize`,
// `_is_present`) take `(^Present_Values(u64))(&id)`.
//
// The presence bits borrow the source bytes when decoding is zero-copy; when
// the presence stream is RLE-decompressed, they are owned instead.
Parsed_Id :: distinct Present_Values(u64)

// Frees the values and owned bits.
parsed_id_destroy :: proc(self: ^Parsed_Id) {
	present_values_destroy(&self^)
}
