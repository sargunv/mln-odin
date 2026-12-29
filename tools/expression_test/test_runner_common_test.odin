#+test
#+private file
package mln_tools_expression_test

import "core:testing"

import mln_style "mln:style"
import "mln:support/testkit"

// Returns memory from `context.allocator`; free it with
// `mln_style.feature_value_destroy`.
color :: proc(channels: [4]f64) -> mln_style.Feature_Value {
	values := make([dynamic]mln_style.Feature_Value, 0, len(channels))
	for channel in channels {
		append(&values, channel)
	}
	return values
}

@(test)
test_runner_common__tests__color_output_equal_absorbs_f32_rounding_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := color({0.509_169, 0.0, 0.552_985, 0.6})
	defer mln_style.feature_value_destroy(&expected)
	// f32 results that truncate to a different 6th significant digit.
	rounded := color({0.509_168_9, 0.0, 0.552_984_9, 0.600_000_02})
	defer mln_style.feature_value_destroy(&rounded)
	testing.expect(t, !deep_equal(&rounded, &expected))
	testing.expect(t, color_output_equal(&rounded, &expected))
	// One 8-bit step off in a single channel.
	red_off := color({f64(0.509_169) + f64(1.0) / f64(255.0), 0.0, 0.552_985, 0.6})
	defer mln_style.feature_value_destroy(&red_off)
	testing.expect(t, !color_output_equal(&red_off, &expected))
	alpha_off := color({0.509_169, 0.0, 0.552_985, f64(0.6) - f64(1.0) / f64(255.0)})
	defer mln_style.feature_value_destroy(&alpha_off)
	testing.expect(t, !color_output_equal(&alpha_off, &expected))
}
