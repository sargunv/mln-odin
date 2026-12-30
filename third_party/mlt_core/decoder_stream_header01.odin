package mln_third_party_mlt_core

// Stream-header wire codec for tag `0x01` (v1) layers.
//
// A v1 stream header is laid out as:
//
// ```text
// [u8     stream_type]      category / subtype nibbles
// [u8     encoding]         logical1 (bits 7-5), logical2 (bits 4-2), physical (bits 1-0)
// [varint num_values]
// [varint byte_length]
// [varint runs]             RLE streams only (non-bool)
// [varint num_rle_values]   RLE streams only (non-bool)
// [varint bits]             Morton streams only
// [varint shift]            Morton streams only
// ```
//
// `Stream_Meta` itself is a format-independent in-memory descriptor (see
// decoder_stream_model.odin), so another layer format can share it with a
// header codec of its own.

// Mask of the `stream_type` byte holding the `Category_Field`.
@(private)
CATEGORY_MASK :: u8(0b1111_0000)

// Mask of the `stream_type` byte holding the subtype.
@(private)
SUBTYPE_MASK :: u8(0b0000_1111)

// Mask of the encoding byte holding the primary `Logical_Technique`.
@(private)
LOGICAL1_MASK :: u8(0b1110_0000)

// Mask of the encoding byte holding the secondary `Logical_Technique`.
@(private)
LOGICAL2_MASK :: u8(0b0001_1100)

// Distance between the primary logical field and the secondary one.
@(private)
LOGICAL2_SHIFT :: u32(3)

// Mask of the encoding byte holding both logical fields, i.e. a `Logical_Combination`.
@(private = "file")
LOGICAL_MASK :: LOGICAL1_MASK | LOGICAL2_MASK

// Mask of the encoding byte holding the `Physical_Encoding`.
@(private)
PHYSICAL_MASK :: u8(0b0000_0011)

// Physical field of the encoding byte, already masked into place.
// v1 codes only one `FastPFor` block size, so the field names it outright.
@(private)
Physical_Field :: enum u8 {
	None         = 0b0000_0000,
	Fast_PFor256 = 0b0000_0001,
	Var_Int      = 0b0000_0010,
}

// The value that `value` is the wire code of, or `ok = false`.
@(private, require_results)
physical_field_try_from_u8 :: proc(value: u8) -> (field: Physical_Field, ok: bool) {
	if value > u8(max(Physical_Field)) {
		return
	}
	return Physical_Field(value), true
}

// Read the physical field, for a caller that names the bits rather than decodes them.
@(private, require_results)
physical_field_parse :: proc(encoding_byte: u8) -> (Physical_Field, Mlt_Error) {
	field := encoding_byte & PHYSICAL_MASK
	parsed, ok := physical_field_try_from_u8(field)
	if !ok {
		return {}, Mlt_Error_Parsing_Physical_Encoding(field)
	}
	return parsed, nil
}

// Category field (bits 7-4 of the `stream_type` byte), already shifted into place.
@(private = "file")
Category_Field :: enum u8 {
	Present = 0b0000_0000,
	Data    = 0b0001_0000,
	Offset  = 0b0010_0000,
	Length  = 0b0011_0000,
}

// The value that `value` is the wire code of, or `ok = false`.
@(private = "file")
category_field_try_from_u8 :: proc(value: u8) -> (field: Category_Field, ok: bool) {
	switch Category_Field(value) {
	case .Present, .Data, .Offset, .Length:
		return Category_Field(value), true
	}
	return
}

// Read both logical fields of the encoding byte as the combination they spell out.
//
// Combinations that are not legal on the wire are reported as `Mlt_Error_Invalid_Logical_Encodings`
// naming both fields, so decompose the byte again on that path.
@(private = "file")
parse_logical :: proc(encoding_byte: u8) -> (combination: Logical_Combination, err: Mlt_Error) {
	if parsed, ok := logical_combination_try_from_u8(encoding_byte & LOGICAL_MASK); ok {
		return parsed, nil
	}
	primary := logical_technique_parse(encoding_byte & LOGICAL1_MASK) or_return
	secondary := logical_technique_parse((encoding_byte & LOGICAL2_MASK) << LOGICAL2_SHIFT) or_return
	return {}, Mlt_Error_Invalid_Logical_Encodings{primary, secondary}
}

