package mln_engine

import "core:bytes"
import "core:fmt"
import "core:image/jpeg"
import "core:slice"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// `core:image/jpeg` decodes, and this file makes RGB of every color space the
// reader accepts:
//   grayscale    -> the gray, replicated
//   YCbCr, RGB   -> RGB
//   CMYK, YCCK   -> RGB, as R = C' * K' / 255 (and so on for G and B) of the
//                   inverted CMYK that Adobe's JPEGs store, YCCK's C', M'
//                   and Y' the complements of its YCC's RGB
//
// The reader is strict: truncated data and stray bytes or markers fail rather
// than decode to a partial image. `core:image/jpeg` is not, so `Jpeg_Reader`
// below, which reads markers as zune-jpeg 0.5.15 does, checks the file first
// and hands on only what the decoder needs.

// Returns memory from `allocator`; free it with
// `mln_style.bitmap_image_destroy`.
@(private)
decode_jpeg :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	// JPEG pixels are always opaque (alpha = 255), so straight and premultiplied match.
	straight := decode_jpeg_straight(data, allocator) or_return
	return {size = straight.size, data = straight.data}, nil
}

// Returns memory from `allocator`; free it with
// `mln_style.bitmap_image_destroy`.
@(private)
decode_jpeg_straight :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	image: mln_style.Unassociated_Image,
	err: mln_style.Error,
) {
	invalid :: proc(e: Maybe(string)) -> mln_style.Error {
		text, ok := e.?
		return mln_style.error_invalid_argumentf("invalid JPEG: %s", text) if ok else nil
	}

	reader := Jpeg_Reader {
		data        = data,
		stream      = make([dynamic]u8, allocator),
		color_space = .Y_Cb_Cr,
	}
	defer delete(reader.stream)
	invalid(jpeg_reader_decode_headers(&reader)) or_return
	invalid(jpeg_reader_read_scans(&reader)) or_return

	decoded, decode_err := jpeg.load_from_bytes(reader.stream[:], {}, allocator)
	defer jpeg.destroy(decoded)
	if decode_err != nil {
		return {}, invalid(fmt.tprintf("Error in decoding MCU. Reason %v", decode_err))
	}
	pixels := decoded.pixels[:]
	width, height := reader.width, reader.height
	channels := 4 if reader.component_count == 4 else 3
	// The decoder keeps the size and the channels of the headers read here.
	if len(pixels) != width * height * channels {
		return {}, invalid("Error in decoding MCU. Reason Invalid_Output")
	}

	// The headers' limits cap both dimensions far below max(u32).
	image = mln_style.bitmap_image_make(mln_style.Unassociated, {u32(width), u32(height)}, allocator)
	switch {
	case channels == 3:
		for i in 0 ..< width * height {
			src := pixels[i * 3:][:3]
			dst := image.data[i * 4:][:4]
			dst[0], dst[1], dst[2], dst[3] = src[0], src[1], src[2], 0xff
		}
	case reader.color_space == .Y_Cb_Cr:
		// Four components of which the fourth is ignored, which the decoder
		// takes for YCCK.
		for i in 0 ..< width * height {
			src := pixels[i * 4:][:4]
			dst := image.data[i * 4:][:4]
			dst[0], dst[1], dst[2], dst[3] = 255 - src[0], 255 - src[1], 255 - src[2], 0xff
		}
	case:
		for i in 0 ..< width * height {
			src := pixels[i * 4:][:4]
			dst := image.data[i * 4:][:4]
			key := src[3]
			dst[0], dst[1], dst[2] = blinn_8x8(src[0], key), blinn_8x8(src[1], key), blinn_8x8(src[2], key)
			dst[3] = 0xff
		}
	}
	return image, nil
}

// `a * b / 255`, rounded.
@(private = "file")
blinn_8x8 :: proc(a, b: u8) -> u8 {
	t := u32(a) * u32(b) + 128
	return u8((t + (t >> 8)) >> 8)
}

// Reading the markers, as zune-jpeg does in its strict mode. An error is the
// text that zune-jpeg gives it, in temp memory.

// The color space of a JPEG's data.
@(private = "file")
Jpeg_Color_Space :: enum u8 {
	Luma,
	Y_Cb_Cr,
	Rgb,
	Cmyk,
	Ycck,
}

@(private = "file", rodata)
jpeg_color_space_components := [Jpeg_Color_Space]int {
	.Luma    = 1,
	.Y_Cb_Cr = 3,
	.Rgb     = 3,
	.Cmyk    = 4,
	.Ycck    = 4,
}

@(private = "file")
Jpeg_Component :: struct {
	id:          u8,
	h, v:        int, // The sampling factors, 1 to 4.
	quant_table: int, // 0 to 3.
	dc_table:    int, // Unchecked: 0 to 15.
	ac_table:    int, // Unchecked: 0 to 15.
}

@(private = "file")
Jpeg_Huffman_Table :: struct {
	defined: bool,
	counts:  [17]u8, // The number of codes of each length.
	symbols: [256]u8,
}

