package mln_third_party_skrifa

// CFF hinting: the blue zones' construction and capture, stem hints, hint
// maps, hint masks and the command sink that applies them.
//
// The constants, `Hint_Params`, `Blue_Zone` and `Hint_State` are declared in
// `outline_cff_hint.odin`.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

@(private)
hint_state_make :: proc(params: ^Hint_Params, scale: font_types.Fixed) -> Hint_State {
	state := Hint_State {
		scale          = scale,
		blue_scale     = params.blue_scale,
		blue_shift     = params.blue_shift,
		blue_fuzz      = params.blue_fuzz,
		language_group = params.language_group,
		boost          = font_types.FIXED_ZERO,
		darken_y       = font_types.FIXED_ZERO,
	}
	hint_state_build_zones(&state, params)
	return state
}

// The zones in use. The slice borrows `self`: valid until `self` moves or
// changes.
@(private)
hint_state_zones :: proc(self: ^Hint_State) -> []Blue_Zone {
	return self.zones[:self.zone_count]
}

// Initialize zones from the set of blues values.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psblues.c#L66>
@(private = "file")
hint_state_build_zones :: proc(self: ^Hint_State, params: ^Hint_Params) {
	self.do_em_box_hints = false
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psblues.c#L141>
	blue_values := read_fonts.blues_values(&params.blues)
	if self.language_group == 1 && len(blue_values) == 2 {
		if blue_values[0].bottom < ICF_BOTTOM &&
		   blue_values[0].top < ICF_BOTTOM &&
		   blue_values[1].bottom > ICF_TOP &&
		   blue_values[1].top > ICF_TOP {
			// FreeType generates synthetic hints here. We'll do it
			// later when building the hint map.
			self.do_em_box_hints = true
			return
		}
	} else if self.language_group == 1 && len(blue_values) == 0 {
		self.do_em_box_hints = true
		return
	}
	zones: [MAX_BLUE_ZONES]Blue_Zone
	max_zone_height := font_types.FIXED_ZERO
	zone_ix := 0
	// Copy blues and other blues to a combined array of top and bottom zones.
	for blue in blue_values[:min(len(blue_values), HINT_MAX_BLUES)] {
		bottom, top := blue.bottom, blue.top
		zone_height := top - bottom
		if zone_height < font_types.FIXED_ZERO {
			// Reject zones with negative height
			continue
		}
		max_zone_height = max(max_zone_height, zone_height)
		zone := &zones[zone_ix]
		zone.cs_bottom_edge = bottom
		zone.cs_top_edge = top
		if zone_ix == 0 {
			// First blue value is bottom zone
			zone.is_bottom = true
			zone.cs_flat_edge = top
		} else {
			// Remaining blue values are top zones
			zone.is_bottom = false
			// Adjust both edges of top zone upward by twice darkening amount
			zone.cs_top_edge += twice(self.darken_y)
			zone.cs_bottom_edge += twice(self.darken_y)
			zone.cs_flat_edge = zone.cs_bottom_edge
		}
		zone_ix += 1
	}
	other_blues := read_fonts.blues_values(&params.other_blues)
	for blue in other_blues[:min(len(other_blues), MAX_OTHER_BLUES)] {
		bottom, top := blue.bottom, blue.top
		zone_height := top - bottom
		if zone_height < font_types.FIXED_ZERO {
			// Reject zones with negative height
			continue
		}
		max_zone_height = max(max_zone_height, zone_height)
		zone := &zones[zone_ix]
		// All "other" blues are bottom zone
		zone.is_bottom = true
		zone.cs_bottom_edge = bottom
		zone.cs_top_edge = top
		zone.cs_flat_edge = top
		zone_ix += 1
	}
	// Adjust for family blues
	units_per_pixel := font_types.fixed_div(font_types.FIXED_ONE, self.scale)
	family_blues := read_fonts.blues_values(&params.family_blues)
	for &zone in zones[:zone_ix] {
		flat := zone.cs_flat_edge
		min_diff := font_types.FIXED_MAX
		if zone.is_bottom {
			// In a bottom zone, the top edge is the flat edge.
			// Search family other blues for bottom zones. Look for the
			// closest edge that is within the one pixel threshold.
			for blue in read_fonts.blues_values(&params.family_other_blues) {
				family_flat := blue.top
				diff := font_types.fixed_abs(flat - family_flat)
				if diff < min_diff && diff < units_per_pixel {
					zone.cs_flat_edge = family_flat
					min_diff = diff
					if diff == font_types.FIXED_ZERO {
						break
					}
				}
			}
			// Check the first member of family blues, which is a bottom
			// zone
			if len(family_blues) != 0 {
				family_flat := family_blues[0].top
				diff := font_types.fixed_abs(flat - family_flat)
				if diff < min_diff && diff < units_per_pixel {
					zone.cs_flat_edge = family_flat
				}
			}
		} else {
			// In a top zone, the bottom edge is the flat edge.
			// Search family blues for top zones, skipping the first, which
			// is a bottom zone. Look for closest family edge that is
			// within the one pixel threshold.
			for blue, i in family_blues {
				if i < 1 {
					continue
				}
				family_flat := blue.bottom + twice(self.darken_y)
				diff := font_types.fixed_abs(flat - family_flat)
				if diff < min_diff && diff < units_per_pixel {
					zone.cs_flat_edge = family_flat
					min_diff = diff
					if diff == font_types.FIXED_ZERO {
						break
					}
				}
			}
		}
	}
	if max_zone_height > font_types.FIXED_ZERO &&
	   self.blue_scale > font_types.fixed_div(font_types.FIXED_ONE, max_zone_height) {
		// Clamp at maximum scale
		self.blue_scale = font_types.fixed_div(font_types.FIXED_ONE, max_zone_height)
	}
	// Suppress overshoot and boost blue zones at small sizes
	if self.scale < self.blue_scale {
		self.suppress_overshoot = true
		self.boost =
			font_types.fixed_from_f64(0.6) -
			font_types.fixed_mul_div(font_types.fixed_from_f64(0.6), self.scale, self.blue_scale)
		// boost must remain less than 0.5, or baseline could go negative
		self.boost = min(self.boost, font_types.Fixed(0x7FFF))
	}
	if self.darken_y != font_types.FIXED_ZERO {
		self.boost = font_types.FIXED_ZERO
	}
	// Set device space alignment for each zone; apply boost amount before
	// rounding flat edge
	scale := self.scale
	for &zone in zones[:zone_ix] {
		boost := -self.boost if zone.is_bottom else self.boost
		zone.ds_flat_edge = font_types.fixed_round(font_types.fixed_mul(zone.cs_flat_edge, scale) + boost)
	}
	self.zones = zones
	self.zone_count = zone_ix
}

