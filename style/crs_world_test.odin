#+test
#+private file
package mln_style

// Tests of crs.odin, crs_mapping.odin and crs_world.odin; mln_engine's tests
// cover them too.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// A location that must be valid.
ll :: proc(lat, lon: f64) -> Lat_Lng {
	lat_lng, err := lat_lng_make(lat, lon)
	if err != nil {
		panic("LatLng::new failed")
	}
	return lat_lng
}

// The hashes of what a mapping's calls return, by section (a mapping) and kind
// of call, as the oracle's results give them.
Crs_Golden :: struct {
	rng:     u64,
	line:    strings.Builder,
	section: int,
	hashes:  map[Crs_Golden_Key]u64,
}

Crs_Golden_Key :: struct {
	section: int,
	kind:    string,
}

// Ends the line of a call of `kind`, and adds it to the kind's hash.
crs_golden_end :: proc(g: ^Crs_Golden, kind: string) {
	strings.write_byte(&g.line, '\n')
	key := Crs_Golden_Key{g.section, kind}
	hash, found := g.hashes[key]
	if !found {
		hash = 0xcbf2_9ce4_8422_2325
	}
	for b in g.line.buf {
		hash = (hash ~ u64(b)) * 0x100_0000_01b3
	}
	g.hashes[key] = hash
	strings.builder_reset(&g.line)
}

crs_golden_next :: proc(g: ^Crs_Golden) -> u64 {
	g.rng += 0x9e37_79b9_7f4a_7c15
	z := g.rng
	z = (z ~ (z >> 30)) * 0xbf58_476d_1ce4_e5b9
	z = (z ~ (z >> 27)) * 0x94d0_49bb_1331_11eb
	return z ~ (z >> 31)
}

crs_golden_unit :: proc(g: ^Crs_Golden) -> f64 {
	return f64(crs_golden_next(g) >> 11) * f64(0h3ca0_0000_0000_0000)
}

crs_golden_range :: proc(g: ^Crs_Golden, lo, hi: f64) -> f64 {
	return lo + crs_golden_unit(g) * (hi - lo)
}

crs_golden_below :: proc(g: ^Crs_Golden, n: u64) -> u64 {
	return crs_golden_next(g) % n
}

crs_golden_lat_lng :: proc(g: ^Crs_Golden) -> Crs_Lat_Lng {
	c: Crs_Lat_Lng
	switch crs_golden_below(g, 16) {
	case 0:
		c.latitude = 90.0
	case 1:
		c.latitude = -90.0
	case 2:
		c.latitude = math.nan_f64()
	case 3:
		c.latitude = f64(90.0) - 1e-6
	case 4:
		c.latitude = f64(-90.0) + 1e-6
	case 5:
		c.latitude = crs_golden_range(g, -200.0, 200.0)
	case 6:
		c.latitude = 0.0
	case 7:
		c.latitude = math.INF_F64
	case:
		c.latitude = crs_golden_range(g, -90.0, 90.0)
	}
	switch crs_golden_below(g, 16) {
	case 0:
		c.longitude = 180.0
	case 1:
		c.longitude = -180.0
	case 2:
		c.longitude = math.nan_f64()
	case 3:
		c.longitude = crs_golden_range(g, -900.0, 900.0)
	case 4:
		c.longitude = math.NEG_INF_F64
	case:
		c.longitude = crs_golden_range(g, -180.0, 180.0)
	}
	return c
}

crs_golden_place :: proc(g: ^Crs_Golden) -> [2]f64 {
	place: [2]f64
	for &v in place {
		switch crs_golden_below(g, 16) {
		case 0:
			v = 0.0
		case 1:
			v = 1.0
		case 2:
			v = math.nan_f64()
		case 3:
			v = crs_golden_range(g, -3.0, 4.0)
		case 4:
			v = 0.5
		case 5:
			v = math.INF_F64
		case:
			v = crs_golden_range(g, 0.0, 1.0)
		}
	}
	return place
}

// Writes the bits of each of `values`, every NaN alike.
crs_golden_numbers :: proc(g: ^Crs_Golden, values: ..f64) {
	for v in values {
		if math.is_nan(v) {
			strings.write_string(&g.line, " nan")
		} else {
			fmt.sbprintf(&g.line, " %016x", transmute(u64)v)
		}
	}
}

