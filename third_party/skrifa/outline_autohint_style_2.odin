package mln_third_party_skrifa

// Styles, scripts and glyph style mapping.
//
// `Glyph_Style` and `Glyph_Style_Map` are in `outline_autohint_style.odin`, and
// the tables of classes and ranges in `generated_autohint_styles.odin`.

import "core:mem"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// The following flags roughly correspond to those defined in FreeType
// here: https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afglobal.h#L76
// but with different values because we intend to store "meta style"
// information differently.

@(private = "file")
GLYPH_STYLE_STYLE_INDEX_MASK :: u16(0xFF)
@(private = "file")
GLYPH_STYLE_UNASSIGNED :: GLYPH_STYLE_STYLE_INDEX_MASK
// A non-base character, perhaps more commonly referred to as a "mark"
@(private)
GLYPH_STYLE_NON_BASE :: u16(0x100)
@(private = "file")
GLYPH_STYLE_DIGIT :: u16(0x200)
// Used as intermediate state to mark when a glyph appears as GSUB output
// for a given script
@(private = "file")
GLYPH_STYLE_FROM_GSUB_OUTPUT :: u16(0x8000)

// Returns true if this glyph doesn't have an assigned style.
glyph_style_is_unassigned :: proc(self: Glyph_Style) -> bool {
	return (u16(self) & GLYPH_STYLE_STYLE_INDEX_MASK) == GLYPH_STYLE_UNASSIGNED
}

// Returns true if this glyph is a non-base (usually a mark).
glyph_style_is_non_base :: proc(self: Glyph_Style) -> bool {
	return (u16(self) & GLYPH_STYLE_NON_BASE) != 0
}

// Returns true if this glyph is a digit.
glyph_style_is_digit :: proc(self: Glyph_Style) -> bool {
	return (u16(self) & GLYPH_STYLE_DIGIT) != 0
}

// Returns the associated style class for this glyph, nil if it has none. The
// class is static.
glyph_style_class :: proc(self: Glyph_Style) -> ^Style_Class {
	index, ok := glyph_style_style_index(self)
	if !ok {
		return nil
	}
	return style_class_from_index(index)
}

// Returns the index of the style class for this class.
glyph_style_style_index :: proc(self: Glyph_Style) -> (index: u16, ok: bool) {
	ix := u16(self) & GLYPH_STYLE_STYLE_INDEX_MASK
	if ix != GLYPH_STYLE_UNASSIGNED {
		return ix, true
	}
	return 0, false
}

@(private = "file")
glyph_style_maybe_assign :: proc(self: ^Glyph_Style, other: Glyph_Style) {
	// FreeType walks the style array in order so earlier styles
	// have precedence. Since we walk the cmap and binary search
	// on the full range mapping, our styles are mapped in a
	// different order. This check allows us to replace a currently
	// mapped style if the new style index is lower which matches
	// FreeType's behavior.
	//
	// Note that we keep the extra bits because FreeType allows
	// setting the NON_BASE bit to an already mapped style.
	if (u16(other) & GLYPH_STYLE_STYLE_INDEX_MASK) <= (u16(self^) & GLYPH_STYLE_STYLE_INDEX_MASK) {
		self^ = Glyph_Style((u16(self^) & ~GLYPH_STYLE_STYLE_INDEX_MASK) | u16(other))
	}
}

@(private)
glyph_style_set_from_gsub_output :: proc(self: ^Glyph_Style) {
	self^ |= Glyph_Style(GLYPH_STYLE_FROM_GSUB_OUTPUT)
}

@(private)
glyph_style_clear_from_gsub :: proc(self: ^Glyph_Style) {
	self^ &= ~Glyph_Style(GLYPH_STYLE_FROM_GSUB_OUTPUT)
}

