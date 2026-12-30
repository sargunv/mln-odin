package mln_third_party_mlt_core

import "base:intrinsics"

// Decode a boolean stream (presence or bool data) into a packed bitvector.
//
// The logical encoding names how the bits are stored:
// - tag `0x01` (`logical = Rle`): byte-RLE compressed bitmap, decompressed
//   into an owned `Bit_Slice` (its bytes come from `allocator`).
// - `logical = None`: raw bitmap, borrowed straight from the tile bytes.
// - tag `0x02` (`logical = Self_Delimited_Byte_Rle`): byte RLE that ends itself, built into an
//   owned `Bit_Slice`.
//
// The result is always exactly `num_values` bits. Free it with `bit_slice_destroy`.
@(private)
raw_stream_decode_bitvec :: proc(
	self: Raw_Stream,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	bits_: Bit_Slice,
	err: Mlt_Error,
) {
	num_values := int(self.meta.num_values)
	num_bytes := (num_values + 7) / 8
	if logical, ok := self.meta.encoding.logical.(Bool_Logical); ok {
		switch _ in logical {
		case Rle_Meta:
			bytes := decode_byte_rle(self.data, num_bytes, dec, allocator) or_return
			if size_err := fail_if_invalid_stream_size(len(bytes), num_bytes); size_err != nil {
				delete(bytes)
				return {}, size_err
			}
			return Bit_Slice{bytes = bytes[:], len = num_values, owned = true, allocator = allocator}, nil
		case Bool_Logical_None:
			if _, raw := self.meta.encoding.physical.(Physical_Encoding_None); raw {
				fail_if_invalid_stream_size(len(self.data), num_bytes) or_return
				return Bit_Slice{bytes = self.data, len = num_values}, nil
			}
		case Bool_Logical_Self_Delimited_Byte_Rle:
			when FEATURE_UNSTABLE_V2 {
				rest: []u8
				rest, bits_ = presence_coding_read(
					self.data,
					self.meta.num_values,
					.Byte_Rle,
					&dec.budget,
					allocator,
				) or_return
				if len(rest) != 0 {
					bit_slice_destroy(&bits_)
					return {}, Mlt_Error_Invalid_Decoding_Stream_Size{len(self.data) - len(rest), len(self.data)}
				}
				return bits_, nil
			}
		}
	}
	return {}, Mlt_Error_Not_Implemented("unsupported bool stream encoding")
}

// Decode a boolean data stream into one `bool` per value, charging `dec`.
//
// Prefer `raw_stream_decode_bitvec`, which keeps the wire's packed layout.
// This 8x expansion exists for the dense `[dynamic]bool` of a boolean column.
//
// Returns memory from `allocator`; free with `delete`.
raw_stream_decode_bools :: proc(
	self: Raw_Stream,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	bools: [dynamic]bool,
	err: Mlt_Error,
) {
	bits := raw_stream_decode_bitvec(self, dec, allocator) or_return
	defer bit_slice_destroy(&bits)
	bools = decoder_alloc(bool, dec, bits.len, allocator) or_return
	for i in 0 ..< bits.len {
		bit, _ := bit_slice_get(&bits, i)
		append(&bools, bit)
	}
	debug_assert_length(bools[:], bits.len)
	return bools, nil
}

// Decode via physical type `W`, then narrow to `N`, erroring if a value is out of range.
//
// Returns memory from `allocator`; free with `delete`.
raw_stream_decode_narrow :: proc(
	$N: typeid,
	$W: typeid,
	self: Raw_Stream,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]N,
	err: Mlt_Error,
) where intrinsics.type_is_integer(N) &&
	intrinsics.type_is_integer(W) {
	wide := raw_stream_decode_ints(W, self, dec, allocator) or_return
	defer delete(wide)
	out = make([dynamic]N, 0, len(wide), allocator)
	for v in wide {
		if v < W(min(N)) || v > W(max(N)) {
			delete(out)
			return nil, Mlt_Error_Try_From_Int_Error{too_small = v < W(min(N))}
		}
		append(&out, N(v))
	}
	return out, nil
}

// Decode an integer stream into `[dynamic]T`, applying the logical transform.
//
// Unsigned `T` with no logical transform decodes straight into a fresh array.
// Everything else goes through the decoder's scratch buffer, since signed
// types always need at least a zigzag transform.
//
// Returns memory from `allocator`; free with `delete`.
raw_stream_decode_ints :: proc(
	$T: typeid,
	self: Raw_Stream,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	result: [dynamic]T,
	err: Mlt_Error,
) {
	self := self
	meta := self.meta
	if logical_encoding_is_identity(meta.encoding.logical) {
		out, ok := decode_int_decode_none_passthrough(T, &self, dec, allocator) or_return
		if ok {
			return out, nil
		}
	}
	scratch := decode_int_scratch(T, dec)
	buf := scratch^
	scratch^ = {}
	if bits_err := raw_stream_decode_bits(&self, &buf, dec, allocator); bits_err != nil {
		delete(buf)
		return nil, bits_err
	}
	result, err = decode_int_logical_decode(T, Logical_Value{meta = meta}, buf[:], dec, allocator)
	clear(&buf)
	scratch^ = buf
	return result, err
}

