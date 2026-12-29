#+test
#+private file
package mln_third_party_fastpfor

// Tests of the block codec; the golden test reads the oracle's encodings and
// decodes in testdata/codec.tsv (testdata/README.md).

import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// The words, in `allocator`.
block_compress :: proc(data: []u32, allocator := context.allocator) -> (out: []u32, err: Fast_PFor_Error) {
	blocks, remainder := slice_to_blocks(data)
	if len(remainder) != 0 {
		return nil, Fast_PFor_Error_Input_Must_Be_Multiple_Of_Block_Size {
			input_len = len(data),
			block_size = FAST_PFOR_BLOCK_N,
		}
	}
	list := make([dynamic]u32, allocator)
	codec := fast_pfor_block_default()
	defer fast_pfor_block_destroy(&codec)
	err = fast_pfor_block_encode_blocks(&codec, blocks, &list)
	return list[:], err
}

// The values, in `allocator`.
block_decompress :: proc(
	compressed: []u32,
	expected_len: Maybe(u32),
	allocator := context.allocator,
) -> (
	out: [dynamic]u32,
	err: Fast_PFor_Error,
) {
	out = make([dynamic]u32, allocator)
	codec := fast_pfor_block_default()
	defer fast_pfor_block_destroy(&codec)
	_, err = fast_pfor_block_decode_blocks(&codec, compressed, expected_len, &out)
	return
}

block_roundtrip :: proc(t: ^testing.T, data: []u32, loc := #caller_location) {
	compressed, err := block_compress(data)
	defer delete(compressed, context.allocator)
	testing.expect_value(t, err, nil, loc = loc)
	decompressed, decode_err := block_decompress(compressed, u32(len(data)))
	defer delete(decompressed)
	testing.expect_value(t, decode_err, nil, loc = loc)
	testing.expect(t, slice.equal(decompressed[:], data), loc = loc)
}

@(test)
port__rust__integer_compression__fastpfor32__tests__fastpfor_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: [256]u32
	data[126] = max(u32)
	block_roundtrip(t, data[:])
}

@(test)
port__rust__integer_compression__fastpfor32__tests__test_empty_blocks_ok :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Empty input encodes to length header [0] and decodes cleanly.
	enc, err := block_compress({})
	defer delete(enc, context.allocator)
	testing.expect_value(t, err, nil)
	testing.expect(t, slice.equal(enc, []u32{0}))
	dec, decode_err := block_decompress(enc, 0)
	defer delete(dec)
	testing.expect_value(t, decode_err, nil)
	testing.expect_value(t, len(dec), 0)
}

@(test)
port__rust__integer_compression__fastpfor32__tests__cursor_api_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: [256]u32
	slice.fill(data[:], 42)
	block_roundtrip(t, data[:])
}

@(test)
port__rust__integer_compression__fastpfor32__tests__uncompress_zero_input_length_err :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Truly empty input (no header word at all) is invalid.
	out, err := block_decompress({}, nil)
	defer delete(out)
	testing.expect(t, err != nil)
}

@(test)
port__rust__integer_compression__fastpfor32__tests__decode_where_meta_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `decode_headless_blocks` only: no `AnyLenCodec` entry point passes this layout.
	data: [256]u32
	for &v, i in data {
		v = 1 << 30 if i % 2 == 0 else 3
	}
	compressed, err := block_compress(data[:])
	defer delete(compressed, context.allocator)
	testing.expect_value(t, err, nil)

	padded := make([dynamic]u32)
	defer delete(padded)
	append(&padded, 0)
	append(&padded, ..compressed[:])
	padded[2] = max(u32)
	out_length := padded[1]
	codec := fast_pfor_block_default()
	defer fast_pfor_block_destroy(&codec)
	input_offset: u32 = 1
	output := make([dynamic]u32, 320)
	defer delete(output)
	output_offset: u32 = 0
	testing.expect(
		t,
		fast_pfor_block_decode_headless_blocks(
			&codec,
			padded[:],
			out_length,
			&input_offset,
			&output,
			&output_offset,
		) !=
		nil,
	)
}