// Assign a style if we've been marked as GSUB output _and_ the
// we don't currently have an assigned style.
//
// This also clears the GSUB output bit.
//
// Returns `true` if this style was applied.
@(private)
glyph_style_maybe_assign_gsub_output_style :: proc(self: ^Glyph_Style, style: ^Style_Class) -> bool {
	style_ix := u16(style.index)
	if (u16(self^) & GLYPH_STYLE_FROM_GSUB_OUTPUT) != 0 && glyph_style_is_unassigned(self^) {
		glyph_style_clear_from_gsub(self)
		self^ = Glyph_Style((u16(self^) & ~GLYPH_STYLE_STYLE_INDEX_MASK) | style_ix)
		return true
	}
	return false
}

// The unassigned style.
GLYPH_STYLE_DEFAULT :: Glyph_Style(GLYPH_STYLE_UNASSIGNED)

// Computes a new glyph style map for the given glyph count and character
// map.
//
// Roughly based on <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afglobal.c#L126>
//
// Returns memory from `allocator`; free with `glyph_style_map_destroy`, or
// share the map behind its `Arc` (`Glyph_Style_Map`).
@(private)
glyph_style_map_make :: proc(glyph_count: u32, shaper: ^Shaper, allocator := context.allocator) -> Glyph_Style_Map {
	Env :: struct {
		glyph_count: u32,
		shaper:      ^Shaper,
		allocator:   mem.Allocator,
	}
	lookup_count := int(shaper_lookup_count(shaper))
	if lookup_count > 0 {
		// If we're processing lookups, allocate some temporary memory to
		// store the visited set
		lookup_set_byte_size := (lookup_count + 7) / 8
		env := Env{glyph_count, shaper, allocator}
		return read_fonts.with_scratch(lookup_set_byte_size, proc(bytes_: []u8, env: ^Env) -> Glyph_Style_Map {
				return glyph_style_map_make_inner(
					env.glyph_count,
					env.shaper,
					Visited_Lookup_Set(bytes_),
					env.allocator,
				)
			}, &env)
	}
	return glyph_style_map_make_inner(glyph_count, shaper, {}, allocator)
}

