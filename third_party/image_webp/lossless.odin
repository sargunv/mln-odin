package mln_third_party_image_webp

import "core:slice"

// Lossless images, VP8L:
// https://developers.google.com/speed/webp/docs/webp_lossless_bitstream_specification

@(private = "file")
Code_Role :: enum {
	Green, // Green values, lengths of copies and entries of the color cache.
	Red,
	Blue,
	Alpha,
	Distance,
}

// The number of a role's symbols, for `Green` without those of the color cache.
@(private = "file", rodata)
ALPHABET_SIZES := [Code_Role]int {
	.Green    = FIRST_CACHE_SYMBOL,
	.Red      = 256,
	.Blue     = 256,
	.Alpha    = 256,
	.Distance = 40,
}

@(private = "file")
FIRST_LENGTH_SYMBOL :: 256
@(private = "file")
FIRST_CACHE_SYMBOL :: 256 + 24

@(private = "file")
Code_Group :: struct {
	codes:    [Code_Role]Huffman_Code,
	// Every pixel that the group codes is `pixel`, which takes no bits.
	is_solid: bool,
	pixel:    Pixel,
}

// How the pixels of an image, or of the data of a transform, are coded.
@(private = "file")
Image_Codes :: struct {
	tables:      Huffman_Tables, // Owned.
	groups:      [dynamic]Code_Group, // Owned.
	// The group of each block of `1 << block_bits` pixels squared. Empty where
	// all pixels use the first group.
	block_group: [dynamic]u16, // Owned.
	block_bits:  uint,
	blocks_wide: int,
	cache:       []Pixel, // Colors by their hash, or empty. Owned.
	cache_bits:  uint,
}

@(private = "file")
image_codes_destroy :: proc(self: ^Image_Codes, allocator := context.allocator) {
	huffman_tables_destroy(&self.tables)
	delete(self.groups)
	delete(self.block_group)
	delete(self.cache, allocator)
	self^ = {}
}

@(private = "file")
Lossless_Decoder :: struct {
	reader:          Bit_Reader,
	transforms:      [4]Transform, // In the order of the stream. Owned.
	transform_count: int,
	width:           int,
	height:          int,
}

// Decodes the lossless image in `data`, whose size must be `width` and
// `height`, into `pixels`, one for each. The data in an ALPH chunk has no
// header, whose size is then `implicit_size`.
@(private)
lossless_decode :: proc(
	data: []u8,
	width, height: int,
	implicit_size: bool,
	pixels: []Pixel,
	allocator := context.allocator,
) -> Decoding_Error {
	self := Lossless_Decoder {
		reader = {data = data},
		width = width,
		height = height,
	}
	defer for &transform in self.transforms {
		delete(transform.data, allocator)
	}

	if !implicit_size {
		lossless_read_header(&self) or_return
	}

	coded_width := lossless_read_transforms(&self, allocator) or_return
	lossless_decode_image(&self, coded_width, height, true, pixels[:coded_width * height], allocator) or_return

	#reverse for transform in self.transforms[:self.transform_count] {
		transform_apply(transform, pixels, coded_width, height)
		if transform.kind == .Color_Indexing {
			coded_width = width
		}
	}
	return nil
}

@(private = "file")
lossless_read :: proc(self: ^Lossless_Decoder, count: uint) -> (value: int, err: Decoding_Error) {
	ok: bool
	value, ok = bit_reader_read(&self.reader, count)
	return value, nil if ok else CORRUPT_BITSTREAM
}

@(private = "file")
lossless_read_header :: proc(self: ^Lossless_Decoder) -> Decoding_Error {
	if signature := lossless_read(self, 8) or_return; signature != LOSSLESS_SIGNATURE {
		return invalid_signature(signature)
	}
	width := (lossless_read(self, 14) or_return) + 1
	height := (lossless_read(self, 14) or_return) + 1
	if width != self.width || height != self.height {
		return INCONSISTENT_SIZES
	}
	_ = lossless_read(self, 1) or_return // Whether the image has alpha.
	if version := lossless_read(self, 3) or_return; version != 0 {
		return invalid_version(version)
	}
	return nil
}

