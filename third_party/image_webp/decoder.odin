package mln_third_party_image_webp

import "base:intrinsics"
import "core:fmt"
import "core:strings"

// Reads a WebP file: its header and chunks, and its image or the first frame of
// several.

// What a file's header says: that of its first chunk, VP8, VP8L or VP8X, and
// for VP8X the chunks that its flags promise.
Decoder :: struct {
	data:      []u8, // Borrowed.
	width:     u32, // Of the canvas.
	height:    u32,
	has_alpha: bool,
	animated:  bool, // The image is the first of several frames.
	// Where the first chunk of each type is.
	chunks:    [Chunk]Maybe(Chunk_Range),
}

// The chunks that are looked up.
@(private)
Chunk :: enum u8 {
	VP8,
	VP8L,
	ANIM,
	ANMF,
	ALPH,
	EXIF,
	XMP,
}

// Where a chunk's contents are in the file, which may end earlier.
@(private)
Chunk_Range :: struct {
	start, end: u64,
}

// Bytes and the position of a cursor over them, which may pass their end.
@(private)
Cursor :: struct {
	data:     []u8, // Borrowed.
	position: u64,
}

@(private)
cursor_bytes :: proc(self: ^Cursor, count: int) -> (bytes_: []u8, err: Decoding_Error) {
	rest := self.data[min(self.position, u64(len(self.data))):]
	if len(rest) < count {
		return nil, UNEXPECTED_EOF
	}
	self.position += u64(count)
	return rest[:count], nil
}

// A little-endian integer of `count` bytes, 4 at most.
@(private)
cursor_uint :: proc(self: ^Cursor, count: int) -> (value: u32, err: Decoding_Error) {
	bytes_ := cursor_bytes(self, count) or_return
	#reverse for b in bytes_ {
		value = value << 8 | u32(b)
	}
	return value, nil
}

// The chunk's type, its size, and its size with the padding.
@(private = "file")
cursor_chunk_header :: proc(self: ^Cursor) -> (type: string, size: u64, size_rounded: u64, err: Decoding_Error) {
	fourcc := cursor_bytes(self, 4) or_return
	stored := cursor_uint(self, 4) or_return
	return string(fourcc), u64(stored), u64(intrinsics.saturating_add(stored, stored & 1)), nil
}

@(private = "file")
chunk_from_fourcc :: proc(type: string) -> (chunk: Chunk, ok: bool) {
	switch type {
	case "VP8 ":
		return .VP8, true
	case "VP8L":
		return .VP8L, true
	case "ANIM":
		return .ANIM, true
	case "ANMF":
		return .ANMF, true
	case "ALPH":
		return .ALPH, true
	case "EXIF":
		return .EXIF, true
	case "XMP ":
		return .XMP, true
	}
	return
}

// The size that the frame header of a VP8 chunk states, after which the cursor
// is at the end of that header.
@(private)
cursor_vp8_size :: proc(self: ^Cursor) -> (width, height: int, err: Decoding_Error) {
	tag := cursor_uint(self, 3) or_return
	if tag & 1 != 0 {
		return 0, 0, "Unsupported feature: Non-keyframe frames"
	}
	magic := cursor_bytes(self, 3) or_return
	if string(magic) != "\x9d\x01\x2a" {
		return 0, 0, fmt.tprintf("Invalid VP8 magic: %s", hex_list(magic))
	}
	w := cursor_uint(self, 2) or_return
	h := cursor_uint(self, 2) or_return
	return int(w & 0x3fff), int(h & 0x3fff), nil
}

@(private)
LOSSLESS_SIGNATURE :: 0x2f

@(private)
invalid_signature :: proc(signature: int) -> Decoding_Error {
	return fmt.tprintf("Invalid lossless signature: %x", signature)
}

@(private)
invalid_version :: proc(version: int) -> Decoding_Error {
	return fmt.tprintf("Invalid lossless version number: %d", version)
}

@(private)
invalid_color_cache_bits :: proc(count: int) -> Decoding_Error {
	return fmt.tprintf("Invalid color cache bits: %d", count)
}

