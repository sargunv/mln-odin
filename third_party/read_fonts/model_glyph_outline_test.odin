#+test
#+private file
package mln_third_party_read_fonts

// The fonts are under testdata/; testdata/model-outline-01/README.md says
// where.

import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

CANTARELL_VF_TRIMMED :: "cff-02/cantarell_vf_trimmed.ttf"
CUBIC_GLYF :: "model-outline-01/fonts/cubic_glyf.ttf"
MATERIAL_SYMBOLS_SUBSET :: "model-varc-01/fonts/material_symbols_subset.ttf"
NOTO_SERIF_DISPLAY_TRIMMED :: "cff-01/noto-serif-display-trimmed.ttf"
VARC_CJK_6868 :: "model-varc-01/fonts/varc-6868.ttf"
VARC_DELTA_PRECISION :: "model-varc-01/fonts/varc-delta-precision.ttf"
VAZIRMATN_VAR :: "model-font-01/fonts/vazirmatn_var_trimmed.ttf"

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

// A font over `data`, which it borrows. Destroy it with `font_destroy` before
// freeing `data`.
font_over :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (font: Font, ok: bool) {
	font, ok = font_make(source_from_blob(Blob(data)), 0)
	testing.expect(t, ok, "no font", loc = loc)
	return font, ok
}

// A font of testdata and its bytes. Destroy with `test_font_destroy`; borrow
// `font` only once this has its final address.
Test_Font :: struct {
	font: Font, // Owned.
	data: []u8, // Owned.
}

// The font of `testdata/<rel>`.
test_font :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (self: Test_Font, ok: bool) {
	self.data = read_testdata(t, rel, loc) or_return
	self.font, ok = font_over(t, self.data, loc)
	if !ok {
		delete(self.data)
		return {}, false
	}
	return self, true
}

test_font_destroy :: proc(self: ^Test_Font) {
	font_destroy(&self.font)
	delete(self.data)
	self^ = {}
}

// A sink that writes SVG path data. Destroy with `svg_sink_destroy`.
Svg_Sink :: struct {
	path_sink: Path_Sink,
	text:      strings.Builder, // Owned.
}

svg_sink_make :: proc() -> Svg_Sink {
	return Svg_Sink{path_sink = {vtable = &svg_sink_vtable}, text = strings.builder_make()}
}

svg_sink_destroy :: proc(self: ^Svg_Sink) {
	strings.builder_destroy(&self.text)
}

svg_sink_text :: proc(self: ^Svg_Sink) -> string {
	return strings.to_string(self.text)
}

svg_sink_command :: proc(sink: ^Path_Sink, name: string, coords: ..f32) {
	self := container_of(sink, Svg_Sink, "path_sink")
	if strings.builder_len(self.text) != 0 {
		strings.write_byte(&self.text, ' ')
	}
	strings.write_string(&self.text, name)
	for coord, i in coords {
		if i > 0 {
			strings.write_byte(&self.text, i % 2 == 1 ? ',' : ' ')
		}
		support.write_rust_display_f32(&self.text, coord)
	}
}

@(rodata)
svg_sink_vtable := Path_Sink_VTable {
	move_to = proc(sink: ^Path_Sink, x, y: f32) {
		svg_sink_command(sink, "M", x, y)
	},
	line_to = proc(sink: ^Path_Sink, x, y: f32) {
		svg_sink_command(sink, "L", x, y)
	},
	quad_to = proc(sink: ^Path_Sink, cx0, cy0, x, y: f32) {
		svg_sink_command(sink, "Q", cx0, cy0, x, y)
	},
	curve_to = proc(sink: ^Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		svg_sink_command(sink, "C", cx0, cy0, cx1, cy1, x, y)
	},
	close = proc(sink: ^Path_Sink) {
		svg_sink_command(sink, "Z")
	},
}

// ---------------------------------------------------------------------------
// glyph.rs
// ---------------------------------------------------------------------------

// The sources of `order`, in temp memory.
sources_of :: proc(order: Glyph_Source_Order) -> []Glyph_Source {
	sources := make([dynamic]Glyph_Source, context.temp_allocator)
	it := glyph_source_order_iter(order)
	for source in glyph_source_order_iter_next(&it) {
		append(&sources, source)
	}
	return sources[:]
}

expect_sources :: proc(t: ^testing.T, order: Glyph_Source_Order, expected: []Glyph_Source, loc := #caller_location) {
	sources := sources_of(order)
	testing.expectf(t, slice.equal(sources, expected), "expected %v, got %v", expected, sources, loc = loc)
}

// Each source converts to the narrow type of its kind and back, and to
// no other.
@(test)
port__model__glyph__tests__narrow_sources_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	for source in GLYPH_SOURCE_ALL {
		outline, outline_err := outline_source_try_from_glyph_source(source)
		bitmap, bitmap_err := bitmap_source_try_from_glyph_source(source)
		testing.expect_value(t, glyph_source_from_outline_source(outline) if outline_err == nil else source, source)
		testing.expect_value(t, glyph_source_from_bitmap_source(bitmap) if bitmap_err == nil else source, source)
		kinds := int(outline_err == nil) + int(bitmap_err == nil)
		testing.expectf(
			t,
			kinds == int(source != .Colr),
			"%s: expected %d, got %d",
			glyph_source_debug_names[source],
			int(source != .Colr),
			kinds,
		)
	}
}

// The named orders hold the sources their documentation lists.
@(test)
port__model__glyph__tests__named_orders_hold_their_sources :: proc(t: ^testing.T) {
	testkit.begin(t)
	all := GLYPH_SOURCE_ALL
	expect_sources(t, GLYPH_SOURCE_ORDER_ALL, all[:])
	expect_sources(t, GLYPH_SOURCE_ORDER_DEFAULT, {.Sbix, .Cbdt, .Colr, .Varc, .Glyf, .Cff2, .Cff, .Type1})
	expect_sources(t, GLYPH_SOURCE_ORDER_BITMAPS, {.Sbix, .Cbdt, .Ebdt})
	expect_sources(t, GLYPH_SOURCE_ORDER_COLOR_BITMAPS, {.Sbix, .Cbdt})
	expect_sources(t, GLYPH_SOURCE_ORDER_MONO_BITMAPS, {.Ebdt})
	expect_sources(t, GLYPH_SOURCE_ORDER_COLOR, {.Colr})
	expect_sources(t, GLYPH_SOURCE_ORDER_OUTLINES, {.Varc, .Glyf, .Cff2, .Cff, .Type1})
	expect_sources(t, GLYPH_SOURCE_ORDER_BASE_OUTLINES, {.Glyf, .Cff2, .Cff, .Type1})
	testing.expect(t, glyph_source_order_is_empty(GLYPH_SOURCE_ORDER_EMPTY))
	b := strings.builder_make(context.temp_allocator)
	glyph_source_order_debug_format(&b, GLYPH_SOURCE_ORDER_COLOR_BITMAPS)
	testing.expect_value(t, strings.to_string(b), "[Sbix, Cbdt]")
}

@(test)
port__model__glyph__tests__order_keeps_first_position_of_each_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	order := glyph_source_order_make({.Glyf, .Varc, .Glyf, .Cff})
	expect_sources(t, order, {.Glyf, .Varc, .Cff})
	testing.expect(t, glyph_source_order_contains(order, .Cff))
	testing.expect(t, !glyph_source_order_contains(order, .Cff2))
}

@(test)
port__model__glyph__tests__default_order_is_the_harfbuzz_extents_chain :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_sources(t, GLYPH_SOURCE_ORDER_DEFAULT, {.Sbix, .Cbdt, .Colr, .Varc, .Glyf, .Cff2, .Cff, .Type1})
	testing.expect(t, !glyph_source_order_contains(GLYPH_SOURCE_ORDER_DEFAULT, .Ebdt))
}

@(test)
port__model__glyph__tests__empty_order_has_no_sources :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, glyph_source_order_is_empty(GLYPH_SOURCE_ORDER_EMPTY))
	testing.expect_value(t, len(sources_of(GLYPH_SOURCE_ORDER_EMPTY)), 0)
	testing.expect(t, !glyph_source_order_contains(glyph_source_order_make({}), .Glyf))
}

