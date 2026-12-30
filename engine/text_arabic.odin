package mln_engine

import "core:slice"

import "mln:support"
import unicode_properties "mln:third_party/unicode_properties"

// Arabic letter shaping for text drawn with glyph PBFs, whose glyphs come
// without the OpenType tables that shape text: each letter takes the
// presentation form of its place in a word instead. Text that HarfRust
// shapes doesn't need it.
//
// The presentation forms come from the Unicode Character Database
// (`text_arabic_tables_generated.odin`), in the Unicode version of
// unicode-bidi's tables. A letter joins on the sides its forms connect, so that
// a letter without forms, which a glyph PBF can only draw on its own, isn't
// joined. The tables hold BMP characters as `u16`.

@(private = "file")
LAM :: rune('\u0644')

// A character from the tables, which hold no surrogates.
@(private = "file", require_results)
from_table :: proc(unit: u16) -> rune {
	return support.rune_from_u32(u32(unit)) or_else '\uFFFD'
}

// The forms of the letter `c_` in `letter_forms_table`: isolated, final, initial and
// medial, if it has any.
@(private = "file", require_results)
letter_forms :: proc(c_: rune) -> (forms: [4]u16, ok: bool) {
	unit := support.try_int_cast(u16, u32(c_)) or_return
	i := support.binary_search_by_key(letter_forms_table[:], unit, proc(entry: Letter_Forms_Entry) -> u16 {
		return entry.char
	}) or_return
	return letter_forms_table[i].forms, true
}

// How a character joins the characters around it.
@(private = "file")
Joining :: union #no_nil {
	Joining_Joins,
	Joining_Transparent,
}

// Joins the character before it in logical order if `prev`, and the
// one after it if `next`, when that one joins it.
@(private = "file")
Joining_Joins :: struct {
	prev: bool,
	next: bool,
}

// Doesn't break a join between the characters around it, as marks
// don't.
@(private = "file")
Joining_Transparent :: struct {}

// A `Joining` that joins neither side; the variant's type, as a union can't be a
// constant.
@(private = "file")
JOINING_NONE :: Joining_Joins {
	prev = false,
	next = false,
}

// How a character joins.
@(private = "file", require_results)
joining_of :: proc(c_: rune) -> Joining {
	if forms, ok := letter_forms(c_); ok {
		final, initial, medial := forms[1], forms[2], forms[3]
		return Joining_Joins{prev = final != 0 || medial != 0, next = initial != 0 || medial != 0}
	}
	switch c_ {
	// Tatweel and zero width joiner.
	case '\u0640', '\u200D':
		return Joining_Joins{prev = true, next = true}
	// The format characters that ArabicShaping.txt makes
	// non-joining: the number signs, the Mongolian vowel separator,
	// the zero width non-joiner and the BiDi isolates.
	case '\u0600' ..=
	     '\u0605',
	     '\u06DD',
	     '\u0890',
	     '\u0891',
	     '\u08E2',
	     '\u180E',
	     '\u200C',
	     '\u2066' ..=
	     '\u2069',
	     '\U000110BD',
	     '\U000110CD':
		return JOINING_NONE
	}
	#partial switch unicode_properties.rune_general_category(c_) {
	case .Nonspacing_Mark, .Enclosing_Mark, .Format:
		return Joining_Transparent{}
	}
	return JOINING_NONE
}

// Whether the character joins the one after it, if that one joins it.
@(private = "file", require_results)
joining_joins_next :: proc(self: Joining) -> bool {
	joins, ok := self.(Joining_Joins)
	return ok && joins.next
}

// Whether the character joins the one before it, if that one joins it.
@(private = "file", require_results)
joining_joins_prev :: proc(self: Joining) -> bool {
	joins, ok := self.(Joining_Joins)
	return ok && joins.prev
}

// Whether `c_` is transparent to Arabic joining (combining marks and format
// characters).
@(private, require_results)
is_joining_transparent :: proc(c_: rune) -> bool {
	_, transparent := joining_of(c_).(Joining_Transparent)
	return transparent
}

// Whether `prev` and `next` (in logical order) cursively join each other.
@(private, require_results)
joins_logical_pair :: proc(prev, next: rune) -> bool {
	return joining_joins_next(joining_of(prev)) && joining_joins_prev(joining_of(next))
}

// Whether two visually adjacent Arabic presentation-form characters, `left`
// before `right` in left-to-right visual order, are connected by a cursive
// stroke.
//
// Because Arabic runs right to left, `left` follows `right` in logical order:
// `left` connects rightward when it is a final or medial form, and `right`
// connects leftward when it is an initial or medial form.
@(private, require_results)
joins_visual_pair :: proc(left, right: rune) -> bool {
	return joins_visual_side(left, true) && joins_visual_side(right, false)
}

// Whether `c_` connects on its right side if `right_side`, else on its left.
@(private = "file", require_results)
joins_visual_side :: proc(c_: rune, right_side: bool) -> bool {
	unit: u16
	switch c_ {
	case '\u0640':
		return true
	case '\uFB50' ..= '\uFDFF', '\uFE70' ..= '\uFEFF':
		unit = u16(c_)
	case:
		return false
	}
	// The final or the initial form.
	form := 1 if right_side else 2
	for &entry in letter_forms_table {
		if unit == entry.forms[3] || unit == entry.forms[form] {
			return true
		}
	}
	if right_side {
		for &entry in lam_alef_forms_table {
			if unit == entry.forms[1] {
				return true
			}
		}
	}
	for &entry in mark_forms_table {
		if unit == entry.forms[1] {
			return true
		}
	}
	return false
}

