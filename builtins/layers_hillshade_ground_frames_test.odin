#+test
#+private file
package mln_builtins

import "base:runtime"
import "core:math"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

PI :: f64(math.PI)

// A converter of two procs: a place's longitude and latitude to a point's x and
// y, and back.
//
// Make it with `fn_converter_create`.
Fn_Converter :: struct {
	crs_converter: mln_style.Crs_Converter,
	forward:       proc(lng_lat: [2]f64) -> [2]f64,
	inverse:       proc(point: [2]f64) -> [2]f64,
	allocator:     runtime.Allocator,
}

@(rodata)
fn_converter_vtable := mln_style.Crs_Converter_VTable {
	forward = fn_converter_forward,
	inverse = fn_converter_inverse,
	destroy = fn_converter_destroy,
}

fn_converter_create :: proc(
	forward: proc(lng_lat: [2]f64) -> [2]f64,
	inverse: proc(point: [2]f64) -> [2]f64,
	allocator := context.allocator,
) -> ^mln_style.Crs_Converter {
	self := new(Fn_Converter, allocator)
	self^ = {
		crs_converter = {vtable = &fn_converter_vtable},
		forward = forward,
		inverse = inverse,
		allocator = allocator,
	}
	return &self.crs_converter
}

fn_converter_destroy :: proc(converter: ^mln_style.Crs_Converter) {
	self := container_of(converter, Fn_Converter, "crs_converter")
	free(self, self.allocator)
}

fn_converter_forward :: proc(
	converter: ^mln_style.Crs_Converter,
	coords: []mln_style.Crs_Lat_Lng,
	out: []mln_style.Crs_Point,
) {
	self := container_of(converter, Fn_Converter, "crs_converter")
	for i in 0 ..< min(len(out), len(coords)) {
		position := self.forward({coords[i].longitude, coords[i].latitude})
		out[i] = mln_style.Crs_Point{position.x, position.y}
	}
}

fn_converter_inverse :: proc(
	converter: ^mln_style.Crs_Converter,
	points: []mln_style.Crs_Point,
	out: []mln_style.Crs_Lat_Lng,
) {
	self := container_of(converter, Fn_Converter, "crs_converter")
	for i in 0 ..< min(len(out), len(points)) {
		lng_lat := self.inverse({points[i].x, points[i].y})
		out[i] = mln_style.Crs_Lat_Lng{lng_lat.y, lng_lat.x}
	}
}

// The world mapping of `crs`. Takes ownership of `crs`; free the result with
// `mln_style.world_mapping_destroy`.
mapping_of :: proc(crs: mln_style.Crs) -> mln_style.World_Mapping {
	return mln_style.world_mapping_make(support.arc_create(crs, mln_style.crs_destroy))
}

// The caller frees it with `mln_style.world_mapping_destroy`.
equirectangular :: proc() -> mln_style.World_Mapping {
	crs := mln_style.crs_identity()
	delete(crs.name, crs.name_allocator)
	crs.name = strings.clone("test:equirectangular", crs.name_allocator)
	crs.meters_per_unit = PI * mln_style.MEAN_EARTH_RADIUS_M / 180.0
	crs.distance_metric = mln_style.DISTANCE_METRIC_EARTH
	return mapping_of(crs)
}

// The caller frees it with `mln_style.world_mapping_destroy`.
north_polar_stereographic :: proc() -> mln_style.World_Mapping {
	R :: f64(6_378_137.0)
	return mapping_of(mln_style.crs_make("test:north-polar", fn_converter_create(proc(lng_lat: [2]f64) -> [2]f64 {
			lng, lat := lng_lat.x, lng_lat.y
			lambda, rho := lng * PI / 180.0, 2.0 * R * support.tan(PI / 4.0 - lat * PI / 360.0)
			sin, cos := support.sin_cos(lambda)
			return {rho * sin, -rho * cos}
		}, proc(point: [2]f64) -> [2]f64 {
			x, y := point.x, point.y
			return {
				support.atan2(x, -y) * 180.0 / PI,
				90.0 - support.atan(support.hypot(x, y) / (2.0 * R)) * 360.0 / PI,
			}
		}), mln_style.Tile_Matrix_Set{mln_style.Crs_Point{-4_194_304.0, 4_194_304.0}, 8_388_608.0}, {-53.0, 90.0}))
}

