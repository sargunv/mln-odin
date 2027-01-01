#+test
#+private file
package mln_engine

import "core:math"
import "core:sync"
import "core:testing"

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// How many projections `params` keeps.
cached_projections :: proc(params: ^Transform_Parameters) -> int {
	sync.guard(&params.tile_projections.mutex)
	return len(params.tile_projections.projections)
}

@(test)
draw__projection__tests__tile_projection_ubo_matches_projection_data_and_canonicalizes_zero_translate :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_set_limits(&transform, camera_limits_fixed()) == nil)
	testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
	center, center_err := mln_style.lat_lng_make(37.77, -122.42)
	testing.expect(t, center_err == nil)
	mercator_camera := Camera_Options {
		center  = center,
		zoom    = 12.0,
		bearing = 30.0,
		pitch   = 45.0,
	}
	transform_jump_to(&transform, &mercator_camera)
	mercator := view_clone(&transform.state.view)
	defer view_destroy(&mercator)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	globe_camera := Camera_Options {
		zoom = 2.0,
	}
	transform_jump_to(&transform, &globe_camera)
	globe := view_clone(&transform.state.view)
	defer view_destroy(&globe)

	Case :: struct {
		view: ^View, // Borrowed: valid until the test ends.
		tile: Unwrapped_Tile_ID,
	}
	cases := [?]Case{{&mercator, unwrapped_tile_id_make(12, 655, 1583)}, {&globe, unwrapped_tile_id_make(2, 0, 1)}}
	for c in cases {
		params := transform_parameters_make(c.view)
		defer transform_parameters_destroy(&params)
		none := tile_projection_ubo_for_transform(c.tile, &params, TILE_TRANSFORM_NONE)
		zero_map := tile_projection_ubo_for_transform(
		c.tile,
		&params,
		// `0h8000_0000` is -0.0.
		{translate = {f32(0h8000_0000), 0.0}, anchor = .Map, matrix_ = TILE_TRANSFORM_NONE.matrix_},
		)
		testing.expect_value(t, none, zero_map)
		// Both zero-translate variants share one cache entry.
		testing.expect_value(t, cached_projections(&params), 1)

		// Matches uncached `projection_data_ubo` directly.
		data := transform_parameters_projection_data_for_tile(&params, c.tile, false)
		expected := projection_data_ubo(&data)
		testing.expect_value(t, none, expected)

		// Non-zero translate with different anchors produces distinct UBOs.
		shifted_vp := tile_projection_ubo_for_transform(
			c.tile,
			&params,
			{translate = {10.0, -5.0}, anchor = .Viewport, matrix_ = TILE_TRANSFORM_NONE.matrix_},
		)
		shifted_map := tile_projection_ubo_for_transform(
			c.tile,
			&params,
			{translate = {10.0, -5.0}, anchor = .Map, matrix_ = TILE_TRANSFORM_NONE.matrix_},
		)
		testing.expect(t, shifted_vp != none)
		testing.expect(t, shifted_vp != shifted_map)
		testing.expect_value(t, cached_projections(&params), 3)
	}
}

// Each `_match_rust` test asks what the oracle asked of the same pseudo-random
// views, tiles and placements, in its order, and compares, per proc, the hash
// of the bits of the answers with the one that the oracle printed.

// The generator of the operations that the oracle draws too.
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

// FNV-1a of an operation's results.
Hash :: distinct u64

HASH_START :: Hash(0xcbf29ce484222325)

hash_u64 :: proc(h: ^Hash, value: u64) {
	for i in uint(0) ..< 8 {
		h^ = (h^ ~ Hash(value >> (8 * i) & 0xff)) * 0x100000001b3
	}
}

