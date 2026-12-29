package mln_engine

import "mln:support"
import CA "vendor:darwin/QuartzCore"

// How iOS's display links choose their frame rate range, for
// frame_pacer_uikit_darwin.odin and the tests.
when ODIN_TEST || ODIN_PLATFORM_SUBTARGET != .Default {
	// The frame rate range a link asks for without a limit on a screen whose
	// maximum rate is `highest` frames per second.
	//
	// On iPhone, a link left at `CAFrameRateRangeDefault` calls back at 60 Hz
	// even on a 120 Hz screen, so the range prefers the screen's highest rate.
	// Core Animation rejects a range with a nonzero maximum and a zero minimum, so
	// the minimum is half the maximum and at least 60 Hz, clamped to `highest` for
	// lower-rate displays.
	@(private)
	display_link_range_for_rate :: proc(highest: int, default: CA.FrameRateRange) -> CA.FrameRateRange {
		if highest <= 0 {
			return default
		}
		highest_rate := f32(highest)
		minimum := support.min_num(support.max_num(highest_rate / 2.0, 60.0), highest_rate)
		return CA.FrameRateRange{minimum = minimum, maximum = highest_rate, preferred = highest_rate}
	}

	// The link's active limit and unlimited range on iOS, where the
	// screen's maximum rate can change with Low Power Mode, thermal state, or
	// display mode changes.
	@(private)
	Display_Link_Rate_State :: struct {
		limit:       Maybe(Limit),
		unlimited:   CA.FrameRateRange,
		invalidated: bool,
	}

	@(private)
	display_link_rate_state_make :: proc(
		limit: Maybe(Limit),
		unlimited: CA.FrameRateRange,
	) -> Display_Link_Rate_State {
		return {limit = limit, unlimited = unlimited, invalidated = false}
	}

	// Applies `limit`, returning the range to set on the display link.
	@(private)
	display_link_rate_state_set_limit :: proc(
		self: ^Display_Link_Rate_State,
		limit: Maybe(Limit),
	) -> CA.FrameRateRange {
		self.limit = limit
		if limit, ok := limit.?; ok {
			return display_link_limit_range(limit)
		}
		return self.unlimited
	}

	// Updates the range used without a limit, returning it when the
	// display link should apply it now.
	@(private)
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

	@(private)
	display_link_rate_state_invalidate :: proc(self: ^Display_Link_Rate_State) {
		self.invalidated = true
	}
}
