package mln_third_party_read_fonts

// Unified access to CFF/CFF2 fonts.

import "base:intrinsics"
import "core:unicode/utf8"
import font_types "mln:third_party/font_types"

// A CFF or CFF2 font.
//
// The source data may be a raw CFF blob as embedded in a PDF or the content of
// a CFF or CFF2 table in an OpenType font.
//
// It borrows the font data, and so does a copy of it.
Cff_Font :: struct {
	data:           []u8, // Borrowed: valid until the font data is freed.
	is_cff2:        bool,
	upem:           i32,
	global_subrs:   Cff_Index,
	top_dict:       Top_Dict,
	top_dict_index: u16,
}

// Creates a new font for the given CFF or CFF2 data.
//
// Tries to determine the CFF version by reading the first word of the
// header.
//
// For CFF blobs embedded in an OpenType font, the upem should be taken
// from the `head` table. Otherwise, 1000 will be assumed (`upem` nil).
//
// The font borrows `data`.
cff_font_make :: proc(data: []u8, top_dict_index: u32, upem: Maybe(i32)) -> (font: Cff_Font, err: Error) {
	version, read_err := font_data_read_at(Font_Data{data}, u8, 0)
	error_from_read_error(read_err) or_return
	switch version {
	case 1:
		return cff_font_make_cff(data, top_dict_index, upem)
	case 2:
		return cff_font_make_cff2(data, upem)
	// the first byte says neither 1 nor 2
	case:
		return {}, .Malformed
	}
}

// Creates a new font for the given CFF data.
//
// For CFF blobs embedded in an OpenType font, the upem should be taken
// from the `head` table. Otherwise, 1000 will be assumed (`upem` nil).
//
// The font borrows `data`.
cff_font_make_cff :: proc(data: []u8, top_dict_index: u32, upem: Maybe(i32)) -> (font: Cff_Font, err: Error) {
	cff, read_err := font_read_read(Cff, Font_Data{data})
	error_from_read_error(read_err) or_return
	top_dicts := cff.top_dicts
	top_dict_data, top_dict_ok := v1_index_get(&top_dicts, int(top_dict_index))
	if !top_dict_ok || top_dict_index > u32(max(u16)) {
		return {}, .Malformed
	}
	return cff_font_make_impl(data, false, upem, top_dict_data, u16(top_dict_index), cff.strings, cff.global_subrs)
}

// Creates a new font for the given CFF2 data.
//
// For CFF blobs embedded in an OpenType font, the upem should be taken
// from the `head` table. Otherwise, 1000 will be assumed (`upem` nil).
//
// The font borrows `data`.
cff_font_make_cff2 :: proc(data: []u8, upem: Maybe(i32)) -> (font: Cff_Font, err: Error) {
	cff, read_err := font_read_read(Cff2, Font_Data{data})
	error_from_read_error(read_err) or_return
	return cff_font_make_impl(data, true, upem, cff2_top_dict_data(&cff), 0, Cff_Index_Empty{}, cff.global_subrs)
}

@(private = "file")
cff_font_make_impl :: proc(
	data: []u8,
	is_cff2: bool,
	upem: Maybe(i32),
	top_dict_data: []u8,
	top_dict_index: u16,
	strings_: Cff_Index,
	global_subrs: Cff_Index,
) -> (
	font: Cff_Font,
	err: Error,
) {
	top_dict := top_dict_make(data, top_dict_data, strings_, is_cff2) or_return
	top_upem := i32(1000)
	if mat, ok := top_dict.matrix_.?; ok {
		top_upem = mat.scale
	}
	return {
			data = data,
			is_cff2 = is_cff2,
			upem = upem.? or_else top_upem,
			global_subrs = global_subrs,
			top_dict = top_dict,
			top_dict_index = top_dict_index,
		},
		.None
}

// Returns the CFF version (either 1 or 2).
cff_font_version :: proc(self: ^Cff_Font) -> u16 {
	return 2 if self.is_cff2 else 1
}

// Returns additional metadata such as font names and metrics; `ok` is false if
// the font has no CFF Top DICT that can be read.
cff_font_metadata :: proc(self: ^Cff_Font) -> (meta: Metadata, ok: bool) {
	return metadata_make(self.data, self.top_dict_index)
}

// Returns true if this is a CID-keyed font.
cff_font_is_cid :: proc(self: ^Cff_Font) -> bool {
	_, ok := self.top_dict.kind.(Cff_Font_Kind_Cid)
	return ok
}

// Returns the number of glyphs in the CFF font.
cff_font_num_glyphs :: proc(self: ^Cff_Font) -> u32 {
	return cff_index_count(&self.top_dict.charstrings)
}

