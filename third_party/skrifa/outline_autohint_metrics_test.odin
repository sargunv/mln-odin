#+test
package mln_third_party_skrifa

// The fonts are those of the unpublished `font-test-data` crate, in this
// package's testdata and in read_fonts'.

import "core:os"
import "core:slice"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

@(private)
METRICS_TEST_HEBREW :: "testdata/autohint-topo-09/fonts/notoserifhebrew_autohint_metrics.ttf"
@(private)
METRICS_TEST_TC :: "testdata/autohint-topo-09/fonts/notoseriftc_autohint_metrics.ttf"
@(private)
METRICS_TEST_SHAPING :: "testdata/fonts/notoserif_autohint_shaping.ttf"
@(private)
METRICS_TEST_CANTARELL :: "../read_fonts/testdata/cff-02/cantarell_vf_trimmed.ttf"

// The context and shaper of a font at its default location, which every
// metrics test makes. The parts point at each other: do not move it.
@(private)
Metrics_Test_Font :: struct {
	data:     []u8, // Owned.
	font:     read_fonts.Font, // Owned.
	context_: Font_Context,
	shaper:   Shaper,
}

// Opens the file `rel` of this package. Fails the test and returns false when
// it can't be read. Close the font with `metrics_test_font_close`, whatever
// this returns.
@(private)
metrics_test_font_open :: proc(
	self: ^Metrics_Test_Font,
	t: ^testing.T,
	rel: string,
	mode: Shaper_Mode,
	loc := #caller_location,
) -> bool {
	path := testkit.package_file(rel)
	err: os.Error
	self.data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return false
	}
	ok: bool
	self.font, ok = read_fonts.font_make(read_fonts.source_from_blob(read_fonts.Blob(self.data)), 0)
	if !testing.expect(t, ok, "not a font", loc = loc) {
		return false
	}
	self.context_ = font_context_make(&self.font, read_fonts.font_outline_glyphs(&self.font))
	self.shaper = shaper_make(&self.context_.autohint_context, mode)
	return true
}

@(private)
metrics_test_font_close :: proc(self: ^Metrics_Test_Font) {
	if self.font != {} {
		read_fonts.font_destroy(&self.font)
	}
	delete(self.data)
	self^ = {}
}

@(private = "file")
STYLE_SET_FONT :: METRICS_TEST_HEBREW

// The glyph count of the font's `maxp` table.
@(private = "file")
declared_glyph_count :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (count: u32, ok: bool) {
	font, font_err := read_fonts.font_ref_make(data)
	testing.expect_value(t, font_err, nil, loc = loc) or_return
	maxp, maxp_err := read_fonts.table_provider_maxp(&font)
	testing.expect_value(t, maxp_err, nil, loc = loc) or_return
	return u32(read_fonts.maxp_num_glyphs(&maxp)), true
}

@(test)
port__outline__autohint__metrics__tests__sort_widths :: proc(t: ^testing.T) {
	testkit.begin(t)
	// We use 10 and 20 as thresholds because the computation used
	// is units_per_em / 100
	expect_sorted_widths(t, {1}, 10, {1})
	expect_sorted_widths(t, {1}, 20, {1})
	expect_sorted_widths(t, {60, 20, 40, 35}, 10, {20, 35, 13, 60})
	expect_sorted_widths(t, {60, 20, 40, 35}, 20, {31, 60})
}

@(private = "file")
expect_sorted_widths :: proc(t: ^testing.T, widths: []i32, threshold: i32, expected: []i32, loc := #caller_location) {
	widths2 := make(Unscaled_Widths)
	defer delete(widths2)
	for width in widths {
		append(&widths2, width)
	}
	sort_and_quantize_widths(&widths2, threshold)
	testing.expectf(t, slice.equal(widths2[:], expected), "%v != %v", widths2[:], expected, loc = loc)
}

@(test)
port__outline__autohint__metrics__tests__precomputed_style_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	font: Metrics_Test_Font
	defer metrics_test_font_close(&font)
	if !metrics_test_font_open(&font, t, STYLE_SET_FONT, .Nominal) {
		return
	}
	glyph_count, count_ok := declared_glyph_count(t, font.data)
	if !count_ok {
		return
	}
	style_map := glyph_style_map_make(glyph_count, &font.shaper)
	defer glyph_style_map_destroy(&style_map)
	style_set := unscaled_style_metrics_set_precomputed(&font.context_.autohint_context, .Nominal, &style_map)
	defer unscaled_style_metrics_set_destroy(&style_set)
	set, ok := style_set.([dynamic]Unscaled_Style_Metrics)
	if !testing.expect(t, ok, "we definitely made a precomputed style set") {
		return
	}
	if !testing.expect_value(t, len(set), 3) {
		return
	}
	// This font has Latin, Hebrew and CJK (for unassigned chars) styles
	testing.expect_value(t, style_classes[set[0].class_ix].name, "Latin")
	testing.expect_value(t, style_classes[set[1].class_ix].name, "Hebrew")
	testing.expect_value(t, style_classes[set[2].class_ix].name, "CJKV ideographs")
}