crs_golden_frame :: proc(g: ^Crs_Golden, frame: Ground_Frame, ok: bool) {
	if ok {
		crs_golden_numbers(g, frame.east[0], frame.east[1], frame.north[0], frame.north[1])
	} else {
		strings.write_string(&g.line, " none")
	}
}

crs_golden_local :: proc(g: ^Crs_Golden, frame: Local_Ground_Frame) {
	switch f in frame {
	case Local_Ground_Frame_Geographic:
		strings.write_string(&g.line, " geo")
		crs_golden_frame(g, Ground_Frame(f), true)
	case Local_Ground_Frame_Planar:
		strings.write_string(&g.line, " planar")
		crs_golden_frame(g, Ground_Frame(f), true)
	case Local_Ground_Frame_At_Pole:
		strings.write_string(&g.line, " north" if f.pole == .North else " south")
		metric, has_metric := f.metric.?
		crs_golden_frame(g, metric, has_metric)
	case Local_Ground_Frame_Unavailable:
		strings.write_string(&g.line, " unavailable")
	}
	strings.write_string(&g.line, " |")
	crs_golden_frame(g, local_ground_frame_metric_frame(frame))
	strings.write_string(&g.line, " |")
	crs_golden_frame(g, local_ground_frame_oriented_frame(frame))
}

crs_golden_box :: proc(g: ^Crs_Golden, box: World_Box) {
	crs_golden_numbers(g, box.min.x, box.min.y, box.max.x, box.max.y)
}

crs_golden_location :: proc(g: ^Crs_Golden, lat_lng: Lat_Lng, err: Error = nil) {
	if err != nil {
		fmt.sbprintf(&g.line, " [%s]", err.message)
	} else {
		crs_golden_numbers(g, lat_lng.lat, lat_lng.lon)
	}
}

// A converter of each position on its own: `(longitude, latitude)` to and from
// the plane.
Crs_Each :: struct {
	crs_converter: Crs_Converter,
	forward:       proc(x, y: f64) -> [2]f64,
	inverse:       proc(x, y: f64) -> [2]f64,
}

@(rodata)
crs_each_vtable := Crs_Converter_VTable {
	forward = proc(converter: ^Crs_Converter, coords: []Crs_Lat_Lng, out: []Crs_Point) {
		self := container_of(converter, Crs_Each, "crs_converter")
		for coord, i in coords {
			position := self.forward(coord.longitude, coord.latitude)
			out[i] = Crs_Point{position[0], position[1]}
		}
	},
	inverse = proc(converter: ^Crs_Converter, points: []Crs_Point, out: []Crs_Lat_Lng) {
		self := container_of(converter, Crs_Each, "crs_converter")
		for point, i in points {
			position := self.inverse(point.x, point.y)
			out[i] = Crs_Lat_Lng{position[1], position[0]}
		}
	},
	destroy = proc(converter: ^Crs_Converter) {
		free(container_of(converter, Crs_Each, "crs_converter"))
	},
}

crs_each :: proc(
	name: string,
	forward, inverse: proc(x, y: f64) -> [2]f64,
	x, y, extent: f64,
	latitude_range: [2]f64,
) -> Crs {
	converter := new_clone(Crs_Each{crs_converter = {vtable = &crs_each_vtable}, forward = forward, inverse = inverse})
	return crs_make(name, &converter.crs_converter, Tile_Matrix_Set{Crs_Point{x, y}, extent}, latitude_range)
}

crs_same :: proc(x, y: f64) -> [2]f64 {return {x, y}}

crs_sinusoidal_forward :: proc(x, y: f64) -> [2]f64 {
	return {x * math.cos(y * math.PI / 180.0), y}
}

crs_sinusoidal_inverse :: proc(x, y: f64) -> [2]f64 {
	return {x / math.cos(y * math.PI / 180.0), y}
}

crs_polar_forward :: proc(lng, lat: f64) -> [2]f64 {
	rho := 2.0 * EARTH_RADIUS_M * support.tan(math.PI / 4.0 - lat * math.PI / 360.0)
	s, c := support.sin_cos(lng * math.PI / 180.0)
	return {rho * s, -rho * c}
}

crs_polar_inverse :: proc(x, y: f64) -> [2]f64 {
	rho := support.hypot(x, y)
	latitude := 90.0 - support.atan(rho / (2.0 * EARTH_RADIUS_M)) * 360.0 / math.PI
	return {support.atan2(x, -y) * 180.0 / math.PI, latitude}
}

