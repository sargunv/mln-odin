#+test
#+private file
package mln_third_party_image_webp

import "core:encoding/base64"
import "core:fmt"
import "core:hash"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

// Decodes the file `data`. Returns memory from `allocator`; free it with
// `delete`.
decode :: proc(data: []u8, allocator := context.allocator) -> (rgba: []u8, width, height: u32, err: Decoding_Error) {
	decoder := decoder_make(data) or_return
	rgba = make([]u8, int(decoder.width) * int(decoder.height) * 4, allocator)
	if read_err := decoder_read_image(decoder, rgba, allocator = allocator); read_err != nil {
		delete(rgba, allocator)
		return nil, 0, 0, read_err
	}
	return rgba, decoder.width, decoder.height, nil
}

@(test)
port__decoder__tests__add_with_overflow_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := [?]u8 {
		0x52,
		0x49,
		0x46,
		0x46,
		0xaf,
		0x37,
		0x80,
		0x47,
		0x57,
		0x45,
		0x42,
		0x50,
		0x6c,
		0x64,
		0x00,
		0x00,
		0xff,
		0xff,
		0xff,
		0xff,
		0xfb,
		0x7e,
		0x73,
		0x00,
		0x06,
		0x00,
		0x00,
		0x00,
		0x00,
		0x00,
		0x00,
		0x00,
		0x05,
		0x00,
		0x00,
		0x00,
		0x65,
		0x65,
		0x65,
		0x65,
		0x65,
		0x65,
		0x40,
		0xfb,
		0xff,
		0xff,
		0x65,
		0x65,
		0x65,
		0x65,
		0x65,
		0x65,
		0x65,
		0x65,
		0x65,
		0x65,
		0x00,
		0x00,
		0x00,
		0x00,
		0x62,
		0x00,
		0x10,
		0x00,
		0x00,
		0x00,
		0x00,
		0x00,
		0x00,
		0x49,
		0x49,
		0x54,
		0x55,
		0x50,
		0x4c,
		0x54,
		0x59,
		0x50,
		0x45,
		0x33,
		0x37,
		0x44,
		0x4d,
		0x46,
	}
	_, err := decoder_make(data[:])
	testing.expect(t, err != nil)
}

@(test)
port__decoder__tests__decode_2x2_single_color_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_red_square(t, 2)
}

@(test)
port__decoder__tests__decode_3x3_single_color_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_red_square(t, 3)
}

expect_red_square :: proc(t: ^testing.T, size: u8) {
	data := [?]u8 {
		0x52,
		0x49,
		0x46,
		0x46,
		0x3c,
		0x00,
		0x00,
		0x00,
		0x57,
		0x45,
		0x42,
		0x50,
		0x56,
		0x50,
		0x38,
		0x20,
		0x30,
		0x00,
		0x00,
		0x00,
		0xd0,
		0x01,
		0x00,
		0x9d,
		0x01,
		0x2a,
		size,
		0x00,
		size,
		0x00,
		0x02,
		0x00,
		0x34,
		0x25,
		0xa0,
		0x02,
		0x74,
		0xba,
		0x01,
		0xf8,
		0x00,
		0x03,
		0xb0,
		0x00,
		0xfe,
		0xf0,
		0xc4,
		0x0b,
		0xff,
		0x20,
		0xb9,
		0x61,
		0x75,
		0xc8,
		0xd7,
		0xff,
		0x20,
		0x3f,
		0xe4,
		0x07,
		0xfc,
		0x80,
		0xff,
		0xf8,
		0xf2,
		0x00,
		0x00,
		0x00,
	}
	rgba, width, height, err := decode(data[:])
	defer delete(rgba)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, width, u32(size))
	testing.expect_value(t, height, u32(size))
	for i in 0 ..< len(rgba) / 4 {
		testing.expect(t, string(rgba[i * 4:][:4]) == string(rgba[:4]))
	}
}

