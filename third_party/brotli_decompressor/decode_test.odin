#+build darwin
#+test
#+private file
package mln_third_party_brotli_decompressor

// One-call decodes of known streams, and differential tests against
// brotli-decompressor over testdata/ (README.md there says how it was made).

import "core:encoding/hex"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

@(test)
port__test__test_10x10y :: proc(t: ^testing.T) {
	testkit.begin(t)
	BUFFER_SIZE :: 2048
	input := [12]u8{0x1b, 0x13, 0x00, 0x00, 0xa4, 0xb0, 0xb2, 0xea, 0x81, 0x47, 0x02, 0x8a}
	output: [BUFFER_SIZE]u8
	result, output_offset := brotli_decompress_stream(input[:], output[:])
	testing.expect_value(t, result, Brotli_Result.Result_Success)
	i := 0
	for i < 10 {
		testing.expect_value(t, output[i], 'X')
		testing.expect_value(t, output[i + 10], 'Y')
		i += 1
	}
	testing.expect_value(t, output_offset, 20)
}

@(test)
port__test__test_x :: proc(t: ^testing.T) {
	testkit.begin(t)
	BUFFER_SIZE :: 128
	input := [5]u8{0x0b, 0x00, 0x80, 0x58, 0x03}
	output: [BUFFER_SIZE]u8
	result, output_offset := brotli_decompress_stream(input[:], output[:])
	testing.expect_value(t, result, Brotli_Result.Result_Success)
	testing.expect_value(t, output[0], 'X')
	testing.expect_value(t, output_offset, 1)
}

// 60 lines of "The quick brown fox jumps over the lazy dog <i> times.\n",
// compressed at quality 5 with a 4 MiB window (lgwin 22), flushing every 700
// bytes. As with fast or flushing encoders, the data sits in metablocks that
// are not the last one, and every later metablock copies from bytes that
// earlier ones decoded.
@(test)
port__test__test_flushed_stream_grows_ring_buffer_in_small_pool :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := [181]u8 {
		0x8b,
		0x5d,
		0x01,
		0x00,
		0xc4,
		0x60,
		0x97,
		0x9e,
		0xd0,
		0x01,
		0xb5,
		0x86,
		0x78,
		0x20,
		0xf5,
		0x63,
		0x0c,
		0xc4,
		0xc1,
		0x01,
		0xd8,
		0x40,
		0xe4,
		0xe4,
		0x41,
		0x12,
		0x58,
		0x06,
		0x01,
		0x50,
		0x30,
		0x91,
		0xa3,
		0x80,
		0x5b,
		0x72,
		0x90,
		0x27,
		0xb6,
		0x15,
		0x9a,
		0xbf,
		0xc8,
		0xfb,
		0xf2,
		0xcc,
		0xa8,
		0x97,
		0x17,
		0xfd,
		0x35,
		0xad,
		0x07,
		0x96,
		0xbb,
		0xda,
		0x3f,
		0x30,
		0x5e,
		0x63,
		0xfa,
		0x3f,
		0x94,
		0x4b,
		0x03,
		0x0e,
		0x65,
		0xed,
		0xa0,
		0x44,
		0xe4,
		0x82,
		0x4b,
		0xae,
		0xb8,
		0xe6,
		0x86,
		0x5b,
		0xee,
		0xb8,
		0xe7,
		0x61,
		0x40,
		0xcc,
		0xa2,
		0x9e,
		0x5e,
		0x60,
		0x00,
		0xd8,
		0x15,
		0x00,
		0x40,
		0x2a,
		0x46,
		0xa6,
		0x9d,
		0x71,
		0xa2,
		0x08,
		0x25,
		0x46,
		0x31,
		0x7b,
		0x9e,
		0xe7,
		0x79,
		0x9e,
		0xd7,
		0xef,
		0xf7,
		0xfb,
		0xfd,
		0xd7,
		0x00,
		0xd8,
		0x15,
		0x00,
		0x40,
		0x4a,
		0x66,
		0x26,
		0x9d,
		0x48,
		0xc2,
		0x88,
		0x00,
		0x02,
		0xcf,
		0xf3,
		0x3c,
		0xdf,
		0xf7,
		0x7d,
		0xdf,
		0xf7,
		0xfd,
		0x37,
		0x00,
		0xd8,
		0x15,
		0x00,
		0x40,
		0x92,
		0x66,
		0xa6,
		0x26,
		0x9d,
		0x40,
		0xc2,
		0x88,
		0x00,
		0x12,
		0x9f,
		0xe7,
		0x79,
		0x9e,
		0xe7,
		0x79,
		0x9e,
		0xe7,
		0xf9,
		0xbf,
		0x01,
		0xd1,
		0x1a,
		0x00,
		0x40,
		0xa2,
		0x26,
		0x9d,
		0x30,
		0xe2,
		0x81,
		0x00,
		0x26,
		0xef,
		0xbd,
		0xf7,
		0xde,
		0x07,
	}
	expected: [3230]u8
	len_ := 0
	for i in 0 ..< u8(60) {
		digits := [2]u8{'0' + i / 10, '0' + i % 10}
		number := digits[1:] if i < 10 else digits[:]
		parts := [3][]u8 {
			transmute([]u8)string("The quick brown fox jumps over the lazy dog "),
			number,
			transmute([]u8)string(" times.\n"),
		}
		for part in parts {
			copy(expected[len_:len_ + len(part)], part)
			len_ += len(part)
		}
	}
	testing.expect_value(t, len_, len(expected))
	// One call, in a fresh decoder.
	output: [4096]u8
	result, output_offset := brotli_decompress_stream(input[:], output[:])
	testing.expect_value(t, result, Brotli_Result.Result_Success)
	testing.expect_value(t, output_offset, len(expected))
	testing.expect(t, string(output[:output_offset]) == string(expected[:]))
}

