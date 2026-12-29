#+test
#+private file
package mln_engine

import "core:math"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

// The size in pixels of a view, or nil where it has none.
physical :: proc(width, height: u32, scale_factor: f64) -> Maybe(mln_style.Size) {
	extent := Logical_Extent {
		size         = mln_style.Size{width, height},
		scale_factor = scale_factor,
	}
	size, ok := logical_extent_physical_size(&extent)
	return size if ok else nil
}

@(test)
camera__map_view__tests__physical_size_rounds_to_the_nearest_pixel :: proc(t: ^testing.T) {
	testkit.begin(t)
	Size :: mln_style.Size
	// Browsers report 5/3 rounded to f32, at which 870 and 615 come a hair
	// short of whole pixels.
	five_thirds := f64(f32(5.0) / f32(3.0))
	testing.expect_value(t, physical(870, 615, five_thirds), Maybe(Size)(Size{1450, 1025}))
	testing.expect_value(t, physical(871, 616, five_thirds), Maybe(Size)(Size{1452, 1027}))
	testing.expect_value(t, physical(410, 731, 2.625), Maybe(Size)(Size{1076, 1919}))
	testing.expect_value(t, physical(1, 3, 0.25), Maybe(Size)(Size{0, 1}))
	testing.expect_value(t, physical(max(u32), 1, 1.0), Maybe(Size)(Size{max(u32), 1}))
	testing.expect_value(t, physical(0x8000_0000, 1, 2.0), Maybe(Size)(nil))
	testing.expect_value(t, physical(0, 1, 1.0), Maybe(Size)(nil))
	testing.expect_value(t, physical(1, 1, math.nan_f64()), Maybe(Size)(nil))
	testing.expect_value(t, physical(1, 1, 0.0), Maybe(Size)(nil))
}

// A point is past the horizon only of a flat map that shows it, past its far
// plane, and behind the camera at no distance.
@(test)
port__camera_geometry__a_tile_projector_tells_the_horizon :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		pitch: f64,
		globe: bool,
		past:  bool,
	}
	for c in ([]Case{{0.0, false, false}, {80.0, false, true}, {80.0, true, false}}) {
		view := Map_View {
			camera = CAMERA_DEFAULT,
			extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
			viewport = VIEWPORT_DEFAULT,
			projection = view_projection_vertical_perspective() if c.globe else view_projection_mercator(),
		}
		defer map_view_destroy(&view)
		view.camera.zoom = 4.0
		view.camera.pitch = c.pitch
		view.camera.fov = 40.0
		shown, err := map_view_to_view(&view)
		testing.expect(t, err == nil)
		defer view_destroy(&shown)
		tile := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(4, 8, 8)}
		projector := tile_projector_make(&shown, tile)
		testing.expect(t, projector.view == &shown && projector.tile_id == tile)
		far := view_far_z(&shown)
		testing.expect_value(t, tile_projector_is_past_mercator_horizon(&projector, far * 1.01), c.past)
		testing.expect(t, !tile_projector_is_past_mercator_horizon(&projector, far * 0.99))
		beyond := Projected_Tile_Point {
			signed_distance_from_camera = far * 1.01,
		}
		testing.expect_value(t, tile_projector_is_behind_camera_or_horizon(&projector, &beyond), c.past)
		beyond.occluded = true
		testing.expect(t, tile_projector_is_behind_camera_or_horizon(&projector, &beyond))
		at_the_camera := Projected_Tile_Point{}
		testing.expect(t, tile_projector_is_behind_camera_or_horizon(&projector, &at_the_camera))
		before := Projected_Tile_Point {
			signed_distance_from_camera = 1.0,
		}
		testing.expect(t, !tile_projector_is_behind_camera_or_horizon(&projector, &before))
	}
}

// A globe's view may be out as far as the planet's least size at the pole, less
// the rounding of a zoom; a flat map's only as far as the least zoom.
@(test)
port__camera_geometry__a_view_zooms_out_to_its_projections_floor :: proc(t: ^testing.T) {
	testkit.begin(t)
	globe := view_projection_vertical_perspective()
	defer view_projection_destroy(&globe)
	polar := view_projection_zoom_for_apparent(&globe, Apparent_Zoom(MIN_ZOOM), mln_style.LATITUDE_MAX)
	floor := f64(polar)
	Case :: struct {
		globe: bool,
		zoom:  f64,
		valid: bool,
	}
	cases := []Case {
		{true, floor, true},
		{true, floor - 5e-9, true},
		{true, floor - 2e-8, false},
		{false, MIN_ZOOM, true},
		{false, MIN_ZOOM - 5e-9, false},
		{false, MAX_ZOOM, true},
		{false, MAX_ZOOM + 1e-9, false},
	}
	for c in cases {
		view := Map_View {
			camera = CAMERA_DEFAULT,
			extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
			viewport = VIEWPORT_DEFAULT,
			projection = view_projection_vertical_perspective() if c.globe else view_projection_mercator(),
		}
		defer map_view_destroy(&view)
		view.camera.zoom = c.zoom
		view.camera.fov = 40.0
		state, err := map_view_to_state(&view)
		defer transform_state_destroy(&state)
		testing.expectf(t, (err == nil) == c.valid, "%v: %v", c, err)
	}
}
