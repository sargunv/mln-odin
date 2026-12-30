package mln_builtins

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// A run of code points that one font face draws.
@(private = "file")
Glyph_Type_Span :: struct {
	range:    support.Range_Inclusive(u32),
	font:     mln_engine.Glyph_Font,
	// Whether a fallback face draws it, only where PBFs can't.
	fallback: bool,
}

// A face that may draw a font stack's text, and the code points it declares.
@(private = "file")
Candidate_Face :: struct {
	font:     mln_engine.Glyph_Font,
	fallback: bool,
	ranges:   [dynamic]mln_style.Font_Face_Range, // Owned.
}

@(private = "file")
candidate_face_destroy :: proc(self: ^Candidate_Face) {
	delete(self.ranges)
	self^ = {}
}

@(private = "file", require_results)
candidate_face_covers :: proc(self: ^Candidate_Face, c_: rune) -> bool {
	return self.font == mln_engine.GLYPH_FONT_SYSTEM || mln_style.ranges_cover(self.ranges[:], c_)
}

@(private = "file", require_results)
candidate_face_covers_cluster :: proc(self: ^Candidate_Face, cluster: []rune, glyph_pbfs: bool) -> bool {
	if self.fallback && glyph_pbfs {
		supported := true
		for c_ in cluster {
			supported &&= mln_style.char_in_supported_script(c_)
		}
		if supported {
			return false
		}
	}
	for c_ in cluster {
		if !mln_style.is_variation_selector(c_) && !candidate_face_covers(self, c_) {
			return false
		}
	}
	return true
}

// Which font draws each character of one font stack's text, as the style
// spec resolves fonts. The faces that name one of the stack's fonts win, in
// the stack's order; then glyph PBFs, if the style has them. The fallback
// faces, which have no name, come before the PBFs only for the text they
// can't shape (`mln_style.char_in_supported_script`); in a style without PBFs,
// they and then the device's fonts draw the rest, if the faces include
// them (`mln_engine.font_face_system`), except
// the characters that line breaking and vertical writing place on their
// own, such as spaces and CJK (`mln_style.breaks_or_stands_upright`). Else the
// rest takes its glyphs one at a time, from PBFs or local fonts
// (engine's text_glyph_store.odin). Marks and joiners stay with the font of the
// character before them when that font covers them; otherwise
// `glyph_type_table_assign` tries a fallback face that covers the whole
// cluster.
//
// The spans are sorted and disjoint, so a lookup is a binary search.
//
// Free it with `glyph_type_table_destroy`.
@(private)
Glyph_Type_Table :: struct {
	spans:      [dynamic]Glyph_Type_Span, // Owned.
	// The faces of the stack in its order, for a cluster's fallback.
	candidates: [dynamic]Candidate_Face, // Owned.
	// Whether the style has glyph PBFs.
	glyph_pbfs: bool,
	// What draws the characters that no face does.
	rest:       mln_engine.Glyph_Font,
}

@(private)
glyph_type_table_destroy :: proc(self: ^Glyph_Type_Table) {
	delete(self.spans)
	support.destroy_all(self.candidates[:], candidate_face_destroy)
	delete(self.candidates)
	self^ = {}
}

// Borrows `stack` and `faces`. Returns memory from `allocator`; free it with
// `glyph_type_table_destroy`.
@(private, require_results)
glyph_type_table_make :: proc(
	stack: []string,
	faces: ^mln_engine.Font_Faces,
	glyph_pbfs: bool,
	allocator := context.allocator,
) -> Glyph_Type_Table {
	MAX_CODE_POINT :: u32(utf8.MAX_RUNE)
	candidates := make([dynamic]^mln_engine.Font_Face)
	defer delete(candidates)
	for name in stack {
		for &face in faces {
			if name != "" && face.name == name {
				append(&candidates, &face)
			}
		}
	}
	for &face in faces {
		if face.name == "" {
			append(&candidates, &face)
		}
	}
	// Which face draws a code point stays the same between consecutive
	// bounds, of the ranges as far as a code point reaches.
	all_bounds := make([dynamic]u32)
	defer delete(all_bounds)
	for face in candidates {
		for range in face.ranges {
			first, last := range.start, min(range.end, MAX_CODE_POINT)
			if first <= last {
				append(&all_bounds, first, last + 1)
			}
		}
	}
	support.sort_unstable(all_bounds[:])
	bounds := slice.unique(all_bounds[:])
	spans := make([dynamic]Glyph_Type_Span, allocator)
	for i in 0 ..< len(bounds) - 1 {
		first, last := bounds[i], bounds[i + 1] - 1
		face: ^mln_engine.Font_Face
		find_face: for candidate in candidates {
			for r in candidate.ranges {
				if first >= r.start && first <= r.end {
					face = candidate
					break find_face
				}
			}
		}
		if face == nil {
			continue
		}
		fallback := face.name == ""
		if n := len(spans); n > 0 && spans[n - 1].font == face.font && spans[n - 1].range.end + 1 == first {
			spans[n - 1].range.end = last
		} else {
			append(&spans, Glyph_Type_Span{range = {first, last}, font = face.font, fallback = fallback})
		}
	}
	system := false
	for &face in faces {
		if face.font == mln_engine.GLYPH_FONT_SYSTEM {
			system = true
			break
		}
	}
	rest := mln_engine.GLYPH_FONT_SYSTEM if system && !glyph_pbfs else mln_engine.Glyph_Font_Font_PBF
	copies := make([dynamic]Candidate_Face, 0, len(candidates), allocator)
	for face in candidates {
		append(
			&copies,
			Candidate_Face {
				font = face.font,
				fallback = face.name == "",
				ranges = slice.clone_to_dynamic(face.ranges[:], allocator),
			},
		)
	}
	return {spans = spans, candidates = copies, glyph_pbfs = glyph_pbfs, rest = rest}
}