// How often a style set asked a context for its coordinates, which it does
// once for each style it computes.
@(private = "file")
Counted_Context :: struct {
	vtable: Autohint_Context_VTable,
	inner:  ^Autohint_Context_VTable,
	calls:  int,
}

@(private = "file")
counted_context_make :: proc(context_: ^Autohint_Context) -> Counted_Context {
	counted := Counted_Context {
		vtable = context_.vtable^,
		inner  = context_.vtable,
	}
	counted.vtable.coords = proc(self: ^Autohint_Context) -> []font_types.F2_Dot14 {
		counted := container_of(self.vtable, Counted_Context, "vtable")
		counted.calls += 1
		return counted.inner.coords(self)
	}
	return counted
}

// The context, counting into `counted` until the next call.
@(private = "file")
count_context :: proc(context_: ^Autohint_Context, counted: ^Counted_Context) -> ^Autohint_Context {
	context_.vtable = &counted.vtable
	return context_
}

@(test)
port__outline__autohint__metrics__tests__lazy_style_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	font: Metrics_Test_Font
	defer metrics_test_font_close(&font)
	if !metrics_test_font_open(&font, t, STYLE_SET_FONT, .Nominal) {
		return
	}
	glyph_count, count_ok := declared_glyph_count(t, font.data)
	if !count_ok {
		return
	}
	style_map := glyph_style_map_make(glyph_count, &font.shaper)
	defer glyph_style_map_destroy(&style_map)
	style_set := unscaled_style_metrics_set_lazy(&style_map)
	defer unscaled_style_metrics_set_destroy(&style_set)
	// Set starts out all empty
	expect_lazy_set_presence(t, &style_set, {false, false, false})
	// First load a CJK glyph
	metrics2, ok2 := unscaled_style_metrics_set_get(
		&style_set,
		&font.context_.autohint_context,
		.Nominal,
		&style_map,
		font_types.Glyph_Id(0),
	)
	defer unscaled_style_metrics_destroy(&metrics2)
	testing.expect(t, ok2)
	testing.expect_value(t, style_classes[metrics2.class_ix].name, "CJKV ideographs")
	expect_lazy_set_presence(t, &style_set, {false, false, true})
	// Then a Hebrew glyph
	metrics1, ok1 := unscaled_style_metrics_set_get(
		&style_set,
		&font.context_.autohint_context,
		.Nominal,
		&style_map,
		font_types.Glyph_Id(1),
	)
	defer unscaled_style_metrics_destroy(&metrics1)
	testing.expect(t, ok1)
	testing.expect_value(t, style_classes[metrics1.class_ix].name, "Hebrew")
	expect_lazy_set_presence(t, &style_set, {false, true, true})
	// And finally a Latin glyph
	metrics0, ok0 := unscaled_style_metrics_set_get(
		&style_set,
		&font.context_.autohint_context,
		.Nominal,
		&style_map,
		font_types.Glyph_Id(15),
	)
	defer unscaled_style_metrics_destroy(&metrics0)
	testing.expect(t, ok0)
	testing.expect_value(t, style_classes[metrics0.class_ix].name, "Latin")
	expect_lazy_set_presence(t, &style_set, {true, true, true})
}

// Expects the set to have computed the metrics that `expected` is true for.
@(private = "file")
expect_lazy_set_presence :: proc(
	t: ^testing.T,
	style_set: ^Unscaled_Style_Metrics_Set,
	expected: []bool,
	loc := #caller_location,
) {
	set, ok := style_set.(^Unscaled_Style_Metrics_Set_Lazy)
	if !testing.expect(t, ok, "we definitely made a lazy style set", loc = loc) {
		return
	}
	present := make([dynamic]bool, context.temp_allocator)
	for metrics in set.metrics {
		append(&present, metrics != nil)
	}
	testing.expectf(t, slice.equal(present[:], expected), "%v != %v", present[:], expected, loc = loc)
}

