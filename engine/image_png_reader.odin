package mln_engine

import "core:compress"
import "core:compress/deflate"
import "core:fmt"
import "core:hash"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// This file reads the chunks and the filtered rows, as strictly as the `png`
// crate 0.18.1, and `core:compress/deflate` inflates. `core:image/png` can't
// stand in: it reads and writes a byte past its buffers for images of fewer
// than 8 bits per sample, matches a gray tRNS key against the wrong bytes, and
// refuses misplaced ancillary chunks. The pixels decode to straight RGBA8:
//   palette, gray < 8 bit, tRNS  -> expanded
//   16-bit channels              -> their high byte
//   gray                         -> RGB, done below
//   no alpha                     -> opaque alpha, done below
//
// No gamma, sRGB or ICC profile conversion applies. Interlaced images are
// deinterlaced.

// Decodes a PNG to premultiplied RGBA8, up to 64 MiB of pixels. Returns
// memory from `allocator`; free it with `mln_style.bitmap_image_destroy`.
decode_png :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	straight := decode_png_straight(data, allocator) or_return
	return premultiply(straight), nil
}

// Returns memory from `allocator`; free it with
// `mln_style.bitmap_image_destroy`.
@(private)
decode_png_straight :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	image: mln_style.Unassociated_Image,
	err: mln_style.Error,
) {
	SIGNATURE :: "\x89PNG\r\n\x1a\n"
	if !strings.has_prefix(string(data), SIGNATURE) {
		return {}, mln_style.error_invalid_argument("invalid PNG: no PNG signature")
	}

	invalid :: proc(e: Maybe(string)) -> mln_style.Error {
		text, ok := e.?
		return mln_style.error_invalid_argumentf("invalid PNG: %s", text) if ok else nil
	}

	reader := Png_Reader {
		data     = data,
		position = len(SIGNATURE),
	}
	invalid(png_reader_read_info(&reader)) or_return

	size := mln_style.Size{reader.info.width, reader.info.height}

	// Each pixel decodes to at most four bytes, so the frame fits at the
	// front of the RGBA image, which then widens its pixels in place.
	pixels := rgba_buffer(size, "PNG", allocator) or_return
	if frame_err := invalid(png_reader_next_frame(&reader, pixels[:], allocator)); frame_err != nil {
		delete(pixels)
		return {}, frame_err
	}

	switch png_info_output_samples(&reader.info) {
	case 1:
		// png_set_gray_to_rgb + png_set_add_alpha(0xff)
		expand_to_rgba(1, pixels[:], proc(g: [1]u8) -> [4]u8 {return {g[0], g[0], g[0], 0xff}})
	case 2:
		// png_set_gray_to_rgb
		expand_to_rgba(2, pixels[:], proc(ga: [2]u8) -> [4]u8 {return {ga[0], ga[0], ga[0], ga[1]}})
	case 3:
		// png_set_add_alpha(0xff)
		expand_to_rgba(3, pixels[:], proc(rgb: [3]u8) -> [4]u8 {return {rgb[0], rgb[1], rgb[2], 0xff}})
	}

	return {size = size, data = pixels}, nil
}

// Reading the chunks. An error is the text that the `png` crate gives it, in
// temp memory.

// The values are those that IHDR stores.
@(private = "file")
Png_Color_Type :: enum u8 {
	Grayscale       = 0,
	Rgb             = 2,
	Indexed         = 3,
	Grayscale_Alpha = 4,
	Rgba            = 6,
}

// What the chunks before the image data say.
@(private = "file")
Png_Info :: struct {
	width, height: u32,
	bit_depth:     int, // Bits per sample: 1, 2, 4, 8 or 16.
	color_type:    Png_Color_Type,
	interlaced:    bool,
	palette:       []u8, // Borrowed from the PNG; nil for none.
	trns:          []u8, // Borrowed from the PNG; nil for none.
}

@(private = "file")
Png_Reader :: struct {
	data:      []u8, // The PNG. Borrowed: valid until the decode returns.
	position:  int,
	info:      Png_Info,
	have_info: bool,
	have_cicp: bool,
	sequence:  Maybe(u32), // The last fcTL chunk's sequence number.
	data_err:  Maybe(string), // What is wrong with the image data's chunks.
}

@(private = "file")
Png_Chunk :: struct {
	type: string,
	body: []u8,
}

