#+test
#+private file
package mln_third_party_mlt_core

import "core:fmt"
import "core:math/rand"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

PROPTEST_CASES :: 256

// Up to 99 random values, in temp memory.
draw_bools :: proc() -> []bool {
	out := make([]bool, rand.int_max(100), context.temp_allocator)
	for &v in out {
		v = rand.int_max(2) == 1
	}
	return out
}

// Free with `delete`.
packed :: proc(bools: []bool) -> []u8 {
	target := make([dynamic]u8)
	encode_bools_to_bytes(bools, &target)
	return target[:]
}

raw_bitmap :: proc(data: []u8, num_values: int) -> Raw_Stream {
	meta, err := stream_meta_make_none(Stream_Type_Present{}, .Bool, num_values)
	assert(err == nil)
	return Raw_Stream{meta = meta, data = data}
}

byte_rle :: proc(data: []u8, num_values: int) -> Raw_Stream {
	logical := Bool_Logical(Rle_Meta{runs = u32((num_values + 7) / 8), num_rle_values = u32(len(data))})
	meta, err := stream_meta_new2(Stream_Type_Present{}, logical, Physical_Encoding_None{}, num_values)
	assert(err == nil)
	return Raw_Stream{meta = meta, data = data}
}

// Free with `delete`.
compressed :: proc(bools: []bool) -> []u8 {
	encoded := make([dynamic]u8)
	bytes := packed(bools)
	defer delete(bytes, context.allocator)
	encode_byte_rle(bytes, &encoded)
	return encoded[:]
}

// The bits of `bits`, in temp memory.
bits_of :: proc(bits_: ^Bit_Slice) -> []bool {
	out := make([]bool, bits_.len, context.temp_allocator)
	for &v, i in out {
		v, _ = bit_slice_get(bits_, i)
	}
	return out
}

@(test)
port__decoder__stream__decode__tests__decode_bitvec_borrows_raw_bitmap_from_tile_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		bools := draw_bools()
		bytes := packed(bools)
		defer delete(bytes, context.allocator)
		d := decoder_default()
		defer decoder_destroy(&d)
		bits, err := raw_stream_decode_bitvec(raw_bitmap(bytes, len(bools)), &d)
		defer bit_slice_destroy(&bits)
		testing.expectf(t, err == nil, "%v", err)
		testing.expect(t, !bits.owned)
		testing.expect(t, slice.equal(bits_of(&bits), bools))
	})
}

@(test)
port__decoder__stream__decode__tests__decode_bitvec_expands_byte_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		bools := draw_bools()
		bytes := compressed(bools)
		defer delete(bytes, context.allocator)
		d := decoder_default()
		defer decoder_destroy(&d)
		bits, err := raw_stream_decode_bitvec(byte_rle(bytes, len(bools)), &d)
		defer bit_slice_destroy(&bits)
		testing.expectf(t, err == nil, "%v", err)
		testing.expect_value(t, bits.len, len(bools))
		testing.expect(t, slice.equal(bits_of(&bits), bools))
	})
}

@(test)
port__decoder__stream__decode__tests__decode_bools_agrees_with_decode_bitvec :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		bools := draw_bools()
		bytes := compressed(bools)
		defer delete(bytes, context.allocator)
		d := decoder_default()
		defer decoder_destroy(&d)
		decoded, err := raw_stream_decode_bools(byte_rle(bytes, len(bools)), &d)
		defer delete(decoded)
		testing.expectf(t, err == nil, "%v", err)
		testing.expect(t, slice.equal(decoded[:], bools))
	})
}

expect_invalid_size :: proc(t: ^testing.T, err: Mlt_Error, actual, expected: int, loc := #caller_location) {
	e, ok := err.(Mlt_Error_Invalid_Decoding_Stream_Size)
	testing.expectf(t, ok && e.actual == actual && e.expected == expected, "%v", err, loc = loc)
}