@(private = "file")
glyph_style_map_make_inner :: proc(
	glyph_count: u32,
	shaper: ^Shaper,
	visited_set: Visited_Lookup_Set,
	allocator := context.allocator,
) -> Glyph_Style_Map {
	visited_set := visited_set
	map_ := Glyph_Style_Map {
		styles = make([dynamic]Glyph_Style, int(glyph_count), allocator),
	}
	slice.fill(map_.styles[:], GLYPH_STYLE_DEFAULT)
	slice.fill(map_.metrics_map[:], UNMAPPED_STYLE)
	// Step 1: compute styles for glyphs covered by OpenType features
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afglobal.c#L233>
	for &style in style_classes {
		if style.feature != nil && shaper_compute_coverage(shaper, &style, .Script, map_.styles[:], &visited_set) {
			glyph_style_map_use_style(&map_, style.index)
		}
	}
	// Step 2: compute styles for glyphs contained in the cmap
	// cmap entries are sorted so we keep track of the most recent range to
	// avoid a binary search per character
	Env :: struct {
		map_:       ^Glyph_Style_Map,
		last_range: Maybe(Style_Range), // The last range that held a character.
	}
	env := Env {
		map_ = &map_,
	}
	autohint_context_for_each_mapping(
		shaper.context_,
		{
			env = &env,
			call = proc(env: rawptr, ch: u32, gid: font_types.Glyph_Id) {
				env := (^Env)(env)
				gid_ix := int(gid)
				if gid_ix >= len(env.map_.styles) {
					return
				}
				style := &env.map_.styles[gid_ix]
				// Charmaps enumerate in order so we're likely to encounter at least
				// a few codepoints in the same range.
				if last, ok := env.last_range.?; ok && style_range_contains(last, ch) {
					glyph_style_maybe_assign(style, last.style)
					return
				}
				ranges := &style_ranges
				ix, found := support.binary_search_by(
					ranges[:],
					ch,
					proc(x: Style_Range, ch: u32) -> slice.Ordering {return slice.cmp(x.first, ch)},
				)
				if !found {
					ix = max(ix - 1, 0)
				}
				if ix >= len(ranges) {
					return
				}
				range := ranges[ix]
				if !style_range_contains(range, ch) {
					return
				}
				glyph_style_maybe_assign(style, range.style)
				if style_ix, ok := glyph_style_style_index(range.style); ok {
					glyph_style_map_use_style(env.map_, int(style_ix))
				}
				env.last_range = range
			},
		},
	)
	// Step 3a: compute script based coverage
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afglobal.c#L239>
	for &style in style_classes {
		if style.feature == nil && shaper_compute_coverage(shaper, &style, .Script, map_.styles[:], &visited_set) {
			glyph_style_map_use_style(&map_, style.index)
		}
	}
	// Step 3b: compute coverage for "default" script which is always set
	// to Latin in FreeType
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afglobal.c#L248>
	default_style := &style_classes[STYLE_CLASS_LATN]
	if shaper_compute_coverage(shaper, default_style, .Default, map_.styles[:], &visited_set) {
		glyph_style_map_use_style(&map_, default_style.index)
	}
	// Step 4: Assign a default to all remaining glyphs
	// For some reason, FreeType uses Hani as a default fallback style so
	// let's do the same.
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afglobal.h#L69>
	need_hani := false
	for &style in map_.styles {
		if glyph_style_is_unassigned(style) {
			style &= ~Glyph_Style(GLYPH_STYLE_STYLE_INDEX_MASK)
			style |= Glyph_Style(STYLE_CLASS_HANI)
			need_hani = true
		}
	}
	if need_hani {
		glyph_style_map_use_style(&map_, STYLE_CLASS_HANI)
	}
	// Step 5: Mark ASCII digits
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afglobal.c#L251>
	for digit_char in '0' ..= '9' {
		gid_ix := int(autohint_context_map(shaper.context_, u32(digit_char)) or_continue)
		if gid_ix < len(map_.styles) {
			map_.styles[gid_ix] |= Glyph_Style(GLYPH_STYLE_DIGIT)
		}
	}
	return map_
}

// Returns the style of `glyph_id`, `ok = false` past the map's glyphs.
@(private)
glyph_style_map_style :: proc(
	self: ^Glyph_Style_Map,
	glyph_id: font_types.Glyph_Id,
) -> (
	style: Glyph_Style,
	ok: bool,
) {
	ix := int(glyph_id)
	if ix >= len(self.styles) {
		return {}, false
	}
	return self.styles[ix], true
}

// Returns a compacted metrics index for the given glyph style.
@(private)
glyph_style_map_metrics_index :: proc(self: ^Glyph_Style_Map, style: Glyph_Style) -> (index: int, ok: bool) {
	ix := int(glyph_style_style_index(style) or_return)
	if ix >= len(self.metrics_map) {
		return 0, false
	}
	metrics_ix := self.metrics_map[ix]
	if metrics_ix != UNMAPPED_STYLE {
		return int(metrics_ix), true
	}
	return 0, false
}

// The cursor of `glyph_style_map_metrics_styles`. It holds no reference to
// the map.
@(private)
Glyph_Style_Map_Metrics_Styles_Iter :: struct {
	// The style class index of each compacted metrics index.
	reverse_map: [MAX_STYLES]u8,
	// The compacted metrics index to look at next.
	mapped:      int,
}

