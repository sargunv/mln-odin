package mln_third_party_image_webp

// One image of a file: its VP8 or VP8L data, and for VP8 the alpha beside it.
Bitstream :: struct {
	data:     []u8, // A VP8 or VP8L chunk's contents. Borrowed.
	alpha:    Maybe([]u8), // An ALPH chunk's contents. Borrowed.
	lossless: bool, // VP8L.
	width:    int, // As `data` states it, and the file around it.
	height:   int,
	// The file ends before the chunks do, whose contents are what it has.
	cut_off:  bool,
}

// Decodes the image into `rgba`, straight RGBA8 pixels, opaque if it has no
// alpha. `allocator` is for working memory, which is freed again.
Bitstream_Decode :: proc(self: Bitstream, rgba: []u8, allocator := context.allocator) -> Decoding_Error

// Decodes the image into `rgba`, whose length is that of its pixels.
decode_bitstream :: proc(self: Bitstream, rgba: []u8, allocator := context.allocator) -> Decoding_Error {
	pixel_count := self.width * self.height
	if len(rgba) != pixel_count * size_of(Pixel) {
		return IMAGE_TOO_LARGE
	}
	pixels := ([^]Pixel)(raw_data(rgba))[:pixel_count]
	if self.lossless {
		return lossless_decode(self.data, self.width, self.height, false, pixels, allocator)
	}
	frame := vp8_decode_frame(self.data, self.width, self.height, allocator) or_return
	defer vp8_frame_destroy(&frame, allocator)
	vp8_frame_fill_pixels(frame, pixels)
	if alpha, ok := self.alpha.?; ok {
		decode_alpha(alpha, self.width, self.height, pixels, allocator) or_return
	}
	return nil
}

@(private = "file")
Alpha_Filter :: enum u8 {
	None       = 0,
	Horizontal = 1,
	Vertical   = 2,
	Gradient   = 3,
}

// Decodes the contents of an ALPH chunk into the alpha of `pixels`.
@(private = "file")
decode_alpha :: proc(
	data: []u8,
	width, height: int,
	pixels: []Pixel,
	allocator := context.allocator,
) -> Decoding_Error {
	if len(data) == 0 {
		return UNEXPECTED_EOF
	}
	info, body := data[0], data[1:]
	if preprocessing := info >> 4 & 3; preprocessing > 1 {
		return "Alpha chunk preprocessing flag invalid"
	}
	filter := Alpha_Filter(info >> 2 & 3)
	switch info & 3 {
	case 0:
		if len(body) < len(pixels) {
			return UNEXPECTED_EOF
		}
		for &pixel, i in pixels {
			pixel.a = body[i]
		}
	case 1:
		// The alpha is the green of a lossless image.
		coded := make([]Pixel, len(pixels), allocator)
		defer delete(coded, allocator)
		lossless_decode(body, width, height, true, coded, allocator) or_return
		for &pixel, i in pixels {
			pixel.a = coded[i].g
		}
	case:
		return "Invalid compression method"
	}

	if filter == .None {
		return nil
	}
	// Each value is the difference from a prediction from the ones before it:
	// in the first row from the left, in the first column from above.
	for x in 1 ..< width {
		pixels[x].a += pixels[x - 1].a
	}
	for y in 1 ..< height {
		above := pixels[(y - 1) * width:][:width]
		row := pixels[y * width:][:width]
		row[0].a += above[0].a
		#partial switch filter {
		case .Horizontal:
			for x in 1 ..< width {
				row[x].a += row[x - 1].a
			}
		case .Vertical:
			for x in 1 ..< width {
				row[x].a += above[x].a
			}
		case .Gradient:
			for x in 1 ..< width {
				predicted := i16(row[x - 1].a) + i16(above[x].a) - i16(above[x - 1].a)
				row[x].a += u8(clamp(predicted, 0, 255))
			}
		}
	}
	return nil
}
