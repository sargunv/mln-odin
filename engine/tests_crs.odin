#+test
package mln_engine

// Coordinate reference systems for the tests of registered projections.

import "base:runtime"
import "core:math"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// A converter that takes each position on its own through `forward` and
// `inverse`. Crosses threads.
@(private = "file")
Each_Position :: struct {
	crs_converter: mln_style.Crs_Converter,
	forward:       support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64), // Owned.
	inverse:       support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64), // Owned.
	allocator:     runtime.Allocator, // the box's allocator
}

@(private = "file", rodata)
each_position_vtable := mln_style.Crs_Converter_VTable {
	forward = each_position_forward,
	inverse = each_position_inverse,
	destroy = each_position_destroy,
}

@(private = "file")
each_position_forward :: proc(
	converter: ^mln_style.Crs_Converter,
	coords: []mln_style.Crs_Lat_Lng,
	out: []mln_style.Crs_Point,
) {
	self := container_of(converter, Each_Position, "crs_converter")
	for i in 0 ..< min(len(out), len(coords)) {
		coord := coords[i]
		position := self.forward.call(self.forward.env, {coord.longitude, coord.latitude})
		out[i] = {position.x, position.y}
	}
}

@(private = "file")
each_position_inverse :: proc(
	converter: ^mln_style.Crs_Converter,
	points: []mln_style.Crs_Point,
	out: []mln_style.Crs_Lat_Lng,
) {
	self := container_of(converter, Each_Position, "crs_converter")
	for i in 0 ..< min(len(out), len(points)) {
		point := points[i]
		position := self.inverse.call(self.inverse.env, {point.x, point.y})
		out[i] = {position.y, position.x}
	}
}

// Destroys the closures and frees the box.
@(private = "file")
each_position_destroy :: proc(converter: ^mln_style.Crs_Converter) {
	self := container_of(converter, Each_Position, "crs_converter")
	support.closure_destroy(&self.forward)
	support.closure_destroy(&self.inverse)
	free(self, self.allocator)
}

// The CRS `name` that converts each position through `forward` and
// `inverse`, over the tile matrix set at `origin` with `extent` at zoom 0,
// with latitude range `[-90, 90]`. Takes ownership of both closures. Returns
// memory from `allocator`; free it with `mln_style.crs_destroy`.
@(private, require_results)
crs :: proc(
	name: string,
	forward, inverse: support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64),
	origin: [2]f64,
	extent: f64,
	allocator := context.allocator,
) -> mln_style.Crs {
	return crs_with_latitude_range(name, forward, inverse, origin, extent, {-90.0, 90.0}, allocator)
}

// Like `crs`, with an explicit `[south, north]` latitude range.
@(private, require_results)
crs_with_latitude_range :: proc(
	name: string,
	forward, inverse: support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64),
	origin: [2]f64,
	extent: f64,
	latitude_range: [2]f64,
	allocator := context.allocator,
) -> mln_style.Crs {
	converter := new_clone(
		Each_Position {
			crs_converter = {vtable = &each_position_vtable},
			forward = forward,
			inverse = inverse,
			allocator = allocator,
		},
		allocator,
	)
	return mln_style.crs_make(
		name,
		&converter.crs_converter,
		mln_style.Tile_Matrix_Set{mln_style.Crs_Point{origin.x, origin.y}, extent},
		latitude_range,
		allocator,
	)
}

// The mapping of `crs_`, as a registry holds it. Takes ownership of `crs_`.
// Returns memory from `allocator`; free it with
// `mln_style.world_mapping_destroy`.
@(private, require_results)
mapping :: proc(crs_: mln_style.Crs, allocator := context.allocator) -> mln_style.World_Mapping {
	shared := support.arc_create(crs_, mln_style.crs_destroy, allocator)
	return mln_style.world_mapping_make(shared, allocator)
}

// The built-in identity projection's mapping. Returns memory from `allocator`;
// free it with `mln_style.world_mapping_destroy`.
@(private, require_results)
identity :: proc(allocator := context.allocator) -> mln_style.World_Mapping {
	return mapping(mln_style.crs_identity(allocator), allocator)
}

