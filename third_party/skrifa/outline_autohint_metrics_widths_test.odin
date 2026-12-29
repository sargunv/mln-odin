#+test
#+private file
package mln_third_party_skrifa

import "core:slice"
import "core:testing"
import "mln:support/testkit"

Expected_Widths :: struct {
	metrics: Width_Metrics,
	widths:  []i32,
}

@(test)
port__outline__autohint__metrics__widths__tests__computed_widths :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Expected data produced by internal routines in FreeType. Scraped
	// from a debugger
	check_widths(
		t,
		METRICS_TEST_HEBREW,
		STYLE_CLASS_HEBR,
		{
			{{edge_distance_threshold = 10, standard_width = 54, is_extra_light = false}, {54}},
			{{edge_distance_threshold = 4, standard_width = 21, is_extra_light = false}, {21, 109}},
		},
	)
}

@(test)
port__outline__autohint__metrics__widths__tests__fallback_widths :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Expected data produced by internal routines in FreeType. Scraped
	// from a debugger
	check_widths(
		t,
		METRICS_TEST_CANTARELL,
		STYLE_CLASS_LATN,
		{
			{{edge_distance_threshold = 4, standard_width = 24, is_extra_light = false}, {}},
			{{edge_distance_threshold = 4, standard_width = 24, is_extra_light = false}, {}},
		},
	)
}

@(test)
port__outline__autohint__metrics__widths__tests__cjk_computed_widths :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Expected data produced by internal routines in FreeType. Scraped
	// from a debugger
	check_widths(
		t,
		METRICS_TEST_TC,
		STYLE_CLASS_HANI,
		{
			{{edge_distance_threshold = 13, standard_width = 65, is_extra_light = false}, {65}},
			{{edge_distance_threshold = 5, standard_width = 29, is_extra_light = false}, {29}},
		},
	)
}

check_widths :: proc(
	t: ^testing.T,
	font_rel: string,
	style_class: int,
	expected: [2]Expected_Widths,
	loc := #caller_location,
) {
	font: Metrics_Test_Font
	defer metrics_test_font_close(&font)
	if !metrics_test_font_open(&font, t, font_rel, .Nominal, loc) {
		return
	}
	script := &style_classes[style_class]
	result := compute_widths(&font.shaper, script, .Jit)
	defer delete(result[0].widths)
	defer delete(result[1].widths)
	hori, vert := result[0], result[1]
	testing.expect_value(t, hori.metrics, expected[0].metrics, loc = loc)
	testing.expectf(
		t,
		slice.equal(hori.widths[:], expected[0].widths),
		"%v != %v",
		hori.widths[:],
		expected[0].widths,
		loc = loc,
	)
	testing.expect_value(t, vert.metrics, expected[1].metrics, loc = loc)
	testing.expectf(
		t,
		slice.equal(vert.widths[:], expected[1].widths),
		"%v != %v",
		vert.widths[:],
		expected[1].widths,
		loc = loc,
	)
}