@(test)
port__decoder__stream__decode__tests__decode_bitvec_rejects_short_raw_bitmap :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	bits, err := raw_stream_decode_bitvec(raw_bitmap({0xFF}, 9), &d)
	defer bit_slice_destroy(&bits)
	expect_invalid_size(t, err, 1, 2)
}

@(test)
port__decoder__stream__decode__tests__decode_bitvec_rejects_truncated_byte_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	// One literal byte, where nine bits need two.
	d := decoder_default()
	defer decoder_destroy(&d)
	bits, err := raw_stream_decode_bitvec(byte_rle({0xFF, 0b0101_0101}, 9), &d)
	defer bit_slice_destroy(&bits)
	expect_invalid_size(t, err, 1, 2)
}

@(test)
port__decoder__stream__decode__tests__decode_bools_rejects_truncated_byte_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	bools, err := raw_stream_decode_bools(byte_rle({0xFF, 0b0101_0101}, 9), &d)
	defer delete(bools)
	expect_invalid_size(t, err, 1, 2)
}

@(test)
port__decoder__stream__decode__tests__decode_bitvec_rejects_varint_physical_encoding :: proc(t: ^testing.T) {
	testkit.begin(t)
	meta, meta_err := stream_meta_new2(
		Stream_Type_Present{},
		Bool_Logical(Bool_Logical_None{}),
		Physical_Encoding_Var_Int{},
		8,
	)
	testing.expectf(t, meta_err == nil, "%v", meta_err)
	d := decoder_default()
	defer decoder_destroy(&d)
	bits, err := raw_stream_decode_bitvec(Raw_Stream{meta = meta, data = {0x01}}, &d)
	defer bit_slice_destroy(&bits)
	e, ok := err.(Mlt_Error_Not_Implemented)
	testing.expectf(t, ok && e == "unsupported bool stream encoding", "%v", err)
}

DATA :: Dictionary_Type.None

float_bytes := [8]u8{}

float_stream :: proc(logical: Logical_Encoding, physical: Physical_Encoding) -> Raw_Stream {
	meta := Stream_Meta {
		stream_type = DATA,
		encoding = Int_Encoding{logical = logical, physical = physical},
		num_values = 2,
	}
	return Raw_Stream{meta = meta, data = float_bytes[:]}
}

decode_floats_rejects_non_raw_physical :: proc(t: ^testing.T, physical: Physical_Encoding) {
	stream := float_stream(Float_Logical(Float_Logical_None{}), physical)
	d := decoder_default()
	defer decoder_destroy(&d)
	floats, err := raw_stream_decode_floats(f32, stream, &d)
	defer delete(floats)
	_, ok := err.(Mlt_Error_Unsupported_Physical_Encoding)
	testing.expectf(t, ok, "%v", err)
}

@(test)
port__decoder__stream__decode__tests__decode_floats_rejects_non_raw_physical__case_1_varint :: proc(t: ^testing.T) {
	testkit.begin(t)
	decode_floats_rejects_non_raw_physical(t, Physical_Encoding_Var_Int{})
}

@(test)
port__decoder__stream__decode__tests__decode_floats_rejects_non_raw_physical__case_2_fastpfor :: proc(t: ^testing.T) {
	testkit.begin(t)
	decode_floats_rejects_non_raw_physical(t, Fast_PFor_Kind.Block256_Be)
}

@(test)
port__decoder__stream__decode__tests__decode_floats_reads_raw_little_endian :: proc(t: ^testing.T) {
	testkit.begin(t)
	value := f32(1.5)
	bytes := transmute([4]u8)u32le(transmute(u32)value)
	meta := Stream_Meta {
		stream_type = DATA,
		encoding    = int_encoding_none(.Float),
		num_values  = 1,
	}
	stream := Raw_Stream {
		meta = meta,
		data = bytes[:],
	}
	d := decoder_default()
	defer decoder_destroy(&d)
	floats, err := raw_stream_decode_floats(f32, stream, &d)
	defer delete(floats)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, slice.equal(floats[:], []f32{1.5}))
}

// Goldens