@(test)
port__decoder__the_widest_lossless_image_decodes :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 16384x1 opaque black pixels, whose codes each have one symbol.
	data := "RIFF\x14\x00\x00\x00WEBPVP8L\x08\x00\x00\x00\x2f\xff\x3f\x00\x00\x88\x88\x08"
	rgba, width, height, err := decode(transmute([]u8)data)
	defer delete(rgba)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, [2]u32{width, height}, [2]u32{16384, 1})
	for i in 0 ..< len(rgba) / 4 {
		testing.expect(t, string(rgba[i * 4:][:4]) == "\x00\x00\x00\xff")
	}
}

// The files of testdata/corpus.tsv, whole and damaged: both kinds with and
// without alpha, and animations.
@(test)
port__decoder__a_corpus_decodes_as_image_webp_decodes_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	corpus, read := testkit.read_package_file(t, "testdata/corpus.tsv")
	if !read {
		return
	}
	defer delete(corpus)
	rest := string(corpus)
	files := 0
	for line in support.lines_next(&rest) {
		columns := strings.split(line, "\t", context.temp_allocator)
		if !testing.expect_value(t, len(columns), 3) {
			return
		}
		name, expected := columns[0], columns[1]
		data, decode_err := base64.decode(columns[2])
		defer delete(data)
		testing.expect(t, decode_err == nil)
		rgba, width, height, err := decode(data)
		defer delete(rgba)
		got, failed := err.?
		if !failed {
			got = fmt.tprintf("%dx%d 0x%016x", width, height, hash.fnv64a(rgba))
		}
		testing.expectf(t, got == expected, "%s: %s, not %s", name, got, expected)
		files += 1
		free_all(context.temp_allocator)
	}
	testing.expect(t, files > 100)
}

// Files that are cut off anywhere, or have any bit of their headers flipped,
// decode to something or fail, and free what they allocated.
@(test)
port__decoder__damaged_files_do_not_crash :: proc(t: ^testing.T) {
	testkit.begin(t)
	corpus, read := testkit.read_package_file(t, "testdata/corpus.tsv")
	if !read {
		return
	}
	defer delete(corpus)
	rest := string(corpus)
	for line in support.lines_next(&rest) {
		name, _, columns := strings.partition(line, "\t")
		if !strings.has_prefix(name, "small_") {
			continue
		}
		_, _, encoded := strings.partition(columns, "\t")
		data, decode_err := base64.decode(encoded)
		defer delete(data)
		testing.expect(t, decode_err == nil)
		for length in 0 ..< len(data) {
			// Memory of its own, for the address sanitizer.
			cut := make([]u8, length)
			defer delete(cut)
			copy(cut, data)
			rgba, _, _, _ := decode(cut)
			delete(rgba)
		}
		for i in 12 ..< min(len(data), 90) {
			for bit in 0 ..< uint(8) {
				// The sizes of a VP8X canvas would only make it larger.
				if string(data[12:16]) == "VP8X" && i >= 24 && i < 30 {
					continue
				}
				data[i] ~= 1 << bit
				rgba, _, _, _ := decode(data)
				delete(rgba)
				data[i] ~= 1 << bit
			}
		}
		free_all(context.temp_allocator)
	}
}

// A decoder that the caller gives gets the contents of the chunks.
@(test)
port__decoder__a_given_decoder_gets_the_bitstream :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := "RIFF\x1a\x00\x00\x00WEBPVP8L\x0d\x00\x00\x00\x2f\x00\x00\x00\x10\xcd\x55\x20\x22\x02\x11\x11\x09\x00"
	decoder, err := decoder_make(transmute([]u8)data)
	testing.expect_value(t, err, nil)
	decode_as_length :: proc(self: Bitstream, rgba: []u8, allocator := context.allocator) -> Decoding_Error {
		rgba[0] = u8(len(self.data))
		rgba[1] = u8(self.lossless)
		return "a failure" if self.cut_off else nil
	}
	rgba: [4]u8
	testing.expect_value(t, decoder_read_image(decoder, rgba[:], decode_as_length), nil)
	testing.expect_value(t, rgba[0], 13)
	testing.expect_value(t, rgba[1], 1)

	decoder.data = decoder.data[:30]
	testing.expect_value(t, decoder_read_image(decoder, rgba[:], decode_as_length), "a failure")
	testing.expect_value(t, decoder_read_image(decoder, rgba[:2]), IMAGE_TOO_LARGE)
}