// Writes only the answers it has, and leaves the others as they come.
@(rodata)
crs_partial_vtable := Crs_Converter_VTable {
	forward = proc(converter: ^Crs_Converter, coords: []Crs_Lat_Lng, out: []Crs_Point) {
		for coord, i in coords {
			if coord.latitude <= 45.0 {
				out[i] = Crs_Point{coord.longitude, coord.latitude}
			}
		}
	},
	inverse = proc(converter: ^Crs_Converter, points: []Crs_Point, out: []Crs_Lat_Lng) {
		for point, i in points {
			if point.x >= -45.0 {
				out[i] = Crs_Lat_Lng{point.y, point.x}
			}
		}
	},
	destroy = proc(converter: ^Crs_Converter) {free(converter)},
}

// The oracle's projection `i`.
crs_golden_projection :: proc(i: int) -> Crs {
	NOWHERE :: [2]f64{f64(0h7ff8_0000_0000_0000), f64(0h7ff8_0000_0000_0000)}
	crs: Crs
	switch i {
	case 0:
		crs = crs_identity()
	case 1:
		crs = crs_identity()
		crs.distance_metric = DISTANCE_METRIC_EARTH
		crs.meters_per_unit = 111_000.0
	case 2:
		crs = crs_each(
			"test:polar",
			crs_polar_forward,
			crs_polar_inverse,
			-4_194_304.0,
			4_194_304.0,
			8_388_608.0,
			{-53.0, 90.0},
		)
	case 3:
		crs = crs_each("test:disc", crs_same, proc(x, y: f64) -> [2]f64 {
				return NOWHERE if support.hypot(x, y) > 90.0 else {x, y}
			}, -90.0, 90.0, 180.0, {-90.0, 90.0})
	case 4:
		crs = crs_each("test:rotated", proc(x, y: f64) -> [2]f64 {
			return {x * 0.8 - y * 0.6, x * 0.6 + y * 0.8}
		}, proc(x, y: f64) -> [2]f64 {
			return {x * 0.8 + y * 0.6, -x * 0.6 + y * 0.8}
		}, -150.0, 150.0, 300.0, {-90.0, 90.0})
	case 5:
		crs = crs_each("test:plate", crs_same, crs_same, -180.0, 180.0, 360.0, {-60.0, 70.0})
		crs.wraps = true
		crs.valid_bounds = Crs_Bounds{{-180.0, -60.0}, {180.0, 70.0}}
	case 6:
		crs = crs_each(
			"test:sinusoidal",
			crs_sinusoidal_forward,
			crs_sinusoidal_inverse,
			-180.0,
			180.0,
			360.0,
			{-90.0, 90.0},
		)
		crs.distance_metric = Distance_Metric_Planar{}
		crs.meters_per_unit = 0.3048
		crs.valid_bounds = Crs_Bounds{{-100.0, -90.0}, {170.0, 80.0}}
	case 7:
		crs = crs_each("test:off-disc", crs_same, proc(x, y: f64) -> [2]f64 {
				return NOWHERE if support.hypot(x - 60.0, y - 60.0) > 20.0 else {x, y}
			}, -90.0, 90.0, 180.0, {-90.0, 90.0})
	case 8:
		crs = crs_each(
			"test:sinusoidal-wrapped",
			crs_sinusoidal_forward,
			crs_sinusoidal_inverse,
			-180.0,
			180.0,
			360.0,
			{-90.0, 90.0},
		)
		crs.wraps = true
	case 9:
		// An answer everywhere that `forward` refuses past 30.
		crs = crs_each("test:drifting", crs_same, proc(x, y: f64) -> [2]f64 {
				return {x + 10.0, y} if x > 30.0 else {x, y}
			}, -90.0, 90.0, 180.0, {-90.0, 90.0})
	case 10:
		// No answer of its own anywhere, only the converter's.
		crs = crs_each("test:shifted", crs_same, proc(x, y: f64) -> [2]f64 {
				return {x + 10.0, y}
			}, -180.0, 180.0, 360.0, {-90.0, 90.0})
		crs.wraps = true
	case 11:
		crs = crs_make(
			"test:partial",
			new_clone(Crs_Converter{vtable = &crs_partial_vtable}),
			Tile_Matrix_Set{Crs_Point{-90.0, 90.0}, 180.0},
			{-90.0, 90.0},
		)
	case 12:
		// Answers only within two meters of the pole.
		crs = crs_each("test:pinhole", crs_polar_forward, proc(x, y: f64) -> [2]f64 {
				return NOWHERE if support.hypot(x, y) > 2.0 else crs_polar_inverse(x, y)
			}, -4_194_304.0, 4_194_304.0, 8_388_608.0, {-53.0, 90.0})
	}
	return crs
}

