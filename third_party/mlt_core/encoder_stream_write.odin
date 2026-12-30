package mln_third_party_mlt_core

import "core:slice"

import fastpfor "mln:third_party/fastpfor"

// The codecs are generated proc groups over the slice type `$T` of their input,
// which each member takes first so that a caller generic over `T` selects one:
//
// - `physical_int_stream_kind_none`, `_fastpfor` and `_fastpfor_codes`, over
//   the words of a stream, `[]u32` and `[]u64`.
// - `logical_int_codec_none`, `_delta`, `_rle` and `_delta_rle`, over the values,
//   whose members are named `logical_codecs_<input>_<codec>`. They return the
//   stream's words: `u64` for the 64-bit inputs, `u32` for the rest.

// Write one stream (header + payload) to `enc`, using the stream-header codec of the wire version.
@(private)
write_stream_payload :: #force_inline proc(
	enc: ^Encoder,
	meta: Stream_Meta,
	is_boolean: bool,
	payload: []u8,
) -> Mlt_Error {
	meta := meta
	byte_length := try_from_int(u32(len(payload)), len(payload) <= int(max(u32))) or_return
	write_stream_meta(&meta, &enc.data, is_boolean, byte_length) or_return
	append(&enc.data, ..payload)
	return nil
}

// The words' little-endian bytes. Borrowed: a view of `values`.
// impl(PhysicalIntStreamKind, none)
@(private)
slice_u32_none :: #force_inline proc($T: typeid, _physical: ^Physical_Codecs, values: []u32) -> []u8 where T == []u32 {
	#assert(ODIN_ENDIAN == .Little, "PhysicalEncoding::none is not implemented for non-little-endian targets")
	return slice.to_bytes(values)
}

// The words' little-endian bytes. Borrowed: a view of `values`.
// impl(PhysicalIntStreamKind, none)
@(private)
slice_u64_none :: #force_inline proc($T: typeid, _physical: ^Physical_Codecs, values: []u64) -> []u8 where T == []u64 {
	#assert(ODIN_ENDIAN == .Little, "PhysicalEncoding::none is not implemented for non-little-endian targets")
	return slice.to_bytes(values)
}

// Varint-encode `values` into the scratch buffer. Borrowed: valid until
// `self` is next used.
@(private)
physical_codecs_varint :: proc(self: ^Physical_Codecs, values: []$T) -> []u8 where T == u32 || T == u64 {
	// A stack buffer, as `var_int_encode_var_bytes` would allocate for every value.
	clear(&self.u8_tmp)
	buf: [10]u8
	for v in values {
		n := u64_encode_var(u64(v), buf[:])
		append(&self.u8_tmp, ..buf[:n])
	}
	return self.u8_tmp[:]
}

// `FastPFOR`-encode `values` into the scratch buffer, as the words' bytes.
// Borrowed: valid until `self` is next used.
@(private)
physical_codecs_fastpfor :: proc(
	self: ^Physical_Codecs,
	kind: Fast_PFor_Kind,
	values: []u32,
) -> (
	bytes_: []u8,
	err: Mlt_Error,
) {
	clear(&self.u32_tmp)
	if len(values) != 0 {
		switch kind {
		case .Block256_Be:
			mlt_error_from_fast_pfor_error(
				fastpfor.fast_pfor_codec_encode(&self.fastpfor256, values, &self.u32_tmp),
			) or_return
			// v1 stores the compressed words big-endian, so swap them on the way out.
			for &word in self.u32_tmp {
				word = transmute(u32)u32be(word)
			}
		case .Block128_Le:
			// Only v2 layers have it, and nothing here writes those.
			return nil, Mlt_Error_Unsupported_Physical_Encoding("writing FastPFOR of 128-value blocks")
		}
	}
	return slice.to_bytes(self.u32_tmp[:]), nil
}