@(test)
port__outline__autohint__metrics__tests__pix_round_extremes_do_not_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Just don't panic with overflow
	_ = pix_round(min(i32))
	_ = pix_round(max(i32))
}

// Whether two styles' metrics are equal.
@(private = "file")
unscaled_style_metrics_match :: proc(a, b: ^Unscaled_Style_Metrics) -> bool {
	if a.class_ix != b.class_ix || a.digits_have_same_width != b.digits_have_same_width {
		return false
	}
	for &axis, i in a.axes {
		other := &b.axes[i]
		if axis.dim != other.dim ||
		   axis.width_metrics != other.width_metrics ||
		   !slice.equal(axis.widths[:], other.widths[:]) ||
		   !slice.equal(axis.blues[:], other.blues[:]) {
			return false
		}
	}
	return true
}

// A lazy set returns what a precomputed one does for every glyph, computes once
// per style, however often it is asked, shares its metrics with its other
// owners, and has nothing for a glyph past the map.
@(test)
port__outline__autohint__metrics__lazy_set_matches_precomputed_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	font: Metrics_Test_Font
	defer metrics_test_font_close(&font)
	if !metrics_test_font_open(&font, t, STYLE_SET_FONT, .Best_Effort) {
		return
	}
	context_ := &font.context_.autohint_context
	glyph_count := autohint_context_glyph_count(context_)
	style_map := glyph_style_map_make(glyph_count, &font.shaper)
	defer glyph_style_map_destroy(&style_map)
	precomputed := unscaled_style_metrics_set_precomputed(context_, .Best_Effort, &style_map)
	defer unscaled_style_metrics_set_destroy(&precomputed)
	lazy := unscaled_style_metrics_set_lazy(&style_map)
	shared := lazy.(^Unscaled_Style_Metrics_Set_Lazy)
	if !testing.expect(t, shared != nil) {
		return
	}
	// The set's other owner, which outlives `lazy`.
	other := Unscaled_Style_Metrics_Set(support.arc_clone(shared))
	defer unscaled_style_metrics_set_destroy(&other)
	counted := counted_context_make(context_)
	unused := counted_context_make(context_)
	for _ in 0 ..< 2 {
		for glyph in 0 ..< glyph_count {
			glyph_id := font_types.Glyph_Id(glyph)
			got, got_ok := unscaled_style_metrics_set_get(
				&lazy,
				count_context(context_, &counted),
				.Best_Effort,
				&style_map,
				glyph_id,
			)
			defer unscaled_style_metrics_destroy(&got)
			want, want_ok := unscaled_style_metrics_set_get(
				&precomputed,
				count_context(context_, &unused),
				.Best_Effort,
				&style_map,
				glyph_id,
			)
			defer unscaled_style_metrics_destroy(&want)
			testing.expect(t, got_ok && want_ok)
			testing.expectf(t, unscaled_style_metrics_match(&got, &want), "glyph %d: %v != %v", glyph, got, want)
		}
	}
	testing.expect_value(t, counted.calls, int(style_map.metrics_count))
	testing.expect_value(t, unused.calls, 0)
	for set in ([?]^Unscaled_Style_Metrics_Set{&lazy, &precomputed}) {
		metrics, ok := unscaled_style_metrics_set_get(
			set,
			count_context(context_, &unused),
			.Best_Effort,
			&style_map,
			font_types.Glyph_Id(glyph_count),
		)
		defer unscaled_style_metrics_destroy(&metrics)
		testing.expect(t, !ok)
	}
	unscaled_style_metrics_set_destroy(&lazy)
	expect_lazy_set_presence(t, &other, {true, true, true})
	metrics, ok := unscaled_style_metrics_set_get(
		&other,
		count_context(context_, &unused),
		.Best_Effort,
		&style_map,
		font_types.Glyph_Id(1),
	)
	defer unscaled_style_metrics_destroy(&metrics)
	testing.expect(t, ok)
	testing.expect_value(t, unused.calls, 0)
}

// The largest width is the last one, as the widths are sorted, and an axis
// without widths has none.
@(test)
port__outline__autohint__metrics__max_width_is_the_last_width :: proc(t: ^testing.T) {
	testkit.begin(t)
	axis: Unscaled_Axis_Metrics
	defer unscaled_axis_metrics_destroy(&axis)
	testing.expect_value(t, unscaled_axis_metrics_max_width(&axis), nil)
	axis.widths = slice.clone_to_dynamic([]i32{21, 109})
	testing.expect_value(t, unscaled_axis_metrics_max_width(&axis), 109)
}