@(private)
invalid_color_space :: proc(color_space: u8) -> Decoding_Error {
	return fmt.tprintf("Invalid VP8 color space: %d", color_space)
}

@(private = "file")
invalid_chunk_header :: proc(type: string) -> Decoding_Error {
	return fmt.tprintf("Invalid Chunk header: %s", hex_list(transmute([]u8)type))
}

// The size that the header of a VP8L chunk states, 16384 at most, and whether
// it has alpha.
@(private = "file")
cursor_vp8l_size :: proc(self: ^Cursor) -> (width, height: int, has_alpha: bool, err: Decoding_Error) {
	if signature := cursor_uint(self, 1) or_return; signature != LOSSLESS_SIGNATURE {
		return 0, 0, false, invalid_signature(int(signature))
	}
	header := cursor_uint(self, 4) or_return
	if version := header >> 29; version != 0 {
		return 0, 0, false, invalid_version(int(version))
	}
	return int(header & 0x3fff) + 1, int(header >> 14 & 0x3fff) + 1, header >> 28 & 1 != 0, nil
}

// The bytes in hexadecimal, as `[52, 49]`.
@(private = "file")
hex_list :: proc(bytes_: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for value, i in bytes_ {
		fmt.sbprintf(&b, "%s%x", ", " if i > 0 else "", value)
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

// Reads the header of the file `data`, which the decoder borrows.
decoder_make :: proc(data: []u8) -> (self: Decoder, err: Decoding_Error) {
	self.data = data
	r := Cursor {
		data = data,
	}
	riff, riff_size, _ := cursor_chunk_header(&r) or_return
	if riff != "RIFF" {
		return {}, invalid_chunk_header("RIFF")
	}
	if fourcc := cursor_bytes(&r, 4) or_return; string(fourcc) != "WEBP" {
		return {}, fmt.tprintf("Invalid WebP signature: %s", hex_list(fourcc))
	}

	type, chunk_size, chunk_size_rounded := cursor_chunk_header(&r) or_return
	start := r.position
	switch type {
	case "VP8 ":
		width, height := cursor_vp8_size(&r) or_return
		if width == 0 || height == 0 {
			return {}, INCONSISTENT_SIZES
		}
		self.width, self.height = u32(width), u32(height)
		self.chunks[.VP8] = Chunk_Range{start, start + chunk_size}
	case "VP8L":
		width, height, has_alpha := cursor_vp8l_size(&r) or_return
		// The largest size, 16384, counts as 0, which the bitstream then isn't.
		self.width, self.height = u32(width) & 0x3fff, u32(height) & 0x3fff
		self.has_alpha = has_alpha
		self.chunks[.VP8L] = Chunk_Range{start, start + chunk_size}
	case "VP8X":
		decoder_read_extended_header(&self, &r, start + chunk_size_rounded, riff_size) or_return
	case:
		return {}, invalid_chunk_header(type)
	}
	return self, nil
}

// Reads the rest of a header that begins with a VP8X chunk, whose next chunk is
// at `position`.
@(private = "file")
decoder_read_extended_header :: proc(
	self: ^Decoder,
	r: ^Cursor,
	position: u64,
	riff_size: u64,
) -> (
	err: Decoding_Error,
) {
	flags := cursor_uint(r, 1) or_return
	alpha := flags & 0b0001_0000 != 0
	exif_metadata := flags & 0b0000_1000 != 0
	xmp_metadata := flags & 0b0000_0100 != 0
	animation := flags & 0b0000_0010 != 0
	_ = cursor_bytes(r, 3) or_return // Reserved.
	canvas_width := (cursor_uint(r, 3) or_return) + 1
	canvas_height := (cursor_uint(r, 3) or_return) + 1
	// product of canvas dimensions cannot be larger than u32 max
	if u64(canvas_width) * u64(canvas_height) > u64(max(u32)) {
		return IMAGE_TOO_LARGE
	}
	self.width, self.height = canvas_width, canvas_height

	position := position
	max_position := position + intrinsics.saturating_sub(riff_size, 12)
	r.position = position
	is_lossy := false
	chunks := &self.chunks
	for position < max_position {
		type, chunk_size, chunk_size_rounded, header_err := cursor_chunk_header(r)
		if header_err != nil {
			break
		}
		range := Chunk_Range{position + 8, position + 8 + chunk_size}
		position += 8 + chunk_size_rounded

		chunk, known := chunk_from_fourcc(type)
		if known && chunks[chunk] == nil {
			chunks[chunk] = range
		}
		if known && chunk == .ANMF {
			if chunk_size < 24 {
				return INVALID_CHUNK_SIZE
			}
			r.position += 12
			_ = cursor_uint(r, 4) or_return // The frame's duration.
			// The first frame's data tells whether the image is lossy.
			if !is_lossy {
				subchunk, _, _ := cursor_chunk_header(r) or_return
				if subchunk == "VP8 " || subchunk == "ALPH" {
					is_lossy = true
				}
			}
		}
		r.position = position
	}

	if animation && (chunks[.ANIM] == nil || chunks[.ANMF] == nil) ||
	   exif_metadata && chunks[.EXIF] == nil ||
	   xmp_metadata && chunks[.XMP] == nil ||
	   !animation && (chunks[.VP8] == nil) == (chunks[.VP8L] == nil) {
		return CHUNK_MISSING
	}

	if anim, ok := chunks[.ANIM].?; ok && animation {
		size := anim.end - anim.start
		if size > 6 {
			return INVALID_CHUNK_SIZE
		}
		r.position = anim.start
		_ = cursor_bytes(r, int(size)) or_return
		if size < 6 {
			return UNEXPECTED_EOF
		}
	}

	// If the image is animated, the image data chunk will be inside the ANMF chunks.
	if anmf, ok := chunks[.ANMF].?; ok {
		at := anmf.start + 16
		r.position = at
		for _ in 0 ..< 2 {
			type, size, size_rounded := cursor_chunk_header(r) or_return
			if chunk, known := chunk_from_fourcc(type); known && chunks[chunk] == nil {
				chunks[chunk] = Chunk_Range{at + 8, at + 8 + size}
			}
			at += 8 + size_rounded
			if at + 8 > anmf.end {
				break
			}
		}
	}

	self.has_alpha = alpha
	self.animated = animation
	return nil
}

// Decodes the image, or the first frame of several, into `rgba`, 4 bytes for
// each pixel of the canvas, which are 0 before. The pixels are straight RGBA8,
// opaque if the image has no alpha. `decode` decodes the bitstream of an image.
decoder_read_image :: proc(
	self: Decoder,
	rgba: []u8,
	decode: Bitstream_Decode = decode_bitstream,
	allocator := context.allocator,
) -> Decoding_Error {
	if u64(len(rgba)) != u64(self.width) * u64(self.height) * 4 {
		return IMAGE_TOO_LARGE
	}
	if self.animated {
		decoder_read_frame(self, rgba, decode, allocator) or_return
	} else {
		bitstream := Bitstream {
			width  = int(self.width),
			height = int(self.height),
		}
		if vp8l, ok := self.chunks[.VP8L].?; ok {
			bitstream.lossless = true
			bitstream.data = decoder_chunk_data(self, vp8l, &bitstream.cut_off)
		} else {
			vp8, has_vp8 := self.chunks[.VP8].?
			if !has_vp8 {
				return CHUNK_MISSING
			}
			bitstream.data = decoder_chunk_data(self, vp8, &bitstream.cut_off)
			if self.has_alpha {
				alph, has_alph := self.chunks[.ALPH].?
				if !has_alph {
					return CHUNK_MISSING
				}
				bitstream.alpha = decoder_chunk_data(self, alph, &bitstream.cut_off)
			}
		}
		decode_checked(bitstream, rgba, decode, allocator) or_return
	}
	if !self.has_alpha {
		for i in 0 ..< len(rgba) / 4 {
			rgba[i * 4 + 3] = 0xff
		}
	}
	return nil
}

// A chunk's contents, as far as the file has them. Sets `cut_off` if it hasn't
// all of them.
@(private = "file")
decoder_chunk_data :: proc(self: Decoder, range: Chunk_Range, cut_off: ^bool) -> []u8 {
	length := u64(len(self.data))
	if range.end > length {
		cut_off^ = true
	}
	return self.data[min(range.start, length):min(range.end, length)]
}

// Decodes an image whose header states the size that the file does.
@(private = "file")
decode_checked :: proc(
	bitstream: Bitstream,
	rgba: []u8,
	decode: Bitstream_Decode,
	allocator := context.allocator,
) -> Decoding_Error {
	r := Cursor {
		data = bitstream.data,
	}
	width, height: int
	if bitstream.lossless {
		width, height, _ = cursor_vp8l_size(&r) or_return
	} else {
		width, height = cursor_vp8_size(&r) or_return
	}
	if width != bitstream.width || height != bitstream.height {
		return INCONSISTENT_SIZES
	}
	return decode(bitstream, rgba, allocator)
}

// Decodes the first frame of several onto a transparent canvas, `rgba`.
@(private = "file")
decoder_read_frame :: proc(
	self: Decoder,
	rgba: []u8,
	decode: Bitstream_Decode,
	allocator := context.allocator,
) -> Decoding_Error {
	anmf, ok := self.chunks[.ANMF].?
	if !ok {
		return CHUNK_MISSING
	}
	r := Cursor {
		data     = self.data,
		position = anmf.start,
	}
	anmf_size := anmf.end - anmf.start
	if anmf_size < 32 {
		return invalid_chunk_header("ANMF")
	}
	frame_x := (cursor_uint(&r, 3) or_return) * 2
	frame_y := (cursor_uint(&r, 3) or_return) * 2
	frame_width := (cursor_uint(&r, 3) or_return) + 1
	frame_height := (cursor_uint(&r, 3) or_return) + 1
	if frame_width > 16384 || frame_height > 16384 {
		return IMAGE_TOO_LARGE
	}
	if frame_x + frame_width > self.width || frame_y + frame_height > self.height {
		return "Frame outside image"
	}
	_ = cursor_uint(&r, 3) or_return // The frame's duration.
	frame_info := cursor_uint(&r, 1) or_return
	use_alpha_blending := frame_info & 0b0000_0010 == 0

	type, chunk_size, chunk_size_rounded := cursor_chunk_header(&r) or_return
	if chunk_size_rounded + 24 > anmf_size {
		return invalid_chunk_header(type)
	}
	bitstream := Bitstream {
		width    = int(frame_width),
		height   = int(frame_height),
		lossless = type == "VP8L",
	}
	data := decoder_chunk_data(self, {r.position, r.position + chunk_size}, &bitstream.cut_off)
	switch type {
	case "VP8 ", "VP8L":
		bitstream.data = data
	case "ALPH":
		if chunk_size_rounded + 32 > anmf_size {
			return invalid_chunk_header(type)
		}
		bitstream.alpha = data
		r.position += chunk_size_rounded
		next_type, next_size, _ := cursor_chunk_header(&r) or_return
		if chunk_size + next_size + 32 > anmf_size {
			return invalid_chunk_header(next_type)
		}
		bitstream.data = decoder_chunk_data(self, {r.position, r.position + next_size}, &bitstream.cut_off)
	case:
		return invalid_chunk_header(type)
	}

	frame := make([]u8, bitstream.width * bitstream.height * 4, allocator)
	defer delete(frame, allocator)
	decode_checked(bitstream, frame, decode, allocator) or_return

	// A lossy frame without alpha is opaque.
	blend := type != "VP8 " && use_alpha_blending
	row_size := bitstream.width * 4
	for y in 0 ..< bitstream.height {
		start := (int(frame_y) + y) * int(self.width) + int(frame_x)
		output := rgba[start * 4:][:row_size]
		copy(output, frame[y * row_size:][:row_size])
		if !blend {
			continue
		}
		for x in 0 ..< bitstream.width {
			// Blended over a transparent pixel, with the rounding of a blend.
			pixel := output[x * 4:][:4]
			a := u32(pixel[3])
			for &c in pixel[:3] {
				c = u8(u32(c) * a * ((1 << 24) / a) >> 24) if a != 0 else 0
			}
		}
	}
	return nil
}
