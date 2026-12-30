package mln_third_party_mlt_core

// Stream-header wire codec for tag `0x02` (v2) layers.
//
// A v2 stream header is a single encoding byte followed by optional varints:
//
// ```text
// [u8 encoding_byte]
//      bit  7:   has_explicit_count (1 = a count varint follows)
//      bits 6-4: logical, numbered densely within the stream's family
//      bits 3-2: physical, interpreted per logical encoding
//      bits 1-0: logical metadata extension, holding a string column's Str_Layout,
//                a vertex stream's XYZ bit, otherwise reserved (must be 0)
// [varint num_values]   only when has_explicit_count = 1; otherwise the count
//                       comes from context (feature count, or the presence
//                       popcount for optional column data)
// [varint byte_length]  absent on a raw stream whose physical field is `00`,
//                       whose length follows from its count and element width
// [varint parameters]   what the logical encoding carries, if anything:
//                       Framed, Exception-Free ALP's scale and frame of reference,
//                       Morton's grid, or an xyz vertex stream's z step
// ```
//
// What the fields mean is per `Family02`, which is fixed by context read before the encoding byte.
//
// Compared to v1 (decoder_stream_header01.odin), the `stream_type` byte is gone (the role is
// implied by stream position), `num_values` is omitted when derivable from context, and RLE
// streams carry no `runs` / `num_rle_values` varints: the data is interleaved `(run, value)`
// pairs and the expanded count comes from the count context.

import "base:intrinsics"

// Set on an encoding byte whose count varint follows, rather than coming from context.
@(private)
HAS_EXPLICIT_COUNT :: u8(0b1000_0000)

// The logical field of an encoding byte, as shared presence bitfields number it too.
@(private)
LOGICAL02_MASK :: u8(0b0111_0000)

@(private)
LOGICAL02_SHIFT :: u32(4)

@(private)
PHYSICAL02_MASK :: u8(0b0000_1100)

@(private)
EXTENSION02_MASK :: u8(0b0000_0011)

// The extension bit of a vertex stream of interleaved `(x, y, z)` triples.
@(private)
XYZ :: u8(0b0000_0001)

// The logical encodings of v2 streams. Each family numbers the ones it has.
@(private = "file")
Logical02 :: enum u8 {
	None,
	Delta,
	Rle,
	Delta_Rle,
	Morton,
	Alp,
	Front_Coded,
	Bit_Packed,
	Delta2,
	Predicted,
}

// The physical field of an encoding byte, already masked into place.
@(private = "file")
Physical02 :: enum u8 {
	// A raw stream that leaves `byte_length` out, or an encoding that implies its physical one.
	Zero          = 0b0000_0000,
	None_With_Len = 0b0000_0100,
	Var_Int       = 0b0000_1000,
	Fast_PFor128  = 0b0000_1100,
}

// How a string column stores its values, in the extension bits of its leading stream.
@(private)
Str_Layout :: enum u8 {
	// Lengths, then the blob.
	Plain     = 0b00,
	// Codes, lengths of the entries, then the blob.
	Dict      = 0b01,
	// Lengths, then the symbol lengths, the symbol table and the compressed blob.
	Fsst      = 0b10,
	// Codes, lengths of the entries, then the symbol lengths, the symbol table and the compressed blob.
	Fsst_Dict = 0b11,
}

@(private, require_results)
str_layout_from_bits :: proc(enc_byte: u8) -> Str_Layout {
	return Str_Layout(enc_byte & EXTENSION02_MASK)
}

// What a stream holds, which fixes the numbering of its logical field and the width of a raw element.
@(private)
Family02 :: enum u8 {
	Int32,
	Int64,
	Bool,
	Float32,
	Float64,
	Vertex,
	// The leading stream of a string column, an integer stream whose extension bits hold the layout.
	Str,
	Bytes,
}

// The logical encoding that `code` numbers in `self`, or `ok = false`.
@(private = "file", require_results)
family02_logical :: proc(self: Family02, code: u8) -> (logical: Logical02, ok: bool) {
	@(static, rodata)
	int_members := [?]Logical02{.None, .Delta, .Rle, .Delta_Rle, .Bit_Packed, .Delta2}
	@(static, rodata)
	bool_members := [?]Logical02{.None, .Rle}
	@(static, rodata)
	float_members := [?]Logical02{.None, .Alp}
	@(static, rodata)
	vertex_members := [?]Logical02{.Morton, .Predicted}
	@(static, rodata)
	bytes_members := [?]Logical02{.None, .Front_Coded}
	members: []Logical02
	switch self {
	case .Int32, .Int64, .Str:
		members = int_members[:]
	case .Bool:
		members = bool_members[:]
	case .Float32, .Float64:
		members = float_members[:]
	case .Vertex:
		members = vertex_members[:]
	case .Bytes:
		members = bytes_members[:]
	}
	if int(code) >= len(members) {
		return
	}
	return members[code], true
}

