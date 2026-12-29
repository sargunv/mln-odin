#+test
#+private file
package mln_third_party_read_fonts

// The fonts are under testdata/ (testdata/model-font-02/README.md says where
// each comes from).

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

TINOS_SUBSET :: "model-font-01/fonts/tinos_subset.ttf"
TTC :: "model-font-01/fonts/TTC.ttc"
VAZIRMATN_VAR :: "model-font-01/fonts/vazirmatn_var_trimmed.ttf"
CMAP12_FONT1 :: "model-charmap-01/fonts/cmap12_font1.ttf"
CMAP14_FONT1 :: "model-charmap-01/fonts/cmap14_font1.ttf"
MATERIAL_SYMBOLS_SUBSET :: "model-varc-01/fonts/material_symbols_subset.ttf"
MPLUS1CODE_VERTICAL_SUBSET :: "model-font-02/fonts/mplus1code_vertical_subset.ttf"
CANTARELL_VF_TRIMMED :: "cff-02/cantarell_vf_trimmed.ttf"
NOTO_SANS_JP_CFF :: "cff-02/NotoSansJP-Regular.subset.otf"
NOTO_SERIF_DISPLAY_TRIMMED :: "cff-01/noto-serif-display-trimmed.ttf"
NOTO_SERIF_REGULAR_SUBSET_PFA :: "type1-01/notoserif-regular.subset.pfa"

// Twelve axes, and an `MVAR` that varies its heights.
MVAR_FONT :: "model-font-02/fonts/Amstelvar-avar2.A.ttf"

WGHT_TAG :: font_types.Tag{'w', 'g', 'h', 't'}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

// The bytes of `testdata/<rel>`; free them with `delete`.
read_testdata :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", rel}, context.temp_allocator))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// A font over a copy of `data`.
font_over :: proc(data: []u8, index: u32) -> (font: Font, ok: bool) {
	return font_make(source_from_blob(blob_from_dynamic(slice.clone_to_dynamic(data))), index)
}

// Destroy the font with `font_destroy`.
open_font :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (font: Font, ok: bool) {
	data := read_testdata(t, rel, loc) or_return
	defer delete(data)
	font, ok = font_over(data, 0)
	testing.expectf(t, ok, "%s: no font", rel, loc = loc)
	return
}

open_blend :: proc(t: ^testing.T, blend: string, loc := #caller_location) -> (font: Font, ok: bool) {
	font, ok = font_make(source_from_blob(blob_from_dynamic(pfa_with_blend(blend))), 0)
	testing.expect(t, ok, "no font", loc = loc)
	return
}

// The bytes of the `CFF ` table of the font `rel`; free them with `delete`.
cff_table :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (table: []u8, ok: bool) {
	data := read_testdata(t, rel, loc) or_return
	defer delete(data)
	sfnt, sfnt_err := font_ref_make(data)
	testing.expect_value(t, sfnt_err, nil, loc = loc)
	cff, cff_err := table_provider_cff(&sfnt)
	if !testing.expect_value(t, cff_err, nil, loc = loc) {
		return nil, false
	}
	return slice.clone(cff_offset_data(&cff).bytes), true
}

at_variations :: proc(font: ^Font, variations: []Variation) -> Font {
	return instance_builder_build(instance_builder_variations(font_instance_builder(font), variations))
}

at_coords :: proc(font: ^Font, coords: []Normalized_Coord) -> Font {
	return instance_builder_build(instance_builder_normalized_coords(font_instance_builder(font), coords))
}

at_twelve :: proc(font: ^Font, coord: f32) -> Font {
	coords: [12]Normalized_Coord
	slice.fill(coords[:], font_types.f2_dot14_from_f32(coord))
	return at_coords(font, coords[:])
}

same_coords :: proc(a, b: ^Font) -> bool {
	return slice.equal(font_normalized_coords(a), font_normalized_coords(b))
}

// The varied state of an instance, or nil after failing the test.
varied_of :: proc(t: ^testing.T, instance: ^Font, loc := #caller_location) -> ^Varied_Instance {
	varied, ok := instance.(^Varied_Instance)
	testing.expect(t, ok, "expected a varied instance", loc = loc)
	return varied
}

// The SFNT caches of the instance; nil after failing the test.
varied_instance_sfnt :: proc(t: ^testing.T, self: ^Varied_Instance, loc := #caller_location) -> ^Varied_Sfnt {
	if self == nil {
		return nil
	}
	sfnt, ok := &self.kind.(Varied_Sfnt)
	testing.expect(t, ok, "not an SFNT instance", loc = loc)
	return sfnt
}

// The feature variations' storage of a varied instance; nil after failing the
// test.
font_feature_vars :: proc(t: ^testing.T, self: ^Font, loc := #caller_location) -> ^Feature_Vars_Storage {
	sfnt := varied_instance_sfnt(t, varied_of(t, self, loc), loc)
	return &sfnt.location.feature_vars if sfnt != nil else nil
}

once_is_empty :: proc(o: ^Once($T)) -> bool {
	return !sync.atomic_load_explicit(&o.once.done, .Acquire)
}

load :: proc(word: ^u32) -> u32 {
	return sync.atomic_load_explicit(word, .Acquire)
}

is_default :: proc(font: ^Font) -> bool {
	_, ok := font.(^Shared_Font)
	return ok
}

// ---------------------------------------------------------------------------
// font.rs
// ---------------------------------------------------------------------------

// Returns where glyph 1 of the synthetic multiple master font starts
// drawing, which moves with the weight of its second master.
type1_mm_start :: proc(t: ^testing.T, font: ^Font, loc := #caller_location) -> f32 {
	path := make([dynamic]Path_Element)
	defer delete(path)
	sink := dynamic_path_sink_make(&path)
	outlines := font_outline_glyphs(font)
	glyph, ok := outline_glyphs_get(&outlines, 1)
	testing.expect(t, ok, loc = loc)
	options: Draw_Options
	_, err := outline_glyph_draw(&glyph, &options, Draw_Memory_Scratch{}, &sink.path_sink)
	testing.expect_value(t, err, Error.None, loc = loc)
	if len(path) > 0 {
		if move_to, is_move := path[0].(Path_Element_Move_To); is_move {
			return move_to.x
		}
	}
	testing.expect(t, false, "expected a move", loc = loc)
	return min(f32)
}

// A Type 1 multiple master font has an axis per blend axis, and draws
// and measures at the location an instance is built for.
@(test)
port__model__font__tests__type1_multiple_master_instances :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_blend(t, ONE_AXIS)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	axes := font_axes(&font)
	testing.expect_value(t, axes_len(axes), 1)
	axis, axis_ok := axes_get(axes, 0)
	testing.expect(t, axis_ok)
	testing.expect_value(t, axis_tag(&axis), WGHT_TAG)
	// The default is the font's own blend: a weight of 0.25 on the
	// second master, at design 300.
	testing.expect_value(
		t,
		[3]f32{axis_min_value(&axis), axis_default_value(&axis), axis_max_value(&axis)},
		[3]f32{100, 300, 900},
	)
	testing.expect_value(t, axis_name(&axis), font_types.Name_Id(TYPE1_AXIS_NAMES))
	instances := font_named_instances(&font)
	testing.expect(t, named_instances_is_empty(&instances))
	testing.expect_value(t, len(font_normalized_coords(&font)), 0)
	testing.expect_value(t, type1_mm_start(t, &font), 150)
	// The normalized coordinates are the blend, from 0 to 1. The first
	// master is all zeros, and stays a location of its own.
	for c in ([3][3]f32{{900, 1, 300}, {500, 0.5, 200}, {100, 0, 100}}) {
		design, blend, start := c[0], c[1], c[2]
		instance := at_variations(&font, {variation_from_string("wght", design)})
		defer font_destroy(&instance)
		testing.expectf(
			t,
			slice.equal(font_normalized_coords(&instance), []Normalized_Coord{font_types.f2_dot14_from_f32(blend)}),
			"%v",
			design,
		)
		testing.expectf(t, type1_mm_start(t, &instance) == start, "%v", design)
		metrics := font_glyph_metrics(&instance)
		extents, has_extents := glyph_metrics_extents(&metrics, 1).?
		testing.expect(t, has_extents)
		testing.expectf(t, extents.x_bearing == start, "%v", design)
		by_blend := at_coords(&font, {font_types.f2_dot14_from_f32(blend)})
		defer font_destroy(&by_blend)
		testing.expectf(t, type1_mm_start(t, &by_blend) == start, "%v", design)
	}
}

// A variation naming no axis leaves the default instance alone, even
// where the default design coordinate doesn't map back to the default
// blend.
@(test)
port__model__font__tests__type1_multiple_master_ignores_unknown_axes :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_blend(
		t,
		"/BlendAxisTypes [/Weight] def /BlendDesignPositions [[0] [1]] def                  /BlendDesignMap [[[0 0] [500 0.5] [1000 1]]] def                  /WeightVector [0.25 0.75] def",
	)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	testing.expect_value(t, type1_mm_start(t, &font), 250)
	instance := at_variations(&font, {variation_from_string("XXXX", 42)})
	defer font_destroy(&instance)
	testing.expect_value(t, type1_mm_start(t, &instance), 250)
}

// Design maps spanning every design coordinate give axes whose values
// saturate.
@(test)
port__model__font__tests__type1_multiple_master_widest_axes :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_blend(
		t,
		"/BlendAxisTypes [/Weight] def /BlendDesignPositions [[0] [1]] def                  /BlendDesignMap [[[-2147483648 0] [2147483647 1]]] def                  /WeightVector [0.5 0.5] def",
	)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	axis, axis_ok := axes_get(font_axes(&font), 0)
	testing.expect(t, axis_ok)
	testing.expect_value(
		t,
		[3]f32{axis_min_value(&axis), axis_default_value(&axis), axis_max_value(&axis)},
		[3]f32{-32768, 0, 32767},
	)
}

// A Type 1 font's metrics don't vary, so an instance reports the
// font's own.
@(test)
port__model__font__tests__type1_multiple_master_instances_keep_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_blend(
		t,
		ONE_AXIS +
		" /FontBBox [-10 -200 600 800] def /ItalicAngle -12 def /UnderlinePosition -100 def /UnderlineThickness 50 def",
	)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	instance := at_variations(&font, {variation_from_string("wght", 900)})
	defer font_destroy(&instance)
	testing.expect(t, len(font_normalized_coords(&instance)) != 0)
	testing.expect_value(t, font_metrics(&instance).num_glyphs, 2)
	testing.expect_value(t, font_metrics(&instance)^, font_metrics(&font)^)
	testing.expect(t, font_style_metrics(&instance).underline != nil)
	testing.expect_value(t, font_style_metrics(&instance)^, font_style_metrics(&font)^)
}

// Type 1 has no named instances, but the overrides still apply.
@(test)
port__model__font__tests__type1_multiple_master_named_instance_overrides :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_blend(t, ONE_AXIS)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	instance := instance_builder_build(
		instance_builder_named_instance_with_overrides(
			font_instance_builder(&font),
			0,
			{variation_from_string("wght", 900)},
		),
	)
	defer font_destroy(&instance)
	testing.expect_value(t, type1_mm_start(t, &instance), 300)
}

