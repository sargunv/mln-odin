#+test
#+private file
package mln_engine

import "core:encoding/hex"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// gzip of `raw()` (Python's gzip module, level 6, mtime 0).
// odinfmt: disable
GZIP :: [56]u8{
	0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff, 0xed, 0xc5, 0xc1, 0x11, 0x00, 0x30, 0x04, 0x00,
	0x30, 0xb4, 0xec, 0x3f, 0xb2, 0x39, 0xdc, 0x25, 0x9f, 0x44, 0xd6, 0xfb, 0x3d, 0x21, 0x49, 0x92, 0x24, 0x49,
	0x92, 0x24, 0x49, 0x92, 0x24, 0x49, 0x92, 0x24, 0x49, 0xd2, 0xe5, 0x16, 0xe9, 0x1c, 0xb5, 0x68, 0x10, 0x27,
	0x00, 0x00,
}
// odinfmt: enable

// Returns memory from `allocator`.
raw :: proc(allocator := context.allocator) -> []u8 {
	bytes_ := make([]u8, 10_000, allocator)
	for &byte_, i in bytes_ {
		byte_ = u8(i % 7)
	}
	return bytes_
}

expect_decompresses :: proc(t: ^testing.T, compressed, expected: []u8, loc := #caller_location) {
	decompressed, err := decompress(compressed, context.temp_allocator)
	testing.expect_value(t, err, Maybe(string)(nil), loc)
	testing.expect(t, slice.equal(decompressed[:], expected), loc = loc)
}

expect_decompress_fails :: proc(t: ^testing.T, compressed: []u8, loc := #caller_location) {
	_, err := decompress(compressed, context.temp_allocator)
	testing.expect(t, err != nil, loc = loc)
}

@(test)
storage__compression__tests__zlib_data_decompresses_to_what_was_compressed :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw_ := raw(context.temp_allocator)
	compressed, err := compress(raw_, context.temp_allocator)
	testing.expect_value(t, err, Maybe(string)(nil))
	if !testing.expect(t, len(compressed) >= 2) {
		return
	}
	// zlib header for the default compression level.
	testing.expect(t, slice.equal(compressed[:2], []u8{0x78, 0x9C}))
	testing.expect(t, len(compressed) < len(raw_))
	expect_decompresses(t, compressed[:], raw_)
	expect_decompress_fails(t, compressed[:len(compressed) / 2])
	trailing := compressed
	append(&trailing, "garbage")
	expect_decompresses(t, trailing[:], raw_)
	expect_decompress_fails(t, {})
	expect_decompress_fails(t, transmute([]u8)string("not compressed"))
	empty, empty_err := compress({}, context.temp_allocator)
	testing.expect_value(t, empty_err, Maybe(string)(nil))
	expect_decompresses(t, empty[:], {})
}

@(test)
storage__compression__tests__gzip_data_is_told_by_its_magic_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	// gzip is detected by its magic bytes.
	gzip := GZIP
	expect_decompresses(t, gzip[:], raw(context.temp_allocator))
	expect_decompress_fails(t, gzip[:len(gzip) - 4])
}

// Whole, truncated, damaged and concatenated streams give the oracle's output
// or fail as it does (testdata/storage_compression/README.md). core:compress
// has one error for some groups of zlib's messages, whose text is then the
// common start of them; and the oracle has no message for an error that comes
// after output, where `decompress` has one.
@(test)
port__storage__compression__streams_decompress_as_flate2_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/storage_compression/decompress.tsv")
	golden, read_err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
		return
	}
	count := 0
	for line in strings.split(strings.trim_suffix(string(golden), "\n"), "\n", context.temp_allocator) {
		fields := strings.split(line, "\t", context.temp_allocator)
		if !testing.expect(t, len(fields) == 3, line) {
			return
		}
		input, input_err := hex.decode(transmute([]u8)fields[0], context.temp_allocator)
		testing.expect(t, input_err == nil, line)
		decompressed, err := decompress(input)
		defer delete(decompressed)
		if fields[1] == "ok" {
			output, output_err := hex.decode(transmute([]u8)fields[2], context.temp_allocator)
			testing.expect(t, output_err == nil, line)
			testing.expectf(t, err == nil && slice.equal(decompressed[:], output), "%s: %v", line, err)
		} else {
			message, failed := err.?
			testing.expectf(
				t,
				failed &&
				(message == fields[2] ||
						message == "deflate decompression error" && strings.has_prefix(fields[2], message) ||
						fields[2] == "deflate decompression error: repeated call with bad state"),
				"%s: %v",
				line,
				err,
			)
		}
		count += 1
	}
	testing.expect_value(t, count, 552)
}

// Two bytes are no stream; more are one by the magic of gzip, or by zlib's with
// one of the four usual levels.
@(test)
port__storage__compression__compressed_data_is_told_by_its_header :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, is_compressed({0x1f, 0x8b, 0x08}))
	testing.expect(t, !is_compressed({0x1f, 0x8b}))
	testing.expect(t, !is_compressed({0x78, 0x9c}))
	testing.expect(t, !is_compressed({}))
	levels: [dynamic]u8
	defer delete(levels)
	for flg in 0 ..< 256 {
		testing.expectf(t, !is_compressed({0x1f, u8(flg), 0}) || flg == 0x8b, "1f %x", flg)
		testing.expectf(t, !is_compressed({0x79, u8(flg), 0}), "79 %x", flg)
		if is_compressed({0x78, u8(flg), 0}) {
			append(&levels, u8(flg))
		}
	}
	testing.expect(t, slice.equal(levels[:], []u8{0x01, 0x5e, 0x9c, 0xda}))
}
