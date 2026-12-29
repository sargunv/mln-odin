package mln_third_party_read_fonts

// CFF charset support.
//
// The raw formats, `Custom_Charset` and its members, are in generated_cff.odin.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

// Character set for mapping from glyph to string identifiers.
//
// See <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf#page=21>
Charset :: struct {
	kind:       Charset_Kind,
	num_glyphs: u32,
}

// The charset at `charset_offset` in `cff_data` (offsets 0, 1 and 2 are the
// predefined ones) describing `num_glyphs` glyphs; `ok` is false if there is
// none that can be read. The charset borrows the font data.
charset_make :: proc(cff_data: Font_Data, charset_offset: int, num_glyphs: u32) -> (charset: Charset, ok: bool) {
	kind: Charset_Kind
	switch charset_offset {
	case 0:
		kind = Charset_Kind_Iso_Adobe{}
	case 1:
		kind = Charset_Kind_Expert{}
	case 2:
		kind = Charset_Kind_Expert_Subset{}
	case:
		data := font_data_split_off(cff_data, charset_offset) or_return
		custom, err := font_read_read(Custom_Charset, data)
		if err != nil {
			return
		}
		kind = custom
	}
	return {kind = kind, num_glyphs = num_glyphs}, true
}

// Returns the string identifier for the given glyph identifier; `ok` is false
// for a glyph outside the font or the charset.
charset_string_id :: proc(self: ^Charset, glyph_id: font_types.Glyph_Id) -> (sid: Sid, ok: bool) {
	gid := u32(glyph_id)
	if gid >= self.num_glyphs {
		return
	}
	switch &kind in self.kind {
	case Charset_Kind_Iso_Adobe:
		// The ISOAdobe charset is an identity mapping of gid->sid up
		// to 228 entries
		// <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf#page=45>
		if gid <= 228 {
			return Sid(u16(gid)), true
		}
		return
	case Charset_Kind_Expert:
		if int(gid) >= len(expert_charset) {
			return
		}
		return Sid(expert_charset[gid]), true
	case Charset_Kind_Expert_Subset:
		if int(gid) >= len(expert_subset_charset) {
			return
		}
		return Sid(expert_subset_charset[gid]), true
	case Custom_Charset:
		switch &fmt in kind {
		case Charset_Format0:
			return charset_format0_string_id(&fmt, glyph_id)
		case Charset_Format1:
			return charset_format1_string_id(&fmt, glyph_id)
		case Charset_Format2:
			return charset_format2_string_id(&fmt, glyph_id)
		}
	}
	return
}

// Returns the glyph identifier for the given string identifier.
//
// Returns `ok = false` if no glyph of the font has the string identifier.
charset_glyph_id :: proc(self: ^Charset, string_id: Sid) -> (glyph_id: font_types.Glyph_Id, ok: bool) {
	// The charset only describes the font's glyphs, so data past them is
	// not part of it.
	gid := charset_glyph_id_unbounded(self, string_id) or_return
	if u32(gid) < self.num_glyphs {
		return gid, true
	}
	return
}

@(private = "file")
charset_glyph_id_unbounded :: proc(self: ^Charset, string_id: Sid) -> (glyph_id: font_types.Glyph_Id, ok: bool) {
	sid := u16(string_id)
	switch &kind in self.kind {
	case Charset_Kind_Iso_Adobe:
		// The ISOAdobe charset is an identity mapping of gid->sid up
		// to 228 entries
		// <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf#page=45>
		if sid <= 228 {
			return font_types.Glyph_Id(u32(sid)), true
		}
		return
	case Charset_Kind_Expert:
		for n, pos in expert_charset {
			if n == sid {
				return font_types.Glyph_Id(u32(pos)), true
			}
		}
		return
	case Charset_Kind_Expert_Subset:
		for n, pos in expert_subset_charset {
			if n == sid {
				return font_types.Glyph_Id(u32(pos)), true
			}
		}
		return
	case Custom_Charset:
		switch &fmt in kind {
		case Charset_Format0:
			return charset_format0_glyph_id(&fmt, string_id, self.num_glyphs)
		case Charset_Format1:
			return charset_format1_glyph_id(&fmt, string_id)
		case Charset_Format2:
			return charset_format2_glyph_id(&fmt, string_id)
		}
	}
	return
}