@(test)
port__test__test_corrupt_input_large_distance_code :: proc(t: ^testing.T) {
	testkit.begin(t)
	BUFFER_SIZE :: 128
	input := [46]u8 {
		17,
		139,
		32,
		255,
		8,
		0,
		136,
		255,
		32,
		46,
		146,
		32,
		255,
		255,
		255,
		255,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
	}
	output: [BUFFER_SIZE]u8
	result, _ := brotli_decompress_stream(input[:], output[:])
	testing.expect_value(t, result, Brotli_Result.Result_Failure)
}

@(test)
port__test__test_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	BUFFER_SIZE :: 128
	input := [1]u8{0x06}
	output: [BUFFER_SIZE]u8
	result, output_offset := brotli_decompress_stream(input[:], output[:])
	testing.expect_value(t, result, Brotli_Result.Result_Success)
	testing.expect_value(t, output_offset, 0)
}

QF_BUFFER_SIZE :: 180 * 1024

// The decompressor needs a 256K ring buffer so should use std heap allocation.
@(test)
port__test__test_quickfox_repeated_custom :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := [58]u8 {
		0x5B,
		0xFF,
		0xAF,
		0x02,
		0xC0,
		0x22,
		0x79,
		0x5C,
		0xFB,
		0x5A,
		0x8C,
		0x42,
		0x3B,
		0xF4,
		0x25,
		0x55,
		0x19,
		0x5A,
		0x92,
		0x99,
		0xB1,
		0x35,
		0xC8,
		0x19,
		0x9E,
		0x9E,
		0x0A,
		0x7B,
		0x4B,
		0x90,
		0xB9,
		0x3C,
		0x98,
		0xC8,
		0x09,
		0x40,
		0xF3,
		0xE6,
		0xD9,
		0x4D,
		0xE4,
		0x6D,
		0x65,
		0x1B,
		0x27,
		0x87,
		0x13,
		0x5F,
		0xA6,
		0xE9,
		0x30,
		0x96,
		0x7B,
		0x3C,
		0x15,
		0xD8,
		0x53,
		0x1C,
	}

	quick_fox_output := make([]u8, QF_BUFFER_SIZE)
	defer delete(quick_fox_output)
	result, output_offset := brotli_decompress_stream(input[:], quick_fox_output)
	testing.expect_value(t, result, Brotli_Result.Result_Success)
	testing.expect_value(t, output_offset, 176128)
	fox := [0x2b]u8 {
		0x54,
		0x68,
		0x65,
		0x20,
		0x71,
		0x75,
		0x69,
		0x63,
		0x6B,
		0x20,
		0x62,
		0x72,
		0x6F,
		0x77,
		0x6E,
		0x20,
		0x66,
		0x6F,
		0x78,
		0x20,
		0x6A,
		0x75,
		0x6D,
		0x70,
		0x73,
		0x20,
		0x6F,
		0x76,
		0x65,
		0x72,
		0x20,
		0x74,
		0x68,
		0x65,
		0x20,
		0x6C,
		0x61,
		0x7A,
		0x79,
		0x20,
		0x64,
		0x6F,
		0x67,
	}
	index := 0
	for item in quick_fox_output[0:176128] {
		// The first mismatch fails the test; the rest would only repeat it.
		if !testing.expect_value(t, item, fox[index]) {
			break
		}
		index += 1
		if index == 0x2b {
			index = 0
		}
	}
}