// The index selects a font where the data can hold several, and is
// ignored where it cannot.
@(test)
port__model__font__tests__new_uses_the_index_as_documented :: proc(t: ^testing.T) {
	testkit.begin(t)
	opens :: proc(data: []u8, index: u32) -> bool {
		font, ok := font_over(data, index)
		if ok {
			font_destroy(&font)
		}
		return ok
	}
	tinos, tinos_ok := read_testdata(t, TINOS_SUBSET)
	defer delete(tinos)
	ttc, ttc_ok := read_testdata(t, TTC)
	defer delete(ttc)
	type1, type1_ok := read_testdata(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	defer delete(type1)
	cff, cff_ok := cff_table(t, NOTO_SANS_JP_CFF)
	defer delete(cff)
	if !tinos_ok || !ttc_ok || !type1_ok || !cff_ok {
		return
	}
	testing.expect(t, opens(tinos, 0))
	testing.expect(t, !opens(tinos, 1))
	file, file_err := file_make(ttc)
	testing.expect_value(t, file_err, nil)
	collection, is_collection := file.(Collection)
	testing.expect(t, is_collection)
	count := collection_len(&collection)
	testing.expect(t, count > 1)
	testing.expect(t, opens(ttc, count - 1))
	testing.expect(t, !opens(ttc, count))
	testing.expect(t, opens(type1, 7))
	testing.expect(t, opens(cff, 0))
	testing.expect(t, !opens(cff, 1))
}

@(test)
port__model__font__tests__type1_loading_requires_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	for rel in ([?]string{NOTO_SERIF_REGULAR_SUBSET_PFA, "type1-01/notoserif-regular.subset.pfb", "type1-01/cid-font-binary.cid"}) {
		data := read_testdata(t, rel) or_continue
		defer delete(data)
		font, font_ok := font_make(source_from_blob(Blob(data)), 0)
		testing.expectf(t, font_ok == FEATURE_TYPE1, "%s: %v", rel, font_ok)
		if font_ok {
			font_destroy(&font)
		}
		type1, type1_err := type1_font_make(data)
		testing.expectf(t, (type1_err == .None) == FEATURE_TYPE1, "%s: %v", rel, type1_err)
		if type1_err == .None {
			type1_font_destroy(&type1)
		}
	}
}

// A standalone CID-keyed font finds each glyph by the CID its charset
// gives it.
@(test)
port__model__font__tests__cid_keyed_fonts_map_cids_to_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	cff, cff_ok := cff_table(t, NOTO_SANS_JP_CFF)
	if !cff_ok {
		return
	}
	defer delete(cff)
	font, font_ok := font_make(source_from_blob(Blob(cff)), 0)
	testing.expect(t, font_ok)
	defer font_destroy(&font)
	testing.expect(t, font_is_cid_keyed(&font))
	charset, charset_ok := cff_font_charset(shared_font_standalone_cff(font_shared(&font)))
	testing.expect(t, charset_ok)
	max_: u32
	it := charset_iter(&charset)
	for _, cid in charset_iter_next(&it) {
		max_ = max(max_, u32(u16(cid)))
	}
	testing.expect_value(t, testkit.maybe(font_max_cid(&font)), Maybe(u32)(max_))
	for cid in 0 ..= max_ + 1 {
		expected, has_expected := charset_glyph_id(&charset, Sid(u16(cid)))
		has_expected &&= u32(expected) < font_num_glyphs(&font)
		glyph, has_glyph := font_glyph_by_cid(&font, cid)
		testing.expectf(t, has_glyph == has_expected && (!has_glyph || glyph == expected), "cid %d", cid)
	}
	_, beyond := font_glyph_by_cid(&font, 0x10000)
	testing.expect(t, !beyond)
}

// A later glyph that claims a CID already taken, CID zero included,
// leaves the first glyph in place.
@(test)
port__model__font__tests__the_first_glyph_keeps_its_cid :: proc(t: ^testing.T) {
	testkit.begin(t)
	cids := [5]Cid_Table_Cid{{0, 0}, {1, 2}, {2, 0}, {3, 2}, {4, 1}}
	table := cid_table(cids[:], context.allocator)
	defer delete(table)
	testing.expect(t, slice.equal(table, []u16{0, 4, 1}))
}

@(test)
port__model__font__tests__other_fonts_have_no_cids :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The first is a CID-keyed `CFF` table in an SFNT font.
	fonts := [4]string{NOTO_SANS_JP_CFF, NOTO_SERIF_DISPLAY_TRIMMED, VAZIRMATN_VAR, NOTO_SERIF_REGULAR_SUBSET_PFA}
	for rel in fonts {
		font := open_font(t, rel) or_continue
		defer font_destroy(&font)
		testing.expect(t, !font_is_cid_keyed(&font))
		_, has_glyph := font_glyph_by_cid(&font, 1)
		testing.expect(t, !has_glyph)
		testing.expect_value(t, testkit.maybe(font_max_cid(&font)), nil)
	}
}

@(test)
port__model__font__tests__standalone_cff_with_a_bad_private_dict_still_opens :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw, raw_ok := cff_table(t, NOTO_SERIF_DISPLAY_TRIMMED)
	if !raw_ok {
		return
	}
	defer delete(raw)
	direct, direct_err := cff_font_make_cff(raw, 0, nil)
	testing.expect_value(t, direct_err, Error.None)
	sid, is_sid := direct.top_dict.kind.(Cff_Font_Kind_Sid)
	testing.expect(t, is_sid)
	private := sid.private_dict
	// A Subrs offset of -1, which no private dict can resolve.
	damage := [6]u8{29, 0xff, 0xff, 0xff, 0xff, 19}
	testing.expect(t, range_len(private) >= len(damage))
	copy(raw[private.start:][:len(damage)], damage[:])
	font, font_ok := font_over(raw, 0)
	testing.expect(t, font_ok)
	defer font_destroy(&font)
	subfonts, subfonts_ok := shared_font_standalone_cff_subfonts(font_shared(&font))
	testing.expect(t, subfonts_ok)
	testing.expect(t, len(subfonts) == 1 && subfonts[0] == nil)
	testing.expect(t, font_num_glyphs(&font) > 1)
	// Every glyph of the font is in that one subfont, so none draws or
	// measures.
	outlines := font_outline_glyphs(&font)
	testing.expect_value(t, outline_glyphs_source(&outlines), Maybe(Outline_Source)(.Cff))
	metrics := font_glyph_metrics(&font)
	for gid in 0 ..< font_num_glyphs(&font) {
		glyph := font_types.Glyph_Id(gid)
		_, has_outline := outline_glyphs_get(&outlines, glyph)
		testing.expect(t, !has_outline)
		testing.expect_value(t, glyph_metrics_h_advance(&metrics, glyph), 0)
		testing.expect(t, glyph_metrics_extents(&metrics, glyph) == nil)
	}
}

@(test)
port__model__font__tests__standalone_cff_uses_selected_font_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw, raw_ok := cff_table(t, NOTO_SERIF_DISPLAY_TRIMMED)
	if !raw_ok {
		return
	}
	defer delete(raw)
	direct, direct_err := cff_font_make_cff(raw, 0, nil)
	testing.expect_value(t, direct_err, Error.None)
	font, font_ok := font_over(raw, 0)
	testing.expect(t, font_ok)
	defer font_destroy(&font)
	kind, is_cff := font_kind(&font).(Kind_Cff)
	testing.expect(t, is_cff && kind.index == 0)
	{
		second, second_ok := font_over(raw, 1)
		testing.expect(t, !second_ok)
		font_destroy(&second)
	}
	testing.expect_value(t, font_num_glyphs(&font), cff_font_num_glyphs(&direct))
	testing.expect_value(t, font_units_per_em(&font), u16(direct.upem))
	metadata, has_metadata := cff_font_metadata(&direct)
	testing.expect(t, has_metadata)
	bbox := metadata.bbox
	testing.expect_value(t, font_metrics(&font).bounds.x_min, font_types.fixed_to_f48dot16(bbox.x_min))
	testing.expect_value(t, font_metrics(&font).bounds.y_max, font_types.fixed_to_f48dot16(bbox.y_max))
	testing.expect_value(t, font_style_metrics(&font).italic_angle, Maybe(font_types.Fixed)(metadata.italic_angle))
	subfonts, subfonts_ok := shared_font_standalone_cff_subfonts(font_shared(&font))
	testing.expect(t, subfonts_ok)
	testing.expect_value(t, len(subfonts), int(cff_font_num_subfonts(&direct)))
	_, cff_err := table_provider_cff(font_tables(&font))
	testing.expect(t, cff_err != nil)
	testing.expect(t, font_cff(&font) == nil)
	testing.expect_value(t, metadata.version.? or_else "", "2.9")
	testing.expect_value(t, metadata.notice.? or_else "", "Noto is a trademark of Google LLC.")
	testing.expect(t, strings.has_prefix(metadata.copyright.? or_else "", "Copyright 2022"))
	metrics := font_glyph_metrics(&font)
	testing.expect(t, glyph_metrics_extents_exact(&metrics, 1) != nil)
	// A standalone CFF encoding names no record in either mapping table.
	encodings := charmap_encodings(font_charmap(&font))
	for encoding in charmap_encodings_next(&encodings) {
		_, _, has_index := charmap_encoding_sfnt_index(encoding)
		testing.expect(t, !has_index)
		_, _, has_ids := charmap_encoding_sfnt_ids(encoding)
		testing.expect(t, !has_ids)
	}

	for gid in 0 ..< min(font_num_glyphs(&font), 8) {
		glyph := font_types.Glyph_Id(gid)
		subfont_index, has_index := cff_font_subfont_index(&direct, glyph)
		testing.expect(t, has_index)
		subfont, subfont_err := cff_font_subfont(&direct, subfont_index, {})
		testing.expect_value(t, subfont_err, Error.None)
		width, width_err := cff_font_evaluate_width(&direct, &subfont, glyph, {})
		testing.expect_value(t, width_err, Error.None)
		testing.expect_value(
			t,
			glyph_metrics_h_advance_exact(&metrics, glyph),
			font_types.fixed_to_f48dot16(width.? or_else font_types.FIXED_ZERO),
		)
	}
	testing.expect_value(
		t,
		glyph_metrics_h_advance_exact(&metrics, font_types.Glyph_Id(font_num_glyphs(&font))),
		font_types.F48_DOT16_ZERO,
	)
}

@(test)
port__model__font__tests__variation_scalars_are_lazy_bounded_and_shared :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, VAZIRMATN_VAR)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	instance := at_coords(&font, {font_types.f2_dot14_from_f32(-0.75)})
	defer font_destroy(&instance)
	sfnt := varied_instance_sfnt(t, varied_of(t, &instance))
	if sfnt == nil {
		return
	}
	testing.expect(t, once_is_empty(&sfnt.gvar_scalars))
	testing.expect(t, once_is_empty(&sfnt.hvar_scalars))

	gvar_scalars := font_gvar_scalars(&instance)
	testing.expect(t, len(gvar_scalars) != 0)
	gvar := font_selected_gvar(&instance)
	testing.expect_value(
		t,
		len(gvar_scalars),
		min(int(selected_gvar_shared_tuple_count(gvar)), MAX_PRECOMPUTED_SCALARS),
	)
	testing.expect(t, once_is_empty(&sfnt.hvar_scalars))
	expected := make([dynamic]font_types.Fixed, len(gvar_scalars))
	defer delete(expected)
	count := selected_gvar_compute_scalars(gvar, font_normalized_coords(&instance), expected[:])
	testing.expect(t, slice.equal(gvar_scalars, expected[:count]))

	hvar_scalars := font_hvar_scalars(&instance)
	testing.expect(t, len(hvar_scalars) != 0)
	hvar := font_hvar(&instance)
	store, store_err := hvar_item_variation_store(hvar)
	testing.expect_value(t, store_err, nil)
	regions, regions_err := item_variation_store_variation_region_list(&store)
	testing.expect_value(t, regions_err, nil)
	variation_regions := variation_region_list_variation_regions(&regions)
	testing.expect_value(t, len(hvar_scalars), min(variation_regions.len, MAX_PRECOMPUTED_SCALARS))
	resize(&expected, len(hvar_scalars))
	count = hvar_compute_scalars(hvar, font_normalized_coords(&instance), expected[:])
	testing.expect(t, slice.equal(hvar_scalars, expected[:count]))
	clone := font_clone(&instance)
	defer font_destroy(&clone)
	testing.expect(t, raw_data(gvar_scalars) == raw_data(font_gvar_scalars(&clone)))
	testing.expect(t, raw_data(hvar_scalars) == raw_data(font_hvar_scalars(&clone)))
	testing.expect_value(t, len(font_gvar_scalars(&font)), 0)
	testing.expect_value(t, len(font_hvar_scalars(&font)), 0)
}

