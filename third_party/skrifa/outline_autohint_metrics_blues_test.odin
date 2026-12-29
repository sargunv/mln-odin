#+test
#+private file
package mln_third_party_skrifa

import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

expect_blues :: proc(t: ^testing.T, values, expected: []Unscaled_Blue, loc := #caller_location) {
	testing.expectf(t, slice.equal(values, expected), "%v != %v", values, expected, loc = loc)
}

@(test)
port__outline__autohint__metrics__blues__tests__latin_blues :: proc(t: ^testing.T) {
	testkit.begin(t)
	font: Metrics_Test_Font
	defer metrics_test_font_close(&font)
	if !metrics_test_font_open(&font, t, METRICS_TEST_HEBREW, .Nominal) {
		return
	}
	style := &style_classes[STYLE_CLASS_LATN]
	blues := compute_default_blues(&font.shaper, style)
	defer delete(blues)
	expected := [?]Unscaled_Blue {
		{position = 714, overshoot = 725, ascender = 725, descender = -230, zones = {.Top}},
		{position = 0, overshoot = -10, ascender = 725, descender = -10, zones = {}},
		{position = 760, overshoot = 760, ascender = 770, descender = -240, zones = {.Top}},
		{position = 536, overshoot = 546, ascender = 546, descender = -10, zones = {.Top, .Adjustment}},
		{position = 0, overshoot = -10, ascender = 546, descender = -10, zones = {}},
		{position = -240, overshoot = -240, ascender = 760, descender = -240, zones = {}},
	}
	expect_blues(t, blues[:], expected[:])
}

@(test)
port__outline__autohint__metrics__blues__tests__hebrew_long_blues :: proc(t: ^testing.T) {
	testkit.begin(t)
	font: Metrics_Test_Font
	defer metrics_test_font_close(&font)
	if !metrics_test_font_open(&font, t, METRICS_TEST_HEBREW, .Nominal) {
		return
	}
	// Hebrew triggers "long" blue code path
	style := &style_classes[STYLE_CLASS_HEBR]
	blues := compute_default_blues(&font.shaper, style)
	defer delete(blues)
	testing.expect_value(t, len(blues), 3)
	expected := [?]Unscaled_Blue {
		{position = 592, overshoot = 592, ascender = 647, descender = -240, zones = {.Top}},
		{position = 0, overshoot = -9, ascender = 647, descender = -9, zones = {}},
		{position = -240, overshoot = -240, ascender = 647, descender = -240, zones = {}},
	}
	expect_blues(t, blues[:], expected[:])
}

@(test)
port__outline__autohint__metrics__blues__tests__cjk_blues :: proc(t: ^testing.T) {
	testkit.begin(t)
	font: Metrics_Test_Font
	defer metrics_test_font_close(&font)
	if !metrics_test_font_open(&font, t, METRICS_TEST_TC, .Nominal) {
		return
	}
	style := &style_classes[STYLE_CLASS_HANI]
	blues := compute_cjk_blues(&font.shaper, style)
	defer delete(blues[0])
	defer delete(blues[1])
	expected := [?]Unscaled_Blue {
		{position = 837, overshoot = 824, ascender = 0, descender = 0, zones = {.Top}},
		{position = -78, overshoot = -66, ascender = 0, descender = 0, zones = {}},
	}
	expect_blues(t, blues[1][:], expected[:])
}

@(test)
port__outline__autohint__metrics__blues__tests__c2sc_shaped_blues :: proc(t: ^testing.T) {
	testkit.begin(t)
	font: Metrics_Test_Font
	defer metrics_test_font_close(&font)
	if !metrics_test_font_open(&font, t, METRICS_TEST_SHAPING, .Best_Effort) {
		return
	}
	style := &style_classes[STYLE_CLASS_LATN_C2SC]
	blues := compute_default_blues(&font.shaper, style)
	defer delete(blues)
	// Captured from FreeType with HarfBuzz enabled
	expected := [?]Unscaled_Blue {
		{position = 571, overshoot = 571, ascender = 571, descender = 0, zones = {.Top}},
		{position = 0, overshoot = 0, ascender = 571, descender = 0, zones = {}},
	}
	expect_blues(t, blues[:], expected[:])
}

// Avoid subtraction overflow raised in
// <https://github.com/googlefonts/fontations/issues/1218>
@(test)
port__outline__autohint__metrics__blues__tests__long_segment_len_avoid_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Test font in issue above triggers overflow with
	// first = 22, last = 0, contour_last = 22 (all inclusive).
	// FreeType succeeds on this with suspicious signed
	// arithmetic and we should too with our code that
	// takes the boundary into account
	testing.expect(t, satisfies_min_long_segment_len(22, 0, 22))
}