// Check whether a hint is captured by one of the blue zones.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psblues.c#L465>
@(private)
hint_state_capture :: proc(self: ^Hint_State, bottom_edge, top_edge: ^Hint) -> bool {
	// Sums with this value wrap on overflow, as FreeType's do. See
	// <https://github.com/googlefonts/fontations/issues/1193>
	fuzz := self.blue_fuzz
	captured := false
	adjustment := font_types.FIXED_ZERO
	for &zone in hint_state_zones(self) {
		if zone.is_bottom &&
		   hint_is_bottom(bottom_edge) &&
		   (zone.cs_bottom_edge - fuzz) <= bottom_edge.cs_coord &&
		   bottom_edge.cs_coord <= (zone.cs_top_edge + fuzz) {
			// Bottom edge captured by bottom zone.
			if self.suppress_overshoot {
				adjustment = zone.ds_flat_edge
			} else if (zone.cs_top_edge - bottom_edge.cs_coord) >= self.blue_shift {
				// Guarantee minimum of 1 pixel overshoot
				adjustment = min(
					font_types.fixed_round(bottom_edge.ds_coord),
					zone.ds_flat_edge - font_types.FIXED_ONE,
				)
			} else {
				adjustment = font_types.fixed_round(bottom_edge.ds_coord)
			}
			adjustment -= bottom_edge.ds_coord
			captured = true
			break
		}
		if !zone.is_bottom &&
		   hint_is_top(top_edge) &&
		   (zone.cs_bottom_edge - fuzz) <= top_edge.cs_coord &&
		   top_edge.cs_coord <= (zone.cs_top_edge + fuzz) {
			// Top edge captured by top zone.
			if self.suppress_overshoot {
				adjustment = zone.ds_flat_edge
			} else if (top_edge.cs_coord - zone.cs_bottom_edge) >= self.blue_shift {
				// Guarantee minimum of 1 pixel overshoot
				adjustment = max(font_types.fixed_round(top_edge.ds_coord), zone.ds_flat_edge + font_types.FIXED_ONE)
			} else {
				adjustment = font_types.fixed_round(top_edge.ds_coord)
			}
			adjustment -= top_edge.ds_coord
			captured = true
			break
		}
	}
	if captured {
		// Move both edges and mark them as "locked"
		if hint_is_valid(bottom_edge) {
			bottom_edge.ds_coord += adjustment
			hint_lock(bottom_edge)
		}
		if hint_is_valid(top_edge) {
			top_edge.ds_coord += adjustment
			hint_lock(top_edge)
		}
	}
	return captured
}

// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/pshints.h#L85>
@(private)
Stem_Hint :: struct {
	// If true, device space position is valid
	is_used: bool,
	// Character space position
	min:     font_types.Fixed,
	max:     font_types.Fixed,
	// Device space position after first use
	ds_min:  font_types.Fixed,
	ds_max:  font_types.Fixed,
}

