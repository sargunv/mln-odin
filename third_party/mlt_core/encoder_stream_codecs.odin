package mln_third_party_mlt_core

import "base:intrinsics"
import "base:runtime"
import "core:slice"

import "mln:support"
import fastpfor "mln:third_party/fastpfor"

// The encoders' scratch buffers, passed alongside an `Encoder` while a
// stream is transformed and serialized.
//
// Make with `codecs_default`; free with `codecs_destroy`.
@(private)
Codecs :: struct {
	logical:  Logical_Codecs,
	physical: Physical_Codecs,
}

// Empty buffers that grow from `allocator`. Free with `codecs_destroy`.
@(private, require_results)
codecs_default :: proc(allocator := context.allocator) -> Codecs {
	return {logical = logical_codecs_default(allocator), physical = physical_codecs_default(allocator)}
}

// Bytes of scratch capacity held across the codecs' buffers.
@(private)
codecs_scratch_bytes :: proc(self: ^Codecs) -> int {
	l, p := &self.logical, &self.physical
	return(
		4 * (cap(l.u32_tmp) + cap(l.u32_tmp2) + cap(l.hilbert_offsets) + cap(l.hilbert_dict_xy) + cap(p.u32_tmp)) +
		8 * (cap(l.u64_tmp) + cap(l.u64_tmp2) + cap(l.hilbert_indexed)) +
		cap(l.u8_tmp) +
		cap(l.u8_tmp2) +
		cap(p.u8_tmp) \
	)
}

@(private)
codecs_destroy :: proc(self: ^Codecs) {
	logical_codecs_destroy(&self.logical)
	physical_codecs_destroy(&self.physical)
	self^ = {}
}

// The physical encoders' scratch buffers and the `FastPFOR` codec.
//
// Make with `physical_codecs_default`; free with `physical_codecs_destroy`.
@(private)
Physical_Codecs :: struct {
	u32_tmp:     [dynamic]u32, // Owned.
	u8_tmp:      [dynamic]u8, // Owned.
	fastpfor256: fastpfor.Fast_PFor_Codec, // Owned.
	allocator:   runtime.Allocator,
}

// Empty buffers that grow from `allocator`. Free with `physical_codecs_destroy`.
@(private, require_results)
physical_codecs_default :: proc(allocator := context.allocator) -> Physical_Codecs {
	return {
		u32_tmp = make([dynamic]u32, allocator),
		u8_tmp = make([dynamic]u8, allocator),
		fastpfor256 = fastpfor.fast_pfor_codec_default(allocator),
		allocator = allocator,
	}
}

@(private)
physical_codecs_destroy :: proc(self: ^Physical_Codecs) {
	delete(self.u32_tmp)
	delete(self.u8_tmp)
	fastpfor.fast_pfor_codec_destroy(&self.fastpfor256)
	self^ = {}
}

// The logical encoders' scratch buffers.
//
// Make with `logical_codecs_default`; free with `logical_codecs_destroy`.
@(private)
Logical_Codecs :: struct {
	u32_tmp:         [dynamic]u32, // Owned.
	u32_tmp2:        [dynamic]u32, // Owned.
	u64_tmp:         [dynamic]u64, // Owned.
	u64_tmp2:        [dynamic]u64, // Owned.
	u8_tmp:          [dynamic]u8, // Owned.
	u8_tmp2:         [dynamic]u8, // Owned.

	// Reusable scratch for the Hilbert vertex-dictionary builder. The three
	// slots are taken out (`v := x; x = {}`) for the duration of a build so the
	// caller can hold a slice into one slot while passing `^Codecs`
	// to a stream writer; capacity is preserved across geometry columns.
	hilbert_offsets: [dynamic]u32, // Owned.
	hilbert_indexed: [dynamic]u64, // Owned.
	hilbert_dict_xy: [dynamic]i32, // Owned.
	allocator:       runtime.Allocator,
}