// Returns the string index, nil for a CID or CFF2 font; it points into `self`.
cff_font_strings :: proc(self: ^Cff_Font) -> ^Cff_Index {
	if kind, ok := &self.top_dict.kind.(Cff_Font_Kind_Sid); ok {
		return &kind.strings
	}
	return nil
}

// Returns the string for the given identifier; `ok` is false if the font has
// none for it. The string is static data or borrows the font data.
cff_font_string :: proc(self: ^Cff_Font, sid: Sid) -> (str: []u8, ok: bool) {
	s, idx, is_standard := sid_resolve_standard(sid)
	if is_standard {
		return s, true
	}
	strings_ := cff_font_strings(self)
	if strings_ == nil {
		return
	}
	return cff_index_get(strings_, idx)
}

// Returns the mapping for glyph identifiers; `ok` is false if the font has none
// that can be read.
//
// For a CID font, this maps between CIDs and glyph identifiers. Otherwise maps
// between SIDs and glyph identifiers.
cff_font_charset :: proc(self: ^Cff_Font) -> (charset: Charset, ok: bool) {
	charset_offset := maybe_offset_get(self.top_dict.charset_offset) or_return
	return charset_make(Font_Data{self.data}, charset_offset, cff_index_count(&self.top_dict.charstrings))
}

// Returns the top level font matrix, nil if the font states none; it points
// into `self`.
cff_font_matrix :: proc(self: ^Cff_Font) -> ^Scaled_Font_Matrix {
	if mat, ok := &self.top_dict.matrix_.?; ok {
		return mat
	}
	return nil
}

// Returns the item variation store, nil if there is none; it points into
// `self`.
//
// Only present for CFF2 variable fonts.
cff_font_var_store :: proc(self: ^Cff_Font) -> ^Item_Variation_Store {
	if store, ok := &self.top_dict.var_store.?; ok {
		return store
	}
	return nil
}

// Returns the number of available subfonts.
cff_font_num_subfonts :: proc(self: ^Cff_Font) -> u16 {
	switch _ in self.top_dict.kind {
	case Cff_Font_Kind_Sid:
		return 1
	case Cff_Font_Kind_Cid, Cff_Font_Kind_Cff2:
		fd_array, _ := cff_font_kind_fds(&self.top_dict.kind)
		return u16(cff_index_count(fd_array)) // the low 16 bits
	}
	return 1
}

// Returns the subfont index for the given glyph; `ok` is false if the font
// selects none for it.
cff_font_subfont_index :: proc(self: ^Cff_Font, gid: font_types.Glyph_Id) -> (index: u16, ok: bool) {
	switch _ in self.top_dict.kind {
	case Cff_Font_Kind_Sid:
		return 0, true
	case Cff_Font_Kind_Cid, Cff_Font_Kind_Cff2:
		_, fd_select := cff_font_kind_fds(&self.top_dict.kind)
		if fds, has_fds := &fd_select.?; has_fds {
			return fd_select_font_index(fds, gid)
		}
		return 0, true
	}
	return 0, true
}

// Returns the subfont with the given index and normalized variation
// coordinates.
cff_font_subfont :: proc(
	self: ^Cff_Font,
	index: u16,
	coords: []font_types.F2_Dot14,
) -> (
	subfont: Subfont,
	err: Error,
) {
	blend := cff_font_blend_state(self, 0, coords)
	switch &kind in self.top_dict.kind {
	case Cff_Font_Kind_Sid:
		return subfont_make(
			self.data,
			Range(int){int(kind.private_dict.start), int(kind.private_dict.end)},
			blend,
			nil,
		)
	case Cff_Font_Kind_Cid, Cff_Font_Kind_Cff2:
		fd_array, _ := cff_font_kind_fds(&self.top_dict.kind)
		dict_data, dict_ok := cff_index_get(fd_array, int(index))
		if !dict_ok {
			return {}, .Malformed
		}
		font_dict := font_dict_make(dict_data) or_return
		return subfont_make(self.data, font_dict.private_dict_range, blend, font_dict.matrix_)
	}
	return
}