// The CRS `name` that passes longitude and latitude through as the identity
// does, measured on the Earth's sphere, with a degree's meters on it as its
// unit, as EPSG:4326 declares them. Returns memory from `allocator`; free it
// with `mln_style.crs_destroy`.
@(private, require_results)
equirectangular :: proc(name: string, allocator := context.allocator) -> mln_style.Crs {
	crs_ := mln_style.crs_identity(allocator)
	delete(crs_.name, crs_.name_allocator)
	crs_.name = strings.clone(name, crs_.name_allocator)
	crs_.meters_per_unit = f64(math.PI) * mln_style.MEAN_EARTH_RADIUS_M / f64(180.0)
	crs_.distance_metric = mln_style.DISTANCE_METRIC_EARTH
	return crs_
}

// `equirectangular`, under a name that geo_world_test.odin can call: its own
// `equirectangular` hides the package's there.
@(private, require_results)
tests_crs_equirectangular :: proc(name: string, allocator := context.allocator) -> mln_style.Crs {
	return equirectangular(name, allocator)
}

// A north polar stereographic projection of a sphere, with a tile matrix set
// the size of EPSG:3413's. Returns memory from `allocator`; free it with
// `mln_style.crs_destroy`.
@(private, require_results)
north_polar_stereographic :: proc(name: string, allocator := context.allocator) -> mln_style.Crs {
	RADIUS :: f64(6_378_137.0)
	forward := support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64) {
		call = proc(env: rawptr, position: [2]f64) -> [2]f64 {
			lng, lat := position.x, position.y
			lambda := lng * math.PI / 180.0
			rho := 2.0 * RADIUS * support.tan(math.PI / 4.0 - lat * math.PI / 360.0)
			sin_, cos_ := support.sin_cos(lambda)
			return {rho * sin_, -rho * cos_}
		},
	}
	inverse := support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64) {
		call = proc(env: rawptr, position: [2]f64) -> [2]f64 {
			x, y := position.x, position.y
			rho := support.hypot(x, y)
			latitude := 90.0 - support.atan(rho / (2.0 * RADIUS)) * 360.0 / math.PI
			return {support.atan2(x, -y) * 180.0 / math.PI, latitude}
		},
	}
	return crs_with_latitude_range(
		name,
		forward,
		inverse,
		{-4_194_304.0, 4_194_304.0},
		8_388_608.0,
		{-53.0, 90.0},
		allocator,
	)
}

// A polar stereographic projection with EPSG:3413's true scale at 70 N and
// central meridian at 45 W, on a sphere, with EPSG:3413's tile matrix set.
// Returns memory from `allocator`; free it with `mln_style.crs_destroy`.
@(private, require_results)
polar_stereographic :: proc(name: string, allocator := context.allocator) -> mln_style.Crs {
	DEGREES :: f64(180.0) / f64(math.PI)
	CENTRAL_LONGITUDE :: f64(-45.0)
	scale := 6_378_137.0 * (1.0 + math.sin(f64(70.0) / DEGREES))
	forward := support.closure_create(scale, proc(env: rawptr, position: [2]f64) -> [2]f64 {
			lng, lat := position.x, position.y
			rho := (^f64)(env)^ * support.tan(math.PI / 4.0 - lat / DEGREES / 2.0)
			angle := (lng - CENTRAL_LONGITUDE) / DEGREES
			sin_, cos_ := support.sin_cos(angle)
			return {rho * sin_, -rho * cos_}
		}, allocator)
	inverse := support.closure_create(scale, proc(env: rawptr, position: [2]f64) -> [2]f64 {
			x, y := position.x, position.y
			return {
				CENTRAL_LONGITUDE + support.atan2(x, -y) * DEGREES,
				90.0 - 2.0 * support.atan(support.hypot(x, y) / (^f64)(env)^) * DEGREES,
			}
		}, allocator)
	return crs_with_latitude_range(
		name,
		forward,
		inverse,
		{-4_194_304.0, 4_194_304.0},
		8_388_608.0,
		{-53.0, 90.0},
		allocator,
	)
}