@(test)
port__model__font__tests__vvar_scalars_are_lazy_bounded_and_shared :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MPLUS1CODE_VERTICAL_SUBSET)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	instance := at_coords(&font, {font_types.f2_dot14_from_f32(-0.75)})
	defer font_destroy(&instance)
	sfnt := varied_instance_sfnt(t, varied_of(t, &instance))
	if sfnt == nil {
		return
	}
	testing.expect(t, once_is_empty(&sfnt.vvar_scalars))

	scalars := font_vvar_scalars(&instance)
	testing.expect(t, len(scalars) != 0)
	vvar := font_vvar(&instance)
	store, store_err := vvar_item_variation_store(vvar)
	testing.expect_value(t, store_err, nil)
	regions, regions_err := item_variation_store_variation_region_list(&store)
	testing.expect_value(t, regions_err, nil)
	variation_regions := variation_region_list_variation_regions(&regions)
	testing.expect_value(t, len(scalars), min(variation_regions.len, MAX_PRECOMPUTED_SCALARS))
	expected := make([]font_types.Fixed, len(scalars))
	defer delete(expected)
	count := vvar_compute_scalars(vvar, font_normalized_coords(&instance), expected)
	testing.expect(t, slice.equal(scalars, expected[:count]))
	clone := font_clone(&instance)
	defer font_destroy(&clone)
	testing.expect(t, raw_data(scalars) == raw_data(font_vvar_scalars(&clone)))
	testing.expect_value(t, len(font_vvar_scalars(&font)), 0)
}

@(test)
port__model__font__tests__font_outline_context_uses_stated_vertical_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, MPLUS1CODE_VERTICAL_SUBSET)
	if !data_ok {
		return
	}
	defer delete(data)
	font, font_ok := font_make(source_from_blob(Blob(data)), 0)
	testing.expect(t, font_ok)
	defer font_destroy(&font)
	direct, direct_err := font_ref_make(data)
	testing.expect_value(t, direct_err, nil)
	gid := font_types.Glyph_Id(1)
	loca, loca_err := table_provider_loca(&direct, nil)
	testing.expect_value(t, loca_err, nil)
	glyf, glyf_err := table_provider_glyf(&direct)
	testing.expect_value(t, glyf_err, nil)
	maybe_glyph, glyph_err := loca_get_glyf(&loca, gid, &glyf)
	testing.expect_value(t, glyph_err, nil)
	glyph, has_glyph := maybe_glyph.?
	testing.expect(t, has_glyph)
	vmtx, vmtx_err := table_provider_vmtx(&direct)
	testing.expect_value(t, vmtx_err, nil)
	tsb, has_tsb := vmtx_side_bearing(&vmtx, gid)
	testing.expect(t, has_tsb)
	ctx := font_outline_context(&font)
	plan, plan_err := outline_plan_make(&ctx.outline_context, gid)
	testing.expect_value(t, plan_err, Error.None)
	lengths := outline_plan_buffer_lengths(&plan, Unscaled)
	block := make([]u8, buffer_lengths_packed_len(&lengths, Unscaled))
	defer delete(block)
	buffers, buffers_err := buffers_from_bytes(i32, font_types.Fixed, block, &lengths)
	testing.expect_value(t, buffers_err, Error.None)
	scale := Unscaled{}
	loaded, load_err := outline_plan_load(&plan, &ctx.outline_context, &scale, buffers, nil)
	testing.expect_value(t, load_err, Error.None)
	testing.expect_value(t, loaded.phantom[2].y, i32(glyph_y_max(&glyph)) + i32(tsb))
}

@(test)
port__model__font__tests__outline_context_uses_unvaried_h_line_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MVAR_FONT)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	far := at_twelve(&font, 1)
	defer font_destroy(&far)
	line, has_line := metrics_h_line(shared_font_metrics(font_shared(&font)))
	testing.expect(t, has_line)
	testing.expect(t, font_metrics(&font).typo_line != line)
	ascender, descender := font_types.f48_dot16_to_i32(line.ascender), font_types.f48_dot16_to_i32(line.descender)
	testing.expect(
		t,
		testkit.maybe(metrics_h_line(font_metrics(&far))) != testkit.maybe(metrics_h_line(font_metrics(&font))),
	)
	for instance in ([2]^Font{&font, &far}) {
		ctx := font_outline_context(instance)
		actual_ascender, actual_descender := outline_context_h_line_metrics(&ctx.outline_context)
		testing.expect_value(t, actual_ascender, ascender)
		testing.expect_value(t, actual_descender, descender)
	}
}

@(test)
port__model__font__tests__named_instances :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, CANTARELL_VF_TRIMMED)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	// The expected weight value of each named instance index.
	for weight, index in ([5]f32{100, 300, 400, 700, 800}) {
		named_instance := instance_builder_build(
			instance_builder_named_instance(font_instance_builder(&font), u32(index)),
		)
		defer font_destroy(&named_instance)
		var_instance := at_variations(&font, {variation_from_string("wght", weight)})
		defer font_destroy(&var_instance)
		testing.expectf(t, same_coords(&named_instance, &var_instance), "index=%d", index)
	}
	// Out of bounds index should give us the default instance.
	invalid_instance := instance_builder_build(instance_builder_named_instance(font_instance_builder(&font), 5))
	defer font_destroy(&invalid_instance)
	testing.expect(
		t,
		len(font_normalized_coords(&invalid_instance)) == 0,
		"out of bounds index should give default instance",
	)
}

@(test)
port__model__font__tests__named_instance_with_overrides_override_named_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MATERIAL_SYMBOLS_SUBSET)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	actual := instance_builder_build(
		instance_builder_named_instance_with_overrides(
			font_instance_builder(&font),
			3,
			{variation_from_string("FILL", 1)},
		),
	)
	defer font_destroy(&actual)
	expected := at_variations(
		&font,
		{
			variation_from_string("FILL", 1),
			variation_from_string("GRAD", 0),
			variation_from_string("opsz", 24),
			variation_from_string("wght", 400),
		},
	)
	defer font_destroy(&expected)
	testing.expect(t, same_coords(&actual, &expected))
}

@(test)
port__model__font__tests__named_instance_with_overrides_invalid_index_uses_overrides_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MATERIAL_SYMBOLS_SUBSET)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	overrides := [2]Variation{variation_from_string("FILL", 1), variation_from_string("ZZZZ", 123)}
	actual := instance_builder_build(
		instance_builder_named_instance_with_overrides(font_instance_builder(&font), 999, overrides[:]),
	)
	defer font_destroy(&actual)
	expected := at_variations(&font, overrides[:])
	defer font_destroy(&expected)
	testing.expect(t, same_coords(&actual, &expected))
	testing.expect_value(t, len(font_normalized_coords(&actual)), 4)
}

@(test)
port__model__font__tests__named_instance_with_overrides_overwrites_previous_settings :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MATERIAL_SYMBOLS_SUBSET)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	builder := instance_builder_variations(
		font_instance_builder(&font),
		{variation_from_string("FILL", 0), variation_from_string("wght", 100)},
	)
	builder = instance_builder_named_instance_with_overrides(builder, 5, {variation_from_string("GRAD", -25)})
	actual := instance_builder_build(builder)
	defer font_destroy(&actual)
	expected := at_variations(
		&font,
		{
			variation_from_string("FILL", 0),
			variation_from_string("GRAD", -25),
			variation_from_string("opsz", 24),
			variation_from_string("wght", 600),
		},
	)
	defer font_destroy(&expected)
	testing.expect(t, same_coords(&actual, &expected))
}

@(test)
port__model__font__tests__feature_variations :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MATERIAL_SYMBOLS_SUBSET)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	Case :: struct {
		fill: f32,
		// GSUB feature variation index, GPOS feature variation index
		gsub: Maybe(u32),
		gpos: Maybe(u32),
	}
	cases := [5]Case{{0.0, nil, nil}, {0.5, nil, nil}, {0.98, nil, nil}, {0.99, 0, nil}, {1.0, 0, nil}}
	for c in cases {
		instance := at_variations(&font, {variation_from_string("FILL", c.fill)})
		defer font_destroy(&instance)
		feature_vars := font_feature_variations(&instance)
		testing.expectf(t, feature_vars.gsub == c.gsub, "fill=%v", c.fill)
		testing.expectf(t, feature_vars.gpos == c.gpos, "fill=%v", c.fill)
	}
}

// What the tests' table functions need: a face, and what they are asked for.
Face_Fn_Env :: struct {
	data:  []u8, // Owned: freed by the closure's drop.
	asked: ^Asked, // Borrowed: valid while the table function lives; nil when not logged.
	gsub:  bool, // replaces GSUB and hides GPOS
}

// The tags a table function was asked for.
Asked :: struct {
	mutex: sync.Mutex,
	tags:  [dynamic]font_types.Tag, // guarded by mutex
}

asked_clear :: proc(self: ^Asked) {
	sync.mutex_lock(&self.mutex)
	defer sync.mutex_unlock(&self.mutex)
	clear(&self.tags)
}

asked_contains :: proc(self: ^Asked, tag: font_types.Tag) -> bool {
	sync.mutex_lock(&self.mutex)
	defer sync.mutex_unlock(&self.mutex)
	return slice.contains(self.tags[:], tag)
}

// GSUB 1.1 followed by one feature-variation record whose axis-zero range
// matches exactly the default location.
DEFAULT_LOCATION_GSUB :: "\x00\x01\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x0e\x00\x01\x00\x00\x00\x00\x00\x01\x00\x00\x00\x10\x00\x00\x00\x00\x00\x01\x00\x00\x00\x06\x00\x01\x00\x00\x00\x00\x00\x00"

face_table_function :: proc(
	t: ^testing.T,
	rel: string,
	asked: ^Asked,
	gsub: bool,
	loc := #caller_location,
) -> (
	table_fn: ^support.Arc_Closure(Table_Fn),
	ok: bool,
) {
	data := read_testdata(t, rel, loc) or_return
	table_fn = support.arc_closure_create(
		Face_Fn_Env{data = data, asked = asked, gsub = gsub},
		Table_Fn(proc(env: rawptr, tag: font_types.Tag) -> (blob: Blob, ok: bool) {
				e := (^Face_Fn_Env)(env)
				if e.asked != nil {
					sync.mutex_lock(&e.asked.mutex)
					append(&e.asked.tags, tag)
					sync.mutex_unlock(&e.asked.mutex)
				}
				if e.gsub {
					switch tag {
					case font_types.Tag{'G', 'S', 'U', 'B'}:
						return blob_from_dynamic(slice.clone_to_dynamic(transmute([]u8)string(DEFAULT_LOCATION_GSUB))),
							true
					case font_types.Tag{'G', 'P', 'O', 'S'}:
						return {}, false
					}
				}
				font, font_err := font_ref_make(e.data)
				if font_err != nil {
					return {}, false
				}
				table, found := font_ref_table_data(&font, tag)
				if !found {
					return {}, false
				}
				return blob_from_dynamic(slice.clone_to_dynamic(table.bytes)), true
			}),
		proc(env: ^Face_Fn_Env) {
			delete(env.data)
		},
	)
	return table_fn, true
}

