package mln_engine

// Shared point-box projection, tile-border intersection, and opacity-fade
// primitives used by placement participants (`Dynamic_Placement` and built-in
// `symbol` placement).

import "core:c/libc"
import "core:math"
import "core:math/linalg"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// Minimum perspective ratio for placing a point mark.
//
// The ratio is `0.5 + 0.5 * camera_to_center_distance / distance`, so this
// hides marks more than five times farther away than the viewport center
// (crowding the horizon at high pitch) and marks behind the camera (< 0.5).
PERSPECTIVE_RATIO_CUTOFF :: f32(0.6)

// A collision box's edges in collision-grid coordinates: `[x1, y1, x2, y2]`.
Collision_Boundaries :: [4]f32

// What placement reads from a tile's render state when collecting buckets.
//
// Compare two with `placed_tile_equal`: `==` compares a struct's matrices as
// memory.
Placed_Tile :: struct {
	id:            Unwrapped_Tile_ID,
	overscaled_id: Overscaled_Tile_ID,
	hold_for_fade: bool,
	// The tile's projection; `matrix_` is its main matrix.
	projection:    Projection_Data,
	matrix_:       matrix[4, 4]f64 `debug:"matrix"`,
}

@(require_results)
placed_tile_make :: proc(tile: ^Render_Tile) -> Placed_Tile {
	return Placed_Tile {
		id = tile.id,
		overscaled_id = render_tile_overscaled_tile_id(tile),
		hold_for_fade = tile.tile_hold_for_fade,
		projection = tile.projection,
		matrix_ = tile.matrix_,
	}
}

// Whether all fields are equal, by value: a 0 equals a -0, and a NaN nothing,
// in the matrices too.
@(require_results)
placed_tile_equal :: proc(a, b: ^Placed_Tile) -> bool {
	x, y := a^, b^
	if x.projection.main_matrix != y.projection.main_matrix ||
	   x.projection.fallback_matrix != y.projection.fallback_matrix ||
	   x.matrix_ != y.matrix_ {
		return false
	}
	x.projection.main_matrix, y.projection.main_matrix = {}, {}
	x.projection.fallback_matrix, y.projection.fallback_matrix = {}, {}
	x.matrix_, y.matrix_ = {}, {}
	return x == y
}

// The opacity of a placed mark, and whether it is currently fading in or out.
Opacity_State :: struct {
	opacity: f32,
	placed:  bool,
}

@(require_results)
opacity_state_make :: proc(placed, skip_fade: bool) -> Opacity_State {
	return Opacity_State{opacity = 1.0 if skip_fade && placed else 0.0, placed = placed}
}

// Steps `prev` by `increment` toward `prev.placed`, then adopts `placed`
// as the new target direction.
@(require_results)
opacity_state_from_prev :: proc(prev: Opacity_State, increment: f32, placed: bool) -> Opacity_State {
	step := increment if prev.placed else -increment
	return Opacity_State{opacity = support.clamp_nan(prev.opacity + step, 0.0, 1.0), placed = placed}
}

@(require_results)
opacity_state_is_hidden :: proc(self: Opacity_State) -> bool {
	return self.opacity == 0.0 && !self.placed
}

// Whether the opacity has reached its target (`1.0` if placed, `0.0` if not).
@(require_results)
opacity_state_is_settled :: proc(self: Opacity_State) -> bool {
	return self.opacity == (1.0 if self.placed else 0.0)
}

// A tile anchor projected into collision-grid coordinates.
Projected_Anchor :: struct {
	point:                       [2]f32,
	perspective_ratio:           f32,
	signed_distance_from_camera: f32,
	occluded:                    bool,
}

// Converts a `Projected_Tile_Point` into collision-grid space with its
// perspective scale ratio.
@(require_results)
to_viewport :: proc(index: ^Collision_Index, projected: ^Projected_Tile_Point) -> Projected_Anchor {
	distance := f32(projected.signed_distance_from_camera)
	return Projected_Anchor {
		point = collision_index_to_grid(index, projected.point.x, projected.point.y),
		perspective_ratio = 0.5 + 0.5 * f32(view_camera_to_center_distance(&index.view)) / distance,
		signed_distance_from_camera = distance,
		occluded = projected.occluded,
	}
}

// Projects `point` (tile units) at `elevation` meters above sea level into
// collision-grid coordinates.
@(require_results)
project_anchor :: proc(
	index: ^Collision_Index,
	projector: ^Tile_Projector,
	point: [2]f32,
	elevation: f32,
) -> Projected_Anchor {
	place := ([2]f64)(point)
	projected := tile_projector_project(projector, &place, f64(elevation))
	return to_viewport(index, &projected)
}

