package mln_third_party_read_fonts

// Type1 fonts, as PFA or PFB data, or as CID-keyed resources (ps_type1_cid.odin).
//
// A font's Unicode charmap would need the Adobe Glyph List, which this package
// doesn't have: `Type1_Font.unicode_charmap` stays empty.

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "mln:support"
import font_types "mln:third_party/font_types"

@(private = "file")
Fixed :: font_types.Fixed

// An ordinary or CID-keyed Type 1 font.
//
// Owns its strings and tables, from `allocator`; free with
// `type1_font_destroy`. Its charstring context (`charstring_context`) and
// the slices it returns stay valid while the font is neither destroyed nor
// changed.
Type1_Font :: struct {
	charstring_context:  Charstring_Context,
	name:                Maybe(string), // Owned.
	full_name:           Maybe(string), // Owned.
	family_name:         Maybe(string), // Owned.
	weight:              Maybe(string), // Owned.
	version:             Maybe(string), // Owned.
	notice:              Maybe(string), // Owned.
	bbox:                font_types.Bounding_Box(font_types.Fixed),
	italic_angle:        i32,
	is_fixed_pitch:      bool,
	underline_position:  i32,
	underline_thickness: i32,
	// The units per em.
	upem:                i32,
	charstrings:         Charstrings, // Owned.
	// The font dictionaries, of which an ordinary font has one.
	subfonts:            [dynamic]Type1_Subfont, // Owned.
	// The glyphs of a CID-keyed font.
	cid:                 Maybe(Cid_Data), // Owned.
	encoding:            Maybe(Raw_Encoding), // Owned.
	// The default blend of a multiple master font, empty for any other.
	weight_vector:       [dynamic]font_types.Fixed, // Owned.
	multiple_master:     Maybe(Multiple_Master), // Owned.
	// The number of elements in the `BuildCharArray` that othersubrs
	// read and write.
	build_char_len:      int,
	unicode_charmap:     Unicode_Charmap, // Owned.
	// The allocator of everything the font owns.
	allocator:           runtime.Allocator,
}

// Creates a new Type1 font from the given data.
//
// Returns an error when `FEATURE_TYPE1` is off.
//
// The font copies what it keeps out of `data`. Returns memory from
// `allocator`; free with `type1_font_destroy`.
type1_font_make :: proc(data: []u8, allocator := context.allocator) -> (font: Type1_Font, err: Error) {
	when FEATURE_TYPE1 {
		// any failure to parse is simply malformed data
		parsed, ok := type1_font_make_impl(data, allocator)
		if !ok {
			return {}, .Malformed
		}
		return parsed, .None
	} else {
		return {}, .Malformed
	}
}

@(private = "file")
type1_font_make_impl :: proc(data: []u8, allocator: runtime.Allocator) -> (font: Type1_Font, ok: bool) {
	if is_cid(data) {
		return cid_load(data, allocator)
	}
	raw_dicts := raw_dicts_make(data, allocator) or_return
	defer raw_dicts_destroy(&raw_dicts)
	return type1_font_from_dicts(raw_dicts.base, raw_dicts.private[:], allocator)
}

// Frees what the font owns.
type1_font_destroy :: proc(self: ^Type1_Font) {
	delete(self.name.? or_else "", self.allocator)
	delete(self.full_name.? or_else "", self.allocator)
	delete(self.family_name.? or_else "", self.allocator)
	delete(self.weight.? or_else "", self.allocator)
	delete(self.version.? or_else "", self.allocator)
	delete(self.notice.? or_else "", self.allocator)
	charstrings_destroy(&self.charstrings)
	type1_subfonts_destroy(&self.subfonts)
	if cid, ok := &self.cid.?; ok {
		cid_data_destroy(cid)
	}
	if encoding, ok := &self.encoding.?; ok {
		raw_encoding_destroy(encoding)
	}
	delete(self.weight_vector)
	if mm, ok := &self.multiple_master.?; ok {
		multiple_master_destroy(mm)
	}
	unicode_charmap_destroy(&self.unicode_charmap)
	self^ = {}
}

// A font with nothing read into it.
@(private)
type1_font_empty :: proc(allocator := context.allocator) -> Type1_Font {
	subfonts := make([dynamic]Type1_Subfont, 0, 1, allocator)
	append(&subfonts, type1_subfont_default(allocator))
	return {
		charstring_context = {vtable = &type1_font_charstring_context_vtable},
		upem = 1000,
		charstrings = charstrings_default(allocator),
		subfonts = subfonts,
		weight_vector = make([dynamic]Fixed, allocator),
		allocator = allocator,
	}
}

// The font that the base and the decrypted private dictionaries describe.
// Returns memory from `allocator`; free with `type1_font_destroy`.
@(private)
type1_font_from_dicts :: proc(
	base: []u8,
	private_: []u8,
	allocator := context.allocator,
) -> (
	font: Type1_Font,
	ok: bool,
) {
	font = type1_font_empty(allocator)
	defer if !ok {
		type1_font_destroy(&font)
	}
	// Read base dict entries
	encoding_offset: Maybe(int)
	blend := raw_blend_default(allocator)
	defer raw_blend_destroy(&blend)
	parser := Type1_Parser {
		data = base,
	}
	for token in type1_parser_next(&parser) {
		name := token.(Type1_Token_Name) or_continue
		switch string(name) {
		case "FontName":
			type1_parser_replace_string(&parser, &font.name, allocator)
		case "FullName":
			type1_parser_replace_string(&parser, &font.full_name, allocator)
		case "FamilyName":
			type1_parser_replace_string(&parser, &font.family_name, allocator)
		case "Weight":
			// The /Weight token can appear elsewhere in MM fonts so take
			// the first one
			if font.weight == nil {
				type1_parser_replace_string(&parser, &font.weight, allocator)
			}
		case "version":
			type1_parser_replace_string(&parser, &font.version, allocator)
		case "Notice":
			type1_parser_replace_string(&parser, &font.notice, allocator)
		// In the /Blend dictionary of a multiple master font these
		// hold an array with a value for each master. FreeType keeps
		// the font's own value then, so only a number replaces it.
		case "ItalicAngle":
			font.italic_angle = type1_parser_read_num_as_int(&parser) or_else font.italic_angle
		case "isFixedPitch":
			next, has := type1_parser_next(&parser)
			if _, is_proc := next.(Type1_Token_Proc); !has || !is_proc && !type1_token_is_raw(next, "[") {
				font.is_fixed_pitch = has && type1_token_is_raw(next, "true")
			}
		case "UnderlinePosition":
			font.underline_position = type1_parser_read_num_as_int(&parser) or_else font.underline_position
		case "UnderlineThickness":
			font.underline_thickness = type1_parser_read_num_as_int(&parser) or_else font.underline_thickness
		case "FontBBox":
			if b, has := type1_parser_read_font_bbox(&parser); has {
				font.bbox = {
					x_min = b[0],
					y_min = b[1],
					x_max = b[2],
					y_max = b[3],
				}
			}
		case "FontMatrix":
			scaled := type1_parser_read_font_matrix(&parser) or_return
			font.subfonts[0].matrix_ = scaled.matrix_
			font.upem = scaled.scale
		// Simply save the encoding offset. We'll parse it after
		// we have read charstrings so we have an accurate mapping
		// if we've synthesized or remapped a notdef glyph
		case "Encoding":
			encoding_offset = parser.pos
		case "WeightVector":
			// Gated on a successful read because some fonts reference
			// the /WeightVector name outside of a proc, leading to
			// spurious field reads
			if weights, has := type1_parser_read_weight_vector(&parser, allocator); has {
				raw_blend_add_weights(&blend, weights) or_return
			}
		// The blend dictionaries are each read only where they hold
		// an array, as FreeType reads them.
		case "BlendAxisTypes":
			if names, has := type1_parser_read_blend_axis_types(&parser, allocator); has {
				raw_blend_add_axis_types(&blend, names) or_return
			}
		case "BlendDesignPositions":
			if positions, has := type1_parser_read_blend_design_positions(&parser, allocator); has {
				raw_blend_add_design_positions(&blend, positions) or_return
			}
		case "BlendDesignMap":
			if maps, has := type1_parser_read_blend_design_map(&parser, allocator); has {
				raw_blend_add_design_maps(&blend, maps) or_return
			}
		case "BuildCharArray":
			blend.build_char_len = type1_parser_read_array_len(&parser) or_else blend.build_char_len
		}
	}
	if multiple_master, weights, has := raw_blend_finish(&blend, allocator); has {
		font.multiple_master = multiple_master
		delete(font.weight_vector)
		font.weight_vector = weights
		font.build_char_len = blend.build_char_len
	}
	// Read private dict entries
	parser = {
		data = private_,
	}
	// Default value if not present
	len_iv := i64(4)
	for token in type1_parser_next(&parser) {
		name := token.(Type1_Token_Name) or_continue
		switch string(name) {
		case "lenIV":
			len_iv = type1_parser_read_int(&parser) or_return
		case "Subrs":
			// With synthetic fonts, it's possible to read subroutines
			// twice. FreeType ignores the second copy.
			// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L1855>
			if len(font.subfonts[0].subrs.index) == 0 {
				subrs := type1_parser_read_subrs(&parser, len_iv, allocator) or_return
				subrs_destroy(&font.subfonts[0].subrs)
				font.subfonts[0].subrs = subrs
			}
		case "CharStrings":
			// Some non-standard fonts provide multiple copies of
			// outlines for different resolutions and FreeType only
			// retains the first copy, so skip parsing if we've
			// already read some charstrings.
			// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L2058>
			if len(font.charstrings.index) == 0 {
				charstrings := type1_parser_read_charstrings(&parser, len_iv, allocator) or_return
				charstrings_destroy(&font.charstrings)
				font.charstrings = charstrings
			}
		}
	}
	// Reject fonts that are missing a /CharStrings array
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L2665>
	if len(font.charstrings.index) == 0 {
		return
	}
	if offset, has := encoding_offset.?; has {
		encoding_parser := Type1_Parser {
			data = get_range(base, offset, len(base)) or_return,
		}
		font.encoding = type1_parser_read_encoding(&encoding_parser, &font.charstrings, allocator) or_return
	}
	// The charmap stays empty: it needs the AGL.
	return font, true
}

// Returns the number of glyphs in the Type1 font.
type1_font_num_glyphs :: proc(self: ^Type1_Font) -> u32 {
	if cid, ok := &self.cid.?; ok {
		return u32(len(cid.glyphs))
	}
	return charstrings_num_glyphs(&self.charstrings)
}

// Returns true for a CID-keyed Type 1 font.
type1_font_is_cid_keyed :: proc(self: ^Type1_Font) -> bool {
	return self.cid != nil
}

// Returns the largest addressable CID, including missing glyph slots; `ok` is
// false for a font that is not CID-keyed or has no slots.
type1_font_max_cid :: proc(self: ^Type1_Font) -> (max_cid: u32, ok: bool) {
	cid := (&self.cid.?) or_return
	if len(cid.glyphs) == 0 {
		return
	}
	return u32(len(cid.glyphs) - 1), true
}

// Returns the glyph for a CID; `ok` is false for a missing or invalid entry.
//
// Glyph IDs in a CID-keyed Type 1 font are CIDs.
type1_font_glyph_by_cid :: proc(self: ^Type1_Font, cid: u32) -> (gid: font_types.Glyph_Id, ok: bool) {
	_ = type1_font_cid_glyph(self, cid) or_return
	return font_types.Glyph_Id(cid), true
}

// The entry of a CID-keyed font for `cid`, which borrows the font.
@(private = "file")
type1_font_cid_glyph :: proc(self: ^Type1_Font, cid: u32) -> (glyph: ^Cid_Glyph, ok: bool) {
	data := (&self.cid.?) or_return
	if int(cid) >= len(data.glyphs) {
		return
	}
	glyph = (&data.glyphs[cid].?) or_return
	return glyph, true
}

// Returns the subfont selected by a glyph.
type1_font_subfont_index :: proc(self: ^Type1_Font, glyph: font_types.Glyph_Id) -> (index: u32, ok: bool) {
	if type1_font_is_cid_keyed(self) {
		entry := type1_font_cid_glyph(self, u32(glyph)) or_return
		return entry.subfont, true
	}
	return 0, u32(glyph) < type1_font_num_glyphs(self)
}

// Returns the font dictionary at `index`, or nil. It borrows the font.
type1_font_subfont :: proc(self: ^Type1_Font, index: u32) -> ^Type1_Subfont {
	if int(index) >= len(self.subfonts) {
		return nil
	}
	return &self.subfonts[index]
}

// The font dictionary selected by a glyph, or `.Malformed`. It borrows the font.
@(private = "file")
type1_font_glyph_subfont :: proc(
	self: ^Type1_Font,
	glyph: font_types.Glyph_Id,
) -> (
	subfont: ^Type1_Subfont,
	err: Error,
) {
	if index, ok := type1_font_subfont_index(self, glyph); ok {
		subfont = type1_font_subfont(self, index)
	}
	return subfont, .Malformed if subfont == nil else .None
}