// Reads the transforms, and returns the width of the image that they are
// applied to.
@(private = "file")
lossless_read_transforms :: proc(
	self: ^Lossless_Decoder,
	allocator := context.allocator,
) -> (
	coded_width: int,
	err: Decoding_Error,
) {
	coded_width = self.width
	seen: bit_set[Transform_Kind]
	for (lossless_read(self, 1) or_return) == 1 {
		kind := Transform_Kind(lossless_read(self, 2) or_return)
		if kind in seen {
			return 0, "Invalid transform"
		}
		seen += {kind}
		// Stored at once, so that the decoder frees its data after an error.
		transform := &self.transforms[self.transform_count]
		self.transform_count += 1
		transform.kind = kind

		switch kind {
		case .Predictor, .Color:
			transform.block_bits = uint(lossless_read(self, 3) or_return) + 2
			blocks_wide := subsample_size(coded_width, transform.block_bits)
			blocks_high := subsample_size(self.height, transform.block_bits)
			transform.data = make([]Pixel, blocks_wide * blocks_high, allocator)
			lossless_decode_image(self, blocks_wide, blocks_high, false, transform.data, allocator) or_return
		case .Subtract_Green:
		case .Color_Indexing:
			color_count := (lossless_read(self, 8) or_return) + 1
			transform.data = make([]Pixel, color_count, allocator)
			lossless_decode_image(self, color_count, 1, false, transform.data, allocator) or_return
			// Each color is coded as the difference from the one before it.
			for i in 1 ..< color_count {
				transform.data[i] += transform.data[i - 1]
			}
			transform.block_bits = color_indexing_block_bits(color_count)
			coded_width = subsample_size(coded_width, transform.block_bits)
		}
	}
	return coded_width, nil
}

// Decodes an image of `width` and `height` into `pixels`: the picture itself,
// or the blocks of its transforms or codes, which aren't in blocks themselves.
@(private = "file")
lossless_decode_image :: proc(
	self: ^Lossless_Decoder,
	width, height: int,
	is_picture: bool,
	pixels: []Pixel,
	allocator := context.allocator,
) -> Decoding_Error {
	codes := Image_Codes {
		tables = {primary = make([dynamic]u16, allocator), secondary = make([dynamic]u16, allocator)},
		groups = make([dynamic]Code_Group, allocator),
		block_group = make([dynamic]u16, allocator),
	}
	defer image_codes_destroy(&codes, allocator)

	if (lossless_read(self, 1) or_return) == 1 {
		cache_bits := lossless_read(self, 4) or_return
		if cache_bits < 1 || cache_bits > 11 {
			return invalid_color_cache_bits(cache_bits)
		}
		codes.cache_bits = uint(cache_bits)
		codes.cache = make([]Pixel, 1 << codes.cache_bits, allocator)
	}

	group_count := 1
	if is_picture && (lossless_read(self, 1) or_return) == 1 {
		codes.block_bits = uint(lossless_read(self, 3) or_return) + 2
		codes.blocks_wide = subsample_size(width, codes.block_bits)
		blocks_high := subsample_size(height, codes.block_bits)
		blocks := make([]Pixel, codes.blocks_wide * blocks_high, allocator)
		defer delete(blocks, allocator)
		lossless_decode_image(self, codes.blocks_wide, blocks_high, false, blocks, allocator) or_return
		reserve(&codes.block_group, len(blocks))
		for block in blocks {
			group := u16(block.r) << 8 | u16(block.g)
			append(&codes.block_group, group)
			group_count = max(group_count, int(group) + 1)
		}
	}

	for _ in 0 ..< group_count {
		group: Code_Group
		for &code, role in group.codes {
			symbol_count := ALPHABET_SIZES[role]
			if role == .Green {
				symbol_count += len(codes.cache)
			}
			code = lossless_read_code(self, &codes.tables, symbol_count) or_return
		}
		green, red, blue, alpha := group.codes[.Green], group.codes[.Red], group.codes[.Blue], group.codes[.Alpha]
		if green.is_single &&
		   red.is_single &&
		   blue.is_single &&
		   alpha.is_single &&
		   green.symbol < FIRST_LENGTH_SYMBOL {
			group.is_solid = true
			group.pixel = {u8(red.symbol), u8(green.symbol), u8(blue.symbol), u8(alpha.symbol)}
		}
		append(&codes.groups, group)
	}

	return nil if lossless_decode_pixels(self, &codes, width, pixels) else CORRUPT_BITSTREAM
}

