package mln_third_party_skrifa

import "core:slice"
import "core:strings"
import "mln:support"

// The buffer for unscaled outlines drawn by blue zone computations.
@(private)
Blue_Outline_Buf :: Unscaled_Outline_Buf

// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afblue.h#L73>
@(private)
BLUE_STRING_MAX_LEN :: 51

@(private)
blue_zones_is_top_like :: proc(self: Blue_Zones) -> bool {
	return self & {.Top, .Sub_Top} != {}
}

blue_zones_is_top :: proc(self: Blue_Zones) -> bool {
	return .Top in self
}

blue_zones_is_sub_top :: proc(self: Blue_Zones) -> bool {
	return .Sub_Top in self
}

blue_zones_is_neutral :: proc(self: Blue_Zones) -> bool {
	return .Neutral in self
}

blue_zones_is_x_height :: proc(self: Blue_Zones) -> bool {
	return .X_Height in self
}

@(private)
blue_zones_is_long :: proc(self: Blue_Zones) -> bool {
	return .Long in self
}

@(private)
blue_zones_is_horizontal :: proc(self: Blue_Zones) -> bool {
	return .Horizontal in self
}

@(private)
blue_zones_is_right :: proc(self: Blue_Zones) -> bool {
	return .Right in self
}

@(require_results)
blue_zones_retain_top_like_or_neutral :: proc(self: Blue_Zones) -> Blue_Zones {
	return self & {.Top, .Sub_Top, .Neutral}
}

// A scaled alignment zone.
Scaled_Blue :: struct {
	// Scaled position of the blue.
	position:  Scaled_Width,
	// Scaled overshoot for the blue.
	overshoot: Scaled_Width,
	// Active zones for this blue.
	zones:     Blue_Zones,
	// True if the blue is active.
	is_active: bool,
}

@(private)
Scaled_Blues :: [dynamic]Scaled_Blue

// Compute unscaled blues values for each axis.
//
// Returns memory from `allocator`; free each array with `delete`.
@(private)
compute_unscaled_blues :: proc(
	shaper: ^Shaper,
	style: ^Style_Class,
	allocator := context.allocator,
) -> [2]Unscaled_Blues {
	switch style.script.group {
	case .Default:
		// Default group doesn't have horizontal blues
		return {make(Unscaled_Blues, allocator), compute_default_blues(shaper, style, allocator)}
	case .Cjk:
		return compute_cjk_blues(shaper, style, allocator)
	case .Indic:
		// Indic group doesn't use blue values (yet?)
		return {make(Unscaled_Blues, allocator), make(Unscaled_Blues, allocator)}
	}
	return {}
}