// Returns the character encoding. It borrows the font.
type1_font_encoding :: proc(self: ^Type1_Font) -> (Type1_Encoding, bool) {
	if enc, ok := &self.encoding.?; ok {
		return {encoding = enc, charstrings = &self.charstrings}, true
	}
	return {}, false
}

// Returns the name of the given glyph; `ok` is false if it has none. The name
// borrows the font.
type1_font_glyph_name :: proc(self: ^Type1_Font, gid: font_types.Glyph_Id) -> (name: string, ok: bool) {
	return charstrings_name(&self.charstrings, u32(gid))
}

// The cursor of `type1_font_glyph_names`.
Type1_Font_Glyph_Names_Iter :: struct {
	font: ^Type1_Font, // Borrowed: valid while the cursor is used.
	idx:  u32,
}

// Returns an iterator over the pairs of glyph ids and associated names in
// the Type1 font.
type1_font_glyph_names :: proc(self: ^Type1_Font) -> Type1_Font_Glyph_Names_Iter {
	return {font = self}
}

// The next glyph that has a name, and its name, which borrows the font.
type1_font_glyph_names_next :: proc(
	it: ^Type1_Font_Glyph_Names_Iter,
) -> (
	gid: font_types.Glyph_Id,
	name: string,
	ok: bool,
) {
	for it.idx < type1_font_num_glyphs(it.font) {
		idx := it.idx
		it.idx += 1
		if n, has := charstrings_name(&it.font.charstrings, idx); has {
			return font_types.Glyph_Id(idx), n, true
		}
	}
	return
}

// Given a glyph identifier in the original glyph order, returns the
// possibly remapped identifier.
//
// This occurs if we remap or synthesize a `.notdef` glyph.
type1_font_remapped_gid :: proc(self: ^Type1_Font, original_gid: font_types.Glyph_Id) -> font_types.Glyph_Id {
	if orig_notdef, ok := self.charstrings.orig_notdef_index.?; ok {
		if original_gid == font_types.GLYPH_ID_NOTDEF {
			return font_types.Glyph_Id(orig_notdef)
		}
		if orig_notdef == int(original_gid) {
			return font_types.GLYPH_ID_NOTDEF
		}
	}
	return original_gid
}

// Returns the design space of a multiple master font.
//
// nil for a font with no masters, or with blend dictionaries that
// do not agree.
type1_font_multiple_master :: proc(self: ^Type1_Font) -> ^Multiple_Master {
	mm, _ := &self.multiple_master.?
	return mm
}

// Returns the font drawn with the blend that `weights` give, one per
// master.
//
// `multiple_master_blend_to_weights` computes the weights for a
// position in the blend space. The instance borrows the font and the
// weights.
type1_font_instance :: proc(self: ^Type1_Font, weights: []font_types.Fixed) -> Type1_Instance {
	return {font = self, weights = weights}
}

// Returns the font drawn with its own default blend.
type1_font_default_instance :: proc(self: ^Type1_Font) -> Type1_Instance {
	return type1_font_instance(self, self.weight_vector[:])
}

// Evaluates the charstring for the requested glyph far enough to read
// its advance width, without drawing it.
//
// A Type 1 charstring states its width in the `hsbw` or `sbw` that must
// open it, so evaluation stops there.
//
// The font matrix is applied and no size is, so the width is exact and
// in the units the rest of the font is measured in.
// `type1_font_advance` applies a size as well and reports what
// `type1_font_draw` does.
//
// Unlike `type1_font_evaluate_charstring`, the matrix is applied here
// rather than left to a caller. That one withholds it so a hinter can be
// slotted in ahead of it; nothing hints a width.
type1_font_evaluate_width :: proc(
	self: ^Type1_Font,
	gid: font_types.Glyph_Id,
) -> (
	width: Maybe(font_types.Fixed),
	err: Error,
) {
	instance := type1_font_default_instance(self)
	return type1_instance_evaluate_width(&instance, gid)
}

// Evaluates the charstring for the requested glyph and sends the results
// to the given sink.
//
// Returns the width the charstring states, in the charstring's own
// space: neither the font matrix nor a size is applied, to the width or
// to the commands. `type1_font_draw` applies both.
type1_font_evaluate_charstring :: proc(
	self: ^Type1_Font,
	gid: font_types.Glyph_Id,
	sink: ^Command_Sink,
) -> (
	width: Maybe(font_types.Fixed),
	err: Error,
) {
	instance := type1_font_default_instance(self)
	return type1_instance_evaluate_charstring(&instance, gid, sink)
}

// Returns the advance width of the glyph with an optional size in
// ppem, without drawing it.
//
// This is the width `type1_font_draw` reports, arrived at without
// the drawing.
// Advances can be negative.
type1_font_advance :: proc(
	self: ^Type1_Font,
	gid: font_types.Glyph_Id,
	ppem: Maybe(f32),
) -> (
	advance: Maybe(f32),
	err: Error,
) {
	instance := type1_font_default_instance(self)
	return type1_instance_advance(&instance, gid, ppem)
}

// Measures the box the glyph's drawing stays within, in design units.
//
// A control box: a curve counts through its control points rather than
// the path they describe, so one bulging inside its hull measures larger
// than it draws. HarfBuzz reports a charstring's extents the same way.
//
// The font matrix is applied and no size is, so the box is exact and in
// the units the rest of the font is measured in.
// `type1_font_extents` applies a size as well and answers in what
// a caller laying out text works in.
//
// Unlike `type1_font_evaluate_charstring`, the matrix is applied here
// rather than left to a caller. That one withholds it so a hinter can be
// slotted in before it; nothing hints a box, and a box cannot be brought
// through a matrix afterwards anyway, because turning a box turns its
// corners and a matrix that shears tilts the drawing inside a box that has
// to grow to hold them.
//
// nil where the glyph draws nothing.
type1_font_evaluate_extents :: proc(
	self: ^Type1_Font,
	gid: font_types.Glyph_Id,
) -> (
	extents: Maybe(font_types.Bounding_Box(font_types.Fixed)),
	err: Error,
) {
	instance := type1_font_default_instance(self)
	return type1_instance_evaluate_extents(&instance, gid)
}

// Returns the box the glyph's drawing stays within, with an optional
// size in ppem.
//
// The box `type1_font_draw` would stay within, measured as
// `type1_font_evaluate_extents` measures it and scaled by the size as well.
//
// A size can be applied to a finished box, being one scale in both
// directions; it is applied here so the answer matches `draw` at that
// size without a caller doing the arithmetic. The matrix cannot, which
// is why neither of these leaves it out.
//
// nil where the glyph draws nothing.
type1_font_extents :: proc(
	self: ^Type1_Font,
	gid: font_types.Glyph_Id,
	ppem: Maybe(f32),
) -> (
	extents: Maybe(font_types.Bounding_Box(f32)),
	err: Error,
) {
	instance := type1_font_default_instance(self)
	return type1_instance_extents(&instance, gid, ppem)
}

// Draws the glyph with an optional size in ppem to the given pen.
//
// Returns the advance width of the glyph if the charstring provides
// one.
type1_font_draw :: proc(
	self: ^Type1_Font,
	gid: font_types.Glyph_Id,
	ppem: Maybe(f32),
	sink: ^Path_Sink,
) -> (
	advance: Maybe(f32),
	err: Error,
) {
	instance := type1_font_default_instance(self)
	return type1_instance_draw(&instance, gid, ppem, sink)
}

// The charstring of glyph `gid`, or `.Malformed`. It borrows the font.
@(private = "file")
type1_font_charstring :: proc(self: ^Type1_Font, gid: font_types.Glyph_Id) -> (data: []u8, err: Error) {
	charstring: []u8
	ok: bool
	if cid, is_cid_keyed := &self.cid.?; is_cid_keyed {
		if glyph, has_glyph := type1_font_cid_glyph(self, u32(gid)); has_glyph {
			charstring, ok = get_range(cid.data[:], glyph.data.start, glyph.data.end)
		}
	} else {
		charstring, ok = charstrings_get(&self.charstrings, u32(gid))
	}
	if !ok {
		return nil, .Malformed
	}
	return charstring, .None
}

// The transform for adjusting the points and the metrics of a glyph.
@(private = "file")
type1_font_glyph_transform :: proc(
	self: ^Type1_Font,
	gid: font_types.Glyph_Id,
	ppem: Maybe(f32),
) -> (
	transform: Ps_Transform,
	err: Error,
) {
	subfont := type1_font_glyph_subfont(self, gid) or_return
	return type1_subfont_transform(subfont, ppem, self.upem), .None
}

// As `type1_font_evaluate_width`, with this instance's blend.
type1_instance_evaluate_width :: proc(
	self: ^Type1_Instance,
	gid: font_types.Glyph_Id,
) -> (
	width: Maybe(font_types.Fixed),
	err: Error,
) {
	charstring_data := type1_font_charstring(self.font, gid) or_return
	transform := type1_font_glyph_transform(self.font, gid, nil) or_return
	ctx := type1_instance_context(self, gid) or_return
	w := evaluate_width(&ctx.charstring_context, nil, charstring_data) or_return
	if w, ok := w.?; ok {
		return ps_transform_h_metric(&transform, w), .None
	}
	return nil, .None
}

// As `type1_font_evaluate_charstring`, with this instance's blend.
type1_instance_evaluate_charstring :: proc(
	self: ^Type1_Instance,
	gid: font_types.Glyph_Id,
	sink: ^Command_Sink,
) -> (
	width: Maybe(font_types.Fixed),
	err: Error,
) {
	charstring_data := type1_font_charstring(self.font, gid) or_return
	ctx := type1_instance_context(self, gid) or_return
	return evaluate(&ctx.charstring_context, nil, charstring_data, sink)
}

// As `type1_font_advance`, with this instance's blend.
type1_instance_advance :: proc(
	self: ^Type1_Instance,
	gid: font_types.Glyph_Id,
	ppem: Maybe(f32),
) -> (
	advance: Maybe(f32),
	err: Error,
) {
	charstring_data := type1_font_charstring(self.font, gid) or_return
	transform := type1_font_glyph_transform(self.font, gid, ppem) or_return
	ctx := type1_instance_context(self, gid) or_return
	w := evaluate_width(&ctx.charstring_context, nil, charstring_data) or_return
	if width, ok := w.?; ok {
		return font_types.fixed_to_f32(ps_transform_h_metric(&transform, width)), .None
	}
	return nil, .None
}

// As `type1_font_evaluate_extents`, with this instance's blend.
type1_instance_evaluate_extents :: proc(
	self: ^Type1_Instance,
	gid: font_types.Glyph_Id,
) -> (
	extents: Maybe(font_types.Bounding_Box(font_types.Fixed)),
	err: Error,
) {
	bounds := charstring_control_bounds_sink_make()
	nop_filter := nop_filter_sink_make(&bounds.command_sink)
	transform := type1_font_glyph_transform(self.font, gid, nil) or_return
	transformer := charstring_transform_sink_make(&nop_filter.command_sink, transform)
	type1_instance_evaluate_charstring(self, gid, &transformer.command_sink) or_return
	return bounds.bounds, .None
}