// Shapes text in logical order for glyph PBFs.
//
// Each joining letter takes its isolated, final, initial or medial
// presentation form by the letters it joins, a lam and the alef after it
// become their ligature, and the marks with presentation forms (fathatan
// to sukun) take their form on a tatweel between two joined letters, or
// their form on their own otherwise. Transparent characters, such as
// marks, don't break a join, and a letter without presentation forms joins
// neither side. Presentation forms of letters in `text` are read as their
// letters first.
//
// Returns `text` itself (the same `raw_data`) if it has no Arabic, else the
// shaped text in temp memory.
@(require_results)
shape_arabic :: proc(text: []rune) -> []rune {
	is_arabic :: proc(c_: rune) -> bool {
		switch c_ {
		case '\u0600' ..= '\u06FF', '\uFB50' ..= '\uFDFF', '\uFE70' ..= '\uFEFF':
			return true
		}
		return false
	}
	if !slice.any_of_proc(text, is_arabic) {
		return text
	}
	letters := to_letters(text)
	defer delete(letters, context.allocator)
	joinings := make([dynamic]Joining, 0, len(letters))
	defer delete(joinings)
	for c_ in letters {
		append(&joinings, joining_of(c_))
	}
	// The index and joining of the first character after `i` that isn't
	// transparent, or the end of the text, which doesn't join.
	next :: proc(joinings: []Joining, i: int) -> (index: int, joining: Joining) {
		for j in i + 1 ..< len(joinings) {
			if _, transparent := joinings[j].(Joining_Transparent); !transparent {
				return j, joinings[j]
			}
		}
		return len(joinings), JOINING_NONE
	}

	shaped := make([dynamic]rune, 0, len(letters), context.temp_allocator)
	// The joining of the last character that isn't transparent.
	prev: Joining = JOINING_NONE
	i := 0
	for i < len(letters) {
		c_, joining := letters[i], joinings[i]
		next_index, next_joining := next(joinings[:], i)
		if _, transparent := joining.(Joining_Transparent); transparent {
			append(&shaped, mark_form(c_, joining_joins_next(prev) && joining_joins_prev(next_joining)))
			i += 1
			continue
		}
		joins_prev := joining_joins_prev(joining) && joining_joins_next(prev)
		if c_ == LAM && next_index < len(letters) {
			if ligature, ok := lam_alef_forms(letters[next_index]); ok {
				append(&shaped, ligature[int(joins_prev)])
				// The ligature has no tatweel for the marks between them.
				for mark in letters[i + 1:next_index] {
					append(&shaped, mark_form(mark, false))
				}
				prev = next_joining
				i = next_index + 1
				continue
			}
		}
		joins_next := joining_joins_next(joining) && joining_joins_prev(next_joining)
		append(&shaped, letter_form(c_, joins_prev, joins_next))
		prev = joining
		i += 1
	}
	return shaped[:]
}

// `text` with each presentation form of a letter replaced by the letter,
// and each lam-alef ligature by lam and alef. Returns memory from
// `allocator`; free it with `delete`.
@(private = "file", require_results)
to_letters :: proc(text: []rune, allocator := context.allocator) -> []rune {
	letters := make([dynamic]rune, 0, len(text), allocator)
	characters: for c_ in text {
		form: u16
		switch c_ {
		case '\uFB50' ..= '\uFDFF', '\uFE70' ..= '\uFEFF':
			form = u16(c_)
		case:
			append(&letters, c_)
			continue characters
		}
		for &entry in letter_forms_table {
			if slice.contains(entry.forms[:], form) {
				append(&letters, from_table(entry.char))
				continue characters
			}
		}
		for &entry in lam_alef_forms_table {
			if slice.contains(entry.forms[:], form) {
				append(&letters, LAM, from_table(entry.char))
				continue characters
			}
		}
		append(&letters, c_)
	}
	return letters[:]
}

// The presentation form of a letter that joins the letters before and
// after it as given, or the letter itself if it has no such form.
@(private = "file", require_results)
letter_form :: proc(c_: rune, joins_prev: bool, joins_next: bool) -> rune {
	forms, ok := letter_forms(c_)
	if !ok {
		return c_
	}
	// Isolated, final, initial, medial.
	form := forms[int(joins_prev) + 2 * int(joins_next)]
	return from_table(form) if form != 0 else c_
}

// The isolated and final forms of the ligature of lam and `alef`, if they
// have one.
@(private = "file", require_results)
lam_alef_forms :: proc(alef: rune) -> (ligature: [2]rune, ok: bool) {
	unit := support.try_int_cast(u16, u32(alef)) or_return
	i := support.binary_search_by_key(lam_alef_forms_table[:], unit, proc(entry: Lam_Alef_Forms_Entry) -> u16 {
		return entry.char
	}) or_return
	forms := lam_alef_forms_table[i].forms
	return {from_table(forms[0]), from_table(forms[1])}, true
}

// The presentation form of a mark, on a tatweel if `on_tatweel` and it has
// that form, or on its own; or the mark itself if it has no forms.
@(private = "file", require_results)
mark_form :: proc(c_: rune, on_tatweel: bool) -> rune {
	unit, in_bmp := support.try_int_cast(u16, u32(c_))
	if !in_bmp {
		return c_
	}
	i, found := support.binary_search_by_key(mark_forms_table[:], unit, proc(entry: Mark_Forms_Entry) -> u16 {
		return entry.char
	})
	if !found {
		return c_
	}
	isolated, medial := mark_forms_table[i].forms[0], mark_forms_table[i].forms[1]
	return from_table(medial) if on_tatweel && medial != 0 else from_table(isolated)
}
