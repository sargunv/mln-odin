package mln_third_party_mlt_core

import "base:intrinsics"
import "core:fmt"
import "core:slice"
import "core:strings"

// Logical encoding technique used for a column, as stored in the tile
//
// Variants are already shifted into the primary logical field of the v1 encoding byte (bits 7-5),
// so that field is matched with a mask rather than shifted down first.
// The secondary field (bits 4-2) holds the same patterns three bits lower.
// derive(Debug)
Logical_Technique :: enum u8 {
	None                = 0b0000_0000,
	Delta               = 0b0010_0000,
	Componentwise_Delta = 0b0100_0000,
	Rle                 = 0b0110_0000,
	Morton              = 0b1000_0000,
}

@(require_results)
logical_technique_try_from_u8 :: proc(value: u8) -> (technique: Logical_Technique, ok: bool) {
	switch Logical_Technique(value) {
	case .None, .Delta, .Componentwise_Delta, .Rle, .Morton:
		return Logical_Technique(value), true
	}
	return
}

// The combinations of the two `Logical_Technique` fields that are legal on the wire
//
// Each variant is the whole logical part of the v1 encoding byte, i.e. the primary field
// (bits 7-5) or-ed with the secondary field (bits 4-2).
// Any other pairing of the two fields is rejected while parsing.
// derive(Debug)
Logical_Combination :: enum u8 {
	None                = 0b0000_0000,
	Delta               = 0b0010_0000,
	Delta_Rle           = 0b0010_1100,
	Componentwise_Delta = 0b0100_0000,
	Rle                 = 0b0110_0000,
	Morton_Delta        = 0b1000_0100,
}

@(require_results)
logical_combination_try_from_u8 :: proc(value: u8) -> (combination: Logical_Combination, ok: bool) {
	switch Logical_Combination(value) {
	case .None, .Delta, .Delta_Rle, .Componentwise_Delta, .Rle, .Morton_Delta:
		return Logical_Combination(value), true
	}
	return
}

// Which RLE stream layout the encoder should produce.
//
// Chosen up front by the wire format; the run counts of one stream are in its
// `Rle_Meta`.
Rle_Layout :: enum u8 {
	// Tag `0x01`: all run lengths first, then all values.
	Split,
	// Tag `0x02`: `(run_length, value)` pairs.
	Interleaved,
}

// Metadata for RLE decoding. `num_rle_values` is the expanded element count.
//
// Tag `0x01`: physically-decoded words are `[run_len × runs][value × runs]`, `runs` being
// the split point.
// Tag `0x02`: physically-decoded words are `(run_len, value)` pairs. The run count comes from
// the data length, so `runs` is 0.
Rle_Meta :: struct {
	layout:         Rle_Layout,
	runs:           u32,
	num_rle_values: u32,
}

rle_meta_debug_format :: proc(b: ^strings.Builder, self: Rle_Meta) {
	switch self.layout {
	case .Split:
		fmt.sbprintf(b, "Split {{ runs: %d, num_rle_values: %d }}", self.runs, self.num_rle_values)
	case .Interleaved:
		fmt.sbprintf(b, "Interleaved {{ num_rle_values: %d }}", self.num_rle_values)
	}
}

// Metadata for Morton decoding
Morton :: struct {
	// Number of bits used
	bits:  u32,
	// Coordinate shift
	shift: u32,
}

morton_make :: proc(bits_: u32, shift: u32) -> (morton: Morton, err: Mlt_Error) {
	if bits_ > 16 {
		return {}, Mlt_Error_Invalid_Morton_Bits(bits_)
	}
	if shift > u32(max(i32)) {
		return {}, Mlt_Error_Invalid_Morton_Shift(shift)
	}
	return Morton{bits = bits_, shift = shift}, nil
}

morton_debug_format :: proc(b: ^strings.Builder, self: Morton) {
	fmt.sbprintf(b, "Morton {{ bits: %d, shift: %d }}", self.bits, self.shift)
}

// The decimal scaling a Framed, Exception-Free ALP column uses: `i = round(v * 10^e / 10^f)`.
// Chosen before any value is seen, so it carries no frame of reference.
Alp_Scale :: struct {
	// Decimal exponent the values were scaled by.
	e: u8,
	// Factor dividing out the trailing zeros `e` introduced, never exceeding `e`.
	f: u8,
}