// Compute unscaled blue values for the default script set.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L314>
//
// Returns memory from `allocator`; free with `delete`.
@(private)
compute_default_blues :: proc(shaper: ^Shaper, style: ^Style_Class, allocator := context.allocator) -> Unscaled_Blues {
	blues := make(Unscaled_Blues, allocator)
	outline_buf, flats, rounds := buffers(allocator)
	defer unscaled_outline_buf_destroy(&outline_buf)
	context_ := shaper.context_
	units_per_em := autohint_context_units_per_em(context_)
	flat_threshold := units_per_em / 14
	cluster_shaper := shaper_cluster_shaper(shaper, style, allocator)
	defer cluster_shaper_destroy(&cluster_shaper)
	shaped_cluster := make(Shaped_Cluster, allocator)
	defer delete(shaped_cluster)
	// Walk over each of the blue character sets for our script.
	for blue_class in style.script.blues {
		blue_str, blue_zones := blue_class.chars, blue_class.zones
		ascender := min(i32)
		descender := max(i32)
		n_flats := 0
		n_rounds := 0
		if len(blues) >= BLUES_MAX_BLUES {
			continue
		}
		for cluster in strings.split(blue_str, " ", context.temp_allocator) {
			best_y_extremum := min(i32) if blue_zones_is_top(blue_zones) else max(i32)
			best_is_round := false
			cluster_shaper_shape(&cluster_shaper, cluster, &shaped_cluster)
			for g in shaped_cluster {
				if u32(g.id) == 0 {
					continue
				}
				glyph, y_offset := g.id, g.y_offset
				unscaled_outline_buf_clear(&outline_buf)
				_, ok, err := autohint_context_draw_unscaled(context_, glyph, &outline_buf)
				if !ok || err != nil {
					continue
				}
				outline := unscaled_outline_buf_as_ref(&outline_buf)
				// Reject glyphs that can't produce any rendering
				if len(outline.points) <= 2 {
					continue
				}
				// Find the extreme point depending on whether this is a top or
				// bottom blue
				extremum := Find_Extremum_Env {
					y_offset  = y_offset,
					ascender  = &ascender,
					descender = &descender,
				}
				best_contour_range, best_point_ix, found := unscaled_outline_ref_find_last_contour(
					outline,
					find_topmost if blue_zones_is_top_like(blue_zones) else find_bottommost,
					&extremum,
				)
				if !found {
					continue
				}
				best_contour := outline.points[best_contour_range.start:best_contour_range.end]
				best_y := extremum.best_y.? or_continue
				best_x := best_contour[best_point_ix].x
				// Now determine whether the point belongs to a straight or
				// round segment by examining the previous and next points.
				on_point_first, on_point_last: Maybe(int)
				if unscaled_point_is_on_curve(best_contour[best_point_ix]) {
					on_point_first, on_point_last = best_point_ix, best_point_ix
				}
				segment_first := best_point_ix
				segment_last := best_point_ix
				// Look for the previous and next points on the contour that
				// are not on the same Y coordinate, then threshold the
				// "closeness"
				backward := cycle_backward(best_contour, best_point_ix)
				for ix, prev in cycle_backward_next(&backward) {
					dist := abs(prev.y - best_y)
					// Allow a small distance or angle (20 == roughly 2.9 degrees)
					if dist > 5 && abs(prev.x - best_x) <= 20 * dist {
						break
					}
					segment_first = ix
					if unscaled_point_is_on_curve(prev^) {
						on_point_first = ix
						if on_point_last == nil {
							on_point_last = ix
						}
					}
				}
				next_ix := 0
				forward := cycle_forward(best_contour, best_point_ix)
				for ix, next in cycle_forward_next(&forward) {
					// Save next_ix which is used in "long" blue computation
					// later
					next_ix = ix
					dist := abs(next.y - best_y)
					// Allow a small distance or angle (20 == roughly 2.9 degrees)
					if dist > 5 && abs(next.x - best_x) <= 20 * dist {
						break
					}
					segment_last = ix
					if unscaled_point_is_on_curve(next^) {
						on_point_last = ix
						if on_point_first == nil {
							on_point_first = ix
						}
					}
				}
				if blue_zones_is_long(blue_zones) {
					// Taken verbatim from FreeType:
					//
					// "If this flag is set, we have an additional constraint to
					// get the blue zone distance: Find a segment of the topmost
					// (or bottommost) contour that is longer than a heuristic
					// threshold.  This ensures that small bumps in the outline
					// are ignored (for example, the `vertical serifs' found in
					// many Hebrew glyph designs).
					//
					// If this segment is long enough, we are done.  Otherwise,
					// search the segment next to the extremum that is long
					// enough, has the same direction, and a not too large
					// vertical distance from the extremum.  Note that the
					// algorithm doesn't check whether the found segment is
					// actually the one (vertically) nearest to the extremum.""
					//
					// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L641>
					// heuristic threshold value
					length_threshold := units_per_em / 25
					segment_dist := abs(best_contour[segment_last].x - best_contour[segment_first].x)
					if segment_dist < length_threshold &&
					   satisfies_min_long_segment_len(segment_first, segment_last, len(best_contour) - 1) {
						// heuristic threshold value
						height_threshold := units_per_em / 4
						// find previous point with different x value
						prev_ix := best_point_ix
						backward = cycle_backward(best_contour, best_point_ix)
						for ix, prev in cycle_backward_next(&backward) {
							if prev.x != best_x {
								prev_ix = ix
								break
							}
						}
						// skip for degenerate case
						if prev_ix == best_point_ix {
							continue
						}
						is_ltr := best_contour[prev_ix].x < best_x
						first := segment_last
						last := first
						p_first, p_last: Maybe(int)
						hit := false
						for {
							if !hit {
								// no hit, adjust first point
								first = last
								// also adjust first and last on curve point
								if unscaled_point_is_on_curve(best_contour[first]) {
									p_first = first
									p_last = first
								} else {
									p_first = nil
									p_last = nil
								}
								hit = true
							}
							if last < len(best_contour) - 1 {
								last += 1
							} else {
								last = 0
							}
							if abs(best_y - best_contour[first].y) > height_threshold {
								// vertical distance too large
								hit = false
								if last == segment_first {
									break
								}
								continue
							}
							dist := abs(best_contour[last].y - best_contour[first].y)
							if dist > 5 && abs(best_contour[last].x - best_contour[first].x) <= 20 * dist {
								hit = false
								if last == segment_first {
									break
								}
								continue
							}
							if unscaled_point_is_on_curve(best_contour[last]) {
								p_last = last
								if p_first == nil {
									p_first = last
								}
							}
							first_x := best_contour[first].x
							last_x := best_contour[last].x
							is_cur_ltr := first_x < last_x
							dx := abs(last_x - first_x)
							if is_cur_ltr == is_ltr && dx >= length_threshold {
								for {
									if last < len(best_contour) - 1 {
										last += 1
									} else {
										last = 0
									}
									dy := abs(best_contour[last].y - best_contour[first].y)
									if dy > 5 && abs(best_contour[next_ix].x - best_contour[first].x) <= 20 * dist {
										if last > 0 {
											last -= 1
										} else {
											last = len(best_contour) - 1
										}
										break
									}
									p_last = last
									if unscaled_point_is_on_curve(best_contour[last]) {
										p_last = last
										if p_first == nil {
											p_first = last
										}
									}
									if last == segment_first {
										break
									}
								}
								best_y = best_contour[first].y
								segment_first = first
								segment_last = last
								on_point_first = p_first
								on_point_last = p_last
								break
							}
							if last == segment_first {
								break
							}
						}
					}
				}
				best_y += y_offset
				// Is the segment round?
				// 1. horizontal distance between first and last oncurve point
				//    is larger than a heuristic flat threshold, then it's flat
				// 2. either first or last point of segment is offcurve then
				//    it's round
				is_round :=
					!unscaled_point_is_on_curve(best_contour[segment_first]) ||
					!unscaled_point_is_on_curve(best_contour[segment_last])
				first, has_first := on_point_first.?
				last, has_last := on_point_last.?
				if has_first && has_last && abs(best_contour[last].x - best_contour[first].x) > flat_threshold {
					is_round = false
				}
				if is_round && blue_zones_is_neutral(blue_zones) {
					// Ignore round segments for neutral zone
					continue
				}
				// This seems to ignore LATIN_SUB_TOP?
				if blue_zones_is_top(blue_zones) {
					if best_y > best_y_extremum {
						best_y_extremum = best_y
						best_is_round = is_round
					}
				} else if best_y < best_y_extremum {
					best_y_extremum = best_y
					best_is_round = is_round
				}
			}
			if best_y_extremum != min(i32) && best_y_extremum != max(i32) {
				if best_is_round {
					if n_rounds < len(rounds) {
						rounds[n_rounds] = best_y_extremum
						n_rounds += 1
					}
				} else if n_flats < len(flats) {
					flats[n_flats] = best_y_extremum
					n_flats += 1
				}
			}
		}
		if n_flats == 0 && n_rounds == 0 {
			continue
		}
		support.sort_unstable(rounds[:n_rounds])
		support.sort_unstable(flats[:n_flats])
		blue_ref, blue_shoot: i32
		if n_flats == 0 {
			val := rounds[n_rounds / 2]
			blue_ref, blue_shoot = val, val
		} else if n_rounds == 0 {
			val := flats[n_flats / 2]
			blue_ref, blue_shoot = val, val
		} else {
			blue_ref, blue_shoot = flats[n_flats / 2], rounds[n_rounds / 2]
		}
		if blue_shoot != blue_ref {
			over_ref := blue_shoot > blue_ref
			if blue_zones_is_top_like(blue_zones) != over_ref {
				val := (blue_shoot + blue_ref) / 2
				blue_ref, blue_shoot = val, val
			}
		}
		blue := Unscaled_Blue {
			position  = blue_ref,
			overshoot = blue_shoot,
			ascender  = ascender,
			descender = descender,
			zones     = blue_zones_retain_top_like_or_neutral(blue_zones),
		}
		if blue_zones_is_x_height(blue_zones) {
			blue.zones |= {.Adjustment}
		}
		append(&blues, blue)
	}
	// sort bottoms
	sorted_indices: [BLUES_MAX_BLUES]int
	for &sorted_index, ix in sorted_indices {
		sorted_index = ix
	}
	blue_values := blues[:]
	len_ := len(blue_values)
	if len_ == 0 {
		return blues
	}
	// sort from bottom to top
	for i in 1 ..< len_ {
		for j := i; j >= 1; j -= 1 {
			first := &blue_values[sorted_indices[j - 1]]
			second := &blue_values[sorted_indices[j]]
			a := first.position if blue_zones_is_top_like(first.zones) else first.overshoot
			b := second.position if blue_zones_is_top_like(second.zones) else second.overshoot
			if b >= a {
				break
			}
			slice.swap(sorted_indices[:], j, j - 1)
		}
	}
	// and adjust tops
	for i in 0 ..< len_ - 1 {
		first := &blue_values[sorted_indices[i]]
		second := &blue_values[sorted_indices[i + 1]]
		a := first.overshoot if blue_zones_is_top_like(first.zones) else first.position
		b := second.overshoot if blue_zones_is_top_like(second.zones) else second.position
		if a > b {
			if blue_zones_is_top_like(first.zones) {
				first.overshoot = b
			} else {
				first.position = b
			}
		}
	}
	return blues
}