// The identity, with an inverse that has no answer outside the disc
// inscribed in its tile matrix set. Returns memory from `allocator`; free it
// with `mln_style.crs_destroy`.
@(private, require_results)
disc :: proc(name: string, allocator := context.allocator) -> mln_style.Crs {
	forward := support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64) {
		call = proc(env: rawptr, position: [2]f64) -> [2]f64 {return position},
	}
	inverse := support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64) {
		call = proc(env: rawptr, position: [2]f64) -> [2]f64 {
			return math.nan_f64() if support.hypot(position.x, position.y) > 90.0 else position
		},
	}
	return crs(name, forward, inverse, {-90.0, 90.0}, 180.0, allocator)
}

// The places that each projection's definition names, and the way back to them.
@(test)
port__tests__crs__projects_known_places_and_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	Place :: struct {
		coord: mln_style.Crs_Lat_Lng,
		point: mln_style.Crs_Point,
	}
	expect_places :: proc(t: ^testing.T, crs_: mln_style.Crs, places: []Place, loc := #caller_location) {
		crs_ := crs_
		defer mln_style.crs_destroy(&crs_)
		for place in places {
			coord := []mln_style.Crs_Lat_Lng{place.coord}
			point: [1]mln_style.Crs_Point
			mln_style.crs_converter_forward(crs_.converter, coord, point[:])
			testkit.expect_abs_diff_eq(
				t,
				[2]f64{point[0].x, point[0].y},
				[2]f64{place.point.x, place.point.y},
				epsilon = 1e-6,
				loc = loc,
			)
			back: [1]mln_style.Crs_Lat_Lng
			mln_style.crs_converter_inverse(crs_.converter, point[:], back[:])
			testkit.expect_abs_diff_eq(
				t,
				[2]f64{back[0].longitude, back[0].latitude},
				[2]f64{place.coord.longitude, place.coord.latitude},
				epsilon = 1e-9,
				loc = loc,
			)
		}
	}
	R :: f64(6_378_137.0)
	expect_places(
		t,
		north_polar_stereographic("test:north"),
		{
			{{latitude = 90, longitude = 180}, {0, 0}},
			{{latitude = 0, longitude = 0}, {0, -2 * R}},
			{{latitude = 0, longitude = 90}, {2 * R, 0}},
			{{latitude = 30, longitude = -90}, {-2 * R / math.sqrt(f64(3.0)), 0}},
		},
	)
	// True to scale along 70 N, whose circle is cos(70) of the equator's.
	parallel := R * math.cos(70 * f64(math.PI) / 180)
	expect_places(
		t,
		polar_stereographic("test:polar"),
		{
			{{latitude = 70, longitude = -45}, {0, -parallel}},
			{{latitude = 70, longitude = 45}, {parallel, 0}},
			{{latitude = 70, longitude = -135}, {-parallel, 0}},
		},
	)
	flat := equirectangular("test:flat")
	testing.expect_value(t, flat.name, "test:flat")
	testkit.expect_abs_diff_eq(t, flat.meters_per_unit * 180 / math.PI, mln_style.MEAN_EARTH_RADIUS_M, epsilon = 1e-6)
	testing.expect_value(t, flat.distance_metric, mln_style.DISTANCE_METRIC_EARTH)
	expect_places(t, flat, {{{latitude = 12, longitude = 34}, {34, 12}}})

	disc_ := disc("test:disc")
	defer mln_style.crs_destroy(&disc_)
	points := []mln_style.Crs_Point{{0, 90}, {60, -60}, {70, 70}}
	coords: [3]mln_style.Crs_Lat_Lng
	mln_style.crs_converter_inverse(disc_.converter, points, coords[:])
	testing.expect_value(t, coords[0], mln_style.Crs_Lat_Lng{latitude = 90, longitude = 0})
	testing.expect_value(t, coords[1], mln_style.Crs_Lat_Lng{latitude = -60, longitude = 60})
	testing.expect(t, math.is_nan(coords[2].latitude) && math.is_nan(coords[2].longitude))
}