// As `type1_font_extents`, with this instance's blend.
type1_instance_extents :: proc(
	self: ^Type1_Instance,
	gid: font_types.Glyph_Id,
	ppem: Maybe(f32),
) -> (
	extents: Maybe(font_types.Bounding_Box(f32)),
	err: Error,
) {
	bounds := charstring_control_bounds_sink_make()
	nop_filter := nop_filter_sink_make(&bounds.command_sink)
	transform := type1_font_glyph_transform(self.font, gid, ppem) or_return
	transformer := charstring_transform_sink_make(&nop_filter.command_sink, transform)
	type1_instance_evaluate_charstring(self, gid, &transformer.command_sink) or_return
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

// As `type1_font_draw`, with this instance's blend.
type1_instance_draw :: proc(
	self: ^Type1_Instance,
	gid: font_types.Glyph_Id,
	ppem: Maybe(f32),
	sink: ^Path_Sink,
) -> (
	advance: Maybe(f32),
	err: Error,
) {
	path_sink := path_command_sink_make(sink)
	nop_filter := nop_filter_sink_make(&path_sink.command_sink)
	transform := type1_font_glyph_transform(self.font, gid, ppem) or_return
	transformer := charstring_transform_sink_make(&nop_filter.command_sink, transform)
	width := type1_instance_evaluate_charstring(self, gid, &transformer.command_sink) or_return
	if w, ok := width.?; ok {
		return font_types.fixed_to_f32(ps_transform_h_metric(&transform, w)), .None
	}
	return nil, .None
}

// The charstring context of glyph `gid`, or `.Malformed`. It borrows what the
// instance does.
@(private = "file")
type1_instance_context :: proc(
	self: ^Type1_Instance,
	gid: font_types.Glyph_Id,
) -> (
	ctx: Type1_Glyph_Context,
	err: Error,
) {
	subfont := type1_font_glyph_subfont(self.font, gid) or_return
	return {charstring_context = {vtable = &type1_glyph_context_vtable}, instance = self^, subfont = subfont}, .None
}

// A Type 1 font dictionary and its local subroutines.
//
// Ordinary Type 1 fonts have one subfont. In CID-keyed fonts, the CID map
// selects a subfont for each glyph.
//
// The font frees it.
Type1_Subfont :: struct {
	// The normalized font matrix, with offsets in integer font units
	// stored in the raw bits of the fixed-point fields.
	matrix_: Font_Matrix `debug:"matrix"`,
	subrs:   Subrs, // Owned.
}

@(private)
type1_subfont_default :: proc(allocator := context.allocator) -> Type1_Subfont {
	return {matrix_ = font_types.matrix_identity(Fixed), subrs = subrs_default(allocator)}
}

@(private)
type1_subfonts_destroy :: proc(subfonts: ^[dynamic]Type1_Subfont) {
	for &subfont in subfonts {
		subrs_destroy(&subfont.subrs)
	}
	delete(subfonts^)
	subfonts^ = nil
}

// Returns the transform for this subfont at `ppem`, using the face's UPEM.
type1_subfont_transform :: proc(self: ^Type1_Subfont, ppem: Maybe(f32), upem: i32) -> Ps_Transform {
	transform := Ps_Transform {
		matrix_ = self.matrix_,
	}
	if p, ok := ppem.?; ok {
		transform.scale = ps_transform_compute_scale(p, upem)
	}
	return transform
}

// What a glyph's charstring runs with: the instance, and the subroutines of the
// subfont that the glyph selects.
@(private = "file")
Type1_Glyph_Context :: struct {
	charstring_context: Charstring_Context,
	instance:           Type1_Instance,
	subfont:            ^Type1_Subfont, // Borrowed: valid while the font lives unchanged.
}

@(private = "file", rodata)
type1_font_charstring_context_vtable := Charstring_Context_VTable {
	kind            = type1_charstring_kind,
	seac_components = type1_font_seac_components,
	global_subr     = type1_global_subr,
	subr            = type1_font_subr,
	weight_vector   = type1_font_weight_vector,
	build_char_len  = type1_font_build_char_len,
}

@(private = "file")
type1_charstring_kind :: proc(ctx: ^Charstring_Context) -> Charstring_Kind {
	return .Type1
}

// The charstring of the glyph that the standard encoding names for `code`.
@(private = "file")
type1_font_seac_decode :: proc(self: ^Type1_Font, code: i32) -> (charstring: []u8, err: Error) {
	if code < 0 || code > 255 {
		return nil, .Invalid_Operation
	}
	name := predefined_encoding_name(.Standard, u8(code))
	if idx, found := charstrings_index_for_name(&self.charstrings, name); found {
		if data, ok := charstrings_get(&self.charstrings, idx); ok {
			return data, .None
		}
	}
	return nil, .Invalid_Operation
}

@(private = "file")
type1_font_seac_components :: proc(
	ctx: ^Charstring_Context,
	base_code: i32,
	accent_code: i32,
) -> (
	components: [2][]u8,
	err: Error,
) {
	self := container_of(ctx, Type1_Font, "charstring_context")
	if type1_font_is_cid_keyed(self) {
		return {}, .Invalid_Operation
	}
	base := type1_font_seac_decode(self, base_code) or_return
	accent := type1_font_seac_decode(self, accent_code) or_return
	return {base, accent}, .None
}

@(private = "file")
type1_font_subr :: proc(ctx: ^Charstring_Context, index: i32) -> (charstring: []u8, err: Error) {
	self := container_of(ctx, Type1_Font, "charstring_context")
	if type1_font_is_cid_keyed(self) {
		return nil, .Invalid_Operation
	}
	return type1_subfont_subr(&self.subfonts[0], index)
}

@(private = "file")
type1_subfont_subr :: proc(self: ^Type1_Subfont, index: i32) -> (charstring: []u8, err: Error) {
	data, ok := subrs_get(&self.subrs, u32(index))
	if !ok {
		return nil, .Malformed
	}
	return data, .None
}

@(private = "file")
type1_global_subr :: proc(ctx: ^Charstring_Context, _: i32) -> (charstring: []u8, err: Error) {
	// Type1 fonts don't have global subroutines
	return nil, .Missing_Resource
}

@(private = "file")
type1_font_weight_vector :: proc(ctx: ^Charstring_Context) -> []font_types.Fixed {
	self := container_of(ctx, Type1_Font, "charstring_context")
	return self.weight_vector[:]
}

@(private = "file")
type1_font_build_char_len :: proc(ctx: ^Charstring_Context) -> int {
	self := container_of(ctx, Type1_Font, "charstring_context")
	return self.build_char_len
}

@(private = "file", rodata)
type1_glyph_context_vtable := Charstring_Context_VTable {
	kind            = type1_charstring_kind,
	seac_components = type1_glyph_context_seac_components,
	global_subr     = type1_global_subr,
	subr            = type1_glyph_context_subr,
	weight_vector   = type1_glyph_context_weight_vector,
	build_char_len  = type1_glyph_context_build_char_len,
}

@(private = "file")
type1_glyph_context_seac_components :: proc(
	ctx: ^Charstring_Context,
	base_code: i32,
	accent_code: i32,
) -> (
	components: [2][]u8,
	err: Error,
) {
	self := container_of(ctx, Type1_Glyph_Context, "charstring_context")
	return type1_font_seac_components(&self.instance.font.charstring_context, base_code, accent_code)
}

@(private = "file")
type1_glyph_context_subr :: proc(ctx: ^Charstring_Context, index: i32) -> (charstring: []u8, err: Error) {
	self := container_of(ctx, Type1_Glyph_Context, "charstring_context")
	return type1_subfont_subr(self.subfont, index)
}

@(private = "file")
type1_glyph_context_weight_vector :: proc(ctx: ^Charstring_Context) -> []font_types.Fixed {
	self := container_of(ctx, Type1_Glyph_Context, "charstring_context")
	return self.instance.weights
}

@(private = "file")
type1_glyph_context_build_char_len :: proc(ctx: ^Charstring_Context) -> int {
	self := container_of(ctx, Type1_Glyph_Context, "charstring_context")
	return self.instance.font.build_char_len
}

// The most axes a multiple master font can have.
@(private = "file")
MAX_MASTER_AXES :: 4

// The most masters a multiple master font can have.
@(private = "file")
MAX_MASTERS :: 16

// The most points in the design map of one axis.
@(private = "file")
MAX_MAP_POINTS :: 20

// The blend dictionaries of a font as they are read, before they are
// checked against each other.
//
// Each `add` fails where FreeType refuses the whole font: a count out of
// range, a count that disagrees with one already read, or a second design
// map. A later axis type or position list replaces an earlier one, as in
// FreeType.
//
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L764>
//
// Free with `raw_blend_destroy`.
@(private = "file")
Raw_Blend :: struct {
	num_axes:       int,
	num_masters:    int,
	axis_names:     [dynamic]string, // Owned, as are its strings.
	positions:      bool,
	maps:           [dynamic][dynamic]Raw_Blend_Map, // Owned.
	weights:        [dynamic]font_types.Fixed, // Owned.
	build_char_len: int,
	// The allocator of what it owns.
	allocator:      runtime.Allocator,
}

// A point of a design map: a design coordinate and the blend coordinate it maps
// to.
@(private = "file")
Raw_Blend_Map :: struct {
	design: i32,
	blend:  font_types.Fixed,
}

@(private = "file")
raw_blend_default :: proc(allocator: runtime.Allocator) -> Raw_Blend {
	return {
		axis_names = make([dynamic]string, allocator),
		maps = make([dynamic][dynamic]Raw_Blend_Map, allocator),
		weights = make([dynamic]Fixed, allocator),
		allocator = allocator,
	}
}

@(private = "file")
delete_names :: proc(names: ^[dynamic]string, allocator: runtime.Allocator) {
	for name in names {
		delete(name, allocator)
	}
	delete(names^)
	names^ = nil
}

@(private = "file")
delete_maps :: proc(maps: ^[dynamic][dynamic]Raw_Blend_Map) {
	for &m in maps {
		delete(m)
	}
	delete(maps^)
	maps^ = nil
}

@(private = "file")
raw_blend_destroy :: proc(self: ^Raw_Blend) {
	delete_names(&self.axis_names, self.allocator)
	delete_maps(&self.maps)
	delete(self.weights)
	self^ = {}
}

@(private = "file")
raw_blend_set_num_axes :: proc(self: ^Raw_Blend, num_axes: int) -> bool {
	if num_axes == 0 || num_axes > MAX_MASTER_AXES {
		return false
	}
	if self.num_axes != 0 && self.num_axes != num_axes {
		return false
	}
	self.num_axes = num_axes
	return true
}

@(private = "file")
raw_blend_set_num_masters :: proc(self: ^Raw_Blend, num_masters: int) -> bool {
	if num_masters == 0 || num_masters > MAX_MASTERS {
		return false
	}
	if self.num_masters != 0 && self.num_masters != num_masters {
		return false
	}
	self.num_masters = num_masters
	return true
}

// Takes ownership of `names`.
@(private = "file")
raw_blend_add_axis_types :: proc(self: ^Raw_Blend, names: [dynamic]string) -> bool {
	names := names
	if !raw_blend_set_num_axes(self, len(names)) {
		delete_names(&names, self.allocator)
		return false
	}
	delete_names(&self.axis_names, self.allocator)
	self.axis_names = names
	return true
}

// Takes ownership of `positions`.
@(private = "file")
raw_blend_add_design_positions :: proc(self: ^Raw_Blend, positions: [dynamic][dynamic]font_types.Fixed) -> bool {
	defer {
		for position in positions {
			delete(position)
		}
		delete(positions)
	}
	raw_blend_set_num_masters(self, len(positions)) or_return
	num_axes := len(positions[0])
	for position in positions {
		if len(position) != num_axes {
			return false
		}
	}
	raw_blend_set_num_axes(self, num_axes) or_return
	// Only their presence matters: a font's masters sit at the corners
	// of the blend space, which the weights are computed for.
	self.positions = true
	return true
}

// Takes ownership of `maps`.
@(private = "file")
raw_blend_add_design_maps :: proc(self: ^Raw_Blend, maps: [dynamic][dynamic]Raw_Blend_Map) -> bool {
	maps := maps
	valid := len(self.maps) == 0 && raw_blend_set_num_axes(self, len(maps))
	for m in maps {
		valid &&= 0 < len(m) && len(m) <= MAX_MAP_POINTS
	}
	if !valid {
		delete_maps(&maps)
		return false
	}
	delete_maps(&self.maps)
	self.maps = maps
	return true
}

// Takes ownership of `weights`.
@(private = "file")
raw_blend_add_weights :: proc(self: ^Raw_Blend, weights: [dynamic]font_types.Fixed) -> bool {
	if !raw_blend_set_num_masters(self, len(weights)) {
		delete(weights)
		return false
	}
	delete(self.weights)
	self.weights = weights
	return true
}

// Returns the design space and the default weights, or `ok = false` where
// FreeType sets the blend aside and treats the font as an ordinary one.
//
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L2567>
//
// Returns memory from `allocator`; free with `multiple_master_destroy` and
// `delete`.
@(private = "file")
raw_blend_finish :: proc(
	self: ^Raw_Blend,
	allocator: runtime.Allocator,
) -> (
	multiple_master: Multiple_Master,
	weights: [dynamic]font_types.Fixed,
	ok: bool,
) {
	// Only masters at the corners of the blend space are supported.
	if self.num_axes == 0 || self.num_masters != 1 << uint(self.num_axes) {
		return
	}
	if len(self.weights) == 0 || !self.positions || len(self.maps) != self.num_axes {
		return
	}
	axes := make([dynamic]Master_Axis, 0, len(self.maps), allocator)
	for m, index in self.maps {
		axis := Master_Axis {
			design_points = make([dynamic]i32, 0, len(m), allocator),
			blend_points  = make([dynamic]Fixed, 0, len(m), allocator),
			allocator     = allocator,
		}
		if index < len(self.axis_names) {
			axis.name = strings.clone(self.axis_names[index], allocator)
		}
		for point in m {
			append(&axis.design_points, point.design)
			append(&axis.blend_points, point.blend)
		}
		append(&axes, axis)
	}
	multiple_master = {
		axes            = axes,
		num_masters     = self.num_masters,
		default_weights = slice.clone_to_dynamic(self.weights[:], allocator),
	}
	return multiple_master, slice.clone_to_dynamic(self.weights[:], allocator), true
}

// The design space of a multiple master font.
//
// A multiple master font holds two to sixteen masters at the corners of a
// blend space with one to four axes. An instance is a weighted blend of
// the masters, and its weights come from a position in that space, given
// as blend coordinates from 0 to 1 on each axis or as design coordinates,
// which each axis maps to blend coordinates.
//
// The conversions follow FreeType's, including where its arithmetic
// departs from the specification, so that an instance draws as it does
// in FreeType.
//
// Free with `multiple_master_destroy`.
Multiple_Master :: struct {
	axes:            [dynamic]Master_Axis, // Owned.
	num_masters:     int,
	default_weights: [dynamic]font_types.Fixed, // Owned.
}

// One axis of a multiple master font.
//
// Free with `master_axis_destroy`. `design_points` and `blend_points` have the same length.
Master_Axis :: struct {
	name:          Maybe(string), // Owned.
	design_points: [dynamic]i32, // Owned.
	blend_points:  [dynamic]font_types.Fixed, // Owned.
	// The allocator of `name`.
	allocator:     runtime.Allocator,
}

// Frees what the axis owns.
master_axis_destroy :: proc(self: ^Master_Axis) {
	delete(self.name.? or_else "", self.allocator)
	delete(self.design_points)
	delete(self.blend_points)
	self^ = {}
}

// Returns the lowest design coordinate.
master_axis_min_design :: proc(self: ^Master_Axis) -> i32 {
	if len(self.design_points) == 0 {
		return 0
	}
	return self.design_points[0]
}

// Returns the highest design coordinate.
master_axis_max_design :: proc(self: ^Master_Axis) -> i32 {
	if len(self.design_points) == 0 {
		return 0
	}
	return self.design_points[len(self.design_points) - 1]
}

// The cursor of `master_axis_design_map`.
Master_Axis_Design_Map_Iter :: struct {
	axis:  ^Master_Axis, // Borrowed: valid while the cursor is used.
	index: int,
}

// Returns the map from design coordinates to blend coordinates, as
// pairs in the font's order.
master_axis_design_map :: proc(self: ^Master_Axis) -> Master_Axis_Design_Map_Iter {
	return {axis = self, index = 0}
}

// The next pair of the design map.
master_axis_design_map_next :: proc(
	it: ^Master_Axis_Design_Map_Iter,
) -> (
	design: i32,
	blend: font_types.Fixed,
	ok: bool,
) {
	if it.index >= len(it.axis.design_points) || it.index >= len(it.axis.blend_points) {
		return
	}
	i := it.index
	it.index += 1
	return it.axis.design_points[i], it.axis.blend_points[i], true
}

// Returns the blend coordinate for a design coordinate.
//
// This follows FreeType's `T1_Set_MM_Design`, which interpolates
// between two points as though the first mapped to a blend of zero.
// The result is exact for a map whose interpolated points start at
// zero, as two point maps do.
//
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L555>
master_axis_design_to_blend :: proc(self: ^Master_Axis, design: i32) -> font_types.Fixed {
	designs := self.design_points[:]
	blends := self.blend_points[:]
	if len(blends) == 0 {
		return font_types.FIXED_ZERO
	}
	// The first point past `design`.
	a := len(designs)
	for p_design, p in designs {
		if design == p_design {
			return blends[p]
		}
		if design < p_design {
			a = p
			break
		}
	}
	if a == 0 {
		return blends[0]
	}
	if a == len(designs) {
		return blends[len(blends) - 1]
	}
	b := a - 1
	// FreeType leaves out `+ blends[before]`.
	return font_types.Fixed(
		saturate(
			mul_div_wide(
				i64(design) - i64(designs[b]),
				i64(i32(blends[a])) - i64(i32(blends[b])),
				i64(designs[a]) - i64(designs[b]),
			),
		),
	)
}

// Returns the design coordinate for a blend coordinate, a whole number.
//
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L218>
master_axis_blend_to_design :: proc(self: ^Master_Axis, blend: font_types.Fixed) -> i32 {
	designs := self.design_points[:]
	blends := self.blend_points[:]
	if len(designs) == 0 || blend <= blends[0] {
		return master_axis_min_design(self)
	}
	for j in 1 ..< len(designs) {
		if blend <= blends[j] {
			offset := mul_div_wide(
				i64(i32(blend)) - i64(i32(blends[j - 1])),
				i64(designs[j]) - i64(designs[j - 1]),
				i64(i32(blends[j])) - i64(i32(blends[j - 1])),
			)
			return saturate(i64(designs[j - 1]) + offset)
		}
	}
	return master_axis_max_design(self)
}

// Returns `a * b / c`, rounded as `fixed_mul_div` rounds, without
// overflowing on the way.
//
// Design maps hold any `i32`, so the differences between their points
// don't fit in one.
@(private = "file")
mul_div_wide :: proc "contextless" (a, b, c_: i64) -> i64 {
	// `abs(min(i64))` wraps to `min(i64)`, whose bits are the right u64.
	a_abs, b_abs, c_abs := u128(u64(abs(a))), u128(u64(abs(b))), u128(u64(abs(c_)))
	result := (a_abs * b_abs + (c_abs >> 1)) / c_abs if c_abs > 0 else 0x7FFFFFFF
	r := i64(min(result, u128(max(i64))))
	return -r if ((a < 0) != (b < 0)) != (c_ < 0) else r
}

// Clamps `value` to the range of an `i32`.
@(private = "file")
saturate :: proc "contextless" (value: i64) -> i32 {
	return i32(clamp(value, i64(min(i32)), i64(max(i32))))
}

// Frees what the design space owns.
multiple_master_destroy :: proc(self: ^Multiple_Master) {
	support.destroy_list(&self.axes, master_axis_destroy)
	delete(self.default_weights)
	self^ = {}
}

// Writes the blend coordinates of the font's default instance to
// `blend`, one per axis.
//
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L248>
multiple_master_default_blend :: proc(self: ^Multiple_Master, blend: []font_types.Fixed) {
	multiple_master_weights_to_blend(self, self.default_weights[:], blend)
}

// Writes the blend coordinates that give rise to `weights` to `blend`,
// one per axis.
//
// The blend on an axis is the sum of the weights of the masters at its
// far end.
multiple_master_weights_to_blend :: proc(
	self: ^Multiple_Master,
	weights: []font_types.Fixed,
	blend: []font_types.Fixed,
) {
	for axis in 0 ..< min(len(blend), len(self.axes)) {
		blend[axis] = font_types.FIXED_ZERO
		for master in 0 ..< min(len(weights), self.num_masters) {
			if master & (1 << uint(axis)) != 0 {
				blend[axis] += weights[master]
			}
		}
	}
}

// Writes the weights for the blend coordinates `blend` to `weights`, one
// per master.
//
// An axis without a coordinate takes the middle of its range.
//
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L383>
multiple_master_blend_to_weights :: proc(
	self: ^Multiple_Master,
	blend: []font_types.Fixed,
	weights: []font_types.Fixed,
) {
	for master in 0 ..< min(len(weights), self.num_masters) {
		result := font_types.FIXED_ONE
		for axis in 0 ..< len(self.axes) {
			if axis >= len(blend) {
				result >>= 1
				continue
			}
			coord := blend[axis]
			factor := font_types.FIXED_ONE - coord if master & (1 << uint(axis)) == 0 else coord
			if factor <= font_types.FIXED_ZERO {
				result = font_types.FIXED_ZERO
				break
			}
			if factor >= font_types.FIXED_ONE {
				continue
			}
			font_types.fixed_mul_assign(&result, factor)
		}
		weights[master] = result
	}
}

// Writes the blend coordinates for the design coordinates `design` to
// `blend`, one per axis.
//
// Each design coordinate is rounded to a whole number first. An axis
// without a coordinate takes half its range above zero, `(max - min) /
// 2`, which is the middle only of a range that starts at zero. Both
// follow FreeType's `T1_Set_Var_Design`, as does
// `master_axis_design_to_blend`.
//
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L653>
multiple_master_design_to_blend :: proc(
	self: ^Multiple_Master,
	design: []font_types.Fixed,
	blend: []font_types.Fixed,
) {
	for index in 0 ..< min(len(self.axes), len(blend)) {
		axis := &self.axes[index]
		coord: i32
		if index < len(design) {
			// FreeType's `FIXED_TO_INT`, which rounds a half away from
			// zero.
			bits := i32(design[index])
			coord = (bits + (0x8000 - (1 if bits < 0 else 0))) >> 16
		} else {
			coord = saturate((i64(master_axis_max_design(axis)) - i64(master_axis_min_design(axis))) / 2)
		}
		blend[index] = master_axis_design_to_blend(axis, coord)
	}
}

// A Type 1 font drawn with a given blend of its masters.
//
// For a multiple master font, the weights give the blend, one per master.
// `multiple_master_blend_to_weights` computes them for a position in the blend
// space. A font with no masters takes empty weights.
//
// It borrows the font and the weights.
Type1_Instance :: struct {
	font:    ^Type1_Font, // Borrowed: valid while the instance is used.
	weights: []font_types.Fixed, // Borrowed: valid while the instance is used.
}

// Associates character codes with glyph names and ids. It borrows the font.
Type1_Encoding :: struct {
	encoding:    ^Raw_Encoding, // Borrowed: valid while the font lives unchanged.
	charstrings: ^Charstrings, // Borrowed: valid while the font lives unchanged.
}

// Returns the predefined encoding, if any.
type1_encoding_predefined :: proc(self: ^Type1_Encoding) -> Maybe(Predefined_Encoding) {
	pre, ok := self.encoding.(Predefined_Encoding)
	return pre if ok else nil
}

// Returns the glyph name for the given character code; `ok` is false if the
// encoding has none. The name borrows the font, or is static data.
type1_encoding_glyph_name :: proc(self: ^Type1_Encoding, code: u8) -> (name: string, ok: bool) {
	switch enc in self.encoding^ {
	case Predefined_Encoding:
		return predefined_encoding_name(enc, code), true
	case [dynamic]font_types.Glyph_Id:
		if int(code) >= len(enc) {
			return
		}
		return charstrings_name(self.charstrings, u32(enc[code]))
	}
	return
}

// Maps a character code to a glyph identifier; `ok` is false if the encoding or
// the font has no glyph for it.
type1_encoding_map :: proc(self: ^Type1_Encoding, code: u8) -> (gid: font_types.Glyph_Id, ok: bool) {
	switch enc in self.encoding^ {
	case Predefined_Encoding:
		idx := charstrings_index_for_name(self.charstrings, predefined_encoding_name(enc, code)) or_return
		return font_types.Glyph_Id(idx), true
	case [dynamic]font_types.Glyph_Id:
		if int(code) >= len(enc) {
			return
		}
		return enc[code], true
	}
	return
}

// Raw dictionary data for a Type1 font.
//
// Free with `raw_dicts_destroy`.
@(private)
Raw_Dicts :: struct {
	// Data containing the base dicitionary.
	base:    []u8, // Borrowed: valid while the font data lives.
	// Data containing the decrypted private dictionary.
	private: [dynamic]u8, // Owned.
}

@(private)
raw_dicts_destroy :: proc(self: ^Raw_Dicts) {
	delete(self.private)
	self^ = {}
}

// Collects the private dictionary out of the decrypted bytes, whose first four
// are random garbage.
@(private = "file")
Private_Collector :: struct {
	seed:    u32,
	skipped: int,
	out:     ^[dynamic]u8,
}

@(private = "file")
private_collector_push :: proc(c_: ^Private_Collector, b: u8) {
	plain := decrypt_step(&c_.seed, b)
	if c_.skipped < 4 {
		c_.skipped += 1
		return
	}
	append(c_.out, plain)
}

// `ok` is false if `data` isn't a Type1 font. The base dictionary borrows
// `data`; free the result with `raw_dicts_destroy`.
@(private)
raw_dicts_make :: proc(data: []u8, allocator := context.allocator) -> (dicts: Raw_Dicts, ok: bool) {
	if tag, base_size, is_tag := decode_pfb_tag(data, 0); is_tag && tag == PFB_TEXT_SEGMENT_TAG {
		// We have a PFB; skip the tag
		pfb := get_range(data, 6, len(data)) or_return
		verify_header(pfb) or_return
		if int(base_size) > len(pfb) {
			return
		}
		base_dict, raw_private_dict := pfb[:int(base_size)], pfb[int(base_size):]
		// Decrypt private dict segments
		private_dict := make([dynamic]u8, allocator)
		collector := Private_Collector {
			seed = EEXEC_SEED,
			out  = &private_dict,
		}
		segments := decode_pfb_binary_segments(raw_private_dict)
		for segment in decode_pfb_binary_segments_next(&segments) {
			for b in segment {
				private_collector_push(&collector, b)
			}
		}
		return {base = base_dict, private = private_dict}, true
	}
	// We have a PFA
	verify_header(data) or_return
	// Now find the start of the private dictionary
	start := find_eexec_data(data) or_return
	base_dict, raw_private_dict := data[:start], data[start:]
	private_dict := make([dynamic]u8, allocator)
	collector := Private_Collector {
		seed = EEXEC_SEED,
		out  = &private_dict,
	}
	all_hex := len(raw_private_dict) > 3
	for b in raw_private_dict[:min(len(raw_private_dict), 4)] {
		all_hex &&= is_ascii_hexdigit(b)
	}
	if all_hex {
		// Hex decode and then decrypt
		hex := decode_hex(raw_private_dict)
		for b in decode_hex_next(&hex) {
			private_collector_push(&collector, b)
		}
	} else {
		// Just decrypt
		for b in raw_private_dict {
			private_collector_push(&collector, b)
		}
	}
	return {base = base_dict, private = private_dict}, true
}

@(private = "file")
verify_header :: proc(data: []u8) -> bool {
	return strings.has_prefix(string(data), "%!PS-AdobeFont") || strings.has_prefix(string(data), "%!FontType")
}

@(private)
PFB_TEXT_SEGMENT_TAG :: u16(0x8001)
@(private)
PFB_BINARY_SEGMENT_TAG :: u16(0x8002)

// Returns the PFB tag and segment size; `ok` is false where
// no segment starts at `start`.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1parse.c#L69>
@(private)
decode_pfb_tag :: proc(data: []u8, start: int) -> (tag: u16, size: u32, ok: bool) {
	header := get_range(data, start, start + 6) or_return
	t := (u16(header[0]) << 8) | u16(header[1])
	if t == PFB_BINARY_SEGMENT_TAG || t == PFB_TEXT_SEGMENT_TAG {
		s := u32(header[2]) | u32(header[3]) << 8 | u32(header[4]) << 16 | u32(header[5]) << 24
		return t, s, true
	}
	return
}

// The cursor of `decode_pfb_binary_segments`.
@(private)
Decode_Pfb_Binary_Segments_Iter :: struct {
	data: []u8, // Borrowed: valid while the cursor is used.
	pos:  int,
}

// Returns an iterator over the sequence of PFB binary segments.
@(private)
decode_pfb_binary_segments :: proc(data: []u8) -> Decode_Pfb_Binary_Segments_Iter {
	return {data = data, pos = 0}
}

// The next binary segment, which borrows the data.
@(private)
decode_pfb_binary_segments_next :: proc(it: ^Decode_Pfb_Binary_Segments_Iter) -> (segment: []u8, ok: bool) {
	tag, len_ := decode_pfb_tag(it.data, it.pos) or_return
	// FT only decodes the sequence of binary segments here
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1parse.c#L286>
	if tag != PFB_BINARY_SEGMENT_TAG {
		return
	}
	// Skip tag and size bytes
	start := it.pos + 6
	end := start + int(len_)
	segment = get_range(it.data, start, end) or_return
	it.pos = end
	return segment, true
}

// Helper to find the position of the data following the 'eexec' token.
//
// Unsurprisingly, more complicated than it should be.
@(private)
find_eexec_data :: proc(data: []u8) -> (start: int, ok: bool) {
	// Use a parser to avoid catching "eexec" in a comment or string
	// which apparently occurs in some fonts.
	parser := Type1_Parser {
		data = data,
	}
	for token in type1_parser_next(&parser) {
		if !type1_token_is_raw(token, "eexec") {
			continue
		}
		start = parser.pos
		// FreeType has some unfun logic for skipping whitespace
		// after the eexec token
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1parse.c#L382>
		linefeed_pos: Maybe(int)
		scan: for start < len(data) {
			switch data[start] {
			case ' ', '\t':
			case '\n':
				linefeed_pos = start
			case '\r':
				// If we've already seen \n or there is not a \n later
				// in the data, then stop at this \r
				if linefeed_pos == nil {
					offset, found := slice.linear_search(data[start:], '\n')
					linefeed_pos = start + offset if found else 0
				}
				if (linefeed_pos.? or_else 0) < start {
					break scan
				}
			case:
				break scan
			}
			start += 1
		}
		if start == len(data) {
			// eexec not properly terminated
			return 0, false
		}
		return start, true
	}
	return 0, false
}

// The cursor of `decode_hex`.
@(private)
Decode_Hex_Iter :: struct {
	bytes: []u8, // Borrowed: valid while the cursor is used.
	pos:   int,
	pad:   u32,
}

// Converts hex formatted data to associated bytes.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psconv.c#L464>
@(private)
decode_hex :: proc(bytes_: []u8) -> Decode_Hex_Iter {
	return {bytes = bytes_, pos = 0, pad = 0x1}
}

// The next decoded byte. A call after the end of the hex digits may go on
// decoding past the byte that ended them.
@(private)
decode_hex_next :: proc(it: ^Decode_Hex_Iter) -> (byte: u8, ok: bool) {
	loop: for it.pos < len(it.bytes) {
		c := it.bytes[it.pos]
		it.pos += 1
		digit: u8
		switch c {
		case '0' ..= '9':
			digit = c - '0'
		case 'a' ..= 'f':
			digit = c - 'a' + 10
		case 'A' ..= 'F':
			digit = c - 'A' + 10
		case:
			if is_whitespace(c) {
				continue
			}
			break loop
		}
		it.pad = (it.pad << 4) | u32(digit)
		if it.pad & 0x100 != 0 {
			res := u8(it.pad)
			it.pad = 0x1
			return res, true
		}
	}
	if it.pad != 0x1 {
		res := u8(it.pad << 4)
		it.pad = 0x1
		return res, true
	}
	return 0, false
}

// Decryption seed for eexec segment.
@(private)
EEXEC_SEED :: u32(55665)

// Decryption seed for charstring (and subroutine) data.
@(private)
CHARSTRING_SEED :: u32(4330)

// One step of the decryption: the plain byte for `b`, advancing `seed`.
@(private = "file")
decrypt_step :: #force_inline proc "contextless" (seed: ^u32, b: u8) -> u8 {
	b := u32(b)
	plain := b ~ (seed^ >> 8)
	seed^ = ((b + seed^) * 52845 + 22719) & 0xFFFF
	return u8(plain)
}