// The FNV-1a 64 hash the goldens record of each decode's output.
fnv :: proc(data: []u8) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for b in data {
		h = (h ~ u64(b)) * 0x100000001b3
	}
	return h
}

// brotli-decompressor's names of its results, as the goldens write them.
@(rodata)
result_names := [Brotli_Result]string {
	.Result_Success    = "ResultSuccess",
	.Needs_More_Input  = "NeedsMoreInput",
	.Needs_More_Output = "NeedsMoreOutput",
	.Result_Failure    = "ResultFailure",
}

// Whether a case is one where the two decoders stop in states libcompression's
// status can't tell apart: a corrupted stream whose output buffer filled just
// as its input ran out, which brotli-decompressor reports as wanting more input
// and libcompression's spare-byte probe as wanting more output (it has decoded
// ahead and would emit more). Both reject the stream and wrote the same bytes;
// the test checks those, and that the result is `.Needs_More_Output`.
divergent :: proc(expected_result: string, out_len, expected_total: int, result: Brotli_Result) -> bool {
	return expected_result == "NeedsMoreInput" && expected_total == out_len && result == .Needs_More_Output
}

read_testdata :: proc(t: ^testing.T, name: string) -> (text: string, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read the golden %s: %v", path, os.error_string(err))
		return "", false
	}
	return string(data), true
}