// Decode a Framed, Exception-Free ALP stream's 64-bit offsets back into the scaled integers they
// were measured from.
//
// Returns memory from `allocator`; free with `delete`.
@(private)
raw_stream_decode_alp_codes :: proc(
	self: Raw_Stream,
	params: Alp,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	codes: [dynamic]i64,
	err: Mlt_Error,
) {
	self := self
	buf := dec.buffer_u64
	dec.buffer_u64 = {}
	defer {
		clear(&buf)
		dec.buffer_u64 = buf
	}
	raw_stream_decode_bits(&self, &buf, dec, allocator) or_return
	codes = decoder_alloc(i64, dec, len(buf), allocator) or_return
	for offset in buf {
		append(&codes, alp_code_at(params, offset))
	}
	return codes, nil
}

// Decode a stream of `f32`/`f64` from raw little-endian bytes, charging `dec`.
//
// Floats are stored raw only. A stream tagged with an encoding floats do not
// have is rejected instead of being reinterpreted as little-endian bytes.
//
// Returns memory from `allocator`; free with `delete`.
raw_stream_decode_floats :: proc(
	$T: typeid,
	self: Raw_Stream,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]T,
	err: Mlt_Error,
) where T == f32 ||
	T == f64 {
	raw_logical := false
	if logical, ok := self.meta.encoding.logical.(Float_Logical); ok {
		_, raw_logical = logical.(Float_Logical_None)
	}
	if !raw_logical {
		return nil, Mlt_Error_Unsupported_Logical_Encoding {
			self.meta.encoding.logical,
			"float streams, which are stored raw",
		}
	}
	switch _ in self.meta.encoding.physical {
	case Physical_Encoding_None:
	case Physical_Encoding_Var_Int:
		return nil, Mlt_Error_Unsupported_Physical_Encoding("varint floats")
	case Fast_PFor_Kind:
		return nil, Mlt_Error_Unsupported_Physical_Encoding("FastPFOR floats")
	case Physical_Encoding_Bit_Packed:
		return nil, Mlt_Error_Unsupported_Physical_Encoding("bit-packed floats")
	}
	num := int(self.meta.num_values)
	width := size_of(T)
	product, overflow := intrinsics.overflow_mul(num, width)
	expected := maybe_or_overflow(product, !overflow) or_return
	fail_if_invalid_stream_size(len(self.data), expected) or_return
	decoder_consume_items(T, dec, num) or_return

	out = make([dynamic]T, 0, num, allocator)
	for i in 0 ..< num {
		chunk := self.data[i * width:(i + 1) * width]
		bits := u64(0)
		for j := width - 1; j >= 0; j -= 1 {
			bits = bits << 8 | u64(chunk[j])
		}
		when T == f32 {
			append(&out, transmute(f32)u32(bits))
		} else {
			append(&out, transmute(f64)bits)
		}
	}
	return out, nil
}

// Physically decode the stream into `buf` as `T` (`u32` or `u64`) values.
//
// `buf` is cleared first, and its contents are replaced by memory from its
// own allocator, or from `allocator` when it has none. The caller decides
// whether the result is charged to `dec`. v1's `FastPFOR` is `u32`-only; decoding
// a `u64` stream of it returns an error.
raw_stream_decode_bits :: proc(
	self: ^Raw_Stream,
	buf: ^[dynamic]$T,
	dec: ^Decoder,
	allocator := context.allocator,
) -> Mlt_Error {
	clear(buf)
	num_words := stream_meta_num_words(&self.meta) or_return
	words_allocator := buf.allocator if buf.allocator.procedure != nil else allocator
	words: [dynamic]T
	switch kind in self.meta.encoding.physical {
	case Physical_Encoding_None:
		words = decode_bytes_to_words(T, self.data, num_words, dec, words_allocator) or_return
	case Fast_PFor_Kind:
		words = physical_word_decode_fastpfor(T, self.data, num_words, kind, dec, words_allocator) or_return
	case Physical_Encoding_Bit_Packed:
		when FEATURE_UNSTABLE_V2 {
			decoder_consume_items(T, dec, int(num_words)) or_return
			words = bitpack_unpack(T, self.data, num_words, words_allocator) or_return
		} else {
			return Mlt_Error_Unsupported_Physical_Encoding("bit-packed values")
		}
	case Physical_Encoding_Var_Int:
		// Interleaved RLE stores no run count: `num_values` is the decoded
		// count, so the varint pairs are scanned to the end.
		if logical_encoding_scans_to_end(self.meta.encoding.logical) {
			words = parse_varint_list_all(T, self.data, dec, words_allocator) or_return
		} else {
			_, words = parse_varint_list(T, self.data, num_words, dec, words_allocator) or_return
		}
	}
	delete(buf^)
	buf^ = words
	return nil
}

