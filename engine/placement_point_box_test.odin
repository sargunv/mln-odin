#+test
#+private file
package mln_engine

import "core:math"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

@(test)
placement__point_box__tests__horizontal_only_border_crossing_reports_positive_section_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile := Collision_Boundaries{0, 0, 512, 512}
	box_crossing_top := Collision_Boundaries{100, -10, 200, 30}
	hit := intersect_tile_edges(&box_crossing_top, &tile)
	testing.expect_value(t, hit.flags, Tile_Borders{.Horizontal})
	testing.expect_value(t, hit.min_section_length, 10)
}

@(test)
placement__point_box__tests__corner_border_crossing_takes_smaller_section_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile := Collision_Boundaries{0, 0, 512, 512}
	corner := Collision_Boundaries{-15, -6, 25, 40}
	hit := intersect_tile_edges(&corner, &tile)
	testing.expect_value(t, hit.flags, Tile_Borders{.Vertical, .Horizontal})
	testing.expect_value(t, hit.min_section_length, 6)
}

@(test)
placement__point_box__tests__opacity_state_steps_and_settles :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, opacity_state_is_settled(opacity_state_make(true, true)))
	testing.expect(t, opacity_state_is_hidden(opacity_state_make(false, false)))
	faded := opacity_state_from_prev(opacity_state_make(false, false), 0.5, false)
	testing.expect(t, opacity_state_is_hidden(faded))
	fading_in := opacity_state_from_prev(opacity_state_make(true, false), 0.25, true)
	testing.expect_value(t, fading_in.opacity, 0.25)
	testing.expect(t, !opacity_state_is_settled(fading_in))
}

@(test)
port__placement__point_box__opacities_stop_at_their_targets :: proc(t: ^testing.T) {
	testkit.begin(t)
	placed, hidden := opacity_state_make(true, true), opacity_state_make(false, true)
	testing.expect_value(t, placed, Opacity_State{opacity = 1, placed = true})
	testing.expect_value(t, hidden, Opacity_State{opacity = 0, placed = false})
	testing.expect_value(t, opacity_state_make(true, false), Opacity_State{opacity = 0, placed = true})
	// A step goes towards the state it steps from, and turns afterwards.
	testing.expect_value(t, opacity_state_from_prev(placed, 0.25, false), Opacity_State{opacity = 1, placed = false})
	leaving := opacity_state_from_prev({opacity = 1, placed = false}, 0.25, true)
	testing.expect_value(t, leaving, Opacity_State{opacity = 0.75, placed = true})
	testing.expect_value(t, opacity_state_from_prev(hidden, 0.25, true), Opacity_State{opacity = 0, placed = true})
	testing.expect(t, !opacity_state_is_settled(leaving) && !opacity_state_is_hidden(leaving))
	testing.expect(t, !opacity_state_is_hidden({opacity = 0, placed = true}))
	testing.expect(t, opacity_state_is_settled({opacity = 0, placed = false}))
	testing.expect(t, !opacity_state_is_settled({opacity = 1, placed = false}))
}

// A distance to an edge that is NaN, as a projection behind the camera makes,
// is `min`'s first operand, which casts to 0: no section.
@(test)
port__placement__point_box__a_nan_edge_crosses_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	nan := math.nan_f32()
	bounds := Collision_Boundaries{-10, -10, 20, 20}
	no_left := Collision_Boundaries{nan, nan, 10, 10}
	testing.expect_value(
		t,
		intersect_tile_edges(&bounds, &no_left),
		Intersect_Status{flags = {.Horizontal, .Vertical}, min_section_length = 10},
	)
	// The first operand of `min`, `edge - start`, is a number where only the
	// box's end is NaN, and stands for both.
	no_end := Collision_Boundaries{-10, -4, nan, nan}
	tile := Collision_Boundaries{0, 0, 512, 512}
	testing.expect_value(
		t,
		intersect_tile_edges(&no_end, &tile),
		Intersect_Status{flags = {.Horizontal, .Vertical}, min_section_length = 4},
	)
	no_edges := Collision_Boundaries{nan, nan, nan, nan}
	testing.expect(t, !intersect_status_intersects(intersect_tile_edges(&bounds, &no_edges)))
	// A section shorter than a pixel is none.
	close_ := Collision_Boundaries{-0.75, -0.75, 20, 20}
	testing.expect_value(t, intersect_tile_edges(&close_, &tile), Intersect_Status{})
}