@(private = "file")
Jpeg_Reader :: struct {
	data:             []u8, // The JPEG. Borrowed: valid until the decode returns.
	position:         int, // May pass the end, as a cursor may.
	// What `core:image/jpeg` decodes: the frame, its tables and its scans, and
	// an Adobe segment that names the color space.
	stream:           [dynamic]u8, // Owned.
	width, height:    int,
	seen_sof:         bool,
	progressive:      bool,
	mjpeg:            bool, // A frame of an AVI, which may leave out its Huffman tables.
	color_space:      Jpeg_Color_Space,
	components:       [4]Jpeg_Component,
	component_count:  int,
	quant_defined:    [4]bool,
	dc_tables:        [4]Jpeg_Huffman_Table,
	ac_tables:        [4]Jpeg_Huffman_Table,
	restart_interval: int,
	// The last scan's header.
	scan:             [4]int, // Indices of `components`.
	scan_count:       int,
	spec_start:       int,
	spec_end:         int,
	succ_high:        int,
	succ_low:         int,
}

@(private = "file")
JPEG_SOF0 :: 0xc0
@(private = "file")
JPEG_SOF2 :: 0xc2
@(private = "file")
JPEG_DHT :: 0xc4
@(private = "file")
JPEG_DAC :: 0xcc
@(private = "file")
JPEG_RST0 :: 0xd0
@(private = "file")
JPEG_RST7 :: 0xd7
@(private = "file")
JPEG_SOI :: 0xd8
@(private = "file")
JPEG_EOI :: 0xd9
@(private = "file")
JPEG_SOS :: 0xda
@(private = "file")
JPEG_DQT :: 0xdb
@(private = "file")
JPEG_DNL :: 0xdc
@(private = "file")
JPEG_DRI :: 0xdd
@(private = "file")
JPEG_APP0 :: 0xe0
@(private = "file")
JPEG_COM :: 0xfe

// An error whose text is shown quoted.
@(private = "file")
jpeg_format_errorf :: proc(format: string, args: ..any) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_debug_str(&b, fmt.tprintf(format, ..args))
	return strings.to_string(b)
}

@(private = "file")
JPEG_EXHAUSTED_DATA :: "Exhausted data in the image"

// What zune-jpeg allows by default.
@(private = "file")
JPEG_MAX_DIMENSION :: 1 << 14
@(private = "file")
JPEG_MAX_SCANS :: 100

// `marker` as the errors name it.
@(private = "file")
jpeg_marker_text :: proc(marker: u8) -> string {
	switch marker {
	case JPEG_COM:
		return "COM"
	case JPEG_SOF0 ..= JPEG_SOF2:
		return fmt.tprintf("SOF(%d)", marker - JPEG_SOF0)
	case JPEG_DHT:
		return "DHT"
	case JPEG_DAC:
		return "DAC"
	case JPEG_RST0 ..= JPEG_RST7:
		return fmt.tprintf("RST(%d)", marker - JPEG_RST0)
	case JPEG_SOI:
		return "SOI"
	case JPEG_EOI:
		return "EOI"
	case JPEG_SOS:
		return "SOS"
	case JPEG_DQT:
		return "DQT"
	case JPEG_DNL:
		return "DNL"
	case JPEG_DRI:
		return "DRI"
	}
	if jpeg_is_app(marker) {
		return fmt.tprintf("APP(%d)", marker - JPEG_APP0)
	}
	return fmt.tprintf("UNKNOWN(%d)", marker)
}

// The application segments that have a name; the others are unknown markers.
@(private = "file")
jpeg_is_app :: proc(marker: u8) -> bool {
	switch marker {
	case JPEG_APP0 ..= JPEG_APP0 + 2, JPEG_APP0 + 13, JPEG_APP0 + 14:
		return true
	}
	return false
}

@(private = "file")
jpeg_is_known :: proc(marker: u8) -> bool {
	switch marker {
	case JPEG_SOF0 ..= JPEG_SOF2, JPEG_DHT, JPEG_DAC, JPEG_RST0 ..= JPEG_DRI, JPEG_COM:
		return true
	}
	return jpeg_is_app(marker)
}

@(private = "file")
jpeg_reader_bytes :: proc(self: ^Jpeg_Reader, count: int) -> (bytes_: []u8, err: Maybe(string)) {
	rest := self.data[min(self.position, len(self.data)):]
	if len(rest) < count {
		return nil, fmt.tprintf("I/O errors Not enough bytes, expected %d but found %d\n", count, len(rest))
	}
	self.position += count
	return rest[:count], nil
}

@(private = "file")
jpeg_reader_u8 :: proc(self: ^Jpeg_Reader) -> (value: u8, err: Maybe(string)) {
	bytes_ := jpeg_reader_bytes(self, 1) or_return
	return bytes_[0], nil
}

@(private = "file")
jpeg_reader_u16 :: proc(self: ^Jpeg_Reader) -> (value: int, err: Maybe(string)) {
	bytes_ := jpeg_reader_bytes(self, 2) or_return
	return int(bytes_[0]) << 8 | int(bytes_[1]), nil
}

// Reads the segments up to the first scan's header.
@(private = "file")
jpeg_reader_decode_headers :: proc(self: ^Jpeg_Reader) -> (err: Maybe(string)) {
	// First two bytes should be jpeg soi marker
	magic_bytes := jpeg_reader_u16(self) or_return
	if magic_bytes != 0xffd8 {
		return fmt.tprintf("Error parsing image. Illegal start bytes:%X", magic_bytes)
	}
	last_byte := u8(0)
	bytes_before_marker := 0
	for {
		m := jpeg_reader_u8(self) or_return
		// Some images have fill bytes (0xFF) or byte stuffing (0) before their
		// markers.
		if (m == 0xff || m == 0) && last_byte == 0xff {
			for m == 0xff || m == 0 {
				last_byte = m
				m = jpeg_reader_u8(self) or_return
			}
		}
		// Last byte should be 0xFF to confirm existence of a marker since markers look
		// like OxFF(some marker data)
		if last_byte == 0xff {
			if bytes_before_marker > 3 {
				return jpeg_format_errorf("[strict-mode]: Extra bytes between headers")
			}
			bytes_before_marker = 0

			jpeg_reader_parse_marker(self, m) or_return

			// What follows the start of scan is the image data.
			if m == JPEG_SOS {
				// Some encoders name the components of an RGB image so.
				c := &self.components
				if self.component_count == 3 && c[0].id == 'R' && c[1].id == 'G' && c[2].id == 'B' {
					self.color_space = .Rgb
				}
				return nil
			}
		}
		last_byte = m
		bytes_before_marker += 1
	}
}

