#+test
#+private file
package mln_third_party_mlt_core

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import fsst "mln:third_party/fsst"

// The 4 FSST streams as wire bytes, ready to be parsed back. Each from the
// context allocator; free with `delete`.
wire_streams :: proc(t: ^testing.T, blob: ^Fsst_Blob, value_lengths: []u32) -> [4][dynamic]u8 {
	int_stream :: proc(t: ^testing.T, values: []u32, ty: Stream_Type, name: string) -> [dynamic]u8 {
		enc := encoder_explicit(explicit_encoder_all(INT_ENCODER_VARINT))
		defer encoder_destroy(&enc)
		codecs := codecs_default()
		defer codecs_destroy(&codecs)
		ctx := stream_ctx_prop(ty, name)
		err := codecs_write_int_stream(&codecs, values, &ctx, &enc)
		testing.expectf(t, err == nil, "%v", err)
		out := make([dynamic]u8, len(enc.data))
		copy(out[:], enc.data[:])
		return out
	}
	byte_stream :: proc(t: ^testing.T, data: []u8, ty: Stream_Type, num_values: int) -> [dynamic]u8 {
		meta, meta_err := stream_meta_make_none(ty, .Int, num_values)
		testing.expectf(t, meta_err == nil, "%v", meta_err)
		stream := Encoded_Stream {
			meta = meta,
			data = make([dynamic]u8, len(data)),
		}
		defer encoded_stream_destroy(&stream)
		copy(stream.data[:], data)
		buf: [dynamic]u8
		err := dynamic_write_stream(&buf, &stream)
		testing.expectf(t, err == nil, "write_stream failed: %v", err)
		return buf
	}

	return {
		int_stream(t, blob.symbol_lengths[:], Length_Type.Symbol, "symbol"),
		byte_stream(t, blob.symbol_bytes[:], Dictionary_Type.Fsst, len(blob.symbol_lengths)),
		int_stream(t, value_lengths, Length_Type.Dictionary, "dictionary"),
		byte_stream(t, blob.corpus[:], Dictionary_Type.Single, len(value_lengths)),
	}
}

wire_streams_destroy :: proc(buffers: ^[4][dynamic]u8) {
	for &b in buffers {
		delete(b)
	}
}

// Parse the wire buffers from `wire_streams` back into decodable streams,
// which borrow `buffers`.
parse_streams :: proc(t: ^testing.T, buffers: ^[4][dynamic]u8) -> Raw_Fsst_Data {
	raw_streams: [4]Raw_Stream
	for &buf, i in buffers {
		p := parser_default()
		rest, stream, err := parse_stream(buf[:], .Int, &p)
		raw_streams[i] = assert_empty(t, rest, stream, err)
	}
	s0, s1, s2, s3 := raw_streams[0], raw_streams[1], raw_streams[2], raw_streams[3]
	raw, err := raw_fsst_data_make(s0, s1, s2, s3)
	testing.expectf(t, err == nil, "RawFsstData::new failed: %v", err)
	return raw
}

// Compress `values`, write them to the wire and decode them back. Both
// results from the context allocator; free with `delete`.
roundtrip :: proc(t: ^testing.T, values: []string) -> (string, []u32) {
	raw := compress_fsst(values)
	defer fsst_raw_data_destroy(&raw)
	buffers := wire_streams(t, &raw.blob, raw.value_lengths[:])
	defer wire_streams_destroy(&buffers)
	d := decoder_default()
	defer decoder_destroy(&d)
	corpus, lengths, err := decode_fsst(parse_streams(t, &buffers), &d)
	testing.expectf(t, err == nil, "decode_fsst failed: %v", err)
	return corpus, lengths[:]
}

// A symbol table and corpus as a blob, without going through the compressor.
// Free with `fsst_blob_destroy`.
hand_built_blob :: proc(symbol_lengths: []u32, symbol_bytes: []u8, corpus: []u8) -> Fsst_Blob {
	blob := Fsst_Blob {
		symbol_lengths = make([dynamic]u32, len(symbol_lengths)),
		symbol_bytes   = make([dynamic]u8, len(symbol_bytes)),
		corpus         = make([dynamic]u8, len(corpus)),
	}
	copy(blob.symbol_lengths[:], symbol_lengths)
	copy(blob.symbol_bytes[:], symbol_bytes)
	copy(blob.corpus[:], corpus)
	return blob
}