// The cursor of `decrypt`.
@(private)
Decrypt_Iter :: struct {
	bytes: []u8, // Borrowed: valid while the cursor is used.
	pos:   int,
	seed:  u32,
}

// Returns an iterator yielding the decrypted bytes.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psconv.c#L557>
@(private)
decrypt :: proc(bytes_: []u8, seed: u32) -> Decrypt_Iter {
	return {bytes = bytes_, pos = 0, seed = seed}
}

// The next decrypted byte.
@(private)
decrypt_next :: proc(it: ^Decrypt_Iter) -> (byte: u8, ok: bool) {
	if it.pos >= len(it.bytes) {
		return
	}
	b := it.bytes[it.pos]
	it.pos += 1
	return decrypt_step(&it.seed, b), true
}

@(private)
is_whitespace :: proc "contextless" (c_: u8) -> bool {
	switch c_ {
	case ' ', '\n', '\r', '\t', 0, 0x0C:
		return true
	}
	return false
}

// Characters that always delimit tokens.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/include/freetype/internal/psaux.h#L1398>
@(private = "file")
is_special :: proc "contextless" (c_: u8) -> bool {
	switch c_ {
	case '(', ')', '<', '>', '[', ']', '{', '}', '/', '%':
		return true
	}
	return false
}

@(private = "file")
is_special_or_whitespace :: proc(c_: u8) -> bool {
	return is_special(c_) || is_whitespace(c_)
}