// Framed, Exception-Free ALP parameters: `v = (base + offset) * 10^f / 10^e`.
// Written as a scale byte and a base varint, the stream itself holding the unsigned offsets.
Alp :: struct {
	scale: Alp_Scale,
	// Frame of reference the offsets are measured from, the smallest scaled integer in the column.
	base:  i64,
}

// Largest exponent the codes can carry, past which `v * 10^e` leaves the `i64` range.
@(private)
ALP_MAX_EXPONENT :: 18

// Read a scale back from its header byte, which numbers the pairs with `f <= e` row by row, the
// row of `e` starting at `e * (e + 1) / 2`. Rejects the bytes past the last pair.
@(private)
alp_scale_from_byte :: proc(value: u8) -> (scale: Alp_Scale, err: Mlt_Error) {
	f := value
	for e in u8(0) ..= ALP_MAX_EXPONENT {
		if f <= e {
			return Alp_Scale{e = e, f = f}, nil
		}
		f -= e + 1
	}
	return {}, Mlt_Error_Invalid_Alp_Scale(value)
}

// Put a stored offset back on the frame of reference. Wraps, so offsets that span the whole
// `i64` range still add exactly.
@(private)
alp_code_at :: #force_inline proc(self: Alp, offset: u64) -> i64 {
	return i64(u64(self.base) + offset)
}

// Flattened, since the nesting is an encoder concern and these appear in stream labels.
alp_debug_format :: proc(b: ^strings.Builder, self: Alp) {
	fmt.sbprintf(b, "Alp {{ e: %d, f: %d, base: %d }}", self.scale.e, self.scale.f, self.base)
}

// What kind of values a stream holds, which fixes the encodings it can name.
// Neither wire format stores it: v1 reads it from the column type, v2 from the stream's context.
// derive(Debug)
Value_Kind :: enum u8 {
	Int,
	Bool,
	Float,
	Vertex,
}

// Logical encoding of a stream of integer values.
// Covers the id columns, the integer property columns, and the geometry length and offset streams.
Int_Logical :: union #no_nil {
	Int_Logical_None,
	Int_Logical_Delta,
	Int_Logical_Rle,
	Int_Logical_Delta_Rle,
	// Deltas of the deltas, both running from zero.
	Int_Logical_Delta2,
}

Int_Logical_None :: struct {}
Int_Logical_Delta :: struct {}
Int_Logical_Rle :: distinct Rle_Meta
Int_Logical_Delta_Rle :: distinct Rle_Meta
Int_Logical_Delta2 :: struct {}

// Logical encoding of a bool column's data stream or a presence bitfield.
Bool_Logical :: union #no_nil {
	// A raw packed bitmap, one bit per value.
	Bool_Logical_None,
	// A byte-RLE compressed bitmap.
	// Its run parameters come from the stream's context rather than from its header.
	Rle_Meta,
	// A byte-RLE compressed bitmap that ends as soon as it has produced every byte of the bitmap, which only the tag `0x02` codec reads or writes.
	Bool_Logical_Self_Delimited_Byte_Rle,
}

Bool_Logical_None :: struct {}
Bool_Logical_Self_Delimited_Byte_Rle :: struct {}

// Logical encoding of a float column's data stream.
Float_Logical :: union #no_nil {
	// Fixed-width little-endian values, one per element.
	Float_Logical_None,
	// Integers scaled by these parameters.
	// Only the tag `0x02` codec reads or writes it.
	Alp,
}

Float_Logical_None :: struct {}

// Logical encoding of a geometry vertex stream, whose values are interleaved coordinate pairs.
Vertex_Logical :: union #no_nil {
	// Only the tag `0x01` codec reads it.
	Vertex_Logical_None,
	// Only the tag `0x01` codec reads it.
	Vertex_Logical_Delta,
	// Only the tag `0x01` codec reads it.
	Vertex_Logical_Componentwise_Delta,
	// Deltas of Morton codes.
	Morton,
	// Residuals against a guess from the decoded vertices, coded over the runs of the layer's topology.
	Vertex_Logical_Predicted,
	// Predicted interleaved `(x, y, z)` triples, whose z lie on the grid of this axis.
	Vertex_Logical_Predicted_Xyz,
}