@(test)
port__rust__integer_compression__fastpfor32__decode_rejects_exceptions_from_prior_calls_256 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: [256]u32
	data[45] = 1 << 20
	codec := fast_pfor_block_default()
	defer fast_pfor_block_destroy(&codec)
	blocks, _ := slice_to_blocks(data[:])
	words := make([dynamic]u32)
	defer delete(words)
	testing.expect_value(t, fast_pfor_block_encode_blocks(&codec, blocks, &words), nil)
	bytesize := words[2]
	bitmap_at := 3 + int(bytesize / 4 + (1 if bytesize % 4 != 0 else 0))
	words[bitmap_at] = 0

	fresh_codec := fast_pfor_block_default()
	defer fast_pfor_block_destroy(&fresh_codec)
	fresh_out := make([dynamic]u32)
	defer delete(fresh_out)
	_, fresh := fast_pfor_block_decode_blocks(&fresh_codec, words[:], nil, &fresh_out)
	reused_out := make([dynamic]u32)
	defer delete(reused_out)
	_, reused := fast_pfor_block_decode_blocks(&codec, words[:], nil, &reused_out)
	testing.expect(t, fresh != nil)
	testing.expect_value(t, reused, fresh)
}

@(test)
port__rust__integer_compression__fastpfor32__tests__decode_index1_branch_valid :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: [256]u32
	slice.fill(data[:], 1)
	data[0] = 3
	block_roundtrip(t, data[:])
}

// `decode_blocks` with `expected_len: None` and header=0 returns `Ok` with empty output.
@(test)
port__rust__integer_compression__fastpfor32__tests__decode_blocks_header_only_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Input with just the length header [0]: no blocks to decode.
	input := []u32{0}
	out, err := block_decompress(input, nil)
	defer delete(out)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(out), 0)
}

@(test)
port__rust__integer_compression__fastpfor32__tests__decode_blocks_expected_len_exceeds_max_len_errors :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	input := []u32{4_286_056_704, 27_590_491}
	max_ := max_decompressed_len(len(input))
	result, err := block_decompress(input, 4_286_056_704)
	defer delete(result)
	e, ok := err.(Fast_PFor_Error_Expected_Count_Exceeds_Max)
	testing.expectf(
		t,
		ok && e.expected == 4_286_056_704 && e.max == max_,
		"expected ExpectedCountExceedsMax, got %v",
		err,
	)
}

@(test)
port__rust__integer_compression__fastpfor32__encode_is_independent_of_prior_calls_256 :: proc(t: ^testing.T) {
	testkit.begin(t)
	noisy: [1024]u32
	for &v, i in noisy {
		v = 0xFFFF_FFF0 | u32(i) if i % 3 == 0 else 1
	}
	data: [256]u32
	slice.fill(data[:], 1)
	data[5] = max(u32)
	fresh, fresh_err := block_compress(data[:])
	defer delete(fresh, context.allocator)
	testing.expect_value(t, fresh_err, nil)

	codec := fast_pfor_block_default()
	defer fast_pfor_block_destroy(&codec)
	noisy_blocks, _ := slice_to_blocks(noisy[:])
	scratch := make([dynamic]u32)
	defer delete(scratch)
	testing.expect_value(t, fast_pfor_block_encode_blocks(&codec, noisy_blocks, &scratch), nil)
	noisy_enc, noisy_err := block_compress(noisy[:])
	defer delete(noisy_enc, context.allocator)
	testing.expect_value(t, noisy_err, nil)
	noisy_out := make([dynamic]u32)
	defer delete(noisy_out)
	_, noisy_decode_err := fast_pfor_block_decode_blocks(&codec, noisy_enc, nil, &noisy_out)
	testing.expect_value(t, noisy_decode_err, nil)
	blocks, _ := slice_to_blocks(data[:])
	reused := make([dynamic]u32)
	defer delete(reused)
	testing.expect_value(t, fast_pfor_block_encode_blocks(&codec, blocks, &reused), nil)
	testing.expect(t, slice.equal(reused[:], fresh[:]))
}

// A header claiming the most blocks a `u32` holds, with no expected length,
// fails before the decoder reserves room for them.
@(test)
port__rust__integer_compression__fastpfor32__huge_header_reserves_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)

	input := []u32{0xFFFF_FF00, 1, 2, 3}
	out := make([dynamic]u32, tracked)
	codec := fast_pfor_block_default(tracked)
	_, err := fast_pfor_block_decode_blocks(&codec, input, nil, &out)
	fast_pfor_block_destroy(&codec)
	delete(out)
	_, not_enough := err.(Fast_PFor_Error_Not_Enough_Data)
	testing.expectf(t, not_enough, "got %v", err)
	testing.expectf(t, track.peak_memory_allocated < 1 << 20, "peak %d bytes", track.peak_memory_allocated)
}

// The golden corpus (testdata/codec.tsv, testdata/README.md).

FNV_OFFSET :: u64(0xcbf2_9ce4_8422_2325)
FNV_PRIME :: u64(0x0000_0100_0000_01b3)