// Every NaN hashes alike.
hash_f64s :: proc(h: ^Hash, values: ..f64) {
	for value in values {
		hash_u64(h, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
	}
}

hash_f32s :: proc(h: ^Hash, values: []f32) {
	for value in values {
		hash_u64(h, 0x7fc00000 if math.is_nan(value) else u64(transmute(u32)value))
	}
}

hash_ubo :: proc(h: ^Hash, ubo: mln_gfx.Projection_UBO) {
	ubo := ubo
	hash_f32s(h, ubo.matrix_[:])
	hash_f32s(h, ubo.fallback_matrix[:])
	hash_f32s(h, ubo.tile_mercator_coords[:])
	hash_f32s(h, ubo.clipping_plane[:])
	hash_f32s(h, {ubo.projection_transition, ubo.depth_offset})
	hash_f32s(h, ubo.translate[:])
	hash_f32s(h, ubo.anchor[:])
	hash_f32s(h, ubo.anchor_angles[:])
}

hash_matrix :: proc(h: ^Hash, m: ^matrix[4, 4]f64) {
	for column in 0 ..< 4 {
		for row in 0 ..< 4 {
			hash_f64s(h, m[row, column])
		}
	}
}

random_insets :: proc(r: ^Rng) -> Edge_Insets {
	if rng_below(r, 2) == 0 {
		return {}
	}
	top := rng_f64(r, 0.0, 100.0)
	left := rng_f64(r, 0.0, 100.0)
	bottom := rng_f64(r, 0.0, 100.0)
	right := rng_f64(r, 0.0, 100.0)
	return Edge_Insets{top = top, left = left, bottom = bottom, right = right}
}

random_orientation :: proc(r: ^Rng) -> North_Orientation {
	switch rng_below(r, 12) {
	case 0:
		return .Rightwards
	case 1:
		return .Downwards
	case 2:
		return .Leftwards
	}
	return {}
}

OBLIQUE :: Camera_Projection_Oblique {
	height_offset = {0.3, -0.7},
}

// Takes ownership of `projection`.
random_params :: proc(r: ^Rng, projection: View_Projection) -> View_Params {
	params := view_params_make()
	view_projection_destroy(&params.projection)
	params.projection = projection
	width := u32(100 + rng_below(r, 1500))
	height := u32(100 + rng_below(r, 1200))
	params.size = {0, height} if rng_below(r, 100) == 0 else {width, height}
	params.padding = random_insets(r)
	params.north_orientation = random_orientation(r)
	if rng_below(r, 20) == 0 {
		params.camera_projection = OBLIQUE
	}
	pose := &params.pose
	x := rng_f64(r, -0.7, 0.7)
	y := rng_f64(r, -0.45, 0.45)
	pose.center_point = {x, y}
	if rng_below(r, 3) == 0 {
		pose.center_altitude = rng_f64(r, -300.0, 4000.0)
	}
	if rng_below(r, 4) == 0 {
		pose.scale = zoom_scale(rng_f64(r, -1.0, 5.0))
	} else {
		pose.scale = zoom_scale(rng_f64(r, 4.0, 18.0))
	}
	if rng_below(r, 3) != 0 {
		pose.bearing = rng_f64(r, -3.2, 3.2)
	}
	if rng_below(r, 5) != 0 {
		pose.pitch = rng_f64(r, 1.5, 1.6) if rng_below(r, 8) == 0 else rng_f64(r, -0.2, 1.5)
	}
	if rng_below(r, 4) == 0 {
		pose.roll = rng_f64(r, -3.2, 3.2)
	}
	if rng_below(r, 4) == 0 {
		pose.fov = rng_f64(r, 0.1, 2.0)
	}
	return params
}

// What the oracle asks, as its `ASKED` names it.
Question :: enum {
	Data,
	Ubo,
	Ubo_With_Depth,
	Extrude,
	Relative,
	Inv_W,
	Clip_Depth,
}

// Asks each question of one random view and four of its tiles. Takes ownership
// of `projection`.
ask :: proc(r: ^Rng, h: ^[Question]Hash, projection: View_Projection) {
	view := view_make(random_params(r, projection))
	defer view_destroy(&view)
	transform_params := transform_parameters_make(&view)
	defer transform_parameters_destroy(&transform_params)
	light: Evaluated_Light
	terrain := rng_below(r, 2) == 0
	clip_depth: mln_gfx.Clip_Depth_Range = .Zero_To_One if rng_below(r, 2) == 0 else .Negative_One_To_One
	frame := Layer_Frame {
		view             = &view,
		transform_params = &transform_params,
		light            = &light,
		terrain          = terrain,
		clip_depth       = clip_depth,
		into             = Draws_Into_Map{},
	}
	slope, intercept := ground_inv_w(&frame)
	hash_f32s(&h[.Inv_W], {slope.x, slope.y, intercept})
	for _ in 0 ..< 4 {
		z := u8(rng_below(r, 18))
		side := u32(1) << z
		x, y: u32
		if rng_below(r, 3) == 0 {
			x = u32(rng_below(r, u64(side)))
			y = u32(rng_below(r, u64(side)))
		} else {
			at :: proc(v: f64, side: u32) -> u32 {
				return min(
					support.saturating_cast(u32, support.max_num(math.floor((v + 0.5) * f64(side)), 0.0)),
					side - 1,
				)
			}
			center := view_params(&view).pose.center_point
			x, y = at(center.x, side), at(center.y, side)
		}
		tile := Unwrapped_Tile_ID{i16(rng_below(r, 3) - 1), {z = z, x = x, y = y}}
		transform: Tile_Transform
		switch rng_below(r, 4) {
		case 0:
		case 1:
			transform.translate.x = f32(rng_f64(r, -20.0, 20.0))
		case:
			transform.translate.x = f32(rng_f64(r, -20.0, 20.0))
			transform.translate.y = f32(rng_f64(r, -20.0, 20.0))
		}
		transform.anchor = .Map if rng_below(r, 2) == 0 else .Viewport
		transform.matrix_ = Tile_Matrix(rng_below(r, 3))
		data := tile_projection(tile, &frame, transform)
		hash_matrix(&h[.Data], &data.main_matrix)
		hash_matrix(&h[.Data], &data.fallback_matrix)
		hash_f64s(&h[.Data], ..data.tile_mercator_coords[:])
		hash_f64s(&h[.Data], ..data.clipping_plane[:])
		hash_f64s(&h[.Data], data.projection_transition, data.depth_offset, data.translate.x, data.translate.y)
		hash_f64s(&h[.Data], ..data.sphere_anchor[:])
		hash_f64s(&h[.Data], ..data.sphere_anchor_angles[:])
		hash_ubo(&h[.Ubo], tile_projection_ubo(tile, &frame, transform))
		// A frame's tile has its own, for a draw without a translation.
		drawn := render_tile_of_tile_id(tile, unwrapped_tile_id_overscale_to(tile, tile.canonical.z), false)
		render_tile_set_projection(&drawn, &transform_params)
		assert(drawn.projection_ubo != nil)
		assert(
			frame_tile_projection_ubo(frame_tile_empty(No_Tiles, &drawn), &frame) ==
			tile_projection_ubo(tile, &frame, TILE_TRANSFORM_NONE),
		)
		volume := rng_below(r, 2) == 0
		setback := 0.0 if rng_below(r, 3) == 0 else rng_f64(r, -0.01, 0.01)
		hash_ubo(&h[.Ubo_With_Depth], tile_projection_ubo_with_depth(tile, &frame, transform, volume, setback))
		hash_f32s(&h[.Extrude], {globe_extrude_scale(&view, tile)})
		origin_x := rng_f64(r, -0.1, 1.1)
		origin_y := rng_f64(r, -0.1, 1.1)
		origin_z := rng_f64(r, -500.0, 9000.0)
		relative := camera_relative_projection(&frame, {origin_x, origin_y, origin_z}, volume)
		hash_f32s(&h[.Relative], relative[:])
		clipped := data.main_matrix
		zero_to_one_clip_z(&clipped)
		hash_matrix(&h[.Clip_Depth], &clipped)
	}
}

expect_answers :: proc(
	t: ^testing.T,
	count: int,
	seed: u64,
	projection: proc(r: ^Rng) -> View_Projection,
	expected: [Question]Hash,
) {
	r := Rng(seed)
	h: [Question]Hash
	for &hash in h {
		hash = HASH_START
	}
	for _ in 0 ..< count {
		defer free_all(context.temp_allocator)
		ask(&r, &h, projection(&r))
	}
	for hash, question in h {
		testing.expectf(
			t,
			testkit.golden_hash(hash, expected[question]),
			"%v: got %#16x, not %#16x",
			question,
			hash,
			expected[question],
		)
	}
}

@(test)
port__draw__projection__mercator_tiles_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_answers(
		t,
		4000,
		0x1234_5678_9abc_def1,
		proc(r: ^Rng) -> View_Projection {return view_projection_mercator()},
		{
			.Data = 0x48c5887df06ac5ab,
			.Ubo = 0x846143fc4f09b5df,
			.Ubo_With_Depth = 0x98903bb934d8e6c3,
			.Extrude = 0x3258c146b6d0c8f6,
			.Relative = 0x533ac6b07964b7a2,
			.Inv_W = 0xfafd1bbd72fd0caf,
			.Clip_Depth = 0x4e627b59bb4743d9,
		},
	)
}