@(private)
Hint_Flag :: enum u8 {
	Ghost_Bottom,
	Ghost_Top,
	Pair_Bottom,
	Pair_Top,
	Locked,
	Synthetic,
}

@(private)
Hint_Flags :: distinct bit_set[Hint_Flag;u8]

// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psblues.h#L118>
@(private)
Hint :: struct {
	flags:    Hint_Flags,
	// Index in original stem hint array (if not synthetic)
	index:    u8,
	cs_coord: font_types.Fixed,
	ds_coord: font_types.Fixed,
	scale:    font_types.Fixed,
}

@(private = "file")
hint_is_valid :: proc(self: ^Hint) -> bool {
	return self.flags != {}
}

@(private = "file")
hint_is_bottom :: proc(self: ^Hint) -> bool {
	return self.flags & {.Ghost_Bottom, .Pair_Bottom} != {}
}

@(private = "file")
hint_is_top :: proc(self: ^Hint) -> bool {
	return self.flags & {.Ghost_Top, .Pair_Top} != {}
}

@(private = "file")
hint_is_pair :: proc(self: ^Hint) -> bool {
	return self.flags & {.Pair_Bottom, .Pair_Top} != {}
}

@(private = "file")
hint_is_pair_top :: proc(self: ^Hint) -> bool {
	return .Pair_Top in self.flags
}

@(private)
hint_is_locked :: proc(self: ^Hint) -> bool {
	return .Locked in self.flags
}

@(private = "file")
hint_is_synthetic :: proc(self: ^Hint) -> bool {
	return .Synthetic in self.flags
}

@(private = "file")
hint_lock :: proc(self: ^Hint) {
	self.flags |= {.Locked}
}

// Hint initialization from an incoming stem hint.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/pshints.c#L89>
@(private = "file")
hint_setup :: proc(
	self: ^Hint,
	stem: ^Stem_Hint,
	index: u8,
	origin: font_types.Fixed,
	scale: font_types.Fixed,
	darken_y: font_types.Fixed,
	is_bottom: bool,
) {
	// "Ghost hints" are used to align a single edge rather than a
	// stem-- think the top and bottom edges of an uppercase
	// sans-serif I.
	// These are encoded internally with stem hints of width -21
	// and -20 for bottom and top hints, respectively.
	GHOST_BOTTOM_WIDTH :: font_types.Fixed(-21 << 16)
	GHOST_TOP_WIDTH :: font_types.Fixed(-20 << 16)
	width := stem.max - stem.min
	if width == GHOST_BOTTOM_WIDTH {
		if is_bottom {
			self.cs_coord = stem.max
			self.flags = {.Ghost_Bottom}
		} else {
			self.flags = {}
		}
	} else if width == GHOST_TOP_WIDTH {
		if !is_bottom {
			self.cs_coord = stem.min
			self.flags = {.Ghost_Top}
		} else {
			self.flags = {}
		}
	} else if width < font_types.FIXED_ZERO {
		// If width < 0, this is an inverted pair. We follow FreeType and
		// swap the coordinates
		if is_bottom {
			self.cs_coord = stem.max
			self.flags = {.Pair_Bottom}
		} else {
			self.cs_coord = stem.min
			self.flags = {.Pair_Top}
		}
	} else {
		// This is a normal pair
		if is_bottom {
			self.cs_coord = stem.min
			self.flags = {.Pair_Bottom}
		} else {
			self.cs_coord = stem.max
			self.flags = {.Pair_Top}
		}
	}
	if hint_is_top(self) {
		// For top hints, adjust character space position up by twice the
		// darkening amount
		self.cs_coord += twice(darken_y)
	}
	self.cs_coord += origin
	self.scale = scale
	self.index = index
	// If original stem hint was used, copy the position
	if self.flags != {} && stem.is_used {
		self.ds_coord = stem.ds_max if hint_is_top(self) else stem.ds_min
		hint_lock(self)
	} else {
		self.ds_coord = font_types.fixed_mul(self.cs_coord, scale)
	}
}

// Collection of adjusted hint edges.
//
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/pshints.h#L126>
@(private)
Hint_Map :: struct {
	edges:    [MAX_HINTS]Hint,
	len:      int,
	is_valid: bool,
	scale:    font_types.Fixed,
}

@(private = "file")
hint_map_clear :: proc(self: ^Hint_Map) {
	self.len = 0
	self.is_valid = false
}