@(private = "file")
PNG_UNEXPECTED_EOF :: "unexpected end of file"
@(private = "file")
PNG_INVALID_DATA :: "invalid data"

@(private = "file")
png_u32 :: proc(bytes_: []u8) -> u32 {
	return u32(bytes_[0]) << 24 | u32(bytes_[1]) << 16 | u32(bytes_[2]) << 8 | u32(bytes_[3])
}

// Whether an unknown or broken chunk of `type` makes the PNG undecodable.
@(private = "file")
png_is_critical :: proc(type: string) -> bool {
	return type[0] & 32 == 0
}

// A chunk's type as the errors name it.
@(private = "file")
png_chunk_type_text :: proc(type: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "ChunkType { type: ")
	for i in 0 ..< 4 {
		// Each byte is a Latin-1 character.
		support.write_rust_escape_debug_rune(&b, rune(type[i]))
	}
	fmt.sbprintf(
		&b,
		", critical: %v, private: %v, reserved: %v, safecopy: %v }}",
		png_is_critical(type),
		type[1] & 32 != 0,
		type[2] & 32 != 0,
		type[3] & 32 != 0,
	)
	return strings.to_string(b)
}

// The length and the type of the chunk at `position`, which stays there.
@(private = "file")
png_reader_peek_chunk :: proc(self: ^Png_Reader) -> (length: u32, type: string, err: Maybe(string)) {
	rest := self.data[self.position:]
	if len(rest) < 8 {
		return 0, "", PNG_UNEXPECTED_EOF
	}
	return png_u32(rest), string(rest[4:8]), nil
}

// Takes the chunk at `position`. A critical chunk with a wrong checksum is an
// error; `intact` is false for another one, which is to be ignored.
@(private = "file")
png_reader_take_chunk :: proc(self: ^Png_Reader) -> (chunk: Png_Chunk, intact: bool, err: Maybe(string)) {
	length, type := png_reader_peek_chunk(self) or_return
	rest := self.data[self.position + 8:]
	if u64(len(rest)) < u64(length) + 4 {
		return {}, false, PNG_UNEXPECTED_EOF
	}
	body := rest[:length]
	expected := png_u32(rest[length:])
	sum := hash.crc32(self.data[self.position + 4:][:4 + int(length)])
	if sum != expected && png_is_critical(type) {
		return {}, false, fmt.tprintf("CRC error: expected 0x%x have 0x%x while decoding %s chunk.", expected, sum, png_chunk_type_text(type))
	}
	self.position += 12 + int(length)
	return {type, body}, sum == expected, nil
}

// Reads the chunks up to the image data.
@(private = "file")
png_reader_read_info :: proc(self: ^Png_Reader) -> (err: Maybe(string)) {
	for {
		length, type := png_reader_peek_chunk(self) or_return
		if !self.have_info && type != "IHDR" {
			return fmt.tprintf("%s chunk appeared before IHDR chunk", png_chunk_type_text(type))
		}
		// Whether a chunk of the type may have this length.
		allowed := true
		switch type {
		case "IDAT":
			// The most bytes of a row.
			LIMIT :: 64 * 1024 * 1024
			if int(self.info.width) * png_info_output_samples(&self.info) > LIMIT {
				return "limits are exceeded"
			}
			return nil
		case "fdAT":
			return fmt.tprintf("Unexpected restart of %s chunk sequence", png_chunk_type_text(type))
		case "IHDR":
			allowed = length == 13
		case "PLTE":
			allowed = 3 <= length && length <= 768
		case "IEND":
			allowed = length == 0
		case "fcTL":
			allowed = length == 26
		case:
			if png_is_critical(type) {
				return fmt.tprintf("Unrecognized critical chunk: %s", png_chunk_type_text(type))
			}
		}
		if !allowed {
			return fmt.tprintf("Chunk length wrong: %s", png_chunk_type_text(type))
		}

		chunk, intact := png_reader_take_chunk(self) or_return
		if !intact {
			continue
		}
		switch chunk.type {
		case "IHDR":
			png_reader_parse_ihdr(self, chunk) or_return
		case "PLTE":
			if self.info.palette != nil {
				return fmt.tprintf("Chunk %s must appear at most once.", png_chunk_type_text(chunk.type))
			}
			self.info.palette = chunk.body
		case "tRNS":
			png_reader_parse_trns(self, chunk)
		case "cICP":
			png_reader_parse_cicp(self, chunk) or_return
		case "fcTL":
			png_reader_parse_fctl(self, chunk) or_return
		case "IEND":
			return "IDAT or fdAT chunk is missing."
		}
	}
}