collect_forward :: proc(items: []i32, start: int) -> []i32 {
	values := make([dynamic]i32, context.temp_allocator)
	it := cycle_forward(items, start)
	for _, val in cycle_forward_next(&it) {
		append(&values, val^)
	}
	return values[:]
}

@(test)
port__outline__autohint__metrics__blues__tests__cycle_iter_forward :: proc(t: ^testing.T) {
	testkit.begin(t)
	items := [?]i32{0, 1, 2, 3, 4, 5, 6, 7}
	from_5 := collect_forward(items[:], 5)
	testing.expectf(t, slice.equal(from_5, []i32{6, 7, 0, 1, 2, 3, 4, 5}), "%v", from_5)
	from_last := collect_forward(items[:], 7)
	testing.expectf(t, slice.equal(from_last, items[:]), "%v", from_last)
	// Don't panic on empty slice
	testing.expect_value(t, len(collect_forward({}, 5)), 0)
}

collect_backward :: proc(items: []i32, start: int) -> []i32 {
	values := make([dynamic]i32, context.temp_allocator)
	it := cycle_backward(items, start)
	for _, val in cycle_backward_next(&it) {
		append(&values, val^)
	}
	return values[:]
}

@(test)
port__outline__autohint__metrics__blues__tests__cycle_iter_backward :: proc(t: ^testing.T) {
	testkit.begin(t)
	items := [?]i32{0, 1, 2, 3, 4, 5, 6, 7}
	from_5 := collect_backward(items[:], 5)
	testing.expectf(t, slice.equal(from_5, []i32{4, 3, 2, 1, 0, 7, 6, 5}), "%v", from_5)
	from_0 := collect_backward(items[:], 0)
	testing.expectf(t, slice.equal(from_0, []i32{7, 6, 5, 4, 3, 2, 1, 0}), "%v", from_0)
	// Don't panic on empty slice
	testing.expect_value(t, len(collect_backward({}, 5)), 0)
}

@(test)
port__outline__autohint__metrics__blues__tests__blue_string_cluster_count_saturates :: proc(t: ^testing.T) {
	testkit.begin(t)
	font: Metrics_Test_Font
	defer metrics_test_font_close(&font)
	if !metrics_test_font_open(&font, t, METRICS_TEST_SHAPING, .Nominal) {
		return
	}
	style_51 := synthetic_default_style(1, BLUE_STRING_MAX_LEN)
	style_70 := synthetic_default_style(1, BLUE_STRING_MAX_LEN + 19)
	blues_51 := compute_default_blues(&font.shaper, &style_51)
	defer delete(blues_51)
	blues_70 := compute_default_blues(&font.shaper, &style_70)
	defer delete(blues_70)
	expect_blues(t, blues_70[:], blues_51[:])
}

@(test)
port__outline__autohint__metrics__blues__tests__blue_count_saturates_at_max_blues :: proc(t: ^testing.T) {
	testkit.begin(t)
	font: Metrics_Test_Font
	defer metrics_test_font_close(&font)
	if !metrics_test_font_open(&font, t, METRICS_TEST_HEBREW, .Nominal) {
		return
	}
	known_good_blues := style_classes[STYLE_CLASS_LATN].script.blues
	repeated := make([dynamic]Script_Class_Blue, 0, BLUES_MAX_BLUES + 4, context.temp_allocator)
	for i in 0 ..< BLUES_MAX_BLUES + 4 {
		append(&repeated, known_good_blues[i % len(known_good_blues)])
	}
	style := synthetic_style_with_blues(repeated[:])
	blues := compute_default_blues(&font.shaper, &style)
	defer delete(blues)
	testing.expect_value(t, len(blues), BLUES_MAX_BLUES)
}

// The class is in temp memory.
synthetic_default_style :: proc(num_blues: int, clusters_per_blue: int) -> Style_Class {
	clusters := make([]string, clusters_per_blue, context.temp_allocator)
	for &cluster in clusters {
		cluster = "o"
	}
	cluster := strings.join(clusters, " ", context.temp_allocator)
	blues := make([dynamic]Script_Class_Blue, 0, num_blues, context.temp_allocator)
	for _ in 0 ..< num_blues {
		append(&blues, Script_Class_Blue{cluster, {.Top}})
	}
	return synthetic_style_with_blues(blues[:])
}

// The class borrows `blues`; its script is in temp memory.
synthetic_style_with_blues :: proc(blues: []Script_Class_Blue) -> Style_Class {
	script := new_clone(
		Script_Class {
			name = "synthetic",
			group = .Default,
			tag = font_types.Tag{'D', 'F', 'L', 'T'},
			hint_top_to_bottom = true,
			std_chars = "o",
			blues = blues,
		},
		context.temp_allocator,
	)
	return Style_Class{name = "synthetic", index = 0, script = script, feature = nil}
}