// Logical output integer type of a decoded stream (`i32` / `u32` / `i64` / `u64`).
//
// The groups `decode_int_scratch`, `decode_int_logical_decode` and
// `decode_int_decode_none_passthrough` pick the procs below. The scratch buffer
// holds the stream's words, `u32` or `u64`.
// `decode_int_decode_none_passthrough` is the fast path for `Int_Logical_None`:
// for unsigned types the physical words are already the output, so they decode
// straight into a fresh array (`ok = true`). Signed types return `ok = false`
// (zigzag transform always required), so they fall through to the general path.

// The reusable scratch buffer the decoder holds for this physical width.
// impl(DecodeInt)
i32_scratch :: #force_inline proc($T: typeid, dec: ^Decoder) -> ^[dynamic]u32 where T == i32 {
	return &dec.buffer_u32
}

// Apply the logical transform (zigzag / delta / RLE / Morton / …).
// impl(DecodeInt)
i32_logical_decode :: proc(
	$T: typeid,
	lv: Logical_Value,
	data: []u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	[dynamic]i32,
	Mlt_Error,
) where T ==
	i32 {
	return logical_value_decode_i32(lv, data, dec, allocator)
}

// impl(DecodeInt)
i32_decode_none_passthrough :: proc(
	$T: typeid,
	stream: ^Raw_Stream,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]i32,
	ok: bool,
	err: Mlt_Error,
) where T ==
	i32 {
	return nil, false, nil
}

// impl(DecodeInt)
u32_scratch :: #force_inline proc($T: typeid, dec: ^Decoder) -> ^[dynamic]u32 where T == u32 {
	return &dec.buffer_u32
}

// impl(DecodeInt)
u32_logical_decode :: proc(
	$T: typeid,
	lv: Logical_Value,
	data: []u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	[dynamic]u32,
	Mlt_Error,
) where T ==
	u32 {
	return logical_value_decode_u32(lv, data, dec, allocator)
}

// impl(DecodeInt)
u32_decode_none_passthrough :: proc(
	$T: typeid,
	stream: ^Raw_Stream,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]u32,
	ok: bool,
	err: Mlt_Error,
) where T ==
	u32 {
	out = make([dynamic]u32, allocator)
	if err = raw_stream_decode_bits(stream, &out, dec, allocator); err != nil {
		delete(out)
		return nil, false, err
	}
	return out, true, nil
}

// impl(DecodeInt)
i64_scratch :: #force_inline proc($T: typeid, dec: ^Decoder) -> ^[dynamic]u64 where T == i64 {
	return &dec.buffer_u64
}

// impl(DecodeInt)
i64_logical_decode :: proc(
	$T: typeid,
	lv: Logical_Value,
	data: []u64,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	[dynamic]i64,
	Mlt_Error,
) where T ==
	i64 {
	return logical_value_decode_i64(lv, data, dec, allocator)
}

// impl(DecodeInt)
i64_decode_none_passthrough :: proc(
	$T: typeid,
	stream: ^Raw_Stream,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]i64,
	ok: bool,
	err: Mlt_Error,
) where T ==
	i64 {
	return nil, false, nil
}

// impl(DecodeInt)
u64_scratch :: #force_inline proc($T: typeid, dec: ^Decoder) -> ^[dynamic]u64 where T == u64 {
	return &dec.buffer_u64
}

// impl(DecodeInt)
u64_logical_decode :: proc(
	$T: typeid,
	lv: Logical_Value,
	data: []u64,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	[dynamic]u64,
	Mlt_Error,
) where T ==
	u64 {
	return logical_value_decode_u64(lv, data, dec, allocator)
}

// impl(DecodeInt)
u64_decode_none_passthrough :: proc(
	$T: typeid,
	stream: ^Raw_Stream,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]u64,
	ok: bool,
	err: Mlt_Error,
) where T ==
	u64 {
	out = make([dynamic]u64, allocator)
	if err = raw_stream_decode_bits(stream, &out, dec, allocator); err != nil {
		delete(out)
		return nil, false, err
	}
	return out, true, nil
}