// Reads the segment that follows `marker`, and hands on the frame, the tables
// and the restart interval.
@(private = "file")
jpeg_reader_parse_marker :: proc(self: ^Jpeg_Reader, marker: u8) -> (err: Maybe(string)) {
	start := self.position
	switch marker {
	case JPEG_SOF0 ..= JPEG_SOF2:
		if marker == JPEG_SOF2 {
			self.progressive = true
		}
		jpeg_reader_parse_start_of_frame(self) or_return
	case JPEG_APP0:
		length := jpeg_reader_u16(self) or_return
		if length < 2 {
			return jpeg_format_errorf("Found a marker with invalid length:%d\n", length)
		}
		if length > 5 {
			name := jpeg_reader_bytes(self, 5) or_return
			if string(name) == "AVI1\x00" {
				self.mjpeg = true
			}
			length -= 5
		}
		self.position += max(length - 2, 0)
		return nil
	case JPEG_APP0 + 14:
		return jpeg_reader_parse_app14(self)
	case JPEG_DQT:
		jpeg_reader_parse_dqt(self) or_return
	case JPEG_DHT:
		jpeg_reader_parse_huffman(self) or_return
	case JPEG_SOS:
		// `jpeg_reader_read_scans` hands it on.
		return jpeg_reader_parse_sos(self)
	case JPEG_EOI:
		return jpeg_format_errorf("Premature End of image")
	case JPEG_DAC, JPEG_DNL:
		return jpeg_format_errorf(
			"Parsing of the following header `%s` is not supported,cannot continue",
			jpeg_marker_text(marker),
		)
	case JPEG_DRI:
		length := jpeg_reader_u16(self) or_return
		if length != 4 {
			return jpeg_format_errorf("Bad DRI length, Corrupt JPEG")
		}
		self.restart_interval = jpeg_reader_u16(self) or_return
	case:
		// The metadata of the application segments has no use here.
		length := jpeg_reader_u16(self) or_return
		if length < 2 {
			switch marker {
			case JPEG_APP0 + 1:
				return jpeg_format_errorf("Too small app1 length")
			case JPEG_APP0 + 2:
				return jpeg_format_errorf("Too small app2 segment")
			case JPEG_APP0 + 13:
				return jpeg_format_errorf("Too small APP13 length")
			}
			return jpeg_format_errorf("Found a marker with invalid length:%d\n", length)
		}
		self.position += length - 2
		return nil
	}
	append(&self.stream, 0xff, marker)
	append(&self.stream, ..self.data[start:self.position])
	return nil
}

// Adobe's segment, which names the color space.
@(private = "file")
jpeg_reader_parse_app14 :: proc(self: ^Jpeg_Reader) -> (err: Maybe(string)) {
	length := jpeg_reader_u16(self) or_return
	if length < 2 {
		return jpeg_format_errorf("Too small APP14 length")
	}
	start := self.position
	name := jpeg_reader_bytes(self, 5) or_return
	if string(name) == "Adobe" {
		if length < 14 {
			return jpeg_format_errorf("Too short of a length for App14 segment")
		}
		// The rest of the name, the version and the flags.
		self.position = start + 11
		transform := jpeg_reader_u8(self) or_return
		switch transform {
		case 0:
			self.color_space = .Cmyk
		case 1:
			self.color_space = .Y_Cb_Cr
		case 2:
			self.color_space = .Ycck
		case:
			return jpeg_format_errorf("Unknown Adobe colorspace %d", transform)
		}
	}
	self.position = start + length - 2
	return nil
}

@(private = "file")
jpeg_reader_parse_huffman :: proc(self: ^Jpeg_Reader) -> (err: Maybe(string)) {
	length := jpeg_reader_u16(self) or_return
	if length < 2 {
		return jpeg_format_errorf("Invalid Huffman length in image")
	}
	length -= 2
	for length > 16 {
		ht_info := jpeg_reader_u8(self) or_return
		// Whether the table is DC or AC type.
		dc_or_ac := ht_info >> 4
		index := int(ht_info & 0xf)
		if index >= len(self.dc_tables) {
			return jpeg_huffman_errorf("Invalid DHT index %d, expected between 0 and 3", index)
		}
		if dc_or_ac > 1 {
			return jpeg_huffman_errorf("Invalid DHT position %d, should be 0 or 1", dc_or_ac)
		}
		counts := jpeg_reader_bytes(self, 16) or_return
		length -= 1 + 16
		symbols_sum := 0
		for count in counts {
			symbols_sum += int(count)
		}
		if symbols_sum > 256 {
			return jpeg_format_errorf("Encountered Huffman table with excessive length in DHT")
		}
		if symbols_sum > length {
			return jpeg_huffman_errorf(
				"Excessive Huffman table of length %d found when header length is %d",
				symbols_sum,
				length,
			)
		}
		length -= symbols_sum
		symbols := jpeg_reader_bytes(self, symbols_sum) or_return
		table := &self.dc_tables[index] if dc_or_ac == 0 else &self.ac_tables[index]
		if !jpeg_huffman_table_init(table, counts, symbols, dc_or_ac == 0) {
			return jpeg_huffman_errorf("Bad Huffman Table")
		}
	}
	if length > 0 {
		return jpeg_format_errorf("Bogus Huffman table definition")
	}
	return nil
}

