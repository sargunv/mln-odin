package mln_third_party_read_fonts

// Unicode character map generated from glyph names.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

// Used to mark variant glyphs such as A.alt.
@(private)
VARIANT_BIT :: u32(0x80000000)

// A Unicode charmap built from glyph names.
//
// Nothing here builds one: a font's charmap is the empty zero value. Free one
// that holds entries with `unicode_charmap_destroy`.
Unicode_Charmap :: struct {
	mapping: [dynamic]Unicode_Charmap_Mapping, // Owned.
}

// A character, with `VARIANT_BIT` set for a variant glyph, and its glyph.
Unicode_Charmap_Mapping :: struct {
	codepoint: u32,
	glyph:     font_types.Glyph_Id,
}

// Frees the entries. Leaves the empty charmap.
unicode_charmap_destroy :: proc(self: ^Unicode_Charmap) {
	delete(self.mapping)
	self^ = {}
}

// Returns the glyph id for the given character; `ok` is false if it has none.
//
// A base glyph is preferred, and a variant is used where the font has no base
// glyph for the character.
unicode_charmap_map :: proc(self: ^Unicode_Charmap, ch: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psnames/psmodule.c#L412>
	glyph, ok, _ = unicode_charmap_search(self, ch, false)
	return
}

// Returns the first character above `ch` that has a glyph, and the glyph; `ok`
// is false if there is none.
//
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psnames/psmodule.c#L456>
@(private)
unicode_charmap_next_char :: proc(
	self: ^Unicode_Charmap,
	ch: u32,
) -> (
	next: u32,
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	next_ch, overflow := intrinsics.overflow_add(ch, 1)
	if overflow {
		return
	}
	found_glyph, found, min_ := unicode_charmap_search(self, next_ch, true)
	if found {
		return next_ch, found_glyph, true
	}
	// The first entry above, which is a base glyph where there is
	// one, since bases sort first.
	if min_ < len(self.mapping) {
		entry := self.mapping[min_]
		return entry.codepoint & ~VARIANT_BIT, entry.glyph, true
	}
	return
}

// Searches for `ch` as FreeType does, returning the glyph found (`found` false
// for none) and the index of the first entry at or above `ch`.
//
// The search keeps a variant until it finds the base glyph, and after each step
// predicts the next entry as in a run of consecutive characters. Where several
// glyphs share a character, the predictions decide which is found. A step below
// the current entry is a large unsigned step forwards. FreeType's `char_next`
// keeps a 32 bit index, so the step wraps around to the entry below:
// `wrapping_index` does the same. Its `char_index` keeps a pointer, which on 64
// bit targets lands past the end, as the index does here without
// `wrapping_index`.
@(private = "file")
unicode_charmap_search :: proc(
	self: ^Unicode_Charmap,
	ch: u32,
	wrapping_index: bool,
) -> (
	glyph: font_types.Glyph_Id,
	found: bool,
	min_: int,
) {
	entries := self.mapping[:]
	max_ := len(entries)
	mid := min_ + ((max_ - min_) >> 1)
	result: Maybe(font_types.Glyph_Id)
	for min_ < max_ && mid < len(entries) {
		value, entry_glyph := entries[mid].codepoint, entries[mid].glyph
		if value == ch {
			return entry_glyph, true, min_
		}
		base := value & ~VARIANT_BIT
		if base == ch {
			// Remember the variant but keep looking for a base glyph.
			result = entry_glyph
		}
		if base < ch {
			min_ = mid + 1
		} else {
			max_ = mid
		}
		// A reasonable prediction in a run of consecutive characters. Wraps
		// where `ch` is below `base`.
		step := ch - base
		if wrapping_index {
			mid = int(u32(mid) + step)
		} else {
			mid = intrinsics.saturating_add(mid, int(step))
		}
		if mid >= max_ || mid < min_ {
			mid = min_ + ((max_ - min_) >> 1)
		}
	}
	glyph, found = result.?
	return glyph, found, min_
}