@(test)
port__model__glyph__tests__every_source_round_trips_through_an_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	all := GLYPH_SOURCE_ALL
	order := glyph_source_order_make(all[:])
	expect_sources(t, order, all[:])
}

// The named orders are the constants that `glyph_source_order_make` evaluates
// to.
@(test)
port__model__glyph__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	all := GLYPH_SOURCE_ALL
	testing.expect_value(
		t,
		GLYPH_SOURCE_ORDER_DEFAULT,
		glyph_source_order_make({.Sbix, .Cbdt, .Colr, .Varc, .Glyf, .Cff2, .Cff, .Type1}),
	)
	testing.expect_value(t, GLYPH_SOURCE_ORDER_ALL, glyph_source_order_make(all[:]))
	testing.expect_value(t, GLYPH_SOURCE_ORDER_OUTLINES, glyph_source_order_make({.Varc, .Glyf, .Cff2, .Cff, .Type1}))
	testing.expect_value(t, GLYPH_SOURCE_ORDER_BASE_OUTLINES, glyph_source_order_make({.Glyf, .Cff2, .Cff, .Type1}))
	testing.expect_value(t, GLYPH_SOURCE_ORDER_BITMAPS, glyph_source_order_make({.Sbix, .Cbdt, .Ebdt}))
	testing.expect_value(t, GLYPH_SOURCE_ORDER_COLOR_BITMAPS, glyph_source_order_make({.Sbix, .Cbdt}))
	testing.expect_value(t, GLYPH_SOURCE_ORDER_MONO_BITMAPS, glyph_source_order_make({.Ebdt}))
	testing.expect_value(t, GLYPH_SOURCE_ORDER_COLOR, glyph_source_order_make({.Colr}))
}

// ---------------------------------------------------------------------------
// outline.rs
// ---------------------------------------------------------------------------

@(test)
port__model__glyph__outline__tests__dropout_predicates :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, !dropout_control_is_enabled(.Ignore))
	testing.expect(t, dropout_control_is_enabled(.Simple))
	testing.expect(t, !dropout_control_is_smart(.Simple))
	testing.expect(t, dropout_control_is_smart(.Smart_With_Stubs))
	testing.expect(t, dropout_control_includes_stubs(.Smart_With_Stubs))
	testing.expect(t, !dropout_control_includes_stubs(.Smart))
	testing.expect_value(t, DROPOUT_CONTROL_DEFAULT, Dropout_Control.Simple)
}

// ---------------------------------------------------------------------------
// outline/glyphs.rs
// ---------------------------------------------------------------------------

@(test)
port__model__glyph__outline__glyphs__tests__glyf_font_draws_from_glyf :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, VAZIRMATN_VAR)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	glyphs := font_outline_glyphs(&f.font)
	testing.expect_value(t, outline_glyphs_source(&glyphs), Outline_Source.Glyf)
	testing.expect(t, !outline_glyphs_has_varc(&glyphs))
	glyph, found := outline_glyphs_get(&glyphs, font_types.Glyph_Id(1))
	if !testing.expect(t, found) {
		return
	}
	_, is_glyf := glyph.(Glyf_Glyph)
	testing.expect(t, is_glyf)
	pen := svg_sink_make()
	defer svg_sink_destroy(&pen)
	options: Draw_Options
	metrics, err := outline_glyph_draw(&glyph, &options, Draw_Memory_Scratch{}, &pen.path_sink)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, svg_sink_text(&pen) != "")
	testing.expect(t, metrics.h_advance != nil)
}

@(test)
port__model__glyph__outline__glyphs__tests__unscaled_fixed_and_float_agree_on_a_static_font :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, VAZIRMATN_VAR)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	glyphs := font_outline_glyphs(&f.font)
	it := outline_glyphs_iter(&glyphs)
	for glyph_id, outline in outline_glyphs_iter_next(&it) {
		glyph := outline
		options: Draw_Options
		fixed := make([dynamic]Path_Element)
		defer delete(fixed)
		fixed_sink := dynamic_path_sink_make(&fixed)
		_, fixed_err := outline_glyph_draw(&glyph, &options, Draw_Memory_Scratch{}, &fixed_sink.path_sink)
		testing.expect_value(t, fixed_err, Error.None)
		float := make([dynamic]Path_Element)
		defer delete(float)
		float_sink := dynamic_path_sink_make(&float)
		_, float_err := outline_glyph_draw_with_buffer(&glyph, &options, .Float, nil, &float_sink.path_sink)
		testing.expect_value(t, float_err, Error.None)
		testing.expectf(t, slice.equal(fixed[:], float[:]), "glyph %d: %v != %v", u32(glyph_id), fixed, float)
	}
}

@(test)
port__model__glyph__outline__glyphs__tests__caller_memory_too_small_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, VAZIRMATN_VAR)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	glyphs := font_outline_glyphs(&f.font)
	glyph, found := outline_glyphs_get(&glyphs, font_types.Glyph_Id(1))
	if !testing.expect(t, found) {
		return
	}
	options: Draw_Options
	needed := outline_glyph_required_memory_size(&glyph)
	testing.expect(t, needed > 0)
	small := make([]u8, needed / 2)
	defer delete(small)
	pen := path_null_sink_make()
	_, small_err := outline_glyph_draw(&glyph, &options, small, &pen.path_sink)
	testing.expect_value(t, small_err, Error.Insufficient_Memory)
	enough := make([]u8, needed)
	defer delete(enough)
	_, enough_err := outline_glyph_draw(&glyph, &options, enough, &pen.path_sink)
	testing.expect_value(t, enough_err, Error.None)
}

@(test)
port__model__glyph__outline__glyphs__tests__cff_font_draws_from_cff :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, NOTO_SERIF_DISPLAY_TRIMMED)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	glyphs := font_outline_glyphs(&f.font)
	testing.expect_value(t, outline_glyphs_source(&glyphs), Outline_Source.Cff)
	glyph, found := outline_glyphs_get(&glyphs, font_types.Glyph_Id(1))
	if !testing.expect(t, found) {
		return
	}
	cff, is_cff := &glyph.(Cff_Glyph)
	if !testing.expect(t, is_cff, "expected a charstring") {
		return
	}
	testing.expect_value(t, cff.source, Outline_Source.Cff)
	testing.expect_value(t, outline_glyph_required_memory_size(&glyph), 0)
	pen := svg_sink_make()
	defer svg_sink_destroy(&pen)
	options: Draw_Options
	metrics, err := outline_glyph_draw(&glyph, &options, Draw_Memory_Scratch{}, &pen.path_sink)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, svg_sink_text(&pen) != "")
	// A CFF charstring states its width.
	testing.expect(t, metrics.h_advance != nil)
}