// Returns the subfont and hinting parameters for the given index and
// normalized variation coordinates.
cff_font_subfont_hinted :: proc(
	self: ^Cff_Font,
	index: u16,
	coords: []font_types.F2_Dot14,
) -> (
	subfont: Subfont,
	params: Hinting_Params,
	err: Error,
) {
	blend := cff_font_blend_state(self, 0, coords)
	switch &kind in self.top_dict.kind {
	case Cff_Font_Kind_Sid:
		return subfont_make_hinted(
			self.data,
			Range(int){int(kind.private_dict.start), int(kind.private_dict.end)},
			blend,
			nil,
		)
	case Cff_Font_Kind_Cid, Cff_Font_Kind_Cff2:
		fd_array, _ := cff_font_kind_fds(&self.top_dict.kind)
		dict_data, dict_ok := cff_index_get(fd_array, int(index))
		if !dict_ok {
			return {}, {}, .Malformed
		}
		font_dict := font_dict_make(dict_data) or_return
		return subfont_make_hinted(self.data, font_dict.private_dict_range, blend, font_dict.matrix_)
	}
	return
}

// Returns the effective transform for the given subfont and optional size
// in pixels per em (`ppem` nil for none).
cff_font_transform :: proc(self: ^Cff_Font, subfont: ^Subfont, ppem: Maybe(f32)) -> Ps_Transform {
	scale: Maybe(font_types.Fixed)
	if p, ok := ppem.?; ok {
		scale = ps_transform_compute_scale(p, self.upem)
	}
	// Compute our font matrix and adjusted UPEM
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/f1cd6dbfa0c98f352b698448f40ac27e8fb3832e/src/cff/cffobjs.c#L746>
	scaled_matrix: Maybe(Scaled_Font_Matrix)
	if top_matrix, ok := self.top_dict.matrix_.?; ok {
		// We have a top dict matrix. Now check for a font dict matrix.
		if sub_matrix, has_sub := subfont.matrix_.?; has_sub {
			scaled_matrix = scaled_font_matrix_combine(&top_matrix, &sub_matrix)
		} else {
			// Top matrix was already normalized on load
			scaled_matrix = top_matrix
		}
	} else if sub_matrix, has_sub := subfont.matrix_.?; has_sub {
		// Just normalize if we have a subfont matrix
		scaled_matrix = scaled_font_matrix_normalize(&sub_matrix)
	}
	// Now adjust our scale factor if necessary
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/f1cd6dbfa0c98f352b698448f40ac27e8fb3832e/src/cff/cffgload.c#L450>
	matrix_ := font_types.matrix_identity(font_types.Fixed)
	if mat, ok := scaled_matrix.?; ok {
		// If the scaling factor from our matrix does not equal the nominal
		// UPEM of the font then adjust the scale.
		if mat.scale != self.upem {
			// In this case, we need to force a scale for "unscaled"
			// requests in order to apply the adjusted UPEM from the
			// font matrix.
			original_scale := scale.? or_else font_types.fixed_from_i32(64)
			scale = font_types.fixed_mul_div(original_scale, font_types.Fixed(self.upem), font_types.Fixed(mat.scale))
		}
		matrix_ = mat.matrix_
	}
	return {matrix_ = matrix_, scale = scale}
}

// Evaluates the charstring for the requested glyph far enough to read
// its advance width, without drawing it.
//
// A Type 2 charstring states its width, where it states one at all, as
// an optional extra argument on the first operator that clears the
// stack, so evaluation stops there. Where the charstring states none,
// the subfont's default width applies.
//
// The font matrix is applied and no size is, so the width is exact and
// in the units the rest of the font is measured in.
// `cff_font_advance` applies a size as well and reports what
// `cff_font_draw` does.
//
// Unlike `cff_font_evaluate_charstring`, the matrix is applied here
// rather than left to a caller. That one withholds it so a hinter can be
// slotted in ahead of it; nothing hints a width.
cff_font_evaluate_width :: proc(
	self: ^Cff_Font,
	subfont: ^Subfont,
	gid: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
) -> (
	width: Maybe(font_types.Fixed),
	err: Error,
) {
	transform := cff_font_transform(self, subfont, nil)
	charstring_width := cff_font_charstring_width(self, subfont, gid, coords) or_return
	if w, ok := charstring_width.?; ok {
		return ps_transform_h_metric(&transform, w), .None
	}
	return nil, .None
}

// The width the charstring itself gives, before any transform.
//
// Where it gives none the subfont's default applies, as it does when the
// glyph is drawn.
@(private = "file")
cff_font_charstring_width :: proc(
	self: ^Cff_Font,
	subfont: ^Subfont,
	gid: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
) -> (
	width: Maybe(font_types.Fixed),
	err: Error,
) {
	charstrings := self.top_dict.charstrings
	blend := cff_font_blend_state(self, subfont.vs_index, coords)
	subrs: Cff_Index
	if subfont.subrs_offset != 0 {
		if int(subfont.subrs_offset) > len(self.data) {
			return nil, .Malformed
		}
		data := self.data[subfont.subrs_offset:]
		subrs = cff_index_make(data, self.is_cff2) or_return
	}
	charstring_data, charstring_ok := cff_index_get(&charstrings, int(gid))
	if !charstring_ok {
		return nil, .Malformed
	}
	ctx := cff_charstring_context_make(self.data, &charstrings, &self.global_subrs, &subrs)
	stated := evaluate_width(&ctx.charstring_context, blend, charstring_data) or_return
	if w, ok := stated.?; ok {
		return w + subfont.nominal_width, .None
	}
	return subfont.default_width, .None
}

