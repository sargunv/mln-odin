package mln_third_party_mlt_core

// Decode into a packed bitvector, or nil for a non-optional column.
//
// This is the only place aware of every wire representation of presence;
// all downstream presence handling goes through the returned bits.
//
// The bits borrow the tile bytes unless decoding decompressed them into memory
// from `allocator`; free them with `bit_slice_destroy`.
@(private)
raw_presence_decode_bits :: proc(
	self: Raw_Presence,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	bits_: Maybe(Bit_Slice),
	err: Mlt_Error,
) {
	switch s in self {
	case Raw_Presence_All_Present:
		return nil, nil
	case Raw_Stream:
		return raw_stream_decode_bitvec(s, dec, allocator) or_return, nil
	case Raw_Presence_Bits:
		_, bits := presence_coding_read(s.payload, s.count, s.coding, &dec.budget, allocator) or_return
		return bits, nil
	}
	return nil, nil
}

// Decode the column as its encoding says.
//
// Returns memory from `allocator`.
@(private = "file")
raw_floats_decode :: proc(
	$T: typeid,
	self: Raw_Floats,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	scalar: Parsed_Scalar(T),
	err: Mlt_Error,
) where T == f32 ||
	T == f64 {
	values := raw_floats_decode_values(T, self, dec, allocator) or_return
	return parsed_scalar_from_parts(self.name, self.presence, values, dec, allocator)
}

// Decode just the values, as the encoding says.
//
// Returns memory from `allocator`; free with `delete`.
@(private)
raw_floats_decode_values :: proc(
	$T: typeid,
	self: Raw_Floats,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	values: [dynamic]T,
	err: Mlt_Error,
) where T == f32 ||
	T == f64 {
	stream := Raw_Stream(self.encoding)
	logical, _ := stream.meta.encoding.logical.(Float_Logical)
	params, is_alp := logical.(Alp)
	if !is_alp {
		return raw_stream_decode_floats(T, stream, dec, allocator)
	}
	codes := raw_stream_decode_alp_codes(stream, params, dec, allocator) or_return
	defer delete(codes)
	decoder_consume_items(T, dec, len(codes)) or_return
	return alp_decode(T, codes[:], params.scale, allocator), nil
}

// A scalar column from its name, its presence and the values of the features
// that have one.
//
// Takes ownership of `values` (freed on failure). Returns memory from
// `allocator`; free the column's `presence` with `present_values_destroy`.
parsed_scalar_from_parts :: proc(
	name: string,
	presence: Raw_Presence,
	values: [dynamic]$T,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	scalar: Parsed_Scalar(T),
	err: Mlt_Error,
) {
	present := decode_presence(presence, values, dec, allocator) or_return
	return Parsed_Scalar(T){name = name, presence = present}, nil
}

// Decode into a `Parsed_Property`, charging `dec` for every heap allocation.
//
// For scalar columns the output size is known from stream metadata, so
// the budget is charged *before* decoding.  For string and shared-dict
// columns the exact decoded size depends on compression, so the budget is
// charged *after* decoding based on actual allocation sizes.
//
// Takes ownership of `self`. Returns memory from `allocator`; free it with
// `parsed_property_destroy`.
// impl(Decode)
raw_property_decode :: proc(
	self: Raw_Property,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	parsed: Parsed_Property,
	err: Mlt_Error,
) {
	switch v in self {
	case Raw_Property_Bool:
		vals := raw_stream_decode_bools(v.data, dec, allocator) or_return
		return parsed_scalar_from_parts(v.name, v.presence, vals, dec, allocator) or_return, nil
	case Raw_Property_I8:
		vals := raw_stream_decode_narrow(i8, i32, v.data, dec, allocator) or_return
		return parsed_scalar_from_parts(v.name, v.presence, vals, dec, allocator) or_return, nil
	case Raw_Property_U8:
		vals := raw_stream_decode_narrow(u8, u32, v.data, dec, allocator) or_return
		return parsed_scalar_from_parts(v.name, v.presence, vals, dec, allocator) or_return, nil
	case Raw_Property_I32:
		vals := raw_stream_decode_ints(i32, v.data, dec, allocator) or_return
		return parsed_scalar_from_parts(v.name, v.presence, vals, dec, allocator) or_return, nil
	case Raw_Property_U32:
		vals := raw_stream_decode_ints(u32, v.data, dec, allocator) or_return
		return parsed_scalar_from_parts(v.name, v.presence, vals, dec, allocator) or_return, nil
	case Raw_Property_I64:
		vals := raw_stream_decode_ints(i64, v.data, dec, allocator) or_return
		return parsed_scalar_from_parts(v.name, v.presence, vals, dec, allocator) or_return, nil
	case Raw_Property_U64:
		vals := raw_stream_decode_ints(u64, v.data, dec, allocator) or_return
		return parsed_scalar_from_parts(v.name, v.presence, vals, dec, allocator) or_return, nil
	case Raw_Property_F32:
		return raw_floats_decode(f32, Raw_Floats(v), dec, allocator) or_return, nil
	case Raw_Property_F64:
		return raw_floats_decode(f64, Raw_Floats(v), dec, allocator) or_return, nil
	case Raw_Strings:
		return raw_strings_decode(v, dec, allocator) or_return, nil
	case Raw_Shared_Dict:
		return raw_shared_dict_decode(v, dec, allocator) or_return, nil
	}
	return
}