// A standalone CFF font draws from its charstrings as an SFNT font draws
// from its CFF table, and measures the same.
@(test)
port__model__glyph__outline__glyphs__tests__standalone_cff_draws_like_its_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	sfnt, sfnt_ok := test_font(t, NOTO_SERIF_DISPLAY_TRIMMED)
	if !sfnt_ok {
		return
	}
	defer test_font_destroy(&sfnt)
	font_ref, font_ref_err := font_ref_make(sfnt.data)
	testing.expect_value(t, font_ref_err, nil)
	cff, cff_err := table_provider_cff(&font_ref)
	testing.expect_value(t, cff_err, nil)
	raw := cff_offset_data(&cff).bytes
	bare, bare_ok := font_over(t, raw)
	if !bare_ok {
		return
	}
	defer font_destroy(&bare)
	theirs, ours := font_outline_glyphs(&sfnt.font), font_outline_glyphs(&bare)
	testing.expect_value(t, outline_glyphs_source(&ours), Outline_Source.Cff)
	testing.expect(t, outline_glyphs_cff_font(&ours) != nil)
	testing.expect(t, !outline_glyphs_has_varc(&ours))
	testing.expect_value(t, outline_glyphs_len(&ours), outline_glyphs_len(&theirs))
	// An order without CFF finds nothing to draw.
	glyf_only := font_outline_glyphs_with(&bare, glyph_source_order_make({.Glyf}))
	testing.expect(t, outline_glyphs_is_empty(&glyf_only))
	their_metrics, our_metrics := font_glyph_metrics(&sfnt.font), font_glyph_metrics(&bare)
	drawn := 0
	it := outline_glyphs_iter(&theirs)
	for glyph, their_outline in outline_glyphs_iter_next(&it) {
		outline := their_outline
		gid := u32(glyph)
		mine, found := outline_glyphs_get(&ours, glyph)
		if !testing.expectf(t, found, "glyph %d", gid) {
			continue
		}
		testing.expect_value(t, outline_glyph_source(&mine), Outline_Source.Cff)
		for ppem in ([2]Maybe(f32){nil, 16.0}) {
			options := Draw_Options {
				ppem = ppem,
			}
			expected, actual := svg_sink_make(), svg_sink_make()
			defer svg_sink_destroy(&expected)
			defer svg_sink_destroy(&actual)
			want, want_err := outline_glyph_draw(&outline, &options, Draw_Memory_Scratch{}, &expected.path_sink)
			testing.expect_value(t, want_err, Error.None)
			got, got_err := outline_glyph_draw(&mine, &options, Draw_Memory_Scratch{}, &actual.path_sink)
			testing.expect_value(t, got_err, Error.None)
			testing.expectf(
				t,
				svg_sink_text(&actual) == svg_sink_text(&expected),
				"glyph %d at %v: %q != %q",
				gid,
				ppem,
				svg_sink_text(&actual),
				svg_sink_text(&expected),
			)
			testing.expectf(t, got == want, "glyph %d at %v: %v != %v", gid, ppem, got, want)
		}
		my_extents, my_err := outline_glyph_extents(&mine)
		testing.expect_value(t, my_err, Error.None)
		extents, err := outline_glyph_extents(&outline)
		testing.expect_value(t, err, Error.None)
		testing.expectf(t, my_extents == extents, "glyph %d: %v != %v", gid, my_extents, extents)
		our_exact := glyph_metrics_extents_exact(&our_metrics, glyph)
		their_exact := glyph_metrics_extents_exact(&their_metrics, glyph)
		testing.expectf(t, our_exact == their_exact, "glyph %d: %v != %v", gid, our_exact, their_exact)
		drawn += 1
	}
	testing.expect(t, drawn > 0)
}

@(test)
port__model__glyph__outline__glyphs__tests__order_without_the_fonts_format_is_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, VAZIRMATN_VAR)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	glyphs := font_outline_glyphs_with(&f.font, glyph_source_order_make({.Cff}))
	testing.expect(t, outline_glyphs_is_empty(&glyphs))
	testing.expect_value(t, outline_glyphs_len(&glyphs), 0)
	_, found := outline_glyphs_get(&glyphs, font_types.Glyph_Id(1))
	testing.expect(t, !found)
	count := 0
	it := outline_glyphs_iter(&glyphs)
	for _ in outline_glyphs_iter_next(&it) {
		count += 1
	}
	testing.expect_value(t, count, 0)
}

@(test)
port__model__glyph__outline__glyphs__tests__varc_covers_its_glyphs_and_falls_back_to_the_base :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, VARC_CJK_6868)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	glyphs := font_outline_glyphs(&f.font)
	testing.expect(t, outline_glyphs_has_varc(&glyphs))
	testing.expect_value(t, outline_glyphs_source(&glyphs), Outline_Source.Varc)
	testing.expect_value(t, testkit.maybe(outline_glyphs_underlying_source(&glyphs)), Outline_Source.Glyf)
	gid, gid_ok := charmap_map_unicode(font_charmap(&f.font), 0x6868)
	testing.expect(t, gid_ok)
	glyph, found := outline_glyphs_get(&glyphs, gid)
	if testing.expect(t, found) {
		testing.expect_value(t, outline_glyph_source(&glyph), Outline_Source.Varc)
	}
	// Glyph zero is a plain outline.
	zero, zero_found := outline_glyphs_get(&glyphs, font_types.Glyph_Id(0))
	if testing.expect(t, zero_found) {
		testing.expect_value(t, outline_glyph_source(&zero), Outline_Source.Glyf)
	}
	// Without VARC in the order, the composite's base glyph is drawn.
	base_only := font_outline_glyphs_with(&f.font, GLYPH_SOURCE_ORDER_BASE_OUTLINES)
	testing.expect(t, !outline_glyphs_has_varc(&base_only))
	testing.expect_value(t, outline_glyphs_source(&base_only), Outline_Source.Glyf)
	testing.expect_value(t, testkit.maybe(outline_glyphs_underlying_source(&base_only)), Outline_Source.Glyf)
	base, base_found := outline_glyphs_get(&base_only, gid)
	if testing.expect(t, base_found) {
		testing.expect_value(t, outline_glyph_source(&base), Outline_Source.Glyf)
	}
}

@(test)
port__model__glyph__outline__glyphs__tests__varc_draws_in_the_memory_it_was_sized_for :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, VARC_CJK_6868)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	glyphs := font_outline_glyphs(&f.font)
	composites := 0
	it := outline_glyphs_iter(&glyphs)
	for glyph_id, outline in outline_glyphs_iter_next(&it) {
		glyph := outline
		if _, is_varc := glyph.(Outline_Varc_Glyph); !is_varc {
			continue
		}
		composites += 1
		gid := u32(glyph_id)
		needed := outline_glyph_required_memory_size(&glyph)
		testing.expectf(t, needed > 0, "glyph %d", gid)
		options: Draw_Options
		pen := path_null_sink_make()
		enough := make([]u8, needed)
		defer delete(enough)
		_, enough_err := outline_glyph_draw(&glyph, &options, enough, &pen.path_sink)
		testing.expectf(t, enough_err == .None, "glyph %d: %v", gid, enough_err)
		// Half the block is short for the walk or for a leaf, and either
		// is refused rather than drawn into.
		short := make([]u8, needed / 2)
		defer delete(short)
		_, short_err := outline_glyph_draw(&glyph, &options, short, &pen.path_sink)
		testing.expectf(t, short_err == .Insufficient_Memory, "glyph %d", gid)
	}
	testing.expect(t, composites > 0)
}

@(test)
port__model__glyph__outline__glyphs__tests__varc_draws_the_freetype_path_head :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, VARC_CJK_6868)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	gid, gid_ok := charmap_map_unicode(font_charmap(&f.font), 0x6868)
	testing.expect(t, gid_ok)
	glyphs := font_outline_glyphs(&f.font)
	glyph, found := outline_glyphs_get(&glyphs, gid)
	if !testing.expect(t, found) {
		return
	}
	pen := make([dynamic]Path_Element)
	defer delete(pen)
	sink := dynamic_path_sink_make(&pen)
	options: Draw_Options
	_, err := outline_glyph_draw(&glyph, &options, Draw_Memory_Scratch{}, &sink.path_sink)
	testing.expect_value(t, err, Error.None)
	head := make([dynamic]string, context.temp_allocator)
	for el in pen[:min(len(pen), 3)] {
		#partial switch e in el {
		case Path_Element_Move_To:
			append(&head, fmt.tprintf("M%.2f,%.2f", e.x, e.y)) // lint: fmt-verb (no value here is a tie, so every rounding agrees)
		case Path_Element_Quad_To:
			append(&head, fmt.tprintf("Q%.2f,%.2f %.2f,%.2f", e.cx0, e.cy0, e.x, e.y)) // lint: fmt-verb (no value here is a tie, so every rounding agrees)
		case:
			testing.expect(t, false, "unexpected element")
		}
	}
	expected := [?]string{"M454.56,574.77", "Q477.58,585.56 499.80,598.25", "Q522.02,610.95 543.36,625.16"}
	testing.expectf(t, slice.equal(head[:], expected[:]), "%v", head)
}

