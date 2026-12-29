package mln_third_party_read_fonts

// Embedded bitmap glyphs.
//
// A font stores its bitmaps in strikes, one per size. `Bitmap_Strikes`
// reads them from the first of `sbix`, `CBDT` and `EBDT` that a
// `Glyph_Source_Order` prefers. It selects a `Bitmap_Strike` for a size, and a
// strike returns a `Bitmap_Glyph`, whose metrics and placement glyph extents
// come from.
//
// Bitmaps are measured, never drawn: `Mask` and `Bgra` check and hold a table's
// data, and nothing here decodes the pixels.

import "base:intrinsics"
import "core:math"
import "mln:support"
import font_types "mln:third_party/font_types"

// A table that provides bitmaps.
Bitmap_Source :: enum u8 {
	// PNG bitmaps in `sbix`.
	Sbix,
	// Color bitmaps in `CBDT`.
	Cbdt,
	// Monochrome and grayscale bitmaps in `EBDT`.
	Ebdt,
}

glyph_source_from_bitmap_source :: proc(source: Bitmap_Source) -> Glyph_Source {
	switch source {
	case .Sbix:
		return .Sbix
	case .Cbdt:
		return .Cbdt
	case .Ebdt:
		return .Ebdt
	}
	return {}
}

// `err` is `source` if that source has no bitmaps, nil otherwise.
bitmap_source_try_from_glyph_source :: proc(source: Glyph_Source) -> (value: Bitmap_Source, err: Maybe(Glyph_Source)) {
	#partial switch source {
	case .Sbix:
		return .Sbix, nil
	case .Cbdt:
		return .Cbdt, nil
	case .Ebdt:
		return .Ebdt, nil
	case:
		return {}, source
	}
}

// The bitmap strikes of a font, read from a single table.
//
// Cheap to create and copy. It borrows tables that the font has already
// parsed.
Bitmap_Strikes :: struct {
	font: ^Font, // Borrowed: valid until the font is destroyed.
	kind: Bitmap_Kind,
}

// The tables the strikes are read from.
@(private = "file")
Bitmap_Kind :: union #no_nil {
	Bitmap_Kind_None,
	^Sbix, // Borrowed: valid until the font is destroyed.
	Bitmap_Kind_Cbdt,
	Bitmap_Kind_Ebdt,
}

@(private = "file")
Bitmap_Kind_None :: struct {}

@(private = "file")
Bitmap_Kind_Cbdt :: struct {
	cblc: ^Cblc, // Borrowed: valid until the font is destroyed.
	cbdt: ^Cbdt, // Borrowed: valid until the font is destroyed.
}

@(private = "file")
Bitmap_Kind_Ebdt :: struct {
	eblc: ^Eblc, // Borrowed: valid until the font is destroyed.
	ebdt: ^Ebdt, // Borrowed: valid until the font is destroyed.
}

@(private)
bitmap_strikes_make :: proc(font: ^Font, order: Glyph_Source_Order) -> Bitmap_Strikes {
	it := glyph_source_order_iter(order)
	for glyph_source in glyph_source_order_iter_next(&it) {
		source, err := bitmap_source_try_from_glyph_source(glyph_source)
		if err != nil {
			continue
		}
		switch source {
		case .Sbix:
			if sbix := font_sbix(font); sbix != nil {
				return {font, sbix}
			}
		case .Cbdt:
			if tables := font_cbdt(font); tables != nil {
				return {font, Bitmap_Kind_Cbdt{&tables.cblc, &tables.cbdt}}
			}
		case .Ebdt:
			if tables := font_ebdt(font); tables != nil {
				return {font, Bitmap_Kind_Ebdt{&tables.eblc, &tables.ebdt}}
			}
		}
	}
	return {font = font, kind = Bitmap_Kind_None{}}
}

// Returns the table that provides the bitmaps, or nil if the font has none
// of the requested sources.
bitmap_strikes_source :: proc(self: ^Bitmap_Strikes) -> Maybe(Bitmap_Source) {
	switch _ in self.kind {
	case Bitmap_Kind_None:
	case ^Sbix:
		return .Sbix
	case Bitmap_Kind_Cbdt:
		return .Cbdt
	case Bitmap_Kind_Ebdt:
		return .Ebdt
	}
	return nil
}