// Read the physical field of the encoding byte, v1 coding `FastPFor` as 256-value big-endian blocks.
@(private = "file")
parse_physical :: proc(encoding_byte: u8) -> (physical: Physical_Encoding, err: Mlt_Error) {
	switch physical_field_parse(encoding_byte) or_return {
	case .None:
		return Physical_Encoding_None{}, nil
	case .Fast_PFor256:
		return Fast_PFor_Kind.Block256_Be, nil
	case .Var_Int:
		return Physical_Encoding_Var_Int{}, nil
	}
	return
}

// Assemble the encoding byte from its logical and physical fields.
@(private = "file")
encoding_byte :: proc(logical: Logical_Combination, physical: Physical_Encoding) -> (byte_: u8, err: Mlt_Error) {
	field: Physical_Field
	switch kind in physical {
	case Physical_Encoding_None:
		field = .None
	case Fast_PFor_Kind:
		switch kind {
		case .Block256_Be:
			field = .Fast_PFor256
		case .Block128_Le:
			return 0, Mlt_Error_Unsupported_Physical_Encoding("v1 FastPFOR of 128-value blocks")
		}
	case Physical_Encoding_Var_Int:
		field = .Var_Int
	case Physical_Encoding_Bit_Packed:
		return 0, Mlt_Error_Unsupported_Physical_Encoding("v1 bit packing")
	}
	return u8(logical) | u8(field), nil
}

// Parse the v1 `stream_type` byte: category in the high nibble, subtype in the low nibble.
@(private = "file")
stream_type_from_byte :: proc(value: u8) -> (stream_type: Stream_Type, ok: bool) {
	category := category_field_try_from_u8(value & CATEGORY_MASK) or_return
	subtype := value & SUBTYPE_MASK
	// The subtype bits of a Present byte are ignored.
	switch category {
	case .Present:
		return Stream_Type_Present{}, true
	case .Data:
		return dictionary_type_try_from_u8(subtype) or_return, true
	case .Offset:
		return offset_type_try_from_u8(subtype) or_return, true
	case .Length:
		return length_type_try_from_u8(subtype) or_return, true
	}
	return
}

// Serialize to the v1 `stream_type` byte.
@(private)
stream_type_to_byte :: proc(stream_type: Stream_Type) -> u8 {
	category: Category_Field
	subtype: u8
	switch i in stream_type {
	case Stream_Type_Present:
		category, subtype = .Present, 0
	case Dictionary_Type:
		category, subtype = .Data, u8(i)
	case Offset_Type:
		category, subtype = .Offset, u8(i)
	case Length_Type:
		category, subtype = .Length, u8(i)
	}
	assert(subtype <= SUBTYPE_MASK, "secondary types should not exceed 4 bit")
	return u8(category) | subtype
}

// The kind of values a v1 stream holds.
// The stream type byte fixes it for everything but a column's data stream, where the caller's column type decides.
@(private = "file")
kind_of :: proc(stream_type: Stream_Type, hint: Value_Kind) -> Value_Kind {
	switch st in stream_type {
	case Stream_Type_Present:
		return .Bool
	case Dictionary_Type:
		return .Vertex if st == .Vertex || st == .Morton else hint
	case Offset_Type, Length_Type:
		return .Int
	}
	return {}
}