@(test)
port__model__font__tests__default_instance_evaluates_and_caches_feature_variations :: proc(t: ^testing.T) {
	testkit.begin(t)
	table_fn, table_fn_ok := face_table_function(t, MATERIAL_SYMBOLS_SUBSET, nil, true)
	if !table_fn_ok {
		return
	}
	font, font_ok := font_make(Source(table_function_make(table_fn)), 0)
	testing.expect(t, font_ok)
	defer font_destroy(&font)
	sfnt := shared_font_sfnt(font_shared(&font))
	testing.expect(t, sfnt != nil)
	storage := &sfnt.default_location.feature_vars
	testing.expect_value(t, load(&storage.gsub), FEATURE_VARS_STORAGE_UNCHECKED)
	expected := Selected_Feature_Variations {
		gsub                  = 0,
		gpos                  = nil,
		has_lookup_variations = false,
	}
	testing.expect_value(t, font_feature_variations(&font), expected)
	testing.expect_value(t, load(&storage.gsub), 0)
	default_instance := font_default_instance(&font)
	defer font_destroy(&default_instance)
	testing.expect_value(t, font_feature_variations(&default_instance), expected)
	default := at_coords(&font, {0, 0, 0, 0})
	defer font_destroy(&default)
	testing.expect_value(t, len(font_normalized_coords(&default)), 0)
	testing.expect_value(t, font_feature_variations(&default), expected)
	half := font_types.f2_dot14_from_f32(0.5)
	varied := at_coords(&font, {half, half, half, half})
	defer font_destroy(&varied)
	testing.expect_value(t, font_feature_variations(&varied), Selected_Feature_Variations{})
	testing.expect_value(t, font_feature_variations(&font), expected)
}

@(test)
port__model__font__tests__feature_variation_cache_marks_both_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MATERIAL_SYMBOLS_SUBSET)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	instance := at_variations(&font, {variation_from_string("FILL", 0.5)})
	defer font_destroy(&instance)
	storage := font_feature_vars(t, &instance)
	if storage == nil {
		return
	}
	testing.expect_value(t, load(&storage.gsub), FEATURE_VARS_STORAGE_UNCHECKED)
	testing.expect_value(t, load(&storage.gpos), FEATURE_VARS_STORAGE_UNCHECKED)
	testing.expect_value(t, font_feature_variations(&instance), Selected_Feature_Variations{})
	testing.expect_value(t, load(&storage.gsub), FEATURE_VARS_STORAGE_ABSENT)
	testing.expect_value(t, load(&storage.gpos), FEATURE_VARS_STORAGE_ABSENT)
}

@(test)
port__model__font__tests__feature_variation_cache_is_thread_safe_and_stable :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MATERIAL_SYMBOLS_SUBSET)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	instance := at_variations(&font, {variation_from_string("FILL", 1)})
	defer font_destroy(&instance)
	Shared :: struct {
		instance: ^Font,
		differed: u32, // atomic
	}
	shared := Shared {
		instance = &instance,
	}
	threads: [8]^thread.Thread
	for &th in threads {
		th = thread.create_and_start_with_poly_data(&shared, proc(shared: ^Shared) {
				for _ in 0 ..< 64 {
					vars := font_feature_variations(shared.instance)
					if vars != (Selected_Feature_Variations{gsub = 0, gpos = nil, has_lookup_variations = false}) {
						sync.atomic_add_explicit(&shared.differed, 1, .Relaxed)
					}
				}
			}, init_context = context)
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	testing.expect_value(t, load(&shared.differed), 0)
	storage := font_feature_vars(t, &instance)
	if storage == nil {
		return
	}
	testing.expect_value(t, load(&storage.gsub), 0)
	testing.expect_value(t, load(&storage.gpos), FEATURE_VARS_STORAGE_ABSENT)
}

@(test)
port__model__font__tests__variations_last_value_wins_and_unknown_axis_ignored :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, CANTARELL_VF_TRIMMED)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	expected := at_variations(&font, {variation_from_string("wght", 700)})
	defer font_destroy(&expected)
	repeated_axis := at_variations(&font, {variation_from_string("wght", 100), variation_from_string("wght", 700)})
	defer font_destroy(&repeated_axis)
	testing.expect(t, same_coords(&repeated_axis, &expected))
	unknown_axis := at_variations(&font, {variation_from_string("wght", 700), variation_from_string("ZZZZ", 123)})
	defer font_destroy(&unknown_axis)
	testing.expect(t, same_coords(&unknown_axis, &expected))
}

@(test)
port__model__font__tests__later_variation_call_overwrites_previous :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, CANTARELL_VF_TRIMMED)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	builder := instance_builder_variations(font_instance_builder(&font), {variation_from_string("wght", 700)})
	overwritten := instance_builder_build(instance_builder_variations(builder, {variation_from_string("wght", 100)}))
	defer font_destroy(&overwritten)
	expected := at_variations(&font, {variation_from_string("wght", 100)})
	defer font_destroy(&expected)
	testing.expect(t, same_coords(&overwritten, &expected))
}

@(test)
port__model__font__tests__normalized_coords_empty_resets_to_default_instance :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MATERIAL_SYMBOLS_SUBSET)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	instance := at_coords(&font, {})
	defer font_destroy(&instance)
	testing.expect_value(t, len(font_normalized_coords(&instance)), 0)
}

@(test)
port__model__font__tests__normalized_coords_truncates_and_pads :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MATERIAL_SYMBOLS_SUBSET)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	fvar, fvar_err := table_provider_fvar(font_tables(&font))
	testing.expect_value(t, fvar_err, nil)
	axis_count := int(fvar_axis_count(&fvar))
	values: [5]Normalized_Coord
	for value, i in ([5]f32{0.25, -0.5, 1.0, 0.75, -0.25}) {
		values[i] = font_types.f2_dot14_from_f32(value)
	}
	instance := at_coords(&font, values[:])
	defer font_destroy(&instance)
	coords := font_normalized_coords(&instance)
	testing.expect_value(t, len(coords), axis_count)
	copied := min(len(values), axis_count)
	testing.expect(t, slice.equal(coords[:copied], values[:copied]))
	for coord in coords[copied:] {
		testing.expect_value(t, coord, font_types.F2_DOT14_ZERO)
	}
}

@(test)
port__model__font__tests__ordinary_metrics_do_not_read_post :: proc(t: ^testing.T) {
	testkit.begin(t)
	POST :: font_types.Tag{'p', 'o', 's', 't'}
	asked: Asked
	defer delete(asked.tags)
	table_fn, table_fn_ok := face_table_function(t, TINOS_SUBSET, &asked, false)
	if !table_fn_ok {
		return
	}
	font, font_ok := font_make(source_from_arc(table_fn), 0)
	testing.expect(t, font_ok)
	defer font_destroy(&font)
	asked_clear(&asked)
	_ = font_metrics(&font)
	testing.expect(t, !asked_contains(&asked, POST))
	_ = font_style_metrics(&font)
	testing.expect(t, asked_contains(&asked, POST))
	testing.expect(t, font_style_metrics(&font) == font_style_metrics(&font))
}

@(test)
port__model__font__tests__an_instance_varies_its_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MVAR_FONT)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	far := at_twelve(&font, 1)
	defer font_destroy(&far)
	testing.expect(t, len(font_normalized_coords(&far)) != 0)
	testing.expect(t, font_metrics(&far)^ != font_metrics(&font)^)
}

@(test)
port__model__font__tests__an_instance_varies_and_shares_its_style_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MVAR_FONT)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	far := at_twelve(&font, 1)
	defer font_destroy(&far)
	testing.expect(t, font_style_metrics(&far).strike_through != font_style_metrics(&font).strike_through)
	clone := font_clone(&far)
	defer font_destroy(&clone)
	testing.expect(t, font_style_metrics(&far) == font_style_metrics(&clone))
}

@(test)
port__model__font__tests__an_instance_at_the_default_location_shares_the_font_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Nothing varies there, so there is no second copy to compute.
	font, font_ok := open_font(t, MVAR_FONT)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	default := instance_builder_build(font_instance_builder(&font))
	defer font_destroy(&default)
	testing.expect(t, font_metrics(&default) == font_metrics(&font))
}

@(test)
port__model__font__tests__clones_of_an_instance_share_one_set_of_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MVAR_FONT)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	far := at_twelve(&font, 1)
	defer font_destroy(&far)
	shared := font_clone(&far)
	defer font_destroy(&shared)
	// The location is resolved once, not once per holder.
	testing.expect(t, font_metrics(&far) == font_metrics(&shared))
}

@(test)
port__model__font__tests__the_fixed_numbers_do_not_resolve_a_location :: proc(t: ^testing.T) {
	testkit.begin(t)
	MVAR :: font_types.Tag{'M', 'V', 'A', 'R'}
	// Both are properties of the font, so reaching them through an
	// instance must not read `MVAR` the way its whole-font metrics do.
	asked: Asked
	defer delete(asked.tags)
	table_fn, table_fn_ok := face_table_function(t, MVAR_FONT, &asked, false)
	if !table_fn_ok {
		return
	}
	font, font_ok := font_make(source_from_arc(table_fn), 0)
	testing.expect(t, font_ok)
	defer font_destroy(&font)
	far := at_twelve(&font, 1)
	defer font_destroy(&far)
	asked_clear(&asked)

	testing.expect_value(t, font_num_glyphs(&far), font_num_glyphs(&font))
	testing.expect_value(t, font_units_per_em(&far), font_units_per_em(&font))
	testing.expect(t, !asked_contains(&asked, MVAR), "reading a fixed number resolved the location")

	// And the varied metrics still do.
	_ = font_metrics(&far)
	testing.expect(t, asked_contains(&asked, MVAR))
}

@(test)
port__model__font__tests__a_default_instance_is_only_its_font :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Nothing about the default location needs owning, so building one
	// shares the font rather than allocating beside it.
	font, font_ok := open_font(t, MVAR_FONT)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	instances := [3]Font {
		font_default_instance(&font),
		instance_builder_build(font_instance_builder(&font)),
		// An all-default location collapses to no coordinates, so this
		// reaches the same place.
		at_twelve(&font, 0),
	}
	for &instance in instances {
		testing.expect(t, is_default(&instance))
		testing.expect_value(t, len(font_normalized_coords(&instance)), 0)
		testing.expect(t, font_metrics(&instance) == font_metrics(&font))
		font_destroy(&instance)
	}
}

@(test)
port__model__font__tests__a_location_away_from_the_default_is_owned :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, MVAR_FONT)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	far := at_twelve(&font, 1)
	defer font_destroy(&far)
	testing.expect(t, !is_default(&far))
	testing.expect_value(t, len(font_normalized_coords(&far)), 12)
}

// ---------------------------------------------------------------------------
// variation.rs
// ---------------------------------------------------------------------------

@(test)
port__model__variation__tests__axes :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, VAZIRMATN_VAR)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	axes := font_axes(&font)
	testing.expect_value(t, axes_len(axes), 1)
	axis, axis_ok := axes_get(axes, 0)
	testing.expect(t, axis_ok)
	testing.expect_value(t, axis.index, 0)
	testing.expect_value(t, axis_tag(&axis), WGHT_TAG)
	testing.expect_value(
		t,
		[3]f32{axis_min_value(&axis), axis_default_value(&axis), axis_max_value(&axis)},
		[3]f32{100, 400, 900},
	)
	testing.expect_value(t, axis_name(&axis), font_types.Name_Id(257))
	testing.expect(t, !axis_is_hidden(&axis))
	by_tag, by_tag_ok := axes_get_by_tag(axes, WGHT_TAG)
	testing.expect(t, by_tag_ok)
	testing.expect_value(t, by_tag.index, axis.index)
	_, has_wdth := axes_get_by_tag(axes, font_types.Tag{'w', 'd', 't', 'h'})
	testing.expect(t, !has_wdth)
	_, has_second := axes_get(axes, 1)
	testing.expect(t, !has_second)
	count := 0
	it := axes_iter(axes)
	for _ in axes_iter_next(&it) {
		count += 1
	}
	testing.expect_value(t, count, 1)
}