// Empty buffers that grow from `allocator`. Free with `logical_codecs_destroy`.
@(private, require_results)
logical_codecs_default :: proc(allocator := context.allocator) -> Logical_Codecs {
	return {
		u32_tmp = make([dynamic]u32, allocator),
		u32_tmp2 = make([dynamic]u32, allocator),
		u64_tmp = make([dynamic]u64, allocator),
		u64_tmp2 = make([dynamic]u64, allocator),
		u8_tmp = make([dynamic]u8, allocator),
		u8_tmp2 = make([dynamic]u8, allocator),
		hilbert_offsets = make([dynamic]u32, allocator),
		hilbert_indexed = make([dynamic]u64, allocator),
		hilbert_dict_xy = make([dynamic]i32, allocator),
		allocator = allocator,
	}
}

@(private)
logical_codecs_destroy :: proc(self: ^Logical_Codecs) {
	delete(self.u32_tmp)
	delete(self.u32_tmp2)
	delete(self.u64_tmp)
	delete(self.u64_tmp2)
	delete(self.u8_tmp)
	delete(self.u8_tmp2)
	delete(self.hilbert_offsets)
	delete(self.hilbert_indexed)
	delete(self.hilbert_dict_xy)
	self^ = {}
}

// Pack `values` into a byte-RLE presence bitmap.
//
// `encoded` borrows `self.u8_tmp2`: valid until `self` is next used.
@(private)
logical_codecs_encode_bools :: proc(
	self: ^Logical_Codecs,
	values: []bool,
) -> (
	meta: Logical_Encoding,
	encoded: []u8,
	err: Mlt_Error,
) {
	num_values := try_from_int(u32(len(values)), len(values) <= int(max(u32))) or_return
	data := encode_bools_to_bytes(values, &self.u8_tmp)
	encoded = encode_byte_rle(data, &self.u8_tmp2)
	num_rle_values := try_from_int(u32(len(encoded)), len(encoded) <= int(max(u32))) or_return
	return Bool_Logical(Rle_Meta{runs = support.div_ceil(num_values, 8), num_rle_values = num_rle_values}),
		encoded,
		nil
}

// Write a bool stream of `stream_type`: the values packed into a byte-RLE
// bitmap.
@(private)
codecs_write_bool_stream :: proc(self: ^Codecs, values: []bool, stream_type: Stream_Type, enc: ^Encoder) -> Mlt_Error {
	logical, vals := logical_codecs_encode_bools(&self.logical, values) or_return
	meta := stream_meta_new2(stream_type, logical, Physical_Encoding_None{}, len(values)) or_return
	return write_stream_payload(enc, meta, true, vals)
}

@(private)
codecs_write_presence_stream :: proc(self: ^Codecs, values: []bool, enc: ^Encoder) -> Mlt_Error {
	return codecs_write_bool_stream(self, values, Stream_Type_Present{}, enc)
}

// Write `values` as raw little-endian floats (`f32` or `f64`).
//
// Takes the codecs, which it doesn't use, to match the other stream writers.
@(private)
codecs_write_float_stream :: proc(
	self: ^Codecs,
	values: []$T,
	ctx: ^Stream_Ctx,
	enc: ^Encoder,
) -> Mlt_Error where T == f32 ||
	T == f64 {
	#assert(ODIN_ENDIAN == .Little, "not implemented for non-little-endian targets")

	meta := stream_meta_make_none(ctx.stream_type, .Float, len(values)) or_return
	return write_stream_payload(enc, meta, false, slice.to_bytes(values))
}