// Physically encode and write stream to the output.
@(private)
physical_codecs_write_encoded_as :: proc(
	self: ^Physical_Codecs,
	ctx: ^Stream_Ctx,
	enc: ^Encoder,
	le: Logical_Encoding,
	values: []$V,
	encode_as: Physical_Encoder,
) -> Mlt_Error {
	pe: Physical_Encoding
	vals: []u8
	switch encode_as {
	case .None:
		pe, vals = Physical_Encoding_None{}, physical_int_stream_kind_none([]V, self, values)
	case .Var_Int:
		pe, vals = Physical_Encoding_Var_Int{}, physical_codecs_varint(self, values)
	case .Fast_PFOR:
		kind := Fast_PFor_Kind.Block256_Be
		pe = kind
		vals = physical_int_stream_kind_fastpfor([]V, self, kind, values) or_return
	}
	meta := stream_meta_new2(ctx.stream_type, le, pe, len(values)) or_return
	return write_stream_payload(enc, meta, false, vals)
}

// Submit `values` to `alt` as a `FastPFOR` candidate (when the word type,
// the logical encoding and `fastpfor` all allow it), then a varint one.
@(private)
physical_codecs_write_alternatives :: proc(
	self: ^Physical_Codecs,
	alt: ^Alt_Session,
	values: []$V,
	logical: Logical_Encoding,
	stream_type: Stream_Type,
	fastpfor_: Maybe(Physical_Encoding),
) -> Mlt_Error {
	Env :: struct {
		self:        ^Physical_Codecs,
		values:      []V,
		logical:     Logical_Encoding,
		stream_type: Stream_Type,
		kind:        Fast_PFor_Kind,
	}

	// The caller may not want FastPFOR, and it cannot hold a stream that a decoder reads to its end.
	if !logical_encoding_scans_to_end(logical) {
		if pe, ok := fastpfor_.?; ok {
			if kind, is_fastpfor := pe.(Fast_PFor_Kind);
			   is_fastpfor && physical_int_stream_kind_fastpfor_codes([]V, kind) {
				env := Env{self, values, logical, stream_type, kind}
				alt_session_with(alt, proc(enc: ^Encoder, e: ^Env) -> Mlt_Error {
						meta := stream_meta_new2(e.stream_type, e.logical, e.kind, len(e.values)) or_return
						payload := physical_int_stream_kind_fastpfor([]V, e.self, e.kind, e.values) or_return
						return write_stream_payload(enc, meta, false, payload)
					}, &env) or_return
			}
		}
	}
	env := Env{self, values, logical, stream_type, {}}
	return alt_session_with(alt, proc(enc: ^Encoder, e: ^Env) -> Mlt_Error {
			meta := stream_meta_new2(e.stream_type, e.logical, Physical_Encoding_Var_Int{}, len(e.values)) or_return
			return write_stream_payload(enc, meta, false, physical_codecs_varint(e.self, e.values))
		}, &env)
}

// Whether `kind`'s `FastPFOR` variant has a form for `u32` words: always.
// impl(PhysicalIntStreamKind, fastpfor_codes)
@(private)
slice_u32_fastpfor_codes :: #force_inline proc($T: typeid, _kind: Fast_PFor_Kind) -> bool where T == []u32 {
	return true
}

// Borrowed: valid until `physical` is next used.
// impl(PhysicalIntStreamKind, fastpfor)
@(private)
slice_u32_fastpfor :: proc(
	$T: typeid,
	physical: ^Physical_Codecs,
	kind: Fast_PFor_Kind,
	values: []u32,
) -> (
	bytes_: []u8,
	err: Mlt_Error,
) where T ==
	[]u32 {
	return physical_codecs_fastpfor(physical, kind, values)
}

// Whether `kind`'s `FastPFOR` variant has a form for `u64` words. v1's has none.
// impl(PhysicalIntStreamKind, fastpfor_codes)
@(private)
slice_u64_fastpfor_codes :: #force_inline proc($T: typeid, kind: Fast_PFor_Kind) -> bool where T == []u64 {
	return kind != .Block256_Be
}