@(test)
port__model__variation__tests__filter :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, VAZIRMATN_VAR)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	// One wght axis from 100 to 900, with a default of 400.
	axes := font_axes(&font)
	filters_to :: proc(axes: Axes, variations, expected: []Variation) -> bool {
		it := axes_filter(axes, variations)
		defer axes_filter_destroy(&it)
		n := 0
		for variation in axes_filter_next(&it) {
			if n >= len(expected) || variation != expected[n] {
				return false
			}
			n += 1
		}
		return n == len(expected)
	}
	v :: variation_from_string
	// Axes the font does not have are dropped.
	testing.expect(t, filters_to(axes, {v("slnt", 25), v("wdth", 50)}, {}))
	// Values are clamped to the axis.
	testing.expect(t, filters_to(axes, {v("wght", 50)}, {v("wght", 100)}))
	testing.expect(t, filters_to(axes, {v("slnt", 25), v("wght", 1000)}, {v("wght", 900)}))
	// The last value for an axis wins.
	testing.expect(t, filters_to(axes, {v("wght", 400), v("opsz", 100), v("wght", 120.5)}, {v("wght", 120.5)}))
}

// Clamping agrees with normalization, which builds the instance, even
// for an axis whose maximum is below its minimum.
@(test)
port__model__variation__tests__clamp_matches_normalization :: proc(t: ^testing.T) {
	testkit.begin(t)
	make_axis :: proc(min_, default, max_: f32) -> Axis {
		return Axis {
			index = 0,
			record = Variation_Axis_Record {
				axis_tag = font_types.big_endian_from(WGHT_TAG),
				min_value = font_types.big_endian_from(font_types.fixed_from_f64(f64(min_))),
				default_value = font_types.big_endian_from(font_types.fixed_from_f64(f64(default))),
				max_value = font_types.big_endian_from(font_types.fixed_from_f64(f64(max_))),
				flags = font_types.big_endian_from(u16(0)),
				axis_name_id = font_types.big_endian_from(font_types.Name_Id(256)),
			},
		}
	}
	inverted := make_axis(500, 400, 100)
	testing.expect_value(t, axis_clamp(&inverted, 300), 500)
	testing.expect_value(t, axis_clamp(&inverted, 700), 500)
	axes := [2]Axis{inverted, make_axis(100, 400, 900)}
	for &axis in axes {
		for value in ([8]f32{-1000, 0, 100, 300, 400, 500, 900, 2000}) {
			clamped := font_types.fixed_from_f64(f64(axis_clamp(&axis, value)))
			testing.expectf(
				t,
				variation_axis_record_normalize(&axis.record, clamped) ==
				variation_axis_record_normalize(&axis.record, font_types.fixed_from_f64(f64(value))),
				"%v",
				value,
			)
		}
	}
}

@(test)
port__model__variation__tests__named_instances :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, VAZIRMATN_VAR)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	instances := font_named_instances(&font)
	count: u32
	it := named_instances_iter(&instances)
	for _ in named_instances_iter_next(&it) {
		count += 1
	}
	testing.expect_value(t, named_instances_len(&instances), count)
	bold, bold_ok := named_instances_get(&instances, 6)
	testing.expect(t, bold_ok)
	testing.expect_value(t, bold.index, 6)
	testing.expect_value(t, bold.subfamily_name, font_types.Name_Id(264))
	user_coords := make([dynamic]f32, context.temp_allocator)
	coords_it := named_instance_user_coords(&bold)
	for coord in named_instance_user_coords_next(&coords_it) {
		append(&user_coords, coord)
	}
	testing.expect(t, slice.equal(user_coords[:], []f32{700}))
	variations := make([dynamic]Variation, context.temp_allocator)
	variations_it := named_instance_variations(&bold)
	for variation in named_instance_variations_next(&variations_it) {
		append(&variations, variation)
	}
	testing.expect(t, slice.equal(variations[:], []Variation{Variation{tag = WGHT_TAG, value = 700}}))
	_, beyond := named_instances_get(&instances, named_instances_len(&instances))
	testing.expect(t, !beyond)
	// The same location the builder reaches by index.
	by_index := instance_builder_build(instance_builder_named_instance(font_instance_builder(&font), 6))
	defer font_destroy(&by_index)
	by_variations := at_variations(&font, variations[:])
	defer font_destroy(&by_variations)
	testing.expect(t, same_coords(&by_index, &by_variations))
}

@(test)
port__model__variation__tests__a_static_font_has_no_axes :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, TINOS_SUBSET)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	testing.expect(t, axes_is_empty(font_axes(&font)))
	instances := font_named_instances(&font)
	testing.expect(t, named_instances_is_empty(&instances))
	_, has_first := named_instances_get(&instances, 0)
	testing.expect(t, !has_first)
}

// ---------------------------------------------------------------------------
// attribute.rs
// ---------------------------------------------------------------------------

@(test)
port__model__attribute__tests__missing_os2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, CMAP12_FONT1)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	attributes := font_default_attributes(&font)
	testing.expect_value(t, attributes.width, WIDTH_NORMAL)
	testing.expect_value(t, attributes.style, Style(Style_Italic{}))
	testing.expect_value(t, attributes.weight, WEIGHT_BOLD)
}

@(test)
port__model__attribute__tests__so_stylish :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, CMAP14_FONT1)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	attributes := font_default_attributes(&font)
	testing.expect_value(t, attributes.width, WIDTH_SEMI_CONDENSED)
	testing.expect_value(t, attributes.style, Style(Style_Oblique{f32(-14)}))
	testing.expect_value(t, attributes.weight, WEIGHT_EXTRA_BOLD)
}

@(test)
port__model__attribute__tests__variations_override_the_axes_the_font_has :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, VAZIRMATN_VAR)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	default := font_default_attributes(&font)
	v :: variation_from_string
	// No variations: the default attributes.
	testing.expect_value(t, attributes_from_variations(&font, {}), default)
	// wght is an axis of the font, clamped to it, and the last value wins.
	testing.expect_value(t, attributes_from_variations(&font, {v("wght", 650)}).weight, Weight(650))
	testing.expect_value(t, attributes_from_variations(&font, {v("wght", 2000)}).weight, Weight(900))
	testing.expect_value(t, attributes_from_variations(&font, {v("wght", 300), v("wght", 500)}).weight, WEIGHT_MEDIUM)
	// The font has no wdth, ital or slnt axis, so those are ignored.
	ignored := attributes_from_variations(&font, {v("wdth", 75), v("ital", 1), v("slnt", -10)})
	testing.expect_value(t, ignored, default)
	// A static font has no axes at all.
	tinos, tinos_ok := open_font(t, TINOS_SUBSET)
	if !tinos_ok {
		return
	}
	defer font_destroy(&tinos)
	testing.expect_value(t, attributes_from_variations(&tinos, {v("wght", 700)}), font_default_attributes(&tinos))
}

@(test)
port__model__attribute__tests__named_instances_give_their_own_attributes :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := open_font(t, VAZIRMATN_VAR)
	if !font_ok {
		return
	}
	defer font_destroy(&font)
	// Instance 6 is Bold.
	testing.expect_value(t, attributes_from_named_instance(&font, 6).weight, WEIGHT_BOLD)
	testing.expect_value(
		t,
		attributes_from_named_instance_with_overrides(&font, 6, {variation_from_string("wght", 800)}).weight,
		WEIGHT_EXTRA_BOLD,
	)
	// No such instance: the default attributes, then the overrides.
	instances := font_named_instances(&font)
	missing := named_instances_len(&instances)
	testing.expect_value(t, attributes_from_named_instance(&font, missing), font_default_attributes(&font))
	testing.expect_value(
		t,
		attributes_from_named_instance_with_overrides(&font, missing, {variation_from_string("wght", 300)}).weight,
		WEIGHT_LIGHT,
	)
}

// A Type 1 font states its weight by name and its style by angle, as
// FreeType reads them; it states no width.
@(test)
port__model__attribute__tests__a_type1_font_states_its_weight_name_and_angle :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !data_ok {
		return
	}
	defer delete(data)
	regular, regular_ok := font_over(data, 0)
	testing.expect(t, regular_ok)
	defer font_destroy(&regular)
	testing.expect_value(t, font_default_attributes(&regular), ATTRIBUTES_DEFAULT)
	header, _ := strings.replace_all(string(data), "/Weight (Book)", "/Weight (Bold)", context.temp_allocator)
	header, _ = strings.replace_all(header, "/ItalicAngle 0 def", "/ItalicAngle -12 def", context.temp_allocator)
	bold_italic, bold_italic_ok := font_over(transmute([]u8)header, 0)
	testing.expect(t, bold_italic_ok)
	defer font_destroy(&bold_italic)
	attributes := font_default_attributes(&bold_italic)
	testing.expect_value(t, attributes.weight, WEIGHT_BOLD)
	testing.expect_value(t, attributes.style, Style(Style_Italic{}))
	testing.expect_value(t, attributes.width, WIDTH_NORMAL)
	// A standalone CFF font that names no weight is normal.
	table, table_ok := cff_table(t, NOTO_SERIF_DISPLAY_TRIMMED)
	if !table_ok {
		return
	}
	defer delete(table)
	cff, cff_ok := font_over(table, 0)
	testing.expect(t, cff_ok)
	defer font_destroy(&cff)
	_, is_cff := font_kind(&cff).(Kind_Cff)
	testing.expect(t, is_cff)
	testing.expect_value(t, font_default_attributes(&cff), ATTRIBUTES_DEFAULT)
}

@(test)
port__model__attribute__tests__weight_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		name:   string,
		weight: Weight,
	}
	cases := [?]Case {
		{"Bold", WEIGHT_BOLD},
		{"bold", WEIGHT_BOLD},
		{"Black", WEIGHT_BLACK},
		{"Semi Bold", WEIGHT_SEMI_BOLD},
		{"Demi-Bold", WEIGHT_SEMI_BOLD},
		{"ExtraLight", WEIGHT_EXTRA_LIGHT},
		{"Book", WEIGHT_NORMAL},
		{"Roman", WEIGHT_NORMAL},
		{"Medium", WEIGHT_MEDIUM},
		{"Heavy", WEIGHT_BLACK},
		{"Unheard Of", WEIGHT_NORMAL},
		{"", WEIGHT_NORMAL},
	}
	for c in cases {
		testing.expectf(t, weight_from_name(c.name) == c.weight, "%q", c.name)
	}
}

@(test)
port__model__attribute__tests__italic_and_slant_axes_choose_the_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	normal, italic := Style(Style_Normal{}), Style(Style_Italic{})
	oblique := Style(Style_Oblique{f32(-12)})
	// Nothing given keeps the default style.
	testing.expect_value(t, style_at(oblique, nil, nil), oblique)
	// ital from one half up is italic, and it wins over slnt.
	testing.expect_value(t, style_at(normal, f32(1), f32(-10)), italic)
	testing.expect_value(t, style_at(normal, f32(0.5), nil), italic)
	testing.expect_value(t, style_at(italic, f32(0), nil), normal)
	// A nonzero slnt is oblique by that angle, and zero is upright.
	testing.expect_value(t, style_at(normal, nil, f32(-10)), Style(Style_Oblique{f32(-10)}))
	testing.expect_value(t, style_at(oblique, nil, f32(0)), normal)
	// A default italic stays italic whatever the slant.
	testing.expect_value(t, style_at(italic, nil, f32(-10)), italic)
}

