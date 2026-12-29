package mln_third_party_skrifa

// Mapping of characters (codepoints, not graphemes) to nominal glyph identifiers.
//
// If you have never run into character to glyph mapping before
// [Glyph IDs and the 'cmap' table](https://rsheeter.github.io/font101/#glyph-ids-and-the-cmap-table)
// might be informative.
//
// The functionality in this file provides a 1-to-1 mapping from Unicode
// characters to nominal or "default" internal glyph identifiers for a given
// font. This is a necessary first step, but generally insufficient for proper
// layout of [complex text](https://en.wikipedia.org/wiki/Complex_text_layout)
// or even simple text containing diacritics and ligatures.
//
// Comprehensive mapping of characters to positioned glyphs requires a process called
// shaping. For more detail, see: [Why do I need a shaping engine?](https://harfbuzz.github.io/why-do-i-need-a-shaping-engine.html)

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Mapping of characters to nominal glyph identifiers.
//
// The mappings are derived from the [cmap](https://learn.microsoft.com/en-us/typography/opentype/spec/cmap)
// table. Depending on the font, the returned mapping may have entries that point to virtual/phantom glyph
// ids beyond the glyph count of the `MAXP` or `maxp` table, which are only used during the shaping process,
// for example.
// An optional `DMAP` table (ISO/IEC 14496-22:2026) is consulted first, with
// unmapped characters falling back to `cmap`.
//
// ## Obtaining a Charmap
//
// Typically a Charmap is acquired by calling `font_ref_charmap` on a read_fonts `Font_Ref`. It borrows
// the font's data: valid until it is freed.
//
// ## Selection strategy
//
// Fonts may contain multiple subtables in various formats supporting different encodings. The selection
// strategy implemented here is designed to choose mappings that capture the broadest available Unicode
// coverage:
//
// * Unicode characters: a symbol mapping subtable is selected if available. Otherwise, subtables supporting
//   the Unicode full repertoire or Basic Multilingual Plane (BMP) are preferred, in that order. Formats
//   [4](https://learn.microsoft.com/en-us/typography/opentype/spec/cmap#format-4-segment-mapping-to-delta-values)
//   and [12](https://learn.microsoft.com/en-us/typography/opentype/spec/cmap#format-12-segmented-coverage) are
//   supported.
Charmap :: struct {
	cmap: Table_Charmap,
	dmap: Table_Charmap,
}

// The subtable selected from one `cmap` or `DMAP` table, if any.
@(private)
Table_Charmap :: struct {
	codepoint_subtable: Maybe(Codepoint_Subtable),
}

// Creates a new character map from the given font.
charmap_make :: proc(font: ^read_fonts.Font_Ref) -> Charmap {
	self: Charmap
	if cmap, err := read_fonts.table_provider_cmap(font); err == nil {
		self.cmap = table_charmap_make(cmap)
	}
	if dmap, err := read_fonts.table_provider_dmap(font); err == nil {
		self.dmap = table_charmap_make(read_fonts.dmap_as_cmap(&dmap))
	}
	return self
}

// Maps a character to a nominal glyph identifier.
//
// Returns `ok = false` if a mapping does not exist.
charmap_map :: proc(self: ^Charmap, ch: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	if table, has_dmap := &self.dmap.codepoint_subtable.?; has_dmap {
		glyph, ok = codepoint_subtable_map(table, ch)
		if ok {
			return glyph, true
		}
	}
	table := (&self.cmap.codepoint_subtable.?) or_return
	return codepoint_subtable_map(table, ch)
}

// Selects the subtable of `cmap`; nil, as for a font without the table,
// selects none.
@(private = "file")
table_charmap_make :: proc(cmap: Maybe(read_fonts.Cmap)) -> Table_Charmap {
	cmap, has_cmap := cmap.?
	if !has_cmap {
		return {}
	}
	selection := mapping_selection_make(&cmap)
	if subtable, ok := selection.codepoint_subtable.?; ok {
		return {codepoint_subtable = Codepoint_Subtable{subtable, selection.codepoint_subtable_is_symbol}}
	}
	return {}
}

// A subtable that maps codepoints to glyphs.
@(private)
Codepoint_Subtable :: struct {
	subtable:  Supported_Subtable,
	// True if the subtable is a symbol mapping.
	is_symbol: bool,
}

@(private = "file")
codepoint_subtable_map :: proc(self: ^Codepoint_Subtable, codepoint: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	glyph, ok = codepoint_subtable_map_impl(self, codepoint)
	if ok {
		return glyph, true
	}
	if self.is_symbol && codepoint <= 0x00FF {
		// From HarfBuzz:
		// For symbol-encoded OpenType fonts, we duplicate the
		// U+F000..F0FF range at U+0000..U+00FF.  That's what
		// Windows seems to do, and that's hinted about at:
		// https://docs.microsoft.com/en-us/typography/opentype/spec/recom
		// under "Non-Standard (Symbol) Fonts".
		// See <https://github.com/harfbuzz/harfbuzz/blob/453ded05392af38bba9f89587edce465e86ffa6b/src/hb-ot-cmap-table.hh#L1595>
		return codepoint_subtable_map_impl(self, codepoint + 0xF000)
	}
	return {}, false
}