// A search for a glyph's extreme point, for `compute_default_blues`.
@(private = "file")
Find_Extremum_Env :: struct {
	y_offset:  i32,
	best_y:    Maybe(i32), // of the points visited so far
	ascender:  ^i32, // Borrowed: valid for the call.
	descender: ^i32, // Borrowed: valid for the call.
}

// Whether `point` is above the points before it.
@(private = "file")
find_topmost :: proc(point: ^Unscaled_Point, search: ^Find_Extremum_Env) -> bool {
	best_y, found := search.best_y.?
	if !found || point.y > best_y {
		search.best_y = point.y
		search.ascender^ = max(search.ascender^, point.y + search.y_offset)
		return true
	}
	search.descender^ = min(search.descender^, point.y + search.y_offset)
	return false
}

// Whether `point` is below the points before it.
@(private = "file")
find_bottommost :: proc(point: ^Unscaled_Point, search: ^Find_Extremum_Env) -> bool {
	best_y, found := search.best_y.?
	if !found || point.y < best_y {
		search.best_y = point.y
		search.descender^ = min(search.descender^, point.y + search.y_offset)
		return true
	}
	search.ascender^ = max(search.ascender^, point.y + search.y_offset)
	return false
}

// Given inclusive indices and a contour length, returns true if the segment
// is of sufficient size to test for bumps when detecting "long" Hebrew
// alignment zones.
@(private)
satisfies_min_long_segment_len :: proc(first_ix: int, last_ix: int, contour_last: int) -> bool {
	inclusive_diff: int
	if first_ix <= last_ix {
		inclusive_diff = last_ix - first_ix
	} else {
		// If first_ix > last_ix, then we want to capture the sum of the ranges
		// [first_ix, contour_last] and [0, last_ix]
		// We add 1 here to ensure the element that crosses the boundary is
		// included. For example, if first_ix == contour_last and
		// last_ix == 0, then we want the result to be 1
		inclusive_diff = contour_last - first_ix + 1 + last_ix
	}
	// The +2 matches FreeType. The assumption is that this includes sufficient
	// points to detect a bump and extend the segment?
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L663>
	return inclusive_diff + 2 <= contour_last
}