// Evaluates the charstring for the requested glyph and sends the results
// to the given sink.
//
// Returns the width the charstring states, in the charstring's own
// space: neither the font matrix nor a size is applied, to the width or
// to the commands. `cff_font_draw` applies both.
cff_font_evaluate_charstring :: proc(
	self: ^Cff_Font,
	subfont: ^Subfont,
	gid: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	sink: ^Command_Sink,
) -> (
	width: Maybe(font_types.Fixed),
	err: Error,
) {
	charstrings := self.top_dict.charstrings
	blend := cff_font_blend_state(self, subfont.vs_index, coords)
	subrs: Cff_Index
	if subfont.subrs_offset != 0 {
		if int(subfont.subrs_offset) > len(self.data) {
			return nil, .Malformed
		}
		data := self.data[subfont.subrs_offset:]
		subrs = cff_index_make(data, self.is_cff2) or_return
	}
	charstring_data, charstring_ok := cff_index_get(&charstrings, int(gid))
	if !charstring_ok {
		return nil, .Malformed
	}
	ctx := cff_charstring_context_make(self.data, &charstrings, &self.global_subrs, &subrs)
	stated := evaluate(&ctx.charstring_context, blend, charstring_data, sink) or_return
	if w, ok := stated.?; ok {
		return w + subfont.nominal_width, .None
	}
	return subfont.default_width, .None
}

// Returns the advance width of the glyph with an optional size in
// ppem, without drawing it.
//
// This is the width `cff_font_draw` reports, arrived at without the
// drawing.
cff_font_advance :: proc(
	self: ^Cff_Font,
	subfont: ^Subfont,
	gid: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	ppem: Maybe(f32),
) -> (
	advance: Maybe(f32),
	err: Error,
) {
	transform := cff_font_transform(self, subfont, ppem)
	charstring_width := cff_font_charstring_width(self, subfont, gid, coords) or_return
	if w, ok := charstring_width.?; ok {
		// A negative advance is reported as 0.
		return max(font_types.fixed_to_f32(ps_transform_h_metric(&transform, w)), 0.0), .None
	}
	return nil, .None
}

// Measures the box the glyph's drawing stays within, in design units.
//
// A control box: a curve counts through its control points rather than
// the path they describe, so one bulging inside its hull measures larger
// than it draws. HarfBuzz reports a charstring's extents the same way.
//
// The font matrix is applied and no size is, so the box is exact and in
// the units the rest of the font is measured in.
// `cff_font_extents` applies a size as well and answers in what a
// caller laying out text works in.
//
// Unlike `cff_font_evaluate_charstring`, the matrix is applied here
// rather than left to a caller. That one withholds it so a hinter can be
// slotted in before it; nothing hints a box, and a box cannot be brought
// through a matrix afterwards anyway, because turning a box turns its
// corners and a matrix that shears tilts the drawing inside a box that has
// to grow to hold them.
//
// nil where the glyph draws nothing.
cff_font_evaluate_extents :: proc(
	self: ^Cff_Font,
	subfont: ^Subfont,
	gid: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
) -> (
	extents: Maybe(font_types.Bounding_Box(font_types.Fixed)),
	err: Error,
) {
	bounds := charstring_control_bounds_sink_make()
	nop_filter := nop_filter_sink_make(&bounds.command_sink)
	transform := cff_font_transform(self, subfont, nil)
	transformer := charstring_transform_sink_make(&nop_filter.command_sink, transform)
	_ = cff_font_evaluate_charstring(self, subfont, gid, coords, &transformer.command_sink) or_return
	return bounds.bounds, .None
}