@(private = "file")
png_reader_parse_ihdr :: proc(self: ^Png_Reader, chunk: Png_Chunk) -> (err: Maybe(string)) {
	if self.have_info {
		return fmt.tprintf("Chunk %s must appear at most once.", png_chunk_type_text(chunk.type))
	}
	body := chunk.body
	width, height := png_u32(body), png_u32(body[4:])
	if width == 0 || height == 0 {
		return "Invalid image dimensions"
	}
	bit_depth := body[8]
	depth_name: string
	switch bit_depth {
	case 1:
		depth_name = "One"
	case 2:
		depth_name = "Two"
	case 4:
		depth_name = "Four"
	case 8:
		depth_name = "Eight"
	case 16:
		depth_name = "Sixteen"
	case:
		return fmt.tprintf("Invalid bit depth %d.", bit_depth)
	}
	color_type := Png_Color_Type(body[9])
	color_name: string
	valid := bit_depth >= 8
	#partial switch color_type {
	case .Grayscale:
		color_name = "Grayscale"
		valid = true
	case .Rgb:
		color_name = "Rgb"
	case .Indexed:
		color_name = "Indexed"
		valid = bit_depth <= 8
	case .Grayscale_Alpha:
		color_name = "GrayscaleAlpha"
	case .Rgba:
		color_name = "Rgba"
	case:
		return fmt.tprintf("Invalid color type %d.", body[9])
	}
	if !valid {
		return fmt.tprintf("Invalid color/depth combination in header: %s/%s", color_name, depth_name)
	}
	if body[10] != 0 {
		return fmt.tprintf("Unknown compression method %d.", body[10])
	}
	if body[11] != 0 {
		return fmt.tprintf("Unknown filter method %d.", body[11])
	}
	if body[12] > 1 {
		return fmt.tprintf("Unknown interlace method %d.", body[12])
	}
	self.info = {
		width      = width,
		height     = height,
		bit_depth  = int(bit_depth),
		color_type = color_type,
		interlaced = body[12] == 1,
	}
	self.have_info = true
	return nil
}

// A tRNS chunk that doesn't fit the image is ignored.
@(private = "file")
png_reader_parse_trns :: proc(self: ^Png_Reader, chunk: Png_Chunk) {
	info := &self.info
	if len(chunk.body) < 1 || len(chunk.body) > 256 || info.trns != nil {
		return
	}
	#partial switch info.color_type {
	case .Grayscale:
		if len(chunk.body) >= 2 {
			info.trns = chunk.body
		}
	case .Rgb:
		if len(chunk.body) >= 6 {
			info.trns = chunk.body
		}
	case .Indexed:
		if info.palette != nil {
			info.trns = chunk.body
		}
	}
}

// Nothing here uses the chunk, but one with a bad value is an error.
@(private = "file")
png_reader_parse_cicp :: proc(self: ^Png_Reader, chunk: Png_Chunk) -> (err: Maybe(string)) {
	if len(chunk.body) != 4 || self.have_cicp || self.info.palette != nil {
		return nil
	}
	matrix_coefficients, is_video_full_range_image := chunk.body[2], chunk.body[3]
	if is_video_full_range_image > 1 || matrix_coefficients != 0 {
		return PNG_INVALID_DATA
	}
	self.have_cicp = true
	return nil
}

// The first frame of an animation is the image itself, so its frame must be
// the image's.
@(private = "file")
png_reader_parse_fctl :: proc(self: ^Png_Reader, chunk: Png_Chunk) -> (err: Maybe(string)) {
	body := chunk.body
	present := png_u32(body)
	expected := u32(0)
	if last, ok := self.sequence.?; ok {
		expected = last + 1
	}
	if present != expected {
		return fmt.tprintf("Sequence is not in order, expected #%d got #%d.", expected, present)
	}
	self.sequence = present
	width, height := png_u32(body[4:]), png_u32(body[8:])
	x_offset, y_offset := png_u32(body[12:]), png_u32(body[16:])
	if body[24] > 2 {
		return fmt.tprintf("Invalid dispose op %d.", body[24])
	}
	if body[25] > 1 {
		return fmt.tprintf("Invalid blend op %d.", body[25])
	}
	if width == 0 || height == 0 {
		return "Invalid image dimensions"
	}
	if x_offset != 0 || y_offset != 0 || width != self.info.width || height != self.info.height {
		return "Sub frame is out-of-bounds."
	}
	return nil
}