@(private = "file")
jpeg_huffman_errorf :: proc(format: string, args: ..any) -> string {
	return fmt.tprintf("Error decoding huffman values: %s", fmt.tprintf(format, ..args))
}

// Makes the table; false for codes or symbols that no JPEG may have.
@(private = "file")
jpeg_huffman_table_init :: proc(self: ^Jpeg_Huffman_Table, counts, symbols: []u8, is_dc: bool) -> bool {
	self^ = {}
	copy(self.counts[1:], counts)
	copy(self.symbols[:], symbols)
	code := 0
	for count, length in self.counts {
		code = code << 1 + int(count)
		// No code is allowed to be all ones.
		if count != 0 && code >= 1 << uint(length) {
			return false
		}
	}
	if is_dc {
		for symbol in symbols {
			if symbol > 15 {
				return false
			}
		}
	}
	self.defined = true
	return true
}

@(private = "file")
jpeg_reader_parse_dqt :: proc(self: ^Jpeg_Reader) -> (err: Maybe(string)) {
	dqt_errorf :: proc(format: string, args: ..any) -> string {
		return fmt.tprintf("Error parsing DQT segment. Reason:%s", fmt.tprintf(format, ..args))
	}
	length := jpeg_reader_u16(self) or_return
	if length < 2 {
		return jpeg_format_errorf("Invalid DQT length. Length should be greater than 2")
	}
	length -= 2
	// A single DQT header may have multiple QT's
	for length > 0 {
		qt_info := jpeg_reader_u8(self) or_return
		// 0 = 8 bit otherwise 16 bit dqt
		precision := int(qt_info >> 4)
		position := int(qt_info & 0xf)
		size := 64 * (precision + 1)
		if size + 1 > length {
			return dqt_errorf(
				"Invalid QT table bytes left :%d. Too small to construct a valid qt table which should be %d long",
				length,
				size + 1,
			)
		}
		if precision > 1 {
			return dqt_errorf("Expected QT precision value of either 0 or 1, found %d", precision)
		}
		for _ in 0 ..< size / (precision + 1) {
			_ = jpeg_reader_bytes(self, precision + 1) or_return
		}
		length -= size + 1
		if position >= len(self.quant_defined) {
			return dqt_errorf("Too large table position for QT :%d, expected between 0 and 3", position)
		}
		self.quant_defined[position] = true
	}
	return nil
}

@(private = "file")
jpeg_sof_errorf :: proc(format: string, args: ..any) -> string {
	return fmt.tprintf("Error parsing SOF segment. Reason:%s", fmt.tprintf(format, ..args))
}

@(private = "file")
jpeg_reader_parse_start_of_frame :: proc(self: ^Jpeg_Reader) -> (err: Maybe(string)) {
	if self.seen_sof {
		return jpeg_sof_errorf("Two Start of Frame Markers")
	}
	length := jpeg_reader_u16(self) or_return
	precision := jpeg_reader_u8(self) or_return
	if precision != 8 {
		return jpeg_sof_errorf(
			"The library can only parse 8-bit images, the image has %d bits of precision",
			precision,
		)
	}
	height := jpeg_reader_u16(self) or_return
	width := jpeg_reader_u16(self) or_return
	if width > JPEG_MAX_DIMENSION {
		return jpeg_format_errorf(
			"Image width %d greater than width limit %d. If use `set_limits` if you want to support huge images",
			width,
			JPEG_MAX_DIMENSION,
		)
	}
	if height > JPEG_MAX_DIMENSION {
		return jpeg_format_errorf(
			"Image height %d greater than height limit %d. If use `set_limits` if you want to support huge images",
			height,
			JPEG_MAX_DIMENSION,
		)
	}
	if width == 0 || height == 0 {
		return "Image width or height is set to zero, cannot continue"
	}
	count := int(jpeg_reader_u8(self) or_return)
	if count == 0 {
		return jpeg_sof_errorf("Number of components cannot be zero.")
	}
	expected := 8 + 3 * count
	if length != expected {
		return jpeg_sof_errorf("Length of start of frame differs from expected %d,value is %d", expected, length)
	}
	if count == 1 {
		self.color_space = .Luma
	}
	if count == 4 && self.color_space == .Y_Cb_Cr {
		// https://entropymine.wordpress.com/2018/10/22/how-is-a-jpeg-images-color-type-determined/
		self.color_space = .Cmyk
	}
	for i in 0 ..< count {
		bytes_ := jpeg_reader_bytes(self, 3) or_return
		if i >= len(self.components) {
			return jpeg_format_errorf("Unknown component id found,%d, expected value between 1 and 4", i)
		}
		h, v, quant := int(bytes_[1] >> 4), int(bytes_[1] & 0xf), int(bytes_[2])
		if h > 4 {
			return jpeg_format_errorf("Bogus Horizontal Sampling Factor %d", h)
		}
		if v > 4 {
			return jpeg_format_errorf("Bogus Vertical Sampling Factor %d", v)
		}
		if quant >= len(self.quant_defined) {
			return jpeg_format_errorf("Too large quantization number :%d, expected value between 0 and 4", quant)
		}
		if h == 0 || h == 3 {
			return jpeg_format_errorf("Horizontal sample is not a power of two(%d) cannot decode", h)
		}
		if v == 0 {
			return jpeg_format_errorf("Vertical sample is zero")
		}
		self.components[i] = {
			id          = bytes_[0],
			h           = h,
			v           = v,
			quant_table = quant,
		}
	}
	self.width, self.height = width, height
	self.component_count = count
	self.seen_sof = true
	return nil
}