@(test)
port__placement__point_box__a_placed_tile_is_its_render_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	id := Unwrapped_Tile_ID{1, mln_style.canonical_tile_id_make(3, 2, 5)}
	tile := render_tile_of_data_id(id, data_tile_id_make(4, id.canonical), true)
	// Its mask is whole and so owns nothing to destroy.
	tile.projection.projection_transition = 0.5
	tile.matrix_[0, 3] = 7
	placed := placed_tile_make(&tile)
	testing.expect_value(t, placed.id, id)
	testing.expect_value(t, placed.overscaled_id, render_tile_overscaled_tile_id(&tile))
	testing.expect_value(t, placed.overscaled_id.overscaled_z, 4)
	testing.expect(t, placed.hold_for_fade)
	testing.expect(t, placed.projection == tile.projection && placed.matrix_ == tile.matrix_)
}

// Each `_match_rust` test answers for the pseudo-random views, tiles and boxes
// that the oracle draws in the same order, and compares the hash of the bits of
// each function's answers with the oracle's.
Rng :: distinct u64

rng_next :: proc(r: ^Rng) -> u64 {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return u64(r^)
}

rng_below :: proc(r: ^Rng, n: u64) -> int {
	return int((rng_next(r) >> 20) % n)
}

rng_f64 :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	unit := f64(rng_next(r) >> 11) / f64(u64(1) << 53)
	return lo + unit * (hi - lo)
}

rng_f32 :: proc(r: ^Rng, lo, hi: f64) -> f32 {
	return f32(rng_f64(r, lo, hi))
}

// FNV-1a.
Hash :: distinct u64

HASH_START :: Hash(0xcbf29ce484222325)

hash_u64 :: proc(h: ^Hash, v: u64) {
	for shift := uint(0); shift < 64; shift += 8 {
		h^ = (h^ ~ Hash(v >> shift & 0xff)) * 0x100000001b3
	}
}

hash_f64s :: proc(h: ^Hash, values: ..f64) {
	for v in values {
		hash_u64(h, 0x7ff8000000000000 if v != v else transmute(u64)v)
	}
}

hash_f32s :: proc(h: ^Hash, values: ..f32) {
	for v in values {
		hash_u64(h, 0x7fc00000 if v != v else u64(transmute(u32)v))
	}
}

Boxes_Group :: enum {
	Skew,
	Tile,
	Anchor,
	Box,
	Bounds,
	Edges,
}