@(private = "file")
is_ascii_digit :: #force_inline proc "contextless" (c_: u8) -> bool {
	return c_ >= '0' && c_ <= '9'
}

@(private)
is_ascii_hexdigit :: #force_inline proc "contextless" (c_: u8) -> bool {
	return is_ascii_digit(c_) || (c_ >= 'a' && c_ <= 'f') || (c_ >= 'A' && c_ <= 'F')
}

// `ok` is false unless `0 <= start <= end <= len(data)`.
@(private)
get_range :: #force_inline proc "contextless" (data: []u8, start, end: int) -> (sub: []u8, ok: bool) {
	if start < 0 || start > end || end > len(data) {
		return nil, false
	}
	return data[start:end], true
}

// Preserve valid UTF-8 names; otherwise decode each source byte as Latin-1.
//
// A valid name aliases `bytes_`, a decoded one lives in temp memory.
@(private)
decode_name :: proc(bytes_: []u8) -> string {
	if utf8.valid_string(string(bytes_)) {
		return string(bytes_)
	}
	out := make([dynamic]u8, 0, len(bytes_) * 2, context.temp_allocator)
	for b in bytes_ {
		if b < 0x80 {
			append(&out, b)
		} else {
			append(&out, 0xC0 | (b >> 6), 0x80 | (b & 0x3F))
		}
	}
	return string(out[:])
}

// A PostScript token. `type1_token_equal` compares two.
@(private)
Type1_Token :: union #no_nil {
	// A line comment, when explicitly requested by the CID parser.
	Type1_Token_Comment,
	// Integers
	i64,
	// Literal strings, delimited by ()
	Type1_Token_Lit_String,
	// Hex strings, delimited by <>
	Type1_Token_Hex_String,
	// Procedures, delimited by {}
	Type1_Token_Proc,
	// Binary blobs
	Type1_Token_Binary,
	// Names, preceded by /
	Type1_Token_Name,
	// All other raw tokens (identifiers and self-delimiting punctuation)
	Type1_Token_Raw,
}
@(private)
Type1_Token_Comment :: distinct []u8
@(private)
Type1_Token_Lit_String :: distinct []u8
@(private)
Type1_Token_Hex_String :: distinct []u8
@(private)
Type1_Token_Proc :: distinct []u8
@(private)
Type1_Token_Binary :: distinct []u8
@(private)
Type1_Token_Name :: distinct []u8
@(private)
Type1_Token_Raw :: distinct []u8

@(private)
type1_token_equal :: proc(a, b: Type1_Token) -> bool {
	switch x in a {
	case Type1_Token_Comment:
		return string(x) == string(b.(Type1_Token_Comment) or_return)
	case i64:
		return x == (b.(i64) or_return)
	case Type1_Token_Lit_String:
		return string(x) == string(b.(Type1_Token_Lit_String) or_return)
	case Type1_Token_Hex_String:
		return string(x) == string(b.(Type1_Token_Hex_String) or_return)
	case Type1_Token_Proc:
		return string(x) == string(b.(Type1_Token_Proc) or_return)
	case Type1_Token_Binary:
		return string(x) == string(b.(Type1_Token_Binary) or_return)
	case Type1_Token_Name:
		return string(x) == string(b.(Type1_Token_Name) or_return)
	case Type1_Token_Raw:
		return string(x) == string(b.(Type1_Token_Raw) or_return)
	}
	return false
}

// Whether `token` is the raw token `raw`.
@(private)
type1_token_is_raw :: proc(token: Type1_Token, raw: string) -> bool {
	r, ok := token.(Type1_Token_Raw)
	return ok && string(r) == raw
}

// Collection of subroutines.
//
// Free with `subrs_destroy`.
@(private)
Subrs :: struct {
	// Packed data for all subroutines.
	data:     [dynamic]u8, // Owned.
	// Index mapping subroutine number to range in the packed data. Sorted
	// by subroutine number.
	index:    [dynamic]Subrs_Index, // Owned.
	// If true, subroutine number == index so we don't need to
	// bsearch.
	is_dense: bool,
}

// An entry of `Subrs.index`: a subroutine number and its range in the packed
// data.
@(private)
Subrs_Index :: struct {
	number: u32,
	range:  Range(int),
}

@(private)
subrs_default :: proc(allocator := context.allocator) -> Subrs {
	return {data = make([dynamic]u8, allocator), index = make([dynamic]Subrs_Index, allocator)}
}

@(private)
subrs_destroy :: proc(self: ^Subrs) {
	delete(self.data)
	delete(self.index)
	self^ = {}
}

// The subroutine with number `index`, which borrows `self`.
@(private)
subrs_get :: proc(self: ^Subrs, index: u32) -> (data: []u8, ok: bool) {
	entry_idx := int(index)
	if !self.is_dense {
		entry_idx = support.binary_search_by(self.index[:], index, proc(e: Subrs_Index, key: u32) -> slice.Ordering {
			return slice.cmp(e.number, key)
		}) or_return
	}
	if entry_idx >= len(self.index) {
		return
	}
	r := self.index[entry_idx].range
	return get_range(self.data[:], r.start, r.end)
}

@(private)
Charstring_Entry :: struct {
	name: Range(int),
	data: Range(int),
}

// Collection of charstrings.
//
// Free with `charstrings_destroy`.
@(private)
Charstrings :: struct {
	// Packed data for all charstrings.
	data:              [dynamic]u8, // Owned.
	// Packed data for all glyph names.
	names:             [dynamic]u8, // Owned.
	// Index containing all charstrings.
	index:             [dynamic]Charstring_Entry, // Owned.
	// If notdef was remapped, holds the original index of the notdef
	// charstring.
	orig_notdef_index: Maybe(int),
}

@(private)
charstrings_default :: proc(allocator := context.allocator) -> Charstrings {
	return {
		data = make([dynamic]u8, allocator),
		names = make([dynamic]u8, allocator),
		index = make([dynamic]Charstring_Entry, allocator),
	}
}