// Decode hand-built streams that no encoder would produce.
decode_malformed :: proc(
	t: ^testing.T,
	symbol_lengths: []u32,
	symbol_bytes: []u8,
	value_lengths: []u32,
	corpus: []u8,
	loc := #caller_location,
) -> Mlt_Error {
	blob := hand_built_blob(symbol_lengths, symbol_bytes, corpus)
	defer fsst_blob_destroy(&blob)
	buffers := wire_streams(t, &blob, value_lengths)
	defer wire_streams_destroy(&buffers)
	d := decoder_default()
	defer decoder_destroy(&d)
	text, lengths, err := decode_fsst(parse_streams(t, &buffers), &d)
	delete(text)
	delete(lengths)
	testing.expect(t, err != nil, "expected malformed FSST data to be rejected", loc = loc)
	return err
}

expect_malformed_fsst :: proc(t: ^testing.T, err: Mlt_Error, loc := #caller_location) {
	_, ok := err.(Mlt_Error_Malformed_Fsst)
	testing.expectf(t, ok, "%v", err, loc = loc)
}

@(test)
port__codecs__fsst__tests__test_fsst_roundtrip_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	corpus, lengths := roundtrip(t, {})
	defer delete(corpus)
	defer delete(lengths, context.allocator)
	testing.expect_value(t, corpus, "")
	testing.expect_value(t, len(lengths), 0)
}

automatic_optimization_roundtrip :: proc(t: ^testing.T, values: []string) {
	corpus, lengths := roundtrip(t, values)
	defer delete(corpus)
	defer delete(lengths, context.allocator)
	offset := 0
	for i in 0 ..< min(len(values), len(lengths)) {
		s, n := values[i], int(lengths[i])
		testing.expect_value(t, corpus[offset:offset + n], s)
		offset += n
	}
}

@(test)
port__codecs__fsst__tests__automatic_optimization_roundtrip__case_1_longer :: proc(t: ^testing.T) {
	testkit.begin(t)
	automatic_optimization_roundtrip(t, {"hello world", "hello rust", "hello fsst", "world"})
}

@(test)
port__codecs__fsst__tests__automatic_optimization_roundtrip__case_2_short :: proc(t: ^testing.T) {
	testkit.begin(t)
	automatic_optimization_roundtrip(t, {"hello"})
}

corpus_ending_on_an_escape_marker :: proc(t: ^testing.T, corpus: []u8) {
	err := decode_malformed(t, {2}, transmute([]u8)string("ab"), {1}, corpus)
	expect_malformed_fsst(t, err)
}

@(test)
port__codecs__fsst__tests__corpus_ending_on_an_escape_marker__case_1_only_byte :: proc(t: ^testing.T) {
	testkit.begin(t)
	corpus_ending_on_an_escape_marker(t, {0xFF})
}

@(test)
port__codecs__fsst__tests__corpus_ending_on_an_escape_marker__case_2_after_a_symbol :: proc(t: ^testing.T) {
	testkit.begin(t)
	corpus_ending_on_an_escape_marker(t, {0x00, 0xFF})
}

@(test)
port__codecs__fsst__tests__symbol_longer_than_the_symbol_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	err := decode_malformed(t, {9}, transmute([]u8)string("ab"), {1}, {0x00})
	expect_malformed_fsst(t, err)
}

@(test)
port__codecs__fsst__tests__later_symbol_reaching_past_the_symbol_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	err := decode_malformed(t, {2, 2}, transmute([]u8)string("abc"), {1}, {0x01})
	expect_malformed_fsst(t, err)
}

@(test)
port__codecs__fsst__tests__symbol_lengths_too_large_to_sum :: proc(t: ^testing.T) {
	testkit.begin(t)
	err := decode_malformed(t, {max(u32), max(u32), 1}, transmute([]u8)string("ab"), {1}, {0x00})
	expect_malformed_fsst(t, err)
}

@(test)
port__codecs__fsst__tests__symbol_index_with_no_symbol_behind_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	err := decode_malformed(t, {2}, transmute([]u8)string("ab"), {1}, {0x07})
	expect_malformed_fsst(t, err)
}

// Code 1 against a one-symbol table is the first index past it, pinning the
// `>=` bound.
@(test)
port__codecs__fsst__symbol_index_one_past_the_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	err := decode_malformed(t, {2}, transmute([]u8)string("ab"), {1}, {0x01})
	expect_malformed_fsst(t, err)
}