// The directions on screen that a pitched, viewport-aligned mark's east and
// south axes take, as unit vectors (or zero where an axis is edge-on).
@(require_results)
tile_skew_vectors :: proc(view: ^View) -> (east, south: [2]f64) {
	unit :: proc(v: [2]f64) -> [2]f64 {
		return [2]f64{} if linalg.length(v) < 1.0e-9 else v / linalg.length(v)
	}
	sin_roll, cos_roll := support.sin_cos(view_roll(view))
	cos_pitch := math.cos(view_pitch(view))
	sin_bearing, cos_bearing := support.sin_cos(view_bearing_rad(view))
	south = unit(
		{
			-cos_bearing * cos_pitch * sin_roll - sin_bearing * cos_roll,
			-sin_bearing * cos_pitch * sin_roll + cos_bearing * cos_roll,
		},
	)
	east = unit(
		{
			cos_bearing * cos_pitch * cos_roll - sin_bearing * sin_roll,
			sin_bearing * cos_pitch * cos_roll + cos_bearing * sin_roll,
		},
	)
	return east, south
}

// Projects a tile's `[0, EXTENT] × [0, EXTENT]` corners into collision-grid
// boundaries (axis-aligned in `Map_Mode.Tile`).
@(require_results)
project_tile_boundaries :: proc(index: ^Collision_Index, pos_matrix: ^matrix[4, 4]f64) -> Collision_Boundaries {
	project :: proc(index: ^Collision_Index, pos_matrix: ^matrix[4, 4]f64, p: [2]f32) -> [2]f32 {
		v := glam.d_mat4_mul_vec4(pos_matrix^, {f64(p.x), f64(p.y), 0.0, 1.0})
		return collision_index_to_grid(index, v[0] / v[3], v[1] / v[3])
	}
	top_left := project(index, pos_matrix, {})
	bottom_right := project(index, pos_matrix, {f32(mln_style.EXTENT), f32(mln_style.EXTENT)})
	return {top_left.x, top_left.y, bottom_right.x, bottom_right.y}
}

// The borders of a tile that a collision box can cross.
Tile_Border :: enum u8 {
	Horizontal,
	Vertical,
}

Tile_Borders :: distinct bit_set[Tile_Border;u8]

// Which tile borders a collision box crosses, and the shortest section cut off
// by a crossed border.
Intersect_Status :: struct {
	flags:              Tile_Borders,
	// Minimum section length when a tile border divides the box into two parts.
	min_section_length: i32,
}

@(require_results)
intersect_status_intersects :: proc(self: Intersect_Status) -> bool {
	return self.flags != {}
}

// Tests whether `boundaries` crosses any edge of `tile_edges` (both axis-aligned
// in collision-grid space).
@(require_results)
intersect_tile_edges :: proc(boundaries, tile_edges: ^Collision_Boundaries) -> Intersect_Status {
	x1, y1, x2, y2 := expand_values(boundaries^)
	tx1, ty1, tx2, ty2 := expand_values(tile_edges^)
	// The smaller of `a` and `b`, or `a` when either is NaN.
	min_ :: proc(a, b: f32) -> f32 {return b if b < a else a}

	result: Intersect_Status

	vlen := support.saturating_cast(i32, min_(tx1 - x1, x2 - tx1))
	if vlen <= 0 {
		vlen = support.saturating_cast(i32, min_(tx2 - x1, x2 - tx2))
	}
	if vlen > 0 {
		result.flags |= {.Vertical}
		result.min_section_length = vlen
	}

	hlen := support.saturating_cast(i32, min_(ty1 - y1, y2 - ty1))
	if hlen <= 0 {
		hlen = support.saturating_cast(i32, min_(ty2 - y1, y2 - ty2))
	}
	if hlen > 0 {
		result.flags |= {.Horizontal}
		result.min_section_length = min(result.min_section_length, hlen) if .Vertical in result.flags else hlen
	}

	return result
}

// Parameters for projecting a point-anchored collision box into
// collision-grid coordinates.
Point_Box_Params :: struct {
	// Anchor position in tile units (already translated).
	anchor:                  [2]f32,
	// Box edges `[x1, y1, x2, y2]` in the caller's box units (pixels or tile units).
	box_edges:               [4]f32,
	// Anchor elevation in meters above sea level.
	elevation:               f32,
	pitch_with_map:          bool,
	rotate_with_map:         bool,
	// Box units to viewport pixels when not pitched with the map
	// (`pixel_ratio` for symbols, `box_scale` for dynamic items).
	viewport_scale:          f32,
	// Box units to map tile units before `tile_projector_map_aligned_scale_at` when pitched
	// with the map (`1.0 / scale` for symbols, `box_scale * px_to_tile` for dynamic items).
	map_tile_scale:          f64,
	// Whether to clamp `0.5 + 0.5 * distance_ratio` to 0 to 4 and apply it when
	// pitched with the map.
	apply_perspective_scale: bool,
	// Optional offset in box units (e.g., variable text anchor shift).
	shift:                   Maybe([2]f32),
}

