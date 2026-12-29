package mln_engine

import "base:intrinsics"
import "core:fmt"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// The platform decodes (`platform_decode_webp`: ImageIO on macOS). This file
// reads the chunks, as strictly as the `image-webp` crate 0.2.4 and with its
// error texts, checks the canvas against the cap, and gives the platform one
// image's bitstream at a time. Lossy (VP8) images use bilinear ("fancy") chroma
// upsampling.

// Returns memory from `allocator`; free it with
// `mln_style.bitmap_image_destroy`.
@(private)
decode_webp :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	straight := decode_webp_straight(data, allocator) or_return
	return premultiply(straight), nil
}

// Returns memory from `allocator`; free it with
// `mln_style.bitmap_image_destroy`.
@(private)
decode_webp_straight :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	image: mln_style.Unassociated_Image,
	err: mln_style.Error,
) {
	invalid :: proc(e: Maybe(string)) -> mln_style.Error {
		text, ok := e.?
		return mln_style.error_invalid_argumentf("invalid WebP: %s", text) if ok else nil
	}

	header, header_err := webp_read_header(data)
	invalid(header_err) or_return

	size := header.size
	// RGBA, with opaque alpha for images without alpha.
	rgba := rgba_buffer(size, "WebP", allocator) or_return
	if decode_err := invalid(webp_read_image(&header, data, rgba[:], allocator)); decode_err != nil {
		delete(rgba)
		return {}, decode_err
	}

	return {size = size, data = rgba}, nil
}

// What the header says: the first chunk, VP8, VP8L or VP8X, and for VP8X the
// chunks its flags promise.
@(private = "file")
Webp_Header :: struct {
	size:      mln_style.Size, // Of the canvas.
	has_alpha: bool,
	animated:  bool, // The image is the first of several frames.
	// Where the first chunk of each type is.
	chunks:    [Webp_Chunk]Maybe(support.Range(u64)),
}

// The chunks that are looked up.
@(private = "file")
Webp_Chunk :: enum u8 {
	VP8,
	VP8L,
	ANIM,
	ANMF,
	ALPH,
	EXIF,
	XMP,
}

// Bytes and the position of a cursor over them, which may pass their end.
@(private = "file")
Webp_Cursor :: struct {
	data:     []u8, // Borrowed.
	position: u64,
}

@(private = "file")
WEBP_UNEXPECTED_EOF :: "IO Error: failed to fill whole buffer"
@(private = "file")
WEBP_INCONSISTENT_SIZES :: "Inconsistent image sizes"
@(private = "file")
WEBP_CHUNK_MISSING :: "An expected chunk was missing"

@(private = "file")
webp_cursor_bytes :: proc(self: ^Webp_Cursor, count: int) -> (bytes_: []u8, err: Maybe(string)) {
	rest := self.data[min(self.position, u64(len(self.data))):]
	if len(rest) < count {
		return nil, WEBP_UNEXPECTED_EOF
	}
	self.position += u64(count)
	return rest[:count], nil
}

// A little-endian integer of `count` bytes, 4 at most.
@(private = "file")
webp_cursor_uint :: proc(self: ^Webp_Cursor, count: int) -> (value: u32, err: Maybe(string)) {
	bytes_ := webp_cursor_bytes(self, count) or_return
	#reverse for b in bytes_ {
		value = value << 8 | u32(b)
	}
	return value, nil
}

// The chunk's type, its size, and its size with the padding.
@(private = "file")
webp_cursor_chunk_header :: proc(
	self: ^Webp_Cursor,
) -> (
	type: string,
	size: u64,
	size_rounded: u64,
	err: Maybe(string),
) {
	fourcc := webp_cursor_bytes(self, 4) or_return
	stored := webp_cursor_uint(self, 4) or_return
	return string(fourcc), u64(stored), u64(intrinsics.saturating_add(stored, stored & 1)), nil
}