// Returns the number of strikes, or zero if there is no bitmap table.
bitmap_strikes_len :: proc(self: ^Bitmap_Strikes) -> u32 {
	switch kind in self.kind {
	case Bitmap_Kind_None:
	case ^Sbix:
		strikes := sbix_strikes(kind)
		return u32(array_of_offsets_len(&strikes))
	case Bitmap_Kind_Cbdt:
		return u32(len(cblc_bitmap_sizes(kind.cblc)))
	case Bitmap_Kind_Ebdt:
		return u32(len(eblc_bitmap_sizes(kind.eblc)))
	}
	return 0
}

// Returns `true` if there are no strikes.
bitmap_strikes_is_empty :: proc(self: ^Bitmap_Strikes) -> bool {
	return bitmap_strikes_len(self) == 0
}

// Returns the strike at `index`.
bitmap_strikes_get :: proc(self: ^Bitmap_Strikes, index: u32) -> (strike: Bitmap_Strike, ok: bool) {
	switch kind in self.kind {
	case Bitmap_Kind_None:
		return {}, false
	case ^Sbix:
		strikes := sbix_strikes(kind)
		sbix_strike, err := array_of_offsets_get(&strikes, int(index))
		if err != nil {
			return {}, false
		}
		strike.kind = Strike_Kind_Sbix{kind, index, sbix_strike_ppem(&sbix_strike)}
	case Bitmap_Kind_Cbdt:
		sizes := cblc_bitmap_sizes(kind.cblc)
		if int(index) >= len(sizes) {
			return {}, false
		}
		strike.kind = Strike_Kind_Cbdt{&sizes[index], kind.cblc, kind.cbdt}
	case Bitmap_Kind_Ebdt:
		sizes := eblc_bitmap_sizes(kind.eblc)
		if int(index) >= len(sizes) {
			return {}, false
		}
		strike.kind = Strike_Kind_Ebdt{&sizes[index], kind.eblc, kind.ebdt}
	}
	strike.font = self.font
	return strike, true
}

// The strikes `bitmap_strikes_iter` returns. Borrows the font, not the
// `Bitmap_Strikes` it came from.
Bitmap_Strikes_Iter :: struct {
	strikes: Bitmap_Strikes,
	index:   u32,
	end:     u32,
}

// Returns an iterator over the strikes, in index order.
bitmap_strikes_iter :: proc(self: ^Bitmap_Strikes) -> Bitmap_Strikes_Iter {
	return {strikes = self^, end = bitmap_strikes_len(self)}
}

// The next strike that can be read.
bitmap_strikes_iter_next :: proc(it: ^Bitmap_Strikes_Iter) -> (strike: Bitmap_Strike, ok: bool) {
	for it.index < it.end {
		index := it.index
		it.index += 1
		strike = bitmap_strikes_get(&it.strikes, index) or_continue
		return strike, true
	}
	return {}, false
}

// Returns the strike for `ppem`.
//
// This is the smallest strike that is at least `ppem`, or the largest
// strike if none is that large. nil or a size that is not positive
// selects the largest strike.
bitmap_strikes_select :: proc(self: ^Bitmap_Strikes, ppem: Maybe(f32)) -> (best: Bitmap_Strike, ok: bool) {
	it := bitmap_strikes_iter(self)
	for strike in bitmap_strikes_iter_next(&it) {
		strike := strike
		if !ok || closer_to(ppem, bitmap_strike_ppem(&strike), bitmap_strike_ppem(&best)) {
			best, ok = strike, true
		}
	}
	return best, ok
}

// Returns the bitmap for `glyph` from the strike selected for `ppem`.
//
// Strikes are ranked the same way as in `bitmap_strikes_select`, but
// only strikes that contain the glyph are considered. A strike may not
// cover every glyph, so the strike `bitmap_strikes_select` returns is
// not always the one used.
bitmap_strikes_select_bitmap :: proc(
	self: ^Bitmap_Strikes,
	glyph: font_types.Glyph_Id,
	ppem: Maybe(f32),
) -> (
	best: Bitmap_Glyph,
	ok: bool,
) {
	it := bitmap_strikes_iter(self)
	for strike in bitmap_strikes_iter_next(&it) {
		strike := strike
		if !ok || closer_to(ppem, bitmap_strike_ppem(&strike), bitmap_glyph_ppem(&best)) {
			if bitmap, found := bitmap_strike_get(&strike, glyph); found {
				best, ok = bitmap, true
			}
		}
	}
	return best, ok
}

