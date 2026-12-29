package mln_third_party_read_fonts

// Character mappings for a font.
//
// A lookup returns `(glyph, ok)`. The iterators borrow the font, not the
// `Charmap` they came from.
//
// Nothing here maps glyph names to characters, so the Unicode maps of Type 1
// and standalone CFF fonts are empty (ps_charmap.odin). A standalone CFF font
// lists no native encoding either, and `charmap_map_code` finds nothing in one.

import "base:runtime"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

// Character mappings for a font.
//
// Obtain this facade with `font_charmap`. It offers two ways to map
// characters, depending on what the caller knows about its input. It is a
// value that borrows the font: valid while the font is.
//
// # Unicode lookup
//
// `charmap_map_unicode` accepts a Unicode codepoint. For an SFNT font, it uses
// one selected `cmap` subtable, with a preference for a Microsoft symbol
// subtable, then full Unicode, then BMP Unicode, and finally Mac Roman. A
// symbol subtable retries codes in U+0000..U+00FF at U+F000..U+F0FF when the
// direct lookup fails; `charmap_unicodes` lists only the codes the subtable
// holds. A Mac Roman subtable converts Unicode codepoints to Mac Roman
// character codes before lookup. The Unicode map of Type 1 and standalone CFF
// fonts is empty, as it would come from glyph names. Glyph ID 0 is treated as
// unmapped. An optional `DMAP` table takes precedence, with missing mappings
// falling back to `cmap` (ISO/IEC 14496-22:2026, 5.6.15).
// `charmap_map_unicode_batched` writes several results while reusing the
// selected subtable and, for formats 4 and 12, the preceding segment or group
// when possible.
//
// `charmap_map_unicode_variant` uses the last SFNT `cmap` variation sequences
// subtable, preferring format 15 to format 14. A non-default variation
// sequence names its glyph directly; a default sequence resolves through the
// selected Unicode map. Type 1 and standalone CFF fonts have no
// variation-sequence map.
//
// The corresponding iterators are `charmap_unicodes` and
// `charmap_unicode_variants`.
//
// # Individual encodings
//
// `charmap_encodings` lists each supported SFNT `cmap` encoding record
// separately, including multiple records with the same `Encoding_Kind`. It
// also lists the native encoding of a Type 1 font. Keep the complete
// `Charmap_Encoding` value to select that specific mapping with
// `charmap_map_code` or `charmap_codes`. These procs use character codes in the
// selected encoding as stored in the font. They do not convert Mac Roman codes
// from Unicode or apply the Microsoft symbol fallback. A mapping to glyph ID 0
// is treated as unmapped. DMAP overrides are applied to matching encodings, and
// encodings supplied only by DMAP are also available.
//
// The selected Unicode subtable and the individual encoding records are
// parsed and cached separately, only when their respective procs need them.
Charmap :: struct {
	font: ^Shared_Font, // Borrowed: valid while the font is.
}

// Returns whether this font has a selected Unicode mapping.
//
// For Type 1 fonts, this requires a nonempty glyph-name-derived map.
charmap_has_unicode :: proc(self: Charmap) -> bool {
	kind := shared_font_kind(self.font)
	switch &k in kind {
	case ^Type1_Font:
		return len(k.unicode_charmap.mapping) != 0
	case Kind_Cff:
		map_ := shared_font_standalone_cff_unicode_charmap(self.font)
		return map_ != nil && len(map_.mapping) != 0
	case Kind_Sfnt:
		map_ := shared_font_unicode_charmap(self.font)
		return map_ != nil && (map_.dmap.subtable != nil || map_.cmap.subtable != nil)
	}
	return false
}

// Returns whether Unicode lookup uses a Microsoft symbol subtable.
charmap_unicode_is_symbol :: proc(self: Charmap) -> bool {
	map_ := shared_font_unicode_charmap(self.font)
	return map_ != nil && (map_.dmap.is_symbol || map_.cmap.is_symbol)
}

// Returns whether Unicode lookup uses a Mac Roman subtable.
charmap_unicode_is_mac_roman :: proc(self: Charmap) -> bool {
	map_ := shared_font_unicode_charmap(self.font)
	return map_ != nil && (map_.dmap.is_mac_roman || map_.cmap.is_mac_roman)
}

// Maps a Unicode codepoint to a glyph.
//
// A Type 1 or standalone CFF font maps none, as its map would come from glyph
// names. A mapping to glyph 0 is treated as unmapped.
charmap_map_unicode :: proc(self: Charmap, codepoint: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	kind := shared_font_kind(self.font)
	switch &k in kind {
	case ^Type1_Font:
		return not_notdef(unicode_charmap_map(&k.unicode_charmap, codepoint))
	case Kind_Cff:
		if map_ := shared_font_standalone_cff_unicode_charmap(self.font); map_ != nil {
			return not_notdef(unicode_charmap_map(map_, codepoint))
		}
	case Kind_Sfnt:
		if map_ := shared_font_unicode_charmap(self.font); map_ != nil {
			return not_notdef(sfnt_unicode_charmap_map(map_, codepoint))
		}
	}
	return
}

// Writes the Unicode mapping of each codepoint to its slot of `glyphs`, in
// order. The shorter slice ends the batch.
//
// Unmapped codepoints, including mappings to glyph 0, receive
// `GLYPH_ID_NOTDEF`. Returns the number of initial consecutive nonzero
// mappings, while still writing every output. This uses the same selected
// mapping, Mac Roman conversion, and Microsoft symbol fallback as
// `charmap_map_unicode`.
charmap_map_unicode_batched :: proc(self: Charmap, codepoints: []u32, glyphs: []font_types.Glyph_Id) -> int {
	kind := shared_font_kind(self.font)
	switch &k in kind {
	case ^Type1_Font:
		return map_ps_batched(&k.unicode_charmap, codepoints, glyphs)
	case Kind_Cff:
		return map_ps_batched(shared_font_standalone_cff_unicode_charmap(self.font), codepoints, glyphs)
	case Kind_Sfnt:
		if map_ := shared_font_unicode_charmap(self.font); map_ != nil {
			return sfnt_unicode_charmap_map_batched(map_, codepoints, glyphs)
		}
		slice.fill(glyphs[:min(len(codepoints), len(glyphs))], font_types.GLYPH_ID_NOTDEF)
	}
	return 0
}