// impl(PhysicalIntStreamKind, fastpfor)
@(private)
slice_u64_fastpfor :: proc(
	$T: typeid,
	_physical: ^Physical_Codecs,
	_kind: Fast_PFor_Kind,
	_values: []u64,
) -> (
	bytes_: []u8,
	err: Mlt_Error,
) where T ==
	[]u64 {
	return nil, Mlt_Error_Unsupported_Physical_Encoding("v1 FastPFOR of u64")
}

@(private = "file")
encode_u8_as_u32 :: proc(values: []u8, target: ^[dynamic]u32) -> []u32 {
	clear(target)
	for v in values {
		append(target, u32(v))
	}
	return target[:]
}

@(private = "file")
encode_i8_zigzag :: proc(values: []i8, target: ^[dynamic]u32) -> []u32 {
	clear(target)
	for v in values {
		append(target, i32_encode(i32(v)))
	}
	return target[:]
}

// Delta-then-zigzag-encode narrow (`u8`/`i8`) values, widening each to `i32` first.
@(private = "file")
encode_narrow_delta :: proc(values: []$T, target: ^[dynamic]u32) -> []u32 where T == u8 || T == i8 {
	clear(target)
	reserve(target, len(values))
	prev := i32(0)
	for v in values {
		wide := i32(v)
		append(target, i32_encode(wide - prev))
		prev = wide
	}
	return target[:]
}

// impl(LogicalIntCodec, none)
@(private)
logical_codecs_u8_none :: proc($T: typeid, self: ^Logical_Codecs, values: []u8) -> []u32 where T == []u8 {
	return encode_u8_as_u32(values, &self.u32_tmp)
}

// impl(LogicalIntCodec, delta)
@(private)
logical_codecs_u8_delta :: proc($T: typeid, self: ^Logical_Codecs, values: []u8) -> []u32 where T == []u8 {
	return encode_narrow_delta(values, &self.u32_tmp)
}

// impl(LogicalIntCodec, rle)
@(private)
logical_codecs_u8_rle :: proc(
	$T: typeid,
	self: ^Logical_Codecs,
	values: []u8,
	layout: Rle_Layout,
) -> (
	encoding: Logical_Encoding,
	words: []u32,
	err: Mlt_Error,
) where T ==
	[]u8 {
	data := encode_u8_as_u32(values, &self.u32_tmp)
	meta := apply_rle(data, len(values), layout, &self.u32_tmp2) or_return
	return Int_Logical(Int_Logical_Rle(meta)), self.u32_tmp2[:], nil
}

// impl(LogicalIntCodec, delta_rle)
@(private)
logical_codecs_u8_delta_rle :: proc(
	$T: typeid,
	self: ^Logical_Codecs,
	values: []u8,
	layout: Rle_Layout,
) -> (
	encoding: Logical_Encoding,
	words: []u32,
	err: Mlt_Error,
) where T ==
	[]u8 {
	data := encode_narrow_delta(values, &self.u32_tmp)
	meta := apply_rle(data, len(values), layout, &self.u32_tmp2) or_return
	return Int_Logical(Int_Logical_Delta_Rle(meta)), self.u32_tmp2[:], nil
}

// impl(LogicalIntCodec, none)
@(private)
logical_codecs_i8_none :: proc($T: typeid, self: ^Logical_Codecs, values: []i8) -> []u32 where T == []i8 {
	return encode_i8_zigzag(values, &self.u32_tmp)
}

// impl(LogicalIntCodec, delta)
@(private)
logical_codecs_i8_delta :: proc($T: typeid, self: ^Logical_Codecs, values: []i8) -> []u32 where T == []i8 {
	return encode_narrow_delta(values, &self.u32_tmp)
}

// impl(LogicalIntCodec, rle)
@(private)
logical_codecs_i8_rle :: proc(
	$T: typeid,
	self: ^Logical_Codecs,
	values: []i8,
	layout: Rle_Layout,
) -> (
	encoding: Logical_Encoding,
	words: []u32,
	err: Mlt_Error,
) where T ==
	[]i8 {
	data := encode_i8_zigzag(values, &self.u32_tmp)
	meta := apply_rle(data, len(values), layout, &self.u32_tmp2) or_return
	return Int_Logical(Int_Logical_Rle(meta)), self.u32_tmp2[:], nil
}