// Transform character space coordinate to device space.
//
// Based on <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/pshints.c#L331>
@(private)
hint_map_transform :: proc(self: ^Hint_Map, coord: font_types.Fixed) -> font_types.Fixed {
	if self.len == 0 {
		return font_types.fixed_mul(coord, self.scale)
	}
	limit := self.len - 1
	i := 0
	for i < limit && coord >= self.edges[i + 1].cs_coord {
		i += 1
	}
	for i > 0 && coord < self.edges[i].cs_coord {
		i -= 1
	}
	first_edge := &self.edges[0]
	if i == 0 && coord < first_edge.cs_coord {
		// Special case for points below first edge: use uniform scale
		return font_types.fixed_mul(coord - first_edge.cs_coord, self.scale) + first_edge.ds_coord
	}
	// Use highest edge where cs_coord >= edge.cs_coord
	edge := &self.edges[i]
	return font_types.fixed_mul(coord - edge.cs_coord, edge.scale) + edge.ds_coord
}

// Insert hint edges into map, sorted by character space coordinate. `initial`
// may be nil.
//
// Based on <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/pshints.c#L606>
@(private = "file")
hint_map_insert :: proc(self: ^Hint_Map, bottom, top: ^Hint, initial: ^Hint_Map) {
	// If one edge is invalid, insert only the other
	is_pair := hint_is_valid(bottom) && hint_is_valid(top)
	first_edge := bottom^ if hint_is_valid(bottom) else top^
	second_edge := top^
	if is_pair && top.cs_coord < bottom.cs_coord {
		// Paired edges must be in proper order. FT just ignores the hint.
		return
	}
	edge_count := 2 if is_pair else 1
	if self.len + edge_count > MAX_HINTS {
		// Won't fit. Again, ignore.
		return
	}
	// Find insertion index that keeps the edge list sorted
	insert_ix := 0
	for insert_ix < self.len && self.edges[insert_ix].cs_coord < first_edge.cs_coord {
		insert_ix += 1
	}
	// Discard hints that overlap in character space
	if insert_ix < self.len {
		current := &self.edges[insert_ix]
		// Existing edge is the same
		// Pair straddles the next edge
		// Inserting between paired edges
		if current.cs_coord == first_edge.cs_coord ||
		   (is_pair && current.cs_coord <= second_edge.cs_coord) ||
		   hint_is_pair_top(current) {
			return
		}
	}
	// Recompute device space locations using initial hint map
	if !hint_is_locked(&first_edge) && initial != nil {
		if is_pair {
			// Preserve stem width: position center of stem with
			// initial hint map and two edges with nominal scale
			// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/psaux/pshints.c#L693>
			mid := hint_map_transform(initial, midpoint(first_edge.cs_coord, second_edge.cs_coord))
			half_width := font_types.fixed_mul(half(second_edge.cs_coord - first_edge.cs_coord), self.scale)
			first_edge.ds_coord = mid - half_width
			second_edge.ds_coord = mid + half_width
		} else {
			first_edge.ds_coord = hint_map_transform(initial, first_edge.cs_coord)
		}
	}
	// Now discard hints that overlap in device space:
	if insert_ix > 0 && first_edge.ds_coord < self.edges[insert_ix - 1].ds_coord {
		// Inserting after an existing edge
		return
	}
	if insert_ix < self.len &&
	   ((is_pair && second_edge.ds_coord > self.edges[insert_ix].ds_coord) ||
			   first_edge.ds_coord > self.edges[insert_ix].ds_coord) {
		// Inserting before an existing edge
		return
	}
	// If we're inserting in the middle, make room in the edge array
	if insert_ix != self.len {
		src_index := self.len - 1
		dst_index := self.len + edge_count - 1
		for {
			self.edges[dst_index] = self.edges[src_index]
			if src_index == insert_ix {
				break
			}
			src_index -= 1
			dst_index -= 1
		}
	}
	self.edges[insert_ix] = first_edge
	if is_pair {
		self.edges[insert_ix + 1] = second_edge
	}
	self.len += edge_count
}

// An edge of `hint_map_adjust`'s second pass: its index and desired adjustment.
@(private = "file")
Hint_Map_Adjust_Saved :: struct {
	index:      int,
	adjustment: font_types.Fixed,
}