// The oracle's `Crs` with the fault `i`; `crs_validate` accepts the last three.
crs_golden_invalid :: proc(i: int) -> Crs {
	crs := crs_each(
		"bare" if i == 0 else "" if i == 1 else "a:b",
		crs_same,
		crs_same,
		-90.0,
		90.0,
		180.0,
		{-90.0, 90.0},
	)
	switch i {
	case 2:
		crs.tile_matrix_set.origin.x = math.nan_f64()
	case 3:
		crs.tile_matrix_set.extent_at_zoom0 = 0.0
	case 4:
		crs.tile_matrix_set.extent_at_zoom0 = math.INF_F64
	case 5:
		crs.valid_bounds.min.x = 90.0
	case 6:
		crs.valid_bounds.max.y = math.nan_f64()
	case 7:
		crs.valid_bounds.max.x = 91.0
	case 8:
		crs.valid_bounds.min.y = -90.1
	case 9:
		crs.wraps = true
		crs.valid_bounds.min.x = -80.0
	case 10:
		crs.latitude_range = {math.nan_f64(), 1.0}
	case 11:
		crs.latitude_range = {-91.0, 1.0}
	case 12:
		crs.latitude_range = {1.0, 1.0}
	case 13:
		crs.meters_per_unit = 0.0
	case 14:
		crs.meters_per_unit = math.nan_f64()
	case 15:
		crs.distance_metric = Distance_Metric_Spherical{-1.0}
	case 16:
		crs.distance_metric = Distance_Metric_Planar{}
	case 17:
		crs.wraps = true
	}
	return crs
}

// What `crs_validate` says of `crs`, and its debug text.
crs_golden_validate :: proc(g: ^Crs_Golden, crs: ^Crs) {
	if err := crs_validate(crs); err != nil {
		register_error_format(&g.line, err)
	} else {
		strings.write_string(&g.line, "ok")
	}
	crs_golden_end(g, "other")
	crs_debug_format(&g.line, crs)
	crs_golden_end(g, "other")
}

