package mln_engine

import "core:compress/deflate"
import "core:hash"
import mln_style "mln:style"

// Encodes PNGs without a PNG library: unpremultiply, one IDAT chunk with
// filter type 0 on every scanline, zlib-compressed by
// `core:compress/deflate`.

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
deflate_zlib :: proc(raw: []u8, allocator := context.allocator) -> []u8 {
	out := make([dynamic]u8, allocator)
	// Only bad options make it fail.
	_ = deflate.compress_zlib(&out, raw, .Level_6, allocator = allocator)
	return out[:]
}

@(private = "file", require_results)
network_byte_u32 :: proc(value: u32) -> [4]u8 {
	return transmute([4]u8)u32be(value)
}

@(private = "file")
add_chunk :: proc(png_: ^[dynamic]u8, kind: [4]u8, data: []u8) {
	kind := kind
	// Checksum encompasses type + data
	checksum := hash.crc32(kind[:])
	checksum = hash.crc32(data, checksum)

	size := network_byte_u32(u32(len(data)))
	sum := network_byte_u32(checksum)
	reserve(
		png_,
		len(png_) + 4  /* length */+ 4  /* type */+ len(data) + 4,
		/* CRC */
	)
	append(png_, ..size[:])
	append(png_, ..kind[:])
	append(png_, ..data)
	append(png_, ..sum[:])
}

// The PNG of `pre`. Returns memory from `allocator`; free it with `delete`.
@(require_results)
encode_png :: proc(pre: ^mln_style.Premultiplied_Image, allocator := context.allocator) -> [dynamic]u8 {
	// Make copy of the image so that we can unpremultiply it.
	src := unpremultiply(mln_style.bitmap_image_clone(pre, allocator))
	defer mln_style.bitmap_image_destroy(&src)

	// PNG magic bytes
	preamble := [8]u8{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}

	// IHDR chunk for our RGBA image.
	ihdr: [13]u8
	width, height := network_byte_u32(src.size.width), network_byte_u32(src.size.height)
	copy(ihdr[0:4], width[:]) // width
	copy(ihdr[4:8], height[:]) // height
	ihdr[8] = 8 // bit depth == 8 bits
	ihdr[9] = 6 // color type == RGBA
	ihdr[10] = 0 // compression method == deflate
	ihdr[11] = 0 // filter method == default
	ihdr[12] = 0 // interlace method == none

	// Prepare the (compressed) data chunk.
	stride := mln_style.bitmap_image_stride(&src)
	raw := make([dynamic]u8, 0, (stride + 1) * int(src.size.height), allocator)
	defer delete(raw)
	for y in 0 ..< int(src.size.height) {
		// Every scanline needs to be prefixed with one byte that indicates the filter type.
		append(&raw, 0) // filter type 0
		append(&raw, ..src.data[y * stride:][:stride])
	}
	idat := deflate_zlib(raw[:], allocator)
	defer delete(idat, allocator)

	// Assemble the PNG.
	png_ := make([dynamic]u8, 0, 8 + (12 + 13) + (12 + len(idat)) + 12, allocator)
	append(&png_, ..preamble[:])
	add_chunk(&png_, {'I', 'H', 'D', 'R'}, ihdr[:])
	add_chunk(&png_, {'I', 'D', 'A', 'T'}, idat)
	add_chunk(&png_, {'I', 'E', 'N', 'D'}, nil)
	return png_
}