// Where a stream's value count comes from when its header carries none.
@(private)
Count02 :: union {
	// The count the context implies: the feature count, or the presence popcount. Nil when
	// nothing implies one, so that the stream must write its own.
	u32,
}

// The role of a v2 stream, which its position fixes and its header does not store.
@(private)
Stream_Ctx02 :: struct {
	family:      Family02,
	stream_type: Stream_Type,
	// The layout that the extension bits must repeat, of a `.Str` stream.
	str_layout:  Str_Layout,
}

// The data stream of a scalar column of type `typ`.
@(private, require_results)
stream_ctx02_property :: proc(typ: Data_Type02) -> Stream_Ctx02 {
	family := Family02.Int32
	#partial switch typ {
	case .Bool:
		family = .Bool
	case .F32:
		family = .Float32
	case .F64:
		family = .Float64
	case .Long_Id, .I64, .U64:
		family = .Int64
	}
	return {family = family, stream_type = Dictionary_Type.None}
}

// The leading stream of a string column: its lengths, or the codes into its dictionary.
@(private, require_results)
stream_ctx02_str_data :: proc(layout: Str_Layout) -> Stream_Ctx02 {
	stream_type: Stream_Type
	switch layout {
	case .Plain:
		stream_type = Length_Type.Var_Binary
	case .Fsst:
		stream_type = Length_Type.Dictionary
	case .Dict, .Fsst_Dict:
		stream_type = Offset_Type.String
	}
	return {family = .Str, stream_type = stream_type, str_layout = layout}
}

// The blob of a string column or shared dictionary.
@(private, require_results)
stream_ctx02_blob :: proc(dictionary: Dictionary_Type) -> Stream_Ctx02 {
	return {family = .Bytes, stream_type = dictionary}
}

// A stream of 32-bit integers in the role `stream_type`.
@(private, require_results)
stream_ctx02_ints :: proc(stream_type: Stream_Type) -> Stream_Ctx02 {
	return {family = .Int32, stream_type = stream_type}
}

// The vertices of a geometry section.
@(private)
STREAM_CTX02_VERTICES :: Stream_Ctx02 {
	family      = .Vertex,
	stream_type = Dictionary_Type.Vertex,
}

// The presence bits of a nested node.
@(private)
STREAM_CTX02_NESTED_PRESENCE :: Stream_Ctx02 {
	family      = .Bool,
	stream_type = Stream_Type_Present{},
}

// The layout that the encoding byte of a blob names. A byte that names none reads as
// `.Plain`, and parsing the blob's stream then rejects it.
@(private, require_results)
dict_layout_from_bits :: proc(enc_byte: u8) -> Dict_Layout {
	logical, ok := family02_logical(.Bytes, (enc_byte & LOGICAL02_MASK) >> LOGICAL02_SHIFT)
	return .Front_Coded if ok && logical == .Front_Coded else .Plain
}

// An encoding byte's fields, checked to go together.
@(private = "file")
Encoding02 :: struct {
	logical:  Logical02,
	physical: Physical02,
	xyz:      bool,
}