@(test)
layers__hillshade__ground_frames__tests__a_hillshade_on_mercator_scales_by_cos_lat_and_planar_takes_the_squares_axes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	tile := mln_style.canonical_tile_id_make(3, 2, 1)
	mercator_world := mln_style.World_Mapping{}
	mercator := hillshade_ground_frames(tile, &mercator_world)
	log2_cos :: proc(latitude: f64) -> f64 {
		return support.log2(math.cos(math.to_radians(latitude)))
	}
	north := -f32(log2_cos(mln_style.lat_lng_from_unwrapped_tile(3, 2, 1, 0).lat))
	south := -f32(log2_cos(mln_style.lat_lng_from_unwrapped_tile(3, 2, 2, 0).lat))
	Case :: struct {
		frame:    [4]f32,
		expected: f32,
	}
	for c in ([?]Case{{mercator.map_.corners[0], north}, {mercator.map_.corners[1], north}, {mercator.map_.corners[2], south}, {mercator.map_.corners[3], south}}) {
		testkit.expect_relative_eq(
			t,
			c.frame,
			[4]f32{0.0, -1.0, c.expected, c.expected},
			max_relative = 1e-5,
			epsilon = 1e-6,
		)
	}
	testing.expect_value(t, mercator.map_, mercator.viewport)

	z0 := hillshade_ground_frames(mln_style.canonical_tile_id_make(0, 0, 0), &mercator_world).map_
	pole_log_stretch := -f32(log2_cos(mln_style.LATITUDE_MAX))
	for corner in z0.corners {
		testkit.expect_relative_eq(
			t,
			corner,
			[4]f32{0.0, -1.0, pole_log_stretch, pole_log_stretch},
			max_relative = 1e-5,
		)
	}
	eq_east := support.exp2(z0.corners[0][2] + z0.scale_curve[0])
	eq_north := support.exp2(z0.corners[0][3] + z0.scale_curve[1])
	testkit.expect_relative_eq(t, eq_east, f32(1.0), max_relative = 1e-5)
	testkit.expect_relative_eq(t, eq_north, f32(1.0), max_relative = 1e-5)

	planar_world := mapping_of(mln_style.crs_identity())
	defer mln_style.world_mapping_destroy(&planar_world)
	planar := hillshade_ground_frames(tile, &planar_world)
	testkit.expect_abs_diff_eq(t, planar.map_.scale_curve, [2]f32{0.0, 0.0}, epsilon = 1e-6)
	square := HILLSHADE_SQUARE_AXES
	for frame in planar.map_.corners {
		testkit.expect_abs_diff_eq(t, frame, square.corners[0], epsilon = 1e-6)
	}
}

@(test)
layers__hillshade__ground_frames__tests__a_hillshade_in_an_equirectangular_projection_stretches_east_with_the_latitude :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	world := equirectangular()
	defer mln_style.world_mapping_destroy(&world)
	corners := hillshade_ground_frames(mln_style.canonical_tile_id_make(3, 2, 1), &world).map_.corners
	top_left, top_right, bottom_left, bottom_right := corners[0], corners[1], corners[2], corners[3]
	east :: proc(latitude: f64) -> f32 {
		return -f32(support.log2(math.cos(math.to_radians(latitude))))
	}
	Case :: struct {
		frame:    [4]f32,
		latitude: f64,
	}
	for c in ([?]Case{{top_left, 67.5}, {top_right, 67.5}, {bottom_left, 45.0}, {bottom_right, 45.0}}) {
		testkit.expect_relative_eq(
			t,
			c.frame,
			[4]f32{0.0, -1.0, east(c.latitude), 0.0},
			max_relative = 1e-4,
			epsilon = 1e-6,
		)
	}
}

@(test)
layers__hillshade__ground_frames__tests__a_hillshade_corner_on_a_cylindrical_pole_takes_the_tiles_center_frame :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	world := equirectangular()
	defer mln_style.world_mapping_destroy(&world)
	corners := hillshade_ground_frames(mln_style.canonical_tile_id_make(1, 0, 0), &world).map_.corners
	top_left, top_right, bottom_left, bottom_right := corners[0], corners[1], corners[2], corners[3]
	center := [4]f32{0.0, -1.0, -f32(support.log2(math.cos(math.to_radians(f64(45.0))))), 0.0}
	square := HILLSHADE_SQUARE_AXES
	testkit.expect_relative_eq(t, top_left, center, max_relative = 1e-4, epsilon = 1e-6)
	testkit.expect_relative_eq(t, top_right, center, max_relative = 1e-4, epsilon = 1e-6)
	testkit.expect_relative_eq(t, bottom_left, square.corners[0], max_relative = 1e-4, epsilon = 1e-6)
	testkit.expect_relative_eq(t, bottom_right, square.corners[0], max_relative = 1e-4, epsilon = 1e-6)
}