// The first span that ends at `code_point` or after it, which contains it if
// any does; nil for none.
@(private = "file", require_results)
glyph_type_table_span_at :: proc(self: ^Glyph_Type_Table, code_point: u32) -> ^Glyph_Type_Span {
	low, high := 0, len(self.spans)
	for low < high {
		middle := low + (high - low) / 2
		if self.spans[middle].range.end < code_point {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return &self.spans[low] if low < len(self.spans) else nil
}

// The glyph type of `c`, after a character of type `previous`.
@(private, require_results)
glyph_type_table_get :: proc(
	self: ^Glyph_Type_Table,
	c_: rune,
	previous: mln_engine.Glyph_Font,
) -> mln_engine.Glyph_Font {
	if mln_style.is_variation_selector(c_) ||
	   (previous != mln_engine.Glyph_Font_Font_PBF && mln_style.extends_previous(c_)) {
		return previous
	}
	font := self.rest
	code_point := u32(c_)
	span := glyph_type_table_span_at(self, code_point)
	if span != nil &&
	   span.range.start <= code_point &&
	   !(span.fallback && self.glyph_pbfs && mln_style.char_in_supported_script(c_)) {
		font = span.font
	}
	if font == mln_engine.GLYPH_FONT_SYSTEM && mln_style.breaks_or_stands_upright(c_) {
		return mln_engine.Glyph_Font_Font_PBF
	}
	return font
}

// Assigns each character of `chars` its glyph font, demoting PBF-safe
// system-font characters when `upright` vertical layout needs them one at
// a time, and promoting any `Glyph_Font_Font_PBF` word containing a combining
// mark that resolved to a shaped font (when that font covers the base) so the
// mark shapes with its base and word instead of splitting off.
//
// Returns memory from `allocator`, temp memory by default.
@(private, require_results)
glyph_type_table_assign :: proc(
	self: ^Glyph_Type_Table,
	chars: []rune,
	upright: bool,
	allocator := context.temp_allocator,
) -> []mln_engine.Glyph_Font {
	FONT_PBF :: mln_engine.Glyph_Font_Font_PBF
	previous := FONT_PBF
	types := make([]mln_engine.Glyph_Font, len(chars), allocator)
	for ch, i in chars {
		font := glyph_type_table_get(self, ch, previous)
		if font == mln_engine.GLYPH_FONT_SYSTEM && upright && mln_style.char_in_supported_script(ch) {
			font = FONT_PBF
		}
		previous = font
		types[i] = font
	}
	// When a cluster's base resolved to a font face whose declared
	// `unicode-range` lacks one of its combining marks, try a fallback face
	// that covers the whole cluster.
	if len(self.candidates) > 1 {
		start := 0
		for start < len(chars) {
			end := start + 1
			for end < len(chars) &&
			    chars[end] >= '\u0300' &&
			    (mln_style.extends_previous(chars[end]) || mln_style.is_variation_selector(chars[end])) {
				end += 1
			}
			base_font := types[start]
			if end - start > 1 && base_font != FONT_PBF && base_font != mln_engine.GLYPH_FONT_SYSTEM {
				cluster := chars[start:end]
				for c_ in cluster[1:] {
					if mln_style.is_mark(c_) && !glyph_type_table_covers(self, base_font, c_) {
						if fallback, found := glyph_type_table_fallback_for_cluster(self, cluster); found {
							slice.fill(types[start:end], fallback)
						}
						break
					}
				}
			}
			start = end
		}
	}
	for i in 1 ..< len(chars) {
		target := types[i]
		if target != FONT_PBF &&
		   mln_style.is_mark(chars[i]) &&
		   types[i - 1] == FONT_PBF &&
		   !mln_style.is_breaking_whitespace(chars[i - 1]) &&
		   chars[i - 1] != '\u200B' &&
		   glyph_type_table_covers(self, target, chars[i - 1]) {
			j := i - 1
			types[j] = target
			if is_word_char(chars[j]) {
				for j > 0 &&
				    types[j - 1] == FONT_PBF &&
				    is_word_char(chars[j - 1]) &&
				    glyph_type_table_covers(self, target, chars[j - 1]) {
					j -= 1
					types[j] = target
				}
				k := i + 1
				for k < len(chars) &&
				    ((types[k] == FONT_PBF &&
							    is_word_char(chars[k]) &&
							    glyph_type_table_covers(self, target, chars[k])) ||
						    (types[k] == target &&
								    (mln_style.extends_previous(chars[k]) ||
										    mln_style.is_variation_selector(chars[k])))) {
					types[k] = target
					k += 1
				}
			}
		}
	}
	return types
}

// Whether `font` covers `c`: always true for `mln_engine.GLYPH_FONT_SYSTEM`
// (which chooses a device font per cluster), else whether any candidate of
// `font` contains `c`.
@(private = "file", require_results)
glyph_type_table_covers :: proc(self: ^Glyph_Type_Table, font: mln_engine.Glyph_Font, c_: rune) -> bool {
	if font == mln_engine.GLYPH_FONT_SYSTEM {
		return true
	}
	for &face in self.candidates {
		if face.font == font && candidate_face_covers(&face, c_) {
			return true
		}
	}
	return false
}

// The first face in the stack's order whose declared `unicode-range` covers
// every base and combining mark in `cluster`.
@(private = "file", require_results)
glyph_type_table_fallback_for_cluster :: proc(
	self: ^Glyph_Type_Table,
	cluster: []rune,
) -> (
	font: mln_engine.Glyph_Font,
	ok: bool,
) {
	for &face in self.candidates {
		if candidate_face_covers_cluster(&face, cluster, self.glyph_pbfs) {
			return face.font, true
		}
	}
	return {}, false
}

// Whether `c` is a non-CJK word letter, digit, or joiner that belongs to a
// shaped word without introducing a UAX #14 line-break opportunity.
@(private = "file", require_results)
is_word_char :: proc(c_: rune) -> bool {
	return (support.is_alphanumeric(c_) || c_ == '\u200C' || c_ == '\u200D') && !mln_style.breaks_or_stands_upright(c_)
}

// The glyph type tables of the font stacks that one layout's text uses, a
// few at most, so it searches them in order. Free them with
// `glyph_type_tables_destroy`.
@(private)
Glyph_Type_Tables :: struct {
	// nil without faces, never an empty list.
	faces:      ^mln_engine.Shared_Font_Faces, // Strong.
	glyph_pbfs: bool,
	tables:     [dynamic]Glyph_Type_Tables_Table, // Owned.
	// What the tables and their stacks are from.
	allocator:  runtime.Allocator,
}

// A font stack, and its table.
@(private = "file")
Glyph_Type_Tables_Table :: struct {
	font_stack: mln_engine.Font_Stack, // Owned.
	types:      Glyph_Type_Table, // Owned.
}

@(private)
glyph_type_tables_destroy :: proc(self: ^Glyph_Type_Tables) {
	support.arc_release(self.faces)
	for &table in self.tables {
		mln_engine.font_stack_destroy(&table.font_stack)
		glyph_type_table_destroy(&table.types)
	}
	delete(self.tables)
	self^ = {}
}

// Takes ownership of the reference `faces`, which may be nil. Returns memory
// from `allocator`; free it with `glyph_type_tables_destroy`.
@(private, require_results)
glyph_type_tables_make :: proc(
	faces: ^mln_engine.Shared_Font_Faces,
	glyph_pbfs: bool,
	allocator := context.allocator,
) -> Glyph_Type_Tables {
	faces := faces
	if faces != nil && len(faces.font_faces) == 0 {
		support.arc_release(faces)
		faces = nil
	}
	return {
		faces = faces,
		glyph_pbfs = glyph_pbfs,
		tables = make([dynamic]Glyph_Type_Tables_Table, allocator),
		allocator = allocator,
	}
}

// The table of every stack where there are no faces. Not written after start.
@(private = "file")
empty_glyph_type_table := Glyph_Type_Table {
	glyph_pbfs = true,
	rest       = mln_engine.Glyph_Font_Font_PBF,
}

// The table of `stack`, which it copies when it makes one. Borrowed: valid
// until the next call.
@(private, require_results)
glyph_type_tables_get :: proc(self: ^Glyph_Type_Tables, stack: []string) -> ^Glyph_Type_Table {
	if self.faces == nil {
		return &empty_glyph_type_table
	}
	for &known in self.tables {
		if slice.equal(known.font_stack[:], stack) {
			return &known.types
		}
	}
	copied := make(mln_engine.Font_Stack, 0, len(stack), self.allocator)
	for name in stack {
		append(&copied, strings.clone(name, self.allocator))
	}
	table := glyph_type_table_make(stack, &self.faces.font_faces, self.glyph_pbfs, self.allocator)
	append(&self.tables, Glyph_Type_Tables_Table{copied, table})
	return &self.tables[len(self.tables) - 1].types
}