// Returns `true` if a strike of `candidate` pixels per em is a better
// match for `ppem` than a strike of `best`.
//
// The smallest strike that is at least
// `ppem` is preferred, or the largest strike if none is that large. nil
// or a size that is not positive selects the largest strike.
@(private)
closer_to :: proc(ppem: Maybe(f32), candidate: u16, best: u16) -> bool {
	requested := math.INF_F32
	if ppem, ok := ppem.?; ok && ppem > 0 {
		requested = ppem
	}
	candidate, best := f32(candidate), f32(best)
	return (requested <= candidate && candidate < best) || (requested > best && candidate > best)
}

// A set of bitmaps at one size.
Bitmap_Strike :: struct {
	// The font is kept for its units per em, and because an `sbix` bitmap
	// is positioned using the bearings of the outline it replaces.
	font: ^Font, // Borrowed: valid until the font is destroyed.
	kind: Strike_Kind,
}

@(private = "file")
Strike_Kind :: union #no_nil {
	Strike_Kind_Sbix,
	Strike_Kind_Cbdt,
	Strike_Kind_Ebdt,
}

// The table, the strike's index in it, and its size.
@(private = "file")
Strike_Kind_Sbix :: struct {
	sbix:  ^Sbix, // Borrowed: valid until the font is destroyed.
	index: u32,
	ppem:  u16,
}

@(private = "file")
Strike_Kind_Cbdt :: struct {
	size: ^Bitmap_Size, // Borrowed: valid until the font is destroyed.
	cblc: ^Cblc, // Borrowed: valid until the font is destroyed.
	cbdt: ^Cbdt, // Borrowed: valid until the font is destroyed.
}

@(private = "file")
Strike_Kind_Ebdt :: struct {
	size: ^Bitmap_Size, // Borrowed: valid until the font is destroyed.
	eblc: ^Eblc, // Borrowed: valid until the font is destroyed.
	ebdt: ^Ebdt, // Borrowed: valid until the font is destroyed.
}

// Returns the horizontal pixels per em.
bitmap_strike_ppem_x :: proc(self: ^Bitmap_Strike) -> u16 {
	switch kind in self.kind {
	case Strike_Kind_Sbix:
		return kind.ppem
	case Strike_Kind_Cbdt:
		return u16(kind.size.ppem_x)
	case Strike_Kind_Ebdt:
		return u16(kind.size.ppem_x)
	}
	return 0
}

// Returns the vertical pixels per em.
bitmap_strike_ppem_y :: proc(self: ^Bitmap_Strike) -> u16 {
	switch kind in self.kind {
	case Strike_Kind_Sbix:
		return kind.ppem
	case Strike_Kind_Cbdt:
		return u16(kind.size.ppem_y)
	case Strike_Kind_Ebdt:
		return u16(kind.size.ppem_y)
	}
	return 0
}

// Returns the size of the strike.
//
// This is the larger of the horizontal and vertical pixels per em.
bitmap_strike_ppem :: proc(self: ^Bitmap_Strike) -> u16 {
	return max(bitmap_strike_ppem_x(self), bitmap_strike_ppem_y(self))
}

// Returns the table that contains the strike.
bitmap_strike_source :: proc(self: ^Bitmap_Strike) -> Bitmap_Source {
	switch _ in self.kind {
	case Strike_Kind_Sbix:
		return .Sbix
	case Strike_Kind_Cbdt:
		return .Cbdt
	case Strike_Kind_Ebdt:
		return .Ebdt
	}
	return {}
}

// Returns the bitmap for `glyph`; `ok` is false if the strike does not
// contain it.
//
// A strike with no size has no glyphs, because its bitmaps cannot be
// placed in font units.
bitmap_strike_get :: proc(self: ^Bitmap_Strike, glyph: font_types.Glyph_Id) -> (bitmap: Bitmap_Glyph, ok: bool) {
	if bitmap_strike_ppem_x(self) == 0 || bitmap_strike_ppem_y(self) == 0 {
		return {}, false
	}
	units_per_em := font_units_per_em(self.font)
	switch kind in self.kind {
	case Strike_Kind_Sbix:
		strikes := sbix_strikes(kind.sbix)
		strike, err := array_of_offsets_get(&strikes, int(kind.index))
		if err != nil {
			return {}, false
		}
		return sbix_glyph(&strike, self.font, glyph)
	case Strike_Kind_Cbdt:
		location, location_err := bitmap_size_location(kind.size, cblc_offset_data(kind.cblc), glyph)
		if location_err != nil {
			return {}, false
		}
		data, data_err := cbdt_data(kind.cbdt, &location)
		if data_err != nil {
			return {}, false
		}
		return bitmap_glyph_from_bdt(glyph, .Cbdt, kind.size, &data, units_per_em)
	case Strike_Kind_Ebdt:
		location, location_err := bitmap_size_location(kind.size, eblc_offset_data(kind.eblc), glyph)
		if location_err != nil {
			return {}, false
		}
		data, data_err := ebdt_data(kind.ebdt, &location)
		if data_err != nil {
			return {}, false
		}
		return bitmap_glyph_from_bdt(glyph, .Ebdt, kind.size, &data, units_per_em)
	}
	return {}, false
}