// The cursor of `charmap_unicodes`: the mappings of a Type 1, of a standalone
// CFF and of an SFNT font. A part is absent once it has ended.
Charmap_Unicodes_Iter :: struct {
	font:           ^Shared_Font, // Borrowed: valid while the font is.
	type1:          Maybe(Iter_Ps_Unicodes_Iter),
	standalone_cff: Maybe(Iter_Ps_Unicodes_Iter),
	sfnt:           ^Sfnt_Unicode_Charmap, // Borrowed: valid while the font is; nil when `sfnt_iter` is made or there is none.
	sfnt_iter:      Maybe(Sfnt_Unicode_Charmap_Iter),
}

// Iterates over Unicode codepoints and their resolved glyph IDs.
//
// A Microsoft symbol subtable yields only the codes it contains.
// `charmap_map_unicode` also maps U+0000..U+00FF through U+F000..U+F0FF, but
// those codes are not included.
//
// A Type 1 or standalone CFF font yields none, as its map would come from glyph
// names.
charmap_unicodes :: proc(self: Charmap) -> Charmap_Unicodes_Iter {
	it := Charmap_Unicodes_Iter {
		font = self.font,
	}
	kind := shared_font_kind(self.font)
	if font, ok := kind.(^Type1_Font); ok {
		it.type1 = iter_type1_unicodes(font)
	}
	if map_ := shared_font_standalone_cff_unicode_charmap(self.font); map_ != nil {
		it.standalone_cff = iter_ps_unicodes(map_)
	}
	it.sfnt = shared_font_unicode_charmap(self.font)
	return it
}

// The next codepoint and its glyph, skipping mappings to glyph 0.
charmap_unicodes_next :: proc(it: ^Charmap_Unicodes_Iter) -> (codepoint: u32, glyph: font_types.Glyph_Id, ok: bool) {
	for {
		if type1, has_type1 := &it.type1.?; has_type1 {
			codepoint, glyph, ok = iter_ps_unicodes_next(type1)
			if !ok {
				it.type1 = nil
				continue
			}
		} else if standalone_cff, has_cff := &it.standalone_cff.?; has_cff {
			codepoint, glyph, ok = iter_ps_unicodes_next(standalone_cff)
			if !ok {
				it.standalone_cff = nil
				continue
			}
		} else {
			if it.sfnt != nil {
				limits := Cmap_Iter_Limits {
					max_char    = 0x10FFFF, // the last character
					glyph_count = shared_font_num_glyphs(it.font),
				}
				it.sfnt_iter = sfnt_unicode_charmap_iter(it.sfnt, limits)
				it.sfnt = nil
			}
			sfnt := (&it.sfnt_iter.?) or_return
			codepoint, glyph = sfnt_unicode_charmap_iter_next(sfnt) or_return
		}
		if glyph != font_types.GLYPH_ID_NOTDEF {
			return codepoint, glyph, true
		}
	}
}

// Returns whether this font has a Unicode variation-sequence subtable.
charmap_has_unicode_variants :: proc(self: Charmap) -> bool {
	map_ := shared_font_unicode_charmap(self.font)
	return map_ != nil && (map_.dmap.vs_subtable != nil || map_.cmap.vs_subtable != nil)
}

// Maps a Unicode codepoint and variation selector to a glyph.
//
// A default UVS entry resolves through `charmap_map_unicode`.
// A mapping to glyph 0 is treated as unmapped.
charmap_map_unicode_variant :: proc(
	self: Charmap,
	codepoint: u32,
	selector: u32,
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	map_ := shared_font_unicode_charmap(self.font)
	if map_ == nil {
		return
	}
	return not_notdef(sfnt_unicode_charmap_map_variant(map_, codepoint, selector))
}

// The cursor of `charmap_unicode_variants`.
Charmap_Unicode_Variants_Iter :: struct {
	map_:     ^Sfnt_Unicode_Charmap, // Borrowed: valid while the font is; nil for a font without one.
	mappings: Sfnt_Unicode_Charmap_Variant_Mappings_Iter,
}

// Iterates over Unicode variation sequences and their resolved glyph IDs.
//
// Default variation entries use the selected Unicode mapping, just as
// `charmap_map_unicode_variant` does.
//
// `charmap_unicode_variants_next` yields the codepoint, the selector and the
// resolved glyph ID.
charmap_unicode_variants :: proc(self: Charmap) -> Charmap_Unicode_Variants_Iter {
	map_ := shared_font_unicode_charmap(self.font)
	if map_ == nil {
		return {}
	}
	limits := Cmap_Iter_Limits {
		max_char    = 0x10FFFF, // the last character
		glyph_count = shared_font_num_glyphs(self.font),
	}
	return {map_ = map_, mappings = sfnt_unicode_charmap_variant_mappings(map_, limits)}
}

// The next variation sequence and its glyph, skipping mappings to glyph 0.
charmap_unicode_variants_next :: proc(
	it: ^Charmap_Unicode_Variants_Iter,
) -> (
	codepoint: u32,
	selector: u32,
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	for {
		variant: Map_Variant
		codepoint, selector, variant = sfnt_unicode_charmap_variant_mappings_next(&it.mappings) or_return
		switch v in variant {
		case Map_Variant_Use_Default:
			found: bool
			glyph, found = sfnt_unicode_charmap_map(it.map_, codepoint)
			if !found {
				continue
			}
		case font_types.Glyph_Id:
			glyph = v
		}
		if glyph != font_types.GLYPH_ID_NOTDEF {
			return codepoint, selector, glyph, true
		}
	}
}

// The cursor of `charmap_encodings`: the SFNT encodings, then the others, each
// absent once it has been returned.
Charmap_Encodings_Iter :: struct {
	sfnt:                   Maybe(Encoding_Tables_Iter),
	unicode:                Maybe(Charmap_Encoding),
	native:                 Maybe(Charmap_Encoding),
	standalone_cff_unicode: Maybe(Charmap_Encoding),
}

