#+test
#+private file
package mln_third_party_skrifa

import "core:slice"
import "core:testing"
import "mln:support/testkit"
import read_fonts "mln:third_party/read_fonts"

@(test)
port__outline__autohint__metrics__scale__tests__scaled_metrics_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Note: expected values scraped from a FreeType debugging
	// session
	scaled_metrics, ok := make_scaled_metrics(t, METRICS_TEST_HEBREW, STYLE_CLASS_HEBR)
	defer scaled_style_metrics_destroy(&scaled_metrics)
	if !ok {
		return
	}
	// Check scale and deltas
	testing.expect_value(t, scaled_metrics.scale.x_scale, 67109)
	testing.expect_value(t, scaled_metrics.scale.y_scale, 67109)
	testing.expect_value(t, scaled_metrics.scale.x_delta, 0)
	testing.expect_value(t, scaled_metrics.scale.y_delta, 0)
	// Horizontal widths
	h_axis := &scaled_metrics.axes[0]
	expected_h_widths := [?]i32{55}
	// No horizontal blues
	check_axis(t, h_axis, expected_h_widths[:], {})
	// Not extra light
	testing.expect(t, !h_axis.width_metrics.is_extra_light)
	// Vertical widths
	v_axis := &scaled_metrics.axes[1]
	expected_v_widths := [?]i32{22, 112}
	// Vertical blues
	expected_v_blues := [?]Scaled_Blue {
		// ((scaled_pos, fitted_pos), (scaled_shoot, fitted_shoot), flags, is_active)
		{{606, 576}, {606, 576}, {.Top}, true},
		{{0, 0}, {-9, 0}, {}, true},
		{{-246, -256}, {-246, -256}, {}, true},
	}
	check_axis(t, v_axis, expected_v_widths[:], expected_v_blues[:])
	// This one is extra light
	testing.expect(t, v_axis.width_metrics.is_extra_light)
}

@(test)
port__outline__autohint__metrics__scale__tests__cjk_scaled_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Note: expected values scraped from a FreeType debugging
	// session
	scaled_metrics, ok := make_scaled_metrics(t, METRICS_TEST_TC, STYLE_CLASS_HANI)
	defer scaled_style_metrics_destroy(&scaled_metrics)
	if !ok {
		return
	}
	// Check scale and deltas
	testing.expect_value(t, scaled_metrics.scale.x_scale, 67109)
	testing.expect_value(t, scaled_metrics.scale.y_scale, 67109)
	testing.expect_value(t, scaled_metrics.scale.x_delta, 0)
	testing.expect_value(t, scaled_metrics.scale.y_delta, 0)
	// Horizontal widths
	h_axis := &scaled_metrics.axes[0]
	expected_h_widths := [?]i32{0}
	check_axis(t, h_axis, expected_h_widths[:], {})
	// Not extra light
	testing.expect(t, !h_axis.width_metrics.is_extra_light)
	// Vertical widths
	v_axis := &scaled_metrics.axes[1]
	expected_v_widths := [?]i32{0}
	// Vertical blues
	expected_v_blues := [?]Scaled_Blue {
		// ((scaled_pos, fitted_pos), (scaled_shoot, fitted_shoot), flags, is_active)
		{{857, 832}, {844, 832}, {.Top}, true},
		{{-80, -64}, {-68, -64}, {}, true},
	}
	// No horizontal blues
	check_axis(t, v_axis, expected_v_widths[:], expected_v_blues[:])
	// Also not extra light
	testing.expect(t, !v_axis.width_metrics.is_extra_light)
}

// Destroy the result with `scaled_style_metrics_destroy`.
make_scaled_metrics :: proc(
	t: ^testing.T,
	font_rel: string,
	style_class: int,
	loc := #caller_location,
) -> (
	metrics: Scaled_Style_Metrics,
	ok: bool,
) {
	font: Metrics_Test_Font
	defer metrics_test_font_close(&font)
	metrics_test_font_open(&font, t, font_rel, .Nominal, loc) or_return
	class := &style_classes[style_class]
	unscaled_metrics := compute_unscaled_style_metrics(&font.shaper, class, .Jit)
	defer unscaled_style_metrics_destroy(&unscaled_metrics)
	font_ref, font_err := read_fonts.font_ref_make(font.data)
	testing.expect_value(t, font_err, nil, loc = loc) or_return
	head, head_err := read_fonts.table_provider_head(&font_ref)
	testing.expect_value(t, head_err, nil, loc = loc) or_return
	scale := scale_make(
		16,
		i32(read_fonts.head_units_per_em(&head)),
		Style_Normal{},
		target_default(),
		class.script.group,
	)
	return scale_style_metrics(&unscaled_metrics, scale, .Jit), true
}

check_axis :: proc(
	t: ^testing.T,
	axis: ^Scaled_Axis_Metrics,
	expected_widths: []i32,
	expected_blues: []Scaled_Blue,
	loc := #caller_location,
) {
	widths := make([dynamic]i32, context.temp_allocator)
	for width in axis.widths {
		append(&widths, width.scaled)
	}
	testing.expectf(t, slice.equal(widths[:], expected_widths), "%v != %v", widths[:], expected_widths, loc = loc)
	testing.expectf(
		t,
		slice.equal(axis.blues[:], expected_blues),
		"%v != %v",
		axis.blues[:],
		expected_blues,
		loc = loc,
	)
}