// Returns the box the glyph's drawing stays within, with an optional
// size in ppem.
//
// The box `cff_font_draw` would stay within, measured as
// `cff_font_evaluate_extents` measures it and scaled by the size as
// well.
//
// A size can be applied to a finished box, being one scale in both
// directions; it is applied here so the answer matches `draw` at that
// size without a caller doing the arithmetic. The matrix cannot, which
// is why neither of these leaves it out.
//
// nil where the glyph draws nothing.
cff_font_extents :: proc(
	self: ^Cff_Font,
	subfont: ^Subfont,
	gid: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	ppem: Maybe(f32),
) -> (
	extents: Maybe(font_types.Bounding_Box(f32)),
	err: Error,
) {
	bounds := charstring_control_bounds_sink_make()
	nop_filter := nop_filter_sink_make(&bounds.command_sink)
	transform := cff_font_transform(self, subfont, ppem)
	transformer := charstring_transform_sink_make(&nop_filter.command_sink, transform)
	_ = cff_font_evaluate_charstring(self, subfont, gid, coords, &transformer.command_sink) or_return
	if b, ok := bounds.bounds.?; ok {
		return font_types.Bounding_Box(f32) {
				x_min = font_types.fixed_to_f32(b.x_min),
				y_min = font_types.fixed_to_f32(b.y_min),
				x_max = font_types.fixed_to_f32(b.x_max),
				y_max = font_types.fixed_to_f32(b.y_max),
			},
			.None
	}
	return nil, .None
}

// Draws the glyph with an optional size in ppem to the given pen.
//
// Returns the advance width of the glyph if the charstring provides
// one.
cff_font_draw :: proc(
	self: ^Cff_Font,
	subfont: ^Subfont,
	gid: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	ppem: Maybe(f32),
	sink: ^Path_Sink,
) -> (
	advance: Maybe(f32),
	err: Error,
) {
	path_sink := path_command_sink_make(sink)
	nop_filter := nop_filter_sink_make(&path_sink.command_sink)
	transform := cff_font_transform(self, subfont, ppem)
	transformer := charstring_transform_sink_make(&nop_filter.command_sink, transform)
	width := cff_font_evaluate_charstring(self, subfont, gid, coords, &transformer.command_sink) or_return
	if w, ok := width.?; ok {
		// A negative advance is reported as 0.
		return max(font_types.fixed_to_f32(ps_transform_h_metric(&transform, w)), 0.0), .None
	}
	return nil, .None
}

// Returns a blend state for the given variation store index and normalized
// coordinates, nil if the font has no variation data that can be read at that
// index. The state borrows `coords`.
@(private = "file")
cff_font_blend_state :: proc(self: ^Cff_Font, vs_index: u16, coords: []font_types.F2_Dot14) -> Maybe(Blend_State) {
	if store, ok := self.top_dict.var_store.?; ok {
		if state, err := blend_state_make(store, coords, vs_index); err == .None {
			return state
		}
	}
	return nil
}

// An SID or CID font.
@(private)
Cff_Font_Kind :: union #no_nil {
	Cff_Font_Kind_Sid,
	Cff_Font_Kind_Cid,
	Cff_Font_Kind_Cff2,
}

// A CFF font.
@(private)
Cff_Font_Kind_Sid :: struct {
	// Index for resolving glyph names.
	strings:      Cff_Index,
	// Byte range of the private dict from the base of the font data.
	private_dict: Range(u32),
}

// A CFF font with an externally defined encoding.
@(private)
Cff_Font_Kind_Cid :: struct {
	// Maps from glyph identifiers to font dict indices.
	fd_select: Maybe(Fd_Select),
	// Index containing font dicts.
	fd_array:  Cff_Index,
}

// A CFF2 font.
@(private)
Cff_Font_Kind_Cff2 :: struct {
	// Maps from glyph identifiers to font dict indices.
	fd_select: Maybe(Fd_Select),
	// Index containing font dicts.
	fd_array:  Cff_Index,
}

// The index of font dicts and what selects one of them, of a CID or CFF2 font;
// nil for an SID font.
@(private = "file")
cff_font_kind_fds :: proc(kind: ^Cff_Font_Kind) -> (fd_array: ^Cff_Index, fd_select: ^Maybe(Fd_Select)) {
	switch &k in kind {
	case Cff_Font_Kind_Sid:
		return nil, nil
	case Cff_Font_Kind_Cid:
		return &k.fd_array, &k.fd_select
	case Cff_Font_Kind_Cff2:
		return &k.fd_array, &k.fd_select
	}
	return nil, nil
}

// Metadata for a CFF subfont.
//
// A subfont is the collection of data read from both the [Font
// DICT](https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf#page=28)
// and [Private
// Dict](https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf#page=24)
// structures. These determine the set of subroutines, metrics and hinting
// parameters for some group of glyphs.
//
// Use `cff_font_subfont_index` to determine the subfont index for a particular
// glyph and then `cff_font_subfont` (or `cff_font_subfont_hinted`) to retrieve
// the associated subfont.
Subfont :: struct {
	subrs_offset:  u32,
	default_width: Maybe(font_types.Fixed),
	nominal_width: font_types.Fixed,
	matrix_:       Maybe(Scaled_Font_Matrix) `debug:"matrix"`,
	vs_index:      u16,
}

