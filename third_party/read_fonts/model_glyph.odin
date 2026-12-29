package mln_third_party_read_fonts

// Glyph representations: outlines, bitmaps and color.
//
// A font can contain a glyph in several forms. `Glyph_Source` identifies
// the tables that provide them, and `Glyph_Source_Order` sets which ones to
// prefer. Collections and glyphs report a narrower type,
// `Outline_Source` or `Bitmap_Source`, and each converts into a
// `Glyph_Source`.
//
// The collections `Outline_Glyphs` and `Bitmap_Strikes` resolve an order
// against a font once, and `Color_Glyphs` reads `COLR`. Glyph metrics use an
// order to measure ink.

import "core:strings"

// A table that can provide a glyph. The values are the nibbles a
// `Glyph_Source_Order` packs, so zero is no source.
// derive(Debug)
Glyph_Source :: enum u8 {
	// PNG bitmaps in `sbix`.
	Sbix = 1,
	// Color bitmaps in `CBDT`.
	Cbdt,
	// Monochrome and grayscale bitmaps in `EBDT`.
	Ebdt,
	// Layered color glyphs in `COLR`, version 0 or 1.
	Colr,
	// Variable composites in `VARC`.
	//
	// The components are drawn from one of the outline sources below.
	Varc,
	// TrueType outlines in `glyf`.
	Glyf,
	// Variable PostScript outlines in `CFF2`.
	Cff2,
	// PostScript outlines in `CFF`.
	Cff,
	// Charstrings of a Type 1 font.
	Type1,
}

// Every source, in the order of their values. Copy it into a local to index
// or slice it.
@(private)
GLYPH_SOURCE_ALL :: [9]Glyph_Source{.Sbix, .Cbdt, .Ebdt, .Colr, .Varc, .Glyf, .Cff2, .Cff, .Type1}

// Returns the source for a packed nibble.
@(private = "file")
glyph_source_from_nibble :: proc(nibble: u8) -> (source: Glyph_Source, ok: bool) {
	index := int(nibble)
	all := GLYPH_SOURCE_ALL
	if index == 0 || index > len(all) {
		return
	}
	return all[index - 1], true
}

// An ordered list of glyph sources, most preferred first.
//
// Holds every source, four bits each, in eight bytes. It can be used as a
// constant and passed by value. A source listed more than once keeps only
// its first position.
//
// How an order is used depends on the consumer:
//
// - Outlines use one base source per font. This is the first of `.Glyf`,
//   `.Cff2`, `.Cff` and `.Type1` that the font contains. If `.Varc` comes
//   before the base source, it applies to the glyphs it covers, and its
//   components are drawn from the base source.
// - Bitmaps use the first of `.Sbix`, `.Cbdt` and `.Ebdt` that the font
//   contains.
// - Glyph extents try each source in the font, in order, until one provides
//   extents for the glyph.
//
// The default is `GLYPH_SOURCE_ORDER_DEFAULT`, not the zero value, which is
// `GLYPH_SOURCE_ORDER_EMPTY`.
Glyph_Source_Order :: distinct u64

// The named orders are what `glyph_source_order_make` returns, written out as a
// constant can't call a proc: the first source in the low nibble.

// The default order for measuring glyphs: `sbix`, `CBDT`, `COLR`,
// `VARC`, `glyf`, `CFF2`, `CFF`, then Type 1 charstrings.
//
// Color bitmaps come first, then color glyphs, then outlines with
// `VARC` before its base source. `EBDT` is not included, so monochrome
// and grayscale bitmaps are used only when a caller asks for them.
GLYPH_SOURCE_ORDER_DEFAULT :: Glyph_Source_Order(
	u64(Glyph_Source.Sbix) |
	u64(Glyph_Source.Cbdt) << 4 |
	u64(Glyph_Source.Colr) << 8 |
	u64(Glyph_Source.Varc) << 12 |
	u64(Glyph_Source.Glyf) << 16 |
	u64(Glyph_Source.Cff2) << 20 |
	u64(Glyph_Source.Cff) << 24 |
	u64(Glyph_Source.Type1) << 28,
)

// Every source: `sbix`, `CBDT`, `EBDT`, `COLR`, `VARC`, `glyf`, `CFF2`,
// `CFF`, then Type 1 charstrings.
//
// The order of `GLYPH_SOURCE_ORDER_DEFAULT`, with `EBDT` after the color
// bitmaps.
GLYPH_SOURCE_ORDER_ALL :: Glyph_Source_Order(
	u64(Glyph_Source.Sbix) |
	u64(Glyph_Source.Cbdt) << 4 |
	u64(Glyph_Source.Ebdt) << 8 |
	u64(Glyph_Source.Colr) << 12 |
	u64(Glyph_Source.Varc) << 16 |
	u64(Glyph_Source.Glyf) << 20 |
	u64(Glyph_Source.Cff2) << 24 |
	u64(Glyph_Source.Cff) << 28 |
	u64(Glyph_Source.Type1) << 32,
)