// The maximum number of `dupe` entries to follow.
//
// This limit stops a cycle of entries from looping forever.
@(private = "file")
MAX_SBIX_DUPES :: int(8)

// The eight-byte signature at the start of every PNG file.
@(private = "file")
PNG_SIGNATURE :: [8]u8{0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A}

// Reads a PNG glyph from an `sbix` strike.
//
// A `dupe` entry resolves to the image of the glyph it names.
@(private = "file")
sbix_glyph :: proc(strike: ^Sbix_Strike, font: ^Font, glyph: font_types.Glyph_Id) -> (bitmap: Bitmap_Glyph, ok: bool) {
	// The bearings come from the glyph asked for, not the one a `dupe`
	// entry points at, and are only read once a PNG is found.
	requested := glyph
	glyph := glyph
	for _ in 0 ..= MAX_SBIX_DUPES {
		entry, has_data, err := sbix_strike_glyph_data(strike, glyph)
		if err != nil || !has_data {
			return {}, false
		}
		switch glyph_data_graphic_type(&entry) {
		case font_types.Tag{'d', 'u', 'p', 'e'}:
			target, target_err := font_data_read_at(Font_Data{glyph_data_data(&entry)}, u16, 0)
			if target_err != nil {
				return {}, false
			}
			glyph = font_types.Glyph_Id(u32(target))
		case font_types.Tag{'p', 'n', 'g', ' '}:
			data := glyph_data_data(&entry)
			signature := PNG_SIGNATURE
			if len(data) < 8 || string(data[:8]) != string(signature[:]) {
				return {}, false
			}
			// The IHDR chunk follows the signature: four bytes of length,
			// four of type, then the width and height.
			reader := Font_Data{data}
			width, width_err := font_data_read_at(reader, u32, 16)
			if width_err != nil {
				return {}, false
			}
			height, height_err := font_data_read_at(reader, u32, 20)
			if height_err != nil {
				return {}, false
			}
			// HarfBuzz refuses a dimension that an i32 of pixels would
			// not hold once scaled.
			if width >= 1 << 16 || height >= 1 << 16 {
				return {}, false
			}
			ppem := sbix_strike_ppem(strike)
			x_bearing, y_bearing := sbix_bearings(font, requested)
			return {
					glyph = requested,
					source = .Sbix,
					pixels = data,
					width = width,
					height = height,
					x_bearing = x_bearing,
					y_bearing = y_bearing,
					inner_x_bearing = i32(glyph_data_origin_offset_x(&entry)),
					inner_y_bearing = i32(glyph_data_origin_offset_y(&entry)),
					ppem_x = ppem,
					ppem_y = ppem,
					origin = .Bottom_Left,
					units_per_em = font_units_per_em(font),
				},
				true
		case:
			return {}, false
		}
	}
	return {}, false
}

// Returns the bearings used to position an `sbix` bitmap, in font units.
//
// The specification places the image at the glyph origin. Skia and
// CoreText offset it by the `hmtx` bearing and the bottom of the outline's
// bounding box. This places the image where the outline would be. A glyph
// without an outline is placed at the origin.
@(private)
sbix_bearings :: proc(font: ^Font, glyph: font_types.Glyph_Id) -> (x_bearing, y_bearing: i32) {
	glyf_loca := font_selected_glyf_loca(font)
	if glyf_loca == nil {
		return 0, 0
	}
	found, err := loca_get_glyf(&glyf_loca.loca, glyph, &glyf_loca.glyf)
	if err != nil {
		return 0, 0
	}
	outline, ok := found.?
	if !ok || glyph_number_of_contours(&outline) == 0 {
		return 0, 0
	}
	lsb :=
		glyph_metric_records_stated_side_bearing(font_h_metric_records(font), glyph) or_else font_types.F48_DOT16_ZERO
	return font_types.f48_dot16_to_i32(lsb), i32(glyph_y_min(&outline))
}