@(private)
subfont_make :: proc(
	data: []u8,
	range: Range(int),
	blend: Maybe(Blend_State),
	matrix_: Maybe(Scaled_Font_Matrix),
) -> (
	subfont: Subfont,
	err: Error,
) {
	subfont.matrix_ = matrix_
	if range.start < 0 || range.start > range.end || range.end > len(data) {
		return {}, .Malformed
	}
	it := unhinted_private_entries(data[range.start:range.end], blend)
	for entry, entry_err in entries_iter_next(&it) {
		if entry_err != .None {
			continue
		}
		#partial switch e in entry {
		case Entry_Subrs_Offset:
			subrs_offset := checked_add_usize(range.start, int(e)) or_else -1
			if subrs_offset == -1 {
				return {}, .Malformed
			}
			subfont.subrs_offset = u32(subrs_offset) // the low 32 bits
		case u16:
			// VariationStoreIndex
			subfont.vs_index = e
		// FreeType truncates the width values to int on read
		case Entry_Default_Width_X:
			subfont.default_width = font_types.fixed_floor(font_types.Fixed(e))
		case Entry_Nominal_Width_X:
			subfont.nominal_width = font_types.fixed_floor(font_types.Fixed(e))
		}
	}
	return subfont, .None
}

@(private)
subfont_make_hinted :: proc(
	data: []u8,
	range: Range(int),
	blend: Maybe(Blend_State),
	matrix_: Maybe(Scaled_Font_Matrix),
) -> (
	subfont: Subfont,
	params: Hinting_Params,
	err: Error,
) {
	subfont.matrix_ = matrix_
	params = HINTING_PARAMS_DEFAULT
	if range.start < 0 || range.start > range.end || range.end > len(data) {
		return {}, {}, .Malformed
	}
	it := entries(data[range.start:range.end], blend)
	for entry, entry_err in entries_iter_next(&it) {
		if entry_err != .None {
			continue
		}
		#partial switch e in entry {
		case Entry_Subrs_Offset:
			subrs_offset := checked_add_usize(range.start, int(e)) or_else -1
			if subrs_offset == -1 {
				return {}, {}, .Malformed
			}
			subfont.subrs_offset = u32(subrs_offset) // the low 32 bits
		case u16:
			// VariationStoreIndex
			subfont.vs_index = e
		// FreeType truncates the width values to int on read
		case Entry_Default_Width_X:
			subfont.default_width = font_types.fixed_floor(font_types.Fixed(e))
		case Entry_Nominal_Width_X:
			subfont.nominal_width = font_types.fixed_floor(font_types.Fixed(e))
		case Entry_Blue_Values:
			params.blues = Blues(e)
		case Entry_Family_Blues:
			params.family_blues = Blues(e)
		case Entry_Other_Blues:
			params.other_blues = Blues(e)
		case Entry_Family_Other_Blues:
			params.family_other_blues = Blues(e)
		case Entry_Blue_Scale:
			params.blue_scale = font_types.Fixed(e)
		case Entry_Blue_Shift:
			params.blue_shift = font_types.Fixed(e)
		case Entry_Blue_Fuzz:
			params.blue_fuzz = font_types.Fixed(e)
		case Entry_Language_Group:
			params.language_group = i32(e)
		}
	}
	return subfont, params, .None
}

// The sum of `a` and `b` taken as unsigned; `ok` is false if it overflows. A
// negative operand stands for one of at least 2^63.
@(private = "file")
checked_add_usize :: proc "contextless" (a, b: int) -> (sum: int, ok: bool) {
	s, overflow := intrinsics.overflow_add(uint(a), uint(b))
	if overflow {
		return
	}
	return int(s), true
}

// Returns the font matrix, nil if the subfont states none; it points into
// `self`.
subfont_matrix :: proc(self: ^Subfont) -> ^Scaled_Font_Matrix {
	if mat, ok := &self.matrix_.?; ok {
		return mat
	}
	return nil
}

// Use in-band signaling for missing offsets to keep the struct size small:
// `MAYBE_OFFSET_MISSING`, which the zero value is not.
@(private = "file")
Maybe_Offset :: distinct u32

@(private = "file")
MAYBE_OFFSET_MISSING :: Maybe_Offset(max(u32))

// The offset, `ok` false when missing.
@(private = "file")
maybe_offset_get :: proc(self: Maybe_Offset) -> (offset: int, ok: bool) {
	if self == MAYBE_OFFSET_MISSING {
		return
	}
	return int(self), true
}