@(private = "file")
codepoint_subtable_map_impl :: proc(
	self: ^Codepoint_Subtable,
	codepoint: u32,
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	switch &subtable in self.subtable {
	case read_fonts.Cmap4:
		glyph, ok = read_fonts.cmap4_map_codepoint(&subtable, codepoint)
	case read_fonts.Cmap12:
		glyph, ok = read_fonts.cmap12_map_codepoint(&subtable, codepoint)
	case read_fonts.Cmap13:
		glyph, ok = read_fonts.cmap13_map_codepoint(&subtable, codepoint)
	}
	if !ok || glyph == font_types.GLYPH_ID_NOTDEF {
		return {}, false
	}
	return glyph, true
}

// The subtable formats that can map Unicode or symbol characters.
@(private)
Supported_Subtable :: union #no_nil {
	read_fonts.Cmap4,
	read_fonts.Cmap12,
	read_fonts.Cmap13,
}

@(private = "file")
supported_subtable_make :: proc(subtable: read_fonts.Cmap_Subtable) -> (supported: Supported_Subtable, ok: bool) {
	#partial switch table in subtable {
	case read_fonts.Cmap4:
		return table, true
	case read_fonts.Cmap12:
		return table, true
	case read_fonts.Cmap13:
		return table, true
	}
	return {}, false
}

@(private = "file")
supported_subtable_from_cmap_record :: proc(
	cmap: ^read_fonts.Cmap,
	record: read_fonts.Encoding_Record,
) -> (
	supported: Supported_Subtable,
	ok: bool,
) {
	subtable, err := read_fonts.encoding_record_subtable(record, read_fonts.cmap_offset_data(cmap))
	if err != nil {
		return {}, false
	}
	return supported_subtable_make(subtable)
}

// The mapping kind of a cmap subtable.
//
// The ordering is significant and determines the priority of subtable
// selection (greater is better).
@(private = "file")
Mapping_Kind :: enum u8 {
	None         = 0,
	Unicode_Bmp  = 1,
	Unicode_Full = 2,
	Symbol       = 3,
}

// The result of searching the cmap table for the "best" available
// subtable: either symbol (which is preferred) or a Unicode subtable with
// the greatest coverage.
@(private = "file")
Mapping_Selection :: struct {
	// True if `codepoint_subtable` is a symbol mapping.
	codepoint_subtable_is_symbol: bool,
	// Either a symbol subtable or the Unicode subtable with the
	// greatest coverage.
	codepoint_subtable:           Maybe(Supported_Subtable),
}

// Encoding ids of the `cmap` table's records, by platform.
@(private = "file")
ENCODING_MS_SYMBOL :: u16(0)
@(private = "file")
ENCODING_MS_UNICODE_CS :: u16(1)
@(private = "file")
ENCODING_APPLE_ID_UNICODE_32 :: u16(4)
@(private = "file")
ENCODING_APPLE_ID_VARIANT_SELECTOR :: u16(5)
@(private = "file")
ENCODING_UNICODE_FULL_REPERTOIRE :: u16(6)
@(private = "file")
ENCODING_MS_ID_UCS_4 :: u16(10)

@(private = "file")
mapping_selection_make :: proc(cmap: ^read_fonts.Cmap) -> Mapping_Selection {
	self: Mapping_Selection
	mapping_kind := Mapping_Kind.None
	// This generally follows the same strategy as FreeType, searching the encoding
	// records in reverse and prioritizing UCS-4 subtables over UCS-2.
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/ac5babe87629107c43f627e2cd17c6cf4f2ecd43/src/base/ftobjs.c#L1370>
	// The exception is that we prefer a symbol subtable over all others which matches the behavior
	// of HarfBuzz.
	// See <https://github.com/harfbuzz/harfbuzz/blob/453ded05392af38bba9f89587edce465e86ffa6b/src/hb-ot-cmap-table.hh#L1818>
	#reverse for record in read_fonts.cmap_encoding_records(cmap) {
		encoding_id := read_fonts.encoding_record_encoding_id(record)
		kind: Mapping_Kind
		switch read_fonts.encoding_record_platform_id(record) {
		case .Unicode:
			switch encoding_id {
			case ENCODING_APPLE_ID_VARIANT_SELECTOR:
				// Unicode variation sequences are chosen by read_fonts'
				// `cmap_uvs_subtable`.
				continue
			case ENCODING_APPLE_ID_UNICODE_32, ENCODING_UNICODE_FULL_REPERTOIRE:
				// Unicode full repertoire
				kind = .Unicode_Full
			case:
				// Unicode BMP only
				kind = .Unicode_Bmp
			}
		case .Windows:
			switch encoding_id {
			case ENCODING_MS_SYMBOL:
				// Symbol
				kind = .Symbol
			case ENCODING_MS_ID_UCS_4:
				// Unicode full repertoire
				kind = .Unicode_Full
			case ENCODING_MS_UNICODE_CS:
				// Unicode BMP only
				kind = .Unicode_Bmp
			case:
				continue
			}
		case .ISO:
			// Unicode BMP only
			kind = .Unicode_Bmp
		case .Macintosh, .Custom, .Unknown:
			continue
		}
		subtable, ok := supported_subtable_from_cmap_record(cmap, record)
		if ok && kind > mapping_kind {
			mapping_kind = kind
			self.codepoint_subtable_is_symbol = kind == .Symbol
			self.codepoint_subtable = subtable
		}
	}
	return self
}
