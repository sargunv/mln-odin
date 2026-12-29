package mln_third_party_skrifa

// Rounding state.

import font_types "mln:third_party/font_types"

// Rounding strategies supported by the interpreter.
@(private)
Round_Mode :: enum u8 {
	// Distances are rounded to the closest grid line.
	//
	// Set by `RTG` instruction.
	Grid,
	// Distances are rounded to the nearest half grid line.
	//
	// Set by `RTHG` instruction.
	Half_Grid,
	// Distances are rounded to the closest half or integer pixel.
	//
	// Set by `RTDG` instruction.
	Double_Grid,
	// Distances are rounded down to the closest integer grid line.
	//
	// Set by `RDTG` instruction.
	Down_To_Grid,
	// Distances are rounded up to the closest integer pixel boundary.
	//
	// Set by `RUTG` instruction.
	Up_To_Grid,
	// Rounding is turned off.
	//
	// Set by `ROFF` instruction.
	Off,
	// Allows fine control over the effects of the round state variable by
	// allowing you to set the values of three components of the round_state:
	// period, phase, and threshold.
	//
	// More formally, maps the domain of 26.6 fixed point numbers into a set
	// of discrete values that are separated by equal distances.
	//
	// Set by `SROUND` instruction.
	Super,
	// Analogous to `Super`. The grid period is sqrt(2)/2 pixels rather than 1
	// pixel. It is useful for measuring at a 45 degree angle with the
	// coordinate axes.
	//
	// Set by `S45ROUND` instruction.
	Super45,
}

// Graphics state that controls rounding.
//
// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#round%20state>
//
// Its initial value is `ROUND_STATE_DEFAULT`.
@(private)
Round_State :: struct {
	mode:      Round_Mode,
	threshold: i32,
	phase:     i32,
	period:    i32,
}

// Rounds to the closest grid line.
@(private)
ROUND_STATE_DEFAULT :: Round_State {
	mode      = .Grid,
	threshold = 0,
	phase     = 0,
	period    = 64,
}

@(private)
round_state_round :: proc(self: Round_State, distance: font_types.F26_Dot6) -> font_types.F26_Dot6 {
	distance := i32(distance)
	round_bias := self.threshold - self.phase
	neg_distance := -distance
	result: i32
	switch self.mode {
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L1958>
	case .Half_Grid:
		result = max(floor(distance) + 32, 0) if distance >= 0 else min(-(floor(neg_distance) + 32), 0)
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L1913>
	case .Grid:
		result = max(round(distance), 0) if distance >= 0 else min(-round(neg_distance), 0)
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2094>
	case .Double_Grid:
		result = max(round_pad(distance, 32), 0) if distance >= 0 else min(-round_pad(neg_distance, 32), 0)
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2005>
	case .Down_To_Grid:
		result = max(floor(distance), 0) if distance >= 0 else min(-floor(neg_distance), 0)
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2049>
	case .Up_To_Grid:
		result = max(ceil(distance), 0) if distance >= 0 else min(-ceil(neg_distance), 0)
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2145>
	case .Super:
		if distance >= 0 {
			val := ((distance + round_bias) & -self.period) + self.phase
			result = self.phase if val < 0 else val
		} else {
			val := -((round_bias - distance) & -self.period) - self.phase
			result = -self.phase if val > 0 else val
		}
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2199>
	case .Super45:
		if distance >= 0 {
			val := round_state_wrapping_div(distance + round_bias, self.period) * self.period + self.phase
			result = self.phase if val < 0 else val
		} else {
			val := -(round_state_wrapping_div(round_bias - distance, self.period) * self.period) - self.phase
			result = -self.phase if val > 0 else val
		}
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L1870>
	case .Off:
		result = distance
	}
	return font_types.F26_Dot6(result)
}

// Divides `a` by `b`, where `min(i32) / -1` is `min(i32)`: the hardware's
// division leaves that undefined.
@(private = "file")
round_state_wrapping_div :: #force_inline proc(a: i32, b: i32) -> i32 {
	if b == -1 {
		return -a
	}
	// The interpreter never sets a period of 0.
	return a / b
}

@(private)
graphics_state_round :: proc(self: ^Graphics_State, distance: font_types.F26_Dot6) -> font_types.F26_Dot6 {
	return round_state_round(self.round_state, distance)
}