// ---------------------------------------------------------------------------
// Ownership
// ---------------------------------------------------------------------------

// A font that can't be opened drops the source it was given, and one that
// opens holds it until its last clone or instance goes.
@(test)
port__model__font__a_font_owns_its_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, VAZIRMATN_VAR)
	if !data_ok {
		return
	}
	defer delete(data)
	blob := blob_from_dynamic(slice.clone_to_dynamic(data))
	defer blob_destroy(&blob)
	header := blob.(^Blob_Owner).owner
	{
		_, ok := font_make(source_from_blob(blob_clone(blob)), 1)
		testing.expect(t, !ok)
		testing.expect_value(t, support.arc_strong_count(header), 1)
	}
	font, font_ok := font_make(source_from_blob(blob_clone(blob)), 0)
	testing.expect(t, font_ok)
	testing.expect(t, support.arc_strong_count(header) > 1)
	source, is_blob := font_source(&font).(Blob)
	testing.expect(t, is_blob && raw_data(blob_bytes(source)) == raw_data(blob_bytes(blob)))
	bold := at_variations(&font, {Variation{tag = WGHT_TAG, value = 700}})
	clone := font_clone(&bold)
	font_destroy(&font)
	font_destroy(&bold)
	testing.expect(t, support.arc_strong_count(header) > 1)
	testing.expect(t, len(font_normalized_coords(&clone)) == 1)
	testing.expect(t, font_metrics(&clone).num_glyphs != 0)
	font_destroy(&clone)
	testing.expect_value(t, support.arc_strong_count(header), 1)
	// Twice is fine.
	font_destroy(&clone)
	testing.expect_value(t, support.arc_strong_count(header), 1)
}

// A builder that builds nothing lets go of the font and its settings,
// whichever kind of font it holds.
@(test)
port__model__font__an_unbuilt_builder_is_destroyed :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts: [2]Font
	fonts_ok: [2]bool
	fonts[0], fonts_ok[0] = open_font(t, VAZIRMATN_VAR)
	fonts[1], fonts_ok[1] = open_blend(t, ONE_AXIS)
	for &font, i in fonts {
		if !fonts_ok[i] {
			continue
		}
		defer font_destroy(&font)
		repr := font_shared(&font)
		builder := instance_builder_variations(font_instance_builder(&font), {Variation{tag = WGHT_TAG, value = 700}})
		testing.expect_value(t, support.arc_strong_count(repr), 2)
		instance_builder_destroy(&builder)
		testing.expect_value(t, support.arc_strong_count(repr), 1)
		instance_builder_destroy(&builder)
		testing.expect_value(t, support.arc_strong_count(repr), 1)
	}
}

// Every cache a font fills on demand is dropped with it: each accessor fills
// its cell, at the default location and away from it, and the test's
// allocator sees nothing left.
@(test)
port__model__font__every_cache_is_destroyed :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := [?]string {
		VAZIRMATN_VAR,
		MPLUS1CODE_VERTICAL_SUBSET,
		MVAR_FONT,
		CANTARELL_VF_TRIMMED,
		MATERIAL_SYMBOLS_SUBSET,
		NOTO_SANS_JP_CFF,
		NOTO_SERIF_DISPLAY_TRIMMED,
		NOTO_SERIF_REGULAR_SUBSET_PFA,
		"colr-01/colr_1_variable.ttf",
		"bitmap-01/fonts/synth-bitmaps.ttf",
		"varc-01/synth-varc-cjk.ttf",
		"cmap-01/synth-cmap-dmap.ttf",
	}
	for rel in fonts {
		font := open_font(t, rel) or_continue
		defer font_destroy(&font)
		varied := at_twelve(&font, 0.5)
		defer font_destroy(&varied)
		for instance in ([2]^Font{&font, &varied}) {
			fill_caches(instance)
		}
	}
	table, table_ok := cff_table(t, NOTO_SANS_JP_CFF)
	if !table_ok {
		return
	}
	defer delete(table)
	standalone, standalone_ok := font_over(table, 0)
	testing.expect(t, standalone_ok)
	defer font_destroy(&standalone)
	fill_caches(&standalone)
}

fill_caches :: proc(font: ^Font) {
	_ = font_is_hint_reliant(font)
	_, _ = font_max_cid(font)
	_ = font_metrics(font)
	_ = font_style_metrics(font)
	_ = font_feature_variations(font)
	_ = font_h_metric_records(font)
	_ = font_v_metric_records(font)
	_ = font_selected_glyf_loca(font)
	_ = font_hvar(font)
	_ = font_vvar(font)
	_ = font_selected_gvar(font)
	_ = font_gvar_scalars(font)
	_ = font_hvar_scalars(font)
	_ = font_vvar_scalars(font)
	_ = font_colr_scalars(font)
	_ = font_cff(font)
	for source in Outline_Source {
		_ = font_charstrings(font, source)
		_, _ = font_cff_subfont(font, source, 0)
		// Past the kept subfonts.
		_, _ = font_cff_subfont(font, source, 9)
	}
	_ = font_varc_outlines(font)
	_ = font_colr_tables(font)
	_ = font_cpal(font)
	_ = font_sbix(font)
	_ = font_cbdt(font)
	_ = font_ebdt(font)
	_ = font_vorg(font)
	_ = font_has_layered_source_in(font, GLYPH_SOURCE_ORDER_ALL)
	shared := font_shared(font)
	_ = shared_font_unicode_charmap(shared)
	_ = shared_font_encodings(shared)
	_ = shared_font_standalone_cff_unicode_charmap(shared)
	Derived :: struct {
		text: string,
	}
	_ = once_get_or_init(font_scaling_data(font), proc() -> support.Erased {
		return support.erased_make(Derived{strings.clone("derived")}, proc(value: ^Derived) {
			delete(value.text)
		})
	})
}

// A `name` table whose one record is the family name "MingLiU", which
// `testdata/glyf-bytecode-01/hint-reliant.txt` has as hint reliant.
MINGLIU_NAME :: "\x00\x00\x00\x01\x00\x12\x00\x03\x00\x01\x04\x09\x00\x01\x00\x0e\x00\x00\x00M\x00i\x00n\x00g\x00L\x00i\x00U"

// A font finds that it relies on its hints through its own tables, which
// answer the table accessors but no raw table lookup; no font of the golden
// corpus does.
@(test)
port__model__font__hint_reliance_is_read_from_the_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	for tag in ([2]font_types.Tag{{'g', 'l', 'y', 'f'}, {'G', 'L', 'Y', 'F'}}) {
		table_fn := support.arc_closure_create(
			tag,
			Table_Fn(proc(env: rawptr, tag: font_types.Tag) -> (blob: Blob, ok: bool) {
					if tag == (^font_types.Tag)(env)^ {
						return Blob([]u8{}), true
					}
					if tag == (font_types.Tag{'n', 'a', 'm', 'e'}) {
						return Blob(transmute([]u8)string(MINGLIU_NAME)), true
					}
					return {}, false
				}),
		)
		font, font_ok := font_make(source_from_arc(table_fn), 0)
		testing.expect(t, font_ok)
		defer font_destroy(&font)
		// Asked for, then kept.
		testing.expect(t, font_is_hint_reliant(&font))
		testing.expect(t, font_is_hint_reliant(&font))
	}
}

// ---------------------------------------------------------------------------
// The golden test (testdata/model-font-02/README.md)
// ---------------------------------------------------------------------------

// Fonts under testdata/, dumped after the corpus.
@(rodata)
other_fonts := [?]string {
	"axis-tables-01/synth-axes-a.ttf",
	"axis-tables-01/synth-axes-b.ttf",
	"axis-tables-01/synth-axes-c.ttf",
	"axis-tables-01/standin-avar2-checker.ttf",
	"cff-01/noto-serif-display-trimmed.ttf",
	"cff-02/NotoSansJP-Regular.subset.otf",
	"cff-02/NotoSansJP-VF.subset.otf",
	"cff-02/cantarell_vf_trimmed.ttf",
	"cff-02/material_icons_subset.ttf",
	"cff-02/material_icons_subset_matrix.ttf",
	"colr-01/colr_1_variable.ttf",
	"type1-01/notoserif-regular.subset.pfa",
	"type1-01/notoserif-regular.subset.pfb",
	"type1-01/fonts/mm-one-axis.pfa",
	"type1-01/fonts/mm-two-axes.pfa",
	"type1-01/fonts/mm-two-axes-closed.pfa",
	"type1-01/fonts/mm-font-info.pfa",
	"type1-01/fonts/mm-widest.pfa",
	"type1-01/fonts/mm-box-master-zero.pfa",
	"type1-01/fonts/mm-conflict-0.pfa",
	"type1-01/fonts/synth-expert.pfa",
	"model-font-01/fonts/ahem.ttf",
	"model-font-01/fonts/tinos_subset.ttf",
	"model-font-01/fonts/TTC.ttc",
	"model-font-01/fonts/vazirmatn_var_trimmed.ttf",
	"model-charmap-01/fonts/cmap12_font1.ttf",
	"model-charmap-01/fonts/cmap14_font1.ttf",
	"model-varc-01/fonts/material_symbols_subset.ttf",
	"model-font-02/fonts/Amstelvar-avar2.A.ttf",
	"model-font-02/fonts/mplus1code_vertical_subset.ttf",
	"model-font-02/fonts/names_only.ttf",
	"model-outline-01/fonts/synth-cid-twelve-fds.otf",
}

// The axes the engine's weight tests patch into cjk-vf.otf.
Patched_Axis :: struct {
	name:              string,
	tag:               [4]u8,
	min, default, max: i16,
}

@(rodata)
patched_axes := [?]Patched_Axis {
	{"ital", {'i', 't', 'a', 'l'}, 0, 0, 1},
	{"ital-inverted", {'i', 't', 'a', 'l'}, 1, 0, 0},
	{"slnt-ten", {'s', 'l', 'n', 't'}, -10, 0, 0},
	{"slnt-twenty", {'s', 'l', 'n', 't'}, -20, 0, 20},
	{"slnt-back", {'s', 'l', 'n', 't'}, 0, 0, 10},
	{"slnt-inverted", {'s', 'l', 'n', 't'}, 0, 0, -10},
	{"wght-inverted", {'w', 'g', 'h', 't'}, 100, 100, 0},
	{"wdth", {'w', 'd', 't', 'h'}, 50, 100, 200},
}

// Replaces the sole `fvar` axis of `data` (cjk-vf.otf) in place.
patch_axis :: proc(t: ^testing.T, data: []u8, patched: Patched_Axis) -> bool {
	axis := strings.index(string(data), "wght\x00\x64\x00\x00")
	if !testing.expect(t, axis >= 0, "no wght axis") {
		return false
	}
	tag := patched.tag
	copy(data[axis:], tag[:])
	for value, i in ([3]i16{patched.min, patched.default, patched.max}) {
		bytes := transmute([4]u8)u32be(u32(i32(value) << 16))
		copy(data[axis + 4 + 4 * i:], bytes[:])
	}
	return true
}