// FNV-1a 64 over the values' little-endian bytes.
fnv :: proc(values: []u32) -> u64 {
	h := FNV_OFFSET
	for v in values {
		for k in uint(0) ..< 4 {
			h ~= u64((v >> (8 * k)) & 0xff)
			h *= FNV_PRIME
		}
	}
	return h
}

// The corpus generators' xorshift64 (13, 7, 17).
Rng :: struct {
	state: u64,
}

rng_make :: proc(seed: u64) -> Rng {
	// A zero state would stay zero.
	return {seed ~ 0x9E37_79B9_7F4A_7C15}
}

// Steps the state and returns its high 32 bits.
rng_next32 :: proc(r: ^Rng) -> u32 {
	x := r.state
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	r.state = x
	return u32(x >> 32)
}

// The low `bits` bits set.
mask :: proc(bits_: u32) -> u32 {
	return max(u32) if bits_ >= 32 else (u32(1) << bits_) - 1
}

// The highest of `bits` bits set: a value of exactly `bits` significant bits.
top :: proc(bits_: u32) -> u32 {
	return 0 if bits_ == 0 else u32(1) << (bits_ - 1)
}

// The input a `kind:seed:a:b:c` generator spec makes, in `allocator`.
generate :: proc(spec: string, n: int, mlt: [][]u32, allocator := context.allocator) -> (values: []u32, ok: bool) {
	parts := strings.split(spec, ":", context.temp_allocator)
	if len(parts) != 5 {
		return nil, false
	}
	kind := parts[0]
	seed := strconv.parse_u64_of_base(parts[1], 10) or_return
	a64 := strconv.parse_u64_of_base(parts[2], 10) or_return
	b64 := strconv.parse_u64_of_base(parts[3], 10) or_return
	c64 := strconv.parse_u64_of_base(parts[4], 10) or_return
	a, b, c := u32(a64), u32(b64), u32(c64)
	rng := rng_make(seed)
	values = make([]u32, n, allocator)
	for i in 0 ..< n {
		x: u32
		switch kind {
		case "seq":
			x = a + u32(i) * b
		case "const":
			x = a
		case "bits":
			x = rng_next32(&rng) & mask(a)
		case "top":
			x = (rng_next32(&rng) & mask(a)) | top(a)
		case "mix":
			if rng_next32(&rng) % c == 0 {
				x = (rng_next32(&rng) & mask(b)) | top(b)
			} else {
				x = rng_next32(&rng) & mask(a)
			}
		case "alt":
			x = a if i % 2 == 0 else b
		case "spike":
			x = b if i == n / 2 else a
		case "mlt":
			if int(a) >= len(mlt) || n != len(mlt[a]) {
				return nil, false
			}
			x = mlt[a][i]
		case:
			return nil, false
		}
		values[i] = x
	}
	return values, true
}

// The hex words of a codec.tsv field (`-` or empty for none), in `allocator`.
parse_words :: proc(field: string, allocator := context.allocator) -> (words: []u32, ok: bool) {
	list := make([dynamic]u32, allocator)
	if field == "-" {
		return list[:], true
	}
	for word in strings.split(field, " ", context.temp_allocator) {
		if word == "" {
			continue
		}
		value := strconv.parse_u64_of_base(word, 16) or_return
		if value > u64(max(u32)) {
			return list[:], false
		}
		append(&list, u32(value))
	}
	return list[:], true
}

// An expected length field: `none` or a `u32`.
parse_expected :: proc(field: string) -> (expected: Maybe(u32), ok: bool) {
	if field == "none" {
		return nil, true
	}
	value := strconv.parse_u64_of_base(field, 10) or_return
	if value > u64(max(u32)) {
		return nil, false
	}
	return u32(value), true
}

// Decodes `words` with a fresh codec, as mlt-core does; the result as a
// codec.tsv result field in temp memory, and the values in `allocator`.
decode_result :: proc(
	words: []u32,
	expected: Maybe(u32),
	allocator := context.allocator,
) -> (
	result: string,
	values: [dynamic]u32,
) {
	values = make([dynamic]u32, allocator)
	codec := fast_pfor_codec_default()
	defer fast_pfor_codec_destroy(&codec)
	err := fast_pfor_codec_decode(&codec, words, &values, expected)
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "err ")
		fast_pfor_error_format(&b, err)
		return strings.to_string(b), values
	}
	return fmt.tprintf("ok %d %016x", len(values), fnv(values[:])), values
}