boxes_match_rust :: proc(
	t: ^testing.T,
	seed: u64,
	projection: proc(r: ^Rng) -> View_Projection,
	expected: [Boxes_Group]Hash,
) {
	r := Rng(seed)
	h: [Boxes_Group]Hash
	for &hash in h {
		hash = HASH_START
	}
	for _ in 0 ..< 4_000 {
		map_view := Map_View {
			camera     = CAMERA_DEFAULT,
			viewport   = VIEWPORT_DEFAULT,
			projection = projection(&r),
		}
		defer map_view_destroy(&map_view)
		width := 100 + u32(rng_below(&r, 1500))
		height := 100 + u32(rng_below(&r, 1200))
		map_view.extent = Logical_Extent {
			size         = {width, height},
			scale_factor = 1.0,
		}
		camera := &map_view.camera
		lat := rng_f64(&r, -80.0, 80.0)
		lon := rng_f64(&r, -180.0, 180.0)
		camera.center = mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
		camera.fov = 40.0
		camera.zoom = rng_f64(&r, 0.0, 6.0)
		camera.pitch = 0.0 if rng_below(&r, 4) == 0 else rng_f64(&r, 0.0, 85.0)
		camera.bearing = rng_f64(&r, -180.0, 180.0)
		camera.roll = 0.0 if rng_below(&r, 2) == 0 else rng_f64(&r, -90.0, 90.0)
		state, err := map_view_to_state(&map_view)
		if !testing.expectf(t, err == nil, "no state: %v", err) {
			return
		}
		defer transform_state_destroy(&state)
		view := &state.view
		mode: Map_Mode = .Tile if rng_below(&r, 4) == 0 else .Static
		index := collision_index_make(view, mode)
		defer collision_index_destroy(&index)

		east, south := tile_skew_vectors(view)
		hash_f64s(&h[.Skew], east.x, east.y, south.x, south.y)

		z := u8(rng_below(&r, 4))
		x := u32(rng_below(&r, 1 << z))
		y := u32(rng_below(&r, 1 << z))
		wrap := i16(rng_below(&r, 3)) - 1
		id := Unwrapped_Tile_ID{wrap, mln_style.canonical_tile_id_make(z, x, y)}
		data := view_projection_data(view, id)
		projector := tile_projector_make(view, id)
		tile := project_tile_boundaries(&index, &data.main_matrix)
		hash_f32s(&h[.Tile], ..tile[:])

		for _ in 0 ..< 8 {
			params: Point_Box_Params
			params.anchor.x = rng_f32(&r, -1000.0, 9000.0)
			params.anchor.y = rng_f32(&r, -1000.0, 9000.0)
			params.elevation = 0.0 if rng_below(&r, 2) == 0 else rng_f32(&r, -500.0, 5000.0)
			projected := project_anchor(&index, &projector, params.anchor, params.elevation)
			hash_f32s(
				&h[.Anchor],
				projected.point.x,
				projected.point.y,
				projected.perspective_ratio,
				projected.signed_distance_from_camera,
			)
			hash_u64(&h[.Anchor], u64(projected.occluded))

			params.box_edges[0] = rng_f32(&r, -200.0, 100.0)
			params.box_edges[1] = rng_f32(&r, -200.0, 100.0)
			params.box_edges[2] = params.box_edges[0] + rng_f32(&r, -5.0, 200.0)
			params.box_edges[3] = params.box_edges[1] + rng_f32(&r, -5.0, 200.0)
			params.pitch_with_map = rng_below(&r, 2) == 0
			params.rotate_with_map = rng_below(&r, 2) == 0
			params.viewport_scale = rng_f32(&r, 0.25, 4.0)
			params.map_tile_scale = rng_f64(&r, 0.1, 32.0)
			params.apply_perspective_scale = rng_below(&r, 2) == 0
			if rng_below(&r, 2) != 0 {
				shift: [2]f32
				shift.x = rng_f32(&r, -50.0, 50.0)
				shift.y = rng_f32(&r, -50.0, 50.0)
				params.shift = shift
			}
			found := project_point_box(&index, &projector, &projected, &params)
			hash_f32s(&h[.Box], ..found.boundaries[:])
			hash_u64(&h[.Box], u64(found.all_points_occluded))

			b := found.boundaries
			bounds := Grid_Aabb {
				min = {b[0], b[1]},
				max = {b[2], b[3]},
			}
			hash_u64(&h[.Bounds], u64(collision_index_is_offscreen(&index, &bounds)))
			hash_u64(&h[.Bounds], u64(collision_index_is_inside_grid(&index, &bounds)))
			box, _ := collision_index_to_viewport(&index, bounds).(Grid_Aabb)
			hash_f32s(&h[.Bounds], box.min.x, box.min.y, box.max.x, box.max.y)
			circle, _ := collision_index_to_viewport(
				&index,
				Shape_Circle{center = projected.point, radius = params.viewport_scale},
			).(Shape_Circle)
			hash_f32s(&h[.Bounds], circle.center.x, circle.center.y, circle.radius)

			status := intersect_tile_edges(&found.boundaries, &tile)
			hash_u64(&h[.Edges], u64(transmute(u8)status.flags))
			hash_u64(&h[.Edges], u64(u32(status.min_section_length)))
			hash_u64(&h[.Edges], u64(intersect_status_intersects(status)))
		}
	}
	for hash, group in h {
		testing.expectf(
			t,
			testkit.golden_hash(hash, expected[group]),
			"%v: %#016x, not %#016x",
			group,
			u64(hash),
			u64(expected[group]),
		)
	}
}

@(test)
port__placement__point_box__mercator_boxes_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	boxes_match_rust(t, 0x1234_5678_9abc_def1, proc(_: ^Rng) -> View_Projection {
		return view_projection_mercator()
	}, {
		.Skew = 0x7e9d94fede1692a4,
		.Tile = 0x9df391e252ef227d,
		.Anchor = 0x32e218381b665590,
		.Box = 0x1d145eefa00fe786,
		.Bounds = 0xc6b90c5da7bc2111,
		.Edges = 0xa1974cdc150c726f,
	})
}

@(test)
port__placement__point_box__globe_boxes_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	boxes_match_rust(t, 0x2234_5678_9abc_def1, proc(_: ^Rng) -> View_Projection {
		return view_projection_vertical_perspective()
	}, {
		.Skew = 0x7823d00a35946474,
		.Tile = 0x7004be2b0466988c,
		.Anchor = 0xae3b4ec31606a2f6,
		.Box = 0x506d75d59705057d,
		.Bounds = 0x4bc60b6c6d051057,
		.Edges = 0xdf7edc7cd3df1bc0,
	})
}

@(test)
port__placement__point_box__transition_boxes_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	boxes_match_rust(t, 0x3234_5678_9abc_def1, proc(r: ^Rng) -> View_Projection {
		blend, _ := view_projection_between(
			mln_style.map_projection_vertical_perspective(),
			mln_style.map_projection_mercator(),
			rng_f64(r, 0.0, 1.0),
		)
		return blend
	}, {
		.Skew = 0x898ab7da441cf6f0,
		.Tile = 0x593449e5a933dd99,
		.Anchor = 0xc8c1096cbdb55d05,
		.Box = 0x26cb1c05e59e9ca2,
		.Bounds = 0x79f66d23d799c784,
		.Edges = 0xddb2731e778fb276,
	})
}