// Every call of a mapping, over `batches` batches of random positions.
crs_golden_exercise :: proc(t: ^testing.T, g: ^Crs_Golden, w: ^World_Mapping, batches: int) {
	g.section += 1
	fmt.sbprintf(&g.line, "%s %v %v", world_mapping_name(w), world_mapping_wraps(w), world_mapping_is_geographic(w))
	crs_golden_box(g, world_mapping_valid_world_box(w))
	crs_golden_box(g, world_mapping_elastic_world_box(w))
	latitude_range := world_mapping_latitude_range(w)
	crs_golden_numbers(g, latitude_range[0], latitude_range[1])
	tms := world_mapping_tile_matrix_set(w)
	crs_golden_numbers(g, tms.origin.x, tms.origin.y, tms.extent_at_zoom0)
	crs_golden_numbers(g, world_mapping_meters_per_unit(w), world_mapping_world_extent_meters(w))
	switch metric in world_mapping_distance_metric(w) {
	case Distance_Metric_Spherical:
		crs_golden_numbers(g, metric.radius_m)
	case Distance_Metric_Planar:
		strings.write_string(&g.line, " planar")
	}
	crs_golden_end(g, "mapping")

	for _ in 0 ..< batches {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		n := int(crs_golden_below(g, 20))
		coords := make([]Crs_Lat_Lng, n, context.temp_allocator)
		for &coord in coords {
			coord = crs_golden_lat_lng(g)
		}
		world := make([][2]f64, n, context.temp_allocator)
		world_mapping_world_from_lat_lngs(w, coords, world)
		strings.write_string(&g.line, "world")
		for place in world {
			crs_golden_numbers(g, place[0], place[1])
		}
		crs_golden_end(g, "world")
		slice.fill(world, 7.0)
		world_mapping_places_from_lat_lngs(w, coords, world)
		strings.write_string(&g.line, "places")
		for place in world {
			crs_golden_numbers(g, place[0], place[1])
		}
		crs_golden_end(g, "places")

		places := make([][2]f64, n, context.temp_allocator)
		for &place in places {
			place = crs_golden_place(g)
		}
		back := make([]Crs_Lat_Lng, n, context.temp_allocator)
		world_mapping_lat_lngs_from_world(w, places, back)
		strings.write_string(&g.line, "back")
		for coord in back {
			crs_golden_numbers(g, coord.latitude, coord.longitude)
		}
		crs_golden_end(g, "back")
		world_mapping_own_lat_lngs_from_world(w, places, back)
		strings.write_string(&g.line, "own")
		for coord in back {
			crs_golden_numbers(g, coord.latitude, coord.longitude)
		}
		crs_golden_end(g, "own")

		locals := make([]Local_Ground_Frame, n, context.temp_allocator)
		world_mapping_local_ground_frames(w, places, locals)
		strings.write_string(&g.line, "local")
		for frame in locals {
			crs_golden_local(g, frame)
		}
		crs_golden_end(g, "local")
		frames := make([]Maybe(Ground_Frame), n, context.temp_allocator)
		world_mapping_ground_frames(w, places, frames)
		strings.write_string(&g.line, "frames")
		for frame in frames {
			f, has_frame := frame.?
			crs_golden_frame(g, f, has_frame)
			if has_frame {
				crs_golden_numbers(g, ground_frame_north_azimuth_deg(f))
				crs_golden_numbers(g, ground_frame_grid_azimuth_deg(f, crs_golden_range(g, -400.0, 400.0)))
			}
		}
		crs_golden_end(g, "frames")

		z := u8(crs_golden_below(g, 6))
		x := u32(crs_golden_below(g, 1 << z))
		y := u32(crs_golden_below(g, 1 << z))
		tile := canonical_tile_id_make(z, x, y)
		points := make([][2]i16, n, context.temp_allocator)
		for &point in points {
			point = {i16(crs_golden_below(g, 9000)) - 400, i16(crs_golden_below(g, 9000)) - 400}
		}
		strings.write_string(&g.line, "tile")
		tile_frames := world_mapping_tile_ground_frames(w, &tile, points)
		for tile_frame in tile_frames {
			frame, has_frame := tile_frame.?
			crs_golden_frame(g, frame, has_frame)
		}
		delete(tile_frames, context.allocator)
		point := [2]f64{crs_golden_range(g, -100.0, 8300.0), crs_golden_range(g, -100.0, 8300.0)}
		crs_golden_frame(g, world_mapping_tile_ground_frame(w, &tile, point))
		crs_golden_end(g, "tile")

		for coord, i in coords {
			strings.write_string(&g.line, "one")
			step: [2]f64
			switch crs_golden_below(g, 5) {
			case 0:
			case 1:
				step = {1e-3, 0.0}
			case 2:
				step = {0.0, 0.7}
			case 3:
				step = {1e-30, 0.0}
			case:
				step = {crs_golden_range(g, -0.1, 0.1), crs_golden_range(g, -0.1, 0.1)}
			}
			crs_golden_numbers(g, world_mapping_ground_meters_per_world_unit(w, coord, step))
			lat_lng := lat_lng_saturating(coord.latitude, coord.longitude, .Unwrapped)
			crs_golden_location(g, lat_lng)
			crs_golden_location(g, world_mapping_wrap(w, lat_lng))
			crs_golden_local(g, world_mapping_local_ground_frame_at(w, &lat_lng))
			crs_golden_numbers(g, world_mapping_height_meters_per_world_unit(w, &lat_lng))
			scale := crs_golden_range(g, 1.0, 1000.0)
			projected := world_mapping_project(w, &lat_lng, scale)
			crs_golden_numbers(g, projected.x, projected.y)
			for mode in ([2]Wrap_Mode{.Unwrapped, .Wrapped}) {
				crs_golden_location(g, world_mapping_unproject(w, &projected, scale, mode))
			}
			projected = world_mapping_project_from_center(w, &lat_lng, scale)
			crs_golden_numbers(g, projected.x, projected.y)
			for mode in ([2]Wrap_Mode{.Unwrapped, .Wrapped}) {
				crs_golden_location(g, world_mapping_unproject_from_center(w, &projected, scale, mode))
			}
			place := places[i]
			fmt.sbprintf(&g.line, " %v", world_mapping_has_lat_lng(w, &place))
			crs_golden_location(g, world_mapping_lat_lng_from_world(w, &place))
			crs_golden_end(g, "one")
		}

		south, north := crs_golden_range(g, -90.0, 90.0), crs_golden_range(g, -90.0, 90.0)
		west, east := crs_golden_range(g, -180.0, 180.0), crs_golden_range(g, -180.0, 180.0)
		bounds := lat_lng_bounds_hull(ll(min(south, north), min(west, east)), ll(max(south, north), max(west, east)))
		samples := world_mapping_lng_lat_box_samples(w, &bounds)
		defer box_samples_destroy(&samples)
		strings.write_string(&g.line, "box")
		crs_golden_numbers(g, samples.bulge)
		crs_golden_box(g, box_samples_world_box(&samples))
		crs_golden_box(g, world_mapping_lng_lat_box_to_world_box(w, &bounds))
		has_nan := false
		for sample in samples.points {
			crs_golden_numbers(g, sample.x, sample.y)
			has_nan ||= math.is_nan(sample.x)
		}
		crs_golden_end(g, "box")
		copied := box_samples_clone(&samples)
		defer box_samples_destroy(&copied)
		testing.expect(t, box_samples_equal(&copied, &samples) == !has_nan)
		copied.bulge += 1.0
		testing.expect(t, !box_samples_equal(&copied, &samples))
	}

	// The whole world, and a box whose north edge can be one point.
	bounds := lat_lng_bounds_hull(ll(-90.0, -180.0), ll(90.0, 180.0))
	samples := world_mapping_lng_lat_box_samples(w, &bounds)
	defer box_samples_destroy(&samples)
	strings.write_string(&g.line, "box")
	crs_golden_numbers(g, samples.bulge)
	crs_golden_box(g, box_samples_world_box(&samples))
	crs_golden_box(g, world_mapping_lng_lat_box_to_world_box(w, &bounds))
	crs_golden_end(g, "box")
	bounds = lat_lng_bounds_hull(ll(60.0, -90.0), ll(90.0, 90.0))
	cap_ := world_mapping_lng_lat_box_samples(w, &bounds)
	defer box_samples_destroy(&cap_)
	strings.write_string(&g.line, "box")
	crs_golden_numbers(g, cap_.bulge)
	crs_golden_end(g, "box")
}