// Parse the metadata portion of a v1 stream header (everything before the payload).
//
// If `is_bool` is true, compute RLE parameters for boolean streams automatically
// instead of reading them from the input.
//
// Returns the stream metadata, the size of the payload in bytes, and an upper-bound
// estimate of decoded bytes (`num_values * 8`) for the caller to reserve once the payload is checked.
// RLE uses `num_rle_values * 8` since that is the actual expanded count.
@(private)
parse_stream_meta :: proc(
	input: []u8,
	hint: Value_Kind,
	is_bool: bool,
) -> (
	rest: []u8,
	meta: Stream_Meta,
	byte_length: u32,
	decoded_bytes: u32,
	err: Mlt_Error,
) {
	st_byte: u8
	rest, st_byte = parse_u8(input) or_return
	stream_type, st_ok := stream_type_from_byte(st_byte)
	if !st_ok {
		return nil, {}, 0, 0, Mlt_Error_Parsing_Stream_Type(st_byte)
	}
	kind := kind_of(stream_type, hint)

	val: u8
	rest, val = parse_u8(rest) or_return
	logical := parse_logical(val) or_return
	physical_encoding := parse_physical(val) or_return

	num_values: u32
	rest, num_values = parse_varint(u32, rest) or_return
	rest, byte_length = parse_varint(u32, rest) or_return

	not_in_kind := Mlt_Error_Logical_Encoding_Not_In_Kind{logical, kind}
	logical_encoding: Logical_Encoding
	switch logical {
	case .None, .Delta, .Componentwise_Delta:
		// Decoded memory upper bound: worst case u64 = 8 bytes per value
		decoded_bytes = saturating_mul_u32(num_values, 8)
		switch {
		case kind == .Int && logical == .None:
			logical_encoding = Int_Logical(Int_Logical_None{})
		case kind == .Int && logical == .Delta:
			logical_encoding = Int_Logical(Int_Logical_Delta{})
		case kind == .Bool && logical == .None:
			logical_encoding = Bool_Logical(Bool_Logical_None{})
		case kind == .Float && logical == .None:
			logical_encoding = Float_Logical(Float_Logical_None{})
		case kind == .Vertex && logical == .None:
			logical_encoding = Vertex_Logical(Vertex_Logical_None{})
		case kind == .Vertex && logical == .Delta:
			logical_encoding = Vertex_Logical(Vertex_Logical_Delta{})
		case kind == .Vertex && logical == .Componentwise_Delta:
			logical_encoding = Vertex_Logical(Vertex_Logical_Componentwise_Delta{})
		case:
			return nil, {}, 0, 0, not_in_kind
		}
	case .Rle, .Delta_Rle:
		runs: u32
		num_rle_values: u32
		if is_bool {
			runs = num_values / 8 + (1 if num_values % 8 != 0 else 0)
			num_rle_values = byte_length
		} else {
			rest, runs = parse_varint(u32, rest) or_return
			rest, num_rle_values = parse_varint(u32, rest) or_return
		}
		// Decoded memory (worst case: u64 = 8 bytes per value)
		decoded_bytes = saturating_mul_u32(num_rle_values, 8)
		rle := Rle_Meta {
			runs           = runs,
			num_rle_values = num_rle_values,
		}
		switch {
		case kind == .Int && logical == .Rle:
			logical_encoding = Int_Logical(Int_Logical_Rle(rle))
		case kind == .Int && logical == .Delta_Rle:
			logical_encoding = Int_Logical(Int_Logical_Delta_Rle(rle))
		case kind == .Bool && logical == .Rle:
			logical_encoding = Bool_Logical(rle)
		case:
			return nil, {}, 0, 0, not_in_kind
		}
	case .Morton_Delta:
		// Decoded memory upper bound: worst case u64 = 8 bytes per value
		decoded_bytes = saturating_mul_u32(num_values, 8)
		bits: u32
		shift: u32
		rest, bits = parse_varint(u32, rest) or_return
		rest, shift = parse_varint(u32, rest) or_return
		morton := morton_make(bits, shift) or_return
		if kind != .Vertex {
			return nil, {}, 0, 0, not_in_kind
		}
		logical_encoding = Vertex_Logical(morton)
	}

	morton_codes := false
	if vertex, ok := logical_encoding.(Vertex_Logical); ok {
		_, morton_codes = vertex.(Morton)
	}
	dictionary, is_data := stream_type.(Dictionary_Type)
	morton_stream := is_data && dictionary == .Morton
	if morton_stream && !morton_codes {
		return nil, {}, 0, 0, Mlt_Error_Morton_Stream_Not_Morton_Delta(logical_encoding)
	}
	if !morton_stream && morton_codes {
		return nil, {}, 0, 0, Mlt_Error_Morton_Delta_Outside_Morton_Stream(stream_type)
	}

	// The v1 wire counts words, which a vertex stream holds in memory as vertices.
	per_value := logical_encoding_words_per_value(logical_encoding)
	if num_values % per_value != 0 {
		return nil, {}, 0, 0, Mlt_Error_Partial_Vertex{num_values, per_value}
	}
	meta = Stream_Meta {
		stream_type = stream_type,
		encoding = Int_Encoding{logical = logical_encoding, physical = physical_encoding},
		num_values = num_values / per_value,
	}
	return rest, meta, byte_length, decoded_bytes, nil
}