// impl(LogicalIntCodec, delta_rle)
@(private)
logical_codecs_i8_delta_rle :: proc(
	$T: typeid,
	self: ^Logical_Codecs,
	values: []i8,
	layout: Rle_Layout,
) -> (
	encoding: Logical_Encoding,
	words: []u32,
	err: Mlt_Error,
) where T ==
	[]i8 {
	data := encode_narrow_delta(values, &self.u32_tmp)
	meta := apply_rle(data, len(values), layout, &self.u32_tmp2) or_return
	return Int_Logical(Int_Logical_Delta_Rle(meta)), self.u32_tmp2[:], nil
}

// Borrowed: `values` itself.
// impl(LogicalIntCodec, none)
@(private)
logical_codecs_u32_none :: proc($T: typeid, self: ^Logical_Codecs, values: []u32) -> []u32 where T == []u32 {
	return values
}

// impl(LogicalIntCodec, delta)
@(private)
logical_codecs_u32_delta :: proc($T: typeid, self: ^Logical_Codecs, values: []u32) -> []u32 where T == []u32 {
	return encode_zigzag_delta(slice.reinterpret([]i32, values), &self.u32_tmp)
}

// impl(LogicalIntCodec, rle)
@(private)
logical_codecs_u32_rle :: proc(
	$T: typeid,
	self: ^Logical_Codecs,
	values: []u32,
	layout: Rle_Layout,
) -> (
	encoding: Logical_Encoding,
	words: []u32,
	err: Mlt_Error,
) where T ==
	[]u32 {
	meta := apply_rle(values, len(values), layout, &self.u32_tmp) or_return
	return Int_Logical(Int_Logical_Rle(meta)), self.u32_tmp[:], nil
}

// impl(LogicalIntCodec, delta_rle)
@(private)
logical_codecs_u32_delta_rle :: proc(
	$T: typeid,
	self: ^Logical_Codecs,
	values: []u32,
	layout: Rle_Layout,
) -> (
	encoding: Logical_Encoding,
	words: []u32,
	err: Mlt_Error,
) where T ==
	[]u32 {
	data := encode_zigzag_delta(slice.reinterpret([]i32, values), &self.u32_tmp)
	meta := apply_rle(data, len(values), layout, &self.u32_tmp2) or_return
	return Int_Logical(Int_Logical_Delta_Rle(meta)), self.u32_tmp2[:], nil
}

// impl(LogicalIntCodec, none)
@(private)
logical_codecs_i32_none :: proc($T: typeid, self: ^Logical_Codecs, values: []i32) -> []u32 where T == []i32 {
	return encode_zigzag(values, &self.u32_tmp)
}

// impl(LogicalIntCodec, delta)
@(private)
logical_codecs_i32_delta :: proc($T: typeid, self: ^Logical_Codecs, values: []i32) -> []u32 where T == []i32 {
	return encode_zigzag_delta(values, &self.u32_tmp)
}

// impl(LogicalIntCodec, rle)
@(private)
logical_codecs_i32_rle :: proc(
	$T: typeid,
	self: ^Logical_Codecs,
	values: []i32,
	layout: Rle_Layout,
) -> (
	encoding: Logical_Encoding,
	words: []u32,
	err: Mlt_Error,
) where T ==
	[]i32 {
	data := encode_zigzag(values, &self.u32_tmp)
	meta := apply_rle(data, len(values), layout, &self.u32_tmp2) or_return
	return Int_Logical(Int_Logical_Rle(meta)), self.u32_tmp2[:], nil
}