@(test)
port__model__glyph__outline__glyphs__tests__varc_at_a_location_draws_with_its_deltas :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, VARC_DELTA_PRECISION)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	instance := instance_builder_build(
		instance_builder_normalized_coords(
			font_instance_builder(&f.font),
			{font_types.F2_DOT14_ONE, font_types.F2_DOT14_ZERO},
		),
	)
	defer font_destroy(&instance)
	glyphs := font_outline_glyphs(&instance)
	Case :: struct {
		gid:      u32,
		expected: string,
	}
	cases := [?]Case{{2, "M600,0 L800,0 L600,200 Z"}, {3, "M664,0 L864,0 L664,200 Z"}, {4, "M101,0 L201,0 L101,100 Z"}}
	for c in cases {
		glyph, found := outline_glyphs_get(&glyphs, font_types.Glyph_Id(c.gid))
		if !testing.expectf(t, found, "glyph %d", c.gid) {
			continue
		}
		pen := svg_sink_make()
		defer svg_sink_destroy(&pen)
		options: Draw_Options
		_, err := outline_glyph_draw(&glyph, &options, Draw_Memory_Scratch{}, &pen.path_sink)
		testing.expect_value(t, err, Error.None)
		testing.expectf(
			t,
			svg_sink_text(&pen) == c.expected,
			"glyph %d: %q != %q",
			c.gid,
			svg_sink_text(&pen),
			c.expected,
		)
	}
}

@(test)
port__model__glyph__outline__glyphs__tests__varc_without_a_variation_store_does_not_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes, read_ok := read_testdata(t, VARC_CJK_6868)
	if !read_ok {
		return
	}
	defer delete(bytes)
	varc_off := -1
	{
		font_ref, font_ref_err := font_ref_make(bytes)
		testing.expect_value(t, font_ref_err, nil)
		for rec in table_directory_table_records(&font_ref.table_directory) {
			if table_record_tag(rec) == (font_types.Tag{'V', 'A', 'R', 'C'}) {
				varc_off = int(table_record_offset(rec))
				break
			}
		}
	}
	if !testing.expect(t, varc_off >= 0, "VARC table present") {
		return
	}
	// Null the nullable multi_var_store_offset.
	for &b in bytes[varc_off + 8:varc_off + 12] {
		b = 0
	}
	font, ok := font_over(t, bytes)
	if !ok {
		return
	}
	defer font_destroy(&font)
	gid, gid_ok := charmap_map_unicode(font_charmap(&font), 0x6868)
	testing.expect(t, gid_ok)
	glyphs := font_outline_glyphs(&font)
	glyph, found := outline_glyphs_get(&glyphs, gid)
	if !testing.expect(t, found, "covered VARC glyph") {
		return
	}
	pen := path_null_sink_make()
	// Must complete without panicking (Ok, or a graceful error).
	options: Draw_Options
	_, _ = outline_glyph_draw(&glyph, &options, Draw_Memory_Scratch{}, &pen.path_sink)
}

@(test)
port__model__glyph__outline__glyphs__tests__extents_of_a_glyf_glyph_match_its_header :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, VAZIRMATN_VAR)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	glyf_loca := font_selected_glyf_loca(&f.font)
	if !testing.expect(t, glyf_loca != nil) {
		return
	}
	glyphs := font_outline_glyphs(&f.font)
	checked := 0
	it := outline_glyphs_iter(&glyphs)
	for gid, outline in outline_glyphs_iter_next(&it) {
		glyph := outline
		data, header_err := loca_get_glyf(&glyf_loca.loca, gid, &glyf_loca.glyf)
		testing.expect_value(t, header_err, nil)
		header, has_header := &data.?
		if !has_header || glyph_number_of_contours(header) == 0 {
			continue
		}
		extents, err := outline_glyph_extents(&glyph)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, extents.x_bearing, f32(glyph_x_min(header)))
		testing.expect_value(t, extents.y_bearing, f32(glyph_y_max(header)))
		testing.expect_value(t, extents.width, f32(glyph_x_max(header) - glyph_x_min(header)))
		testing.expect_value(t, extents.height, f32(glyph_y_max(header) - glyph_y_min(header)))
		checked += 1
	}
	testing.expect(t, checked > 0)
}

@(test)
port__model__glyph__outline__glyphs__tests__glyph_past_the_font_is_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, VAZIRMATN_VAR)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	glyphs := font_outline_glyphs(&f.font)
	_, found := outline_glyphs_get(&glyphs, font_types.Glyph_Id(outline_glyphs_len(&glyphs)))
	testing.expect(t, !found)
	testing.expect_value(t, outline_glyphs_len(&glyphs), font_ref_glyph_count(t, f.data))
}

font_ref_glyph_count :: proc(t: ^testing.T, data: []u8) -> u32 {
	font_ref, font_ref_err := font_ref_make(data)
	testing.expect_value(t, font_ref_err, nil)
	maxp, maxp_err := table_provider_maxp(&font_ref)
	testing.expect_value(t, maxp_err, nil)
	return u32(maxp_num_glyphs(&maxp))
}

// ---------------------------------------------------------------------------
// outline/unscaled.rs
// ---------------------------------------------------------------------------

// Records the calls made to a sink, for testing. Destroy with
// `recorded_destroy`.
Recorded :: struct {
	unscaled_outline_sink: Unscaled_Outline_Sink,
	t:                     ^testing.T,
	points:                [dynamic]Recorded_Point, // Owned.
	starts:                [dynamic]int, // Owned.
	open:                  bool,
	ended:                 int,
}

Recorded_Point :: struct {
	x:     i32,
	y:     i32,
	flags: u8,
}

recorded_make :: proc(t: ^testing.T) -> Recorded {
	return Recorded {
		unscaled_outline_sink = {vtable = &recorded_vtable},
		t = t,
		points = make([dynamic]Recorded_Point),
		starts = make([dynamic]int),
	}
}

recorded_destroy :: proc(self: ^Recorded) {
	delete(self.points)
	delete(self.starts)
}

@(rodata)
recorded_vtable := Unscaled_Outline_Sink_VTable {
	start_contour = proc(sink: ^Unscaled_Outline_Sink) {
		self := container_of(sink, Recorded, "unscaled_outline_sink")
		testing.expect(self.t, !self.open, "a contour was started inside another")
		self.open = true
		append(&self.starts, len(self.points))
	},
	point = proc(sink: ^Unscaled_Outline_Sink, x, y: i32, flags: Point_Flags) {
		self := container_of(sink, Recorded, "unscaled_outline_sink")
		testing.expect(self.t, self.open, "a point arrived outside a contour")
		append(&self.points, Recorded_Point{x, y, transmute(u8)flags})
	},
	end_contour = proc(sink: ^Unscaled_Outline_Sink) {
		self := container_of(sink, Recorded, "unscaled_outline_sink")
		testing.expect(self.t, self.open, "a contour ended that never started")
		self.open = false
		self.ended += 1
	},
}

// Draws `glyph_id` of the font `testdata/<rel>` unscaled. Destroy the result
// with `recorded_destroy`, also where `ok` is false.
record :: proc(t: ^testing.T, rel: string, glyph_id: u32) -> (recorded: Recorded, ok: bool) {
	recorded = recorded_make(t)
	f := test_font(t, rel) or_return
	defer test_font_destroy(&f)
	glyphs := font_outline_glyphs(&f.font)
	glyph, found := outline_glyphs_get(&glyphs, font_types.Glyph_Id(glyph_id))
	testing.expect(t, found) or_return
	_, err := outline_glyph_draw_unscaled(&glyph, Draw_Memory_Scratch{}, &recorded.unscaled_outline_sink)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !recorded.open)
	testing.expect_value(t, recorded.ended, len(recorded.starts))
	return recorded, true
}

expect_recorded :: proc(
	t: ^testing.T,
	recorded: ^Recorded,
	points: []Recorded_Point,
	starts: []int,
	loc := #caller_location,
) {
	testing.expectf(t, slice.equal(recorded.points[:], points), "points: %v", recorded.points, loc = loc)
	testing.expectf(t, slice.equal(recorded.starts[:], starts), "starts: %v", recorded.starts, loc = loc)
}