// Returns an ordered iterator yielding each style class referenced by
// this map.
@(private)
glyph_style_map_metrics_styles :: proc(self: ^Glyph_Style_Map) -> Glyph_Style_Map_Metrics_Styles_Iter {
	// Need to build a reverse map so that these are properly ordered
	it: Glyph_Style_Map_Metrics_Styles_Iter
	slice.fill(it.reverse_map[:], UNMAPPED_STYLE)
	for entry, ix in self.metrics_map {
		if entry != UNMAPPED_STYLE {
			// In bounds: `glyph_style_map_use_style` numbers fewer than
			// MAX_STYLES entries.
			it.reverse_map[entry] = u8(ix)
		}
	}
	return it
}

// The next style class, which is static.
@(private)
glyph_style_map_metrics_styles_next :: proc(
	it: ^Glyph_Style_Map_Metrics_Styles_Iter,
) -> (
	style: ^Style_Class,
	ok: bool,
) {
	for it.mapped < len(it.reverse_map) {
		mapped := it.mapped
		it.mapped += 1
		if mapped == int(UNMAPPED_STYLE) {
			continue
		}
		// An unused entry is past the end of the classes.
		style = style_class_from_index(u16(it.reverse_map[mapped]))
		if style != nil {
			return style, true
		}
	}
	return nil, false
}

@(private = "file")
glyph_style_map_use_style :: proc(self: ^Glyph_Style_Map, style_ix: int) {
	// In bounds: every caller's index is that of a style class.
	mapped := &self.metrics_map[style_ix]
	if mapped^ == UNMAPPED_STYLE {
		// This the first time we've seen this style so record
		// it in the metrics map
		mapped^ = self.metrics_count
		self.metrics_count += 1
	}
}

// The map of no glyphs, which uses no style. Its styles use `allocator`; free
// with `glyph_style_map_destroy`.
@(private)
glyph_style_map_default :: proc(allocator := context.allocator) -> Glyph_Style_Map {
	map_ := Glyph_Style_Map {
		styles = make([dynamic]Glyph_Style, allocator),
	}
	slice.fill(map_.metrics_map[:], UNMAPPED_STYLE)
	return map_
}

// Determines which algorithms the autohinter will use while generating
// metrics and processing a glyph outline.
Script_Group :: enum u8 {
	// All scripts that are not CJK or Indic.
	//
	// FreeType calls this Latin.
	Default,
	Cjk,
	Indic,
}

// Defines the basic properties for each script supported by the
// autohinter.
Script_Class :: struct {
	// The name of the script class.
	name:               string,
	// Group that defines how glyphs belonging to this script are hinted.
	group:              Script_Group,
	// Unicode tag for the script.
	tag:                font_types.Tag,
	// True if outline edges are processed top to bottom.
	hint_top_to_bottom: bool,
	// Characters used to define standard width and height of stems.
	std_chars:          string,
	// "Blue" characters used to define alignment zones.
	blues:              []Script_Class_Blue, // Static.
}

// The element of `Script_Class.blues`: the characters, and the zones they
// define.
Script_Class_Blue :: struct {
	chars: string,
	zones: Blue_Zones,
}

// Defines the basic properties for each style supported by the
// autohinter.
//
// There's mostly a 1:1 correspondence between styles and scripts except
// in the cases where style coverage is determined by OpenType feature
// coverage.
Style_Class :: struct {
	// The name of the style class.
	name:    string,
	// Index of self in the style_classes array.
	index:   int,
	// Associated Unicode script.
	script:  ^Script_Class, // Static.
	// OpenType feature tag for styles that derive coverage from layout
	// tables.
	feature: Maybe(font_types.Tag),
}

// Returns the class at `index` of `style_classes`, nil past its end.
@(private)
style_class_from_index :: proc(index: u16) -> ^Style_Class {
	classes := &style_classes
	if int(index) >= len(classes) {
		return nil
	}
	return &classes[index]
}

// Associates a basic glyph style with a range of codepoints.
@(private)
Style_Range :: struct {
	first: u32,
	last:  u32,
	style: Glyph_Style,
}

@(private)
style_range_contains :: proc(self: Style_Range, ch: u32) -> bool {
	return self.first <= ch && ch <= self.last
}