// The corner of a bitmap that the inner bearings position.
Origin :: enum u8 {
	// The bearings position the top left corner, as in `CBDT` and `EBDT`.
	Top_Left,
	// The bearings position the bottom left corner, as in `sbix`.
	Bottom_Left,
}

// An embedded bitmap glyph.
//
// A bitmap is positioned in two steps. The outer bearings offset the glyph
// origin in font units, so they scale with the font size. The inner
// bearings then position the image's corner in pixels of the strike, so
// they scale by the ratio of the font size to the strike size.
Bitmap_Glyph :: struct {
	glyph:           font_types.Glyph_Id,
	source:          Bitmap_Source,
	pixels:          Pixels,
	width:           u32,
	height:          u32,
	x_bearing:       i32,
	y_bearing:       i32,
	inner_x_bearing: i32,
	inner_y_bearing: i32,
	h_advance:       Maybe(u32),
	ppem_x:          u16,
	ppem_y:          u16,
	origin:          Origin,
	// The font's units per em, to convert pixels to font units.
	units_per_em:    u16,
}

@(private = "file")
bitmap_glyph_from_bdt :: proc(
	glyph: font_types.Glyph_Id,
	source: Bitmap_Source,
	size: ^Bitmap_Size,
	data: ^Bitmap_Data,
	units_per_em: u16,
) -> (
	bitmap: Bitmap_Glyph,
	ok: bool,
) {
	inner_x_bearing, inner_y_bearing: i32
	advance, width, height: u32
	switch metrics in data.metrics {
	case Small_Glyph_Metrics:
		inner_x_bearing = i32(small_glyph_metrics_bearing_x(metrics))
		inner_y_bearing = i32(small_glyph_metrics_bearing_y(metrics))
		advance = u32(metrics.advance)
		width = u32(metrics.width)
		height = u32(metrics.height)
	case Big_Glyph_Metrics:
		inner_x_bearing = i32(big_glyph_metrics_hori_bearing_x(metrics))
		inner_y_bearing = i32(big_glyph_metrics_hori_bearing_y(metrics))
		advance = u32(metrics.hori_advance)
		width = u32(metrics.width)
		height = u32(metrics.height)
	}
	// Composite bitmaps are assembled from others, which nothing here does
	// yet.
	content := data.content.(Bitmap_Content_Data) or_return
	format, bytes := content.format, content.bytes
	bits_per_pixel := size.bit_depth
	pixels: Pixels
	switch {
	case bits_per_pixel == 32 && format == .Png:
		pixels = bytes
	// Color bitmaps are a byte per channel, so they are never packed.
	case bits_per_pixel == 32 && format == .Byte_Aligned:
		pixels = bgra_make(bytes, width, height) or_return
	case mask_bit_depth_is_valid(bits_per_pixel) && format == .Byte_Aligned:
		pixels = mask_make(bytes, width, height, bits_per_pixel, false) or_return
	case mask_bit_depth_is_valid(bits_per_pixel) && format == .Bit_Aligned:
		pixels = mask_make(bytes, width, height, bits_per_pixel, true) or_return
	case:
		return {}, false
	}
	return {
			glyph = glyph,
			source = source,
			pixels = pixels,
			width = width,
			height = height,
			inner_x_bearing = inner_x_bearing,
			inner_y_bearing = inner_y_bearing,
			h_advance = advance,
			ppem_x = u16(size.ppem_x),
			ppem_y = u16(size.ppem_y),
			origin = .Top_Left,
			units_per_em = units_per_em,
		},
		true
}

// Returns the size of the strike.
//
// This is the larger of the horizontal and vertical pixels per em.
bitmap_glyph_ppem :: proc(self: ^Bitmap_Glyph) -> u16 {
	return max(self.ppem_x, self.ppem_y)
}

// Returns the ink extents of the bitmap, in font units.
//
// Each value is scaled from pixels by the strike size and rounded to a
// whole unit. The bearing is to the top left corner, whatever corner the
// table uses. The table's outer bearings are not included.
bitmap_glyph_extents :: proc(self: ^Bitmap_Glyph) -> Glyph_Extents(f32) {
	pixels := bitmap_glyph_pixel_extents(self)
	units_per_em := f32(self.units_per_em)
	// A strike with no size has no glyphs, so neither size is zero.
	scale :: proc(value: i32, units_per_em: f32, ppem: u16) -> f32 {
		return support.round(f32(value) * units_per_em / f32(ppem))
	}
	return {
		x_bearing = scale(pixels.x_bearing, units_per_em, self.ppem_x),
		y_bearing = scale(pixels.y_bearing, units_per_em, self.ppem_y),
		width = scale(pixels.width, units_per_em, self.ppem_x),
		height = scale(pixels.height, units_per_em, self.ppem_y),
	}
}