// Read the encoding byte of a stream of `family`.
@(private = "file")
encoding02_parse :: proc(ctx: Stream_Ctx02, enc_byte: u8) -> (encoding: Encoding02, err: Mlt_Error) {
	invalid := Mlt_Error_Parsing_Encoding_Byte(enc_byte)
	logical, known := family02_logical(ctx.family, (enc_byte & LOGICAL02_MASK) >> LOGICAL02_SHIFT)
	if !known {
		return {}, invalid
	}
	physical := Physical02(enc_byte & PHYSICAL02_MASK)
	extension := enc_byte & EXTENSION02_MASK

	xyz := false
	switch ctx.family {
	case .Str:
		// The caller resolves the layout from this very byte, so a mismatch means it read another.
		if str_layout_from_bits(enc_byte) != ctx.str_layout {
			return {}, invalid
		}
	case .Vertex:
		// A Morton code spans only x and y.
		xyz = extension == XYZ && logical == .Predicted
		if extension != 0 && !xyz {
			return {}, invalid
		}
	case .Int32, .Int64, .Bool, .Float32, .Float64, .Bytes:
		if extension != 0 {
			return {}, invalid
		}
	}

	physical_ok := false
	switch logical {
	case .None:
		switch ctx.family {
		case .Int32, .Int64, .Str, .Vertex:
			physical_ok = true
		case .Float32, .Float64:
			physical_ok = physical == .Zero || physical == .None_With_Len
		case .Bool:
			physical_ok = physical == .Zero
		case .Bytes:
			// A blob's count is its byte length, so every blob writes one.
			physical_ok = physical == .None_With_Len
		}
	case .Front_Coded:
		physical_ok = physical == .None_With_Len
	case .Rle, .Delta_Rle, .Bit_Packed, .Predicted:
		physical_ok = physical == .Zero
	case .Delta, .Delta2, .Alp, .Morton:
		physical_ok = physical != .Zero
	}
	if !physical_ok {
		return {}, invalid
	}
	return {logical = logical, physical = physical, xyz = xyz}, nil
}

// The words one counted value spans, which only a vertex stream makes more than one.
@(private = "file", require_results)
encoding02_words_per_value :: proc(self: Encoding02) -> u32 {
	if self.logical != .Predicted {
		return 1
	}
	return 3 if self.xyz else 2
}

// The shared model of the encoding, reading any parameter varints it carries.
//
// `num_values` is the expanded element count, which the RLE members need.
// Borrowed: `rest` is a view of `input`.
@(private = "file")
encoding02_to_model :: proc(
	self: Encoding02,
	family: Family02,
	input: []u8,
	num_values: u32,
) -> (
	rest: []u8,
	encoding: Int_Encoding,
	err: Mlt_Error,
) {
	rest = input
	physical: Physical_Encoding
	switch self.physical {
	case .Zero, .None_With_Len:
		physical = Physical_Encoding_None{}
	case .Var_Int:
		physical = Physical_Encoding_Var_Int{}
	case .Fast_PFor128:
		physical = Fast_PFor_Kind.Block128_Le
	}
	rle := Rle_Meta {
		layout         = .Interleaved,
		num_rle_values = num_values,
	}
	logical: Logical_Encoding
	switch self.logical {
	case .None:
		switch family {
		case .Bool:
			logical = Bool_Logical(Bool_Logical_None{})
		case .Float32, .Float64:
			logical = Float_Logical(Float_Logical_None{})
		case .Int32, .Int64, .Str, .Bytes, .Vertex:
			logical = Int_Logical(Int_Logical_None{})
		}
	case .Front_Coded:
		// Front coding restructures the dictionary, not the blob's words, so the stream itself
		// still reads as flat bytes and the layout is applied by the caller.
		logical = Int_Logical(Int_Logical_None{})
	case .Delta:
		logical = Int_Logical(Int_Logical_Delta{})
	case .Delta2:
		logical = Int_Logical(Int_Logical_Delta2{})
	case .Rle:
		if family == .Bool {
			logical = Bool_Logical(Bool_Logical_Self_Delimited_Byte_Rle{})
			break
		}
		logical = Int_Logical(Int_Logical_Rle(rle))
		physical = Physical_Encoding_Var_Int{}
	case .Delta_Rle:
		logical = Int_Logical(Int_Logical_Delta_Rle(rle))
		physical = Physical_Encoding_Var_Int{}
	case .Bit_Packed:
		logical = Int_Logical(Int_Logical_None{})
		physical = Physical_Encoding_Bit_Packed{}
	case .Alp:
		scale_byte: u8
		base: i64
		rest, scale_byte = parse_u8(rest) or_return
		rest, base = parse_varint(i64, rest) or_return
		logical = Float_Logical(Alp{scale = alp_scale_from_byte(scale_byte) or_return, base = base})
	case .Predicted:
		if !self.xyz {
			logical = Vertex_Logical(Vertex_Logical_Predicted{})
			break
		}
		code: u8
		rest, code = parse_u8(rest) or_return
		logical = Vertex_Logical(Vertex_Logical_Predicted_Xyz(z_axis_from_code(code) or_return))
	case .Morton:
		bits, shift: u32
		rest, bits = parse_varint(u32, rest) or_return
		rest, shift = parse_varint(u32, rest) or_return
		logical = Vertex_Logical(morton_make(bits, shift) or_return)
	}
	return rest, {logical = logical, physical = physical}, nil
}

