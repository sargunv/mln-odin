#+test
#+private file
package mln_backends_gl

import "core:testing"

import mln_gfx "mln:gfx"
import "mln:support/testkit"

@(test)
frame_image__tests__clamp_size_to_limits_scales_proportionally_and_preserves_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	Size :: mln_gfx.Size
	testing.expect_value(t, clamp_size_to_limits({16384, 8000}, 16384, 16384), Size{16384, 8000})
	testing.expect_value(t, clamp_size_to_limits({0, 20000}, 16384, 16384), Size{0, 20000})
	testing.expect_value(t, clamp_size_to_limits({20000, 10000}, 0, 16384), Size{20000, 10000})
	testing.expect_value(t, clamp_size_to_limits({36000, 8000}, 16384, 16384), Size{16384, 3641})
	testing.expect_value(t, clamp_size_to_limits({10000, 8000}, 8192, 4096), Size{5120, 4096})
	testing.expect_value(t, clamp_size_to_limits({100_000, 1}, 4096, 4096), Size{4096, 1})
}