Vertex_Logical_None :: struct {}
Vertex_Logical_Delta :: struct {}
Vertex_Logical_Componentwise_Delta :: struct {}
Vertex_Logical_Predicted :: struct {}
Vertex_Logical_Predicted_Xyz :: distinct Z_Axis

// The 32-bit words one vertex spans, where a Morton code is one word.
@(require_results)
vertex_logical_words_per_vertex :: proc(self: Vertex_Logical) -> u32 {
	switch _ in self {
	case Vertex_Logical_None, Vertex_Logical_Delta, Vertex_Logical_Componentwise_Delta, Vertex_Logical_Predicted:
		return 2
	case Morton:
		return 1
	case Vertex_Logical_Predicted_Xyz:
		return 3
	}
	return 2
}

// How should the stream be interpreted at the logical level (second pass of decoding)
//
// Split per `Value_Kind` so a stream can name only the encodings its values can have.
Logical_Encoding :: union #no_nil {
	Int_Logical,
	Bool_Logical,
	Float_Logical,
	Vertex_Logical,
}

// Whether the physical word count is unknown up front and the payload is
// scanned to its end: v2's interleaved RLE stores no run count on the wire, and
// `num_values` holds the decoded count instead of the encoded word count.
@(private)
logical_encoding_scans_to_end :: proc(self: Logical_Encoding) -> bool {
	#partial switch logical in self {
	case Int_Logical:
		#partial switch rle in logical {
		case Int_Logical_Rle:
			return rle.layout == .Interleaved
		case Int_Logical_Delta_Rle:
			return rle.layout == .Interleaved
		}
	}
	return false
}

// The 32-bit words one counted value spans, which only a vertex stream makes more than one.
@(private, require_results)
logical_encoding_words_per_value :: proc(self: Logical_Encoding) -> u32 {
	switch logical in self {
	case Vertex_Logical:
		return vertex_logical_words_per_vertex(logical)
	case Int_Logical, Bool_Logical, Float_Logical:
		return 1
	}
	return 1
}

// The kind of values this encoding belongs to.
@(require_results)
logical_encoding_kind :: proc(self: Logical_Encoding) -> Value_Kind {
	switch _ in self {
	case Int_Logical:
		return .Int
	case Bool_Logical:
		return .Bool
	case Float_Logical:
		return .Float
	case Vertex_Logical:
		return .Vertex
	}
	return .Int
}

// The identity encoding for `kind`, i.e. values stored as they are.
@(private, require_results)
logical_encoding_none :: proc(kind: Value_Kind) -> Logical_Encoding {
	switch kind {
	case .Int:
		return Int_Logical(Int_Logical_None{})
	case .Bool:
		return Bool_Logical(Bool_Logical_None{})
	case .Float:
		return Float_Logical(Float_Logical_None{})
	case .Vertex:
		return Vertex_Logical(Vertex_Logical_None{})
	}
	return Int_Logical(Int_Logical_None{})
}

// Whether the stream's own logical pass is a no-op, so the physical words are already the output.
// Not true for Framed, Exception-Free ALP, whose offsets still need the frame of reference added back.
@(private, require_results)
logical_encoding_is_identity :: proc(self: Logical_Encoding) -> bool {
	switch logical in self {
	case Int_Logical:
		_, ok := logical.(Int_Logical_None)
		return ok
	case Bool_Logical:
		_, ok := logical.(Bool_Logical_None)
		return ok
	case Float_Logical:
		_, ok := logical.(Float_Logical_None)
		return ok
	case Vertex_Logical:
		_, ok := logical.(Vertex_Logical_None)
		return ok
	}
	return false
}