// Printable ASCII but `\` as is, every other byte as `\xNN`.
escape :: proc(b: ^strings.Builder, text: string) {
	for c in transmute([]u8)text {
		if c >= 0x20 && c < 0x7f && c != '\\' {
			strings.write_byte(b, c)
		} else {
			fmt.sbprintf(b, "\\x%02x", c)
		}
	}
}

write_error :: proc(b: ^strings.Builder, err: Mlt_Error) {
	text := strings.builder_make()
	mlt_error_format(&text, err)
	strings.write_byte(b, '!')
	escape(b, strings.to_string(text))
}

write_hex :: proc(b: ^strings.Builder, bytes_: []u8) {
	for c in bytes_ {
		fmt.sbprintf(b, "%02x", c)
	}
}

write_join :: proc(b: ^strings.Builder, values: []$T) {
	for v, i in values {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		fmt.sbprint(b, v)
	}
}

// The values `result` holds, or its error.
write_values :: proc(b: ^strings.Builder, values: [dynamic]$T, err: Mlt_Error) {
	if err != nil {
		write_error(b, err)
	} else {
		write_join(b, values[:])
	}
}

unhex :: proc(text: string) -> []u8 {
	out := make([]u8, len(text) / 2)
	for i in 0 ..< len(out) {
		v, _ := strconv.parse_u64_of_base(text[2 * i:2 * i + 2], 16)
		out[i] = u8(v)
	}
	return out
}

// Space-separated integers, each cut to the width of `T`.
numbers :: proc($T: typeid, text: string) -> []T {
	fields := strings.fields(text)
	out := make([]T, len(fields))
	for f, i in fields {
		if f[0] == '-' {
			v, _ := strconv.parse_i64(f)
			out[i] = T(v)
		} else {
			v, _ := strconv.parse_u64(f)
			out[i] = T(v)
		}
	}
	return out
}

number :: proc($T: typeid, text: string) -> T {
	return numbers(T, text)[0]
}