// What each mapping's calls return, by their bits, against mln-rs's (see the
// golden's README), with positions that have no answer, past the world and at
// the poles.
@(test)
port__crs__mappings_convert_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	g := Crs_Golden {
		rng    = 42,
		line   = strings.builder_make(),
		hashes = make(map[Crs_Golden_Key]u64),
	}
	defer strings.builder_destroy(&g.line)
	defer delete(g.hashes)

	tms := TILE_MATRIX_SET_WEB_MERCATOR
	fmt.sbprintf(
		&g.line,
		"%016x %016x %016x",
		transmute(u64)tms.origin.x,
		transmute(u64)tms.origin.y,
		transmute(u64)tms.extent_at_zoom0,
	)
	crs_golden_end(&g, "other")
	strings.write_string(&g.line, "wrap")
	for degrees in ([?]f64{-180.0, 180.0, f64(0h8000_0000_0000_0000), 0.0, 540.0, -540.0, 359.999, math.nan_f64(), 1e300, -1e-20}) {
		crs_golden_numbers(&g, wrap_degrees_signed(degrees))
	}
	for _ in 0 ..< 200 {
		crs_golden_numbers(&g, wrap_degrees_signed(crs_golden_range(&g, -2000.0, 2000.0)))
	}
	crs_golden_end(&g, "wrap")
	strings.write_string(&g.line, "tiles")
	for _ in 0 ..< 200 {
		z := u8(crs_golden_below(&g, 33))
		x := u32(crs_golden_next(&g))
		y := u32(crs_golden_next(&g))
		bounds := tile_matrix_set_tile_bounds(&tms, z, x, y)
		crs_golden_numbers(&g, bounds.min.x, bounds.min.y, bounds.max.x, bounds.max.y)
		box: World_Box
		box.min.x = crs_golden_unit(&g)
		box.min.y = crs_golden_unit(&g)
		box.max.x = crs_golden_unit(&g)
		box.max.y = crs_golden_unit(&g)
		z = u8(crs_golden_below(&g, 4))
		x = u32(crs_golden_below(&g, 8))
		y = u32(crs_golden_below(&g, 8))
		fmt.sbprintf(&g.line, " %v", world_box_overlaps_tile(box, z, x, y))
		center := world_box_center(box)
		crs_golden_numbers(&g, center[0], center[1])
	}
	crs_golden_end(&g, "tiles")
	for i in 0 ..< 19 {
		crs := crs_golden_invalid(i)
		crs_golden_validate(&g, &crs)
		crs_destroy(&crs)
		crs_destroy(&crs)
	}

	crs_golden_exercise(t, &g, &mercator, 12)
	for i in 0 ..< 13 {
		crs := crs_golden_projection(i)
		crs_golden_validate(&g, &crs)
		w := world_mapping_make(support.arc_create(crs, crs_destroy))
		copied := world_mapping_clone(&w)
		fmt.sbprintf(&g.line, "%v %v", world_mapping_equal(w, copied), world_mapping_equal(w, World_Mapping{}))
		crs_golden_end(&g, "other")
		world_mapping_destroy(&w)
		world_mapping_destroy(&w)
		crs_golden_exercise(t, &g, &copied, 12)
		world_mapping_destroy(&copied)
	}

	path := testkit.package_file("testdata/crs-01/hashes.txt")
	text, read_err := os.read_entire_file_from_path(path, context.temp_allocator)
	if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
		return
	}
	rows := 0
	rest := string(text)
	for row in strings.split_lines_iterator(&rest) {
		rows += 1
		fields := strings.fields(row, context.temp_allocator)
		section, _ := strconv.parse_int(fields[0])
		hash, _ := strconv.parse_u64_of_base(fields[2], 16)
		found := g.hashes[{section, fields[1]}]
		testing.expectf(t, testkit.golden_hash(found, hash), "section %d, %s: %016x", section, fields[1], found)
	}
	testing.expect_value(t, rows, len(g.hashes))
}