@(private = "file")
jpeg_reader_parse_sos :: proc(self: ^Jpeg_Reader) -> (err: Maybe(string)) {
	sos_errorf :: proc(format: string, args: ..any) -> string {
		return fmt.tprintf("Error parsing SOS Segment. Reason:%s", fmt.tprintf(format, ..args))
	}
	length := jpeg_reader_u16(self) or_return
	count := int(jpeg_reader_u8(self) or_return)
	if length != 6 + 2 * count {
		return sos_errorf("Bad SOS length %d,corrupt jpeg", length)
	}
	if count < 1 || count > len(self.scan) {
		return sos_errorf("Invalid number of components in start of scan %d, expected in range 1..5", count)
	}
	if self.component_count == 0 {
		return jpeg_format_errorf("Error decoding SOF Marker, Number of components cannot be zero.")
	}
	self.scan_count = count
	components := self.components[:self.component_count]
	ids: [4]u8
	for i in 0 ..< count {
		id := jpeg_reader_u8(self) or_return
		if slice.contains(ids[:i], id) {
			return jpeg_sof_errorf("Duplicate ID %d seen twice in the same component", id)
		}
		ids[i] = id
		tables := jpeg_reader_u8(self) or_return
		j := 0
		for j < len(components) && components[j].id != id {
			j += 1
		}
		if j == len(components) {
			b := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&b, "Invalid component id %d, expected one one of [", id)
			for c, k in components {
				fmt.sbprintf(&b, "%s%d", ", " if k > 0 else "", c.id)
			}
			strings.write_byte(&b, ']')
			return jpeg_sof_errorf("%s", strings.to_string(b))
		}
		components[j].dc_table = int(tables >> 4)
		components[j].ac_table = int(tables & 0xf)
		self.scan[i] = j
	}
	// The spectral selection and the bit positions of a progressive scan.
	self.spec_start = int(jpeg_reader_u8(self) or_return)
	self.spec_end = int(jpeg_reader_u8(self) or_return)
	bit_approx := jpeg_reader_u8(self) or_return
	self.succ_high = int(bit_approx >> 4)
	if self.spec_end > 63 {
		return sos_errorf("Invalid Se parameter %d, range should be 0-63", self.spec_end)
	}
	if self.spec_start > 63 {
		return sos_errorf("Invalid Ss parameter %d, range should be 0-63", self.spec_start)
	}
	if self.succ_high > 13 {
		// The text gives the Al of the scan before, not this one's Ah.
		return sos_errorf("Invalid Ah parameter %d, range should be 0-13", self.succ_low)
	}
	self.succ_low = int(bit_approx & 0xf)
	if self.succ_low > 13 {
		return sos_errorf("Invalid Al parameter %d, range should be 0-13", self.succ_low)
	}
	return nil
}

// Checks the components' tables and count, and adds the Huffman tables that an
// AVI's frame may leave out.
@(private = "file")
jpeg_reader_setup_components :: proc(self: ^Jpeg_Reader) -> (err: Maybe(string)) {
	// Adobe's transform 0 is CMYK of four components and RGB of three.
	if self.component_count == 3 && self.color_space == .Cmyk {
		self.color_space = .Rgb
	}
	names := [4]string{"Y", "Cb", "Cr", "Q"}
	for c, i in self.components[:self.component_count] {
		if !self.quant_defined[c.quant_table] {
			return fmt.tprintf("Error parsing DQT segment. Reason:No quantization table for component %s", names[i])
		}
	}
	if self.mjpeg {
		jpeg_reader_fill_default_mjpeg_tables(self)
	}
	expected := jpeg_color_space_components[self.color_space]
	if self.color_space == .Ycck && self.component_count == 3 {
		// Other decoders treat YCCK of three components as YCbCr, too.
		self.color_space = .Y_Cb_Cr
	} else if expected > self.component_count {
		return jpeg_format_errorf("Expected %d number of components but found %d", expected, self.component_count)
	}
	return nil
}

// A sequential image's first scan needs the tables of all the components.
@(private = "file")
jpeg_reader_check_tables :: proc(self: ^Jpeg_Reader) -> (err: Maybe(string)) {
	names := [4]string{"Y", "Cb", "Cr", "Q"}
	for c, i in self.components[:self.component_count] {
		if c.dc_table >= len(self.dc_tables) {
			return jpeg_huffman_errorf("No Huffman DC table for component %s ", names[i])
		}
		if !self.dc_tables[c.dc_table].defined {
			return jpeg_huffman_errorf("No DC table for component %s", names[i])
		}
		if c.ac_table >= len(self.ac_tables) {
			return jpeg_huffman_errorf("No Huffman AC table for component %s ", names[i])
		}
		if !self.ac_tables[c.ac_table].defined {
			return jpeg_huffman_errorf("No AC table for component %s", names[i])
		}
	}
	return nil
}