// The samples of a pixel as stored: 1 to 4.
@(private = "file")
png_info_samples :: proc(self: ^Png_Info) -> int {
	switch self.color_type {
	case .Grayscale, .Indexed:
		return 1
	case .Grayscale_Alpha:
		return 2
	case .Rgb:
		return 3
	case .Rgba:
		return 4
	}
	return 0
}

// The 8-bit samples of a pixel that `png_reader_next_frame` writes: gray, gray
// and alpha, RGB or RGBA.
@(private = "file")
png_info_output_samples :: proc(self: ^Png_Info) -> int {
	samples := 3 if self.color_type == .Indexed else png_info_samples(self)
	return samples + 1 if self.trns != nil else samples
}

// The bytes of a stored row of `width` pixels, without its filter type.
@(private = "file")
png_info_row_bytes :: proc(self: ^Png_Info, width: int) -> int {
	return (width * png_info_samples(self) * self.bit_depth + 7) / 8
}

@(private = "file")
Png_Pass :: struct {
	x0, y0, dx, dy: int,
}

// Adam7's seven passes over an interlaced image.
@(private = "file")
PNG_PASSES :: [7]Png_Pass {
	{0, 0, 8, 8},
	{4, 0, 8, 8},
	{0, 4, 4, 8},
	{2, 0, 4, 4},
	{0, 2, 2, 4},
	{1, 0, 2, 2},
	{0, 1, 1, 2},
}

// Decodes the image into the front of `out`, `png_info_output_samples` bytes
// per pixel.
@(private = "file")
png_reader_next_frame :: proc(self: ^Png_Reader, out: []u8, allocator := context.allocator) -> (err: Maybe(string)) {
	info := &self.info
	width, height := int(info.width), int(info.height)

	passes := PNG_PASSES
	used := passes[:]
	if !info.interlaced {
		passes[0] = {0, 0, 1, 1}
		used = passes[:1]
	}
	// The size of the filtered rows, and of the longest.
	frame_bytes, longest_row := 0, 0
	for pass in used {
		columns, rows := png_pass_size(pass, width, height)
		if columns > 0 {
			row_bytes := png_info_row_bytes(info, columns)
			frame_bytes += (1 + row_bytes) * rows
			longest_row = max(longest_row, 1 + row_bytes)
		}
	}

	rows_: Png_Rows
	png_rows_init(&rows_, self, frame_bytes, allocator)
	defer png_rows_destroy(&rows_)

	palette := png_info_rgba_palette(info)
	pixel_bytes := max(png_info_samples(info) * info.bit_depth / 8, 1)
	samples := png_info_output_samples(info)
	// The row and the one before it, each behind its filter's byte.
	buffer := make([]u8, 2 * longest_row, allocator)
	defer delete(buffer, allocator)
	current, before := buffer[:longest_row], buffer[longest_row:]
	for pass in used {
		columns, rows := png_pass_size(pass, width, height)
		if columns == 0 {
			continue
		}
		row_bytes := png_info_row_bytes(info, columns)
		previous: []u8
		for y in 0 ..< rows {
			// What stops the image data early, unless its rows end before.
			png_rows_next(&rows_, current[:1 + row_bytes]) or_return
			row := current[1:][:row_bytes]
			png_unfilter(current[0], pixel_bytes, previous, row) or_return
			if info.color_type == .Indexed && info.palette == nil {
				return "Missing palette of indexed image."
			}
			line := out[(pass.y0 + y * pass.dy) * width * samples:][:width * samples]
			png_info_expand_row(info, &palette, row, line[pass.x0 * samples:], columns, pass.dx * samples)
			previous = row
			current, before = before, current
		}
	}

	// An error in the image data's chunks fails the image even where its rows
	// were complete before.
	return self.data_err
}