@(private)
charstrings_destroy :: proc(self: ^Charstrings) {
	delete(self.data)
	delete(self.names)
	delete(self.index)
	self^ = {}
}

@(private)
charstrings_num_glyphs :: proc(self: ^Charstrings) -> u32 {
	return u32(len(self.index))
}

// The charstring of glyph `index`, which borrows `self`.
@(private)
charstrings_get :: proc(self: ^Charstrings, index: u32) -> (data: []u8, ok: bool) {
	if int(index) >= len(self.index) {
		return
	}
	r := self.index[index].data
	return get_range(self.data[:], r.start, r.end)
}

// The name of glyph `index`, which borrows `self`.
@(private)
charstrings_name :: proc(self: ^Charstrings, index: u32) -> (name: string, ok: bool) {
	if int(index) >= len(self.index) {
		return
	}
	r := self.index[index].name
	bytes := get_range(self.names[:], r.start, r.end) or_return
	if !utf8.valid_string(string(bytes)) {
		return
	}
	return string(bytes), true
}

// The first glyph named `name`.
@(private)
charstrings_index_for_name :: proc(self: ^Charstrings, name: string) -> (index: u32, ok: bool) {
	for entry, idx in self.index {
		if n, has := get_range(self.names[:], entry.name.start, entry.name.end); has && string(n) == name {
			return u32(idx), true
		}
	}
	return
}

@(private)
charstrings_push :: proc(self: ^Charstrings, name: []u8, data: []u8, len_iv: i64) {
	start := len(self.data)
	append_charstring(&self.data, data, len_iv)
	end := len(self.data)
	name_start := len(self.names)
	append(&self.names, decode_name(name))
	name_end := len(self.names)
	append(&self.index, Charstring_Entry{name = {name_start, name_end}, data = {start, end}})
}

// Appends a charstring's or subroutine's bytes, decrypted and without their
// first `len_iv` bytes, or as they are if `len_iv` is negative.
@(private)
append_charstring :: proc(out: ^[dynamic]u8, data: []u8, len_iv: i64) {
	if len_iv < 0 {
		append(out, ..data)
		return
	}
	dec := decrypt(data, CHARSTRING_SEED)
	skipped := i64(0)
	for b in decrypt_next(&dec) {
		if skipped < len_iv {
			skipped += 1
			continue
		}
		append(out, b)
	}
}

// Encoding that maps characters to glyph identifiers. `raw_encoding_equal`
// compares two.
//
// Free with `raw_encoding_destroy`.
@(private)
Raw_Encoding :: union #no_nil {
	Predefined_Encoding,
	[dynamic]font_types.Glyph_Id,
}

@(private)
raw_encoding_destroy :: proc(self: ^Raw_Encoding) {
	if custom, ok := self.([dynamic]font_types.Glyph_Id); ok {
		delete(custom)
	}
	self^ = Predefined_Encoding.Standard
}

@(private)
raw_encoding_equal :: proc(a, b: Raw_Encoding) -> bool {
	switch x in a {
	case Predefined_Encoding:
		return x == (b.(Predefined_Encoding) or_return)
	case [dynamic]font_types.Glyph_Id:
		y := b.([dynamic]font_types.Glyph_Id) or_return
		return slice.equal(x[:], y[:])
	}
	return false
}

// Simulated .notdef glyph, same as FreeType:
//
// 0 333 hsbw endchar
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L2192>
@(private, rodata)
notdef_glyph := [5]u8{0x8B, 0xF7, 0xE1, 0x0D, 0x0E}

// A cursor over PostScript source. A copy goes on by itself.
@(private)
Type1_Parser :: struct {
	data: []u8, // Borrowed: valid while the parser is used.
	pos:  int,
}

// The next token, which borrows the data; `ok` is false at the end or
// where the data is malformed.
@(private)
type1_parser_next :: proc(self: ^Type1_Parser) -> (token: Type1_Token, ok: bool) {
	return type1_parser_next_token(self, false)
}

// `type1_parser_next`, which gives line comments too if `comments` is true.
@(private)
type1_parser_next_token :: proc(self: ^Type1_Parser, comments: bool) -> (token: Type1_Token, ok: bool) {
	// Roughly follows the logic of ps_parser_skip_PS_token
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psobjs.c#L482>
	for {
		type1_parser_skip_whitespace(self) or_return
		start := self.pos
		c := type1_parser_next_byte(self) or_return
		switch c {
		// Line comment
		case '%':
			type1_parser_skip_line(self)
			if comments {
				return Type1_Token_Comment(self.data[start:self.pos]), true
			}
		// Procedures
		case '{':
			return type1_parser_read_proc(self, start)
		// Literal strings
		case '(':
			return type1_parser_read_lit_string(self, start)
		case '<':
			if b, has := type1_parser_peek_byte(self); has && b == '<' {
				// Just ignore these
				self.pos += 1
				continue
			}
			// Hex string: hex digits and whitespace
			return type1_parser_read_hex_string(self, start)
		case '>':
			// We consume single '>' when parsing hex strings so a
			// double >> is expected here
			b := type1_parser_next_byte(self) or_return
			if b != '>' {
				return
			}
		// Name
		case '/':
			if b, has := type1_parser_peek_byte(self); has {
				if is_special(b) {
					return Type1_Token_Name{}, true
				}
				if is_whitespace(b) {
					self.pos += 1
					return Type1_Token_Name{}, true
				}
				count := type1_parser_skip_until(self, is_special_or_whitespace)
				name := get_range(self.data, start + 1, start + count) or_return
				return Type1_Token_Name(name), true
			}
		// Brackets
		case '[', ']':
			data := get_range(self.data, start, start + 1) or_return
			return Type1_Token_Raw(data), true
		case:
			count := type1_parser_skip_until(self, is_special_or_whitespace)
			content := get_range(self.data, start, start + count) or_return
			// Look for numbers but don't try to parse fractional
			// values since we want to handle those with special
			// precision
			if (is_ascii_digit(c) || c == '-') && !slice.contains(content, '.') {
				if int_, is_int := decode_int(content); is_int {
					// HACK: if we have an int followed by RD or -|
					// then is a binary blob in Type1. Hack because
					// this is not actually how PostScript works
					// but Type1 fonts define /RD procs and this
					// pattern is used by FreeType.
					// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L1351>
					if type1_parser_accept_blob_start(self) {
						// skip a single space
						self.pos += 1
						// read the internal data
						data := type1_parser_read_bytes(self, int_) or_return
						// there's often some form of terminator here
						// but let the calling code handle it because
						// some buggy fonts may omit it
						return Type1_Token_Binary(data), true
					}
					return int_, true
				}
			}
			return Type1_Token_Raw(content), true
		}
	}
}

// Special lookahead case for RD or -| which indicates a binary blob in
// Type1 fonts.
@(private = "file")
type1_parser_accept_blob_start :: proc(self: ^Type1_Parser) -> bool {
	p := self^
	type1_parser_skip_whitespace(&p)
	start := p.pos
	type1_parser_skip_until(&p, is_special_or_whitespace)
	end := p.pos
	s := string(get_range(self.data, start, end) or_return)
	if s != "RD" && s != "-|" {
		return false
	}
	self.pos = end
	return true
}

@(private = "file")
type1_parser_accept :: proc(self: ^Type1_Parser, token: Type1_Token) -> bool {
	p := self^
	type1_parser_expect(&p, token) or_return
	self.pos = p.pos
	return true
}

@(private)
type1_parser_expect :: proc(self: ^Type1_Parser, token: Type1_Token) -> bool {
	next := type1_parser_next(self) or_return
	return type1_token_equal(next, token)
}

// The raw token `raw`, borrowing the constant.
@(private)
raw_token :: #force_inline proc(raw: string) -> Type1_Token {
	return Type1_Token_Raw(transmute([]u8)raw)
}

@(private)
type1_parser_next_byte :: proc(self: ^Type1_Parser) -> (byte: u8, ok: bool) {
	b := type1_parser_peek_byte(self) or_return
	self.pos += 1
	return b, true
}

@(private = "file")
type1_parser_peek_byte :: proc(self: ^Type1_Parser) -> (byte: u8, ok: bool) {
	if self.pos < 0 || self.pos >= len(self.data) {
		return
	}
	return self.data[self.pos], true
}

@(private = "file")
type1_parser_read_bytes :: proc(self: ^Type1_Parser, len_: i64) -> (content: []u8, ok: bool) {
	if len_ < 0 {
		return
	}
	end, overflow := intrinsics.overflow_add(i64(self.pos), len_)
	if overflow || end > i64(len(self.data)) {
		return
	}
	content = get_range(self.data, self.pos, int(end)) or_return
	self.pos = int(end)
	return content, true
}

@(private = "file")
type1_parser_skip_whitespace :: proc(self: ^Type1_Parser) -> bool {
	for {
		b := type1_parser_peek_byte(self) or_return
		if !is_whitespace(b) {
			return true
		}
		self.pos += 1
	}
}

@(private = "file")
type1_parser_skip_line :: proc(self: ^Type1_Parser) {
	for c in type1_parser_next_byte(self) {
		if c == '\n' || c == '\r' {
			break
		}
	}
}

@(private = "file")
type1_parser_skip_until :: proc(self: ^Type1_Parser, f: proc(c: u8) -> bool) -> int {
	count := 0
	for byte in type1_parser_peek_byte(self) {
		if f(byte) {
			break
		}
		self.pos += 1
		count += 1
	}
	return count + 1
}

@(private = "file")
type1_parser_read_proc :: proc(self: ^Type1_Parser, start: int) -> (token: Type1_Token, ok: bool) {
	nest_depth := i32(1)
	loop: for c in type1_parser_next_byte(self) {
		switch c {
		case '{':
			overflow: bool
			nest_depth, overflow = intrinsics.overflow_add(nest_depth, 1)
			if overflow {
				return
			}
		case '}':
			nest_depth -= 1
			if nest_depth == 0 {
				break loop
			}
		// Skip over comments
		case '%':
			type1_parser_skip_line(self)
		// Skip over literal strings since they can contain braces
		case '(':
			_ = type1_parser_read_lit_string(self, self.pos - 1) or_return
		}
	}
	if nest_depth != 0 {
		// unterminated procedure
		return
	}
	end := self.pos
	data := get_range(self.data, start + 1, end - 1) or_return
	return Type1_Token_Proc(data), true
}

@(private = "file")
type1_parser_read_lit_string :: proc(self: ^Type1_Parser, start: int) -> (token: Type1_Token, ok: bool) {
	nest_depth := i32(1)
	loop: for c in type1_parser_next_byte(self) {
		switch c {
		case '(':
			overflow: bool
			nest_depth, overflow = intrinsics.overflow_add(nest_depth, 1)
			if overflow {
				return
			}
		case ')':
			nest_depth -= 1
			if nest_depth == 0 {
				break loop
			}
		// Escape sequence
		case '\\':
			// Just eat the next byte. We only care
			// about avoiding \( and \) anyway.
			_ = type1_parser_next_byte(self) or_return
		}
	}
	if nest_depth != 0 {
		// unterminated string
		return
	}
	end := self.pos
	data := get_range(self.data, start + 1, end - 1) or_return
	return Type1_Token_Lit_String(data), true
}

@(private = "file")
type1_parser_read_hex_string :: proc(self: ^Type1_Parser, start: int) -> (token: Type1_Token, ok: bool) {
	for c in type1_parser_next_byte(self) {
		if !is_whitespace(c) && !is_ascii_hexdigit(c) {
			break
		}
	}
	end := self.pos
	if last, has := get_range(self.data, end - 1, end); !has || last[0] != '>' {
		// unterminated hex string
		return
	}
	data := get_range(self.data, start + 1, end - 1) or_return
	return Type1_Token_Hex_String(data), true
}

@(private)
type1_parser_read_int :: proc(self: ^Type1_Parser) -> (value: i64, ok: bool) {
	t := type1_parser_next(self) or_return
	return t.(i64)
}

@(private)
type1_parser_read_num_as_int :: proc(self: ^Type1_Parser) -> (value: i32, ok: bool) {
	token := type1_parser_next(self) or_return
	switch t in token {
	case i64:
		return i32(t), true
	// Note, FT calls PS_Conv_ToInt for fields that might contain
	// fractional bits but just ignores everything after the
	// initial integer, so we do the same
	case Type1_Token_Raw:
		n, _ := decode_int_prefix(([]u8)(t), 0) or_return
		return i32(n), true
	case Type1_Token_Lit_String,
	     Type1_Token_Hex_String,
	     Type1_Token_Proc,
	     Type1_Token_Binary,
	     Type1_Token_Name,
	     Type1_Token_Comment:
		return
	}
	return
}

// Returns memory from `allocator`.
@(private)
type1_parser_read_string :: proc(self: ^Type1_Parser, allocator := context.allocator) -> (value: string, ok: bool) {
	token := type1_parser_next(self) or_return
	switch t in token {
	// FreeType accepts a name or a string here
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psobjs.c#L1123>
	case Type1_Token_Name:
		return strings.clone(decode_name(([]u8)(t)), allocator), true
	case Type1_Token_Lit_String:
		return strings.clone(decode_name(([]u8)(t)), allocator), true
	case i64, Type1_Token_Hex_String, Type1_Token_Proc, Type1_Token_Binary, Type1_Token_Raw, Type1_Token_Comment:
		return
	}
	return
}