// Writes `Int(Rle(Split { runs: 2, num_rle_values: 5 }))`,
// `Vertex(MortonDelta(Morton { bits: 4, shift: 0 }))`.
logical_encoding_debug_format :: proc(b: ^strings.Builder, self: Logical_Encoding) {
	switch logical in self {
	case Int_Logical:
		strings.write_string(b, "Int(")
		switch int_ in logical {
		case Int_Logical_None:
			strings.write_string(b, "None")
		case Int_Logical_Delta:
			strings.write_string(b, "Delta")
		case Int_Logical_Rle:
			strings.write_string(b, "Rle(")
			rle_meta_debug_format(b, Rle_Meta(int_))
			strings.write_byte(b, ')')
		case Int_Logical_Delta_Rle:
			strings.write_string(b, "DeltaRle(")
			rle_meta_debug_format(b, Rle_Meta(int_))
			strings.write_byte(b, ')')
		case Int_Logical_Delta2:
			strings.write_string(b, "Delta2")
		}
	case Bool_Logical:
		strings.write_string(b, "Bool(")
		switch bool_ in logical {
		case Bool_Logical_None:
			strings.write_string(b, "None")
		case Rle_Meta:
			strings.write_string(b, "ByteRle(")
			rle_meta_debug_format(b, bool_)
			strings.write_byte(b, ')')
		case Bool_Logical_Self_Delimited_Byte_Rle:
			strings.write_string(b, "SelfDelimitedByteRle")
		}
	case Float_Logical:
		strings.write_string(b, "Float(")
		switch float in logical {
		case Float_Logical_None:
			strings.write_string(b, "None")
		case Alp:
			strings.write_string(b, "Alp(")
			alp_debug_format(b, float)
			strings.write_byte(b, ')')
		}
	case Vertex_Logical:
		strings.write_string(b, "Vertex(")
		switch vertex in logical {
		case Vertex_Logical_None:
			strings.write_string(b, "None")
		case Vertex_Logical_Delta:
			strings.write_string(b, "Delta")
		case Vertex_Logical_Componentwise_Delta:
			strings.write_string(b, "ComponentwiseDelta")
		case Morton:
			strings.write_string(b, "MortonDelta(")
			morton_debug_format(b, vertex)
			strings.write_byte(b, ')')
		case Vertex_Logical_Predicted:
			strings.write_string(b, "Predicted")
		case Vertex_Logical_Predicted_Xyz:
			fmt.sbprintf(
				b,
				"PredictedXyz(ZAxis {{ step: ZStep(%d), mode: %s }})",
				i8(vertex.step),
				height_mode_debug_names[vertex.mode],
			)
		}
	}
	strings.write_byte(b, ')')
}

// Carries the stream metadata needed to perform the logical decode pass.
//
// Make one after the physical decode pass fills a
// `[]u32` or `[]u64` buffer, then call the appropriate `logical_value_decode_*`
// proc, passing that slice as `data`.
Logical_Value :: struct {
	meta: Stream_Meta,
}

// Physical encoding types

// Dictionary type used for a column, as stored in the tile
// derive(Debug)
Dictionary_Type :: enum u8 {
	None   = 0b0000_0000,
	Single = 0b0000_0001,
	Shared = 0b0000_0010,
	Vertex = 0b0000_0011,
	Morton = 0b0000_0100,
	Fsst   = 0b0000_0101,
}

@(require_results)
dictionary_type_try_from_u8 :: proc(value: u8) -> (dictionary_type: Dictionary_Type, ok: bool) {
	if value > u8(max(Dictionary_Type)) {
		return
	}
	return Dictionary_Type(value), true
}

// Offset type used for a column, as stored in the tile
// derive(Debug)
Offset_Type :: enum u8 {
	Vertex       = 0b0000_0000,
	Index        = 0b0000_0001,
	String       = 0b0000_0010,
	Key          = 0b0000_0011,
	// One triangle tree symbol per triangle of a tessellated v2 layer.
	Tree_Symbols = 0b0000_0100,
	// The outline cycle of each triangle tree of a tessellated v2 layer.
	Tree_Cycles  = 0b0000_0101,
}

// The type of a v1 stream type byte. Those that only a v2 layer has are known
// with `FEATURE_UNSTABLE_V2` alone.
@(require_results)
offset_type_try_from_u8 :: proc(value: u8) -> (offset_type: Offset_Type, ok: bool) {
	last :: Offset_Type.Tree_Cycles when FEATURE_UNSTABLE_V2 else Offset_Type.Key
	if value > u8(last) {
		return
	}
	return Offset_Type(value), true
}

// Length type used for a column, as stored in the tile
// derive(Debug)
Length_Type :: enum u8 {
	Var_Binary = 0b0000_0000,
	Geometries = 0b0000_0001,
	Parts      = 0b0000_0010,
	Rings      = 0b0000_0011,
	Triangles  = 0b0000_0100,
	Symbol     = 0b0000_0101,
	Dictionary = 0b0000_0110,
	// The lengths of a nested list or map node of a v2 layer, one per present value of the node.
	Nested     = 0b0000_0111,
}

