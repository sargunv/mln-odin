#+build darwin
#+test
#+private file
package mln_engine

import "core:testing"
import "mln:support"
import "mln:support/testkit"
import CA "vendor:darwin/QuartzCore"

// How iOS and tvOS would choose a link's frame rate range. Only these tests use
// it.

// The frame rate range a link asks for without a limit on a screen whose
// maximum rate is `highest` frames per second.
//
// On iPhone, a link left at `CAFrameRateRangeDefault` calls back at 60 Hz
// even on a 120 Hz screen, so the range prefers the screen's highest rate.
// Core Animation rejects a range with a nonzero maximum and a zero minimum, so
// the minimum is half the maximum and at least 60 Hz, clamped to `highest` for
// lower-rate displays.
display_link_range_for_rate :: proc(highest: int, default: CA.FrameRateRange) -> CA.FrameRateRange {
	if highest <= 0 {
		return default
	}
	highest_rate := f32(highest)
	minimum := support.min_num(support.max_num(highest_rate / 2.0, 60.0), highest_rate)
	return CA.FrameRateRange{minimum = minimum, maximum = highest_rate, preferred = highest_rate}
}

// The link's active limit and unlimited range on iOS and tvOS, where the
// screen's maximum rate can change with Low Power Mode, thermal state, or
// display mode changes.
Display_Link_Rate_State :: struct {
	limit:       Maybe(Limit),
	unlimited:   CA.FrameRateRange,
	invalidated: bool,
}

display_link_rate_state_make :: proc(limit: Maybe(Limit), unlimited: CA.FrameRateRange) -> Display_Link_Rate_State {
	return {limit = limit, unlimited = unlimited, invalidated = false}
}

// Applies `limit`, returning the range to set on the display link.
display_link_rate_state_set_limit :: proc(self: ^Display_Link_Rate_State, limit: Maybe(Limit)) -> CA.FrameRateRange {
	self.limit = limit
	if limit, ok := limit.?; ok {
		return display_link_limit_range(limit)
	}
	return self.unlimited
}

// Updates the range used without a limit, returning it when the
// display link should apply it now.
display_link_rate_state_set_unlimited :: proc(
	self: ^Display_Link_Rate_State,
	unlimited: CA.FrameRateRange,
) -> Maybe(CA.FrameRateRange) {
	if self.unlimited == unlimited {
		return nil
	}
	self.unlimited = unlimited
	if !self.invalidated && self.limit == nil {
		return unlimited
	}
	return nil
}

display_link_rate_state_invalidate :: proc(self: ^Display_Link_Rate_State) {
	self.invalidated = true
}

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
