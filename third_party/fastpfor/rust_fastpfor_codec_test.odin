#+test
#+private file
package mln_third_party_fastpfor

import "base:intrinsics"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

@(test)
port__rust__fastpfor_codec__tests__narrow_codec_roundtrips_u32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	codec := fast_pfor_codec_default()
	defer fast_pfor_codec_destroy(&codec)
	data := make([dynamic]u32)
	defer delete(data)
	for i in 0 ..< u32(600) {
		append(&data, i)
	}
	enc := make([dynamic]u32)
	defer delete(enc)
	testing.expect_value(t, fast_pfor_codec_encode(&codec, data[:], &enc), nil)
	dec := make([dynamic]u32)
	defer delete(dec)
	testing.expect_value(t, fast_pfor_codec_decode(&codec, enc[:], &dec, nil), nil)
	testing.expect(t, slice.equal(dec[:], data[:]))
}

// What decoding `words` into `$T` gives, as interleaved.tsv has it. In temp memory.
interleaved_outcome :: proc($T: typeid, words: []u32, count: u32) -> string {
	out: [dynamic]T
	defer delete(out)
	if err := fast_pfor_interleaved_decode(words, &out, count); err != nil {
		b := strings.builder_make(context.temp_allocator)
		strings.write_byte(&b, '!')
		fast_pfor_error_format(&b, err)
		return strings.to_string(b)
	}
	hash := u64(0xcbf2_9ce4_8422_2325)
	for value in out {
		for shift := uint(0); shift < 64; shift += 8 {
			hash ~= u64(value) >> shift & 0xFF
			hash *= 0x0000_0100_0000_01b3
		}
	}
	return fmt.tprintf("%d %016x", len(out), hash)
}

@(test)
port__fastpfor__interleaved_decodes_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Payload :: struct {
		words: []u32,
		count: u32,
	}
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	keep := virtual.arena_allocator(&arena)
	path := testkit.package_file("testdata/interleaved.tsv", keep)
	data, read_err := os.read_entire_file(path, keep)
	if !testing.expectf(t, read_err == nil, "could not read %s: %v", path, os.error_string(read_err)) {
		return
	}
	payloads := make(map[string]Payload, keep)
	rows := [3]int{}
	text := string(data)
	for row in strings.split_lines_iterator(&text) {
		if row == "" || row[0] == '#' {
			continue
		}
		defer free_all(context.temp_allocator)
		fields := strings.split(row, "\t", context.temp_allocator)
		payload := payloads[fields[1]]
		switch fields[0] {
		case "payload":
			rows[0] += 1
			payload.count = u32(strconv.parse_uint(fields[2], 10) or_else 0)
			payload.words = make([]u32, len(fields[3]) / 8, keep)
			for &word, i in payload.words {
				word = intrinsics.byte_swap(u32(strconv.parse_uint(fields[3][i * 8:][:8], 16) or_else 0))
			}
			payloads[fields[1]] = payload
		case "change":
			rows[1] += 1
			payload.words = slice.clone(payload.words, context.temp_allocator)
			at := strconv.parse_int(fields[3], 10) or_else 0
			if fields[2] == "cut" {
				payload.words = payload.words[:at]
			} else {
				payload.words[at] = u32(strconv.parse_uint(fields[4], 10) or_else 0)
			}
		case "count":
			rows[2] += 1
			payload.count = u32(strconv.parse_uint(fields[2], 10) or_else 0)
		}
		narrow := interleaved_outcome(u32, payload.words, payload.count)
		wide := interleaved_outcome(u64, payload.words, payload.count)
		expected := fields[len(fields) - 2:]
		testing.expectf(t, narrow == expected[0], "%s: u32: got %s, expected %s", fields[1], narrow, expected[0])
		testing.expectf(t, wide == expected[1], "%s: u64: got %s, expected %s", fields[1], wide, expected[1])
	}
	testing.expect_value(t, rows, [3]int{148, 1704, 426})
}