@(test)
port__model__glyph__outline__unscaled__tests__read_glyf_outline :: proc(t: ^testing.T) {
	testkit.begin(t)
	recorded, ok := record(t, MATERIAL_SYMBOLS_SUBSET, 5)
	defer recorded_destroy(&recorded)
	if !ok {
		return
	}
	expected := [?]Recorded_Point {
		// contour 0
		{400, 80, 1},
		{400, 360, 1},
		{320, 360, 1},
		{320, 600, 1},
		{320, 633, 0},
		{367, 680, 0},
		{400, 680, 1},
		{560, 680, 1},
		{593, 680, 0},
		{640, 633, 0},
		{640, 600, 1},
		{640, 360, 1},
		{560, 360, 1},
		{560, 80, 1},
		// contour 1
		{480, 720, 1},
		{447, 720, 0},
		{400, 767, 0},
		{400, 800, 1},
		{400, 833, 0},
		{447, 880, 0},
		{480, 880, 1},
		{513, 880, 0},
		{560, 833, 0},
		{560, 800, 1},
		{560, 767, 0},
		{513, 720, 0},
	}
	expect_recorded(t, &recorded, expected[:], {0, 14})
}

@(test)
port__model__glyph__outline__unscaled__tests__the_advance_comes_with_the_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, MATERIAL_SYMBOLS_SUBSET)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	glyphs := font_outline_glyphs(&f.font)
	glyph, found := outline_glyphs_get(&glyphs, font_types.Glyph_Id(5))
	if !testing.expect(t, found) {
		return
	}
	recorded := recorded_make(t)
	defer recorded_destroy(&recorded)
	metrics, err := outline_glyph_draw_unscaled(&glyph, Draw_Memory_Scratch{}, &recorded.unscaled_outline_sink)
	testing.expect_value(t, err, Error.None)
	glyph_metrics := font_glyph_metrics(&f.font)
	testing.expect_value(t, metrics.h_advance, glyph_metrics_h_advance(&glyph_metrics, font_types.Glyph_Id(5)))
}

@(test)
port__model__glyph__outline__unscaled__tests__read_cubic_glyf_outline :: proc(t: ^testing.T) {
	testkit.begin(t)
	recorded, ok := record(t, CUBIC_GLYF, 2)
	defer recorded_destroy(&recorded)
	if !ok {
		return
	}
	expected := [?]Recorded_Point {
		{278, 710, 1},
		{278, 470, 1},
		{300, 500, 128},
		{800, 500, 128},
		{998, 470, 1},
		{998, 710, 1},
	}
	expect_recorded(t, &recorded, expected[:], {0})
}

@(test)
port__model__glyph__outline__unscaled__tests__read_cff_outline :: proc(t: ^testing.T) {
	testkit.begin(t)
	recorded, ok := record(t, CANTARELL_VF_TRIMMED, 2)
	defer recorded_destroy(&recorded)
	if !ok {
		return
	}
	expected := [?]Recorded_Point {
		// contour 0
		{83, 0, 1},
		{163, 0, 1},
		{163, 482, 1},
		{83, 482, 1},
		// contour 1
		{124, 595, 1},
		{160, 595, 128},
		{181, 616, 128},
		{181, 652, 1},
		{181, 688, 128},
		{160, 709, 128},
		{124, 709, 1},
		{88, 709, 128},
		{67, 688, 128},
		{67, 652, 1},
		{67, 616, 128},
		{88, 595, 128},
	}
	expect_recorded(t, &recorded, expected[:], {0, 4})
}

@(test)
port__model__glyph__outline__unscaled__tests__a_varc_composite_rebuilds_from_its_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, VARC_CJK_6868)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	outlines := font_outline_glyphs(&f.font)
	gid: font_types.Glyph_Id
	found := false
	for i in 0 ..< font_num_glyphs(&f.font) {
		outline := outline_glyphs_get(&outlines, font_types.Glyph_Id(i)) or_continue
		if _, is_varc := outline.(Outline_Varc_Glyph); is_varc {
			gid, found = font_types.Glyph_Id(i), true
			break
		}
	}
	if !testing.expect(t, found) {
		return
	}
	recorded := recorded_make(t)
	defer recorded_destroy(&recorded)
	glyph, glyph_ok := outline_glyphs_get(&outlines, gid)
	if !testing.expect(t, glyph_ok) {
		return
	}
	_, err := outline_glyph_draw_unscaled(&glyph, Draw_Memory_Scratch{}, &recorded.unscaled_outline_sink)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, len(recorded.points) > 2)
	testing.expect(t, len(recorded.starts) > 0 && recorded.starts[0] == 0)
	testing.expect(t, !recorded.open)
}

// A contour that closes with a quad does not repeat its start point.
@(test)
port__model__glyph__outline__unscaled__tests__a_closing_quad_does_not_repeat_the_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	recorded := recorded_make(t)
	defer recorded_destroy(&recorded)
	pen := points_from_path_make(&recorded.unscaled_outline_sink)
	path_sink_move_to(&pen.path_sink, 0.0, 0.0)
	path_sink_line_to(&pen.path_sink, 10.0, 0.0)
	path_sink_quad_to(&pen.path_sink, 10.0, 10.0, 0.0, 0.0)
	path_sink_close(&pen.path_sink)
	points_from_path_close_contour(&pen)
	on := transmute(u8)Point_Flags{.On_Curve}
	off := transmute(u8)Point_Flags{}
	testing.expectf(
		t,
		slice.equal(recorded.points[:], []Recorded_Point{{0, 0, on}, {10, 0, on}, {10, 10, off}}),
		"%v",
		recorded.points,
	)
}

// No contour of a VARC composite, whose glyf components draw as quads,
// repeats its start point.
@(test)
port__model__glyph__outline__unscaled__tests__varc_contours_do_not_repeat_their_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	f, ok := test_font(t, VARC_CJK_6868)
	if !ok {
		return
	}
	defer test_font_destroy(&f)
	outlines := font_outline_glyphs(&f.font)
	contours := 0
	for gid in 0 ..< font_num_glyphs(&f.font) {
		glyph := outline_glyphs_get(&outlines, font_types.Glyph_Id(gid)) or_continue
		if _, is_varc := glyph.(Outline_Varc_Glyph); !is_varc {
			continue
		}
		recorded := recorded_make(t)
		defer recorded_destroy(&recorded)
		_, err := outline_glyph_draw_unscaled(&glyph, Draw_Memory_Scratch{}, &recorded.unscaled_outline_sink)
		testing.expect_value(t, err, Error.None)
		if !testing.expect(t, len(recorded.starts) > 0) {
			continue
		}
		for start, i in recorded.starts {
			end := recorded.starts[i + 1] if i + 1 < len(recorded.starts) else len(recorded.points)
			first, last := recorded.points[start], recorded.points[end - 1]
			testing.expectf(
				t,
				end - start < 2 || [2]i32{first.x, first.y} != [2]i32{last.x, last.y},
				"glyph %d contour at %d",
				gid,
				start,
			)
			contours += 1
		}
	}
	testing.expect(t, contours > 0)
}

// When a contour ends with a line or cubic whose end matches the start
// point, omit the last on curve. This matches FreeType behavior when
// constructing a TrueType style outline from a CFF font.
@(test)
port__model__glyph__outline__unscaled__tests__omit_unnecessary_trailing_oncurves :: proc(t: ^testing.T) {
	testkit.begin(t)
	recorded := recorded_make(t)
	defer recorded_destroy(&recorded)
	pen := points_from_path_make(&recorded.unscaled_outline_sink)
	path_sink_move_to(&pen.path_sink, 0.5, 1.5)
	path_sink_line_to(&pen.path_sink, 1.0, 2.0)
	// matches start, omit last on curve
	path_sink_line_to(&pen.path_sink, 0.5, 1.5)
	path_sink_close(&pen.path_sink)
	path_sink_move_to(&pen.path_sink, 5.0, 6.0)
	path_sink_curve_to(&pen.path_sink, 1.0, 1.0, 2.0, 2.0, 2.0, 3.0)
	// matches start, omit last on curve
	path_sink_curve_to(&pen.path_sink, 1.0, 1.0, 2.0, 2.0, 5.0, 6.0)
	path_sink_close(&pen.path_sink)
	path_sink_move_to(&pen.path_sink, 5.0, 6.0)
	// doesn't match start, keep on curve
	path_sink_curve_to(&pen.path_sink, 1.0, 1.0, 2.0, 2.0, 2.0, 3.0)
	// and an unclosed contour is still ended
	points_from_path_close_contour(&pen)
	on_curves := make([dynamic]bool, context.temp_allocator)
	for point in recorded.points {
		append(&on_curves, .On_Curve in point_flags_from_bits(point.flags))
	}
	expected_on_curves := [?]bool {
		true, // move
		true, // line
		// trailing line omitted
		true, // move
		false, // cubic 1 off curve 1
		false, // cubic 1 off curve 2
		true, // cubic 1 on curve
		false, // cubic 2 off curve 1
		false, // cubic 2 off curve 2
		// trailing on curve omitted
		true, // move
		false, // cubic 1 off curve 1
		false, // cubic 1 off curve 2
		true, // trailing on curve retained
	}
	testing.expectf(t, slice.equal(on_curves[:], expected_on_curves[:]), "%v", on_curves)
	testing.expectf(t, slice.equal(recorded.starts[:], []int{0, 2, 8}), "%v", recorded.starts)
	testing.expect_value(t, recorded.ended, 3)
}

