#+build darwin
#+test
#+private file
package mln_engine

import "core:testing"
import "mln:support/testkit"
import CA "vendor:darwin/QuartzCore"

@(test)
frame_pacer__apple__display_link__tests__range_for_rate_prefers_highest_with_nonzero_minimum :: proc(t: ^testing.T) {
	testkit.begin(t)
	default := CA.FrameRateRangeDefault
	testing.expect_value(t, display_link_range_for_rate(0, default), default)
	testing.expect_value(t, display_link_range_for_rate(-60, default), default)
	testing.expect_value(
		t,
		display_link_range_for_rate(50, default),
		CA.FrameRateRange{minimum = 50.0, maximum = 50.0, preferred = 50.0},
	)
	testing.expect_value(
		t,
		display_link_range_for_rate(60, default),
		CA.FrameRateRange{minimum = 60.0, maximum = 60.0, preferred = 60.0},
	)
	testing.expect_value(
		t,
		display_link_range_for_rate(120, default),
		CA.FrameRateRange{minimum = 60.0, maximum = 120.0, preferred = 120.0},
	)
	testing.expect_value(
		t,
		display_link_range_for_rate(240, default),
		CA.FrameRateRange{minimum = 120.0, maximum = 240.0, preferred = 240.0},
	)
}

@(test)
frame_pacer__apple__display_link__tests__rate_state_applies_unlimited_updates_only_without_a_limit_or_invalidation :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	r60 := CA.FrameRateRange {
		minimum   = 60.0,
		maximum   = 60.0,
		preferred = 60.0,
	}
	r120 := CA.FrameRateRange {
		minimum   = 60.0,
		maximum   = 120.0,
		preferred = 120.0,
	}
	r30 := CA.FrameRateRange {
		minimum   = 30.0,
		maximum   = 30.0,
		preferred = 30.0,
	}

	state := display_link_rate_state_make(nil, r60)
	// Same range is a no-op; a higher ceiling applies immediately.
	testing.expect_value(t, display_link_rate_state_set_unlimited(&state, r60), nil)
	testing.expect_value(t, display_link_rate_state_set_unlimited(&state, r120), r120)

	// While limited, ceiling updates are stored without overriding the limit.
	testing.expect_value(t, display_link_rate_state_set_limit(&state, limit_make(30)), r30)
	testing.expect_value(t, display_link_rate_state_set_unlimited(&state, r60), nil)
	testing.expect_value(t, display_link_rate_state_set_limit(&state, nil), r60)

	// Once invalidated, observer ceiling updates do not touch the link.
	display_link_rate_state_invalidate(&state)
	testing.expect_value(t, display_link_rate_state_set_unlimited(&state, r120), nil)
}