// Returns the selectable character mappings of this font.
//
// More than one mapping can have the same kind. Keep the full
// `Charmap_Encoding` value to select a mapping with `charmap_map_code`.
charmap_encodings :: proc(self: Charmap) -> Charmap_Encodings_Iter {
	it: Charmap_Encodings_Iter
	if tables := shared_font_encodings(self.font); tables != nil {
		it.sfnt = encoding_tables_iter(tables)
	}
	kind := shared_font_kind(self.font)
	switch &k in kind {
	case ^Type1_Font:
		if len(k.unicode_charmap.mapping) != 0 {
			it.unicode = TYPE1_UNICODE_ENCODING
		}
		if encoding, ok := type1_font_encoding(k); ok {
			it.native = charmap_encoding_type1_native(type1_encoding_predefined(&encoding))
		}
	case Kind_Cff:
		if charmap_has_unicode(self) {
			it.standalone_cff_unicode = STANDALONE_CFF_UNICODE_ENCODING
		}
	case Kind_Sfnt:
	}
	return it
}

charmap_encodings_next :: proc(it: ^Charmap_Encodings_Iter) -> (encoding: Charmap_Encoding, ok: bool) {
	if sfnt, has_sfnt := &it.sfnt.?; has_sfnt {
		if encoding, ok = encoding_tables_iter_next(sfnt); ok {
			return
		}
		it.sfnt = nil
	}
	for part in ([3]^Maybe(Charmap_Encoding){&it.unicode, &it.native, &it.standalone_cff_unicode}) {
		if encoding, ok = part.?; ok {
			part^ = nil
			return
		}
	}
	return
}

// Maps a character code through a mapping returned by `charmap_encodings`.
//
// The code is interpreted in the selected encoding, without Unicode
// conversion. The encoding must come from this font. A mapping to glyph 0
// is treated as unmapped.
charmap_map_code :: proc(
	self: Charmap,
	encoding: Charmap_Encoding,
	code: u32,
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	kind := shared_font_kind(self.font)
	switch &k in kind {
	case ^Type1_Font:
		if encoding == TYPE1_UNICODE_ENCODING {
			return not_notdef(unicode_charmap_map(&k.unicode_charmap, code))
		}
		native := type1_font_encoding(k) or_return
		if encoding != charmap_encoding_type1_native(type1_encoding_predefined(&native)) {
			return
		}
		return not_notdef(type1_encoding_map(&native, support.try_int_cast(u8, code) or_return))
	case Kind_Cff:
		if encoding != STANDALONE_CFF_UNICODE_ENCODING {
			return
		}
		if map_ := shared_font_standalone_cff_unicode_charmap(self.font); map_ != nil {
			return not_notdef(unicode_charmap_map(map_, code))
		}
	case Kind_Sfnt:
		if tables := shared_font_encodings(self.font); tables != nil {
			return not_notdef(encoding_tables_map(tables, encoding, code))
		}
	}
	return
}

// The cursor of `charmap_codes`: the mappings of a Type 1, of a standalone CFF
// and of an SFNT font. A part is absent once it has ended.
Charmap_Codes_Iter :: struct {
	type1_unicode:          Maybe(Iter_Ps_Unicodes_Iter),
	type1_native:           Maybe(Type1_Encoding),
	type1_native_code:      u32, // the next code of `type1_native`, 256 at its end
	standalone_cff_unicode: Maybe(Iter_Ps_Unicodes_Iter),
	sfnt:                   Maybe(Encoding_Tables_Codes_Iter),
}

// Iterates over character codes and glyph IDs in the selected encoding.
//
// The `encoding` must come from this font's `charmap_encodings`.
// Codes are returned as stored in the encoding; Mac Roman conversion and
// symbol fallback are only used by the Unicode procs. Mappings to glyph
// 0 are omitted.
charmap_codes :: proc(self: Charmap, encoding: Charmap_Encoding) -> Charmap_Codes_Iter {
	it: Charmap_Codes_Iter
	kind := shared_font_kind(self.font)
	if font, is_type1 := kind.(^Type1_Font); is_type1 {
		if encoding == TYPE1_UNICODE_ENCODING {
			it.type1_unicode = iter_type1_unicodes(font)
		}
		native, ok := type1_font_encoding(font)
		if ok && encoding == charmap_encoding_type1_native(type1_encoding_predefined(&native)) {
			it.type1_native = native
		}
	}
	if encoding == STANDALONE_CFF_UNICODE_ENCODING {
		if map_ := shared_font_standalone_cff_unicode_charmap(self.font); map_ != nil {
			it.standalone_cff_unicode = iter_ps_unicodes(map_)
		}
	}
	if tables := shared_font_encodings(self.font); tables != nil {
		limits := Cmap_Iter_Limits {
			max_char    = max(u32),
			glyph_count = shared_font_num_glyphs(self.font),
		}
		it.sfnt = encoding_tables_codes(tables, encoding, limits)
	}
	return it
}

// The next code and its glyph, skipping mappings to glyph 0.
charmap_codes_next :: proc(it: ^Charmap_Codes_Iter) -> (code: u32, glyph: font_types.Glyph_Id, ok: bool) {
	for {
		if type1_unicode, has_unicode := &it.type1_unicode.?; has_unicode {
			code, glyph, ok = iter_ps_unicodes_next(type1_unicode)
			if !ok {
				it.type1_unicode = nil
				continue
			}
		} else if native, has_native := &it.type1_native.?; has_native {
			if it.type1_native_code > 255 {
				it.type1_native = nil
				continue
			}
			code = it.type1_native_code
			it.type1_native_code += 1
			glyph, ok = type1_encoding_map(native, u8(code))
			if !ok {
				continue
			}
		} else if cff_unicode, has_cff := &it.standalone_cff_unicode.?; has_cff {
			code, glyph, ok = iter_ps_unicodes_next(cff_unicode)
			if !ok {
				it.standalone_cff_unicode = nil
				continue
			}
		} else {
			sfnt := (&it.sfnt.?) or_return
			code, glyph = encoding_tables_codes_next(sfnt) or_return
		}
		if glyph != font_types.GLYPH_ID_NOTDEF {
			return code, glyph, true
		}
	}
}