// Encodes `values` with `codec`; the words in `allocator`.
encode_with :: proc(
	codec: ^Fast_PFor_Codec,
	values: []u32,
	allocator := context.allocator,
) -> (
	words: [dynamic]u32,
	err: Fast_PFor_Error,
) {
	words = make([dynamic]u32, allocator)
	err = fast_pfor_codec_encode(codec, values, &words)
	return
}

Golden_State :: struct {
	t:        ^testing.T,
	path:     string,
	line_no:  int,
	failures: int,
	// Persistent memory: the cases' words and the MLT rows' values.
	keep:     virtual.Arena,
	mlt:      [dynamic][]u32,
	bases:    map[string][]u32,
	// Reused across every case, to check that a codec's state never leaks
	// into later calls.
	reused:   Fast_PFor_Codec,
	counts:   [4]int, // mlt, case, decode, pack/unpack rows
}

// Fails the test with the row's position; stops reporting after 20.
fail :: proc(s: ^Golden_State, format: string, args: ..any) {
	s.failures += 1
	if s.failures <= 20 {
		testing.expectf(s.t, false, "%s:%d: %s", s.path, s.line_no, fmt.tprintf(format, ..args))
	} else if s.failures == 21 {
		testing.expect(s.t, false, "more failures not shown")
	}
}

check_mlt_row :: proc(s: ^Golden_State, fields: []string) {
	if len(fields) != 6 {
		fail(s, "malformed mlt row")
		return
	}
	keep := virtual.arena_allocator(&s.keep)
	expected, ok := parse_expected(fields[3])
	words, words_ok := parse_words(fields[4], context.temp_allocator)
	if !ok || !words_ok {
		fail(s, "malformed mlt row")
		return
	}
	got, values := decode_result(words, expected, context.temp_allocator)
	if got != fields[5] {
		fail(s, "mlt %s (%s): got %s, want %s", fields[1], fields[2], got, fields[5])
	}
	append(&s.mlt, slice.clone(values[:], keep))
}

check_case_row :: proc(s: ^Golden_State, fields: []string) {
	if len(fields) != 7 {
		fail(s, "malformed case row")
		return
	}
	name := fields[1]
	n, n_ok := strconv.parse_int(fields[3], 10)
	count, count_ok := strconv.parse_int(fields[4], 10)
	want_fnv, fnv_ok := strconv.parse_u64_of_base(fields[5], 16)
	want_words, words_ok := parse_words(fields[6], context.temp_allocator)
	input, gen_ok := generate(fields[2], n, s.mlt[:], context.temp_allocator)
	if !n_ok || !count_ok || !fnv_ok || !words_ok || !gen_ok {
		fail(s, "malformed case row %s", name)
		return
	}

	codec := fast_pfor_codec_default()
	defer fast_pfor_codec_destroy(&codec)
	words, err := encode_with(&codec, input, context.temp_allocator)
	if err != nil {
		fail(s, "case %s: encode failed: %v", name, err)
		return
	}
	if len(words) != count || fnv(words[:]) != want_fnv {
		fail(
			s,
			"case %s: encoded %d words (fnv %016x), want %d (fnv %s)",
			name,
			len(words),
			fnv(words[:]),
			count,
			fields[5],
		)
	}
	if fields[6] != "-" && !slice.equal(words[:], want_words) {
		for i in 0 ..< min(len(words), len(want_words)) {
			if words[i] != want_words[i] {
				fail(s, "case %s: word %d is %x, want %x", name, i, words[i], want_words[i])
				break
			}
		}
	}
	if fields[6] != "-" {
		s.bases[name] = slice.clone(want_words, virtual.arena_allocator(&s.keep))
	}

	for expected in ([]Maybe(u32){nil, u32(n)}) {
		got, values := decode_result(words[:], expected, context.temp_allocator)
		if !slice.equal(values[:], input) {
			fail(s, "case %s: decoding with expected_len %v gives %s, not the input", name, expected, got)
		}
	}

	reused_words, reused_err := encode_with(&s.reused, input, context.temp_allocator)
	if reused_err != nil || !slice.equal(reused_words[:], words[:]) {
		fail(s, "case %s: a reused codec encodes differently (%v)", name, reused_err)
	}
	reused_values := make([dynamic]u32, context.temp_allocator)
	reused_decode_err := fast_pfor_codec_decode(&s.reused, words[:], &reused_values, u32(n))
	if reused_decode_err != nil || !slice.equal(reused_values[:], input) {
		fail(s, "case %s: a reused codec decodes differently (%v)", name, reused_decode_err)
	}
}