fnv1a64 :: proc(data: []u8, seed: u64 = 0xcbf2_9ce4_8422_2325) -> u64 {
	h := seed
	for b in data {
		h ~= u64(b)
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

// A tag's bytes, with `\xNN` for any outside printable ASCII. The text is
// temporary.
tag_text :: proc(tag: font_types.Tag) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in tag {
		if c >= 0x20 && c < 0x7f {
			strings.write_byte(&b, c)
		} else {
			fmt.sbprintf(&b, "\\x%02x", c)
		}
	}
	return strings.to_string(b)
}

f32_text :: proc(x: f32) -> string {
	return fmt.tprintf("0x%08x", transmute(u32)x)
}

// The value, or `-`.
opt :: proc(value: Maybe($T)) -> string {
	if v, ok := value.?; ok {
		return fmt.tprintf("%d", v)
	}
	return "-"
}

attributes_text :: proc(attributes: Attributes) -> string {
	style: string
	switch s in attributes.style {
	case Style_Normal:
		style = "normal"
	case Style_Italic:
		style = "italic"
	case Style_Oblique:
		if angle, ok := s.angle.?; ok {
			style = fmt.tprintf("oblique(%s)", f32_text(angle))
		} else {
			style = "oblique(-)"
		}
	}
	return fmt.tprintf(
		"width=%s/%s style=%s weight=%s",
		f32_text(f32(attributes.width)),
		f32_text(width_percentage(attributes.width)),
		style,
		f32_text(f32(attributes.weight)),
	)
}

variations_text :: proc(variations: []Variation) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for variation, i in variations {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(&b, "%s:%s", tag_text(variation.tag), f32_text(variation.value))
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

dump_file :: proc(t: ^testing.T, d: ^Golden_Dump, data: []u8) {
	golden_line(d, "file len=%d fnv=%016x", len(data), fnv1a64(data))
	format, has_format := format_make(data)
	faces := min(format_num_fonts(format) if has_format else 1, 64)
	for index in 0 ..= faces {
		golden_line(d, "face %d", index)
		dump_face(t, d, data, index)
	}
	face, face_err := font_ref_from_index(data, 0)
	if face_err != nil {
		return
	}
	cff, cff_err := table_provider_cff(&face)
	if cff_err != nil {
		return
	}
	for index in u32(0) ..= 1 {
		golden_line(d, "standalone cff %d", index)
		dump_face(t, d, cff_offset_data(&cff).bytes, index)
	}
}

dump_face :: proc(t: ^testing.T, d: ^Golden_Dump, data: []u8, index: u32) {
	font, ok := font_over(data, index)
	if !ok {
		golden_line(d, "  none")
		return
	}
	defer font_destroy(&font)
	dump_font(t, d, &font)
}

dump_font :: proc(t: ^testing.T, d: ^Golden_Dump, font: ^Font) {
	kind := font_kind(font)
	switch &k in kind {
	case Kind_Sfnt:
		golden_line(d, "  kind sfnt index=%d", k.index)
	case ^Type1_Font:
		golden_line(d, "  kind type1")
	case Kind_Cff:
		golden_line(d, "  kind cff index=%d glyphs=%d", k.index, cff_font_num_glyphs(&k.font))
	}
	golden_line(
		d,
		"  glyphs=%d upem=%d hint_reliant=%v,%v",
		font_num_glyphs(font),
		font_units_per_em(font),
		font_is_hint_reliant(font),
		font_is_hint_reliant(font),
	)
	max_cid := testkit.maybe(font_max_cid(font))
	golden_line(d, "  cid_keyed=%v max_cid=%s", font_is_cid_keyed(font), opt(max_cid))
	mapped := 0
	hash := fnv1a64({})
	for cid in 0 ..= (max_cid.? or_else 0) + 1 {
		value := max(u32)
		if glyph, ok := font_glyph_by_cid(font, cid); ok {
			value = u32(glyph)
			mapped += 1
		}
		bytes := transmute([4]u8)u32le(value)
		hash = fnv1a64(bytes[:], hash)
	}
	golden_line(d, "  cids n=%d fnv=%016x", mapped, hash)

	axes := font_axes(font)
	golden_line(d, "  axes n=%d empty=%v", axes_len(axes), axes_is_empty(axes))
	records := make([dynamic]Axis)
	defer delete(records)
	axes_it := axes_iter(axes)
	for axis in axes_iter_next(&axes_it) {
		append(&records, axis)
	}
	for &axis in records {
		golden_line(
			d,
			"  axis %d %s name=%d hidden=%v min=%s default=%s max=%s",
			axis.index,
			tag_text(axis_tag(&axis)),
			u16(axis_name(&axis)),
			axis_is_hidden(&axis),
			f32_text(axis_min_value(&axis)),
			f32_text(axis_default_value(&axis)),
			f32_text(axis_max_value(&axis)),
		)
	}
	by_tag: [6]string
	for tag, i in ([6]font_types.Tag{{'w', 'g', 'h', 't'}, {'i', 't', 'a', 'l'}, {'s', 'l', 'n', 't'}, {'w', 'd', 't', 'h'}, {'o', 'p', 's', 'z'}, {'M', 'M', 'A', '0'}}) {
		axis, ok := axes_get_by_tag(axes, tag)
		by_tag[i] = fmt.tprintf("%d", axis.index) if ok else "-"
	}
	golden_line(d, "  by_tag %s", strings.join(by_tag[:], " ", context.temp_allocator))
	_, past_axes := axes_get(axes, axes_len(axes))
	testing.expect(t, !past_axes)

	instances := font_named_instances(font)
	golden_line(d, "  named n=%d empty=%v", named_instances_len(&instances), named_instances_is_empty(&instances))
	taken := 0
	instances_it := named_instances_iter(&instances)
	for instance in named_instances_iter_next(&instances_it) {
		if taken == 64 {
			break
		}
		taken += 1
		instance := instance
		coords := make([dynamic]string, context.temp_allocator)
		coords_it := named_instance_user_coords(&instance)
		for coord in named_instance_user_coords_next(&coords_it) {
			append(&coords, f32_text(coord))
		}
		golden_line(
			d,
			"  named %d subfamily=%d postscript=%s coords=%s",
			instance.index,
			u16(instance.subfamily_name),
			opt(instance.postscript_name),
			strings.join(coords[:], ",", context.temp_allocator),
		)
		variations := make([dynamic]Variation, context.temp_allocator)
		variations_it := named_instance_variations(&instance)
		for variation in named_instance_variations_next(&variations_it) {
			append(&variations, variation)
		}
		golden_line(d, "    %s", variations_text(variations[:]))
	}
	_, past_instances := named_instances_get(&instances, named_instances_len(&instances))
	testing.expect(t, !past_instances)
	golden_line(d, "  attributes %s", attributes_text(font_default_attributes(font)))
	dump_instance(t, d, font)

	// What text/weight.rs builds.
	for weight in ([8]int{1, 100, 250, 400, 650, 700, 900, 1000}) {
		for italic in ([2]bool{false, true}) {
			golden_line(d, "  weight %d italic=%v", weight, italic)
			dump_variations(t, d, font, weight_settings(font, f32(weight), italic))
		}
	}

	// Every axis, inside its range, at its ends and beyond them.
	for &axis in records[:min(len(records), 8)] {
		min_, default, max_ := axis_min_value(&axis), axis_default_value(&axis), axis_max_value(&axis)
		for value in ([7]f32{min_ - 100, min_, (min_ + default) * 0.5, default, (default + max_) * 0.5, max_, max_ + 100}) {
			golden_line(d, "  axis %d at %s", axis.index, f32_text(value))
			dump_variations(t, d, font, {Variation{tag = axis_tag(&axis), value = value}})
		}
	}
	maxima := make([dynamic]Variation, context.temp_allocator)
	for &axis in records {
		append(&maxima, Variation{tag = axis_tag(&axis), value = axis_max_value(&axis)})
	}
	minima := make([dynamic]Variation, context.temp_allocator)
	#reverse for &axis in records {
		append(&minima, Variation{tag = axis_tag(&axis), value = axis_min_value(&axis)})
	}
	mixed := make([dynamic]Variation, context.temp_allocator)
	append(&mixed, ..maxima[:])
	append(&mixed, variation_from_string("ZZZZ", 1))
	append(&mixed, ..minima[:len(minima) / 2])
	golden_line(d, "  maxima")
	dump_variations(t, d, font, maxima[:])
	golden_line(d, "  minima")
	dump_variations(t, d, font, minima[:])
	golden_line(d, "  mixed")
	dump_variations(t, d, font, mixed[:])

	coord :: font_types.f2_dot14_from_f32
	halves: [70]Normalized_Coord
	slice.fill(halves[:], coord(0.5))
	slices := [6][]Normalized_Coord {
		{},
		{coord(1)},
		{coord(-1), coord(-1), coord(-1)},
		{coord(0.25), coord(-0.5), coord(1), coord(0.75), coord(-0.25)},
		halves[:],
		{0, 0, 0, 0},
	}
	for coords in slices {
		golden_line(d, "  normalized n=%d", len(coords))
		instance := at_coords(font, coords)
		defer font_destroy(&instance)
		dump_instance(t, d, &instance)
	}

	overrides := [2]Variation{variation_from_string("wght", 650), variation_from_string("ital", 1)}
	for index in 0 ..= min(named_instances_len(&instances), 16) {
		golden_line(d, "  named instance %d", index)
		named := instance_builder_build(instance_builder_named_instance(font_instance_builder(font), index))
		defer font_destroy(&named)
		dump_instance(t, d, &named)
		golden_line(d, "    %s", attributes_text(attributes_from_named_instance(font, index)))
		builder := instance_builder_variations(font_instance_builder(font), maxima[:])
		builder = instance_builder_named_instance_with_overrides(builder, index, overrides[:])
		instance := instance_builder_build(builder)
		defer font_destroy(&instance)
		dump_instance(t, d, &instance)
		golden_line(
			d,
			"    %s",
			attributes_text(attributes_from_named_instance_with_overrides(font, index, overrides[:])),
		)
		// An instance's own builder starts from the default location.
		again := instance_builder_build(font_instance_builder(&instance))
		defer font_destroy(&again)
		dump_instance(t, d, &again)
	}
}

dump_variations :: proc(t: ^testing.T, d: ^Golden_Dump, font: ^Font, variations: []Variation) {
	instance := at_variations(font, variations)
	defer font_destroy(&instance)
	dump_instance(t, d, &instance)
	kept := make([dynamic]Variation, context.temp_allocator)
	it := axes_filter(font_axes(font), variations)
	defer axes_filter_destroy(&it)
	for variation in axes_filter_next(&it) {
		append(&kept, variation)
	}
	golden_line(
		d,
		"    %s %s",
		variations_text(kept[:]),
		attributes_text(attributes_from_variations(font, variations)),
	)
}

dump_instance :: proc(t: ^testing.T, d: ^Golden_Dump, instance: ^Font) {
	b := strings.builder_make(context.temp_allocator)
	for coord, i in font_normalized_coords(instance) {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_int(&b, int(i16(coord)))
	}
	features := font_feature_variations(instance)
	testing.expect_value(t, font_feature_variations(instance), features)
	golden_line(
		d,
		"    coords=[%s] gsub=%s gpos=%s lookups=%v",
		strings.to_string(b),
		opt(features.gsub),
		opt(features.gpos),
		features.has_lookup_variations,
	)
}

// The settings the engine builds an instance for `weight` from; empty where it
// keeps the font. They are temporary.
weight_settings :: proc(font: ^Font, weight: f32, italic: bool) -> []Variation {
	Settings :: struct {
		variations:  [dynamic]Variation,
		non_default: bool,
	}
	apply :: proc(settings: ^Settings, axes: Axes, tag: font_types.Tag, value: f32) -> bool {
		axis, ok := axes_get_by_tag(axes, tag)
		if !ok || !(axis_min_value(&axis) <= axis_max_value(&axis)) {
			return false
		}
		clamped := support.clamp_nan(value, axis_min_value(&axis), axis_max_value(&axis))
		append(&settings.variations, Variation{tag = tag, value = clamped})
		settings.non_default ||= clamped != axis_default_value(&axis)
		return true
	}
	axes := font_axes(font)
	settings := Settings {
		variations = make([dynamic]Variation, context.temp_allocator),
	}
	apply(&settings, axes, WGHT_TAG, weight)
	if italic && !apply(&settings, axes, font_types.Tag{'i', 't', 'a', 'l'}, 1) {
		apply(&settings, axes, font_types.Tag{'s', 'l', 'n', 't'}, -14)
	}
	return settings.variations[:] if settings.non_default else {}
}

check_dump :: proc(t: ^testing.T, name: string, data: []u8) {
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	dump_file(t, &d, data)
	golden_expect(t, fmt.tprintf("model-font-02/%s.model.txt", name), strings.to_string(d.text))
	free_all(context.temp_allocator)
}

@(test)
port__model__font__corpus_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		check_dump(t, entry.name, data)
		delete(data)
	}
	for rel in other_fonts {
		data := read_testdata(t, rel) or_continue
		check_dump(t, rel[strings.last_index_byte(rel, '/') + 1:], data)
		delete(data)
	}
	if data, ok := testkit.read_crate_file(t, "crates/core/engine", "tests/fixtures/bare.cff", context.allocator); ok {
		check_dump(t, "bare.cff", data)
		delete(data)
	}
}