@(test)
layers__hillshade__ground_frames__tests__a_hillshade_in_a_polar_projection_points_each_corner_at_the_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	world := north_polar_stereographic()
	defer mln_style.world_mapping_destroy(&world)
	frames := hillshade_ground_frames(mln_style.canonical_tile_id_make(3, 2, 2), &world).map_.corners
	places := [4][2]f64{{0.25, 0.25}, {0.375, 0.25}, {0.25, 0.375}, {0.375, 0.375}}
	pole_lat_lng, pole_err := mln_style.lat_lng_make(90.0, 0.0)
	if !testing.expect(t, pole_err == nil) do return
	pole := mln_style.world_mapping_world_from_lat_lng(&world, &pole_lat_lng)
	scale :: proc(t: ^testing.T, world: ^mln_style.World_Mapping, place: [2]f64) -> f64 {
		place := place
		lat_lng, err := mln_style.world_mapping_lat_lng_from_world(world, &place)
		if !testing.expect(t, err == nil) {
			testing.fail_now(t)
		}
		return 1.0 + math.sin(math.to_radians(lat_lng.lat))
	}
	stretch0 := support.exp2(f64(frames[0][3]))
	for frame, i in frames {
		nx, ny, east, north := frame[0], frame[1], frame[2], frame[3]
		place := places[i]
		toward := pole - place
		length := support.hypot(toward[0], toward[1])
		testkit.expect_relative_eq(t, f64(nx), toward[0] / length, max_relative = 1e-4)
		testkit.expect_relative_eq(t, f64(ny), toward[1] / length, max_relative = 1e-4)
		testkit.expect_relative_eq(t, east, north, max_relative = 1e-4)
		testkit.expect_relative_eq(
			t,
			support.exp2(f64(north)) / stretch0,
			scale(t, &world, places[0]) / scale(t, &world, place),
			max_relative = 1e-4,
		)
	}
}

@(test)
layers__hillshade__ground_frames__tests__a_hillshade_corner_on_a_polar_pole_takes_the_tiles_center_frame :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	world := north_polar_stereographic()
	defer mln_style.world_mapping_destroy(&world)
	corners := hillshade_ground_frames(mln_style.canonical_tile_id_make(8, 127, 127), &world).map_.corners
	bottom_right := corners[3]
	diagonal := f32(1.0 / math.SQRT_TWO)
	testkit.expect_relative_eq(t, bottom_right[:2], []f32{diagonal, diagonal}, max_relative = 1e-4)
}

@(test)
layers__hillshade__ground_frames__tests__a_viewport_lit_hillshade_frames_run_along_the_squares_axes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	world := north_polar_stereographic()
	defer mln_style.world_mapping_destroy(&world)
	frames := hillshade_ground_frames(mln_style.canonical_tile_id_make(3, 2, 2), &world)
	for viewport, i in frames.viewport.corners {
		east, north := frames.map_.corners[i][2], frames.map_.corners[i][3]
		testkit.expect_relative_eq(t, viewport, [4]f32{0.0, -1.0, east, north}, max_relative = 1e-4, epsilon = 1e-6)
	}
	testkit.expect_relative_eq(t, frames.viewport.scale_curve, frames.map_.scale_curve, max_relative = 1e-4)
}

@(test)
layers__hillshade__ground_frames__tests__a_viewport_lit_hillshade_measures_a_skewed_projections_steps_along_the_squares_axes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	skewed := mln_style.crs_make(
		"test:skewed",
		fn_converter_create(
			proc(lng_lat: [2]f64) -> [2]f64 {return {lng_lat.x + lng_lat.y, lng_lat.y}},
			proc(point: [2]f64) -> [2]f64 {return {point.x - point.y, point.y}},
		),
		mln_style.Tile_Matrix_Set{mln_style.Crs_Point{-180.0, 180.0}, 360.0},
		{-90.0, 90.0},
	)
	skewed.distance_metric = mln_style.Distance_Metric_Planar{}
	world := mapping_of(skewed)
	defer mln_style.world_mapping_destroy(&world)
	frames := hillshade_ground_frames(mln_style.canonical_tile_id_make(2, 1, 1), &world)
	log_inv_root_three := -support.log2(math.sqrt(f32(3.0)))
	for viewport in frames.viewport.corners {
		testkit.expect_relative_eq(
			t,
			viewport,
			[4]f32{0.0, -1.0, 0.0, log_inv_root_three},
			max_relative = 1e-4,
			epsilon = 1e-6,
		)
	}
}