// Returns an iterator over all of the glyph and string identifier
// mappings.
charset_iter :: proc(self: ^Charset) -> Charset_Iter {
	if custom, ok := &self.kind.(Custom_Charset); ok {
		#partial switch &format in custom {
		case Charset_Format1:
			return {charset_range_iter_make(Charset_Range1, charset_format1_ranges(&format), self.num_glyphs)}
		case Charset_Format2:
			return {charset_range_iter_make(Charset_Range2, charset_format2_ranges(&format), self.num_glyphs)}
		}
	}
	return {Iter_Kind_Simple{charset = self^}}
}

// Predefined and custom character sets.
Charset_Kind :: union #no_nil {
	Charset_Kind_Iso_Adobe,
	Charset_Kind_Expert,
	Charset_Kind_Expert_Subset,
	Custom_Charset,
}

Charset_Kind_Iso_Adobe :: struct {}

Charset_Kind_Expert :: struct {}

Charset_Kind_Expert_Subset :: struct {}

@(private = "file")
charset_format0_string_id :: proc(self: ^Charset_Format0, glyph_id: font_types.Glyph_Id) -> (sid: Sid, ok: bool) {
	gid := int(glyph_id)
	if gid == 0 {
		return 0, true
	}
	glyph := charset_format0_glyph(self)
	if gid - 1 >= len(glyph) {
		return
	}
	return Sid(font_types.big_endian_get(glyph[gid - 1])), true
}

@(private = "file")
charset_format0_glyph_id :: proc(
	self: ^Charset_Format0,
	string_id: Sid,
	num_glyphs: u32,
) -> (
	glyph_id: font_types.Glyph_Id,
	ok: bool,
) {
	if u16(string_id) == 0 {
		return font_types.GLYPH_ID_NOTDEF, true
	}
	// The array holds one string id per glyph after notdef, and the data
	// past them is the rest of the CFF.
	for n, pos in charset_format0_glyph(self) {
		if u32(pos) + 1 >= num_glyphs {
			break
		}
		if font_types.big_endian_get(n) == u16(string_id) {
			return font_types.Glyph_Id(u32(pos) + 1), true
		}
	}
	return
}

@(private = "file")
charset_format1_string_id :: proc(self: ^Charset_Format1, glyph_id: font_types.Glyph_Id) -> (sid: Sid, ok: bool) {
	return string_id_from_ranges(charset_format1_ranges(self), glyph_id)
}

@(private = "file")
charset_format1_glyph_id :: proc(self: ^Charset_Format1, string_id: Sid) -> (glyph_id: font_types.Glyph_Id, ok: bool) {
	return glyph_id_from_ranges(charset_format1_ranges(self), string_id)
}

@(private = "file")
charset_format2_string_id :: proc(self: ^Charset_Format2, glyph_id: font_types.Glyph_Id) -> (sid: Sid, ok: bool) {
	return string_id_from_ranges(charset_format2_ranges(self), glyph_id)
}

@(private = "file")
charset_format2_glyph_id :: proc(self: ^Charset_Format2, string_id: Sid) -> (glyph_id: font_types.Glyph_Id, ok: bool) {
	return glyph_id_from_ranges(charset_format2_ranges(self), string_id)
}

// `T` is a range type that the groups `charset_range_first` and
// `charset_range_n_left` have a member for.
@(private)
string_id_from_ranges :: proc(ranges: []$T, glyph_id: font_types.Glyph_Id) -> (sid: Sid, ok: bool) {
	gid := u32(glyph_id)
	// The notdef glyph isn't explicitly mapped so we need to special case
	// it and add -1 and +1 at a few places when processing ranges
	if gid == 0 {
		return 0, true
	}
	gid -= 1
	end: u32
	// Each range provides the string ids for `n_left + 1` glyphs with
	// the sequence of string ids starting at `first`. Since the counts
	// are cumulative, we must scan them all in order until we find
	// the range that contains our requested glyph.
	for range in ranges {
		span, span_overflow := intrinsics.overflow_add(charset_range_n_left(range), 1)
		if span_overflow {
			return
		}
		next_end, end_overflow := intrinsics.overflow_add(end, span)
		if end_overflow {
			return
		}
		if gid < next_end {
			value, overflow := intrinsics.overflow_add(gid - end, charset_range_first(range))
			if overflow || value > u32(max(u16)) {
				return
			}
			return Sid(u16(value)), true
		}
		end = next_end
	}
	return
}