// The words of a decode row: the base case's words changed by the mutation,
// in temp memory.
mutate :: proc(s: ^Golden_State, base: string, mutation: string) -> (words: []u32, ok: bool) {
	space := strings.index_byte(mutation, ' ')
	op := mutation if space < 0 else mutation[:space]
	rest := "" if space < 0 else mutation[space + 1:]
	if op == "raw" {
		return parse_words(rest, context.temp_allocator)
	}
	base_words, found := s.bases[base]
	if !found {
		return nil, false
	}
	list := slice.clone_to_dynamic(base_words, context.temp_allocator)
	args := strings.split(rest, " ", context.temp_allocator)
	switch op {
	case "none":
	case "trunc":
		keep := strconv.parse_int(args[0], 10) or_return
		if keep > len(list) {
			return nil, false
		}
		resize(&list, keep)
	case "pad":
		if len(args) != 2 {
			return nil, false
		}
		count := strconv.parse_int(args[0], 10) or_return
		word := strconv.parse_u64_of_base(args[1], 16) or_return
		for _ in 0 ..< count {
			append(&list, u32(word))
		}
	case "flip":
		if len(args) != 2 {
			return nil, false
		}
		index := strconv.parse_int(args[0], 10) or_return
		bit := strconv.parse_uint(args[1], 10) or_return
		if index >= len(list) || bit >= 32 {
			return nil, false
		}
		list[index] ~= u32(1) << bit
	case "set":
		if len(args) != 2 {
			return nil, false
		}
		index := strconv.parse_int(args[0], 10) or_return
		word := strconv.parse_u64_of_base(args[1], 16) or_return
		if index >= len(list) {
			return nil, false
		}
		list[index] = u32(word)
	case:
		return nil, false
	}
	return list[:], true
}

check_decode_row :: proc(s: ^Golden_State, fields: []string) {
	if len(fields) != 6 {
		fail(s, "malformed decode row")
		return
	}
	words, ok := mutate(s, fields[2], fields[3])
	expected, expected_ok := parse_expected(fields[4])
	if !ok || !expected_ok {
		fail(s, "malformed decode row %s", fields[1])
		return
	}
	got, _ := decode_result(words, expected, context.temp_allocator)
	want := fields[5]
	if want == "panic" {
		// The oracle panics; the decoder must return an error instead.
		if !strings.has_prefix(got, "err ") {
			fail(s, "decode %s (%s, %s): got %s, want an error", fields[1], fields[3], fields[4], got)
		}
	} else if got != want {
		fail(s, "decode %s (%s, %s): got %s, want %s", fields[1], fields[3], fields[4], got, want)
	}
}

@(test)
port__fastpfor__codec_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	s := Golden_State {
		t    = t,
		path = testkit.package_file("testdata/codec.tsv", context.allocator),
	}
	defer delete(s.path)
	data, read_err := os.read_entire_file(s.path, context.allocator)
	if read_err != nil {
		testing.expectf(t, false, "could not read %s: %v", s.path, os.error_string(read_err))
		return
	}
	defer delete(data)
	if arena_err := virtual.arena_init_growing(&s.keep); arena_err != nil {
		testing.expectf(t, false, "arena: %v", arena_err)
		return
	}
	defer virtual.arena_destroy(&s.keep)
	s.mlt = make([dynamic][]u32, virtual.arena_allocator(&s.keep))
	s.bases = make(map[string][]u32, virtual.arena_allocator(&s.keep))
	s.reused = fast_pfor_codec_default()
	defer fast_pfor_codec_destroy(&s.reused)

	text := string(data)
	for row in strings.split_lines_iterator(&text) {
		s.line_no += 1
		if row == "" || row[0] == '#' {
			continue
		}
		fields := strings.split(row, "\t", context.temp_allocator)
		switch fields[0] {
		case "mlt":
			s.counts[0] += 1
			check_mlt_row(&s, fields)
		case "case":
			s.counts[1] += 1
			check_case_row(&s, fields)
		case "decode":
			s.counts[2] += 1
			check_decode_row(&s, fields)
		case "pack", "unpack":
			// The kernels' own tests read these rows.
			s.counts[3] += 1
		case:
			fail(&s, "unknown row %q", fields[0])
		}
		free_all(context.temp_allocator)
	}
	// Every kind of row is there (a truncated file fails).
	testing.expectf(
		t,
		s.counts[0] == 15 && s.counts[1] > 0 && s.counts[2] > 0 && s.counts[3] == 99,
		"row counts %v",
		s.counts,
	)
}