// ---------------------------------------------------------------------------
// The goldens (testdata/model-outline-01/README.md).
// ---------------------------------------------------------------------------

// Fonts under `testdata/`, dumped after the corpus.
@(rodata)
other_fonts := [?]string {
	"glyf-outline-01/standin-glyf-components.ttf",
	"glyf-outline-01/standin-vazirmatn-var.ttf",
	"glyf-outline-01/standin-cousine-hint-subset.ttf",
	"glyf-outline-01/standin-outlines-extended.ttf",
	"glyf-outline-01/standin-outlines-extended-metrics.ttf",
	"axis-tables-01/standin-cff2-vvar.ttf",
	"cff-01/noto-serif-display-trimmed.ttf",
	"cff-02/NotoSansJP-Regular.subset.otf",
	"cff-02/NotoSansJP-VF.subset.otf",
	"cff-02/cantarell_vf_trimmed.ttf",
	"cff-02/material_icons_subset.ttf",
	"cff-02/material_icons_subset_matrix.ttf",
	"type1-01/notoserif-regular.subset.pfa",
	"type1-01/fonts/mm-one-axis.pfa",
	"type1-01/fonts/mm-two-axes.pfa",
	"type1-01/fonts/synth-degenerate-matrix.pfa",
	"varc-01/synth-varc-cjk.ttf",
	"varc-01/synth-varc-edges.ttf",
	"model-font-01/fonts/vazirmatn_var_trimmed.ttf",
	"model-varc-01/fonts/varc-6868.ttf",
	"model-varc-01/fonts/varc-delta-precision.ttf",
	"model-varc-01/fonts/material_symbols_subset.ttf",
	"model-outline-01/fonts/cubic_glyf.ttf",
	"model-outline-01/fonts/synth-cid-twelve-fds.otf",
	"model-outline-01/fonts/synth-cid-twelve-fds.cff",
	"model-outline-01/fonts/synth-cff-and-cff2.otf",
	"model-metrics-01/fonts/synth-varied-metrics.ttf",
}

// Faces dumped from each file.
MAX_FACES :: 8
// Glyphs dumped from the start of each font; the last glyph and the one
// past it are dumped too when the font has more.
MAX_GLYPHS :: 80
// Glyphs whose lines are written out; the rest are folded into an FNV-1a 64
// of their text.
FULL_GLYPHS :: 5

// The normalized coordinates of the locations dumped besides the default. A
// font takes as many as it has axes.
@(rodata)
locations := [2][8]font_types.F2_Dot14 {
	{16384, 16384, 16384, 16384, 16384, 16384, 16384, 16384},
	{-8192, 4096, -11469, 13107, -16384, 1, 9830, -5734},
}

@(test)
port__model__glyph__outline__goldens_match_read_fonts__corpus :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		defer delete(data)
		expect_dump(t, entry.name, data)
	}
}

@(test)
port__model__glyph__outline__goldens_match_read_fonts__other_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for rel in other_fonts {
		data := read_testdata(t, rel) or_continue
		defer delete(data)
		expect_dump(t, rel[strings.last_index_byte(rel, '/') + 1:], data)
	}
	data, ok := testkit.read_crate_file(t, "crates/core/engine", "tests/fixtures/bare.cff", context.allocator)
	if !ok {
		return
	}
	defer delete(data)
	expect_dump(t, "bare.cff", data)
}

expect_dump :: proc(t: ^testing.T, name: string, data: []u8, loc := #caller_location) {
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	dump_file(&d, data)
	golden_expect(t, fmt.tprintf("model-outline-01/%s.outlines.txt", name), strings.to_string(d.text), loc)
}

Dump_Order :: struct {
	name:  string,
	order: Glyph_Source_Order,
}

// The source orders dumped, with the names the dump gives them.
dump_orders :: proc() -> [6]Dump_Order {
	return {
		{"default", GLYPH_SOURCE_ORDER_DEFAULT},
		{"base", GLYPH_SOURCE_ORDER_BASE_OUTLINES},
		{"bitmaps", GLYPH_SOURCE_ORDER_BITMAPS},
		{"cff-first", glyph_source_order_make({.Cff, .Cff2, .Glyf, .Varc})},
		{"varc-only", glyph_source_order_make({.Varc})},
		{"type1-only", glyph_source_order_make({.Type1})},
	}
}

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	golden_line(d, "file len=%d fnv=%016x", len(data), hash.fnv64a(data))
	faces := u32(1)
	if format, ok := format_make(data); ok {
		faces = format_num_fonts(format)
	}
	for index in 0 ..< min(faces, MAX_FACES) {
		font, ok := font_make(source_from_blob(Blob(data)), index)
		if !ok {
			golden_line(d, "face %d none", index)
			continue
		}
		defer font_destroy(&font)
		golden_line(d, "face %d glyphs=%d", index, font_num_glyphs(&font))
		dump_font(d, &font)
		for location in locations {
			coords := location
			instance := instance_builder_build(
				instance_builder_normalized_coords(font_instance_builder(&font), coords[:]),
			)
			defer font_destroy(&instance)
			if len(font_normalized_coords(&instance)) == 0 {
				golden_line(d, "location none")
				continue
			}
			strings.write_string(&d.text, "location")
			for coord in font_normalized_coords(&instance) {
				fmt.sbprintf(&d.text, " %d", i16(coord))
			}
			strings.write_byte(&d.text, '\n')
			dump_font(d, &instance)
		}
	}
}

source_text :: proc(source: Maybe(Outline_Source)) -> string {
	if s, ok := source.?; ok {
		return outline_source_debug_names[s]
	}
	return "none"
}

dump_font :: proc(d: ^Golden_Dump, font: ^Font) {
	for order in dump_orders() {
		outlines := font_outline_glyphs_with(font, order.order)
		golden_line(
			d,
			"order %s source=%s underlying=%s empty=%v len=%d cff_font=%v",
			order.name,
			source_text(outline_glyphs_source(&outlines)),
			source_text(testkit.maybe(outline_glyphs_underlying_source(&outlines))),
			outline_glyphs_is_empty(&outlines),
			outline_glyphs_len(&outlines),
			outline_glyphs_cff_font(&outlines) != nil,
		)
		ids := strings.builder_make()
		defer strings.builder_destroy(&ids)
		count := 0
		it := outline_glyphs_iter(&outlines)
		for glyph, found in outline_glyphs_iter_next(&it) {
			outline := found
			fmt.sbprintf(&ids, "%d=%s ", u32(glyph), outline_source_debug_names[outline_glyph_source(&outline)])
			count += 1
		}
		golden_line(d, "  iter count=%d fnv=%016x", count, hash.fnv64a(ids.buf[:]))
	}
	outlines := font_outline_glyphs(font)
	dump_glyphs(d, "default", &outlines, font_num_glyphs(font))
	if outline_glyphs_source(&outlines) == .Varc {
		base := font_outline_glyphs_with(font, GLYPH_SOURCE_ORDER_BASE_OUTLINES)
		dump_glyphs(d, "base", &base, font_num_glyphs(font))
	}
}