@(private = "file")
saturating_mul_u32 :: #force_inline proc(a, b: u32) -> u32 {
	product := u64(a) * u64(b)
	return u32(product) if product <= u64(max(u32)) else max(u32)
}

// Serialize a v1 stream header for `meta`.
//
// If `is_bool` is true, the RLE `runs` / `num_rle_values` varints are omitted
// (the reader derives them from context, as boolean streams always do).
@(private)
write_stream_meta :: proc(meta: ^Stream_Meta, writer: ^[dynamic]u8, is_bool: bool, byte_length: u32) -> Mlt_Error {
	append(writer, stream_type_to_byte(meta.stream_type))
	logical: Logical_Combination
	switch le in meta.encoding.logical {
	case Int_Logical:
		switch _ in le {
		case Int_Logical_None:
			logical = .None
		case Int_Logical_Delta:
			logical = .Delta
		case Int_Logical_Rle:
			logical = .Rle
		case Int_Logical_Delta_Rle:
			logical = .Delta_Rle
		case Int_Logical_Delta2:
			return Mlt_Error_Unsupported_Logical_Encoding {
				meta.encoding.logical,
				"v1, which has no second-order deltas",
			}
		}
	case Bool_Logical:
		switch _ in le {
		case Bool_Logical_None:
			logical = .None
		case Rle_Meta:
			logical = .Rle
		case Bool_Logical_Self_Delimited_Byte_Rle:
			return Mlt_Error_Unsupported_Logical_Encoding {
				meta.encoding.logical,
				"v1, whose byte-RLE bool streams carry header counts",
			}
		}
	case Float_Logical:
		switch _ in le {
		case Float_Logical_None:
			logical = .None
		case Alp:
			return Mlt_Error_Unsupported_Logical_Encoding {
				meta.encoding.logical,
				"v1, whose float columns are stored raw",
			}
		}
	case Vertex_Logical:
		switch _ in le {
		case Vertex_Logical_None:
			logical = .None
		case Vertex_Logical_Delta:
			logical = .Delta
		case Vertex_Logical_Componentwise_Delta:
			logical = .Componentwise_Delta
		case Morton:
			logical = .Morton_Delta
		case Vertex_Logical_Predicted, Vertex_Logical_Predicted_Xyz:
			return Mlt_Error_Unsupported_Logical_Encoding{meta.encoding.logical, "v1, which has no predicted vertices"}
		}
	}
	append(writer, encoding_byte(logical, meta.encoding.physical) or_return)
	dynamic_write_varint(writer, stream_meta_num_words(meta) or_return)
	dynamic_write_varint(writer, byte_length)

	// some encoding have settings inside them
	switch le in meta.encoding.logical {
	case Int_Logical:
		rle: Rle_Meta
		#partial switch il in le {
		case Int_Logical_Rle:
			rle = Rle_Meta(il)
		case Int_Logical_Delta_Rle:
			rle = Rle_Meta(il)
		case:
			return nil
		}
		// v1 always uses the Split layout; interleaved is a v2-only concern.
		if !is_bool {
			dynamic_write_varint(writer, rle.runs)
			dynamic_write_varint(writer, rle.num_rle_values)
		}
	case Bool_Logical:
		if rle, ok := le.(Rle_Meta); ok && !is_bool {
			dynamic_write_varint(writer, rle.runs)
			dynamic_write_varint(writer, rle.num_rle_values)
		}
	case Vertex_Logical:
		if m, ok := le.(Morton); ok {
			dynamic_write_varint(writer, m.bits)
			dynamic_write_varint(writer, m.shift)
		}
	case Float_Logical:
	}
	return nil
}

// Parse one v1 stream (header + data), whose data stream holds `hint` values.
// Borrowed: `stream.data` and `rest` are views of `input`.
@(private)
parse_stream :: proc(
	input: []u8,
	hint: Value_Kind,
	parser_: ^Parser,
) -> (
	rest: []u8,
	stream: Raw_Stream,
	err: Mlt_Error,
) {
	return parse_stream_internal(input, hint, false, parser_)
}