// A projected point-anchored collision box.
Projected_Box :: struct {
	boundaries:          Collision_Boundaries,
	all_points_occluded: bool,
}

// Projects a point-anchored collision box into collision-grid boundaries.
//
// When pitched or rotated with the map, samples eight perimeter points so the
// box turns and foreshortens like the rendered mark.
@(require_results)
project_point_box :: proc(
	index: ^Collision_Index,
	projector: ^Tile_Projector,
	projected_anchor: ^Projected_Anchor,
	params: ^Point_Box_Params,
) -> Projected_Box {
	bx1, by1, bx2, by2 := expand_values(params.box_edges)

	if !params.pitch_with_map && !params.rotate_with_map {
		shift := params.shift.? or_else {}
		mult := params.viewport_scale * projected_anchor.perspective_ratio
		return Projected_Box {
			boundaries = {
				(bx1 + shift.x) * mult + projected_anchor.point.x,
				(by1 + shift.y) * mult + projected_anchor.point.y,
				(bx2 + shift.x) * mult + projected_anchor.point.x,
				(by2 + shift.y) * mult + projected_anchor.point.y,
			},
			all_points_occluded = projected_anchor.occluded,
		}
	}

	vec_east := [2]f32{1.0, 0.0}
	vec_south := [2]f32{0.0, 1.0}

	if params.rotate_with_map && !params.pitch_with_map {
		east := project_anchor(index, projector, {params.anchor.x + 1.0, params.anchor.y}, params.elevation)
		d := east.point - projected_anchor.point
		angle := libc.atan2f(d.y, d.x)
		sin, cos := support.sin_cos(angle)
		vec_east = {cos, sin}
		vec_south = {-sin, cos}
	} else if !params.rotate_with_map && params.pitch_with_map {
		east, south := tile_skew_vectors(&index.view)
		vec_east = ([2]f32)(east)
		vec_south = ([2]f32)(south)
	}

	base_point: [2]f32
	mult: f32
	if params.pitch_with_map {
		anchor := ([2]f64)(params.anchor)
		map_scale := tile_projector_map_aligned_scale_at(projector, &anchor)
		m := f32(params.map_tile_scale * map_scale)
		if params.apply_perspective_scale {
			distance_ratio :=
				projected_anchor.signed_distance_from_camera / f32(view_camera_to_center_distance(&index.view))
			m *= support.clamp_nan(0.5 + 0.5 * distance_ratio, 0.0, 4.0)
		}
		base_point, mult = params.anchor, m
	} else {
		base_point, mult = projected_anchor.point, params.viewport_scale * projected_anchor.perspective_ratio
	}

	if shift, ok := params.shift.?; ok {
		base_point += vec_east * (shift.x * mult) + vec_south * (shift.y * mult)
	}

	x_min := bx1 * mult
	x_max := bx2 * mult
	x_half := support.midpoint(x_min, x_max)
	y_min := by1 * mult
	y_max := by2 * mult
	y_half := support.midpoint(y_min, y_max)

	// 0--1--2
	// |     |
	// 7     3
	// |     |
	// 6--5--4
	offsets := [8][2]f32 {
		{x_min, y_min},
		{x_half, y_min},
		{x_max, y_min},
		{x_max, y_half},
		{x_max, y_max},
		{x_half, y_max},
		{x_min, y_max},
		{x_min, y_half},
	}

	any_visible := !params.pitch_with_map
	bounds := Collision_Boundaries{math.INF_F32, math.INF_F32, math.NEG_INF_F32, math.NEG_INF_F32}
	for offset in offsets {
		pt := base_point + vec_east * offset.x + vec_south * offset.y
		if params.pitch_with_map {
			p := project_anchor(index, projector, pt, params.elevation)
			any_visible |= !p.occluded
			pt = p.point
		}
		bounds[0] = support.min_num(bounds[0], pt.x)
		bounds[1] = support.min_num(bounds[1], pt.y)
		bounds[2] = support.max_num(bounds[2], pt.x)
		bounds[3] = support.max_num(bounds[3], pt.y)
	}

	return Projected_Box {
		boundaries = bounds,
		all_points_occluded = !any_visible if params.pitch_with_map else projected_anchor.occluded,
	}
}