@(private = "file")
webp_chunk_from_fourcc :: proc(type: string) -> (chunk: Webp_Chunk, ok: bool) {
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

// The size that the frame header of a VP8 chunk states.
@(private = "file")
webp_cursor_vp8_size :: proc(self: ^Webp_Cursor) -> (size: mln_style.Size, err: Maybe(string)) {
	tag := webp_cursor_uint(self, 3) or_return
	if tag & 1 != 0 {
		return {}, "Unsupported feature: Non-keyframe frames"
	}
	magic := webp_cursor_bytes(self, 3) or_return
	if string(magic) != "\x9d\x01\x2a" {
		return {}, fmt.tprintf("Invalid VP8 magic: %s", webp_hex(magic))
	}
	w := webp_cursor_uint(self, 2) or_return
	h := webp_cursor_uint(self, 2) or_return
	size = {w & 0x3fff, h & 0x3fff}
	if size.width == 0 || size.height == 0 {
		return {}, WEBP_INCONSISTENT_SIZES
	}
	return size, nil
}

// The size that the header of a VP8L chunk states, and whether it has alpha.
@(private = "file")
webp_cursor_vp8l_size :: proc(self: ^Webp_Cursor) -> (size: mln_style.Size, has_alpha: bool, err: Maybe(string)) {
	signature := webp_cursor_uint(self, 1) or_return
	if signature != 0x2f {
		return {}, false, fmt.tprintf("Invalid lossless signature: %x", signature)
	}
	header := webp_cursor_uint(self, 4) or_return
	version := header >> 29
	if version != 0 {
		return {}, false, fmt.tprintf("Invalid lossless version number: %d", version)
	}
	size = {(1 + header) & 0x3fff, (1 + header >> 14) & 0x3fff}
	return size, header >> 28 & 1 != 0, nil
}

// The bytes in hexadecimal, as `[52, 49]`.
@(private = "file")
webp_hex :: proc(bytes_: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for value, i in bytes_ {
		fmt.sbprintf(&b, "%s%x", ", " if i > 0 else "", value)
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

// Reads the header of the WebP `data`; `err` lives in temp memory.
@(private = "file")
webp_read_header :: proc(data: []u8) -> (header: Webp_Header, err: Maybe(string)) {
	RIFF :: "[52, 49, 46, 46]"
	r := Webp_Cursor {
		data = data,
	}
	riff, riff_size, _ := webp_cursor_chunk_header(&r) or_return
	if riff != "RIFF" {
		return {}, "Invalid Chunk header: " + RIFF
	}
	if fourcc := webp_cursor_bytes(&r, 4) or_return; string(fourcc) != "WEBP" {
		return {}, fmt.tprintf("Invalid WebP signature: %s", webp_hex(fourcc))
	}

	type, chunk_size, chunk_size_rounded := webp_cursor_chunk_header(&r) or_return
	start := r.position
	switch type {
	case "VP8 ":
		header.size = webp_cursor_vp8_size(&r) or_return
		header.chunks[.VP8] = support.Range(u64){start, start + chunk_size}
	case "VP8L":
		header.size, header.has_alpha = webp_cursor_vp8l_size(&r) or_return
		header.chunks[.VP8L] = support.Range(u64){start, start + chunk_size}
	case "VP8X":
		webp_read_extended_header(&header, &r, start + chunk_size_rounded, riff_size) or_return
	case:
		return {}, fmt.tprintf("Invalid Chunk header: %s", webp_hex(transmute([]u8)type))
	}
	return header, nil
}

// Reads the rest of a header that begins with a VP8X chunk, whose next chunk is
// at `position`.
@(private = "file")
webp_read_extended_header :: proc(
	header: ^Webp_Header,
	r: ^Webp_Cursor,
	position: u64,
	riff_size: u64,
) -> (
	err: Maybe(string),
) {
	flags := webp_cursor_uint(r, 1) or_return
	alpha := flags & 0b0001_0000 != 0
	exif_metadata := flags & 0b0000_1000 != 0
	xmp_metadata := flags & 0b0000_0100 != 0
	animation := flags & 0b0000_0010 != 0
	_ = webp_cursor_bytes(r, 3) or_return // Reserved.
	canvas_width := (webp_cursor_uint(r, 3) or_return) + 1
	canvas_height := (webp_cursor_uint(r, 3) or_return) + 1
	// product of canvas dimensions cannot be larger than u32 max
	if u64(canvas_width) * u64(canvas_height) > u64(max(u32)) {
		return "Image too large"
	}
	header.size = {canvas_width, canvas_height}

	position := position
	max_position := position + intrinsics.saturating_sub(riff_size, 12)
	r.position = position
	is_lossy := false
	chunks := &header.chunks
	for position < max_position {
		type, chunk_size, chunk_size_rounded, header_err := webp_cursor_chunk_header(r)
		if header_err != nil {
			break
		}
		range := support.Range(u64){position + 8, position + 8 + chunk_size}
		position += 8 + chunk_size_rounded

		chunk, known := webp_chunk_from_fourcc(type)
		if known && chunks[chunk] == nil {
			chunks[chunk] = range
		}
		if known && chunk == .ANMF {
			if chunk_size < 24 {
				return "Invalid chunk size"
			}
			r.position += 12
			_ = webp_cursor_uint(r, 4) or_return // The frame's duration.
			// The first frame's data tells whether the image is lossy.
			if !is_lossy {
				subchunk, _, _ := webp_cursor_chunk_header(r) or_return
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
		return WEBP_CHUNK_MISSING
	}

	if anim, ok := chunks[.ANIM].?; ok && animation {
		size := anim.end - anim.start
		if size > 6 {
			return "Invalid chunk size"
		}
		r.position = anim.start
		_ = webp_cursor_bytes(r, int(size)) or_return
		if size < 6 {
			return WEBP_UNEXPECTED_EOF
		}
	}

	// If the image is animated, the image data chunk will be inside the ANMF chunks.
	if anmf, ok := chunks[.ANMF].?; ok {
		at := anmf.start + 16
		r.position = at
		for _ in 0 ..< 2 {
			type, size, size_rounded := webp_cursor_chunk_header(r) or_return
			if chunk, known := webp_chunk_from_fourcc(type); known && chunks[chunk] == nil {
				chunks[chunk] = support.Range(u64){at + 8, at + 8 + size}
			}
			at += 8 + size_rounded
			if at + 8 > anmf.end {
				break
			}
		}
	}

	header.has_alpha = alpha
	header.animated = animation
	return nil
}

// A chunk's contents, as far as the file has them.
@(private = "file")
Webp_Chunk_Data :: struct {
	bytes: []u8, // Borrowed from the file.
	whole: bool,
}

@(private = "file")
webp_chunk_data :: proc(data: []u8, range: support.Range(u64)) -> Webp_Chunk_Data {
	length := u64(len(data))
	return {data[min(range.start, length):min(range.end, length)], range.end <= length}
}

// Decodes the image, or the first frame of several, into `rgba`, opaque if the
// image has no alpha.
@(private = "file")
webp_read_image :: proc(
	self: ^Webp_Header,
	data: []u8,
	rgba: []u8,
	allocator := context.allocator,
) -> (
	err: Maybe(string),
) {
	if self.animated {
		webp_read_frame(self, data, rgba, allocator) or_return
	} else if vp8l, ok := self.chunks[.VP8L].?; ok {
		webp_decode_bitstream(webp_chunk_data(data, vp8l), true, nil, self.size, rgba, allocator) or_return
	} else {
		vp8, has_vp8 := self.chunks[.VP8].?
		if !has_vp8 {
			return WEBP_CHUNK_MISSING
		}
		alpha: Maybe(Webp_Chunk_Data)
		if self.has_alpha {
			alph, has_alph := self.chunks[.ALPH].?
			if !has_alph {
				return WEBP_CHUNK_MISSING
			}
			alpha = webp_chunk_data(data, alph)
		}
		webp_decode_bitstream(webp_chunk_data(data, vp8), false, alpha, self.size, rgba, allocator) or_return
	}
	if !self.has_alpha {
		for i in 0 ..< len(rgba) / 4 {
			rgba[i * 4 + 3] = 0xff
		}
	}
	return nil
}

// Decodes the first frame of several onto a transparent canvas, `rgba`.
@(private = "file")
webp_read_frame :: proc(
	self: ^Webp_Header,
	data: []u8,
	rgba: []u8,
	allocator := context.allocator,
) -> (
	err: Maybe(string),
) {
	anmf, ok := self.chunks[.ANMF].?
	if !ok {
		return WEBP_CHUNK_MISSING
	}
	r := Webp_Cursor {
		data     = data,
		position = anmf.start,
	}
	anmf_size := anmf.end - anmf.start
	if anmf_size < 32 {
		return "Invalid Chunk header: [41, 4e, 4d, 46]"
	}
	frame_x := (webp_cursor_uint(&r, 3) or_return) * 2
	frame_y := (webp_cursor_uint(&r, 3) or_return) * 2
	frame_width := (webp_cursor_uint(&r, 3) or_return) + 1
	frame_height := (webp_cursor_uint(&r, 3) or_return) + 1
	if frame_width > 16384 || frame_height > 16384 {
		return "Image too large"
	}
	if frame_x + frame_width > self.size.width || frame_y + frame_height > self.size.height {
		return "Frame outside image"
	}
	_ = webp_cursor_uint(&r, 3) or_return // The frame's duration.
	frame_info := webp_cursor_uint(&r, 1) or_return
	use_alpha_blending := frame_info & 0b0000_0010 == 0

	type, chunk_size, chunk_size_rounded := webp_cursor_chunk_header(&r) or_return
	if chunk_size_rounded + 24 > anmf_size {
		return fmt.tprintf("Invalid Chunk header: %s", webp_hex(transmute([]u8)type))
	}
	bitstream := webp_chunk_data(data, {r.position, r.position + chunk_size})
	alpha: Maybe(Webp_Chunk_Data)
	switch type {
	case "VP8 ", "VP8L":
	case "ALPH":
		if chunk_size_rounded + 32 > anmf_size {
			return fmt.tprintf("Invalid Chunk header: %s", webp_hex(transmute([]u8)type))
		}
		alpha = bitstream
		r.position += chunk_size_rounded
		next_type, next_size, _ := webp_cursor_chunk_header(&r) or_return
		if chunk_size + next_size + 32 > anmf_size {
			return fmt.tprintf("Invalid Chunk header: %s", webp_hex(transmute([]u8)next_type))
		}
		bitstream = webp_chunk_data(data, {r.position, r.position + next_size})
	case:
		return fmt.tprintf("Invalid Chunk header: %s", webp_hex(transmute([]u8)type))
	}

	size := mln_style.Size{frame_width, frame_height}
	frame := make([]u8, int(mln_style.size_area(size)) * 4, allocator)
	defer delete(frame, allocator)
	webp_decode_bitstream(bitstream, type == "VP8L", alpha, size, frame, allocator) or_return

	// A lossy frame without alpha is opaque.
	blend := type != "VP8 " && use_alpha_blending
	for y in 0 ..< int(frame_height) {
		start := (int(frame_y) + y) * int(self.size.width) + int(frame_x)
		output := rgba[start * 4:][:int(frame_width) * 4]
		input := frame[y * int(frame_width) * 4:][:int(frame_width) * 4]
		copy(output, input)
		if !blend {
			continue
		}
		for x in 0 ..< int(frame_width) {
			// Blended over a transparent pixel, rounded as `image-webp` does.
			pixel := output[x * 4:][:4]
			a := u32(pixel[3])
			for &c in pixel[:3] {
				c = u8(u32(c) * a * ((1 << 24) / a) >> 24) if a != 0 else 0
			}
		}
	}
	return nil
}

// Decodes one image of `size`, the contents of a VP8L or a VP8 chunk and, if
// it has any, of its ALPH chunk, into `rgba`. The platform gets it as a file
// of its own, whose sizes are right whatever the file around it says.
@(private = "file")
webp_decode_bitstream :: proc(
	bitstream: Webp_Chunk_Data,
	lossless: bool,
	alpha: Maybe(Webp_Chunk_Data),
	size: mln_style.Size,
	rgba: []u8,
	allocator := context.allocator,
) -> (
	err: Maybe(string),
) {
	r := Webp_Cursor {
		data = bitstream.bytes,
	}
	stated: mln_style.Size
	if lossless {
		stated, _ = webp_cursor_vp8l_size(&r) or_return
	} else {
		stated = webp_cursor_vp8_size(&r) or_return
	}
	if stated != size {
		return WEBP_INCONSISTENT_SIZES
	}
	alpha_data, has_alpha := alpha.?
	if !bitstream.whole || has_alpha && !alpha_data.whole {
		// ImageIO would decode a part of the image.
		return "Corrupt bitstream"
	}

	append_uint :: proc(file: ^[dynamic]u8, value: u32, count: uint) {
		for i in 0 ..< count {
			append(file, u8(value >> (i * 8)))
		}
	}
	append_chunk :: proc(file: ^[dynamic]u8, type: string, body: []u8) {
		append(file, type)
		append_uint(file, u32(len(body)), 4)
		append(file, ..body)
		if len(body) % 2 != 0 {
			append(file, 0)
		}
	}
	file := make([dynamic]u8, 0, 48 + len(bitstream.bytes) + len(alpha_data.bytes), allocator)
	defer delete(file)
	append(&file, "RIFF\x00\x00\x00\x00WEBP")
	if has_alpha {
		append(&file, "VP8X\x0a\x00\x00\x00\x10\x00\x00\x00")
		append_uint(&file, size.width - 1, 3)
		append_uint(&file, size.height - 1, 3)
		append_chunk(&file, "ALPH", alpha_data.bytes)
	}
	append_chunk(&file, "VP8L" if lossless else "VP8 ", bitstream.bytes)
	riff_size := u32(len(file) - 8)
	file[4], file[5], file[6], file[7] = u8(riff_size), u8(riff_size >> 8), u8(riff_size >> 16), u8(riff_size >> 24)
	return platform_decode_webp(file[:], size, rgba)
}