// `T` is a range type that the groups `charset_range_first` and
// `charset_range_n_left` have a member for.
@(private)
glyph_id_from_ranges :: proc(ranges: []$T, string_id: Sid) -> (glyph_id: font_types.Glyph_Id, ok: bool) {
	sid := u32(u16(string_id))
	// notdef glyph is not explicitly mapped
	if sid == 0 {
		return font_types.GLYPH_ID_NOTDEF, true
	}
	gid := u32(1)
	for range in ranges {
		first := charset_range_first(range)
		n_left := charset_range_n_left(range)
		last, last_overflow := intrinsics.overflow_add(first, n_left)
		if last_overflow {
			return
		}
		if first <= sid && sid <= last {
			next, overflow := intrinsics.overflow_add(gid, sid - first)
			if overflow {
				return
			}
			return font_types.Glyph_Id(next), true
		}
		span, span_overflow := intrinsics.overflow_add(n_left, 1)
		if span_overflow {
			return
		}
		next_gid, gid_overflow := intrinsics.overflow_add(gid, span)
		if gid_overflow {
			return
		}
		gid = next_gid
	}
	return
}

// `charset_range_first` and `charset_range_n_left` are groups with a member for
// the ranges of format 1 and of format 2, so that one search serves both.

// impl(CharsetRange)
@(private)
charset_range1_charset_range_first :: proc(self: Charset_Range1) -> u32 {
	return u32(font_types.big_endian_get(self.first))
}

// impl(CharsetRange)
@(private)
charset_range1_charset_range_n_left :: proc(self: Charset_Range1) -> u32 {
	return u32(self.n_left)
}

// impl(CharsetRange)
@(private)
charset_range2_charset_range_first :: proc(self: Charset_Range2) -> u32 {
	return u32(font_types.big_endian_get(self.first))
}

// impl(CharsetRange)
@(private)
charset_range2_charset_range_n_left :: proc(self: Charset_Range2) -> u32 {
	return u32(font_types.big_endian_get(self.n_left))
}

// Iterator over the glyph and string identifier mappings in a character set.
//
// Iterate with `charset_iter_next`.
Charset_Iter :: struct {
	kind: Iter_Kind,
}

// The next glyph and its string identifier.
charset_iter_next :: proc(it: ^Charset_Iter) -> (glyph_id: font_types.Glyph_Id, sid: Sid, ok: bool) {
	switch &kind in it.kind {
	case Iter_Kind_Simple:
		gid := font_types.Glyph_Id(kind.cur)
		sid = charset_string_id(&kind.charset, gid) or_return
		next, overflow := intrinsics.overflow_add(kind.cur, 1)
		if overflow {
			return
		}
		kind.cur = next
		return gid, sid, true
	case Charset_Range_Iter(Charset_Range1):
		return charset_range_iter_next(&kind)
	case Charset_Range_Iter(Charset_Range2):
		return charset_range_iter_next(&kind)
	}
	return
}

@(private = "file")
Iter_Kind :: union #no_nil {
	// Predefined sets and custom format 0 are just array lookups so we use
	// the builtin mapping function.
	Iter_Kind_Simple,
	Charset_Range_Iter(Charset_Range1),
	Charset_Range_Iter(Charset_Range2),
}

@(private = "file")
Iter_Kind_Simple :: struct {
	charset: Charset,
	cur:     u32,
}

// Custom iterator for range based formats.
//
// Each individual lookup requires a linear scan through the ranges so this
// provides a more efficient code path for iteration.
@(private = "file")
Charset_Range_Iter :: struct($T: typeid) {
	ranges:     []T, // Borrowed: valid until the font data is freed.
	num_glyphs: u32,
	gid:        u32,
	first:      u32,
	end:        u32,
	prev_end:   u32,
}