// Reads a string into `dst` and frees the one it held. If there is no string to
// read, `dst` becomes nil.
@(private)
type1_parser_replace_string :: proc(self: ^Type1_Parser, dst: ^Maybe(string), allocator: runtime.Allocator) {
	delete(dst.? or_else "", allocator)
	value, ok := type1_parser_read_string(self, allocator)
	dst^ = value if ok else nil
}

// Parse a font matrix.
//
// Like FreeType, this is designed assuming a upem of 1000 and produces
// an identity matrix in that case. This is, the result is scaled such
// that 0.001 yields a value of 1.0.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L1403>
@(private)
type1_parser_read_font_matrix :: proc(self: ^Type1_Parser) -> (value: Scaled_Font_Matrix, ok: bool) {
	value, _ = type1_parser_read_font_matrix_with_scale(self) or_return
	return value, true
}

// `type1_parser_read_font_matrix`, which also tells whether the matrix changes
// the UPEM.
//
// CID fonts update their face UPEM only for non-default yy values,
// including values whose normalized UPEM rounds back to 1000.
@(private)
type1_parser_read_font_matrix_with_scale :: proc(
	self: ^Type1_Parser,
) -> (
	value: Scaled_Font_Matrix,
	changes_upem: bool,
	ok: bool,
) {
	components: [6]Fixed
	// accept [ or { to match FreeType
	inner: Type1_Parser
	parser := self
	bracketed := type1_parser_accept(self, raw_token("["))
	if !bracketed {
		token := type1_parser_next(self) or_return
		inner.data = ([]u8)(token.(Type1_Token_Proc) or_return)
		parser = &inner
	}
	// read all components
	for &component in components {
		token := type1_parser_next(parser) or_return
		switch t in token {
		case i64:
			v, overflow := intrinsics.overflow_mul(i32(t), 1000)
			if overflow {
				return
			}
			component = font_types.fixed_from_i32(v)
		case Type1_Token_Raw:
			component = decode_fixed(([]u8)(t), 3) or_return
		case Type1_Token_Lit_String,
		     Type1_Token_Hex_String,
		     Type1_Token_Proc,
		     Type1_Token_Binary,
		     Type1_Token_Name,
		     Type1_Token_Comment:
			return
		}
	}
	// FreeType doesn't validate the closing delimiter, so just skip
	if bracketed {
		_ = type1_parser_next(parser) or_return
	}
	temp_scale := font_types.fixed_abs(components[3])
	if temp_scale == font_types.FIXED_ZERO {
		return
	}
	upem := i32(1000)
	if temp_scale != font_types.FIXED_ONE {
		upem = i32(font_types.fixed_div(font_types.Fixed(1000), temp_scale))
		for &component, i in components {
			// components[3] over its own magnitude is one
			if i == 3 {
				component = -font_types.FIXED_ONE if component < font_types.FIXED_ZERO else font_types.FIXED_ONE
			} else {
				font_types.fixed_div_assign(&component, temp_scale)
			}
		}
	}
	// offsets must be expressed in integer font units
	for &offset in components[4:] {
		offset >>= 16
	}
	matrix_ := font_types.matrix_from_elements(components)
	if is_degenerate(&matrix_) {
		return
	}
	return {matrix_ = matrix_, scale = upem}, temp_scale != font_types.FIXED_ONE, true
}

// Parse the set of subroutines.
//
// The `len_iv` parameter defines the number of prefix padding bytes for
// encrypted data. If < 0, then the data is not encrypted.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L1720>
//
// Returns memory from `allocator`; free with `subrs_destroy`.
@(private)
type1_parser_read_subrs :: proc(
	self: ^Type1_Parser,
	len_iv: i64,
	allocator := context.allocator,
) -> (
	subrs: Subrs,
	ok: bool,
) {
	subrs = subrs_default(allocator)
	defer if !ok {
		subrs_destroy(&subrs)
	}
	first := type1_parser_next(self) or_return
	switch t in first {
	case Type1_Token_Raw:
		if string(t) != "[" {
			return
		}
		// Just an empty array
		type1_parser_expect(self, raw_token("]")) or_return
		return subrs, true
	case i64:
		if t < 0 {
			return
		}
	case Type1_Token_Lit_String,
	     Type1_Token_Hex_String,
	     Type1_Token_Proc,
	     Type1_Token_Binary,
	     Type1_Token_Name,
	     Type1_Token_Comment:
		return
	}
	type1_parser_expect(self, raw_token("array")) or_return
	is_dense := true
	// The pattern for each subroutine is `dup <subr_num> <data>`
	for type1_parser_accept(self, raw_token("dup")) {
		a := type1_parser_next(self) or_return
		b := type1_parser_next(self) or_return
		n := a.(i64) or_return
		data := b.(Type1_Token_Binary) or_return
		// Skip the NP, | or noaccess. FreeType just skips whatever happens
		// to be here
		type1_parser_next(self)
		// There might be an additional put token following the binary data
		type1_parser_accept(self, raw_token("put"))
		if n < 0 || n > i64(max(u32)) {
			return
		}
		subr_num := u32(n)
		if int(subr_num) != len(subrs.index) {
			is_dense = false
		}
		start := len(subrs.data)
		append_charstring(&subrs.data, ([]u8)(data), len_iv)
		end := len(subrs.data)
		append(&subrs.index, Subrs_Index{subr_num, {start, end}})
	}
	// If we don't have a dense set, sort the index by number
	if !is_dense {
		support.sort_unstable_by_key(
			subrs.index[:],
			proc(entry: Subrs_Index) -> u32 {return entry.number},
			{not_copy = true},
		)
	}
	subrs.is_dense = is_dense
	return subrs, true
}

// Parse the set of charstrings.
//
// The `len_iv` parameter defines the number of prefix padding bytes for
// encrypted data. If < 0, then the data is not encrypted.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L1919>
//
// Returns memory from `allocator`; free with `charstrings_destroy`.
@(private)
type1_parser_read_charstrings :: proc(
	self: ^Type1_Parser,
	len_iv: i64,
	allocator := context.allocator,
) -> (
	charstrings: Charstrings,
	ok: bool,
) {
	charstrings = charstrings_default(allocator)
	defer if !ok {
		charstrings_destroy(&charstrings)
	}
	first := type1_parser_next(self) or_return
	if n, is_int := first.(i64); !is_int || n < 0 {
		return
	}
	notdef_idx: Maybe(int)
	loop: for token in type1_parser_next(self) {
		name: []u8
		switch t in token {
		// Stop when we find a `def` or `end` keyword.
		// The ugliness matches the FT logic to handle some malformed
		// fonts:
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L2006>
		case Type1_Token_Raw:
			// but ignore `def` if no charstring has been seen
			if string(t) == "end" || string(t) == "def" && len(charstrings.index) != 0 {
				next, has := type1_parser_peek_byte(self)
				if has && is_special_or_whitespace(next) {
					break loop
				}
			}
			continue
		case Type1_Token_Name:
			name = ([]u8)(t)
		case i64,
		     Type1_Token_Lit_String,
		     Type1_Token_Hex_String,
		     Type1_Token_Proc,
		     Type1_Token_Binary,
		     Type1_Token_Comment:
			continue
		}
		if string(name) == ".notdef" {
			notdef_idx = len(charstrings.index)
		}
		next := type1_parser_next(self) or_return
		data := next.(Type1_Token_Binary) or_return
		charstrings_push(&charstrings, name, ([]u8)(data), len_iv)
	}
	if idx, found := notdef_idx.?; found {
		// .notdef found but at incorrect location. Swap with the
		// glyph at 0
		if idx != 0 {
			slice.swap(charstrings.index[:], 0, idx)
			charstrings.orig_notdef_index = idx
		}
	} else {
		// .notdef not found. Add it to the end and then swap with
		// the glyph at 0
		end := len(charstrings.index)
		charstrings_push(&charstrings, transmute([]u8)string(".notdef"), notdef_glyph[:], -1)
		slice.swap(charstrings.index[:], 0, end)
		charstrings.orig_notdef_index = end
	}
	return charstrings, true
}

// Reads a `/FontBBox`, each component rounded to a whole unit as
// FreeType rounds it.
//
// In the `/Blend` dictionary of a multiple master font, each component
// is an array with a value for each master. FreeType stores master 0's
// box over the font's own, so this returns master 0's values.
@(private)
type1_parser_read_font_bbox :: proc(self: ^Type1_Parser) -> (bbox: [4]font_types.Fixed, ok: bool) {
	// accept [ or { to match FreeType
	// Note that we parse { as a procedure so this needs some special
	// handling
	inner: Type1_Parser
	parser: ^Type1_Parser
	if type1_parser_accept(self, raw_token("[")) {
		parser = self
	} else {
		token := type1_parser_next(self) or_return
		inner.data = ([]u8)(token.(Type1_Token_Proc) or_return)
		parser = &inner
	}
	// read all components
	for &component in bbox {
		token := type1_parser_next(parser) or_return
		value: Fixed
		switch t in token {
		case Type1_Token_Proc:
			masters := Type1_Parser {
				data = ([]u8)(t),
			}
			value = type1_parser_read_fixed(&masters) or_return
		case Type1_Token_Raw:
			if string(t) == "[" {
				value = type1_parser_read_fixed(parser) or_return
				for {
					next := type1_parser_next(parser) or_return
					if type1_token_is_raw(next, "]") {
						break
					}
				}
			} else {
				value = decode_fixed(([]u8)(t), 0) or_return
			}
		case i64:
			value = font_types.fixed_from_i32(i32(t))
		case Type1_Token_Lit_String, Type1_Token_Hex_String, Type1_Token_Binary, Type1_Token_Name, Type1_Token_Comment:
			return
		}
		component = round_fixed(value)
	}
	return bbox, true
}

// Returns memory from `allocator`.
@(private)
type1_parser_read_weight_vector :: proc(
	self: ^Type1_Parser,
	allocator := context.allocator,
) -> (
	weights: [dynamic]font_types.Fixed,
	ok: bool,
) {
	type1_parser_accept(self, raw_token("["))
	weights = make([dynamic]Fixed, allocator)
	defer if !ok {
		delete(weights)
		weights = nil
	}
	loop: for token in type1_parser_next(self) {
		switch t in token {
		case Type1_Token_Raw:
			if string(t) == "]" {
				break loop
			}
			weight := decode_fixed(([]u8)(t), 0) or_return
			append(&weights, weight)
		case i64:
			append(&weights, font_types.fixed_from_i32(i32(t)))
		case Type1_Token_Lit_String,
		     Type1_Token_Hex_String,
		     Type1_Token_Proc,
		     Type1_Token_Binary,
		     Type1_Token_Name,
		     Type1_Token_Comment:
			return
		}
	}
	return weights, true
}

// Reads a number as a fixed point value.
@(private)
type1_parser_read_fixed :: proc(self: ^Type1_Parser) -> (value: font_types.Fixed, ok: bool) {
	token := type1_parser_next(self) or_return
	switch t in token {
	case i64:
		return font_types.fixed_from_i32(i32(t)), true
	case Type1_Token_Raw:
		return decode_fixed(([]u8)(t), 0)
	case Type1_Token_Lit_String,
	     Type1_Token_Hex_String,
	     Type1_Token_Proc,
	     Type1_Token_Binary,
	     Type1_Token_Name,
	     Type1_Token_Comment:
		return
	}
	return
}

// Reads the names of the blend axes, as in `[/Weight /Width]`.
//
// Returns memory from `allocator`.
@(private = "file")
type1_parser_read_blend_axis_types :: proc(
	self: ^Type1_Parser,
	allocator: runtime.Allocator,
) -> (
	names: [dynamic]string,
	ok: bool,
) {
	type1_parser_expect(self, raw_token("[")) or_return
	names = make([dynamic]string, allocator)
	defer if !ok {
		delete_names(&names, allocator)
	}
	for {
		token := type1_parser_next(self) or_return
		if type1_token_is_raw(token, "]") {
			return names, true
		}
		name := token.(Type1_Token_Name) or_return
		if len(name) == 0 {
			return
		}
		append(&names, strings.clone(decode_name(([]u8)(name)), allocator))
	}
}