// Checks a progressive scan's header.
@(private = "file")
jpeg_reader_check_progressive_scan :: proc(self: ^Jpeg_Reader) -> (err: Maybe(string)) {
	colors := jpeg_color_space_components[self.color_space]
	if self.scan_count > colors {
		return jpeg_format_errorf(
			"Number of scans %d cannot be greater than number of components, %d",
			self.scan_count,
			colors,
		)
	}
	if self.scan_count == 1 {
		if self.spec_end != 0 && self.spec_start == 0 {
			return jpeg_format_errorf("Can't merge DC and AC corrupt jpeg")
		}
	} else if self.spec_end != 0 {
		return jpeg_huffman_errorf("Can't merge dc and AC corrupt jpeg")
	}
	return nil
}

// Checks the rest of the file, and makes `stream` a JPEG of what the decoder
// needs.
@(private = "file")
jpeg_reader_read_scans :: proc(self: ^Jpeg_Reader) -> (err: Maybe(string)) {
	jpeg_reader_setup_components(self) or_return
	if !self.progressive {
		jpeg_reader_check_tables(self) or_return
	}

	// The stream begins with an Adobe segment, as the decoder tells the color
	// spaces apart by other rules than this file.
	transform := u8(0)
	#partial switch self.color_space {
	case .Y_Cb_Cr:
		// The fourth component of YCbCr with four is ignored. The decoder has
		// no name for that: it gets YCCK.
		transform = 1 if self.component_count == 3 else 2
	case .Ycck:
		transform = 2
	}
	start := [?]u8{0xff, JPEG_SOI, 0xff, JPEG_APP0 + 14, 0, 14, 'A', 'd', 'o', 'b', 'e', 0, 100, 0, 0, 0, 0, transform}
	inject_at(&self.stream, 0, ..start[:])

	if self.progressive {
		jpeg_reader_read_progressive_scans(self) or_return
	} else {
		jpeg_reader_read_sequential_scans(self) or_return
	}
	append(&self.stream, 0xff, JPEG_EOI)
	return nil
}

// Hands on the last scan's header and its data, up to the next marker, which
// it returns; `found` is false when the file ends before one. `data` is the
// scan's data.
@(private = "file")
jpeg_reader_take_scan :: proc(self: ^Jpeg_Reader) -> (marker: u8, data: []u8, found: bool, err: Maybe(string)) {
	append(&self.stream, 0xff, JPEG_SOS)
	header := 6 + 2 * self.scan_count
	append(&self.stream, ..self.data[self.position - header:self.position])

	start := self.position
	end := len(self.data)
	scan: for i := start; i < len(self.data); {
		offset := bytes.index_byte(self.data[i:], 0xff)
		if offset < 0 {
			break
		}
		at := i + offset
		i = at + 1
		// 0xFF 0XFF(some images may be like that)
		for i < len(self.data) && self.data[i] == 0xff {
			i += 1
		}
		if i == len(self.data) {
			break
		}
		switch self.data[i] {
		case 0, JPEG_RST0 ..= JPEG_RST7:
			i += 1
		case:
			end = at
			marker = self.data[i]
			found = true
			break scan
		}
	}
	data = self.data[start:end]
	append(&self.stream, ..data)
	self.position = len(self.data)
	if found {
		if !jpeg_is_known(marker) {
			return 0, nil, false, jpeg_format_errorf("Unknown marker in bit stream")
		}
		for self.position = end; self.data[self.position] == 0xff; self.position += 1 {}
		self.position += 1
	}
	return
}

// The next marker, whatever comes before it.
@(private = "file")
jpeg_reader_next_marker :: proc(self: ^Jpeg_Reader) -> (marker: u8, err: Maybe(string)) {
	for self.position < len(self.data) {
		if (jpeg_reader_u8(self) or_return) != 0xff {
			continue
		}
		marker = jpeg_reader_u8(self) or_return
		for marker == 0xff {
			marker = jpeg_reader_u8(self) or_return
		}
		if marker != 0 {
			return marker, nil
		}
	}
	return 0, JPEG_EXHAUSTED_DATA
}

@(private = "file")
jpeg_reader_read_sequential_scans :: proc(self: ^Jpeg_Reader) -> (err: Maybe(string)) {
	// The most segments between two scans.
	MAX_INTER_SCAN_MARKERS :: 64
	// A first scan that has all the components is the whole image; scans after
	// it are ignored.
	all_components_in_first_scan := self.scan_count == self.component_count
	scans: for seen_scans := 1;; seen_scans += 1 {
		// Each scan costs a copy, so their number is limited.
		if seen_scans > JPEG_MAX_SCANS {
			return jpeg_format_errorf("Too many scans, exceeded limit of %d", JPEG_MAX_SCANS)
		}
		marker, data, found := jpeg_reader_take_scan(self) or_return
		if !found {
			// A file may leave out its end-of-image marker, but not a part of
			// its data.
			return nil if jpeg_reader_scan_is_complete(self, data) else JPEG_EXHAUSTED_DATA
		}
		switch {
		case marker == JPEG_EOI:
			return nil
		case marker == JPEG_SOS:
			jpeg_reader_parse_sos(self) or_return
			if all_components_in_first_scan {
				return nil
			}
			continue scans
		case jpeg_is_inter_scan(marker):
			// On to the next scan's header.
			jpeg_reader_parse_marker(self, marker) or_return
			for _ in 0 ..< MAX_INTER_SCAN_MARKERS {
				next := jpeg_reader_next_marker(self) or_return
				switch {
				case next == JPEG_SOS:
					jpeg_reader_parse_sos(self) or_return
					if all_components_in_first_scan {
						return nil
					}
					continue scans
				case next == JPEG_EOI:
					return nil
				case jpeg_is_inter_scan(next):
					jpeg_reader_parse_marker(self, next) or_return
				case:
					return jpeg_format_errorf(
						"Unexpected marker %s while scanning for SOS between scans",
						jpeg_marker_text(next),
					)
				}
			}
			return jpeg_format_errorf("Too many markers between scans (exceeded limit of 64)")
		}
		return jpeg_format_errorf("Marker %s found where not expected", jpeg_marker_text(marker))
	}
}