@(private = "file")
charset_range_iter_make :: proc($T: typeid, ranges: []T, num_glyphs: u32) -> Charset_Range_Iter(T) {
	ranges := ranges
	first, end, _ := next_range(&ranges)
	return {ranges = ranges, num_glyphs = num_glyphs, first = first, end = end}
}

@(private = "file")
charset_range_iter_next :: proc(self: ^Charset_Range_Iter($T)) -> (glyph_id: font_types.Glyph_Id, sid: Sid, ok: bool) {
	if self.gid >= self.num_glyphs {
		return
	}
	// The notdef glyph isn't explicitly mapped so we need to special case
	// it and add -1 and +1 at a few places when processing ranges
	if self.gid == 0 {
		self.gid += 1
		return 0, 0, true
	}
	gid := self.gid - 1
	next_gid, gid_overflow := intrinsics.overflow_add(self.gid, 1)
	if gid_overflow {
		return
	}
	self.gid = next_gid
	for gid >= self.end {
		first, end := next_range(&self.ranges) or_return
		self.prev_end = self.end
		self.first = first
		next_end, end_overflow := intrinsics.overflow_add(self.prev_end, end)
		if end_overflow {
			return
		}
		self.end = next_end
	}
	if gid < self.prev_end {
		return
	}
	value, overflow := intrinsics.overflow_add(self.first, gid - self.prev_end)
	if overflow || value > u32(max(u16)) {
		return
	}
	return font_types.Glyph_Id(gid + 1), Sid(u16(value)), true
}

// The next range's first string id and its span; `ok` is false past the
// last range or when its span overflows.
@(private)
next_range :: proc(ranges: ^[]$T) -> (first: u32, span: u32, ok: bool) {
	if len(ranges) == 0 {
		return
	}
	range := ranges[0]
	ranges^ = ranges[1:]
	n_left_plus_one, overflow := intrinsics.overflow_add(charset_range_n_left(range), 1)
	if overflow {
		return
	}
	return charset_range_first(range), n_left_plus_one, true
}

// See "Expert" charset at <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf#page=47>
// odinfmt: disable
@(private, rodata)
expert_charset := [?]u16 {
	  0,    1,  229,  230,  231,  232,  233,  234,  235,  236,  237,  238,   13,   14,   15,   99,
	239,  240,  241,  242,  243,  244,  245,  246,  247,  248,   27,   28,  249,  250,  251,  252,
	253,  254,  255,  256,  257,  258,  259,  260,  261,  262,  263,  264,  265,  266,  109,  110,
	267,  268,  269,  270,  271,  272,  273,  274,  275,  276,  277,  278,  279,  280,  281,  282,
	283,  284,  285,  286,  287,  288,  289,  290,  291,  292,  293,  294,  295,  296,  297,  298,
	299,  300,  301,  302,  303,  304,  305,  306,  307,  308,  309,  310,  311,  312,  313,  314,
	315,  316,  317,  318,  158,  155,  163,  319,  320,  321,  322,  323,  324,  325,  326,  150,
	164,  169,  327,  328,  329,  330,  331,  332,  333,  334,  335,  336,  337,  338,  339,  340,
	341,  342,  343,  344,  345,  346,  347,  348,  349,  350,  351,  352,  353,  354,  355,  356,
	357,  358,  359,  360,  361,  362,  363,  364,  365,  366,  367,  368,  369,  370,  371,  372,
	373,  374,  375,  376,  377,  378,
}
// odinfmt: enable

// See "Expert Subset" charset at <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf#page=49>
// odinfmt: disable
@(private, rodata)
expert_subset_charset := [?]u16 {
	  0,    1,  231,  232,  235,  236,  237,  238,   13,   14,   15,   99,  239,  240,  241,  242,
	243,  244,  245,  246,  247,  248,   27,   28,  249,  250,  251,  253,  254,  255,  256,  257,
	258,  259,  260,  261,  262,  263,  264,  265,  266,  109,  110,  267,  268,  269,  270,  272,
	300,  301,  302,  305,  314,  315,  158,  155,  163,  320,  321,  322,  323,  324,  325,  326,
	150,  164,  169,  327,  328,  329,  330,  331,  332,  333,  334,  335,  336,  337,  338,  339,
	340,  341,  342,  343,  344,  345,  346,
}
// odinfmt: enable