// The type of a v1 stream type byte. `.Nested` is known with
// `FEATURE_UNSTABLE_V2` alone.
@(require_results)
length_type_try_from_u8 :: proc(value: u8) -> (length_type: Length_Type, ok: bool) {
	last :: Length_Type.Nested when FEATURE_UNSTABLE_V2 else Length_Type.Dictionary
	if value > u8(last) {
		return
	}
	return Length_Type(value), true
}

// How should the stream be interpreted at the physical level (first pass of decoding)
Stream_Type :: union #no_nil {
	Stream_Type_Present,
	// Data: plain values, or a kind of dictionary.
	Dictionary_Type,
	// Offsets into the data it names.
	Offset_Type,
	// Lengths of the runs it names.
	Length_Type,
}

Stream_Type_Present :: struct {}

// Orders by variant as declared, then by payload.
@(require_results)
stream_type_cmp :: proc(a, b: Stream_Type) -> slice.Ordering {
	rank :: proc(s: Stream_Type) -> (variant: int, payload: u8) {
		switch v in s {
		case Stream_Type_Present:
			return 0, 0
		case Dictionary_Type:
			return 1, u8(v)
		case Offset_Type:
			return 2, u8(v)
		case Length_Type:
			return 3, u8(v)
		}
		return 0, 0
	}
	av, ap := rank(a)
	bv, bp := rank(b)
	if av != bv {
		return slice.cmp(av, bv)
	}
	return slice.cmp(ap, bp)
}

// Writes `Present`, `Data(Single)`, `Length(VarBinary)`.
stream_type_debug_format :: proc(b: ^strings.Builder, self: Stream_Type) {
	switch v in self {
	case Stream_Type_Present:
		strings.write_string(b, "Present")
	case Dictionary_Type:
		fmt.sbprintf(b, "Data(%s)", dictionary_type_debug_names[v])
	case Offset_Type:
		fmt.sbprintf(b, "Offset(%s)", offset_type_debug_names[v])
	case Length_Type:
		fmt.sbprintf(b, "Length(%s)", length_type_debug_names[v])
	}
}

// Physical encoding used for a column, as stored in the tile
Physical_Encoding :: union #no_nil {
	Physical_Encoding_None,
	// Preferred, tends to produce the best compression ratio and decoding
	// performance. But currently limited to 32-bit integer.
	Fast_PFor_Kind,
	// Can produce better results in combination with a heavyweight compression scheme like `Gzip`.
	// Simple compression scheme where the encoding is easier to implement compared to `FastPfor`.
	Physical_Encoding_Var_Int,
	// Every value in the same number of bits, which a leading payload byte names.
	// Beats `Var_Int` on the short, small-alphabet streams a dictionary's codes form,
	// where FastPFor's 128-value blocks are too coarse to pay for themselves.
	// Only a v2 layer has it.
	Physical_Encoding_Bit_Packed,
}

Physical_Encoding_None :: struct {}
Physical_Encoding_Var_Int :: struct {}
Physical_Encoding_Bit_Packed :: struct {}

// Writes `None`, `FastPFor(Block256Be)`, `VarInt`.
physical_encoding_debug_format :: proc(b: ^strings.Builder, self: Physical_Encoding) {
	switch v in self {
	case Physical_Encoding_None:
		strings.write_string(b, "None")
	case Fast_PFor_Kind:
		fmt.sbprintf(b, "FastPFor(%s)", fast_pfor_kind_debug_names[v])
	case Physical_Encoding_Var_Int:
		strings.write_string(b, "VarInt")
	case Physical_Encoding_Bit_Packed:
		strings.write_string(b, "BitPacked")
	}
}

// The `FastPFor` block size and word order a wire version codes its integer streams with.
// derive(Debug)
Fast_PFor_Kind :: enum u8 {
	// 256-value blocks over big-endian words
	Block256_Be,
	// 128-value blocks over little-endian words, which only a v2 layer has.
	Block128_Le,
}

// RawStream types

Int_Encoding :: struct {
	logical:  Logical_Encoding,
	physical: Physical_Encoding,
}