// Decodes every case of testdata/cases.tsv whose name starts with `prefix`
// and compares the result, `total_out` and the output with the goldens.
run_cases :: proc(t: ^testing.T, prefix: string) {
	streams_text, streams_ok := read_testdata(t, "streams.tsv")
	if !streams_ok {
		return
	}
	defer delete(streams_text)
	cases_text, cases_ok := read_testdata(t, "cases.tsv")
	if !cases_ok {
		return
	}
	defer delete(cases_text)

	streams := make(map[string]string)
	defer delete(streams)
	streams_rest := streams_text
	for line in strings.split_lines_iterator(&streams_rest) {
		if line == "" || strings.has_prefix(line, "#") {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		streams[fields[0]] = fields[1]
	}

	// Crate files, read once each.
	files := make(map[string][]u8)
	defer {
		for _, data in files {
			delete(data)
		}
		delete(files)
	}

	count := 0
	cases_rest := cases_text
	for line in strings.split_lines_iterator(&cases_rest) {
		if line == "" || strings.has_prefix(line, "#") || !strings.has_prefix(line, prefix) {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 7, "a case line of 7 fields: %s", line) {
			return
		}
		name, source, transform := fields[0], fields[1], fields[2]
		out_len, _ := strconv.parse_int(fields[3], 10)
		expected_total, _ := strconv.parse_int(fields[5], 10)
		expected_hash, _ := strconv.parse_u64(fields[6], 16)

		// The input before its transform; `owned` when it was decoded here.
		base: []u8
		owned := false
		source_parts := strings.split(source, ":", context.temp_allocator)
		switch source_parts[0] {
		case "hex":
			decoded, hex_err := hex.decode(transmute([]u8)source_parts[1])
			if !testing.expectf(t, hex_err == nil, "%s: hex input", name) {
				return
			}
			base, owned = decoded, true
		case "stream":
			stream_hex, found := streams[source_parts[1]]
			if !testing.expectf(t, found, "%s: stream %s", name, source_parts[1]) {
				return
			}
			decoded, hex_err := hex.decode(transmute([]u8)stream_hex)
			if !testing.expectf(t, hex_err == nil, "%s: hex stream", name) {
				return
			}
			base, owned = decoded, true
		case "crate":
			crate_dir, rel := source_parts[1], source_parts[2]
			offset, _ := strconv.parse_int(source_parts[3], 10)
			length, _ := strconv.parse_int(source_parts[4], 10)
			key := strings.concatenate({crate_dir, "/", rel}, context.temp_allocator)
			data, found := files[key]
			if !found {
				read_ok: bool
				data, read_ok = testkit.read_crate_file(t, crate_dir, rel)
				if !read_ok {
					return
				}
				files[key] = data
			}
			if !testing.expectf(t, offset + length <= len(data), "%s: the stream lies in the file", name) {
				return
			}
			base = data[offset:][:length]
		case:
			testing.expectf(t, false, "%s: unknown source %s", name, source)
			return
		}

		// The input, transformed as the oracle transformed it.
		input := make([dynamic]u8, 0, len(base) + 3)
		append(&input, ..base)
		if owned {
			delete(base)
		}
		transform_parts := strings.split(transform, ":", context.temp_allocator)
		switch transform_parts[0] {
		case "none":
		case "truncate":
			n, _ := strconv.parse_int(transform_parts[1], 10)
			resize(&input, n)
		case "xor":
			index, _ := strconv.parse_int(transform_parts[1], 10)
			mask, _ := strconv.parse_int(transform_parts[2], 10)
			input[index] ~= u8(mask)
		case "pad":
			n, _ := strconv.parse_int(transform_parts[1], 10)
			for _ in 0 ..< n {
				append(&input, 0)
			}
		case:
			testing.expectf(t, false, "%s: unknown transform %s", name, transform)
			delete(input)
			return
		}

		output := make([]u8, out_len)
		result, total_out := brotli_decompress_stream(input[:], output)
		expected_result := fields[4]
		if !divergent(expected_result, out_len, expected_total, result) {
			testing.expectf(
				t,
				result_names[result] == expected_result,
				"%s: result %s, want %s",
				name,
				result_names[result],
				expected_result,
			)
		}
		testing.expectf(t, total_out == expected_total, "%s: total_out %d, want %d", name, total_out, expected_total)
		if total_out <= len(output) {
			got_hash := fnv(output[:total_out])
			testing.expectf(t, got_hash == expected_hash, "%s: output hash %x, want %x", name, got_hash, expected_hash)
		}
		delete(output)
		delete(input)
		count += 1
	}
	testing.expectf(t, count > 0, "cases named %s* in the goldens", prefix)
}

// The Brotli streams of the WOFF2 fonts in mln-rs's test data (the
// engine's khmer.woff2 and the render suite's NotoSerifCJKjp-Regular.woff2),
// at exactly their declared sizes as wuff decodes them, and cut, corrupted,
// padded or with less or more output space.
@(test)
port__decode__font_streams_decode_as_brotli_decompressor_decodes_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_cases(t, "font/")
}

// The vectors of brotli-decompressor's own one-call tests, varied likewise.
@(test)
port__decode__test_vectors_decode_as_brotli_decompressor_decodes_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_cases(t, "vector/")
}

// Streams brotli 9.1.3 made of text, incompressible bytes, runs, mixed data
// and nothing, at qualities 0 to 11 and windows of 1 KiB to 16 MiB, varied
// likewise.
@(test)
port__decode__encoder_streams_decode_as_brotli_decompressor_decodes_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_cases(t, "encoded/")
}