// Compute unscaled blue values for the CJK script set.
//
// Note: unlike the default code above, this produces two sets of blues,
// one for horizontal zones and one for vertical zones, respectively. The
// horizontal set is currently not generated because this has been
// disabled in FreeType but the code remains because we may want to revisit
// in the future.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L277>
//
// Returns memory from `allocator`; free each array with `delete`.
@(private)
compute_cjk_blues :: proc(shaper: ^Shaper, style: ^Style_Class, allocator := context.allocator) -> [2]Unscaled_Blues {
	blues := [2]Unscaled_Blues{make(Unscaled_Blues, allocator), make(Unscaled_Blues, allocator)}
	outline_buf, flats, fills := buffers(allocator)
	defer unscaled_outline_buf_destroy(&outline_buf)
	context_ := shaper.context_
	cluster_shaper := shaper_cluster_shaper(shaper, style, allocator)
	defer cluster_shaper_destroy(&cluster_shaper)
	shaped_cluster := make(Shaped_Cluster, allocator)
	defer delete(shaped_cluster)
	// Walk over each of the blue character sets for our script.
	for blue_class in style.script.blues {
		blue_str, blue_zones := blue_class.chars, blue_class.zones
		is_horizontal := blue_zones_is_horizontal(blue_zones)
		// Note: horizontal blue zones are disabled by default and have been
		// for many years in FreeType:
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L35>
		// and <https://gitlab.freedesktop.org/freetype/freetype/-/commit/084abf0469d32a94b1c315bee10f621284694328>
		if is_horizontal {
			continue
		}
		is_right := blue_zones_is_right(blue_zones)
		is_top := blue_zones_is_top(blue_zones)
		axis_blues := &blues[0 if is_horizontal else 1]
		if len(axis_blues) >= BLUES_MAX_BLUES {
			continue
		}
		n_flats := 0
		n_fills := 0
		is_fill := true
		for cluster in strings.split(blue_str, " ", context.temp_allocator) {
			// The '|' character is used as a sentinel in the blue string that
			// signifies a switch to characters that define "flat" values
			// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L380>
			if cluster == "|" {
				is_fill = false
				continue
			}
			cluster_shaper_shape(&cluster_shaper, cluster, &shaped_cluster)
			for g in shaped_cluster {
				if u32(g.id) == 0 {
					continue
				}
				unscaled_outline_buf_clear(&outline_buf)
				_, ok, err := autohint_context_draw_unscaled(context_, g.id, &outline_buf)
				if !ok || err != nil {
					continue
				}
				outline := unscaled_outline_buf_as_ref(&outline_buf)
				// Reject glyphs that can't produce any rendering
				if len(outline.points) <= 2 {
					continue
				}
				// Step right up and find an extrema!
				find_max := (is_horizontal && is_right) || (!is_horizontal && is_top)
				best_pos := min(i32) if find_max else max(i32)
				for p in outline.points {
					pos := p.x if is_horizontal else p.y
					best_pos = max(best_pos, pos) if find_max else min(best_pos, pos)
				}
				if is_fill {
					if n_fills < len(fills) {
						fills[n_fills] = best_pos
						n_fills += 1
					}
				} else if n_flats < len(flats) {
					flats[n_flats] = best_pos
					n_flats += 1
				}
			}
		}
		if n_flats == 0 && n_fills == 0 {
			continue
		}
		// Now determine the reference and overshoot of the blue; simply
		// take the median after a sort
		support.sort_unstable(fills[:n_fills])
		support.sort_unstable(flats[:n_flats])
		blue_ref, blue_shoot: i32
		if n_flats == 0 {
			value := fills[n_fills / 2]
			blue_ref, blue_shoot = value, value
		} else if n_fills == 0 {
			value := flats[n_flats / 2]
			blue_ref, blue_shoot = value, value
		} else {
			blue_ref, blue_shoot = fills[n_fills / 2], flats[n_flats / 2]
		}
		// Make sure blue_ref >= blue_shoot for top/right or vice versa for
		// bottom left
		if blue_shoot != blue_ref {
			under_ref := blue_shoot < blue_ref
			if blue_zones_is_top(blue_zones) != under_ref {
				blue_ref = (blue_shoot + blue_ref) / 2
				blue_shoot = blue_ref
			}
		}
		append(
			axis_blues,
			Unscaled_Blue {
				position = blue_ref,
				overshoot = blue_shoot,
				ascender = 0,
				descender = 0,
				zones = blue_zones & {.Top},
			},
		)
	}
	return blues
}