@(private, require_results)
int_encoding_none :: proc(kind: Value_Kind) -> Int_Encoding {
	return Int_Encoding{logical = logical_encoding_none(kind), physical = Physical_Encoding_None{}}
}

// Rejects a count of values that `payload` cannot hold, before anything is allocated for them.
// A v1 RLE stream counts its words here, and a v2 one its run total, which only its runs bound.
// Vertex copies hold any count, so a predicted stream with copies is not bounded here.
@(private)
int_encoding_check_count :: proc(self: Int_Encoding, count: u32, payload: []u8) -> Mlt_Error {
	bytes := u64(len(payload))
	max_words: u64
	switch physical in self.physical {
	case Fast_PFor_Kind:
		max_words = bytes / 4 * 1024
	case Physical_Encoding_None, Physical_Encoding_Var_Int:
		max_words = bytes
	case Physical_Encoding_Bit_Packed:
		max_words = bytes * 8
	}
	switch logical in self.logical {
	case Int_Logical:
		if logical_encoding_scans_to_end(self.logical) {
			return nil
		}
		// A string blob counts its strings, and an empty string takes no byte.
		if _, unencoded := self.physical.(Physical_Encoding_None); unencoded {
			return nil
		}
	case Bool_Logical:
		switch _ in logical {
		case Bool_Logical_None:
			max_words = bytes * 8
		case Rle_Meta, Bool_Logical_Self_Delimited_Byte_Rle:
			// A byte-RLE run of two bytes expands to at most 130 bytes.
			max_words = bytes * 65 * 8
		}
	case Vertex_Logical:
		#partial switch _ in logical {
		case Vertex_Logical_Predicted, Vertex_Logical_Predicted_Xyz:
			if FEATURE_UNSTABLE_V2 && len(payload) != 0 && payload[0] & PREDICTED_COPIES != 0 {
				return nil
			}
			// Each component of a predicted vertex takes at least one bit.
			max_words = bytes * 8 * u64(vertex_logical_words_per_vertex(logical))
		}
	case Float_Logical:
	}
	words := u64(count) * u64(logical_encoding_words_per_value(self.logical))
	if words > max_words {
		return Mlt_Error_Count_Past_Payload{count = count, bytes = len(payload)}
	}
	return nil
}

// Metadata about an encoded stream
Stream_Meta :: struct {
	stream_type: Stream_Type,
	encoding:    Int_Encoding,
	num_values:  u32,
}

// A meta for a stream of `num_words` physical words, which a vertex stream counts in vertices.
@(private)
stream_meta_new2 :: #force_inline proc(
	stream_type: Stream_Type,
	logical: Logical_Encoding,
	physical: Physical_Encoding,
	num_words: int,
) -> (
	meta: Stream_Meta,
	err: Mlt_Error,
) {
	enc := Int_Encoding {
		logical  = logical,
		physical = physical,
	}
	words := try_from_int(u32(num_words), num_words >= 0 && num_words <= int(max(u32))) or_return
	per_value := logical_encoding_words_per_value(logical)
	if words % per_value != 0 {
		return {}, Mlt_Error_Partial_Vertex{words, per_value}
	}
	return Stream_Meta{stream_type = stream_type, encoding = enc, num_values = words / per_value}, nil
}

// The physical words the stream's values span.
@(private)
stream_meta_num_words :: #force_inline proc(self: ^Stream_Meta) -> (words: u32, err: Mlt_Error) {
	product, overflow := intrinsics.overflow_mul(
		self.num_values,
		logical_encoding_words_per_value(self.encoding.logical),
	)
	return maybe_or_overflow(product, !overflow)
}

@(private)
stream_meta_make_none :: #force_inline proc(
	stream_type: Stream_Type,
	kind: Value_Kind,
	num_values: int,
) -> (
	meta: Stream_Meta,
	err: Mlt_Error,
) {
	enc := int_encoding_none(kind)
	count := try_from_int(u32(num_values), num_values >= 0 && num_values <= int(max(u32))) or_return
	return Stream_Meta{stream_type = stream_type, encoding = enc, num_values = count}, nil
}

// Representation of an encoded stream
Raw_Stream :: struct {
	meta: Stream_Meta,
	// Borrowed: valid until the tile bytes are freed.
	data: []u8,
}