// Parse `count` consecutive v1 streams, whose data streams hold `hint` values.
// Borrowed: each stream's data and `rest` are views of `input`.
//
// Returns memory from `allocator`; free with `delete`.
@(private)
parse_multiple_streams :: proc(
	input: []u8,
	count: int,
	hint: Value_Kind,
	parser_: ^Parser,
	allocator := context.allocator,
) -> (
	rest: []u8,
	result: [dynamic]Raw_Stream,
	err: Mlt_Error,
) {
	rest = input
	streams := make([dynamic]Raw_Stream, 0, count, allocator)
	defer if err != nil {
		delete(streams)
	}
	for _ in 0 ..< count {
		stream: Raw_Stream
		rest, stream = parse_stream_internal(rest, hint, false, parser_) or_return
		append(&streams, stream)
	}
	return rest, streams, nil
}

// Parse one v1 boolean stream (header + data), deriving RLE parameters from context.
// Borrowed: `stream.data` and `rest` are views of `input`.
@(private)
parse_bool_stream :: proc(input: []u8, parser_: ^Parser) -> (rest: []u8, stream: Raw_Stream, err: Mlt_Error) {
	return parse_stream_internal(input, .Bool, true, parser_)
}

// Parse stream from the input.
// If `is_bool` is true, compute RLE parameters for boolean streams
// automatically instead of reading them from the input.
// For RLE streams with `VarInt` data, validates that run lengths sum to `num_rle_values`.
@(private = "file")
parse_stream_internal :: proc(
	input: []u8,
	hint: Value_Kind,
	is_bool: bool,
	parser_: ^Parser,
) -> (
	rest: []u8,
	stream: Raw_Stream,
	err: Mlt_Error,
) {
	decoded_bytes: u32
	rest, stream, decoded_bytes = parse_stream_unreserved(input, hint, is_bool) or_return
	parser_reserve(parser_, decoded_bytes) or_return
	return rest, stream, nil
}

// Parse and check one v1 stream, handing back the decoded bytes it needs reserved.
@(private = "file")
parse_stream_unreserved :: proc(
	input: []u8,
	hint: Value_Kind,
	is_bool: bool,
) -> (
	rest: []u8,
	stream: Raw_Stream,
	decoded_bytes: u32,
	err: Mlt_Error,
) {
	meta: Stream_Meta
	byte_length: u32
	rest, meta, byte_length, decoded_bytes = parse_stream_meta(input, hint, is_bool) or_return
	data: []u8
	rest, data = take(rest, byte_length) or_return
	int_encoding_check_count(meta.encoding, meta.num_values, data) or_return

	// For RLE with VarInt physical encoding, validate stream: run lengths must sum to num_rle_values.
	// v1 parsing only ever produces the Split layout.
	_, is_varint := meta.encoding.physical.(Physical_Encoding_Var_Int)
	if logical, ok := meta.encoding.logical.(Int_Logical); ok && is_varint && !is_bool {
		#partial switch rle in logical {
		case Int_Logical_Rle:
			validate_rle_varint_stream(data, rle.runs, rle.num_rle_values) or_return
		case Int_Logical_Delta_Rle:
			validate_rle_varint_stream(data, rle.runs, rle.num_rle_values) or_return
		}
	}

	return rest, Raw_Stream{meta = meta, data = data}, decoded_bytes, nil
}

// Validate RLE stream data: first `runs` varints must sum to `num_rle_values`.
@(private = "file")
validate_rle_varint_stream :: proc(data: []u8, runs: u32, num_rle_values: u32) -> Mlt_Error {
	rest := data
	sum: u64 = 0
	for _ in 0 ..< runs {
		next, length := parse_varint(u32, rest) or_return
		rest = next
		new_sum := sum + u64(length)
		sum = maybe_or_overflow(new_sum, new_sum >= sum) or_return
	}
	if sum != u64(num_rle_values) {
		if sum > u64(max(int)) {
			return Mlt_Error_Integer_Overflow{}
		}
		fail_if_invalid_stream_size(int(sum), int(num_rle_values)) or_return
	}
	return nil
}