// Adjust hint pairs so that one of the two edges is on a pixel boundary.
//
// Based on <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/pshints.c#L396>
@(private = "file")
hint_map_adjust :: proc(self: ^Hint_Map) {
	saved: [MAX_HINTS]Hint_Map_Adjust_Saved
	saved_count := 0
	i := 0
	// From FT with adjustments for variable names:
	// "First pass is bottom-up (font hint order) without look-ahead.
	// Locked edges are already adjusted.
	// Unlocked edges begin with ds_coord from `initial_map'.
	// Save edges that are not optimally adjusted in `saved' array,
	// and process them in second pass."
	limit := self.len
	for i < limit {
		is_pair := hint_is_pair(&self.edges[i])
		j := i + 1 if is_pair else i
		if !hint_is_locked(&self.edges[i]) {
			// We can adjust hint edges that are not locked
			frac_down := font_types.fixed_fract(self.edges[i].ds_coord)
			frac_up := font_types.fixed_fract(self.edges[j].ds_coord)
			// There are four possibilities. We compute them all.
			// (moves down are negative)
			down_move_down := font_types.FIXED_ZERO - frac_down
			up_move_down := font_types.FIXED_ZERO - frac_up
			down_move_up := font_types.FIXED_ZERO
			if frac_down != font_types.FIXED_ZERO {
				down_move_up = font_types.FIXED_ONE - frac_down
			}
			up_move_up := font_types.FIXED_ZERO
			if frac_up != font_types.FIXED_ZERO {
				up_move_up = font_types.FIXED_ONE - frac_up
			}
			// Smallest move up
			move_up := min(down_move_up, up_move_up)
			// Smallest move down
			move_down := max(down_move_down, up_move_down)
			save_edge := false
			adjustment: font_types.Fixed
			// Check for room to move up:
			// 1. We're at the top of the array, or
			// 2. The next edge is at or above the proposed move up
			if j >= self.len - 1 || self.edges[j + 1].ds_coord >= (self.edges[j].ds_coord + move_up + MIN_COUNTER) {
				// Also check for room to move down...
				if i == 0 || self.edges[i - 1].ds_coord <= (self.edges[i].ds_coord + move_down - MIN_COUNTER) {
					// .. and move the smallest distance
					adjustment = move_down if -move_down < move_up else move_up
				} else {
					adjustment = move_up
				}
			} else if i == 0 || self.edges[i - 1].ds_coord <= (self.edges[i].ds_coord + move_down - MIN_COUNTER) {
				// We can move down
				adjustment = move_down
				// True if the move is not optimum
				save_edge = move_up < -move_down
			} else {
				// We can't move either way without overlapping
				adjustment = font_types.FIXED_ZERO
				save_edge = true
			}
			// Capture non-optimal adjustments and save them for a second
			// pass. This is only possible if the edge above is unlocked
			// and can be moved.
			if save_edge && j < self.len - 1 && !hint_is_locked(&self.edges[j + 1]) {
				// (index, desired adjustment)
				saved[saved_count] = {j, move_up - adjustment}
				saved_count += 1
			}
			// Apply the adjustment
			self.edges[i].ds_coord += adjustment
			if is_pair {
				self.edges[j].ds_coord += adjustment
			}
		}
		// Compute the new edge scale
		if i > 0 && self.edges[i].cs_coord != self.edges[i - 1].cs_coord {
			a := self.edges[i]
			b := self.edges[i - 1]
			self.edges[i - 1].scale = font_types.fixed_div(a.ds_coord - b.ds_coord, a.cs_coord - b.cs_coord)
		}
		if is_pair {
			if self.edges[j].cs_coord != self.edges[j - 1].cs_coord {
				a := self.edges[j]
				b := self.edges[j - 1]
				self.edges[j - 1].scale = font_types.fixed_div(a.ds_coord - b.ds_coord, a.cs_coord - b.cs_coord)
			}
			i += 1
		}
		i += 1
	}
	// Second pass tries to move non-optimal edges up if the first
	// pass created room
	#reverse for entry in saved[:saved_count] {
		j, adjustment := entry.index, entry.adjustment
		if self.edges[j + 1].ds_coord >= (self.edges[j].ds_coord + adjustment + MIN_COUNTER) {
			self.edges[j].ds_coord += adjustment
			if hint_is_pair(&self.edges[j]) {
				self.edges[j - 1].ds_coord += adjustment
			}
		}
	}
}