// The ink extents in pixels from the image's origin, with the bearing
// to the top left corner.
@(private)
bitmap_glyph_pixel_extents :: proc(self: ^Bitmap_Glyph) -> Glyph_Extents(i32) {
	y_bearing: i32
	switch self.origin {
	case .Top_Left:
		y_bearing = self.inner_y_bearing
	case .Bottom_Left:
		y_bearing = self.inner_y_bearing + i32(self.height)
	}
	return {
		x_bearing = self.inner_x_bearing,
		y_bearing = y_bearing,
		width = i32(self.width),
		height = i32(self.height),
	}
}

// Pixel data for a bitmap glyph.
Pixels :: union #no_nil {
	// A PNG image. Borrowed: valid until the font is destroyed.
	[]u8,
	// Uncompressed 32-bit color.
	Bgra,
	// A single channel coverage mask.
	Mask,
}

// Uncompressed 32-bit color pixels.
//
// Pixels are premultiplied, in BGRA order and in the sRGB color space.
Bgra :: struct {
	data:   []u8, // Borrowed: valid until the bytes `bgra_make` took are freed.
	width:  u32,
	height: u32,
}

// Creates a view of `data` as `width` by `height` pixels of four bytes
// each.
//
// Returns `ok = false` if `data` is too short.
bgra_make :: proc(data: []u8, width: u32, height: u32) -> (bgra: Bgra, ok: bool) {
	// A length past an `int` is one no slice has.
	length := usize_checked_mul(int(width), int(height)) or_return
	length = usize_checked_mul(length, 4) or_return
	if len(data) < length {
		return {}, false
	}
	return {data = data[:length], width = width, height = height}, true
}

// A single channel coverage mask of 1, 2, 4 or 8 bits per pixel.
//
// The data is kept in the table's packing.
Mask :: struct {
	data:           []u8, // Borrowed: valid until the bytes `mask_make` took are freed.
	width:          u32,
	height:         u32,
	bits_per_pixel: u8,
	packed:         bool,
}

// Creates a view of `data` as `width` by `height` pixels of
// `bits_per_pixel` each.
//
// In a packed mask, each row begins at the bit that follows the previous
// row. In an unpacked mask, each row is padded to a whole byte.
//
// Returns `ok = false` if the bit depth is not 1, 2, 4 or 8, or if `data` is
// too short.
mask_make :: proc(data: []u8, width: u32, height: u32, bits_per_pixel: u8, packed: bool) -> (mask: Mask, ok: bool) {
	if !mask_bit_depth_is_valid(bits_per_pixel) {
		return {}, false
	}
	bits_ := int(bits_per_pixel)
	length: int
	// A length past an `int` is one no slice has.
	if packed {
		length = usize_checked_mul(int(width), int(height)) or_return
		length = usize_div_ceil(usize_checked_mul(length, bits_) or_return, 8)
	} else {
		length = usize_div_ceil(usize_checked_mul(int(width), bits_) or_return, 8)
		length = usize_checked_mul(length, int(height)) or_return
	}
	if len(data) < length {
		return {}, false
	}
	return {data = data[:length], width = width, height = height, bits_per_pixel = bits_per_pixel, packed = packed},
		true
}

// True for the bit depths a mask can have.
@(private = "file")
mask_bit_depth_is_valid :: proc(bits_per_pixel: u8) -> bool {
	switch bits_per_pixel {
	case 1, 2, 4, 8:
		return true
	}
	return false
}

// `a * b`; `ok` is false if the product overflows.
@(private = "file")
usize_checked_mul :: proc(a, b: int) -> (product: int, ok: bool) {
	value, overflow := intrinsics.overflow_mul(a, b)
	return value, !overflow
}

// `lhs / rhs` rounded up, for operands that are not negative.
@(private = "file")
usize_div_ceil :: proc(lhs, rhs: int) -> int {
	d := lhs / rhs
	r := lhs % rhs
	return d + 1 if r > 0 else d
}