// Reads a code of `symbol_count` symbols.
@(private = "file")
lossless_read_code :: proc(
	self: ^Lossless_Decoder,
	tables: ^Huffman_Tables,
	symbol_count: int,
) -> (
	code: Huffman_Code,
	err: Decoding_Error,
) {
	INVALID_HUFFMAN_CODE :: "Invalid Huffman code"
	CODE_LENGTH_CODES :: 19
	MAX_SYMBOLS :: FIRST_CACHE_SYMBOL + 1 << 11
	@(static, rodata)
	code_length_order := [CODE_LENGTH_CODES]u8{17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}

	if is_simple := lossless_read(self, 1) or_return; is_simple == 1 {
		has_two := (lossless_read(self, 1) or_return) == 1
		has_8_bits := (lossless_read(self, 1) or_return) == 1
		zero := lossless_read(self, 8 if has_8_bits else 1) or_return
		if zero >= symbol_count {
			return {}, CORRUPT_BITSTREAM
		}
		if !has_two {
			return {is_single = true, symbol = u16(zero)}, nil
		}
		one := lossless_read(self, 8) or_return
		if one >= symbol_count {
			return {}, CORRUPT_BITSTREAM
		}
		return huffman_code_build_two(tables, u16(zero), u16(one)), nil
	}

	// The lengths of the symbols' codes are themselves in a code, the lengths
	// of whose codes come first.
	code_length_lengths: [CODE_LENGTH_CODES]u16
	length_code_count := 4 + (lossless_read(self, 4) or_return)
	for symbol in code_length_order[:length_code_count] {
		code_length_lengths[symbol] = u16(lossless_read(self, 3) or_return)
	}
	// Its table is dropped once the lengths are read.
	primary_before, secondary_before := len(tables.primary), len(tables.secondary)
	length_code, length_code_ok := huffman_code_build(tables, code_length_lengths[:])
	if !length_code_ok {
		return {}, INVALID_HUFFMAN_CODE
	}

	lengths_left := symbol_count
	if limited := lossless_read(self, 1) or_return; limited == 1 {
		bit_count := 2 + 2 * uint(lossless_read(self, 3) or_return)
		lengths_left = 2 + (lossless_read(self, bit_count) or_return)
		if lengths_left > symbol_count {
			return {}, CORRUPT_BITSTREAM
		}
	}

	code_lengths: [MAX_SYMBOLS]u16
	previous := u16(8)
	for symbol := 0; symbol < symbol_count && lengths_left > 0; lengths_left -= 1 {
		bit_reader_fill(&self.reader)
		length, length_ok := huffman_code_read(length_code, tables, &self.reader)
		if !length_ok {
			return {}, CORRUPT_BITSTREAM
		}
		if length < 16 {
			code_lengths[symbol] = length
			symbol += 1
			if length != 0 {
				previous = length
			}
			continue
		}
		repeated := u16(0)
		count: int
		switch length {
		case 16:
			repeated = previous
			count = 3 + (lossless_read(self, 2) or_return)
		case 17:
			count = 3 + (lossless_read(self, 3) or_return)
		case:
			count = 11 + (lossless_read(self, 7) or_return)
		}
		if symbol + count > symbol_count {
			return {}, CORRUPT_BITSTREAM
		}
		slice.fill(code_lengths[symbol:][:count], repeated)
		symbol += count
	}

	resize(&tables.primary, primary_before)
	resize(&tables.secondary, secondary_before)
	ok: bool
	code, ok = huffman_code_build(tables, code_lengths[:symbol_count])
	return code, nil if ok else INVALID_HUFFMAN_CODE
}

