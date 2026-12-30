package mln_third_party_mlt_core

import "base:intrinsics"
import "core:slice"

// Decode RLE (Run-Length Encoding) data.
//
// A run-length encoded stream is a sequence of runs, each a `(run_len, value)` pair
// that expands to `run_len` copies of `value`.
// The two layouts differ only in how those pairs are arranged in the stream:
//
// ```text
// logical values:   [7, 7, 7, 9, 5, 5]     runs = 3, num_rle_values = 6
// Split (v1):       [3, 1, 2][7, 9, 5]     all run lengths, then all values
// Interleaved (v2): [3, 7][1, 9][2, 5]     one (run_len, value) pair per run
// ```
//
// Split reads `runs` from the stream header, so the split point is known up front.
// Interleaved derives the run count from the data length, which must therefore be even.
// Both know `num_rle_values`, the expanded element count that the run lengths must sum to.
//
// Charges the decoder for the expanded output.
//
// Returns memory from `allocator`; free with `delete`.
rle_meta_decode :: proc(
	self: Rle_Meta,
	data: []$T,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	result: [dynamic]T,
	err: Mlt_Error,
) where intrinsics.type_is_integer(T) {
	when FEATURE_UNSTABLE_V2 {
		if self.layout == .Interleaved {
			return rle_meta_decode_interleaved(self, data, dec, allocator)
		}
	}
	doubled, overflow := intrinsics.overflow_mul(int(self.runs), 2)
	expected_len := maybe_or_overflow(doubled, !overflow) or_return
	fail_if_invalid_stream_size(len(data), expected_len) or_return

	run_lens, values := data[:self.runs], data[self.runs:]
	fail_if_invalid_stream_size(int(self.num_rle_values), int(rle_meta_calc_size(run_lens) or_return)) or_return

	alloc_size := int(self.num_rle_values)
	out := decoder_alloc(T, dec, alloc_size, allocator) or_return
	defer if err != nil {
		delete(out)
	}
	for run_len, i in run_lens {
		val := values[i]
		when !intrinsics.type_is_unsigned(T) {
			if run_len < 0 {
				return nil, i128(run_len)
			}
		}
		for _ in 0 ..< int(run_len) {
			append(&out, val)
		}
	}
	decoder_adjust_alloc(dec, out[:], alloc_size) or_return
	return out, nil
}

// Returns memory from `allocator`; free with `delete`.
@(private = "file")
rle_meta_decode_interleaved :: proc(
	self: Rle_Meta,
	data: []$T,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	result: [dynamic]T,
	err: Mlt_Error,
) where intrinsics.type_is_unsigned(T) {
	if len(data) % 2 != 0 {
		return nil, i128(len(data))
	}
	expected := int(self.num_rle_values)
	out := decoder_alloc(T, dec, expected, allocator) or_return
	defer if err != nil {
		delete(out)
	}
	for i := 0; i < len(data); i += 2 {
		run_len, val := data[i], data[i + 1]
		// Bounds the output before a run is written.
		if u64(run_len) > u64(expected - len(out)) {
			return nil, i128(run_len)
		}
		for _ in 0 ..< int(run_len) {
			append(&out, val)
		}
	}
	fail_if_invalid_stream_size(len(out), expected) or_return
	decoder_adjust_alloc(dec, out[:], expected) or_return
	return out, nil
}

@(private = "file")
rle_meta_calc_size :: proc(run_lens: []$T) -> (u32, Mlt_Error) {
	sum := T(0)
	for v in run_lens {
		next, overflow := intrinsics.overflow_add(sum, v)
		if overflow {
			return 0, i128(len(run_lens))
		}
		sum = next
	}
	if sum < 0 || u64(sum) > u64(max(u32)) {
		return 0, i128(len(run_lens))
	}
	return u32(sum), nil
}

@(require_results)
logical_technique_parse :: proc(value: u8) -> (Logical_Technique, Mlt_Error) {
	technique, ok := logical_technique_try_from_u8(value)
	if !ok {
		return {}, Mlt_Error_Parsing_Logical_Technique(value)
	}
	return technique, nil
}

// Logically decode `data` (physically decoded u32 words) into `[dynamic]i32`.
//
// Never called for `Int_Logical_None`, whose words `raw_stream_decode_ints`
// decodes straight into the output.
//
// Returns memory from `allocator`; free with `delete`.
logical_value_decode_i32 :: proc(
	self: Logical_Value,
	data: []u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]i32,
	err: Mlt_Error,
) {
	switch logical in self.meta.encoding.logical {
	case Int_Logical:
		switch v in logical {
		case Int_Logical_None:
			return decode_zigzag(i32, data, dec, allocator)
		case Int_Logical_Rle:
			expanded := rle_meta_decode(Rle_Meta(v), data, dec, allocator) or_return
			defer delete(expanded)
			return decode_zigzag(i32, expanded[:], dec, allocator)
		case Int_Logical_Delta:
			return decode_zigzag_delta(i32, i32, data, dec, allocator)
		case Int_Logical_Delta_Rle:
			expanded := rle_meta_decode(Rle_Meta(v), data, dec, allocator) or_return
			defer delete(expanded)
			return decode_zigzag_delta(i32, i32, expanded[:], dec, allocator)
		case Int_Logical_Delta2:
			return decode_zigzag_delta2(i32, i32, data, dec, allocator)
		}
	case Vertex_Logical:
		switch v in logical {
		case Vertex_Logical_None:
			return decode_zigzag(i32, data, dec, allocator)
		case Vertex_Logical_Componentwise_Delta:
			return decode_componentwise_delta_vec2s(i32, data, dec, allocator)
		case Vertex_Logical_Delta:
			return decode_zigzag_delta(i32, i32, data, dec, allocator)
		case Morton:
			return morton_decode_delta(v, data, dec, allocator)
		case Vertex_Logical_Predicted, Vertex_Logical_Predicted_Xyz:
			return nil, Mlt_Error_Unsupported_Logical_Encoding {
				self.meta.encoding.logical,
				"a stream decoded without the layer's topology",
			}
		}
	case Bool_Logical, Float_Logical:
	}
	return nil, Mlt_Error_Unsupported_Logical_Encoding{self.meta.encoding.logical, "i32"}
}