@(test)
port__codecs__fsst__tests__escaped_byte_survives_a_valid_corpus :: proc(t: ^testing.T) {
	testkit.begin(t)
	blob := hand_built_blob({2}, transmute([]u8)string("ab"), {0x00, 0xFF, 0x7A})
	defer fsst_blob_destroy(&blob)
	buffers := wire_streams(t, &blob, {3})
	defer wire_streams_destroy(&buffers)
	d := decoder_default()
	defer decoder_destroy(&d)
	corpus, lengths, err := decode_fsst(parse_streams(t, &buffers), &d)
	defer delete(corpus)
	defer delete(lengths)
	testing.expectf(t, err == nil, "valid FSST data should decode: %v", err)
	testing.expect_value(t, corpus, "abz")
	testing.expectf(t, len(lengths) == 1 && lengths[0] == 3, "%v", lengths[:])
}

@(test)
port__codecs__fsst__tests__symbol_longer_than_eight_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	err := decode_malformed(t, {9}, transmute([]u8)string("abcdefghi"), {9}, {0x00})
	expect_malformed_fsst(t, err)
}

@(test)
port__codecs__fsst__tests__eight_byte_symbol_ends_the_output :: proc(t: ^testing.T) {
	testkit.begin(t)
	blob := hand_built_blob({1, 8}, transmute([]u8)string("abcdefghi"), {0x00, 0x01})
	defer fsst_blob_destroy(&blob)
	buffers := wire_streams(t, &blob, {9})
	defer wire_streams_destroy(&buffers)
	d := decoder_default()
	defer decoder_destroy(&d)
	corpus, lengths, err := decode_fsst(parse_streams(t, &buffers), &d)
	defer delete(corpus)
	defer delete(lengths)
	testing.expectf(t, err == nil, "valid FSST data should decode: %v", err)
	testing.expect_value(t, corpus, "abcdefghi")
	testing.expectf(t, len(lengths) == 1 && lengths[0] == 9, "%v", lengths[:])
}

@(test)
port__codecs__fsst__tests__output_eight_times_the_corpus :: proc(t: ^testing.T) {
	testkit.begin(t)
	corpus_bytes: [100]u8
	blob := hand_built_blob({8}, transmute([]u8)string("abcdefgh"), corpus_bytes[:])
	defer fsst_blob_destroy(&blob)
	buffers := wire_streams(t, &blob, {800})
	defer wire_streams_destroy(&buffers)
	d := decoder_default()
	defer decoder_destroy(&d)
	corpus, lengths, err := decode_fsst(parse_streams(t, &buffers), &d)
	defer delete(corpus)
	defer delete(lengths)
	testing.expectf(t, err == nil, "valid FSST data should decode: %v", err)
	expected := strings.repeat("abcdefgh", 100)
	defer delete(expected)
	testing.expect_value(t, corpus, expected)
	testing.expectf(t, len(lengths) == 1 && lengths[0] == 800, "%v", lengths[:])
}

@(test)
port__codecs__fsst__tests__a_corpus_expanding_to_invalid_utf8_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	err := decode_malformed(t, {1}, {0xFF}, {1}, {0x00})
	_, ok := err.(Mlt_Error_From_Utf8)
	testing.expectf(t, ok, "%v", err)
}

@(test)
port__codecs__fsst__tests__every_charge_point_rejects_an_exhausted_budget :: proc(t: ^testing.T) {
	testkit.begin(t)
	blob := hand_built_blob({2}, transmute([]u8)string("ab"), {0x00})
	defer fsst_blob_destroy(&blob)
	buffers := wire_streams(t, &blob, {2})
	defer wire_streams_destroy(&buffers)
	decode_with_budget :: proc(t: ^testing.T, buffers: ^[4][dynamic]u8, budget: u32) -> Mlt_Error {
		d := decoder_with_max_size(budget)
		defer decoder_destroy(&d)
		corpus, lengths, err := decode_fsst(parse_streams(t, buffers), &d)
		delete(corpus)
		delete(lengths)
		return err
	}
	threshold: Maybe(u32)
	for b in u32(0) ..= 64 {
		if decode_with_budget(t, &buffers, b) == nil {
			threshold = b
			break
		}
	}
	found, ok := threshold.?
	if !testing.expect(t, ok, "some budget must suffice for two bytes of output") {
		return
	}
	testing.expect(t, found > 0, "a zero budget must not suffice")
	for budget in u32(0) ..< found {
		err := decode_with_budget(t, &buffers, budget)
		testing.expect(t, err != nil, "a budget below the threshold must be rejected")
		_, is_limit := err.(Mlt_Error_Memory_Limit_Exceeded)
		testing.expectf(t, is_limit, "budget %d: %v", budget, err)
	}
}

HEGEL_CASES :: 100