// Builds a hintmap from hints and mask. Without a `mask`, all hints are active.
// `initial_map` may be nil.
//
// If `initial_map` is invalid, this recurses one level to initialize
// it. If `is_initial` is true, simply build the initial map.
//
// Based on <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/pshints.c#L814>
@(private)
hint_map_build :: proc(
	self: ^Hint_Map,
	state: ^Hint_State,
	mask: Maybe(Hint_Mask),
	initial_map: ^Hint_Map,
	stems: []Stem_Hint,
	origin: font_types.Fixed,
	is_initial: bool,
) {
	scale := state.scale
	darken_y := font_types.FIXED_ZERO
	if !is_initial && initial_map != nil && !initial_map.is_valid {
		// Note: recursive call here to build the initial map if it
		// is provided and invalid
		hint_map_build(initial_map, state, HINT_MASK_ALL, nil, stems, origin, true)
	}
	hint_map_clear(self)
	// If the mask is missing or invalid, assume all hints are active
	active_mask := mask.? or_else HINT_MASK_ALL
	if !active_mask.is_valid {
		active_mask = HINT_MASK_ALL
	}
	if state.do_em_box_hints {
		// FreeType generates these during blues initialization. Do
		// it here just to avoid carrying the extra state in the
		// already large `Hint_State` struct.
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psblues.c#L160>
		bottom: Hint
		bottom.cs_coord = ICF_BOTTOM - EPSILON
		bottom.ds_coord = font_types.fixed_round(font_types.fixed_mul(bottom.cs_coord, scale)) - MIN_COUNTER
		bottom.scale = scale
		bottom.flags = {.Ghost_Bottom, .Locked, .Synthetic}
		top: Hint
		top.cs_coord = ICF_TOP + EPSILON + twice(state.darken_y)
		top.ds_coord = font_types.fixed_round(font_types.fixed_mul(top.cs_coord, scale)) + MIN_COUNTER
		top.scale = scale
		top.flags = {.Ghost_Top, .Locked, .Synthetic}
		invalid: Hint
		hint_map_insert(self, &bottom, &invalid, initial_map)
		hint_map_insert(self, &invalid, &top, initial_map)
	}
	// FreeType iterates over the hint mask with some fancy bit logic. We
	// do the simpler thing and loop over the stems.
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/pshints.c#L897>
	for &stem, i in stems {
		if !hint_mask_get(&active_mask, i) {
			continue
		}
		hint_ix := u8(i)
		bottom: Hint
		top: Hint
		hint_setup(&bottom, &stem, hint_ix, origin, scale, darken_y, true)
		hint_setup(&top, &stem, hint_ix, origin, scale, darken_y, false)
		// Insert hints that are locked or captured by a blue zone
		if hint_is_locked(&bottom) || hint_is_locked(&top) || hint_state_capture(state, &bottom, &top) {
			hint_map_insert(self, &bottom, &top, nil if is_initial else initial_map)
			// Avoid processing this hint in the second pass
			hint_mask_clear(&active_mask, i)
		}
	}
	if is_initial {
		// Heuristic: insert a point at (0, 0) if it's not covered by a
		// mapping. Ensures a lock at baseline for glyphs missing a
		// baseline hint.
		if self.len == 0 ||
		   self.edges[0].cs_coord > font_types.FIXED_ZERO ||
		   self.edges[self.len - 1].cs_coord < font_types.FIXED_ZERO {
			edge := Hint {
				flags = {.Ghost_Bottom, .Locked, .Synthetic},
				scale = scale,
			}
			invalid: Hint
			hint_map_insert(self, &edge, &invalid, nil)
		}
	} else {
		// Insert hints that were skipped in the first pass
		for &stem, i in stems {
			if !hint_mask_get(&active_mask, i) {
				continue
			}
			hint_ix := u8(i)
			bottom: Hint
			top: Hint
			hint_setup(&bottom, &stem, hint_ix, origin, scale, darken_y, true)
			hint_setup(&top, &stem, hint_ix, origin, scale, darken_y, false)
			hint_map_insert(self, &bottom, &top, initial_map)
		}
	}
	// Adjust edges that are not locked to blue zones
	hint_map_adjust(self)
	if !is_initial {
		// Save position of edges that were used by the hint map.
		for &edge in self.edges[:self.len] {
			if hint_is_synthetic(&edge) {
				continue
			}
			stem := &stems[edge.index]
			if hint_is_top(&edge) {
				stem.ds_max = edge.ds_coord
			} else {
				stem.ds_min = edge.ds_coord
			}
			stem.is_used = true
		}
	}
	self.is_valid = true
}

// Bitmask that specifies which hints are currently active.
//
// "Each bit of the mask, starting with the most-significant bit of
// the first byte, represents the corresponding hint zone in the
// order in which the hints were declared at the beginning of
// the charstring."
//
// See <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=24>
// Also <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/pshints.h#L70>
@(private)
Hint_Mask :: struct {
	mask:     [HINT_MASK_SIZE]u8,
	is_valid: bool,
}

// Not ok for more than `HINT_MASK_SIZE` bytes.
@(private)
hint_mask_make :: proc(bytes_: []u8) -> (mask: Hint_Mask, ok: bool) {
	if len(bytes_) > HINT_MASK_SIZE {
		return {}, false
	}
	copy(mask.mask[:], bytes_)
	mask.is_valid = true
	return mask, true
}

@(private)
HINT_MASK_ALL :: Hint_Mask {
	mask     = 0xFF,
	is_valid = true,
}

@(private)
hint_mask_clear :: proc(self: ^Hint_Mask, bit: int) {
	self.mask[bit >> 3] &= ~msb_mask(bit)
}

@(private)
hint_mask_get :: proc(self: ^Hint_Mask, bit: int) -> bool {
	return self.mask[bit >> 3] & msb_mask(bit) != 0
}

// Returns a bit mask for the selected bit with the
// most significant bit at index 0.
@(private = "file")
msb_mask :: proc(bit: int) -> u8 {
	return 1 << uint(7 - (bit & 0x7))
}