// Logically decode `data` (physically decoded u32 words) into `[dynamic]u32`.
//
// `raw_stream_decode_ints` doesn't call this for `Int_Logical_None`: it decodes
// those words straight into the output.
//
// Returns memory from `allocator`; free with `delete`.
logical_value_decode_u32 :: proc(
	self: Logical_Value,
	data: []u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]u32,
	err: Mlt_Error,
) {
	if logical, ok := self.meta.encoding.logical.(Int_Logical); ok {
		switch rle in logical {
		case Int_Logical_None:
			// Caller should have used the direct-output path; this is a fallback.
			decoder_consume_items(u32, dec, int(self.meta.num_values)) or_return
			return slice.clone_to_dynamic(data, allocator), nil
		case Int_Logical_Rle:
			return rle_meta_decode(Rle_Meta(rle), data, dec, allocator)
		case Int_Logical_Delta:
			return decode_zigzag_delta(i32, u32, data, dec, allocator)
		case Int_Logical_Delta_Rle:
			expanded := rle_meta_decode(Rle_Meta(rle), data, dec, allocator) or_return
			defer delete(expanded)
			return decode_zigzag_delta(i32, u32, expanded[:], dec, allocator)
		case Int_Logical_Delta2:
			return decode_zigzag_delta2(i32, u32, data, dec, allocator)
		}
	}
	return nil, Mlt_Error_Unsupported_Logical_Encoding{self.meta.encoding.logical, "u32"}
}

// Logically decode `data` (physically decoded u64 words) into `[dynamic]i64`.
//
// Never called for `Int_Logical_None`, whose words `raw_stream_decode_ints`
// decodes straight into the output.
//
// Returns memory from `allocator`; free with `delete`.
logical_value_decode_i64 :: proc(
	self: Logical_Value,
	data: []u64,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]i64,
	err: Mlt_Error,
) {
	if logical, ok := self.meta.encoding.logical.(Int_Logical); ok {
		switch rle in logical {
		case Int_Logical_None:
			return decode_zigzag(i64, data, dec, allocator)
		case Int_Logical_Delta:
			return decode_zigzag_delta(i64, i64, data, dec, allocator)
		case Int_Logical_Delta_Rle:
			expanded := rle_meta_decode(Rle_Meta(rle), data, dec, allocator) or_return
			defer delete(expanded)
			return decode_zigzag_delta(i64, i64, expanded[:], dec, allocator)
		case Int_Logical_Rle:
			// rle_meta_decode charges for the expanded u64 array; decode_zigzag charges for the i64 array
			expanded := rle_meta_decode(Rle_Meta(rle), data, dec, allocator) or_return
			defer delete(expanded)
			return decode_zigzag(i64, expanded[:], dec, allocator)
		case Int_Logical_Delta2:
			return decode_zigzag_delta2(i64, i64, data, dec, allocator)
		}
	}
	return nil, Mlt_Error_Unsupported_Logical_Encoding{self.meta.encoding.logical, "i64"}
}

// Logically decode `data` (physically decoded u64 words) into `[dynamic]u64`.
//
// `raw_stream_decode_ints` doesn't call this for `Int_Logical_None`: it decodes
// those words straight into the output.
//
// Returns memory from `allocator`; free with `delete`.
logical_value_decode_u64 :: proc(
	self: Logical_Value,
	data: []u64,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]u64,
	err: Mlt_Error,
) {
	if logical, ok := self.meta.encoding.logical.(Int_Logical); ok {
		switch rle in logical {
		case Int_Logical_None:
			// Caller should have used the direct-output path; this is a fallback.
			decoder_consume_items(u64, dec, int(self.meta.num_values)) or_return
			return slice.clone_to_dynamic(data, allocator), nil
		case Int_Logical_Rle:
			return rle_meta_decode(Rle_Meta(rle), data, dec, allocator)
		case Int_Logical_Delta:
			return decode_zigzag_delta(i64, u64, data, dec, allocator)
		case Int_Logical_Delta_Rle:
			expanded := rle_meta_decode(Rle_Meta(rle), data, dec, allocator) or_return
			defer delete(expanded)
			return decode_zigzag_delta(i64, u64, expanded[:], dec, allocator)
		case Int_Logical_Delta2:
			return decode_zigzag_delta2(i64, u64, data, dec, allocator)
		}
	}
	return nil, Mlt_Error_Unsupported_Logical_Encoding{self.meta.encoding.logical, "u64"}
}