// `map_` is nil for a font without a glyph-name map.
@(private = "file")
map_ps_batched :: proc(map_: ^Unicode_Charmap, codepoints: []u32, glyphs: []font_types.Glyph_Id) -> int {
	mapped := 0
	initial := true
	for i in 0 ..< min(len(codepoints), len(glyphs)) {
		glyph := font_types.GLYPH_ID_NOTDEF
		if map_ != nil {
			glyph, _ = unicode_charmap_map(map_, codepoints[i])
		}
		glyphs[i] = glyph
		initial &&= glyph != font_types.GLYPH_ID_NOTDEF
		mapped += int(initial)
	}
	return mapped
}

@(private = "file")
iter_type1_unicodes :: proc(font: ^Type1_Font) -> Iter_Ps_Unicodes_Iter {
	return iter_ps_unicodes(&font.unicode_charmap)
}

// The cursor of `iter_ps_unicodes`.
@(private = "file")
Iter_Ps_Unicodes_Iter :: struct {
	map_:      ^Unicode_Charmap, // Borrowed: valid while the font is.
	codepoint: u32, // the last character returned
}

@(private = "file")
iter_ps_unicodes :: proc(map_: ^Unicode_Charmap) -> Iter_Ps_Unicodes_Iter {
	// Each character after the last, as FreeType steps through a charmap
	// built from glyph names. No glyph maps to zero, so the first is the
	// one after it. A character mapped to glyph zero ends the walk, as it
	// ends FreeType's.
	return {map_ = map_}
}

// The next character and its glyph.
@(private = "file")
iter_ps_unicodes_next :: proc(it: ^Iter_Ps_Unicodes_Iter) -> (codepoint: u32, glyph: font_types.Glyph_Id, ok: bool) {
	codepoint, glyph = unicode_charmap_next_char(it.map_, it.codepoint) or_return
	it.codepoint = codepoint
	return codepoint, glyph, glyph != font_types.GLYPH_ID_NOTDEF
}

// The character encoding of a font mapping.
//
// Values match FreeType's `FT_Encoding` tags. Multiple mappings can have
// the same kind, so use the full `Charmap_Encoding` to select one.
Encoding_Kind :: enum u32 {
	// An unclassified mapping.
	None           = 0,
	// Microsoft symbol encoding.
	Ms_Symbol      = 0x7379_6d62,
	// Unicode encoding.
	Unicode        = 0x756e_6963,
	// Shift JIS encoding.
	Sjis           = 0x736a_6973,
	// Simplified Chinese encoding.
	Prc            = 0x6762_2020,
	// Traditional Chinese encoding.
	Big5           = 0x6269_6735,
	// Wansung encoding.
	Wansung        = 0x7761_6e73,
	// Johab encoding.
	Johab          = 0x6a6f_6861,
	// Adobe Standard encoding.
	Adobe_Standard = 0x4144_4f42,
	// Adobe Expert encoding.
	Adobe_Expert   = 0x4144_4245,
	// Adobe Custom encoding.
	Adobe_Custom   = 0x4144_4243,
	// Adobe Latin 1 encoding.
	Adobe_Latin1   = 0x6c61_7431,
	// Apple Roman encoding.
	Apple_Roman    = 0x6172_6d6e,
}

// A selectable character mapping of a font.
//
// This fixed-size value contains no borrowed data. It is a key for the font
// that produced it; passing it to another font has no defined mapping.
Charmap_Encoding :: struct {
	kind:        Encoding_Kind,
	index:       u32,
	platform_id: u16,
	encoding_id: u16,
}

#assert(size_of(Charmap_Encoding) == 12)

@(private = "file")
CHARMAP_ENCODING_DMAP :: u32(1 << 31)
@(private = "file")
CHARMAP_ENCODING_BARE_CFF_UNICODE :: max(u32) - 3
@(private = "file")
CHARMAP_ENCODING_BARE_CFF_NATIVE :: max(u32) - 2
@(private = "file")
CHARMAP_ENCODING_TYPE1_UNICODE :: max(u32) - 1
@(private = "file")
CHARMAP_ENCODING_TYPE1_NATIVE :: max(u32)

// Returns the tag of the table that holds this encoding's record, `cmap`
// or `DMAP`, and the index of the record within that table.
//
// `ok` is false for an encoding from a Type 1 or standalone CFF font.
charmap_encoding_sfnt_index :: proc(self: Charmap_Encoding) -> (tag: font_types.Tag, index: u32, ok: bool) {
	// The DMAP bit is set on the standalone CFF and Type 1 values too, so
	// records end below them.
	if self.index >= CHARMAP_ENCODING_BARE_CFF_UNICODE {
		return
	}
	in_dmap := self.index & CHARMAP_ENCODING_DMAP != 0
	tag = DMAP_TAG if in_dmap else CMAP_TAG
	return tag, self.index &~ CHARMAP_ENCODING_DMAP, true
}

// Returns the SFNT platform and encoding identifiers, if applicable.
charmap_encoding_sfnt_ids :: proc(self: Charmap_Encoding) -> (platform_id: u16, encoding_id: u16, ok: bool) {
	_, _ = charmap_encoding_sfnt_index(self) or_return
	return self.platform_id, self.encoding_id, true
}

// The key of a Type 1 font's Unicode mapping.
@(private)
TYPE1_UNICODE_ENCODING :: Charmap_Encoding {
	kind  = .Unicode,
	index = CHARMAP_ENCODING_TYPE1_UNICODE,
}

@(private)
charmap_encoding_type1_native :: proc(predefined: Maybe(Predefined_Encoding)) -> Charmap_Encoding {
	kind := Encoding_Kind.Adobe_Custom
	if encoding, ok := predefined.?; ok {
		switch encoding {
		case .Standard:
			kind = .Adobe_Standard
		case .Expert:
			kind = .Adobe_Expert
		case .Iso_Latin1:
			kind = .Adobe_Latin1
		}
	}
	return {kind = kind, index = CHARMAP_ENCODING_TYPE1_NATIVE}
}

