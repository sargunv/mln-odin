package mln_third_party_mlt_core

// ZigZag codecs over a signed `T` and the unsigned `U` of its width. Every sum
// and difference wraps, so any input round-trips.

// ZigZag-encode `data` into `target`.
//
// `target` is treated as a scratch buffer: cleared before writing. Returns its contents.
encode_zigzag :: proc(data: []$T, target: ^[dynamic]$U) -> []U {
	clear(target)
	for v in data {
		append(target, zig_zag_encode(v))
	}
	return target[:]
}

// Delta-then-ZigZag-encode `data` into `target` in a single pass.
//
// `target` is treated as a scratch buffer: cleared before writing.
// Fuses the delta and zigzag steps to avoid an intermediate allocation.
encode_zigzag_delta :: proc(data: []$T, target: ^[dynamic]$U) -> []U {
	clear(target)
	reserve(target, len(data))
	prev := T(0)
	for v in data {
		append(target, zig_zag_encode(v - prev))
		prev = v
	}
	return target[:]
}

// Encode signed integer vec2 values using componentwise delta + zigzag into `target`.
//
// Input: `[x0, y0, x1, y1, ...]`
// Output: `[zigzag(x0-0), zigzag(y0-0), zigzag(x1-x0), zigzag(y1-y0), ...]`
//
// `target` is treated as a scratch buffer: cleared before writing.
// A trailing unpaired value is ignored.
// This is the inverse of `decode_componentwise_delta_vec2s`.
encode_componentwise_delta_vec2s :: proc(data: []$T, target: ^[dynamic]$U) -> []U {
	clear(target)
	reserve(target, len(data))
	prev_x := T(0)
	prev_y := T(0)
	for i := 0; i + 1 < len(data); i += 2 {
		x, y := data[i], data[i + 1]
		append(target, zig_zag_encode(x - prev_x))
		append(target, zig_zag_encode(y - prev_y))
		prev_x, prev_y = x, y
	}
	return target[:]
}

// ZigZag-decode a slice, charging `dec` for the output allocation.
//
// Returns memory from `allocator`; free with `delete`.
decode_zigzag :: proc(
	$T: typeid,
	data: []$U,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]T,
	err: Mlt_Error,
) {
	decoder_consume_items(T, dec, len(data)) or_return
	out = make([dynamic]T, 0, len(data), allocator)
	for v in data {
		append(&out, zig_zag_decode(T, v))
	}
	return out, nil
}

// Decode a vector of ZigZag-encoded unsigned deltas, charging `dec` for the
// output allocation. The running sum is a `T`; `V` is its type or the unsigned
// one of the same width.
//
// Returns memory from `allocator`; free with `delete`.
decode_zigzag_delta :: proc(
	$T: typeid,
	$V: typeid,
	data: []$U,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]V,
	err: Mlt_Error,
) {
	decoder_consume_items(V, dec, len(data)) or_return
	out = make([dynamic]V, 0, len(data), allocator)
	state := T(0)
	for v in data {
		state += zig_zag_decode(T, v)
		append(&out, V(state))
	}
	return out, nil
}

// Invert the zigzag deltas of the deltas by summing twice.
//
// Returns memory from `allocator`; free with `delete`.
decode_zigzag_delta2 :: proc(
	$T: typeid,
	$V: typeid,
	data: []$U,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]V,
	err: Mlt_Error,
) {
	decoder_consume_items(V, dec, len(data)) or_return
	value, delta := T(0), T(0)
	out = make([dynamic]V, 0, len(data), allocator)
	for v in data {
		delta += zig_zag_decode(T, v)
		value += delta
		append(&out, V(value))
	}
	return out, nil
}

// Decode (ZigZag + delta) for Vec2s, charging `dec` for the output allocation.
//
// Returns memory from `allocator`; free with `delete`.
// TODO: The encoded process is (delta + ZigZag) for each component
decode_componentwise_delta_vec2s :: proc(
	$T: typeid,
	data: []$U,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	result: [dynamic]T,
	err: Mlt_Error,
) {
	// Zero pairs is a well-formed pair stream: a layer can have no vertices at all.
	if len(data) % 2 != 0 {
		return nil, Mlt_Error_Invalid_Pair_Stream_Size(len(data))
	}

	alloc_size := len(data)
	result = decoder_alloc(T, dec, alloc_size, allocator) or_return
	last1 := T(0)
	last2 := T(0)

	for i := 0; i < len(data); i += 2 {
		last1 += zig_zag_decode(T, data[i])
		last2 += zig_zag_decode(T, data[i + 1])
		append(&result, last1)
		append(&result, last2)
	}

	// Infallible: two values pushed per pair fill alloc_size exactly.
	if adjust_err := decoder_adjust_alloc(dec, result[:], alloc_size); adjust_err != nil {
		delete(result)
		return nil, adjust_err
	}
	return result, nil
}