@(private = "file")
jpeg_is_inter_scan :: proc(marker: u8) -> bool {
	return marker == JPEG_DHT || marker == JPEG_DQT || marker == JPEG_DRI || marker == JPEG_COM || jpeg_is_app(marker)
}

@(private = "file")
jpeg_reader_read_progressive_scans :: proc(self: ^Jpeg_Reader) -> (err: Maybe(string)) {
	jpeg_reader_check_progressive_scan(self) or_return
	marker, _, found := jpeg_reader_take_scan(self) or_return
	if !found {
		return JPEG_EXHAUSTED_DATA
	}
	seen_scans := 1
	for marker != JPEG_EOI {
		switch marker {
		case JPEG_SOS:
			jpeg_reader_parse_sos(self) or_return
			jpeg_reader_check_progressive_scan(self) or_return
			marker, _, found = jpeg_reader_take_scan(self) or_return
			if !found {
				return JPEG_EXHAUSTED_DATA
			}
			seen_scans += 1
			if seen_scans > JPEG_MAX_SCANS {
				return jpeg_format_errorf("Too many scans, exceeded limit of %d", JPEG_MAX_SCANS)
			}
			continue
		case JPEG_RST0 ..= JPEG_RST7:
		case:
			jpeg_reader_parse_marker(self, marker) or_return
		}
		marker = jpeg_reader_next_marker(self) or_return
	}
	return nil
}

// Whether `data`, the last scan's, has all the blocks of a sequential image's
// scan.
@(private = "file")
jpeg_reader_scan_is_complete :: proc(self: ^Jpeg_Reader, data: []u8) -> bool {
	h_max, v_max := 1, 1
	for c in self.components[:self.component_count] {
		h_max, v_max = max(h_max, c.h), max(v_max, c.v)
	}
	scan := self.scan[:self.scan_count]
	columns := (self.width + 8 * h_max - 1) / (8 * h_max)
	rows := (self.height + 8 * v_max - 1) / (8 * v_max)
	if len(scan) == 1 {
		// The units of a scan of one component are its blocks.
		c := self.components[scan[0]]
		columns = (self.width * c.h + 8 * h_max - 1) / (8 * h_max)
		rows = (self.height * c.v + 8 * v_max - 1) / (8 * v_max)
	}
	bits := Jpeg_Bits {
		data = data,
	}
	for unit in 0 ..< columns * rows {
		if self.restart_interval > 0 && unit > 0 && unit % self.restart_interval == 0 {
			jpeg_bits_restart(&bits)
		}
		for index in scan {
			c := &self.components[index]
			if c.dc_table >= len(self.dc_tables) || c.ac_table >= len(self.ac_tables) {
				return false
			}
			dc, ac := &self.dc_tables[c.dc_table], &self.ac_tables[c.ac_table]
			for _ in 0 ..< (1 if len(scan) == 1 else c.h * c.v) {
				if !jpeg_bits_skip_block(&bits, dc, ac) {
					return false
				}
			}
		}
	}
	return true
}

// A scan's data, bit by bit. A marker, which can only be a restart's, stops it
// and reads as zeros.
@(private = "file")
Jpeg_Bits :: struct {
	data:     []u8, // Borrowed.
	position: int,
	bits:     u32,
	count:    uint, // The number of low bits of `bits` to read.
}

// The next `count` bits, 16 at most.
@(private = "file")
jpeg_bits_take :: proc(self: ^Jpeg_Bits, count: uint) -> (value: u32, ok: bool) {
	for self.count < count {
		if self.position >= len(self.data) {
			return 0, false
		}
		byte_ := self.data[self.position]
		if byte_ != 0xff {
			self.position += 1
		} else {
			next := self.position + 1
			for next < len(self.data) && self.data[next] == 0xff {
				next += 1
			}
			if next >= len(self.data) {
				return 0, false
			}
			if self.data[next] == 0 {
				self.position = next + 1
			} else {
				byte_ = 0
			}
		}
		self.bits = self.bits << 8 | u32(byte_)
		self.count += 8
	}
	self.count -= count
	return self.bits >> self.count & (1 << count - 1), true
}

// Goes on after the next restart marker.
@(private = "file")
jpeg_bits_restart :: proc(self: ^Jpeg_Bits) {
	self.bits, self.count = 0, 0
	for self.position < len(self.data) {
		at := self.position
		self.position += 1
		if self.data[at] == 0xff && at + 1 < len(self.data) {
			switch self.data[at + 1] {
			case JPEG_RST0 ..= JPEG_RST7:
				self.position = at + 2
				return
			}
		}
	}
}