// An empty outline buffer on `allocator` (free it with
// `unscaled_outline_buf_destroy`) and two zeroed arrays.
@(private = "file")
buffers :: #force_inline proc(
	allocator := context.allocator,
) -> (
	outline_buf: Blue_Outline_Buf,
	first: [BLUE_STRING_MAX_LEN]i32,
	second: [BLUE_STRING_MAX_LEN]i32,
) {
	return unscaled_outline_buf_make(allocator), {}, {}
}

// The iterator of `cycle_forward`.
@(private)
Cycle_Forward_Iter :: struct($T: typeid) {
	items: []T, // Borrowed: valid for the iteration.
	start: int, // the index the first step visits, before wrapping
	ix:    int, // steps taken
}

// Iterator that begins at `start + 1` and cycles through all items
// of the slice in forward order, ending with `start`. Step it with
// `cycle_forward_next`.
@(private)
cycle_forward :: proc(items: []$T, start: int) -> Cycle_Forward_Iter(T) {
	return {items = items, start = start + 1}
}

// The next item and its index in the slice.
@(private)
cycle_forward_next :: proc(it: ^Cycle_Forward_Iter($T)) -> (real_ix: int, item: ^T, ok: bool) {
	if it.ix >= len(it.items) {
		return 0, nil, false
	}
	real_ix = (it.ix + it.start) % len(it.items)
	it.ix += 1
	return real_ix, &it.items[real_ix], true
}

// The iterator of `cycle_backward`.
@(private)
Cycle_Backward_Iter :: struct($T: typeid) {
	items: []T, // Borrowed: valid for the iteration.
	start: int,
	ix:    int, // steps left
}

// Iterator that begins at `start - 1` and cycles through all items
// of the slice in reverse order, ending with `start`. Step it with
// `cycle_backward_next`.
@(private)
cycle_backward :: proc(items: []$T, start: int) -> Cycle_Backward_Iter(T) {
	return {items = items, start = start, ix = len(items)}
}

// The next item and its index in the slice.
@(private)
cycle_backward_next :: proc(it: ^Cycle_Backward_Iter($T)) -> (real_ix: int, item: ^T, ok: bool) {
	if it.ix == 0 {
		return 0, nil, false
	}
	it.ix -= 1
	real_ix = (it.ix + it.start) % len(it.items)
	return real_ix, &it.items[real_ix], true
}