// The axes the engine's tests build, through cjk-vf.otf.
@(test)
port__model__font__patched_axes_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for patched in patched_axes {
		data, ok := testkit.read_crate_file(t, "crates/core/engine", "tests/fixtures/cjk-vf.otf", context.allocator)
		if !ok {
			return
		}
		defer delete(data)
		if patch_axis(t, data, patched) {
			check_dump(t, fmt.tprintf("cjk-vf-%s.otf", patched.name), data)
		}
	}
}

// Fonts whose mutants (`golden_expect_mutants`) are dumped.
@(rodata)
mutant_fonts := [?]string {
	"axis-tables-01/synth-axes-a.ttf",
	"axis-tables-01/synth-axes-c.ttf",
	"axis-tables-01/standin-avar2-checker.ttf",
	"cff-02/cantarell_vf_trimmed.ttf",
	"cff-02/NotoSansJP-Regular.subset.otf",
	"type1-01/fonts/mm-two-axes-closed.pfa",
	"type1-01/fonts/mm-font-info.pfa",
	"crates/core/engine/tests/fixtures/cjk-vf.otf",
	"crates/core/engine/tests/fixtures/bare.cff",
}

// Fonts with a few bytes overwritten, or cut short, read the same way.
@(test)
port__model__font__mutants_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_expect_mutants(t, "model-font-02", mutant_fonts[:], 48, proc(t: ^testing.T, d: ^Golden_Dump, data: []u8) {
		dump_file(t, d, data)
	})
}

// The offset of a table's record in an SFNT font's directory.
record_of :: proc(data: []u8, tag: string) -> int {
	count := int(data[4]) << 8 | int(data[5])
	for i in 0 ..< count {
		at := 12 + 16 * i
		if string(data[at:][:4]) == tag {
			return at
		}
	}
	fmt.panicf("no %s table", tag)
}

// A 16-bit field of a font and the value it takes.
Field :: struct {
	at:    int,
	value: u16,
}

// The attributes of `data` (cjk-vf.otf) with the fields they come from set one
// way after another, and the tables that hold them missing.
dump_attributes :: proc(t: ^testing.T, d: ^Golden_Dump, data: []u8) {
	table :: proc(data: []u8, tag: string) -> int {
		record := record_of(data, tag)
		start := 0
		for byte_ in data[record + 8:][:4] {
			start = start << 8 | int(byte_)
		}
		return start
	}
	line :: proc(t: ^testing.T, d: ^Golden_Dump, data: []u8, label: string, hidden: []string, fields: []Field) {
		patched := slice.clone(data, context.temp_allocator)
		for field in fields {
			patched[field.at] = u8(field.value >> 8)
			patched[field.at + 1] = u8(field.value) // truncating
		}
		for tag in hidden {
			patched[record_of(patched, tag)] = '~'
		}
		font, ok := font_over(patched, 0)
		if !testing.expectf(t, ok, "%s: no font", label) {
			return
		}
		defer font_destroy(&font)
		golden_line(d, "%s %s", label, attributes_text(font_default_attributes(&font)))
	}
	os2, post, head := table(data, "OS/2"), table(data, "post"), table(data, "head")
	for width in ([12]u16{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 0xffff}) {
		line(t, d, data, fmt.tprintf("width %d", width), {}, {{os2 + 6, width}})
	}
	for weight in ([5]u16{0, 1, 400, 1000, 0xffff}) {
		line(t, d, data, fmt.tprintf("weight %d", weight), {}, {{os2 + 4, weight}})
	}
	for selection in ([5]u16{0, 1, 1 << 9, 1 | 1 << 9, 0xffff}) {
		for angle in ([2]u16{0, 0xfff4}) {
			for hidden in ([2][]string{{}, {"post"}}) {
				label := fmt.tprintf("selection %x angle %x hidden %d", selection, angle, len(hidden))
				line(t, d, data, label, hidden, {{os2 + 62, selection}, {post + 4, angle}})
			}
		}
	}
	for style in ([5]u16{0, 1, 2, 3, 0xffff}) {
		line(t, d, data, fmt.tprintf("mac style %x", style), {"OS/2"}, {{head + 44, style}})
	}
	line(t, d, data, "no tables", {"OS/2", "head"}, {})
}

// The attributes and axes of `data` (mm-font-info.pfa) with other names in
// its clear text.
dump_type1_names :: proc(t: ^testing.T, d: ^Golden_Dump, data: []u8) {
	line :: proc(t: ^testing.T, d: ^Golden_Dump, data: []u8, label: string, from, to: string) {
		at := strings.index(string(data), from)
		if !testing.expectf(t, at >= 0, "%s: no %s", label, from) {
			return
		}
		patched := strings.concatenate({string(data[:at]), to, string(data[at + len(from):])}, context.temp_allocator)
		font, ok := font_over(transmute([]u8)patched, 0)
		if !ok {
			golden_line(d, "%s none", label)
			return
		}
		defer font_destroy(&font)
		texts := make([dynamic]string, context.temp_allocator)
		it := axes_iter(font_axes(&font))
		for axis in axes_iter_next(&it) {
			axis := axis
			append(
				&texts,
				fmt.tprintf(
					"%s:%s..%s..%s",
					tag_text(axis_tag(&axis)),
					f32_text(axis_min_value(&axis)),
					f32_text(axis_default_value(&axis)),
					f32_text(axis_max_value(&axis)),
				),
			)
		}
		golden_line(
			d,
			"%s %s %s",
			label,
			attributes_text(font_default_attributes(&font)),
			strings.join(texts[:], " ", context.temp_allocator),
		)
	}
	weights := [?]string {
		"Thin",
		"Hairline",
		"Extra Light",
		"ultra-light",
		"LIGHT",
		"semi_light",
		"DemiLight",
		"Book",
		"Regular",
		"normal",
		"Roman",
		"Medium",
		"Semi_Bold",
		"demi bold",
		"Demi",
		"Bold",
		"ExtraBold",
		"Ultra-Bold",
		"Black",
		"Heavy",
		"Extra_Black",
		"UltraBlack",
		"",
		"-",
		"Boldish",
		"Bol",
		"500",
	}
	for name in weights {
		to := fmt.tprintf("/FontName /Test def /Weight (%s) def", name)
		line(t, d, data, fmt.tprintf("type1 weight (%s)", name), "/FontName /Test def", to)
	}
	for angle in ([4]string{"0", "-12", "7", "-0.4"}) {
		to := fmt.tprintf("/ItalicAngle %s def", angle)
		line(t, d, data, fmt.tprintf("type1 angle %s", angle), "/ItalicAngle -12 def", to)
	}
	for name in ([7]string{"Weight", "Width", "OpticalSize", "Slant", "Italic", "Serif", "weight"}) {
		line(t, d, data, fmt.tprintf("type1 axis %s", name), "[/Weight]", fmt.tprintf("[/%s]", name))
	}
	// Design coordinates past what a 16.16 number holds.
	line(t, d, data, "type1 axis wide", "[[100 0] [900 1]]", "[[-40000 0] [70000 1]]")
}

// Every width class, weight name, italic angle and Mac style a font states.
@(test)
port__model__attribute__attributes_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	variable, variable_ok := testkit.read_crate_file(t, "crates/core/engine", "tests/fixtures/cjk-vf.otf")
	if !variable_ok {
		return
	}
	defer delete(variable)
	type1, type1_ok := read_testdata(t, "type1-01/fonts/mm-font-info.pfa")
	if !type1_ok {
		return
	}
	defer delete(type1)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	dump_attributes(t, &d, variable)
	dump_type1_names(t, &d, type1)
	golden_expect(t, "model-font-02/attributes.txt", strings.to_string(d.text))
}

// A way to set a builder's location: its label, and what applies it given the
// variations that put every axis at its maximum.
Builder_Set :: struct {
	label: string,
	apply: proc(builder: Instance_Builder, maxima: []Variation) -> Instance_Builder,
}

@(rodata)
builder_sets := [?]Builder_Set{{"maxima", proc(builder: Instance_Builder, maxima: []Variation) -> Instance_Builder {
			return instance_builder_variations(builder, maxima)
		}}, {"first maximum", proc(builder: Instance_Builder, maxima: []Variation) -> Instance_Builder {
			return instance_builder_variations(builder, maxima[:1])
		}}, {"no variations", proc(builder: Instance_Builder, _: []Variation) -> Instance_Builder {
			return instance_builder_variations(builder, {})
		}}, {"every coordinate", proc(builder: Instance_Builder, _: []Variation) -> Instance_Builder {
			coords: [8]Normalized_Coord
			slice.fill(coords[:], font_types.f2_dot14_from_f32(-0.5))
			return instance_builder_normalized_coords(builder, coords[:])
		}}, {"one coordinate", proc(builder: Instance_Builder, _: []Variation) -> Instance_Builder {
			return instance_builder_normalized_coords(builder, {font_types.f2_dot14_from_f32(0.75)})
		}}, {"no coordinates", proc(builder: Instance_Builder, _: []Variation) -> Instance_Builder {
			return instance_builder_normalized_coords(builder, {})
		}}, {"named instance", proc(builder: Instance_Builder, _: []Variation) -> Instance_Builder {
			return instance_builder_named_instance(builder, 0)
		}}, {"missing instance", proc(builder: Instance_Builder, _: []Variation) -> Instance_Builder {
			return instance_builder_named_instance(builder, 1000)
		}}}

// Each way to set a builder's location, after each other one.
@(test)
port__model__font__builders_set_twice_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	for rel in ([3]string{"axis-tables-01/synth-axes-a.ttf", "model-varc-01/fonts/material_symbols_subset.ttf", "type1-01/fonts/mm-two-axes-closed.pfa"}) {
		golden_line(&d, "font %s", rel)
		font, ok := open_font(t, rel)
		if !ok {
			return
		}
		defer font_destroy(&font)
		maxima := make([dynamic]Variation, context.temp_allocator)
		it := axes_iter(font_axes(&font))
		for axis in axes_iter_next(&it) {
			axis := axis
			append(&maxima, Variation{tag = axis_tag(&axis), value = axis_max_value(&axis)})
		}
		for first in builder_sets {
			for second in builder_sets {
				golden_line(&d, "  %s, then %s", first.label, second.label)
				builder := first.apply(font_instance_builder(&font), maxima[:])
				instance := instance_builder_build(second.apply(builder, maxima[:]))
				defer font_destroy(&instance)
				dump_instance(t, &d, &instance)
			}
		}
	}
	golden_expect(t, "model-font-02/builder.txt", strings.to_string(d.text))
}