// Command sink adapter that applies a subfont's hints to a charstring's
// commands.
@(private)
Hinting_Sink :: struct {
	command_sink: read_fonts.Command_Sink,
	state:        ^Hint_State, // Borrowed: valid while this sink is used.
	sink:         ^read_fonts.Command_Sink, // Borrowed: valid while this sink is used.
	stem_hints:   [MAX_HINTS]Stem_Hint,
	stem_count:   u8,
	mask:         Hint_Mask,
	initial_map:  Hint_Map,
	map_:         Hint_Map `debug:"map"`,
	// Most recent move_to in character space.
	start_point:  Maybe([2]font_types.Fixed),
	// Most recent line_to. First two elements are coords in character
	// space and the last two are in device space.
	pending_line: Maybe([4]font_types.Fixed),
}

// Creates a sink that hints commands with `state` and forwards them to
// `sink`.
@(private)
hinting_sink_make :: proc(state: ^Hint_State, sink: ^read_fonts.Command_Sink) -> Hinting_Sink {
	scale := state.scale
	return {
		command_sink = {vtable = &hinting_sink_vtable},
		state = state,
		sink = sink,
		mask = HINT_MASK_ALL,
		initial_map = {scale = scale},
		map_ = {scale = scale},
	}
}

@(private = "file")
hinting_sink_maybe_close_subpath :: proc(self: ^Hinting_Sink) {
	// This requires some explanation. The hint mask can be modified
	// during charstring evaluation which changes the set of hints that
	// are applied. FreeType ensures that the closing line for any subpath
	// is transformed with the same hint map as the starting point for the
	// subpath. This is done by stashing a copy of the hint map that is
	// active when a new subpath is started. Unlike FreeType, we make use
	// of close elements, so we can cheat a bit here and avoid the
	// extra hintmap. If we're closing an open subpath and have a pending
	// line and the line is not equal to the start point in character
	// space, then we emit the saved device space coordinates for the
	// line. If the coordinates do match in character space, we omit
	// that line. The unconditional close command ensures that the
	// start and end points coincide.
	// Note: this doesn't apply to subpaths that end in cubics.
	start, has_start := self.start_point.?
	self.start_point = nil
	line, has_line := self.pending_line.?
	self.pending_line = nil
	if !has_start {
		return
	}
	if has_line && start != line.xy {
		read_fonts.command_sink_line_to(self.sink, line[2], line[3])
	}
	read_fonts.command_sink_close(self.sink)
}

@(private = "file")
hinting_sink_flush_pending_line :: proc(self: ^Hinting_Sink) {
	line, ok := self.pending_line.?
	self.pending_line = nil
	if ok {
		read_fonts.command_sink_line_to(self.sink, line[2], line[3])
	}
}

@(private = "file")
hinting_sink_hint :: proc(self: ^Hinting_Sink, coord: font_types.Fixed) -> font_types.Fixed {
	if !self.map_.is_valid {
		hinting_sink_build_hint_map(self, self.mask, font_types.FIXED_ZERO)
	}
	return trunc(hint_map_transform(&self.map_, coord))
}

@(private = "file")
hinting_sink_scale :: proc(self: ^Hinting_Sink, coord: font_types.Fixed) -> font_types.Fixed {
	return trunc(font_types.fixed_mul(coord, self.state.scale))
}

@(private = "file")
hinting_sink_add_stem :: proc(self: ^Hinting_Sink, min_, max_: font_types.Fixed) {
	index := int(self.stem_count)
	if index >= MAX_HINTS || self.map_.is_valid {
		return
	}
	stem := &self.stem_hints[index]
	stem.min = min_
	stem.max = max_
	stem.is_used = false
	stem.ds_min = font_types.FIXED_ZERO
	stem.ds_max = font_types.FIXED_ZERO
	self.stem_count = u8(index) + 1
}

@(private = "file")
hinting_sink_build_hint_map :: proc(self: ^Hinting_Sink, mask: Maybe(Hint_Mask), origin: font_types.Fixed) {
	hint_map_build(&self.map_, self.state, mask, &self.initial_map, self.stem_hints[:self.stem_count], origin, false)
}

// `vstem` is nil: a vertical stem does nothing.
@(private = "file", rodata)
hinting_sink_vtable := read_fonts.Command_Sink_VTable {
	hstem        = hinting_sink_hstem,
	hint_mask    = hinting_sink_hint_mask,
	counter_mask = hinting_sink_counter_mask,
	clear_hints  = hinting_sink_clear_hints,
	move_to      = hinting_sink_move_to,
	line_to      = hinting_sink_line_to,
	curve_to     = hinting_sink_curve_to,
	close        = hinting_sink_close,
	finish       = hinting_sink_finish,
}

@(private = "file")
hinting_sink_hstem :: proc(sink: ^read_fonts.Command_Sink, min_, max_: font_types.Fixed) {
	self := container_of(sink, Hinting_Sink, "command_sink")
	hinting_sink_add_stem(self, min_, max_)
}