// The result of the call `op args` describes, in the golden's notation.
run :: proc(op: string, args: string) -> string {
	b := strings.builder_make()
	d := decoder_default()
	fields := strings.fields(args)
	switch op {
	case "varint32", "varint64":
		input := unhex(args)
		if op == "varint32" {
			rest, v, err := parse_varint(u32, input)
			if err != nil do write_error(&b, err)
			else do fmt.sbprintf(&b, "%d %d", len(rest), v)
		} else {
			rest, v, err := parse_varint(u64, input)
			if err != nil do write_error(&b, err)
			else do fmt.sbprintf(&b, "%d %d", len(rest), v)
		}
	case "varintvec32", "varintvec64":
		count := number(u32, fields[0])
		input := unhex(fields[1] if len(fields) > 1 else "")
		if op == "varintvec32" {
			rest, v, err := parse_varint_list(u32, input, count, &d)
			if err != nil do write_error(&b, err)
			else {
				fmt.sbprintf(&b, "%d ", len(rest))
				write_join(&b, v[:])
			}
		} else {
			rest, v, err := parse_varint_list(u64, input, count, &d)
			if err != nil do write_error(&b, err)
			else {
				fmt.sbprintf(&b, "%d ", len(rest))
				write_join(&b, v[:])
			}
		}
	case "varintall32":
		v, err := parse_varint_list_all(u32, unhex(args), &d)
		write_values(&b, v, err)
	case "varintall64":
		v, err := parse_varint_list_all(u64, unhex(args), &d)
		write_values(&b, v, err)
	case "zigzag32":
		v, err := decode_zigzag(i32, numbers(u32, args), &d)
		write_values(&b, v, err)
	case "zigzag64":
		v, err := decode_zigzag(i64, numbers(u64, args), &d)
		write_values(&b, v, err)
	case "zzdelta32":
		v, err := decode_zigzag_delta(i32, i32, numbers(u32, args), &d)
		write_values(&b, v, err)
	case "zzdelta32u":
		v, err := decode_zigzag_delta(i32, u32, numbers(u32, args), &d)
		write_values(&b, v, err)
	case "zzdelta64":
		v, err := decode_zigzag_delta(i64, i64, numbers(u64, args), &d)
		write_values(&b, v, err)
	case "zzdelta2_32":
		v, err := decode_zigzag_delta2(i32, i32, numbers(u32, args), &d)
		write_values(&b, v, err)
	case "zzdelta2_64":
		v, err := decode_zigzag_delta2(i64, i64, numbers(u64, args), &d)
		write_values(&b, v, err)
	case "cwdelta32":
		v, err := decode_componentwise_delta_vec2s(i32, numbers(u32, args), &d)
		write_values(&b, v, err)
	case "enczigzag32", "enczzdelta32", "enccwdelta32":
		target := make([dynamic]u32)
		data := numbers(i32, args)
		switch op {
		case "enczigzag32":
			write_join(&b, encode_zigzag(data, &target))
		case "enczzdelta32":
			write_join(&b, encode_zigzag_delta(data, &target))
		case:
			write_join(&b, encode_componentwise_delta_vec2s(data, &target))
		}
	case "enczigzag64", "enczzdelta64":
		target := make([dynamic]u64)
		data := numbers(i64, args)
		if op == "enczigzag64" {
			write_join(&b, encode_zigzag(data, &target))
		} else {
			write_join(&b, encode_zigzag_delta(data, &target))
		}
	case "encrle":
		runs, values := encode_rle(numbers(u32, args))
		write_join(&b, runs)
		strings.write_string(&b, " | ")
		write_join(&b, values)
	case "rle32", "rle64":
		meta := Rle_Meta {
			runs           = number(u32, fields[0]),
			num_rle_values = number(u32, fields[1]),
		}
		rest := strings.join(fields[2:], " ")
		if op == "rle32" {
			v, err := rle_meta_decode(meta, numbers(u32, rest), &d)
			write_values(&b, v, err)
		} else {
			v, err := rle_meta_decode(meta, numbers(u64, rest), &d)
			write_values(&b, v, err)
		}
	case "encbyterle":
		target := make([dynamic]u8)
		write_hex(&b, encode_byte_rle(unhex(args), &target))
	case "byterle":
		want := number(int, fields[0])
		v, err := decode_byte_rle(unhex(fields[1] if len(fields) > 1 else ""), want, &d)
		if err != nil do write_error(&b, err)
		else do write_hex(&b, v[:])
	case "words32", "words64":
		n := number(u32, fields[0])
		input := unhex(fields[1] if len(fields) > 1 else "")
		if op == "words32" {
			v, err := decode_bytes_to_words(u32, input, n, &d)
			write_values(&b, v, err)
		} else {
			v, err := decode_bytes_to_words(u64, input, n, &d)
			write_values(&b, v, err)
		}
	case "bools":
		bools := make([]bool, len(args))
		for c, i in transmute([]u8)args {
			bools[i] = c == '1'
		}
		target := make([dynamic]u8)
		write_hex(&b, encode_bools_to_bytes(bools, &target))
	case "morton":
		// `bits shift deltas... | x y`
		parts := strings.split(args, " | ")
		head := strings.fields(parts[0])
		m, err := morton_make(number(u32, head[0]), number(u32, head[1]))
		if err != nil {
			write_error(&b, err)
			break
		}
		deltas := numbers(u32, strings.join(head[2:], " "))
		decoded, decode_err := morton_decode_delta(m, deltas, &d)
		write_values(&b, decoded, decode_err)
		strings.write_string(&b, " | ")
		xy := numbers(i32, parts[1])
		code, code_err := morton_encode_morton(m, xy[0], xy[1])
		if code_err != nil do write_error(&b, code_err)
		else do fmt.sbprint(&b, code)
	case "mortonfrom":
		m, err := morton_from_vertices(numbers(i32, args))
		if err != nil do write_error(&b, err)
		else do morton_debug_format(&b, m)
	case "interleave":
		xy := numbers(u32, args)
		fmt.sbprint(&b, interleave_bits([2]u32{xy[0], xy[1]}))
	case "sortkey":
		c := numbers(i32, args)
		p := numbers(u32, args)
		fmt.sbprint(&b, morton_sort_key([2]i32{c[0], c[1]}, Curve_Params{shift = p[2], bits = p[3]}))
	case "encvar64":
		write_hex(&b, var_int_encode_var_bytes(number(u64, args))[:])
	case "encvari64":
		write_hex(&b, var_int_encode_var_bytes(number(i64, args))[:])
	case "encvar32":
		write_hex(&b, var_int_encode_var_bytes(number(u32, args))[:])
	case "encvari32":
		write_hex(&b, var_int_encode_var_bytes(number(i32, args))[:])
	case "decvar":
		input := unhex(args)
		show :: proc(b: ^strings.Builder, v: $T, n: int, ok: bool) {
			if ok do fmt.sbprintf(b, "%d %d", v, n)
			else do strings.write_string(b, "none")
		}
		{
			v, n, ok := var_int_decode_var(u64, input)
			show(&b, v, n, ok)
		}
		strings.write_string(&b, " | ")
		{
			v, n, ok := var_int_decode_var(i64, input)
			show(&b, v, n, ok)
		}
		strings.write_string(&b, " | ")
		{
			v, n, ok := var_int_decode_var(u32, input)
			show(&b, v, n, ok)
		}
		strings.write_string(&b, " | ")
		{
			v, n, ok := var_int_decode_var(i32, input)
			show(&b, v, n, ok)
		}
	case:
		fmt.sbprintf(&b, "unknown op %s", op)
	}
	return strings.to_string(b)
}