dump_glyphs :: proc(d: ^Golden_Dump, name: string, outlines: ^Outline_Glyphs, num_glyphs: u32) {
	golden_line(d, "glyphs %s", name)
	for gid in 0 ..< min(num_glyphs, MAX_GLYPHS) {
		dump_glyph(d, outlines, gid)
	}
	if num_glyphs > MAX_GLYPHS {
		dump_glyph(d, outlines, num_glyphs - 1)
	}
	dump_glyph(d, outlines, num_glyphs)
}

dump_glyph :: proc(d: ^Golden_Dump, outlines: ^Outline_Glyphs, gid: u32) {
	glyph, ok := outline_glyphs_get(outlines, font_types.Glyph_Id(gid))
	if !ok {
		golden_line(d, "g%d none", gid)
		return
	}
	s := strings.builder_make()
	defer strings.builder_destroy(&s)
	write_glyph_text(&s, &glyph)
	if gid < FULL_GLYPHS {
		golden_line(d, "g%d %s", gid, strings.to_string(s))
	} else {
		golden_line(d, "g%d fnv=%016x", gid, hash.fnv64a(s.buf[:]))
	}
}

// A `Maybe(f32)`: its bits, or `none`.
write_maybe_f32 :: proc(s: ^strings.Builder, x: Maybe(f32)) {
	if value, ok := x.?; ok {
		golden_f32(s, value)
	} else {
		strings.write_string(s, "none")
	}
}

// What a draw returned, then what the sink received.
write_drawn :: proc(s: ^strings.Builder, metrics: Drawn_Metrics, err: Error, sink: ^Golden_Recorder, full: bool) {
	if err == .None {
		strings.write_string(s, "ok h_advance=")
		write_maybe_f32(s, metrics.h_advance)
		strings.write_string(s, " x_bearing=")
		write_maybe_f32(s, metrics.x_bearing)
		fmt.sbprintf(
			s,
			" has_overlaps=%v dropout_control=%s",
			metrics.has_overlaps,
			dropout_control_debug_names[metrics.dropout_control],
		)
	} else {
		strings.write_string(s, "error ")
		error_format(s, err)
	}
	fmt.sbprintf(s, " commands=%d fnv=%016x", sink.commands, hash.fnv64a(sink.text.buf[:]))
	if full {
		strings.write_string(s, strings.to_string(sink.text))
	}
}

// The text of an outline: one line per question, the first following `gN `.
write_glyph_text :: proc(s: ^strings.Builder, glyph: ^Outline_Glyph) {
	memory := outline_glyph_required_memory_size(glyph)
	fmt.sbprintf(
		s,
		"glyph=%d source=%s memory=%d unscaled_memory=%d",
		u32(outline_glyph_glyph(glyph)),
		outline_source_debug_names[outline_glyph_source(glyph)],
		memory,
		outline_glyph_required_memory_size_unscaled(glyph),
	)
	switch &g in glyph {
	case Glyf_Glyph:
		plan := &g.plan
		fmt.sbprintf(
			s,
			" glyf id=%d points=%d contours=%d variations=%v upem=%d",
			u32(g.plan.glyph),
			plan.num_points,
			plan.num_contours,
			plan.applies_variations,
			font_units_per_em(g.context_.font),
		)
	case Cff_Glyph:
		fmt.sbprintf(
			s,
			" cff id=%d subfont=%d coords=%d font_glyphs=%d nominal_width=%d",
			u32(g.glyph),
			u32(g.subfont_index),
			len(g.coords),
			cff_font_num_glyphs(g.cff),
			i32(g.subfont.nominal_width),
		)
	case Type1_Glyph:
		fmt.sbprintf(s, " type1 id=%d font_glyphs=%d", u32(g.glyph), type1_font_num_glyphs(g.font.font))
	case Outline_Varc_Glyph:
		fmt.sbprintf(s, " varc id=%d", u32(g.outline.glyph))
	}
	sink := golden_recorder_make()
	defer golden_recorder_destroy(&sink)
	for ppem in ([3]Maybe(f32){nil, 16.0, 13.37}) {
		for contour_start in ([2]Path_Contour_Start{.Scan_Backward, .Scan_Forward}) {
			options := Draw_Options {
				ppem          = ppem,
				contour_start = contour_start,
			}
			golden_recorder_reset(&sink)
			metrics, err := outline_glyph_draw(glyph, &options, Draw_Memory_Scratch{}, &sink.path_sink)
			full := ppem == nil && contour_start == .Scan_Backward
			strings.write_string(s, "\n  draw ppem=")
			write_maybe_f32(s, ppem)
			strings.write_string(s, " backward " if contour_start == .Scan_Backward else " forward ")
			write_drawn(s, metrics, err, &sink, full)
		}
	}
	// Caller memory: just enough, half of that, and none at all.
	for size in ([3]int{memory, memory / 2, 0}) {
		buffer := make([]u8, size)
		defer delete(buffer)
		options := Draw_Options {
			ppem = 20.0,
		}
		golden_recorder_reset(&sink)
		metrics, err := outline_glyph_draw(glyph, &options, buffer, &sink.path_sink)
		fmt.sbprintf(s, "\n  draw buffer=%d ", size)
		write_drawn(s, metrics, err, &sink, false)
	}
	{
		golden_recorder_reset(&sink)
		metrics, err := outline_glyph_draw_unscaled(glyph, Draw_Memory_Scratch{}, &sink.unscaled_outline_sink)
		strings.write_string(s, "\n  unscaled ")
		write_drawn(s, metrics, err, &sink, true)
	}
	unscaled := outline_glyph_required_memory_size_unscaled(glyph)
	for size in ([2]int{unscaled, unscaled / 2}) {
		buffer := make([]u8, size)
		defer delete(buffer)
		golden_recorder_reset(&sink)
		metrics, err := outline_glyph_draw_unscaled(glyph, buffer, &sink.unscaled_outline_sink)
		fmt.sbprintf(s, "\n  unscaled buffer=%d ", size)
		write_drawn(s, metrics, err, &sink, false)
	}
	extents, extents_err := outline_glyph_extents(glyph)
	if extents_err == .None {
		strings.write_string(s, "\n  extents x_bearing=")
		golden_f32(s, extents.x_bearing)
		strings.write_string(s, " y_bearing=")
		golden_f32(s, extents.y_bearing)
		strings.write_string(s, " width=")
		golden_f32(s, extents.width)
		strings.write_string(s, " height=")
		golden_f32(s, extents.height)
	} else {
		strings.write_string(s, "\n  extents error ")
		error_format(s, extents_err)
	}
}

// Records the commands sent to it, ` ` before each: `M`, `L`, `Q`, `C` with
// their coordinates' bits, `Z`; and for points in font units `[` and `]`
// around a contour of `x,y,flags`.
Golden_Recorder :: struct {
	path_sink:             Path_Sink,
	unscaled_outline_sink: Unscaled_Outline_Sink,
	text:                  strings.Builder, // Owned.
	commands:              int,
}

golden_recorder_make :: proc() -> Golden_Recorder {
	return Golden_Recorder {
		path_sink = {vtable = &golden_recorder_path_vtable},
		unscaled_outline_sink = {vtable = &golden_recorder_unscaled_vtable},
		text = strings.builder_make(),
	}
}

golden_recorder_destroy :: proc(self: ^Golden_Recorder) {
	strings.builder_destroy(&self.text)
}

golden_recorder_reset :: proc(self: ^Golden_Recorder) {
	strings.builder_reset(&self.text)
	self.commands = 0
}

golden_recorder_command :: proc(self: ^Golden_Recorder, name: byte, coords: ..f32) {
	self.commands += 1
	strings.write_byte(&self.text, ' ')
	strings.write_byte(&self.text, name)
	for coord, i in coords {
		if i > 0 {
			strings.write_byte(&self.text, ',')
		}
		golden_f32(&self.text, coord)
	}
}