// The outline sources: `VARC`, `glyf`, `CFF2`, `CFF`, then Type 1
// charstrings.
GLYPH_SOURCE_ORDER_OUTLINES :: Glyph_Source_Order(
	u64(Glyph_Source.Varc) |
	u64(Glyph_Source.Glyf) << 4 |
	u64(Glyph_Source.Cff2) << 8 |
	u64(Glyph_Source.Cff) << 12 |
	u64(Glyph_Source.Type1) << 16,
)

// The outline sources without `VARC`: `glyf`, `CFF2`, `CFF`, then Type
// 1 charstrings.
//
// Every glyph is drawn from the base source.
GLYPH_SOURCE_ORDER_BASE_OUTLINES :: Glyph_Source_Order(
	u64(Glyph_Source.Glyf) | u64(Glyph_Source.Cff2) << 4 | u64(Glyph_Source.Cff) << 8 | u64(Glyph_Source.Type1) << 12,
)

// The bitmap sources: `sbix`, `CBDT`, then `EBDT`.
GLYPH_SOURCE_ORDER_BITMAPS :: Glyph_Source_Order(
	u64(Glyph_Source.Sbix) | u64(Glyph_Source.Cbdt) << 4 | u64(Glyph_Source.Ebdt) << 8,
)

// The color bitmap sources: `sbix`, then `CBDT`.
GLYPH_SOURCE_ORDER_COLOR_BITMAPS :: Glyph_Source_Order(u64(Glyph_Source.Sbix) | u64(Glyph_Source.Cbdt) << 4)

// The monochrome and grayscale bitmap source: `EBDT`.
GLYPH_SOURCE_ORDER_MONO_BITMAPS :: Glyph_Source_Order(u64(Glyph_Source.Ebdt))

// The color glyph source: `COLR`.
GLYPH_SOURCE_ORDER_COLOR :: Glyph_Source_Order(u64(Glyph_Source.Colr))

// No sources.
GLYPH_SOURCE_ORDER_EMPTY :: Glyph_Source_Order(0)

// The most sources an order holds: each one at most once.
@(private)
GLYPH_SOURCE_ORDER_MAX_LEN :: len(GLYPH_SOURCE_ALL)

// Creates an order from `sources`.
//
// A source listed more than once keeps only its first position.
glyph_source_order_make :: proc(sources: []Glyph_Source) -> Glyph_Source_Order {
	packed := u64(0)
	len_ := uint(0)
	for source in sources {
		if len_ >= GLYPH_SOURCE_ORDER_MAX_LEN {
			break
		}
		if glyph_source_order_contains(Glyph_Source_Order(packed), source) {
			continue
		}
		packed |= u64(source) << (len_ * 4)
		len_ += 1
	}
	return Glyph_Source_Order(packed)
}

// Returns `true` if the order contains `source`.
glyph_source_order_contains :: proc(self: Glyph_Source_Order, source: Glyph_Source) -> bool {
	packed := u64(self)
	for packed != 0 {
		if u8(packed & 0xF) == u8(source) {
			return true
		}
		packed >>= 4
	}
	return false
}

// Returns `true` if the order contains no sources.
glyph_source_order_is_empty :: proc(self: Glyph_Source_Order) -> bool {
	return self == GLYPH_SOURCE_ORDER_EMPTY
}

// The cursor of `glyph_source_order_iter`.
Glyph_Source_Order_Iter :: struct {
	packed: u64, // the sources left, the next in the low nibble
}

// Returns an iterator over the sources, most preferred first. Advance it with
// `glyph_source_order_iter_next`.
glyph_source_order_iter :: proc(self: Glyph_Source_Order) -> Glyph_Source_Order_Iter {
	return {packed = u64(self)}
}

// The next source, or `ok = false` past the last one.
glyph_source_order_iter_next :: proc(it: ^Glyph_Source_Order_Iter) -> (source: Glyph_Source, ok: bool) {
	source = glyph_source_from_nibble(u8(it.packed & 0xF)) or_return
	it.packed >>= 4
	return source, true
}

// Writes the sources as a list, `[Sbix, Cbdt]`.
glyph_source_order_debug_format :: proc(b: ^strings.Builder, self: Glyph_Source_Order) {
	strings.write_byte(b, '[')
	first := true
	it := glyph_source_order_iter(self)
	for source in glyph_source_order_iter_next(&it) {
		if !first {
			strings.write_string(b, ", ")
		}
		first = false
		strings.write_string(b, glyph_source_debug_names[source])
	}
	strings.write_byte(b, ']')
}