// The columns and rows of a `width` by `height` image in `pass`.
@(private = "file")
png_pass_size :: proc(pass: Png_Pass, width, height: int) -> (columns, rows: int) {
	return support.div_ceil(max(width - pass.x0, 0), pass.dx), support.div_ceil(max(height - pass.y0, 0), pass.dy)
}

// The filtered rows of an image's data, inflated as they are read. It must not
// move once it is made.
@(private = "file")
Png_Rows :: struct {
	reader:   ^Png_Reader, // Borrowed.
	joined:   [dynamic]u8, // Owned.
	stream:   []u8, // Borrowed: the image data, or `joined`.
	input:    compress.Context, // Reads `stream`.
	inflated: deflate.Reader, // Owned.
	err:      deflate.Error, // Why `inflated` ended.
}

// Takes the image data's chunks and the next chunk's length and type, whose
// error goes to `data_err`. `self`'s rows have `frame_bytes` together. Free it
// with `png_rows_destroy`.
@(private = "file")
png_rows_init :: proc(self: ^Png_Rows, reader: ^Png_Reader, frame_bytes: int, allocator := context.allocator) {
	self^ = {
		reader = reader,
		joined = make([dynamic]u8, allocator),
	}
	// Consecutive IDAT chunks hold one stream, joined in `joined` when there
	// are several.
	chunks := 0
	for {
		length, type, header_err := png_reader_peek_chunk(reader)
		if header_err != nil {
			reader.data_err = header_err
			break
		}
		if type != "IDAT" {
			break
		}
		// A chunk's data counts before its checksum is checked.
		body := reader.data[reader.position + 8:]
		body = body[:min(u64(length), u64(len(body)))]
		if chunks == 0 {
			self.stream = body
		} else {
			if chunks == 1 {
				append(&self.joined, ..self.stream)
			}
			append(&self.joined, ..body)
			self.stream = self.joined[:]
		}
		chunks += 1
		if _, _, reader.data_err = png_reader_take_chunk(reader); reader.data_err != nil {
			break
		}
	}

	// Data past the pixels is ignored, as is the stream's checksum. The limit
	// leaves room for a stored block, the longest piece that inflates whole or
	// not at all, that the last pixel is in the middle of.
	PIECE_MAX :: 0xffff
	self.input = compress.init_context_from_slice(&self.stream)
	self.err = deflate.reader_init(
		&self.inflated,
		&self.input,
		.Zlib,
		options = {max_output_size = frame_bytes + PIECE_MAX},
		allocator = allocator,
	)
}

@(private = "file")
png_rows_destroy :: proc(self: ^Png_Rows) {
	deflate.reader_destroy(&self.inflated)
	delete(self.joined)
	self^ = {}
}

// Reads the next row and its filter into `row`, or fails with what ends the
// image data before the row does.
@(private = "file")
png_rows_next :: proc(self: ^Png_Rows, row: []u8) -> (err: Maybe(string)) {
	for read := 0; read < len(row) && self.err == nil; {
		n: int
		n, self.err = deflate.reader_read(&self.inflated, row[read:])
		read += n
		if read == len(row) {
			return nil
		}
	}

	NO_MORE_IMAGE_DATA :: "IDAT or fDAT chunk does not have enough data for image."
	data_err := self.reader.data_err
	reason: string
	#partial switch e in self.err {
	case compress.Deflate_Error:
		switch e {
		case .None:
		case .Huffman_Bad_Sizes:
			reason = "InvalidHlit"
		case .Huffman_Bad_Code_Lengths:
			reason = "BadCodeLengthHuffmanTree"
		case .Bad_Distance:
			reason = "DistanceTooFarBack"
		case .Bad_Huffman_Code:
			reason = "InvalidLiteralLengthCode"
		case .Len_Nlen_Mismatch:
			reason = "InvalidUncompressedBlockLength"
		case .BType_3:
			reason = "InvalidBlockType"
		}
	case compress.ZLIB_Error:
		reason = "BadZlibHeader"
	case compress.General_Error:
		#partial switch e {
		case .Unknown_Compression_Method:
			reason = "BadZlibHeader"
		case .Checksum_Failed:
		// The whole stream inflated.
		case:
			if data_err != nil {
				return data_err
			}
			reason = "InsufficientInput"
		}
	}
	if reason == "" {
		return data_err if data_err != nil else NO_MORE_IMAGE_DATA
	}
	return fmt.tprintf("Corrupt deflate stream. %s", reason)
}