@(test)
port__draw__projection__globe_tiles_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_answers(
		t,
		3000,
		0x2234_5678_9abc_def1,
		proc(r: ^Rng) -> View_Projection {return view_projection_vertical_perspective()},
		{
			.Data = 0x90e3748fd53012d5,
			.Ubo = 0x9c867b8f58d49b50,
			.Ubo_With_Depth = 0x2c6edf0c39e3b472,
			.Extrude = 0x862444ecec1eb1f1,
			.Relative = 0x011277a3bf49d793,
			.Inv_W = 0x61abc971625950ae,
			.Clip_Depth = 0x409f11dc8de2f4cd,
		},
	)
}

@(test)
port__draw__projection__transition_tiles_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_answers(t, 3000, 0x3234_5678_9abc_def1, proc(r: ^Rng) -> View_Projection {
		between, err := view_projection_between(
			mln_style.map_projection_vertical_perspective(),
			mln_style.map_projection_mercator(),
			rng_f64(r, 0.0, 1.0),
		)
		assert(err == nil)
		return between
	}, {
		.Data = 0xcc58a908c7333700,
		.Ubo = 0xa57f3ab8b45f4312,
		.Ubo_With_Depth = 0xd8f357aaa2f9a02b,
		.Extrude = 0x51eb32fb6450335f,
		.Relative = 0x0b2671ba1b155c4c,
		.Inv_W = 0x8d76a89d8df9e9c9,
		.Clip_Depth = 0x265a99a864c28b6d,
	})
}