// impl(LogicalIntCodec, delta_rle)
@(private)
logical_codecs_i32_delta_rle :: proc(
	$T: typeid,
	self: ^Logical_Codecs,
	values: []i32,
	layout: Rle_Layout,
) -> (
	encoding: Logical_Encoding,
	words: []u32,
	err: Mlt_Error,
) where T ==
	[]i32 {
	data := encode_zigzag_delta(values, &self.u32_tmp)
	meta := apply_rle(data, len(values), layout, &self.u32_tmp2) or_return
	return Int_Logical(Int_Logical_Delta_Rle(meta)), self.u32_tmp2[:], nil
}

// Borrowed: `values` itself.
// impl(LogicalIntCodec, none)
@(private)
logical_codecs_u64_none :: proc($T: typeid, self: ^Logical_Codecs, values: []u64) -> []u64 where T == []u64 {
	return values
}

// impl(LogicalIntCodec, delta)
@(private)
logical_codecs_u64_delta :: proc($T: typeid, self: ^Logical_Codecs, values: []u64) -> []u64 where T == []u64 {
	return encode_zigzag_delta(slice.reinterpret([]i64, values), &self.u64_tmp)
}

// impl(LogicalIntCodec, rle)
@(private)
logical_codecs_u64_rle :: proc(
	$T: typeid,
	self: ^Logical_Codecs,
	values: []u64,
	layout: Rle_Layout,
) -> (
	encoding: Logical_Encoding,
	words: []u64,
	err: Mlt_Error,
) where T ==
	[]u64 {
	meta := apply_rle(values, len(values), layout, &self.u64_tmp) or_return
	return Int_Logical(Int_Logical_Rle(meta)), self.u64_tmp[:], nil
}

// impl(LogicalIntCodec, delta_rle)
@(private)
logical_codecs_u64_delta_rle :: proc(
	$T: typeid,
	self: ^Logical_Codecs,
	values: []u64,
	layout: Rle_Layout,
) -> (
	encoding: Logical_Encoding,
	words: []u64,
	err: Mlt_Error,
) where T ==
	[]u64 {
	data := encode_zigzag_delta(slice.reinterpret([]i64, values), &self.u64_tmp)
	meta := apply_rle(data, len(values), layout, &self.u64_tmp2) or_return
	return Int_Logical(Int_Logical_Delta_Rle(meta)), self.u64_tmp2[:], nil
}

// impl(LogicalIntCodec, none)
@(private)
logical_codecs_i64_none :: proc($T: typeid, self: ^Logical_Codecs, values: []i64) -> []u64 where T == []i64 {
	return encode_zigzag(values, &self.u64_tmp)
}

// impl(LogicalIntCodec, delta)
@(private)
logical_codecs_i64_delta :: proc($T: typeid, self: ^Logical_Codecs, values: []i64) -> []u64 where T == []i64 {
	return encode_zigzag_delta(values, &self.u64_tmp)
}

// impl(LogicalIntCodec, rle)
@(private)
logical_codecs_i64_rle :: proc(
	$T: typeid,
	self: ^Logical_Codecs,
	values: []i64,
	layout: Rle_Layout,
) -> (
	encoding: Logical_Encoding,
	words: []u64,
	err: Mlt_Error,
) where T ==
	[]i64 {
	data := encode_zigzag(values, &self.u64_tmp)
	meta := apply_rle(data, len(values), layout, &self.u64_tmp2) or_return
	return Int_Logical(Int_Logical_Rle(meta)), self.u64_tmp2[:], nil
}

// impl(LogicalIntCodec, delta_rle)
@(private)
logical_codecs_i64_delta_rle :: proc(
	$T: typeid,
	self: ^Logical_Codecs,
	values: []i64,
	layout: Rle_Layout,
) -> (
	encoding: Logical_Encoding,
	words: []u64,
	err: Mlt_Error,
) where T ==
	[]i64 {
	data := encode_zigzag_delta(values, &self.u64_tmp)
	meta := apply_rle(data, len(values), layout, &self.u64_tmp2) or_return
	return Int_Logical(Int_Logical_Delta_Rle(meta)), self.u64_tmp2[:], nil
}