@(private)
STANDALONE_CFF_UNICODE_ENCODING :: Charmap_Encoding {
	kind  = .Unicode,
	index = CHARMAP_ENCODING_BARE_CFF_UNICODE,
}

@(private)
charmap_encoding_standalone_cff_native :: proc(predefined: Maybe(Predefined_Encoding)) -> Charmap_Encoding {
	encoding := charmap_encoding_type1_native(predefined)
	encoding.index = CHARMAP_ENCODING_BARE_CFF_NATIVE
	return encoding
}

// Parsed, selectable SFNT character mappings, indexed by table and encoding
// record. Destroy with `encoding_tables_destroy`.
@(private)
Encoding_Tables :: struct {
	cmap: [dynamic]Maybe(Encoding_Table), // Owned.
	dmap: [dynamic]Maybe(Encoding_Table), // Owned.
}

@(private = "file")
Encoding_Table :: struct {
	encoding: Charmap_Encoding,
	subtable: Cmap_Subtable,
	delta:    Maybe(Cmap_Subtable),
}

// Returns memory from `allocator`; free with `encoding_tables_destroy`. The
// result borrows the tables of `font`.
@(private)
encoding_tables_read :: proc(font: ^Tables, allocator := context.allocator) -> Encoding_Tables {
	read :: proc(cmap: ^Maybe(Cmap), source: u32, allocator: runtime.Allocator) -> [dynamic]Maybe(Encoding_Table) {
		tables := make([dynamic]Maybe(Encoding_Table), allocator)
		if table, has_table := &cmap.?; has_table {
			for record, index in cmap_encoding_records(table) {
				entry: Maybe(Encoding_Table)
				if read_table, ok := encoding_table_read(u32(index) | source, record, cmap_offset_data(table)); ok {
					entry = read_table
				}
				append(&tables, entry)
			}
		}
		return tables
	}
	dmap: Maybe(Cmap)
	if table, err := table_provider_dmap(font); err == nil {
		dmap = dmap_as_cmap(&table)
	}
	cmap: Maybe(Cmap)
	if table, err := table_provider_cmap(font); err == nil {
		cmap = table
	}
	tables := Encoding_Tables {
		cmap = read(&cmap, 0, allocator),
		dmap = read(&dmap, CHARMAP_ENCODING_DMAP, allocator),
	}
	unicode_delta: ^Encoding_Table
	if table, has_table := &dmap.?; has_table {
		if index, _, _, found := cmap_best_subtable(table); found && int(index) < len(tables.dmap) {
			if entry, ok := &tables.dmap[index].?; ok && entry.encoding.kind == .Unicode {
				unicode_delta = entry
			}
		}
	}
	for &base_entry in tables.cmap {
		base := (&base_entry.?) or_continue
		delta: ^Encoding_Table
		if base.encoding.kind == .Unicode {
			delta = unicode_delta
		}
		if delta == nil {
			for &entry in tables.dmap {
				if candidate, ok := &entry.?; ok && same_sfnt_ids(candidate.encoding, base.encoding) {
					delta = candidate
					break
				}
			}
		}
		if delta == nil {
			for &entry in tables.dmap {
				if candidate, ok := &entry.?; ok && encodings_match(candidate.encoding, base.encoding) {
					delta = candidate
					break
				}
			}
		}
		if delta != nil {
			base.delta = delta.subtable
		}
	}
	return tables
}

@(private)
encoding_tables_destroy :: proc(self: ^Encoding_Tables) {
	delete(self.cmap)
	delete(self.dmap)
	self^ = {}
}

// The cursor of `encoding_tables_iter`.
@(private)
Encoding_Tables_Iter :: struct {
	tables:  ^Encoding_Tables, // Borrowed: valid while the font is.
	index:   int, // the next entry of `tables.cmap`, then of `tables.dmap`
	in_dmap: bool,
}

@(private)
encoding_tables_iter :: proc(self: ^Encoding_Tables) -> Encoding_Tables_Iter {
	return {tables = self}
}

@(private)
encoding_tables_iter_next :: proc(it: ^Encoding_Tables_Iter) -> (encoding: Charmap_Encoding, ok: bool) {
	for !it.in_dmap {
		if it.index >= len(it.tables.cmap) {
			it.in_dmap = true
			it.index = 0
			break
		}
		entry := it.tables.cmap[it.index]
		it.index += 1
		table := entry.? or_continue
		return table.encoding, true
	}
	next: for it.index < len(it.tables.dmap) {
		entry := it.tables.dmap[it.index]
		it.index += 1
		delta := entry.? or_continue
		for base_entry in it.tables.cmap {
			if base, has_base := base_entry.?; has_base && encodings_match(base.encoding, delta.encoding) {
				continue next
			}
		}
		return delta.encoding, true
	}
	return
}

// The table `encoding` names, or nil.
@(private = "file")
encoding_tables_table :: proc(self: ^Encoding_Tables, encoding: Charmap_Encoding) -> ^Encoding_Table {
	tag, index, ok := charmap_encoding_sfnt_index(encoding)
	if !ok {
		return nil
	}
	tables := self.dmap[:] if tag == DMAP_TAG else self.cmap[:]
	if int(index) >= len(tables) {
		return nil
	}
	table, has_table := &tables[index].?
	if !has_table || table.encoding != encoding {
		return nil
	}
	return table
}

@(private)
encoding_tables_map :: proc(
	self: ^Encoding_Tables,
	encoding: Charmap_Encoding,
	code: u32,
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	table := encoding_tables_table(self, encoding)
	if table == nil {
		return
	}
	if delta, has_delta := &table.delta.?; has_delta {
		if glyph, ok = not_notdef(cmap_subtable_map_codepoint(delta, code)); ok {
			return
		}
	}
	return cmap_subtable_map_codepoint(&table.subtable, code)
}