@(test)
port__codecs__codecs_match_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/codecs.txt")
	data, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %v", path, read_err) {
		return
	}
	defer delete(data)

	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {
		return
	}
	defer virtual.arena_destroy(&arena)

	text := string(data)
	lines := 0
	for line in strings.split_lines_iterator(&text) {
		if line == "" || line[0] == '#' {
			continue
		}
		lines += 1
		call, _, expected := strings.partition(line, " => ")
		op, _, args := strings.partition(call, " ")
		got: string
		{
			context.allocator = virtual.arena_allocator(&arena)
			got = run(op, args)
			if got != expected {
				testing.expectf(t, false, "%s\n  got      %s\n  expected %s", call, got, expected)
			}
			virtual.arena_free_all(&arena)
		}
	}
	testing.expect_value(t, lines, 3227)
}

// The lines of a stream group and their FNV-1a 64 hash.
Stream_Sink :: struct {
	count: int,
	fnv:   u64,
}

sink_line :: proc(s: ^Stream_Sink, line: string) {
	for c in transmute([]u8)line {
		s.fnv ~= u64(c)
		s.fnv *= 0x0000_0100_0000_01b3
	}
	s.fnv ~= u64('\n')
	s.fnv *= 0x0000_0100_0000_01b3
	s.count += 1
}

// The name of the dump hint a location's letter stands for.
hint_name :: proc(code: u8) -> string {
	switch code {
	case 'P':
		return "Presence"
	case 'B':
		return "Bool"
	case 'i':
		return "I32"
	case 'u':
		return "U32"
	case 'g':
		return "GeometryType"
	case 'l':
		return "I64"
	case 'L':
		return "U64"
	case 'f':
		return "F32"
	case 'd':
		return "F64"
	}
	return "Bytes"
}