@(private = "file")
hinting_sink_hint_mask :: proc(sink: ^read_fonts.Command_Sink, mask: []u8) {
	self := container_of(sink, Hinting_Sink, "command_sink")
	// For invalid hint masks, FreeType assumes all hints are active.
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/pshints.c#L844>
	new_mask := hint_mask_make(mask) or_else HINT_MASK_ALL
	if new_mask != self.mask {
		self.mask = new_mask
		self.map_.is_valid = false
	}
}

@(private = "file")
hinting_sink_counter_mask :: proc(sink: ^read_fonts.Command_Sink, mask: []u8) {
	self := container_of(sink, Hinting_Sink, "command_sink")
	// For counter masks, we build a temporary hint map "just to
	// place and lock those stems participating in the counter
	// mask." Building the map modifies the stem hint array as a
	// side effect.
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L2617>
	new_mask := hint_mask_make(mask) or_else HINT_MASK_ALL
	map_ := Hint_Map {
		scale = self.state.scale,
	}
	hint_map_build(
		&map_,
		self.state,
		new_mask,
		&self.initial_map,
		self.stem_hints[:self.stem_count],
		font_types.FIXED_ZERO,
		false,
	)
}

@(private = "file")
hinting_sink_clear_hints :: proc(sink: ^read_fonts.Command_Sink) {
	self := container_of(sink, Hinting_Sink, "command_sink")
	// This resets all hinting state that is derived from accumulated
	// stem hints.
	// This is used when evaluating the implied SEAC operator which
	// processes a base char followed by an accent char and expects
	// hinting state to be fresh for each.
	self.stem_count = 0
	self.map_ = {
		scale = self.state.scale,
	}
	self.initial_map = {
		scale = self.state.scale,
	}
	self.mask = HINT_MASK_ALL
}

@(private = "file")
hinting_sink_move_to :: proc(sink: ^read_fonts.Command_Sink, x, y: font_types.Fixed) {
	self := container_of(sink, Hinting_Sink, "command_sink")
	hinting_sink_maybe_close_subpath(self)
	self.start_point = [2]font_types.Fixed{x, y}
	ds_x := hinting_sink_scale(self, x)
	ds_y := hinting_sink_hint(self, y)
	read_fonts.command_sink_move_to(self.sink, ds_x, ds_y)
}

@(private = "file")
hinting_sink_line_to :: proc(sink: ^read_fonts.Command_Sink, x, y: font_types.Fixed) {
	self := container_of(sink, Hinting_Sink, "command_sink")
	hinting_sink_flush_pending_line(self)
	ds_x := hinting_sink_scale(self, x)
	ds_y := hinting_sink_hint(self, y)
	self.pending_line = [4]font_types.Fixed{x, y, ds_x, ds_y}
}

@(private = "file")
hinting_sink_curve_to :: proc(sink: ^read_fonts.Command_Sink, cx1, cy1, cx2, cy2, x, y: font_types.Fixed) {
	self := container_of(sink, Hinting_Sink, "command_sink")
	hinting_sink_flush_pending_line(self)
	ds_cx1 := hinting_sink_scale(self, cx1)
	ds_cy1 := hinting_sink_hint(self, cy1)
	ds_cx2 := hinting_sink_scale(self, cx2)
	ds_cy2 := hinting_sink_hint(self, cy2)
	ds_x := hinting_sink_scale(self, x)
	ds_y := hinting_sink_hint(self, y)
	read_fonts.command_sink_curve_to(self.sink, ds_cx1, ds_cy1, ds_cx2, ds_cy2, ds_x, ds_y)
}

@(private = "file")
hinting_sink_close :: proc(sink: ^read_fonts.Command_Sink) {
	// We emit close commands based on the sequence of moves.
	// See `hinting_sink_maybe_close_subpath`
}

@(private = "file")
hinting_sink_finish :: proc(sink: ^read_fonts.Command_Sink) {
	self := container_of(sink, Hinting_Sink, "command_sink")
	hinting_sink_maybe_close_subpath(self)
	read_fonts.command_sink_finish(self.sink)
}

// FreeType converts from 16.16 to 26.6 by truncation. We keep our
// values in 16.16 so simply zero the low 10 bits to match the
// precision when converting to f32.
@(private = "file")
trunc :: proc(value: font_types.Fixed) -> font_types.Fixed {
	return font_types.Fixed(i32(value) &~ 0x3FF)
}

@(private = "file")
half :: proc(value: font_types.Fixed) -> font_types.Fixed {
	return font_types.Fixed(i32(value) / 2)
}

@(private = "file")
twice :: proc(value: font_types.Fixed) -> font_types.Fixed {
	return font_types.Fixed(i32(value) * 2)
}

// Computes midpoint between `a` and `b`, avoiding overflow if the sum
// of the high 16 bits exceeds `max(i16)`.
@(private)
midpoint :: proc(a, b: font_types.Fixed) -> font_types.Fixed {
	return a + half(b - a)
}
