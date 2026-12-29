package mln_third_party_mlt_core

// Decode into a `Parsed_Id`, charging `dec` before each allocation.
//
// Takes ownership of `self`, which owns nothing. Returns memory from
// `allocator`; free it with `parsed_id_destroy`.
// impl(Decode)
raw_id_decode :: proc(
	self: Raw_Id,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	parsed: Parsed_Id,
	err: Mlt_Error,
) {
	values: [dynamic]u64
	switch stream in self.value {
	case Raw_Id_Value_Id32:
		// FIXME: a `Parsed_Id` that holds u32 or u64 values would save an
		// allocation.
		ids := raw_stream_decode_ints(u32, Raw_Stream(stream), dec, allocator) or_return
		defer delete(ids)
		decoder_consume_items(u64, dec, len(ids)) or_return
		values = make([dynamic]u64, 0, len(ids), allocator)
		for id in ids {
			append(&values, u64(id))
		}
	case Raw_Id_Value_Id64:
		values = raw_stream_decode_ints(u64, Raw_Stream(stream), dec, allocator) or_return
	}

	return Parsed_Id(decode_presence(self.presence, values, dec, allocator) or_return), nil
}