// Reads the position of each master in the blend space, as in
// `[[0 0] [1 0] [0 1] [1 1]]`.
//
// Returns memory from `allocator`.
@(private = "file")
type1_parser_read_blend_design_positions :: proc(
	self: ^Type1_Parser,
	allocator: runtime.Allocator,
) -> (
	positions: [dynamic][dynamic]font_types.Fixed,
	ok: bool,
) {
	type1_parser_expect(self, raw_token("[")) or_return
	positions = make([dynamic][dynamic]Fixed, allocator)
	defer if !ok {
		for &position in positions {
			delete(position)
		}
		delete(positions)
		positions = nil
	}
	for {
		token := type1_parser_next(self) or_return
		if type1_token_is_raw(token, "]") {
			return positions, true
		}
		if !type1_token_is_raw(token, "[") {
			return
		}
		append(&positions, make([dynamic]Fixed, allocator))
		position := &positions[len(positions) - 1]
		for {
			peek := self^
			next := type1_parser_next(&peek) or_return
			if type1_token_is_raw(next, "]") {
				self^ = peek
				break
			}
			append(position, type1_parser_read_fixed(self) or_return)
		}
	}
}

// Reads the map from design coordinates to blend coordinates for each
// axis, as in `[[[50 0] [1450 1]] [[50 0] [1450 1]]]`.
//
// Returns memory from `allocator`.
@(private = "file")
type1_parser_read_blend_design_map :: proc(
	self: ^Type1_Parser,
	allocator: runtime.Allocator,
) -> (
	maps: [dynamic][dynamic]Raw_Blend_Map,
	ok: bool,
) {
	type1_parser_expect(self, raw_token("[")) or_return
	maps = make([dynamic][dynamic]Raw_Blend_Map, allocator)
	defer if !ok {
		delete_maps(&maps)
	}
	for {
		token := type1_parser_next(self) or_return
		if type1_token_is_raw(token, "]") {
			return maps, true
		}
		if !type1_token_is_raw(token, "[") {
			return
		}
		append(&maps, make([dynamic]Raw_Blend_Map, allocator))
		current := &maps[len(maps) - 1]
		for {
			inner := type1_parser_next(self) or_return
			if type1_token_is_raw(inner, "]") {
				break
			}
			if !type1_token_is_raw(inner, "[") {
				return
			}
			// The design point is read as an integer, ignoring any
			// fraction, as FreeType reads it.
			design := type1_parser_read_num_as_int(self) or_return
			blend := type1_parser_read_fixed(self) or_return
			type1_parser_expect(self, raw_token("]")) or_return
			append(current, Raw_Blend_Map{design, blend})
		}
	}
}

// Reads an array and returns the number of elements in it.
@(private = "file")
type1_parser_read_array_len :: proc(self: ^Type1_Parser) -> (len_: int, ok: bool) {
	type1_parser_expect(self, raw_token("[")) or_return
	n := 0
	for {
		token := type1_parser_next(self) or_return
		if type1_token_is_raw(token, "]") {
			return n, true
		}
		n += 1
	}
}

// Captures of `type1_parser_read_encoding`'s callbacks: the map and the
// charstrings.
@(private = "file")
Read_Encoding_Env :: struct {
	map_:        ^[dynamic]font_types.Glyph_Id,
	charstrings: ^Charstrings,
}

@(private = "file")
read_encoding_set :: proc(idx: i64, name: string, e: ^Read_Encoding_Env) {
	if idx < 0 || idx >= i64(len(e.map_)) {
		return
	}
	if gid, ok := charstrings_index_for_name(e.charstrings, name); ok {
		e.map_[idx] = font_types.Glyph_Id(gid)
	}
}

// Parse the encoding.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L1474>
//
// Returns memory from `allocator`; free with `raw_encoding_destroy`.
@(private)
type1_parser_read_encoding :: proc(
	self: ^Type1_Parser,
	charstrings: ^Charstrings,
	allocator := context.allocator,
) -> (
	encoding: Raw_Encoding,
	ok: bool,
) {
	token := type1_parser_next(self) or_return
	switch t in token {
	case Type1_Token_Raw:
		switch string(t) {
		// Array of names where index == character code
		case "[":
			map_ := make([dynamic]font_types.Glyph_Id, allocator)
			// Should always be 256 entries but preset values to notdef
			resize(&map_, 256)
			env := Read_Encoding_Env{&map_, charstrings}
			type1_parser_read_dense_encoding(self, read_encoding_set, &env)
			return map_, true
		case "StandardEncoding":
			return Predefined_Encoding.Standard, true
		case "ExpertEncoding":
			return Predefined_Encoding.Expert, true
		case "ISOLatin1Encoding":
			return Predefined_Encoding.Iso_Latin1, true
		}
		return
	// Map of index to glyph name
	case i64:
		// We're limited to 256 character codes
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L1518>
		count := int(clamp(t, 0, 256))
		map_ := make([dynamic]font_types.Glyph_Id, allocator)
		// Start with all glyphs mapped to notdef
		resize(&map_, count)
		env := Read_Encoding_Env{&map_, charstrings}
		type1_parser_read_sparse_encoding(self, read_encoding_set, &env)
		return map_, true
	case Type1_Token_Lit_String,
	     Type1_Token_Hex_String,
	     Type1_Token_Proc,
	     Type1_Token_Binary,
	     Type1_Token_Name,
	     Type1_Token_Comment:
		return
	}
	return
}

// Returns a custom encoding defined by an array of `/<name>`, where
// the index represents the character code, and invokes the given
// callback for each. The name lives until it returns.
@(private)
type1_parser_read_dense_encoding :: proc(
	self: ^Type1_Parser,
	f: proc(code: i64, name: string, data: $D),
	data: D,
) -> bool {
	// Eat the opening brace if present
	type1_parser_accept(self, raw_token("["))
	// Always expect 256 entries
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/type1/t1load.c#L1510>
	idx := i64(0)
	loop: for token in type1_parser_next(self) {
		switch t in token {
		case Type1_Token_Raw:
			if string(t) == "]" {
				break loop
			}
			// FreeType fails if missing a literal name here
			return false
		case Type1_Token_Name:
			code := idx
			idx += 1
			f(code, decode_name(([]u8)(t)), data)
		case i64,
		     Type1_Token_Lit_String,
		     Type1_Token_Hex_String,
		     Type1_Token_Proc,
		     Type1_Token_Binary,
		     Type1_Token_Comment:
			// FreeType fails if missing a literal name here
			return false
		}
	}
	return true
}

// Reads a custom encoding defined by a map of `<charcode> /<name>`
// and invokes the given callback for each. The name lives until it returns.
@(private)
type1_parser_read_sparse_encoding :: proc(
	self: ^Type1_Parser,
	f: proc(code: i64, name: string, data: $D),
	data: D,
) -> bool {
	loop: for token in type1_parser_next(self) {
		switch t in token {
		// The 'def' keyword ends the mapping
		case Type1_Token_Raw:
			if string(t) == "def" {
				break loop
			}
		case i64:
			// read the name
			next := type1_parser_next(self) or_continue
			name := next.(Type1_Token_Name) or_continue
			f(t, decode_name(([]u8)(name)), data)
		case Type1_Token_Lit_String,
		     Type1_Token_Hex_String,
		     Type1_Token_Proc,
		     Type1_Token_Binary,
		     Type1_Token_Name,
		     Type1_Token_Comment:
		}
	}
	return true
}

// Reads all of `s` as a number of at most `max_value`. A `+` may lead it, and a
// `-` where `signed`. `ok` is false for an empty string, a lone sign, a digit
// outside `radix` and an overflow.
@(private = "file")
parse_int_radix :: proc "contextless" (s: string, radix: u32, signed: bool, max_value: i64) -> (value: i64, ok: bool) {
	if len(s) == 0 {
		return
	}
	digits := s
	is_positive := true
	switch s[0] {
	case '+', '-':
		if len(s) == 1 {
			return
		}
		if s[0] == '+' {
			digits = s[1:]
		} else if signed {
			is_positive = false
			digits = s[1:]
		}
	}
	result := i64(0)
	for c in transmute([]u8)digits {
		d: u32
		switch c {
		case '0' ..= '9':
			d = u32(c - '0')
		case 'a' ..= 'z':
			d = u32(c - 'a') + 10
		case 'A' ..= 'Z':
			d = u32(c - 'A') + 10
		case:
			return
		}
		if d >= radix {
			return
		}
		overflow: bool
		result, overflow = intrinsics.overflow_mul(result, i64(radix))
		if overflow {
			return
		}
		if is_positive {
			result, overflow = intrinsics.overflow_add(result, i64(d))
		} else {
			result, overflow = intrinsics.overflow_sub(result, i64(d))
		}
		if overflow || result > max_value {
			return
		}
	}
	return result, true
}

// Decode an integer, optionally with a base.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psconv.c#L161>
@(private)
decode_int :: proc(bytes_: []u8) -> (value: i64, ok: bool) {
	s := string(bytes_)
	if !utf8.valid_string(s) {
		return
	}
	hash_idx := strings.index_byte(s, '#')
	if hash_idx != 1 && hash_idx != 2 {
		return parse_int_radix(s, 10, true, max(i64))
	}
	// It's a radix number, like 8#40.
	radix := parse_int_radix(s[:hash_idx], 10, false, i64(max(u32))) or_return
	if radix < 2 || radix > 36 {
		return
	}
	return parse_int_radix(s[hash_idx + 1:], u32(radix), true, max(i64))
}

// Decode an integer at the given position, returning the value and the
// index of the position following the decoded integer.
@(private)
decode_int_prefix :: proc(bytes_: []u8, start: int) -> (value: i64, end: int, ok: bool) {
	tail := get_range(bytes_, start, len(bytes_)) or_return
	n := len(tail)
	for c, i in tail {
		if c != '-' && !is_ascii_digit(c) {
			n = i
			break
		}
	}
	int_ := decode_int(tail[:n]) or_return
	return int_, start + n, true
}

// Rounds to a whole unit, halves away from zero, as FreeType's
// `FT_RoundFix` does.
//
// A value from 32767.5 up rounds to 32768, which `Fixed` can't hold, so
// it saturates to `FIXED_MAX`. FreeType keeps 32768 in a 64-bit value;
// both give 32768 once rounded up to whole units.
@(private)
round_fixed :: proc(value: font_types.Fixed) -> font_types.Fixed {
	bits := i64(i32(value))
	rounded := (bits + 0x8000 - (1 if bits < 0 else 0)) & ~i64(0xFFFF)
	return font_types.Fixed(i32(min(rounded, i64(max(i32)))))
}

// Decode a fixed point value, scaling to a specific power of
// ten.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psconv.c#L195>
@(private)
decode_fixed :: proc(bytes_: []u8, power_ten: i32) -> (value: font_types.Fixed, ok: bool) {
	LIMIT :: i32(0xCCCCCCC)
	power_ten := power_ten
	idx := 0
	if len(bytes_) == 0 {
		return
	}
	sign := i32(1)
	switch bytes_[0] {
	case '-':
		sign = -1
		idx += 1
	case '+':
		idx += 1
	}
	// Only a single sign is allowed. FreeType returns zero here.
	if idx == 1 && len(bytes_) > 1 && (bytes_[1] == '-' || bytes_[1] == '+') {
		return font_types.FIXED_ZERO, true
	}
	overflow := font_types.Fixed(0x7FFFFFFF * sign)
	integral := i32(0)
	if idx >= len(bytes_) {
		return
	}
	if bytes_[idx] != '.' {
		int_, end_idx := decode_int_prefix(bytes_, idx) or_return
		if int_ > 0x7FFF {
			return overflow, true
		}
		integral = i32(int_ << 16)
		idx = end_idx
	}
	decimal := i32(0)
	divider := i32(1)
	if idx < len(bytes_) && bytes_[idx] == '.' {
		for idx += 1; idx < len(bytes_); idx += 1 {
			byte := bytes_[idx]
			if !is_ascii_digit(byte) {
				break
			}
			digit := i32(byte - '0')
			if divider < LIMIT && decimal < LIMIT {
				decimal = decimal * 10 + digit
				if integral == 0 && power_ten > 0 {
					power_ten -= 1
				} else {
					divider *= 10
				}
			}
		}
	}
	if idx < len(bytes_) && (bytes_[idx] == 'e' || bytes_[idx] == 'E') {
		idx += 1
		exponent, _ := decode_int_prefix(bytes_, idx) or_return
		if exponent > 1000 {
			return overflow, true
		}
		if exponent < -1000 {
			// underflow
			return font_types.FIXED_ZERO, true
		}
		power_ten += i32(exponent)
	}
	if integral == 0 && decimal == 0 {
		return font_types.FIXED_ZERO, true
	}
	for power_ten > 0 {
		if integral >= LIMIT {
			return overflow, true
		}
		integral *= 10
		if decimal >= LIMIT {
			if divider == 1 {
				return overflow, true
			}
			divider /= 10
		} else {
			decimal *= 10
		}
		power_ten -= 1
	}
	for power_ten < 0 {
		integral /= 10
		if divider < LIMIT {
			divider *= 10
		} else {
			decimal /= 10
		}
		if integral == 0 && decimal == 0 {
			return font_types.FIXED_ZERO, true
		}
		power_ten += 1
	}
	if decimal != 0 {
		decimal = i32(font_types.fixed_div(font_types.Fixed(decimal), font_types.Fixed(divider)))
		integral += decimal
	}
	return font_types.Fixed(integral * sign), true
}
