#+test
#+private file
package mln_gfx

import "core:testing"
import "mln:support/testkit"

@(test)
webgpu__tests__clamp_size_to_limit_scales_proportionally_and_preserves_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, webgpu_clamp_size_to_limit({16384, 8000}, 16384), Size{16384, 8000})
	testing.expect_value(t, webgpu_clamp_size_to_limit({0, 20000}, 16384), Size{0, 20000})
	testing.expect_value(t, webgpu_clamp_size_to_limit({20000, 10000}, 0), Size{20000, 10000})
	testing.expect_value(t, webgpu_clamp_size_to_limit({36000, 8000}, 16384), Size{16384, 3641})
	testing.expect_value(t, webgpu_clamp_size_to_limit({8000, 36000}, 16384), Size{3641, 16384})
	testing.expect_value(t, webgpu_clamp_size_to_limit({100_000, 1}, 4096), Size{4096, 1})
}