// The payload's values the way the dump's `hint` decodes them.
write_stream_values :: proc(b: ^strings.Builder, stream: Raw_Stream, hint: u8, d: ^Decoder) {
	decoder_reset_budget(d)
	write_ints :: proc(b: ^strings.Builder, values: [dynamic]$T, err: Mlt_Error) {
		if err != nil {
			write_error(b, err)
			return
		}
		fmt.sbprintf(b, "ints %d ", len(values))
		write_join(b, values[:])
	}
	write_floats :: proc(b: ^strings.Builder, values: [dynamic]$T, err: Mlt_Error) {
		if err != nil {
			write_error(b, err)
			return
		}
		fmt.sbprintf(b, "floats %d ", len(values))
		for v, i in values {
			if i > 0 {
				strings.write_byte(b, ' ')
			}
			fmt.sbprintf(b, "%016x", transmute(u64)f64(v))
		}
	}
	write_bools :: proc(b: ^strings.Builder, n: int, bit: proc(i: int, data: ^$D) -> bool, data: ^D) {
		fmt.sbprintf(b, "bools %d ", n)
		for i in 0 ..< n {
			strings.write_byte(b, '1' if bit(i, data) else '0')
		}
	}
	switch hint {
	case 'P':
		bits, err := raw_stream_decode_bitvec(stream, d)
		if err != nil {
			write_error(b, err)
			return
		}
		write_bools(b, bits.len, proc(i: int, bits_: ^Bit_Slice) -> bool {
				bit, _ := bit_slice_get(bits_, i)
				return bit
			}, &bits)
	case 'B':
		bools, err := raw_stream_decode_bools(stream, d)
		if err != nil {
			write_error(b, err)
			return
		}
		write_bools(b, len(bools), proc(i: int, bools: ^[dynamic]bool) -> bool {
				return bools[i]
			}, &bools)
	case 'i':
		values, err := raw_stream_decode_ints(i32, stream, d)
		write_ints(b, values, err)
	case 'u', 'g':
		values, err := raw_stream_decode_ints(u32, stream, d)
		write_ints(b, values, err)
	case 'l':
		values, err := raw_stream_decode_ints(i64, stream, d)
		write_ints(b, values, err)
	case 'L':
		values, err := raw_stream_decode_ints(u64, stream, d)
		write_ints(b, values, err)
	case 'f':
		values, err := raw_stream_decode_floats(f32, stream, d)
		write_floats(b, values, err)
	case 'd':
		values, err := raw_stream_decode_floats(f64, stream, d)
		write_floats(b, values, err)
	case:
		strings.write_string(b, "bytes")
	}
}

// Re-parse each stream of `data` at the golden's `locations` and decode it as
// the dump does, summing the streams whose FastPFOR-ness is `fastpfor`.
stream_summary :: proc(data: []u8, locations: string, fastpfor_: bool) -> string {
	sink: Stream_Sink = {
		fnv = 0xcbf2_9ce4_8422_2325,
	}
	d := decoder_default()
	b := strings.builder_make()
	for location in strings.fields(locations) {
		start_text, _, code := strings.partition(location, "/")
		start, _ := strconv.parse_int(start_text)
		kind: Value_Kind
		switch code[0] {
		case 'I':
			kind = .Int
		case 'B':
			kind = .Bool
		case 'F':
			kind = .Float
		case:
			kind = .Vertex
		}
		input := data[start:]
		p := parser_default()
		rest, meta, byte_length, err := parse_stream_meta(input, kind, kind == .Bool, &p)
		_, is_fastpfor := meta.encoding.physical.(Fast_PFor_Kind)
		if err == nil && is_fastpfor != fastpfor_ {
			continue
		}
		strings.builder_reset(&b)
		if err != nil {
			write_error(&b, err)
			sink_line(&sink, strings.to_string(b))
			continue
		}
		data_offset := start + len(input) - len(rest)
		payload: []u8
		_, payload, err = take(rest, byte_length)
		if err != nil {
			write_error(&b, err)
			sink_line(&sink, strings.to_string(b))
			continue
		}
		fmt.sbprintf(
			&b,
			"stream %d %d %d %s %s ",
			start,
			data_offset,
			len(payload),
			hint_name(code[1]),
			value_kind_debug_names[logical_encoding_kind(meta.encoding.logical)],
		)
		stream_type_debug_format(&b, meta.stream_type)
		strings.write_byte(&b, ' ')
		logical_encoding_debug_format(&b, meta.encoding.logical)
		strings.write_byte(&b, ' ')
		physical_encoding_debug_format(&b, meta.encoding.physical)
		fmt.sbprintf(&b, " %d", meta.num_values)
		sink_line(&sink, strings.to_string(b))
		strings.builder_reset(&b)
		write_stream_values(&b, Raw_Stream{meta = meta, data = payload}, code[1], &d)
		sink_line(&sink, strings.to_string(b))
	}
	return fmt.tprintf("%d\t%016x", sink.count / 2, sink.fnv)
}