// Undoes `filter` on `row`, whose pixels have `pixel_bytes` bytes (1 for
// several pixels in a byte). `previous` is the unfiltered row before it, or
// nil in the first row of a pass, which stands for zeros.
@(private = "file")
png_unfilter :: proc(filter: u8, pixel_bytes: int, previous, row: []u8) -> (err: Maybe(string)) {
	switch filter {
	case 0:
	case 1:
		for i in pixel_bytes ..< len(row) {
			row[i] += row[i - pixel_bytes]
		}
	case 2:
		for up, i in previous {
			row[i] += up
		}
	case 3:
		for &value, i in row {
			left := u16(row[i - pixel_bytes]) if i >= pixel_bytes else 0
			up := u16(previous[i]) if previous != nil else 0
			value += u8((left + up) / 2)
		}
	case 4:
		for &value, i in row {
			left := i16(row[i - pixel_bytes]) if i >= pixel_bytes else 0
			up, up_left: i16
			if previous != nil {
				up = i16(previous[i])
				up_left = i16(previous[i - pixel_bytes]) if i >= pixel_bytes else 0
			}
			to_left, to_up, to_up_left := abs(up - up_left), abs(left - up_left), abs(left + up - 2 * up_left)
			switch {
			case to_left <= to_up && to_left <= to_up_left:
				value += u8(left)
			case to_up <= to_up_left:
				value += u8(up)
			case:
				value += u8(up_left)
			}
		}
	case:
		return fmt.tprintf("Unknown filter method %d.", filter)
	}
	return nil
}

// The colors of a palette image: a color past the palette is opaque black.
@(private = "file")
png_info_rgba_palette :: proc(self: ^Png_Info) -> [256][4]u8 {
	palette: [256][4]u8
	for &color in palette {
		color[3] = 0xff
	}
	if self.color_type != .Indexed {
		return palette
	}
	count := len(self.palette) / 3
	for i in 0 ..< count {
		color := self.palette[i * 3:][:3]
		palette[i] = {color[0], color[1], color[2], 0xff}
	}
	// More alphas than colors are ignored.
	if len(self.trns) <= count {
		for alpha, i in self.trns {
			palette[i][3] = alpha
		}
	}
	return palette
}

// Writes the `columns` pixels of the unfiltered `row` to `out`, one every
// `step` bytes, as `png_info_output_samples` 8-bit samples.
@(private = "file")
png_info_expand_row :: proc(self: ^Png_Info, palette: ^[256][4]u8, row, out: []u8, columns, step: int) {
	samples := png_info_samples(self)
	bit_depth := uint(self.bit_depth)
	switch {
	case self.color_type == .Indexed || bit_depth < 8:
		// One sample per pixel.
		output_samples := png_info_output_samples(self)
		mask := u8(int(1) << bit_depth - 1)
		for x in 0 ..< columns {
			bit := uint(x) * bit_depth
			value := row[bit / 8] >> (8 - bit_depth - bit % 8) & mask
			pixel := out[x * step:][:output_samples]
			if self.color_type == .Indexed {
				color := palette[value]
				copy(pixel, color[:])
			} else {
				pixel[0] = value * (255 / mask)
				if self.trns != nil {
					pixel[1] = 0 if value == self.trns[1] else 0xff
				}
			}
		}
	case bit_depth == 8 && self.trns == nil && step == samples:
		copy(out, row[:columns * samples])
	case bit_depth == 8:
		for x in 0 ..< columns {
			pixel, stored := out[x * step:], row[x * samples:][:samples]
			copy(pixel, stored)
			if self.trns != nil {
				matches := true
				for value, i in stored {
					// The low byte of the 16-bit key.
					matches &= value == self.trns[i * 2 + 1]
				}
				pixel[samples] = 0 if matches else 0xff
			}
		}
	case:
		for x in 0 ..< columns {
			pixel, stored := out[x * step:], row[x * samples * 2:][:samples * 2]
			for i in 0 ..< samples {
				pixel[i] = stored[i * 2]
			}
			if self.trns != nil {
				pixel[samples] = 0 if string(stored) == string(self.trns) else 0xff
			}
		}
	}
}