@(private = "file")
jpeg_bits_take_symbol :: proc(self: ^Jpeg_Bits, table: ^Jpeg_Huffman_Table) -> (symbol: u8, ok: bool) {
	code, first, index := 0, 0, 0
	for count in table.counts[1:] {
		bit := jpeg_bits_take(self, 1) or_return
		code |= int(bit)
		if code - first < int(count) {
			return table.symbols[index + code - first], true
		}
		index += int(count)
		first = (first + int(count)) << 1
		code <<= 1
	}
	return 0, false
}

@(private = "file")
jpeg_bits_skip_block :: proc(self: ^Jpeg_Bits, dc, ac: ^Jpeg_Huffman_Table) -> (ok: bool) {
	size := jpeg_bits_take_symbol(self, dc) or_return
	_ = jpeg_bits_take(self, uint(size)) or_return
	for k := 1; k < 64; k += 1 {
		symbol := jpeg_bits_take_symbol(self, ac) or_return
		run, bits := int(symbol >> 4), uint(symbol & 0xf)
		if bits == 0 && run != 15 {
			break
		}
		k += run
		_ = jpeg_bits_take(self, bits) or_return
	}
	return true
}

// "Avery Lee, writing in the rec.video.desktop newsgroup in 2001, commented
// that "MJPEG, or at least the MJPEG in AVIs having the MJPG fourcc, is
// restricted JPEG with a fixed -- and *omitted* -- Huffman table."
// (https://www.loc.gov/preservation/digital/formats/fdd/fdd000063.shtml) The
// tables are those of Section K.3.3 of the JPEG specification.
@(private = "file")
jpeg_reader_fill_default_mjpeg_tables :: proc(self: ^Jpeg_Reader) {
	fill :: proc(self: ^Jpeg_Reader, class: u8, index: int, counts: [16]u8, symbols: string) {
		table := &self.dc_tables[index] if class == 0 else &self.ac_tables[index]
		if table.defined {
			return
		}
		counts, symbols := counts, transmute([]u8)symbols
		jpeg_huffman_table_init(table, counts[:], symbols, class == 0)
		append(&self.stream, 0xff, JPEG_DHT, 0, u8(2 + 17 + len(symbols)), class << 4 | u8(index))
		append(&self.stream, ..counts[:])
		append(&self.stream, ..symbols)
	}
	DC_SYMBOLS :: "\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b"
	// Table K.3
	fill(self, 0, 0, {0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0}, DC_SYMBOLS)
	// Table K.4
	fill(self, 0, 1, {0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0}, DC_SYMBOLS)
	// Table K.5
	fill(
		self,
		1,
		0,
		{0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d},
		"\x01\x02\x03\x00\x04\x11\x05\x12\x21\x31\x41\x06\x13\x51\x61\x07\x22\x71\x14\x32" +
		"\x81\x91\xa1\x08\x23\x42\xb1\xc1\x15\x52\xd1\xf0\x24\x33\x62\x72\x82\x09\x0a\x16" +
		"\x17\x18\x19\x1a\x25\x26\x27\x28\x29\x2a\x34\x35\x36\x37\x38\x39\x3a\x43\x44\x45" +
		"\x46\x47\x48\x49\x4a\x53\x54\x55\x56\x57\x58\x59\x5a\x63\x64\x65\x66\x67\x68\x69" +
		"\x6a\x73\x74\x75\x76\x77\x78\x79\x7a\x83\x84\x85\x86\x87\x88\x89\x8a\x92\x93\x94" +
		"\x95\x96\x97\x98\x99\x9a\xa2\xa3\xa4\xa5\xa6\xa7\xa8\xa9\xaa\xb2\xb3\xb4\xb5\xb6" +
		"\xb7\xb8\xb9\xba\xc2\xc3\xc4\xc5\xc6\xc7\xc8\xc9\xca\xd2\xd3\xd4\xd5\xd6\xd7\xd8" +
		"\xd9\xda\xe1\xe2\xe3\xe4\xe5\xe6\xe7\xe8\xe9\xea\xf1\xf2\xf3\xf4\xf5\xf6\xf7\xf8" +
		"\xf9\xfa",
	)
	// Table K.6
	fill(
		self,
		1,
		1,
		{0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77},
		"\x00\x01\x02\x03\x11\x04\x05\x21\x31\x06\x12\x41\x51\x07\x61\x71\x13\x22\x32\x81" +
		"\x08\x14\x42\x91\xa1\xb1\xc1\x09\x23\x33\x52\xf0\x15\x62\x72\xd1\x0a\x16\x24\x34" +
		"\xe1\x25\xf1\x17\x18\x19\x1a\x26\x27\x28\x29\x2a\x35\x36\x37\x38\x39\x3a\x43\x44" +
		"\x45\x46\x47\x48\x49\x4a\x53\x54\x55\x56\x57\x58\x59\x5a\x63\x64\x65\x66\x67\x68" +
		"\x69\x6a\x73\x74\x75\x76\x77\x78\x79\x7a\x82\x83\x84\x85\x86\x87\x88\x89\x8a\x92" +
		"\x93\x94\x95\x96\x97\x98\x99\x9a\xa2\xa3\xa4\xa5\xa6\xa7\xa8\xa9\xaa\xb2\xb3\xb4" +
		"\xb5\xb6\xb7\xb8\xb9\xba\xc2\xc3\xc4\xc5\xc6\xc7\xc8\xc9\xca\xd2\xd3\xd4\xd5\xd6" +
		"\xd7\xd8\xd9\xda\xe2\xe3\xe4\xe5\xe6\xe7\xe8\xe9\xea\xf2\xf3\xf4\xf5\xf6\xf7\xf8" +
		"\xf9\xfa",
	)
}