// A mapping crosses the wire as its registered projection's name, and reads as
// the mapping that the registry in the reader's context has by that name.
@(test)
port__crs__a_mapping_crosses_the_wire_by_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := style_registry_make(
		functions_with_builtins(),
		{},
		{},
		{},
		{map_projection_mercator(), map_projection_vertical_perspective(), map_projection_identity()},
	)
	defer style_registry_destroy(&registry)
	identity := map_projection_world(style_registry_projection(&registry, "identity"))

	Case :: struct {
		mapping:     World_Mapping,
		in_registry: bool,
		error:       string,
	}
	custom := world_mapping_make(support.arc_create(crs_golden_projection(5), crs_destroy))
	defer world_mapping_destroy(&custom)
	for c in ([]Case{{{}, true, ""}, {{}, false, ""}, {identity, true, ""}, {identity, false, "a projection without a registry to resolve it against"}, {custom, true, "unknown projection"}}) {
		mapping := c.mapping
		w := mln_wire.writer_make()
		world_mapping_write(&mapping, &w)
		bytes_, write_err := mln_wire.writer_finish(w)
		defer delete(bytes_)
		testing.expect(t, write_err == nil)
		r := mln_wire.Reader {
			bytes = bytes_[:],
		}
		if c.in_registry {
			parts := style_registry_parts(&registry)
			r.context_ = parts[:]
		}
		read, ok := world_mapping_read(World_Mapping, &r)
		defer world_mapping_destroy(&read)
		testing.expect(t, ok == (c.error == ""), c.error)
		testing.expect(t, ok || string(mln_wire.reader_error(&r)) == c.error, c.error)
		testing.expect(t, world_mapping_equal(read, mapping) == ok, c.error)
	}

	// A spherical projection has no mapping to share.
	w := mln_wire.writer_make()
	registered := true
	mln_wire.wire_write(&registered, &w)
	mln_wire.write_str(&w, "vertical-perspective")
	bytes_, _ := mln_wire.writer_finish(w)
	defer delete(bytes_)
	parts := style_registry_parts(&registry)
	r := mln_wire.Reader {
		bytes    = bytes_[:],
		context_ = parts[:],
	}
	_, ok := world_mapping_read(World_Mapping, &r)
	testing.expect(t, !ok)
	testing.expect(t, string(mln_wire.reader_error(&r)) == "unknown projection")
}

@(test)
port__crs__north_directions_have_an_angle_or_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, north_direction_angle_degrees(f64(-30.0)), Maybe(f64)(-30.0))
	testing.expect_value(t, north_direction_angle_degrees(Pole.South), nil)
	testing.expect_value(t, north_direction_angle_degrees(North_Direction{}), nil)
}