// The next frame's projections take the storage of the last one's, and none of
// its answers.
@(test)
port__draw__projection__recycled_projections_are_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := view_make(view_params_make())
	defer view_destroy(&view)
	params := transform_parameters_make(&view)
	defer transform_parameters_destroy(&params)
	_ = tile_projection_ubo_for_transform(unwrapped_tile_id_make(0, 0, 0), &params, TILE_TRANSFORM_NONE)
	capacity := cap(params.tile_projections.projections)
	testing.expect_value(t, cached_projections(&params), 1)
	params.tile_projections = tile_projections_recycle(params.tile_projections)
	testing.expect_value(t, cached_projections(&params), 0)
	testing.expect_value(t, cap(params.tile_projections.projections), capacity)
}

// On the flat map the anchor holds the clipping plane's constant alone.
@(test)
port__draw__projection__a_flat_anchor_holds_the_planes_constant :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := PROJECTION_DATA_DEFAULT
	data.clipping_plane = {1.0, 2.0, 3.0, 4.0}
	ubo := projection_data_ubo(&data)
	testing.expect_value(t, ubo.anchor, [4]f32{0.0, 0.0, 0.0, 4.0})
	data.sphere_anchor = {1.0, 10.0, 100.0}
	ubo = projection_data_ubo(&data)
	testing.expect_value(t, ubo.anchor, [4]f32{1.0, 10.0, 100.0, 325.0})
}

// A translation along either axis alone moves the tile.
@(test)
port__draw__projection__either_axis_translates :: proc(t: ^testing.T) {
	testkit.begin(t)
	view_params_ := view_params_make()
	view_params_.size = {512, 512}
	view := view_make(view_params_)
	defer view_destroy(&view)
	params := transform_parameters_make(&view)
	defer transform_parameters_destroy(&params)
	tile := unwrapped_tile_id_make(0, 0, 0)
	still := tile_projection_ubo_for_transform(tile, &params, TILE_TRANSFORM_NONE)
	for translate in ([2][2]f32{{5.0, 0.0}, {0.0, 5.0}}) {
		moved := tile_projection_ubo_for_transform(tile, &params, {translate, .Map, .Main})
		testing.expect(t, moved.matrix_ != still.matrix_)
		testing.expect_value(t, cached_projections(&params), 2 if translate.x != 0.0 else 3)
	}
}