@(private)
Top_Dict :: struct {
	charstrings:     Cff_Index,
	charset_offset:  Maybe_Offset,
	encoding_offset: Maybe_Offset,
	matrix_:         Maybe(Scaled_Font_Matrix) `debug:"matrix"`,
	var_store:       Maybe(Item_Variation_Store),
	kind:            Cff_Font_Kind,
}

// The Top DICT of `top_dict_data` over the font data `cff_data`; it borrows
// both.
@(private)
top_dict_make :: proc(
	cff_data: []u8,
	top_dict_data: []u8,
	strings_: Cff_Index,
	is_cff2: bool,
) -> (
	top_dict: Top_Dict,
	err: Error,
) {
	has_ros: bool
	charstrings: Maybe(Cff_Index)
	// CFF fonts have a default charset and encoding offset of 0 which
	// selects the standard Adobe encoding. CFF2 fonts use the cmap table but
	// grab the encoding and charset if one is provided
	default_offset := MAYBE_OFFSET_MISSING if is_cff2 else Maybe_Offset(0)
	charset_offset, encoding_offset := default_offset, default_offset
	fd_array: Maybe(Cff_Index)
	fd_select: Maybe(Fd_Select)
	private_dict_range: Range(int)
	matrix_: Maybe(Scaled_Font_Matrix)
	var_store: Maybe(Item_Variation_Store)
	it := entries(top_dict_data, nil)
	for entry, entry_err in entries_iter_next(&it) {
		if entry_err != .None {
			continue
		}
		#partial switch e in entry {
		case Entry_Ros:
			has_ros = true
		case Entry_Charstrings_Offset:
			charstrings = nil
			if data, ok := slice_from(cff_data, int(e)); ok {
				if index, index_err := cff_index_make(data, is_cff2); index_err == .None {
					charstrings = index
				}
			}
		case Entry_Charset:
			charset_offset = Maybe_Offset(u32(e)) // the low 32 bits
		case Entry_Encoding:
			encoding_offset = Maybe_Offset(u32(e)) // the low 32 bits
		case Entry_Fd_Array_Offset:
			fd_array = nil
			if data, ok := slice_from(cff_data, int(e)); ok {
				if index, index_err := cff_index_make(data, is_cff2); index_err == .None {
					fd_array = index
				}
			}
		case Entry_Fd_Select_Offset:
			fd_select = nil
			if data, ok := slice_from(cff_data, int(e)); ok {
				if select, select_err := font_read_read(Fd_Select, Font_Data{data}); select_err == nil {
					fd_select = select
				}
			}
		case Range(int):
			// PrivateDictRange
			// Fail early if our private dictionary is out of bounds
			if e.start < 0 || e.start > e.end || e.end > len(cff_data) {
				return {}, .Malformed
			}
			private_dict_range = e
		case Scaled_Font_Matrix:
			// FontMatrix
			// FreeType always normalizes this and the scaling factor
			// is dynamic so it won't make a difference to our users
			font_matrix := e
			matrix_ = scaled_font_matrix_normalize(&font_matrix)
		case Entry_Variation_Store_Offset:
			// A CFF font has no variation store, so the entry is ignored.
			if is_cff2 {
				// IVS is preceded by a 2 byte length, but ensure that
				// we don't overflow
				// See <https://github.com/googlefonts/fontations/issues/1223>
				offset, ok := checked_add_usize(int(e), 2)
				if !ok {
					return {}, .Malformed
				}
				store_data, _ := slice_from(cff_data, offset) // empty if out of bounds, which fails below
				store, store_err := font_read_read(Item_Variation_Store, Font_Data{store_data})
				error_from_read_error(store_err) or_return
				var_store = store
			}
		}
	}
	found_charstrings, has_charstrings := charstrings.?
	if !has_charstrings {
		return {}, .Missing_Resource
	}
	kind: Cff_Font_Kind
	if array, has_array := fd_array.?; has_array {
		if is_cff2 {
			kind = Cff_Font_Kind_Cff2 {
				fd_array  = array,
				fd_select = fd_select,
			}
		} else {
			kind = Cff_Font_Kind_Cid {
				fd_array  = array,
				fd_select = fd_select,
			}
		}
	} else {
		if has_ros || is_cff2 {
			// The font dict array is required for CID-keyed and CFF2 fonts
			return {}, .Missing_Resource
		}
		kind = Cff_Font_Kind_Sid {
			strings      = strings_,
			private_dict = Range(u32){u32(private_dict_range.start), u32(private_dict_range.end)},
		}
	}
	return {
			charset_offset = charset_offset,
			encoding_offset = encoding_offset,
			charstrings = found_charstrings,
			matrix_ = matrix_,
			kind = kind,
			var_store = var_store,
		},
		.None
}