// The cursor of `encoding_tables_codes`: the mappings of the table's `DMAP`
// override, then those of its own subtable that the override lacks.
@(private = "file")
Encoding_Tables_Codes_Iter :: struct {
	table:    ^Encoding_Table, // Borrowed: valid while the font is; nil when the encoding names no table.
	delta:    Maybe(Iter_Subtable_Iter), // absent once it has ended
	subtable: Iter_Subtable_Iter,
}

@(private = "file")
encoding_tables_codes :: proc(
	self: ^Encoding_Tables,
	encoding: Charmap_Encoding,
	limits: Cmap_Iter_Limits,
) -> Encoding_Tables_Codes_Iter {
	table := encoding_tables_table(self, encoding)
	if table == nil {
		return {}
	}
	it := Encoding_Tables_Codes_Iter {
		table    = table,
		subtable = iter_subtable(&table.subtable, limits),
	}
	if delta, has_delta := &table.delta.?; has_delta {
		it.delta = iter_subtable(delta, limits)
	}
	return it
}

@(private = "file")
encoding_tables_codes_next :: proc(
	it: ^Encoding_Tables_Codes_Iter,
) -> (
	code: u32,
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	if it.table == nil {
		return
	}
	for {
		delta := (&it.delta.?) or_break
		code, glyph, ok = iter_subtable_next(delta)
		if !ok {
			it.delta = nil
			break
		}
		if glyph != font_types.GLYPH_ID_NOTDEF {
			return
		}
	}
	for {
		code, glyph = iter_subtable_next(&it.subtable) or_return
		if delta, has_delta := &it.table.delta.?; has_delta {
			if _, overridden := not_notdef(cmap_subtable_map_codepoint(delta, code)); overridden {
				continue
			}
		}
		return code, glyph, true
	}
}

// The cursor of `iter_subtable`: the subtable's own iterator, then, for a
// format 0 subtable, each code from 0 to 255 again.
@(private = "file")
Iter_Subtable_Iter :: struct {
	subtable: ^Cmap_Subtable, // Borrowed: valid while the font is; nil in the zero value.
	iter:     Cmap_Subtable_Iter,
	code:     u32, // the next code of the second part, 256 at its end
}

@(private = "file")
iter_subtable :: proc(subtable: ^Cmap_Subtable, limits: Cmap_Iter_Limits) -> Iter_Subtable_Iter {
	return {subtable = subtable, iter = cmap_subtable_iter_with_limits(subtable, limits)}
}

@(private = "file")
iter_subtable_next :: proc(it: ^Iter_Subtable_Iter) -> (code: u32, glyph: font_types.Glyph_Id, ok: bool) {
	if code, glyph, ok = cmap_subtable_iter_next(&it.iter); ok {
		return
	}
	if _, is_format0 := it.subtable.(Cmap0); is_format0 {
		for it.code <= 255 {
			code = it.code
			it.code += 1
			if glyph, ok = cmap_subtable_map_codepoint(it.subtable, code); ok {
				return
			}
		}
	}
	return 0, 0, false
}

// Reads the record's subtable; `ok` is false for one that cannot be read or
// whose format maps no codes.
@(private = "file")
encoding_table_read :: proc(
	index: u32,
	record: Encoding_Record,
	data: Font_Data,
) -> (
	table: Encoding_Table,
	ok: bool,
) {
	subtable, err := encoding_record_subtable(record, data)
	if err != nil {
		return
	}
	switch _ in subtable {
	case Cmap0, Cmap4, Cmap6, Cmap10, Cmap12, Cmap13:
	case Cmap2, Cmap8, Cmap14, Cmap15:
		return
	}
	platform := encoding_record_platform_id(record)
	id := encoding_record_encoding_id(record)
	kind := Encoding_Kind.None
	#partial switch platform {
	case .Unicode, .ISO:
		kind = .Unicode
	case .Macintosh:
		if id == 0 {
			kind = .Apple_Roman
		}
	case .Windows:
		switch id {
		case 0:
			kind = .Ms_Symbol
		case 1, 10:
			kind = .Unicode
		case 2:
			kind = .Sjis
		case 3:
			kind = .Prc
		case 4:
			kind = .Big5
		case 5:
			kind = .Wansung
		case 6:
			kind = .Johab
		}
	}
	return {
			encoding = Charmap_Encoding{kind = kind, index = index, platform_id = u16(platform), encoding_id = id},
			subtable = subtable,
		},
		true
}

// The selected cmap subtables and the metadata needed to use them. It owns no
// memory.
@(private)
Sfnt_Unicode_Charmap :: struct {
	cmap: Unicode_Subtables,
	dmap: Unicode_Subtables,
}

@(private = "file")
Unicode_Subtables :: struct {
	subtable:     Maybe(Cmap_Subtable),
	vs_subtable:  Maybe(Uvs_Subtable),
	is_symbol:    bool,
	is_mac_roman: bool,
}

// The result borrows the tables of `font`.
@(private)
sfnt_unicode_charmap_read :: proc(font: ^Tables) -> Sfnt_Unicode_Charmap {
	cmap, dmap: Maybe(Cmap)
	if table, err := table_provider_cmap(font); err == nil {
		cmap = table
	}
	if table, err := table_provider_dmap(font); err == nil {
		dmap = dmap_as_cmap(&table)
	}
	return {cmap = unicode_subtables_read(cmap), dmap = unicode_subtables_read(dmap)}
}

@(private)
sfnt_unicode_charmap_map :: proc(
	self: ^Sfnt_Unicode_Charmap,
	codepoint: u32,
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	if glyph, ok = not_notdef(unicode_subtables_map(&self.dmap, codepoint)); ok {
		return
	}
	return unicode_subtables_map(&self.cmap, codepoint)
}

// Writes the mapping of each codepoint to its slot and returns the
// number of initial consecutive nonzero mappings.
//
// `DMAP` overrides `cmap` codepoint by codepoint, so only a font without
// one runs through the cached lookups of a single subtable.
@(private = "file")
sfnt_unicode_charmap_map_batched :: proc(
	self: ^Sfnt_Unicode_Charmap,
	codepoints: []u32,
	glyphs: []font_types.Glyph_Id,
) -> int {
	if self.dmap.subtable == nil {
		return unicode_subtables_map_batched(&self.cmap, codepoints, glyphs)
	}
	mapped := 0
	initial := true
	for i in 0 ..< min(len(codepoints), len(glyphs)) {
		glyphs[i] = or_notdef(sfnt_unicode_charmap_map(self, codepoints[i]))
		initial &&= glyphs[i] != font_types.GLYPH_ID_NOTDEF
		mapped += int(initial)
	}
	return mapped
}