@(rodata)
golden_recorder_path_vtable := Path_Sink_VTable {
	move_to = proc(sink: ^Path_Sink, x, y: f32) {
		golden_recorder_command(container_of(sink, Golden_Recorder, "path_sink"), 'M', x, y)
	},
	line_to = proc(sink: ^Path_Sink, x, y: f32) {
		golden_recorder_command(container_of(sink, Golden_Recorder, "path_sink"), 'L', x, y)
	},
	quad_to = proc(sink: ^Path_Sink, cx0, cy0, x, y: f32) {
		golden_recorder_command(container_of(sink, Golden_Recorder, "path_sink"), 'Q', cx0, cy0, x, y)
	},
	curve_to = proc(sink: ^Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		golden_recorder_command(container_of(sink, Golden_Recorder, "path_sink"), 'C', cx0, cy0, cx1, cy1, x, y)
	},
	close = proc(sink: ^Path_Sink) {
		golden_recorder_command(container_of(sink, Golden_Recorder, "path_sink"), 'Z')
	},
}

@(rodata)
golden_recorder_unscaled_vtable := Unscaled_Outline_Sink_VTable {
	start_contour = proc(sink: ^Unscaled_Outline_Sink) {
		golden_recorder_command(container_of(sink, Golden_Recorder, "unscaled_outline_sink"), '[')
	},
	point = proc(sink: ^Unscaled_Outline_Sink, x, y: i32, flags: Point_Flags) {
		self := container_of(sink, Golden_Recorder, "unscaled_outline_sink")
		self.commands += 1
		fmt.sbprintf(&self.text, " %d,%d,%d", x, y, transmute(u8)flags)
	},
	end_contour = proc(sink: ^Unscaled_Outline_Sink) {
		golden_recorder_command(container_of(sink, Golden_Recorder, "unscaled_outline_sink"), ']')
	},
}

// Fonts whose mutants (`golden_expect_mutants`) are dumped.
@(rodata)
mutant_fonts := [?]string {
	"model-font-01/fonts/vazirmatn_var_trimmed.ttf",
	"model-outline-01/fonts/cubic_glyf.ttf",
	"glyf-outline-01/standin-glyf-components.ttf",
	"cff-01/noto-serif-display-trimmed.ttf",
	"cff-02/cantarell_vf_trimmed.ttf",
	"cff-02/NotoSansJP-Regular.subset.otf",
	"type1-01/fonts/mm-one-axis.pfa",
	"type1-01/notoserif-regular.subset.pfb",
	"varc-01/synth-varc-edges.ttf",
	"crates/core/engine/tests/fixtures/bare.cff",
}

// Fonts with a few bytes overwritten, or cut short, read the same way.
@(test)
port__model__glyph__outline__mutants_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_expect_mutants(
		t,
		"model-outline-01",
		mutant_fonts[:],
		48,
		proc(t: ^testing.T, d: ^Golden_Dump, data: []u8) {
			dump_file(d, data)
		},
	)
}

// Whether `actual` answers as `expected` does for glyph `gid`.
expect_same_context :: proc(t: ^testing.T, actual, expected: ^Outline_Context, gid: u32, loc := #caller_location) {
	glyph := font_types.Glyph_Id(gid)
	{
		_, a_ok := outline_context_glyph(actual, glyph)
		_, e_ok := outline_context_glyph(expected, glyph)
		testing.expect_value(t, a_ok, e_ok, loc = loc)
	}
	{
		_, a_ok := outline_context_glyph_variation_data(actual, glyph)
		_, e_ok := outline_context_glyph_variation_data(expected, glyph)
		testing.expect_value(t, a_ok, e_ok, loc = loc)
	}
	{
		a, a_ok := outline_context_phantom_point_deltas(actual, glyph)
		e, e_ok := outline_context_phantom_point_deltas(expected, glyph)
		testing.expect_value(t, a_ok, e_ok, loc = loc)
		testing.expect_value(t, a, e, loc = loc)
	}
	{
		a_bearing, a_advance := outline_context_h_metrics(actual, glyph)
		e_bearing, e_advance := outline_context_h_metrics(expected, glyph)
		testing.expect_value(t, [2]i32{a_bearing, a_advance}, [2]i32{e_bearing, e_advance}, loc = loc)
	}
	a_bearing, a_advance, a_vertical := outline_context_v_metrics(actual, glyph)
	e_bearing, e_advance, e_vertical := outline_context_v_metrics(expected, glyph)
	testing.expect_value(t, a_vertical, e_vertical, loc = loc)
	testing.expect_value(t, [2]i32{a_bearing, a_advance}, [2]i32{e_bearing, e_advance}, loc = loc)
	// Only a font without vertical metrics is asked for its line.
	if !e_vertical {
		a_ascender, a_descender := outline_context_h_line_metrics(actual)
		e_ascender, e_descender := outline_context_h_line_metrics(expected)
		testing.expect_value(t, [2]i32{a_ascender, a_descender}, [2]i32{e_ascender, e_descender}, loc = loc)
	}
	testing.expect_value(t, outline_context_has_gvar(actual), outline_context_has_gvar(expected), loc = loc)
	testing.expect_value(t, outline_context_has_hvar(actual), outline_context_has_hvar(expected), loc = loc)
	testing.expect_value(t, outline_context_units_per_em(actual), outline_context_units_per_em(expected), loc = loc)
	testing.expect(t, slice.equal(outline_context_coords(actual), outline_context_coords(expected)), loc = loc)
}

// The three contexts a `glyf` outline of the model loads from read the same
// tables: a font (whose answers the hinters use), what drawing looks up once
// for it, and a font read at a location of its own.
@(test)
port__model__glyph__outline__glyf__contexts_agree :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		rel:      string,
		vertical: bool, // whether the font has vertical metrics
		hvar:     bool,
	}
	for c in ([3]Case{{"model-metrics-01/fonts/synth-varied-metrics.ttf", true, false}, {"model-metrics-01/fonts/synth-varied-ink.ttf", false, false}, {MATERIAL_SYMBOLS_SUBSET, false, true}}) {
		font, ok := test_font(t, c.rel)
		if !ok {
			return
		}
		defer test_font_destroy(&font)
		for location in locations {
			coords := location
			instance := instance_builder_build(
				instance_builder_normalized_coords(font_instance_builder(&font.font), coords[:]),
			)
			defer font_destroy(&instance)
			drawing, has_glyf := glyf_context_make(&instance)
			if !testing.expect(t, has_glyf) {
				return
			}
			of_font := font_outline_context(&instance)
			default, _ := glyf_context_make(&font.font)
			at := font_at_make(default, font_normalized_coords(&instance))
			for gid in 0 ..= font_num_glyphs(&instance) {
				expect_same_context(t, &drawing.outline_context, &of_font.outline_context, gid)
				expect_same_context(t, &at.outline_context, &of_font.outline_context, gid)
			}
			// What the fonts are for: the contexts answer, not agree in silence.
			glyph := font_types.Glyph_Id(1)
			_, varies := outline_context_glyph_variation_data(&of_font.outline_context, glyph)
			testing.expect(t, varies)
			_, _, vertical := outline_context_v_metrics(&of_font.outline_context, glyph)
			testing.expect_value(t, vertical, c.vertical)
			testing.expect_value(t, outline_context_has_hvar(&of_font.outline_context), c.hvar)
			testing.expect(
				t,
				slice.equal(
					outline_context_gvar_scalars(&drawing.outline_context),
					outline_context_gvar_scalars(&of_font.outline_context),
				),
			)
			testing.expect_value(t, len(outline_context_gvar_scalars(&at.outline_context)), 0)
		}
	}
	// The phantom points of a glyph without an outline move too.
	font, ok := test_font(t, "model-metrics-01/fonts/synth-varied-metrics.ttf")
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	coords := locations[0]
	instance := instance_builder_build(
		instance_builder_normalized_coords(font_instance_builder(&font.font), coords[:]),
	)
	defer font_destroy(&instance)
	ctx := font_outline_context(&instance)
	deltas, has_deltas := outline_context_phantom_point_deltas(&ctx.outline_context, font_types.Glyph_Id(0))
	testing.expect(t, has_deltas)
	// Without points of its own, its phantom points take its first four deltas.
	expected := [PHANTOM_POINT_COUNT][2]i32{{-6, 1}, {-1, 6}, {4, 11}, {9, 16}}
	for delta, i in deltas {
		testing.expect_value(t, font_types.fixed_to_i32(delta.x), expected[i].x)
		testing.expect_value(t, font_types.fixed_to_i32(delta.y), expected[i].y)
	}
}