@(private = "file")
cache_index :: #force_inline proc(codes: ^Image_Codes, pixel: Pixel) -> u32 {
	argb := u32(pixel.a) << 24 | u32(pixel.r) << 16 | u32(pixel.g) << 8 | u32(pixel.b)
	return (argb * 0x1e35_a7bd) >> (32 - codes.cache_bits)
}

// Decodes the pixels of an image of `width`. Fails when the stream ends early
// or a copy leaves the image.
@(private = "file")
lossless_decode_pixels :: proc(
	self: ^Lossless_Decoder,
	codes: ^Image_Codes,
	width: int,
	pixels: []Pixel,
) -> (
	ok: bool,
) {
	// A copy that holds the position in the stream in registers.
	reader := self.reader
	defer self.reader = reader
	tables := &codes.tables
	has_cache := len(codes.cache) > 0

	group := &codes.groups[0]
	if group.is_solid && len(codes.block_group) == 0 {
		slice.fill(pixels, group.pixel)
		if has_cache {
			codes.cache[cache_index(codes, group.pixel)] = group.pixel
		}
		return true
	}

	block_end := 0 // Where the run of pixels that `group` codes ends.
	for index := 0; index < len(pixels); {
		bit_reader_fill(&reader)

		if index >= block_end {
			if len(codes.block_group) == 0 {
				block_end = len(pixels)
			} else {
				x, y := index % width, index / width
				group = &codes.groups[codes.block_group[(y >> codes.block_bits) * codes.blocks_wide + x >> codes.block_bits]]
				block_end = y * width + min((x >> codes.block_bits + 1) << codes.block_bits, width)
			}
			if group.is_solid {
				slice.fill(pixels[index:block_end], group.pixel)
				if has_cache {
					codes.cache[cache_index(codes, group.pixel)] = group.pixel
				}
				index = block_end
				continue
			}
		}

		symbol := huffman_code_read(group.codes[.Green], tables, &reader) or_return
		if symbol < FIRST_LENGTH_SYMBOL {
			red := huffman_code_read(group.codes[.Red], tables, &reader) or_return
			blue := huffman_code_read(group.codes[.Blue], tables, &reader) or_return
			if reader.count < 15 {
				bit_reader_fill(&reader)
			}
			alpha := huffman_code_read(group.codes[.Alpha], tables, &reader) or_return
			pixel := Pixel{u8(red), u8(symbol), u8(blue), u8(alpha)}
			pixels[index] = pixel
			if has_cache {
				codes.cache[cache_index(codes, pixel)] = pixel
			}
			index += 1
		} else if symbol < FIRST_CACHE_SYMBOL {
			length := read_copy_distance(&reader, symbol - FIRST_LENGTH_SYMBOL) or_return
			// A length and a distance may take 58 bits.
			bit_reader_fill(&reader)
			distance_symbol := huffman_code_read(group.codes[.Distance], tables, &reader) or_return
			distance := plane_code_to_distance(width, read_copy_distance(&reader, distance_symbol) or_return)
			if index < distance || len(pixels) - index < length {
				return false
			}

			source, target := pixels[index - distance:][:length], pixels[index:][:length]
			if distance >= length {
				copy(target, source)
			} else if distance == 1 {
				slice.fill(target, source[0])
			} else {
				// The copy repeats what it wrote.
				for pixel, i in source {
					target[i] = pixel
				}
			}
			// Repeating one pixel leaves the cache as it is.
			if has_cache && distance != 1 {
				for pixel in target {
					codes.cache[cache_index(codes, pixel)] = pixel
				}
			}
			index += length
		} else {
			// The alphabet has these symbols only where there is a cache.
			pixels[index] = codes.cache[symbol - FIRST_CACHE_SYMBOL]
			index += 1
			if index < block_end {
				next, length, short := huffman_code_peek(group.codes[.Green], tables, &reader)
				if short && next >= FIRST_CACHE_SYMBOL {
					bit_reader_consume(&reader, length) or_return
					pixels[index] = codes.cache[next - FIRST_CACHE_SYMBOL]
					index += 1
				}
			}
		}
	}
	return true
}

