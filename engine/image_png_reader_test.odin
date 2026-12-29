#+test
#+private file
package mln_engine

import "core:hash"
import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

// The values are those that IHDR stores.
Color_Type :: enum u8 {
	Grayscale       = 0,
	Rgb             = 2,
	Indexed         = 3,
	Grayscale_Alpha = 4,
	Rgba            = 6,
}

// `png::BitDepth`, with the values IHDR stores.
Bit_Depth :: enum u8 {
	Eight   = 8,
	Sixteen = 16,
}

append_be_u32 :: proc(data: ^[dynamic]u8, value: u32) {
	append(data, u8(value >> 24), u8(value >> 16), u8(value >> 8), u8(value))
}

// Appends the chunk `kind` with `body`: its length, type, bytes and checksum.
write_chunk :: proc(data: ^[dynamic]u8, kind: string, body: []u8) {
	append_be_u32(data, u32(len(body)))
	start := len(data)
	append(data, kind)
	append(data, ..body)
	append_be_u32(data, hash.crc32(data[start:]))
}

// `png::Encoder::write_header`: the signature and the IHDR chunk.
write_header :: proc(data: ^[dynamic]u8, width, height: u32, color: Color_Type, depth: Bit_Depth) {
	append(data, 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n')
	ihdr := make([dynamic]u8, context.temp_allocator)
	append_be_u32(&ihdr, width)
	append_be_u32(&ihdr, height)
	append(&ihdr, u8(depth), u8(color), 0, 0, 0)
	write_chunk(data, "IHDR", ihdr[:])
}

// The zlib stream of `raw` (less than 64 KiB) in one stored block.
zlib_stored :: proc(raw: []u8) -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	size := u16(len(raw))
	append(&out, 0x78, 0x01) // 32 KiB window, no dictionary.
	append(&out, 0x01, u8(size), u8(size >> 8), u8(~size), u8(~size >> 8)) // The last block, stored.
	append(&out, ..raw)
	append_be_u32(&out, hash.adler32(raw))
	return out[:]
}

// A 2x1 PNG of `pixels`; a palette image's palette is two colors, the
// second transparent.
encode :: proc(color: Color_Type, depth: Bit_Depth, pixels: []u8) -> []u8 {
	data := make([dynamic]u8)
	write_header(&data, 2, 1, color, depth)
	if color == .Indexed {
		write_chunk(&data, "PLTE", {9, 8, 7, 6, 5, 4})
		write_chunk(&data, "tRNS", {255, 0})
	}
	row := make([dynamic]u8, context.temp_allocator)
	append(&row, 0) // Filter type 0.
	append(&row, ..pixels)
	write_chunk(&data, "IDAT", zlib_stored(row[:]))
	write_chunk(&data, "IEND", nil)
	return data[:]
}

@(test)
image__png_reader__tests__a_grayscale_png_must_fit_as_rgba_before_reading_pixels :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := make([dynamic]u8)
	defer delete(data)
	write_header(&data, 4097, 4096, .Grayscale, .Eight)
	write_chunk(&data, "IDAT", nil)
	write_chunk(&data, "IEND", nil)
	_, err := decode_png(data[:])
	testing.expect(t, mln_style.error_equal(err, mln_style.error_invalid_argument("invalid PNG: image too large")))
}

@(test)
image__png_reader__tests__every_color_type_decodes_to_premultiplied_rgba :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		color:    Color_Type,
		depth:    Bit_Depth,
		pixels:   []u8,
		expected: [8]u8, // The decoded pixels.
	}
	cases := [?]Case {
		{.Grayscale, .Eight, {10, 200}, {10, 10, 10, 255, 200, 200, 200, 255}},
		{.Grayscale_Alpha, .Eight, {10, 255, 200, 128}, {10, 10, 10, 255, 100, 100, 100, 128}},
		{.Rgb, .Eight, {1, 2, 3, 4, 5, 6}, {1, 2, 3, 255, 4, 5, 6, 255}},
		{.Rgb, .Sixteen, {1, 9, 2, 9, 3, 9, 4, 9, 5, 9, 6, 9}, {1, 2, 3, 255, 4, 5, 6, 255}},
		{.Rgba, .Eight, {1, 2, 3, 255, 200, 0, 0, 128}, {1, 2, 3, 255, 100, 0, 0, 128}},
		{.Indexed, .Eight, {0, 1}, {9, 8, 7, 255, 0, 0, 0, 0}},
	}
	for &c in cases {
		data := encode(c.color, c.depth, c.pixels)
		defer delete(data, context.allocator)
		image, err := decode_png(data)
		defer mln_style.bitmap_image_destroy(&image)
		testing.expectf(t, err == nil, "%v %v decodes", c.color, c.depth)
		testing.expectf(t, image.size == {2, 1}, "%v %v: %v", c.color, c.depth, image.size)
		testing.expectf(t, slice.equal(image.data[:], c.expected[:]), "%v %v: %v", c.color, c.depth, image.data[:])
	}
}

// Image data that goes on past the last pixel is ignored, however much of it
// the block that holds the pixel has.
@(test)
port__image__png_reader__data_past_the_pixels_is_ignored :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw := make([]u8, 0xffff, context.temp_allocator)
	copy(raw, []u8{0, 10, 200})
	for size in ([]int{3, 4, 261, 262, 1000, len(raw)}) {
		data := make([dynamic]u8)
		defer delete(data)
		write_header(&data, 2, 1, .Grayscale, .Eight)
		write_chunk(&data, "IDAT", zlib_stored(raw[:size]))
		write_chunk(&data, "IEND", nil)
		image, err := decode_png(data[:])
		defer mln_style.bitmap_image_destroy(&image)
		testing.expectf(t, err == nil, "%d bytes: %v", size, err)
		testing.expectf(t, slice.equal(image.data[:], []u8{10, 10, 10, 255, 200, 200, 200, 255}), "%d bytes", size)
	}
}