// A corpus file: a path under testdata/ is one of this package's encoded
// tiles, any other a repository file read in place. In temp memory.
read_corpus :: proc(t: ^testing.T, path: string) -> (data: []u8, ok: bool) {
	if strings.has_prefix(path, "testdata/") {
		full := testkit.package_file(path)
		bytes, err := os.read_entire_file(full, context.temp_allocator)
		if err != nil {
			testing.expectf(t, false, "could not read %s: %v", full, err)
			return nil, false
		}
		return bytes, true
	}
	bytes, read_ok := testkit.read_crate_file(t, "", path)
	if !read_ok {
		return nil, false
	}
	defer delete(bytes)
	return slice.clone(bytes, context.temp_allocator), true
}

// `data` with mutations.tsv's `op a b` applied, in temp memory.
mutate :: proc(data: []u8, op: string, a: int, b: u8) -> []u8 {
	out := make([dynamic]u8, 0, len(data) + 1, context.temp_allocator)
	append(&out, ..data)
	switch op {
	case "cut":
		if a < len(out) do resize(&out, a)
	case "set":
		if a < len(out) do out[a] = b
	case "del":
		if a < len(out) do ordered_remove(&out, a)
	case "ins":
		inject_at(&out, min(a, len(out)), b)
	}
	return out[:]
}

// Compares each row of the golden `name` (`prefix_columns` columns naming the
// tile, then the plain and the FastPFOR streams' counts and hashes and the
// stream locations) with this package's dump of its plain or FastPFOR streams.
compare_streams :: proc(t: ^testing.T, name: string, prefix_columns: int, fastpfor_: bool) -> (rows: int) {
	path := testkit.package_file(name)
	text_bytes, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %v", path, read_err) {
		return
	}
	defer delete(text_bytes)

	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {
		return
	}
	defer virtual.arena_destroy(&arena)

	text := string(text_bytes)
	for line in strings.split_lines_iterator(&text) {
		if line == "" || line[0] == '#' {
			continue
		}
		rows += 1
		context.allocator = virtual.arena_allocator(&arena)
		context.temp_allocator = virtual.arena_allocator(&arena)
		defer virtual.arena_free_all(&arena)
		fields := strings.split(line, "\t")
		if !testing.expectf(t, len(fields) == prefix_columns + 5, "%s: %d columns", line, len(fields)) {
			return
		}
		data, ok := read_corpus(t, fields[0])
		if !ok {
			continue
		}
		if prefix_columns > 1 {
			a, _ := strconv.parse_int(fields[2])
			v, _ := strconv.parse_int(fields[3])
			data = mutate(data, fields[1], a, u8(v))
		}
		first := prefix_columns + (2 if fastpfor_ else 0)
		expected := fmt.tprintf("%s\t%s", fields[first], fields[first + 1])
		got := stream_summary(data, fields[prefix_columns + 4], fastpfor_)
		testing.expectf(
			t,
			got == expected,
			"%s: got %s, expected %s",
			strings.join(fields[:prefix_columns], " "),
			got,
			expected,
		)
	}
	return
}

@(test)
port__decoder__stream__decode__streams_decode_as_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, compare_streams(t, "testdata/streams.tsv", 1, false), 58)
}

@(test)
port__decoder__stream__decode__mutated_streams_decode_as_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, compare_streams(t, "testdata/streams_mutations.tsv", 4, false), 464)
}

@(test)
port__decoder__stream__decode__fastpfor_streams_decode_as_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, compare_streams(t, "testdata/streams.tsv", 1, true), 58)
	testing.expect_value(t, compare_streams(t, "testdata/streams_mutations.tsv", 4, true), 464)
}