// Reads the rest of a length or a distance, which `prefix`, below 40, begins.
@(private = "file")
read_copy_distance :: #force_inline proc(reader: ^Bit_Reader, prefix: u16) -> (value: int, ok: bool) {
	if prefix < 4 {
		return int(prefix) + 1, true
	}
	extra_bits := uint(prefix - 2) >> 1
	offset := (2 + int(prefix & 1)) << extra_bits
	extra := int(reader.buffer & (1 << extra_bits - 1))
	return offset + extra + 1, bit_reader_consume(reader, extra_bits)
}

// The distance in pixels that a coded distance, 1 at least, stands for: the
// first 120 are places near the pixel in an image of `width`.
@(private = "file")
plane_code_to_distance :: proc(width: int, plane_code: int) -> int {
	if plane_code > len(DISTANCE_MAP) {
		return plane_code - len(DISTANCE_MAP)
	}
	offset := DISTANCE_MAP[plane_code - 1]
	return max(int(offset.x) + int(offset.y) * width, 1)
}

// How far to the left and above the pixel a coded distance points.
@(private = "file", rodata)
DISTANCE_MAP := [120][2]i8 {
	{0, 1},
	{1, 0},
	{1, 1},
	{-1, 1},
	{0, 2},
	{2, 0},
	{1, 2},
	{-1, 2},
	{2, 1},
	{-2, 1},
	{2, 2},
	{-2, 2},
	{0, 3},
	{3, 0},
	{1, 3},
	{-1, 3},
	{3, 1},
	{-3, 1},
	{2, 3},
	{-2, 3},
	{3, 2},
	{-3, 2},
	{0, 4},
	{4, 0},
	{1, 4},
	{-1, 4},
	{4, 1},
	{-4, 1},
	{3, 3},
	{-3, 3},
	{2, 4},
	{-2, 4},
	{4, 2},
	{-4, 2},
	{0, 5},
	{3, 4},
	{-3, 4},
	{4, 3},
	{-4, 3},
	{5, 0},
	{1, 5},
	{-1, 5},
	{5, 1},
	{-5, 1},
	{2, 5},
	{-2, 5},
	{5, 2},
	{-5, 2},
	{4, 4},
	{-4, 4},
	{3, 5},
	{-3, 5},
	{5, 3},
	{-5, 3},
	{0, 6},
	{6, 0},
	{1, 6},
	{-1, 6},
	{6, 1},
	{-6, 1},
	{2, 6},
	{-2, 6},
	{6, 2},
	{-6, 2},
	{4, 5},
	{-4, 5},
	{5, 4},
	{-5, 4},
	{3, 6},
	{-3, 6},
	{6, 3},
	{-6, 3},
	{0, 7},
	{7, 0},
	{1, 7},
	{-1, 7},
	{5, 5},
	{-5, 5},
	{7, 1},
	{-7, 1},
	{4, 6},
	{-4, 6},
	{6, 4},
	{-6, 4},
	{2, 7},
	{-2, 7},
	{7, 2},
	{-7, 2},
	{3, 7},
	{-3, 7},
	{7, 3},
	{-7, 3},
	{5, 6},
	{-5, 6},
	{6, 5},
	{-6, 5},
	{8, 0},
	{4, 7},
	{-4, 7},
	{7, 4},
	{-7, 4},
	{8, 1},
	{8, 2},
	{6, 6},
	{-6, 6},
	{8, 3},
	{5, 7},
	{-5, 7},
	{7, 5},
	{-7, 5},
	{8, 4},
	{6, 7},
	{-6, 7},
	{7, 6},
	{-7, 6},
	{8, 5},
	{7, 7},
	{-7, 7},
	{8, 6},
	{8, 7},
}
