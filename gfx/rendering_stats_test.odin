#+test
#+private file
package mln_gfx

import "core:testing"
import "mln:support/testkit"

// A context that renders for hours makes more draw calls than an `i32`
// counts.
@(test)
rendering_stats__tests__draws_keep_counting_past_i32_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	stats := Rendering_Stats {
		total_draw_calls = 0x7fff_ffff,
	}
	rendering_stats_count_draws(&stats, 2)
	testing.expect_value(t, stats.num_draw_calls, 2)
	testing.expect_value(t, stats.total_draw_calls, 0x8000_0001)
}