// Up to `max_size` Unicode scalar values, in temp memory.
draw_text :: proc(max_size: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< rand.int_max(max_size + 1) {
		r: rune
		switch rand.int_max(3) {
		case 0:
			r = rune(rand.int_range(0x20, 0x7F))
		case 1:
			r = rune(rand.int_max(0x800))
		case:
			// Any scalar value: the surrogates are not.
			for {
				r = rune(rand.int_max(0x11_0000))
				if r < 0xD800 || r > 0xDFFF {
					break
				}
			}
		}
		strings.write_rune(&b, r)
	}
	return strings.to_string(b)
}

// 1 to 4 stems, and up to 80 strings that are each a stem and a short tail. In
// temp memory.
string_pool :: proc() -> []string {
	stems := make([]string, rand.int_range(1, 5), context.temp_allocator)
	for &s in stems {
		s = draw_text(12)
	}
	count := rand.int_max(81)
	out := make([]string, count, context.temp_allocator)
	for &s in out {
		at := rand.int_max(len(stems))
		tail := draw_text(8)
		s = strings.concatenate({stems[at], tail}, context.temp_allocator)
	}
	return out
}

@(test)
port__codecs__fsst__tests__properties__compressed_strings_decode_back_to_the_same_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, HEGEL_CASES, proc(t: ^testing.T) {
		pool := string_pool()
		raw := compress_fsst(pool)
		defer fsst_raw_data_destroy(&raw)
		buffers := wire_streams(t, &raw.blob, raw.value_lengths[:])
		defer wire_streams_destroy(&buffers)
		parsed := parse_streams(t, &buffers)
		d := decoder_default()
		defer decoder_destroy(&d)
		corpus, lengths, err := decode_fsst(parsed, &d)
		defer delete(corpus)
		defer delete(lengths)
		testing.expectf(t, err == nil, "decode_fsst failed: %v", err)
		decoded := make([dynamic]string, 0, len(lengths))
		defer delete(decoded)
		offset := 0
		for n in lengths {
			append(&decoded, corpus[offset:offset + int(n)])
			offset += int(n)
		}
		equal := len(decoded) == len(pool)
		for s, i in decoded {
			if !equal {
				break
			}
			equal = s == pool[i]
		}
		testing.expectf(t, equal, "%q != %q", decoded[:], pool)
	})
}

@(test)
port__codecs__fsst__tests__properties__symbols_are_at_most_eight_bytes_and_fewer_than_255 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, HEGEL_CASES, proc(t: ^testing.T) {
		pool := string_pool()
		raw := compress_fsst(pool)
		defer fsst_raw_data_destroy(&raw)
		longest := u32(0)
		for n in raw.blob.symbol_lengths {
			longest = max(longest, n)
		}
		testing.expect_value(t, min(longest, 8), longest)
		testing.expect_value(t, min(len(raw.blob.symbol_lengths), 254), len(raw.blob.symbol_lengths))
	})
}

// ---------------------------------------------------------------------------
// The golden comparison (testdata/encoder02_README.md).

golden_fsst_text :: proc(raw: ^Fsst_Raw_Data) -> string {
	return fmt.aprintf(
		"%s %s %s %s",
		encoder02_golden_list(raw.blob.symbol_lengths[:]),
		encoder02_golden_bytes(raw.blob.symbol_bytes[:]),
		encoder02_golden_bytes(raw.blob.corpus[:]),
		encoder02_golden_list(raw.value_lengths[:]),
	)
}

golden_fsst_line :: proc(t: ^testing.T, op: string, args: string) -> string {
	switch op {
	case "fsst":
		raw := compress_fsst(encoder02_golden_strings(args))
		return golden_fsst_text(&raw)
	case "fsst_with":
		train_text, _, values_text := strings.partition(args, " ")
		train := encoder02_golden_strings(train_text)
		byte_slices := make([][]u8, len(train))
		for s, i in train {
			byte_slices[i] = transmute([]u8)s
		}
		compressor := fsst.compressor_train(byte_slices)
		defer fsst.compressor_destroy(&compressor)
		raw := compress_fsst_with(encoder02_golden_strings(values_text), &compressor)
		return golden_fsst_text(&raw)
	}
	return "?"
}

// FSST symbol tables, corpora and value lengths of edge cases, generated
// strings and the string columns of real tiles, trained on themselves or on
// another set, match the oracle's.
@(test)
port__codecs__fsst__compression_matches_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := encoder02_golden_run(t, {"fsst", "fsst_with"}, golden_fsst_line)
	testing.expect_value(t, lines, 118 + 118)
}