// `data` from `offset` on; `ok` is false if the offset is negative or past the
// end.
@(private = "file")
slice_from :: proc "contextless" (data: []u8, offset: int) -> (rest: []u8, ok: bool) {
	if offset < 0 || offset > len(data) {
		return
	}
	return data[offset:], true
}

@(private = "file")
Font_Dict :: struct {
	private_dict_range: Range(int),
	matrix_:            Maybe(Scaled_Font_Matrix) `debug:"matrix"`,
}

@(private = "file")
font_dict_make :: proc(dict_data: []u8) -> (font_dict: Font_Dict, err: Error) {
	range: Maybe(Range(int))
	matrix_: Maybe(Scaled_Font_Matrix)
	it := entries(dict_data, nil)
	for entry, entry_err in entries_iter_next(&it) {
		if entry_err != .None {
			return {}, entry_err
		}
		#partial switch e in entry {
		case Range(int):
			// PrivateDictRange
			range = e
		case Scaled_Font_Matrix:
			// FontMatrix
			matrix_ = e
		}
	}
	private_dict_range, has_range := range.?
	if !has_range {
		return {}, .Missing_Resource
	}
	return {private_dict_range = private_dict_range, matrix_ = matrix_}, .None
}

// Extra metadata for a CFF font.
//
// This is accessed separately because this information is redundant when a CFF
// blob is used in an OpenType font.
//
// Its strings borrow the font data. `METADATA_DEFAULT` has the values that a
// font which states none takes.
Metadata :: struct {
	name:                Maybe(string),
	version:             Maybe(string),
	notice:              Maybe(string),
	copyright:           Maybe(string),
	full_name:           Maybe(string),
	family_name:         Maybe(string),
	weight:              Maybe(string),
	bbox:                font_types.Bounding_Box(font_types.Fixed),
	italic_angle:        font_types.Fixed,
	is_fixed_pitch:      bool,
	underline_position:  font_types.Fixed,
	underline_thickness: font_types.Fixed,
}

@(private = "file")
metadata_make :: proc(data: []u8, top_dict_index: u16) -> (meta: Metadata, ok: bool) {
	cff, read_err := font_read_read(Cff, Font_Data{data})
	if read_err != nil {
		return
	}
	strings_ := cff.strings
	get_str :: proc(strings_: ^V1_Index, sid: Sid) -> Maybe(string) {
		bytes, idx, is_standard := sid_resolve_standard(sid)
		if !is_standard {
			found: bool
			if bytes, found = v1_index_get(strings_, idx); !found {
				return nil
			}
		}
		if !utf8.valid_string(string(bytes)) {
			return nil
		}
		return string(bytes)
	}
	top_dicts := cff.top_dicts
	top_dict_data := v1_index_get(&top_dicts, int(top_dict_index)) or_return
	meta = METADATA_DEFAULT
	if name, found := cff_name(&cff, int(top_dict_index)); found && utf8.valid_string(string(name)) {
		meta.name = string(name)
	}
	it := entries(top_dict_data, nil)
	for entry, entry_err in entries_iter_next(&it) {
		if entry_err != .None {
			continue
		}
		#partial switch e in entry {
		case Entry_Version:
			meta.version = get_str(&strings_, Sid(e))
		case Entry_Notice:
			meta.notice = get_str(&strings_, Sid(e))
		case Entry_Copyright:
			meta.copyright = get_str(&strings_, Sid(e))
		case Entry_Full_Name:
			meta.full_name = get_str(&strings_, Sid(e))
		case Entry_Family_Name:
			meta.family_name = get_str(&strings_, Sid(e))
		case Entry_Weight:
			meta.weight = get_str(&strings_, Sid(e))
		case [4]font_types.Fixed:
			// FontBbox
			meta.bbox = {
				x_min = e[0],
				x_max = e[2],
				y_min = e[1],
				y_max = e[3],
			}
		case Entry_Italic_Angle:
			meta.italic_angle = font_types.Fixed(e)
		case Entry_Is_Fixed_Pitch:
			meta.is_fixed_pitch = bool(e)
		case Entry_Underline_Position:
			meta.underline_position = font_types.Fixed(e)
		case Entry_Underline_Thickness:
			meta.underline_thickness = font_types.Fixed(e)
		}
	}
	return meta, true
}

METADATA_DEFAULT :: Metadata {
	underline_position  = font_types.Fixed(-100 * 0x10000),
	underline_thickness = font_types.Fixed(50 * 0x10000),
}