// Parse one v2 stream (header + data), whose metadata comes from the wire header plus the
// role in `ctx`. `count` is what the stream is read against where its header carries no count
// of its own.
//
// Reserves an upper-bound estimate of decoded bytes (eight per word) on the parser.
// Borrowed: `stream.data` and `rest` are views of `input`.
@(private)
parse_stream02 :: proc(
	input: []u8,
	ctx: Stream_Ctx02,
	count: Count02,
	parser_: ^Parser,
) -> (
	rest: []u8,
	stream: Raw_Stream,
	err: Mlt_Error,
) {
	enc_byte: u8
	rest, enc_byte = parse_u8(input) or_return
	encoding := encoding02_parse(ctx, enc_byte) or_return

	explicit := enc_byte & HAS_EXPLICIT_COUNT != 0
	// A blob's count is its byte length, so it has nothing for a count varint to say.
	if explicit && ctx.family == .Bytes {
		return nil, {}, Mlt_Error_Parsing_Encoding_Byte(enc_byte)
	}
	num_values, byte_length: u32
	if explicit {
		rest, num_values = parse_varint(u32, rest) or_return
	} else if ctx.family != .Bytes {
		implied, ok := count.?
		if !ok {
			return nil, {}, Mlt_Error_Stream_Without_Count{ctx.stream_type, enc_byte}
		}
		num_values = implied
	}

	per_value := encoding02_words_per_value(encoding)
	switch {
	case ctx.family == .Bytes:
		rest, byte_length = parse_varint(u32, rest) or_return
		num_values = byte_length
	case ctx.family == .Bool:
		// A bool stream's payload delimits itself, so scanning it is the only way to know its length.
		coding := Presence_Coding.Byte_Rle if encoding.logical == .Rle else .Bitmap
		_, payload := presence_coding_split(rest, num_values, coding) or_return
		byte_length = u32(len(payload))
	case encoding.logical == .None && encoding.physical == .Zero:
		width: u32 = 8 if ctx.family == .Int64 || ctx.family == .Float64 else 4
		size, overflow := intrinsics.overflow_mul(num_values, width)
		byte_length = maybe_or_overflow(size, !overflow) or_return
	case:
		rest, byte_length = parse_varint(u32, rest) or_return
	}
	product, overflow := intrinsics.overflow_mul(num_values, per_value)
	words := maybe_or_overflow(product, !overflow) or_return

	model: Int_Encoding
	rest, model = encoding02_to_model(encoding, ctx.family, rest, num_values) or_return
	data: []u8
	rest, data = take(rest, byte_length) or_return
	int_encoding_check_count(model, num_values, data) or_return
	if ctx.family != .Bool && (encoding.logical == .Rle || encoding.logical == .Delta_Rle) {
		check_run_total(data, num_values) or_return
	}
	// A blob decodes to its own bytes, any other stream to at most a u64 per word.
	decoded := u64(byte_length) if ctx.family == .Bytes else u64(words) * 8
	parser_reserve(parser_, u32(min(decoded, u64(max(u32))))) or_return
	return rest, {meta = {stream_type = ctx.stream_type, encoding = model, num_values = num_values}, data = data}, nil
}

// Reject `(run, value)` varint pairs whose runs do not add up to `count`, before `count` values are reserved.
@(private = "file")
check_run_total :: proc(data: []u8, count: u32) -> Mlt_Error {
	rest := data
	total: u64
	for len(rest) != 0 {
		run: u64
		rest, run = parse_varint(u64, rest) or_return
		sum, overflow := intrinsics.overflow_add(total, run)
		total = maybe_or_overflow(sum, !overflow) or_return
		if len(rest) != 0 {
			rest, _ = parse_varint(u64, rest) or_return
		}
	}
	if total != u64(count) {
		size := try_from_int(int(total), total <= u64(max(int))) or_return
		return Mlt_Error_Invalid_Decoding_Stream_Size{size, int(count)}
	}
	return nil
}

// The coding a shared bitfield's leading byte names, or `ok = false` if it names none.
@(private, require_results)
shared_coding :: proc(value: u8) -> (coding: Presence_Coding, ok: bool) {
	if value & HAS_EXPLICIT_COUNT != 0 {
		return
	}
	encoding, err := encoding02_parse({family = .Bool}, value)
	if err != nil {
		return
	}
	return .Byte_Rle if encoding.logical == .Rle else .Bitmap, true
}