// Write an integer stream of `values` (`u8`, `i8`, `u32`, `i32`, `u64` or
// `i64`): the encoding an explicit encoder pins, else the shortest of the
// candidates the data's profile makes worth trying.
@(private)
codecs_write_int_stream :: proc(self: ^Codecs, values: []$T, ctx: ^Stream_Ctx, enc: ^Encoder) -> Mlt_Error {
	// The stream's word type, which the `logical_int_codec_*` members for `[]T`
	// return.
	Output :: u64 when size_of(T) == 8 else u32

	rle_layout := Rle_Layout.Split

	// FIXME: does StreamMeta encode values.len() or vals1.len()?
	if int_enc, ok := encoder_override_int_enc(enc, ctx); ok {
		le: Logical_Encoding
		vals: []Output
		switch int_enc.logical {
		case .None:
			le, vals = Int_Logical(Int_Logical_None{}), logical_int_codec_none([]T, &self.logical, values)
		case .Delta:
			le, vals = Int_Logical(Int_Logical_Delta{}), logical_int_codec_delta([]T, &self.logical, values)
		case .Rle:
			le, vals = logical_int_codec_rle([]T, &self.logical, values, rle_layout) or_return
		case .Delta_Rle:
			le, vals = logical_int_codec_delta_rle([]T, &self.logical, values, rle_layout) or_return
		}
		return physical_codecs_write_encoded_as(&self.physical, ctx, enc, le, vals, int_enc.physical)
	}

	if len(values) == 0 {
		vals1 := logical_int_codec_none([]T, &self.logical, values)
		vals2 := physical_int_stream_kind_none([]Output, &self.physical, vals1)
		meta := stream_meta_new2(
			ctx.stream_type,
			Int_Logical(Int_Logical_None{}),
			Physical_Encoding_None{},
			len(vals1),
		) or_return
		return write_stream_payload(enc, meta, false, vals2)
	}

	// A single value has no deltas or runs, so Delta/FastPFOR never help - skip the competition.
	// VarInt is shorter until the value needs all its bytes; fixed-width plain wins after that.
	logical, physical := &self.logical, &self.physical
	if len(values) == 1 {
		if none := logical_int_codec_none([]T, logical, values); len(none) == 1 {
			n := u64(none[0])
			varint_len := support.div_ceil(max(64 - int(intrinsics.count_leading_zeros(n)), 1), 7)
			encoded := none[:1]
			pe: Physical_Encoding
			payload: []u8
			if varint_len <= size_of(Output) * len(encoded) {
				pe, payload = Physical_Encoding_Var_Int{}, physical_codecs_varint(physical, encoded)
			} else {
				pe, payload = Physical_Encoding_None{}, slice.to_bytes(encoded)
			}
			meta := stream_meta_new2(ctx.stream_type, Int_Logical(Int_Logical_None{}), pe, 1) or_return
			return write_stream_payload(enc, meta, false, payload)
		}
	}

	fastpfor := encoder_config_fastpfor(enc.cfg)
	alt := encoder_try_alternatives(enc)

	sample := logical_int_codec_none([]T, logical, data_profile_take_sample(values))
	profile := data_profile_profile(intrinsics.type_integer_to_signed(Output), sample)

	if data_profile_delta_is_beneficial(&profile) &&
	   (data_profile_rle_is_viable(&profile) || data_profile_delta_rle_is_viable(&profile)) {
		logical_enc, delta_rle_values := logical_int_codec_delta_rle([]T, logical, values, rle_layout) or_return
		physical_codecs_write_alternatives(
			physical,
			&alt,
			delta_rle_values,
			logical_enc,
			ctx.stream_type,
			fastpfor,
		) or_return
	}
	if data_profile_delta_is_beneficial(&profile) {
		delta_values := logical_int_codec_delta([]T, logical, values)
		physical_codecs_write_alternatives(
			physical,
			&alt,
			delta_values,
			Int_Logical(Int_Logical_Delta{}),
			ctx.stream_type,
			fastpfor,
		) or_return
	}
	if data_profile_rle_is_viable(&profile) {
		logical_enc, rle_values := logical_int_codec_rle([]T, logical, values, rle_layout) or_return
		physical_codecs_write_alternatives(
			physical,
			&alt,
			rle_values,
			logical_enc,
			ctx.stream_type,
			fastpfor,
		) or_return
	}
	none := logical_int_codec_none([]T, logical, values)
	return physical_codecs_write_alternatives(
		physical,
		&alt,
		none,
		Int_Logical(Int_Logical_None{}),
		ctx.stream_type,
		fastpfor,
	)
}