@(private)
sfnt_unicode_charmap_map_variant :: proc(
	self: ^Sfnt_Unicode_Charmap,
	codepoint: u32,
	selector: u32,
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	variant: Map_Variant
	found := false
	if table, has_table := &self.dmap.vs_subtable.?; has_table {
		variant, found = uvs_subtable_map_variant(table, codepoint, selector)
	}
	if !found {
		table := (&self.cmap.vs_subtable.?) or_return
		variant = uvs_subtable_map_variant(table, codepoint, selector) or_return
	}
	switch v in variant {
	case Map_Variant_Use_Default:
		return sfnt_unicode_charmap_map(self, codepoint)
	case font_types.Glyph_Id:
		return v, true
	}
	return
}

// The cursor of `sfnt_unicode_charmap_iter`: the `DMAP` mappings, then the
// `cmap` mappings of the codepoints `DMAP` does not map.
@(private = "file")
Sfnt_Unicode_Charmap_Iter :: struct {
	map_: ^Sfnt_Unicode_Charmap, // Borrowed: valid while the font is.
	dmap: Maybe(Unicode_Subtables_Iter), // absent once it has ended
	cmap: Unicode_Subtables_Iter,
}

@(private = "file")
sfnt_unicode_charmap_iter :: proc(self: ^Sfnt_Unicode_Charmap, limits: Cmap_Iter_Limits) -> Sfnt_Unicode_Charmap_Iter {
	return {
		map_ = self,
		dmap = unicode_subtables_iter(&self.dmap, limits),
		cmap = unicode_subtables_iter(&self.cmap, limits),
	}
}

@(private = "file")
sfnt_unicode_charmap_iter_next :: proc(
	it: ^Sfnt_Unicode_Charmap_Iter,
) -> (
	codepoint: u32,
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	for {
		dmap := (&it.dmap.?) or_break
		codepoint, glyph, ok = unicode_subtables_iter_next(dmap)
		if !ok {
			it.dmap = nil
			break
		}
		if glyph != font_types.GLYPH_ID_NOTDEF {
			return
		}
	}
	for {
		codepoint, glyph = unicode_subtables_iter_next(&it.cmap) or_return
		if _, overridden := not_notdef(unicode_subtables_map(&it.map_.dmap, codepoint)); !overridden {
			return codepoint, glyph, true
		}
	}
}

// The cursor of `sfnt_unicode_charmap_variant_mappings`: the sequences of
// `DMAP`, then those of `cmap` that `DMAP` lacks. A part is absent once it has
// ended.
@(private = "file")
Sfnt_Unicode_Charmap_Variant_Mappings_Iter :: struct {
	map_: ^Sfnt_Unicode_Charmap, // Borrowed: valid while the font is; nil in the zero value.
	dmap: Maybe(Uvs_Subtable_Iter),
	cmap: Maybe(Uvs_Subtable_Iter),
}

@(private = "file")
sfnt_unicode_charmap_variant_mappings :: proc(
	self: ^Sfnt_Unicode_Charmap,
	limits: Cmap_Iter_Limits,
) -> Sfnt_Unicode_Charmap_Variant_Mappings_Iter {
	it := Sfnt_Unicode_Charmap_Variant_Mappings_Iter {
		map_ = self,
	}
	if table, has_table := &self.dmap.vs_subtable.?; has_table {
		it.dmap = uvs_subtable_iter_with_limits(table, limits)
	}
	if table, has_table := &self.cmap.vs_subtable.?; has_table {
		it.cmap = uvs_subtable_iter_with_limits(table, limits)
	}
	return it
}

@(private = "file")
sfnt_unicode_charmap_variant_mappings_next :: proc(
	it: ^Sfnt_Unicode_Charmap_Variant_Mappings_Iter,
) -> (
	codepoint: u32,
	selector: u32,
	variant: Map_Variant,
	ok: bool,
) {
	if dmap, has_dmap := &it.dmap.?; has_dmap {
		codepoint, selector, variant, ok = uvs_subtable_iter_next(dmap)
		if ok {
			return
		}
		it.dmap = nil
	}
	cmap := (&it.cmap.?) or_return
	for {
		codepoint, selector, variant, ok = uvs_subtable_iter_next(cmap)
		if !ok {
			it.cmap = nil
			return
		}
		if table, has_table := &it.map_.dmap.vs_subtable.?; has_table {
			if _, overridden := uvs_subtable_map_variant(table, codepoint, selector); overridden {
				continue
			}
		}
		return
	}
}

// `cmap` is nil for a font without the table.
@(private = "file")
unicode_subtables_read :: proc(cmap: Maybe(Cmap)) -> Unicode_Subtables {
	cmap, ok := cmap.?
	if !ok {
		return {}
	}
	self: Unicode_Subtables
	if _, record, subtable, found := cmap_best_subtable(&cmap); found {
		self.subtable = subtable
		self.is_symbol = encoding_record_is_symbol(record)
		self.is_mac_roman = encoding_record_is_mac_roman(record)
	}
	if _, subtable, found := cmap_uvs_subtable(&cmap); found {
		self.vs_subtable = subtable
	}
	return self
}

@(private = "file")
unicode_subtables_map :: proc(self: ^Unicode_Subtables, codepoint: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	subtable := (&self.subtable.?) or_return
	return unicode_subtables_map_with(self, codepoint, subtable, cmap_subtable_map_codepoint)
}

// Maps `codepoint` with `lookup`, which gets `env`, through the Mac Roman
// conversion and the symbol fallback. `lookup` is a constant because every
// character of a text runs through this.
@(private = "file")
unicode_subtables_map_with :: #force_inline proc(
	self: ^Unicode_Subtables,
	codepoint: u32,
	env: ^$E,
	$lookup: proc(env: ^E, codepoint: u32) -> (font_types.Glyph_Id, bool),
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	codepoint := codepoint
	// A codepoint Mac Roman cannot encode maps to nothing.
	if self.is_mac_roman && codepoint > 0x7f {
		// Not a character: above U+10FFFF, or a surrogate.
		if codepoint > 0x10FFFF || (0xD800 <= codepoint && codepoint <= 0xDFFF) {
			return
		}
		codepoint = u32(mac_roman_mapping_encode(Mac_Roman_Mapping{}, rune(codepoint)) or_return)
	}
	glyph, ok = lookup(env, codepoint)
	if (!ok || glyph == font_types.GLYPH_ID_NOTDEF) && self.is_symbol && codepoint <= 0xff {
		return lookup(env, 0xf000 + codepoint)
	}
	return
}

@(private = "file")
unicode_subtables_map_batched :: proc(
	self: ^Unicode_Subtables,
	codepoints: []u32,
	glyphs: []font_types.Glyph_Id,
) -> int {
	mapped := 0
	initial := true
	subtable, has_subtable := &self.subtable.?
	if !has_subtable {
		slice.fill(glyphs[:min(len(codepoints), len(glyphs))], font_types.GLYPH_ID_NOTDEF)
		return 0
	}
	#partial switch &table in subtable {
	case Cmap4:
		Env :: struct {
			subtable: ^Cmap4, // Borrowed: valid for the call.
			cached:   Maybe(Cmap4_Segment),
		}
		env := Env {
			subtable = &table,
		}
		lookup :: proc(env: ^Env, codepoint: u32) -> (font_types.Glyph_Id, bool) {
			return cmap4_map_codepoint_cached(env.subtable, codepoint, &env.cached)
		}
		for i in 0 ..< min(len(codepoints), len(glyphs)) {
			glyphs[i] = or_notdef(unicode_subtables_map_with(self, codepoints[i], &env, lookup))
			initial &&= glyphs[i] != font_types.GLYPH_ID_NOTDEF
			mapped += int(initial)
		}
	case Cmap12:
		Env :: struct {
			subtable: ^Cmap12, // Borrowed: valid for the call.
			cached:   Maybe(Cmap12_Group),
		}
		env := Env {
			subtable = &table,
		}
		lookup :: proc(env: ^Env, codepoint: u32) -> (font_types.Glyph_Id, bool) {
			return cmap12_map_codepoint_cached(env.subtable, codepoint, &env.cached)
		}
		for i in 0 ..< min(len(codepoints), len(glyphs)) {
			glyphs[i] = or_notdef(unicode_subtables_map_with(self, codepoints[i], &env, lookup))
			initial &&= glyphs[i] != font_types.GLYPH_ID_NOTDEF
			mapped += int(initial)
		}
	case:
		for i in 0 ..< min(len(codepoints), len(glyphs)) {
			glyphs[i] = or_notdef(
				unicode_subtables_map_with(self, codepoints[i], subtable, cmap_subtable_map_codepoint),
			)
			initial &&= glyphs[i] != font_types.GLYPH_ID_NOTDEF
			mapped += int(initial)
		}
	}
	return mapped
}

// The cursor of `unicode_subtables_iter`: the decoded Mac Roman codes of a Mac
// Roman subtable, or the mappings of any other.
@(private = "file")
Unicode_Subtables_Iter :: struct {
	map_:   ^Unicode_Subtables, // Borrowed: valid while the font is.
	roman:  u32, // the next Mac Roman code, 256 at the end; not a Mac Roman subtable's is 256
	normal: Cmap_Subtable_Iter,
}

@(private = "file")
unicode_subtables_iter :: proc(self: ^Unicode_Subtables, limits: Cmap_Iter_Limits) -> Unicode_Subtables_Iter {
	it := Unicode_Subtables_Iter {
		map_  = self,
		roman = 0 if self.is_mac_roman else 256,
	}
	if subtable, has_subtable := &self.subtable.?; has_subtable && !self.is_mac_roman {
		it.normal = cmap_subtable_iter_with_limits(subtable, limits)
	}
	return it
}

@(private = "file")
unicode_subtables_iter_next :: proc(
	it: ^Unicode_Subtables_Iter,
) -> (
	codepoint: u32,
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	for it.roman <= 255 {
		codepoint = u32(mac_roman_mapping_decode(Mac_Roman_Mapping{}, u8(it.roman)))
		it.roman += 1
		if glyph, ok = unicode_subtables_map(it.map_, codepoint); ok {
			return
		}
	}
	return cmap_subtable_iter_next(&it.normal)
}

// The result of a lookup, with glyph 0 as unmapped.
@(private = "file")
not_notdef :: #force_inline proc "contextless" (glyph: font_types.Glyph_Id, ok: bool) -> (font_types.Glyph_Id, bool) {
	if !ok || glyph == font_types.GLYPH_ID_NOTDEF {
		return font_types.GLYPH_ID_NOTDEF, false
	}
	return glyph, true
}

// The result of a lookup, with glyph 0 for unmapped.
@(private = "file")
or_notdef :: #force_inline proc "contextless" (glyph: font_types.Glyph_Id, ok: bool) -> font_types.Glyph_Id {
	return glyph if ok else font_types.GLYPH_ID_NOTDEF
}

// Whether the two have the same SFNT identifiers, or both none.
@(private = "file")
same_sfnt_ids :: proc(a, b: Charmap_Encoding) -> bool {
	a_platform, a_id, a_ok := charmap_encoding_sfnt_ids(a)
	b_platform, b_id, b_ok := charmap_encoding_sfnt_ids(b)
	return a_ok == b_ok && a_platform == b_platform && a_id == b_id
}

// Whether a `DMAP` encoding overrides a `cmap` one: the two are of one kind,
// and unclassified ones have the same identifiers.
@(private = "file")
encodings_match :: proc(a, b: Charmap_Encoding) -> bool {
	return a.kind == b.kind && (b.kind != .None || same_sfnt_ids(a, b))
}
