package mln_style

// The world square a map draws in, which tile 0/0/0 covers and the quad tree
// of tiles subdivides, and how geographic coordinates map to and from it:
// Web Mercator, or the coordinate reference system of a registered projection.

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// A world-square coordinate that has no answer.
@(private = "file")
NO_WORLD :: [2]f64{f64(0h7FF8_0000_0000_0000), f64(0h7FF8_0000_0000_0000)}

// The step in degrees that `world_mapping_ground_frames` differentiates a
// registered projection over: about a meter on the ground, short enough for
// the projection to be linear across it and long enough that the world
// square's `f64` places keep eight digits of the difference.
@(private = "file")
FRAME_STEP_DEGREES :: f64(1e-5)

// How lengths on the ground at a place map to the world square, where y
// grows down: the world units that a meter east and a meter north span there.
Ground_Frame :: struct {
	// The world-square vector that a meter east spans.
	east:  [2]f64,
	// The world-square vector that a meter north spans.
	north: [2]f64,
}

// The frame in units `factor` times smaller than the world square's,
// such as a tile's.
@(require_results)
ground_frame_scaled :: proc(self: Ground_Frame, factor: f64) -> Ground_Frame {
	return {east = self.east * factor, north = self.north * factor}
}

// Grid units per ground meter along the grid's x and y axes.
// The columns of the inverse frame give the ground displacement of
// each grid step, even when the axes are skewed.
@(require_results)
ground_frame_grid_units_per_meter :: proc(self: Ground_Frame) -> (scale: [2]f64, ok: bool) {
	e, n := self.east, self.north
	area := abs(e.x * n.y - n.x * e.y)
	scale = {area / support.hypot(e.y, n.y), area / support.hypot(e.x, n.x)}
	for s in scale {
		if !(support.is_finite(s) && s > 0.0) {
			return {}, false
		}
	}
	return scale, true
}

// Whether every component of the frame is finite.
@(require_results)
ground_frame_is_finite :: proc(self: Ground_Frame) -> bool {
	return support.is_finite(self.east) && support.is_finite(self.north)
}

// Clockwise angle in degrees in `(-180, 180]` from world-up `(0, -1)` to
// `self.north`.
@(require_results)
ground_frame_north_azimuth_deg :: proc(self: Ground_Frame) -> f64 {
	return wrap_degrees_signed(math.to_degrees(support.atan2(self.north[0], -self.north[1])))
}

// Clockwise angle in degrees in `(-180, 180]` from world-up `(0, -1)` to
// the pushforward of a geographic heading (`heading_deg` clockwise from
// true North).
//
// On conformal projections this equals `ground_frame_north_azimuth_deg(self) +
// heading_deg`; on non-conformal projections (such as `EPSG:4326` at high
// latitudes) it follows the projected tangent of a path along `heading_deg`.
@(require_results)
ground_frame_grid_azimuth_deg :: proc(self: Ground_Frame, heading_deg: f64) -> f64 {
	sin_h, cos_h := support.sin_cos(math.to_radians(heading_deg))
	d := self.east * sin_h + self.north * cos_h
	return wrap_degrees_signed(math.to_degrees(support.atan2(d.x, -d.y)))
}

// The local ground frame at one point of a `World_Mapping`.
Local_Ground_Frame :: union #no_nil {
	Local_Ground_Frame_Geographic,
	Local_Ground_Frame_Planar,
	Local_Ground_Frame_At_Pole,
	Local_Ground_Frame_Unavailable,
}

// A geographic point where East and North are well-defined: the frame
// maps one meter east and one meter north to world-square units.
Local_Ground_Frame_Geographic :: distinct Ground_Frame

// A point in a planar CRS (`Distance_Metric_Planar`): the frame maps
// one CRS meter along the grid axes to world-square units, with no
// geographic North.
Local_Ground_Frame_Planar :: distinct Ground_Frame

// A geographic pole, where meridians converge and true North has no
// unique direction. `metric` holds a right-handed grid-aligned meter
// scale where the projection is smooth at the pole (such as polar
// stereographic), or nil where the pole is singular (such as
// cylindrical projections).
Local_Ground_Frame_At_Pole :: struct {
	pole:   Pole,
	metric: Maybe(Ground_Frame),
}

// Outside the projection's finite invertible domain, or degenerate.
Local_Ground_Frame_Unavailable :: struct {}

// A metric frame suitable for sizing meter-based geometry or slopes,
// including a smooth pole's grid-aligned scale where available.
@(require_results)
local_ground_frame_metric_frame :: proc(self: Local_Ground_Frame) -> (frame: Ground_Frame, ok: bool) {
	switch frame in self {
	case Local_Ground_Frame_Geographic:
		return Ground_Frame(frame), true
	case Local_Ground_Frame_Planar:
		return Ground_Frame(frame), true
	case Local_Ground_Frame_At_Pole:
		return frame.metric.?
	case Local_Ground_Frame_Unavailable:
	}
	return {}, false
}

// A frame whose `north` axis is oriented (geographic North or a planar
// CRS's `+y` axis); false at a pole or where unavailable.
@(require_results)
local_ground_frame_oriented_frame :: proc(self: Local_Ground_Frame) -> (frame: Ground_Frame, ok: bool) {
	switch frame in self {
	case Local_Ground_Frame_Geographic:
		return Ground_Frame(frame), true
	case Local_Ground_Frame_Planar:
		return Ground_Frame(frame), true
	case Local_Ground_Frame_At_Pole, Local_Ground_Frame_Unavailable:
	}
	return {}, false
}

// The world-square vector per degree from `center` toward `ahead`, away from
// `behind`, a step of `FRAME_STEP_DEGREES` either side of it: across both
// where both have places, else across the half that does.
@(private = "file")
world_per_degree :: proc(center, ahead, behind: [2]f64) -> (vector: [2]f64, ok: bool) {
	from, to: [2]f64
	steps: f64
	behind_finite, ahead_finite := support.is_finite(behind), support.is_finite(ahead)
	switch {
	case behind_finite && ahead_finite:
		from, to, steps = behind, ahead, 2.0
	case !behind_finite && ahead_finite && support.is_finite(center):
		from, to, steps = center, ahead, 1.0
	case behind_finite && !ahead_finite && support.is_finite(center):
		from, to, steps = behind, center, 1.0
	case:
		return {}, false
	}
	d := (to - from) * (1.0 / (steps * FRAME_STEP_DEGREES))
	return d, d != {}
}

// Builds the 5 finite-difference coordinate samples `[center, east, west,
// north, south]` around `coord`, with `CRS_LAT_LNG_INVALID` for a step past
// `±90°`.
@(private = "file")
frame_sample_coords :: proc(coord: Crs_Lat_Lng) -> [5]Crs_Lat_Lng {
	step :: proc(coord: Crs_Lat_Lng, latitude, longitude: f64) -> Crs_Lat_Lng {
		to := Crs_Lat_Lng{coord.latitude + latitude, coord.longitude + longitude}
		return to if abs(to.latitude) <= 90.0 else CRS_LAT_LNG_INVALID
	}
	return {
		coord,
		step(coord, 0.0, FRAME_STEP_DEGREES),
		step(coord, 0.0, -FRAME_STEP_DEGREES),
		step(coord, FRAME_STEP_DEGREES, 0.0),
		step(coord, -FRAME_STEP_DEGREES, 0.0),
	}
}

// Converts the 5 projected world-square samples `[center, east, west, north,
// south]` into a `Local_Ground_Frame` according to `metric`.
@(private = "file")
frame_from_samples :: proc(
	coord: Crs_Lat_Lng,
	samples: [5][2]f64,
	metric: Distance_Metric,
	extent_meters: f64,
) -> Local_Ground_Frame {
	center, east_place, west_place, north_place, south_place :=
		samples[0], samples[1], samples[2], samples[3], samples[4]
	along_east, has_east := world_per_degree(center, east_place, west_place)
	along_north, has_north := world_per_degree(center, north_place, south_place)
	if !has_east || !has_north {
		return Local_Ground_Frame_Unavailable{}
	}
	switch m in metric {
	case Distance_Metric_Spherical:
		meridian_meters_per_degree := deg2rad(m.radius_m)
		parallel_meters_per_degree := meridian_meters_per_degree * math.cos(deg2rad(coord.latitude))
		frame := Ground_Frame {
			east  = along_east * (1.0 / parallel_meters_per_degree),
			north = along_north * (1.0 / meridian_meters_per_degree),
		}
		if ground_frame_is_finite(frame) {
			return Local_Ground_Frame_Geographic(frame)
		}
	case Distance_Metric_Planar:
		unit :: proc(v: [2]f64, extent_meters: f64) -> [2]f64 {
			return v * (1.0 / (support.hypot(v[0], v[1]) * extent_meters))
		}
		frame := Ground_Frame {
			east  = unit(along_east, extent_meters),
			north = unit(along_north, extent_meters),
		}
		if ground_frame_is_finite(frame) {
			return Local_Ground_Frame_Planar(frame)
		}
	}
	return Local_Ground_Frame_Unavailable{}
}

// Metric frame at a spherical pole, using grid `+x` and `-y` when the
// projection is smooth there (such as polar stereographic) and returning
// nil where the pole is singular (such as cylindrical projections).
@(private = "file")
pole_ground_frame :: proc(
	mapping: ^Crs_Mapping,
	place: [2]f64,
	coord: Crs_Lat_Lng,
	radius_m: f64,
) -> Maybe(Ground_Frame) {
	// The world units per meter along `axis`, and the longitude of the place it
	// was measured to.
	probe :: proc(
		mapping: ^Crs_Mapping,
		place: [2]f64,
		coord: Crs_Lat_Lng,
		radius_m: f64,
		axis: [2]f64,
	) -> (
		per_meter: f64,
		longitude: f64,
		ok: bool,
	) {
		exact_pole := abs(coord.latitude) >= 90.0
		step := f64(1e-6)
		for _ in 0 ..< 8 {
			for dir in ([2]f64{1.0, -1.0}) {
				candidate := place + dir * step * axis
				ends := [1]Crs_Lat_Lng{CRS_LAT_LNG_INVALID}
				crs_mapping_own_answers(mapping, {candidate}, ends[:])
				end := ends[0]
				if crs_lat_lng_is_finite(end) && abs(end.latitude) <= 90.0 {
					// Great-circle distance from an exact pole depends only on
					// latitude, avoiding `cos(90°)` rounding noise along a
					// cylindrical pole line.
					dist_m :=
						deg2rad(abs(end.latitude - coord.latitude)) * radius_m if exact_pole else ground_distance(coord, end, radius_m)
					return step / dist_m, end.longitude, dist_m > 0.0 && support.is_finite(dist_m)
				}
			}
			step *= 0.5
		}
		return 0.0, 0.0, false
	}
	per_meter_x, lng_x, has_x := probe(mapping, place, coord, radius_m, {1.0, 0.0})
	if !has_x {
		return nil
	}
	per_meter_y, lng_y, has_y := probe(mapping, place, coord, radius_m, {0.0, -1.0})
	if !has_y {
		return nil
	}
	if abs(math.sin(deg2rad(lng_y - lng_x))) <= 1e-6 {
		return nil
	}
	frame := Ground_Frame {
		east  = {per_meter_x, 0.0},
		north = {0.0, -per_meter_y},
	}
	if !ground_frame_is_finite(frame) {
		return nil
	}
	return frame
}

// How a map's geographic coordinates map to and from its world square, where
// tile 0/0/0 spans 0 to 1 on both axes and y grows down: Web Mercator's, the
// default, or a registered projection's.
//
// Each mapping converts positions in batches its own way, and has its own
// properties: whether it is Web Mercator, whether its world wraps, its valid
// world rectangle, its latitude range, its tile matrix set, its CRS unit
// scale, and its distance metric. Two mappings are equal when they are the
// same one: Mercator, or the same registered projection's
// (`world_mapping_equal`).
//
// The zero value is Mercator. Copy one with `world_mapping_clone`; free it with
// `world_mapping_destroy`.
World_Mapping :: struct {
	plane: Plane,
}

// The plane that a `World_Mapping` maps geographic coordinates to. Its
// variants are Web Mercator, whose world repeats east and west, and
// `^Crs_Mapping` (Strong), a registered projection's coordinate reference
// system.
@(private = "file")
Plane :: union #no_nil {
	Plane_Mercator,
	^Crs_Mapping,
}

// Web Mercator, whose world repeats east and west.
@(private = "file")
Plane_Mercator :: struct {}

// Retains the registered projection's mapping.
@(private = "file", require_results)
plane_clone :: proc(self: ^Plane) -> Plane {
	switch mapping in self^ {
	case Plane_Mercator:
		return Plane_Mercator{}
	case ^Crs_Mapping:
		return support.arc_clone(mapping)
	}
	return {}
}

// Releases the registered projection's mapping and leaves Mercator.
@(private = "file")
plane_destroy :: proc(self: ^Plane) {
	switch mapping in self^ {
	case Plane_Mercator:
	case ^Crs_Mapping:
		support.arc_release(mapping)
	}
	self^ = Plane_Mercator{}
}

// Whether both are Mercator, or the same mapping, by address.
@(private = "file", require_results)
plane_equal :: proc(a, b: Plane) -> bool {
	switch mapping in a {
	case Plane_Mercator:
		_, same := b.(Plane_Mercator)
		return same
	case ^Crs_Mapping:
		other, is_crs := b.(^Crs_Mapping)
		return is_crs && mapping == other
	}
	return false
}

// Web Mercator's mapping, the default, for code that needs a reference to it
// (the zero value, whose plane is `Plane_Mercator`).
@(rodata)
mercator := World_Mapping{}

// A mapping equal to `self`. Free it with `world_mapping_destroy`.
@(require_results)
world_mapping_clone :: proc(self: ^World_Mapping) -> World_Mapping {
	return {plane = plane_clone(&self.plane)}
}

// Releases its registered projection's mapping, if any, and leaves Mercator.
world_mapping_destroy :: proc(self: ^World_Mapping) {
	plane_destroy(&self.plane)
}

// Whether both are Mercator, or the same registered projection's.
@(require_results)
world_mapping_equal :: proc(a, b: World_Mapping) -> bool {
	return plane_equal(a.plane, b.plane)
}

// Writes `WorldMapping(Mercator)` or `WorldMapping(Crs(..))`.
world_mapping_debug_format :: proc(b: ^strings.Builder, self: ^World_Mapping) {
	strings.write_string(b, "WorldMapping(")
	switch mapping in self.plane {
	case Plane_Mercator:
		strings.write_string(b, "Mercator")
	case ^Crs_Mapping:
		strings.write_string(b, "Crs(")
		crs_mapping_debug_format(b, mapping)
		strings.write_byte(b, ')')
	}
	strings.write_byte(b, ')')
}

// A mapping of the registered projection `crs`, equal only to its
// clones. A registry makes one for each of its projections, which every
// map drawn in it shares. Takes ownership of one strong reference to `crs`.
// Returns memory from `allocator`; free it with `world_mapping_destroy`.
@(require_results)
world_mapping_make :: proc(crs: ^Crs, allocator := context.allocator) -> World_Mapping {
	return {plane = support.arc_create(crs_mapping_make(crs), crs_mapping_destroy, allocator)}
}

// `mercator`, or the registered projection's name. Borrowed: valid while
// `self` lives.
@(require_results)
world_mapping_name :: proc(self: ^World_Mapping) -> string {
	switch mapping in self.plane {
	case Plane_Mercator:
		return "mercator"
	case ^Crs_Mapping:
		return mapping.crs.name
	}
	return ""
}

// Whether the world repeats east and west, with world copies and
// longitude wrapping.
@(require_results)
world_mapping_wraps :: proc(self: ^World_Mapping) -> bool {
	switch mapping in self.plane {
	case Plane_Mercator:
		return true
	case ^Crs_Mapping:
		return mapping.crs.wraps
	}
	return false
}

// The valid rectangle inside the `[0, 1] × [0, 1]` world square: the full
// square on Mercator, or the normalized `valid_bounds` of a registered
// projection.
@(require_results)
world_mapping_valid_world_box :: proc(self: ^World_Mapping) -> World_Box {
	switch mapping in self.plane {
	case Plane_Mercator:
		return WORLD_BOX_FULL
	case ^Crs_Mapping:
		return mapping.valid_world_box
	}
	return {}
}

// The world-square rectangle that remains smooth for elastic camera
// overscroll: extends vertically past `[0, 1]` up to ±89.5° on Mercator,
// and equals `world_mapping_valid_world_box` on registered projections.
@(require_results)
world_mapping_elastic_world_box :: proc(self: ^World_Mapping) -> World_Box {
	switch mapping in self.plane {
	case Plane_Mercator:
		half_span := mercator_north(89.5) / (math.PI * 2.0)
		return {min = {0.0, 0.5 - half_span}, max = {1.0, 0.5 + half_span}}
	case ^Crs_Mapping:
		return mapping.valid_world_box
	}
	return {}
}

// The latitudes `[south, north]` in degrees that the world keeps for
// GeoJSON line/polygon clipping: Mercator's limit, or the registered
// projection's declared `latitude_range`.
@(require_results)
world_mapping_latitude_range :: proc(self: ^World_Mapping) -> [2]f64 {
	switch mapping in self.plane {
	case Plane_Mercator:
		return {-LATITUDE_MAX, LATITUDE_MAX}
	case ^Crs_Mapping:
		return mapping.crs.latitude_range
	}
	return {}
}

// `lat_lng` in the world copy that longitudes from -180 to 180 cover,
// where the world wraps; unchanged where it doesn't.
@(require_results)
world_mapping_wrap :: proc(self: ^World_Mapping, lat_lng: Lat_Lng) -> Lat_Lng {
	return lat_lng_wrapped(lat_lng) if world_mapping_wraps(self) else lat_lng
}

// The tile grid whose tile 0/0/0 is the world square:
// `TILE_MATRIX_SET_WEB_MERCATOR` on Mercator.
@(require_results)
world_mapping_tile_matrix_set :: proc(self: ^World_Mapping) -> Tile_Matrix_Set {
	switch mapping in self.plane {
	case Plane_Mercator:
		return TILE_MATRIX_SET_WEB_MERCATOR
	case ^Crs_Mapping:
		return mapping.crs.tile_matrix_set
	}
	return {}
}

// Meters per CRS unit: `1.0` on Mercator, or the registered projection's
// declared `meters_per_unit`.
@(require_results)
world_mapping_meters_per_unit :: proc(self: ^World_Mapping) -> f64 {
	switch mapping in self.plane {
	case Plane_Mercator:
		return 1.0
	case ^Crs_Mapping:
		return mapping.crs.meters_per_unit
	}
	return 0
}

// The zoom-0 world width in meters: `2π * EARTH_RADIUS_M` on Mercator,
// or `extent_at_zoom0 * meters_per_unit` for a registered projection.
@(require_results)
world_mapping_world_extent_meters :: proc(self: ^World_Mapping) -> f64 {
	switch mapping in self.plane {
	case Plane_Mercator:
		return 2.0 * math.PI * EARTH_RADIUS_M
	case ^Crs_Mapping:
		return mapping.crs.tile_matrix_set.extent_at_zoom0 * mapping.crs.meters_per_unit
	}
	return 0
}

// How ground distances are measured in this projection.
@(require_results)
world_mapping_distance_metric :: proc(self: ^World_Mapping) -> Distance_Metric {
	switch mapping in self.plane {
	case Plane_Mercator:
		return DISTANCE_METRIC_EARTH
	case ^Crs_Mapping:
		return mapping.crs.distance_metric
	}
	return {}
}

// Whether this projection represents geographic coordinates on a sphere
// with a meaningful North direction (`true` for Mercator and spherical
// CRSs, `false` for `Distance_Metric_Planar` planes such as `identity`
// or `org.maplibre.mlnrs.plugin.planar`).
@(require_results)
world_mapping_is_geographic :: proc(self: ^World_Mapping) -> bool {
	_, is_planar := world_mapping_distance_metric(self).(Distance_Metric_Planar)
	return !is_planar
}

// Each geographic coordinate in `coords` to its place in the world
// square, into `world`, which is as long: NaN where the projection has
// none. Mercator puts a latitude past its limit on the square's edge, as
// `world_mapping_project` does and `world_mapping_project_from_center` and
// `world_mapping_places_from_lat_lngs` don't.
world_mapping_world_from_lat_lngs :: proc(self: ^World_Mapping, coords: []Crs_Lat_Lng, world: [][2]f64) {
	switch mapping in self.plane {
	case Plane_Mercator:
		mercator_places(coords, world, mercator_latitude)
		// `LATITUDE_MAX` is rounded to `f64`, so the forward formula
		// lands ~5e-16 outside `[0, 1]` at the clamped latitude edges.
		for &point in world {
			if support.is_finite(point[1]) {
				point[1] = clamp_f64(point[1], 0.0, 1.0)
			}
		}
	case ^Crs_Mapping:
		crs_mapping_world_from_lat_lngs(mapping, coords, world)
	}
}

// Each geographic coordinate in `coords` to its place on the plane of the
// world square, into `places`, which is as long, as
// `world_mapping_world_from_lat_lngs` does, but on Mercator past its
// latitude limit too, outside the square, where the buffers of its edge
// tiles reach.
world_mapping_places_from_lat_lngs :: proc(self: ^World_Mapping, coords: []Crs_Lat_Lng, places: [][2]f64) {
	switch mapping in self.plane {
	case Plane_Mercator:
		mercator_places(coords, places, proc(latitude: f64) -> f64 {return latitude})
	case ^Crs_Mapping:
		crs_mapping_world_from_lat_lngs(mapping, coords, places)
	}
}

// Each place in the world square of `world` to geographic coordinates in
// `coords`, which is as long, with latitude clamped to `[-90, 90]`. A
// registered projection's place that has no answer of its own takes the
// nearest one inside `valid_world_box`, or else the last one with an
// answer on the line to its center, or else the converter's own finite
// answer there; `CRS_LAT_LNG_INVALID` where there is none of these.
world_mapping_lat_lngs_from_world :: proc(self: ^World_Mapping, world: [][2]f64, coords: []Crs_Lat_Lng) {
	switch mapping in self.plane {
	case Plane_Mercator:
		for i in 0 ..< min(len(coords), len(world)) {
			answer := mercator_lat_lng(world[i])
			coords[i] = answer if crs_lat_lng_is_finite(answer) else CRS_LAT_LNG_INVALID
		}
	case ^Crs_Mapping:
		crs_mapping_lat_lngs_from_world(mapping, world, coords)
	}
}

// Each place in the world square of `world` to its own geographic
// coordinates in `coords`, which is as long, without substituting a
// nearby fallback location where the projection has no inverse. Places
// outside the projection's invertible domain or `[-90, 90]` latitude
// receive `CRS_LAT_LNG_INVALID`.
world_mapping_own_lat_lngs_from_world :: proc(self: ^World_Mapping, world: [][2]f64, coords: []Crs_Lat_Lng) {
	switch mapping in self.plane {
	case Plane_Mercator:
		for i in 0 ..< min(len(coords), len(world)) {
			answer := mercator_lat_lng(world[i])
			has_answer := crs_lat_lng_is_finite(answer) && abs(answer.latitude) <= 90.0
			coords[i] = answer if has_answer else CRS_LAT_LNG_INVALID
		}
	case ^Crs_Mapping:
		crs_mapping_own_answers(mapping, world, coords)
		for &coord in coords {
			if !crs_lat_lng_is_finite(coord) || abs(coord.latitude) > 90.0 {
				coord = CRS_LAT_LNG_INVALID
			}
		}
	}
}

// The place of `lat_lng` in the world square, NaN where the projection
// has none.
@(require_results)
world_mapping_world_from_lat_lng :: proc(self: ^World_Mapping, lat_lng: ^Lat_Lng) -> [2]f64 {
	world: [1][2]f64
	world_mapping_world_from_lat_lngs(self, {crs_lat_lng_from_lat_lng(lat_lng^)}, world[:])
	return world[0]
}

// The location of a place in the world square, as
// `world_mapping_lat_lngs_from_world` finds it. Fails with an
// `Invalid_Argument` error where it finds none.
world_mapping_lat_lng_from_world :: proc(self: ^World_Mapping, world: ^[2]f64) -> (lat_lng: Lat_Lng, err: Error) {
	coords := [1]Crs_Lat_Lng{CRS_LAT_LNG_INVALID}
	world_mapping_lat_lngs_from_world(self, {world^}, coords[:])
	if !crs_lat_lng_is_finite(coords[0]) {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "the projection \"")
		strings.write_string(&b, world_mapping_name(self))
		strings.write_string(&b, "\" has no location at the world position ")
		support.write_rust_display_f64(&b, world.x)
		strings.write_string(&b, ", ")
		support.write_rust_display_f64(&b, world.y)
		return {}, error_invalid_argument(strings.to_string(b))
	}
	return lat_lng_with_mode(coords[0].latitude, coords[0].longitude, .Unwrapped)
}

// The point of `lat_lng` in a world `scale` times the tile size wide, a
// latitude past Mercator's limit on the square's edge.
@(require_results)
world_mapping_project :: proc(self: ^World_Mapping, lat_lng: ^Lat_Lng, scale: f64) -> [2]f64 {
	world_size := scale * TILE_SIZE_D
	world := world_mapping_world_from_lat_lng(self, lat_lng)
	return world * world_size
}

// The location of a point in a world `scale` times the tile size wide,
// in the world copy that `wrap_mode` asks for where the world wraps.
// Fails as `world_mapping_lat_lng_from_world` does.
world_mapping_unproject :: proc(
	self: ^World_Mapping,
	point: ^[2]f64,
	scale: f64,
	wrap_mode: Wrap_Mode,
) -> (
	lat_lng: Lat_Lng,
	err: Error,
) {
	world_size := scale * TILE_SIZE_D
	world := point^ / world_size
	location := world_mapping_lat_lng_from_world(self, &world) or_return
	return world_mapping_wrap(self, location) if wrap_mode == .Wrapped else location, nil
}

// The place of `lat_lng` in a world `scale` times the tile size wide,
// measured from the world square's center, with y down, where a
// camera keeps its center: measured from the center, a location near it
// keeps the precision that the offset of the square's corner would
// round away. On Mercator it goes past the latitude limit too, as the
// globe's center and an unconstrained one do, up to a finite distance
// past the square's edge at the poles. NaN where the projection has no
// place for it.
@(require_results)
world_mapping_project_from_center :: proc(self: ^World_Mapping, lat_lng: ^Lat_Lng, scale: f64) -> [2]f64 {
	world_size := scale * TILE_SIZE_D
	if plane_equal(self.plane, Plane_Mercator{}) {
		return {lat_lng.lon / DEGREES_MAX * world_size, -mercator_north(lat_lng.lat) / (math.PI * 2.0) * world_size}
	}
	place := world_mapping_world_from_lat_lng(self, lat_lng)
	return (place - 0.5) * world_size
}

// The location of a place in a world `scale` times the tile size wide,
// measured from the world square's center, as
// `world_mapping_project_from_center` measures it, in the world copy that
// `wrap_mode` asks for where the world wraps. A place of a registered
// projection without a location of its own takes the one that
// `world_mapping_lat_lngs_from_world` falls back on, and a coordinate that
// is NaN where there is none is `lat_lng_saturating`'s.
@(require_results)
world_mapping_unproject_from_center :: proc(
	self: ^World_Mapping,
	point: ^[2]f64,
	scale: f64,
	wrap_mode: Wrap_Mode,
) -> Lat_Lng {
	world_size := scale * TILE_SIZE_D
	if plane_equal(self.plane, Plane_Mercator{}) {
		longitude := point.x / world_size * DEGREES_MAX
		latitude := mercator_latitude_at(-point.y / world_size * (math.PI * 2.0))
		return lat_lng_saturating(latitude, longitude, wrap_mode)
	}
	coords := [1]Crs_Lat_Lng{CRS_LAT_LNG_INVALID}
	place := 0.5 + point^ / world_size
	world_mapping_lat_lngs_from_world(self, {place}, coords[:])
	lat_lng := lat_lng_saturating(coords[0].latitude, coords[0].longitude, .Unwrapped)
	return world_mapping_wrap(self, lat_lng) if wrap_mode == .Wrapped else lat_lng
}

// Whether a place in the world square has a location of its own,
// rather than the nearest one that `world_mapping_lat_lngs_from_world`
// falls back on: always on Mercator.
@(require_results)
world_mapping_has_lat_lng :: proc(self: ^World_Mapping, world: ^[2]f64) -> bool {
	switch mapping in self.plane {
	case Plane_Mercator:
		return true
	case ^Crs_Mapping:
		return crs_mapping_has_lat_lng(mapping, world^)
	}
	return false
}

// How many meters of height a world unit stands for at `lat_lng`, the
// scale that the map draws heights at there, such as terrain,
// extrusions and the camera's altitude: on Mercator, the ground meters
// a world unit spans at its latitude, so that heights match the ground;
// in a registered projection, `extent_at_zoom0 * meters_per_unit`.
@(require_results)
world_mapping_height_meters_per_world_unit :: proc(self: ^World_Mapping, lat_lng: ^Lat_Lng) -> f64 {
	switch _ in self.plane {
	case Plane_Mercator:
		return mercator_meters_per_world_unit(lat_lng.lat)
	case ^Crs_Mapping:
		return world_mapping_world_extent_meters(self)
	}
	return 0
}

// How many meters on the ground a world unit spans at `coord`, along
// `step`, a short step in the world square from its place:
// - On Mercator, the scale at its latitude, the same in every direction.
// - In a registered projection with `Distance_Metric_Planar`,
//   `world_mapping_world_extent_meters` (Euclidean CRS meters), or `NaN`
//   where `coord` has no finite place.
// - In a registered projection with `Distance_Metric_Spherical`, the
//   great-circle distance on a sphere of `radius_m` from `coord` to the
//   location at the step's end, over the step's length.
@(require_results)
world_mapping_ground_meters_per_world_unit :: proc(self: ^World_Mapping, coord: Crs_Lat_Lng, step: [2]f64) -> f64 {
	mapping, is_crs := self.plane.(^Crs_Mapping)
	if !is_crs {
		return mercator_meters_per_world_unit(coord.latitude)
	}
	place := [1][2]f64{NO_WORLD}
	crs_mapping_world_from_lat_lngs(mapping, {coord}, place[:])
	if !support.is_finite(place[0]) {
		return math.nan_f64()
	}
	switch metric in mapping.crs.distance_metric {
	case Distance_Metric_Planar:
		return world_mapping_world_extent_meters(self)
	case Distance_Metric_Spherical:
		length := support.hypot(step[0], step[1])
		if !support.is_finite(length) || length == 0.0 {
			return math.nan_f64()
		}
		start := place[0]
		// Probe along the step axis inside the projection's own
		// invertible domain (no boundary clamping), shrinking the step
		// if needed at domain edges.
		step_scale := f64(1.0)
		for _ in 0 ..< 16 {
			d := step_scale * step
			for dir in ([2]f64{1.0, -1.0}) {
				candidate := start + dir * d
				if candidate == start {
					continue
				}
				end := [1]Crs_Lat_Lng{CRS_LAT_LNG_INVALID}
				crs_mapping_own_answers(mapping, {candidate}, end[:])
				if crs_lat_lng_is_finite(end[0]) && abs(end[0].latitude) <= 90.0 {
					return ground_distance(coord, end[0], metric.radius_m) / (step_scale * length)
				}
			}
			step_scale *= 0.5
		}
	}
	return math.nan_f64()
}

// The classified `Local_Ground_Frame` at each place in the world square
// of `places`, into `frames`, which is as long.
//
// Distinguishes genuinely oriented geographic frames
// (`Local_Ground_Frame_Geographic`), planar CRS frames
// (`Local_Ground_Frame_Planar`), geographic poles
// (`Local_Ground_Frame_At_Pole`, carrying a smooth pole's grid-aligned
// metric scale when available), and out-of-domain or degenerate points
// (`Local_Ground_Frame_Unavailable`).
world_mapping_local_ground_frames :: proc(self: ^World_Mapping, places: [][2]f64, frames: []Local_Ground_Frame) {
	mapping, is_crs := self.plane.(^Crs_Mapping)
	if !is_crs {
		for i in 0 ..< min(len(frames), len(places)) {
			if !support.is_finite(places[i]) {
				frames[i] = Local_Ground_Frame_Unavailable{}
				continue
			}
			lat := mercator_lat_lng(places[i]).latitude
			if abs(lat) >= 90.0 - POLE_EPSILON_DEG {
				pole := Pole.North if lat >= 0.0 else Pole.South
				frames[i] = Local_Ground_Frame_At_Pole {
					pole = pole,
				}
				continue
			}
			per_meter := 1.0 / mercator_meters_per_world_unit(lat)
			if support.is_finite(per_meter) {
				frames[i] = Local_Ground_Frame_Geographic {
					east  = {per_meter, 0.0},
					north = {0.0, -per_meter},
				}
			} else {
				frames[i] = Local_Ground_Frame_Unavailable{}
			}
		}
		return
	}

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	coords := make([]Crs_Lat_Lng, len(places), context.temp_allocator)
	slice.fill(coords, CRS_LAT_LNG_INVALID)
	crs_mapping_own_answers(mapping, places, coords)

	// Each location and the four a step east, west, north and south of
	// it, so that a projection converts all of them in one batch.
	samples := make([dynamic]Crs_Lat_Lng, 0, len(places) * 5, context.temp_allocator)
	for coord in coords {
		if crs_lat_lng_is_finite(coord) && abs(coord.latitude) <= 90.0 {
			steps := frame_sample_coords(coord)
			append(&samples, ..steps[:])
		} else {
			for _ in 0 ..< 5 {
				append(&samples, CRS_LAT_LNG_INVALID)
			}
		}
	}
	sampled := make([][2]f64, len(samples), context.temp_allocator)
	slice.fill(sampled, NO_WORLD)
	crs_mapping_world_from_lat_lngs(mapping, samples[:], sampled)

	extent_meters := world_mapping_world_extent_meters(self)
	metric := mapping.crs.distance_metric
	for i in 0 ..< min(len(frames), len(places)) {
		place, coord := places[i], coords[i]
		if !crs_lat_lng_is_finite(coord) || abs(coord.latitude) > 90.0 {
			frames[i] = Local_Ground_Frame_Unavailable{}
			continue
		}
		if spherical, is_spherical := metric.(Distance_Metric_Spherical);
		   is_spherical && abs(coord.latitude) >= 90.0 - POLE_EPSILON_DEG {
			pole := Pole.North if coord.latitude >= 0.0 else Pole.South
			frames[i] = Local_Ground_Frame_At_Pole {
				pole   = pole,
				metric = pole_ground_frame(mapping, place, coord, spherical.radius_m),
			}
			continue
		}
		window := [5][2]f64 {
			sampled[5 * i],
			sampled[5 * i + 1],
			sampled[5 * i + 2],
			sampled[5 * i + 3],
			sampled[5 * i + 4],
		}
		frames[i] = frame_from_samples(coord, window, metric, extent_meters)
	}
}

// The classified `Local_Ground_Frame` at a geographic coordinate `lat_lng`,
// without heap allocations.
@(require_results)
world_mapping_local_ground_frame_at :: proc(self: ^World_Mapping, lat_lng: ^Lat_Lng) -> Local_Ground_Frame {
	lat, lon := lat_lng.lat, lat_lng.lon
	if !support.is_finite(lat) || !support.is_finite(lon) || abs(lat) > 90.0 {
		return Local_Ground_Frame_Unavailable{}
	}
	mapping, is_crs := self.plane.(^Crs_Mapping)
	if !is_crs {
		if abs(lat) >= 90.0 - POLE_EPSILON_DEG {
			pole := Pole.North if lat >= 0.0 else Pole.South
			return Local_Ground_Frame_At_Pole{pole = pole}
		}
		per_meter := 1.0 / mercator_meters_per_world_unit(lat)
		if support.is_finite(per_meter) && per_meter > 0.0 {
			return Local_Ground_Frame_Geographic{east = {per_meter, 0.0}, north = {0.0, -per_meter}}
		}
		return Local_Ground_Frame_Unavailable{}
	}

	coord := Crs_Lat_Lng{lat, lon}
	metric := mapping.crs.distance_metric
	wraps := mapping.crs.wraps
	valid := mapping.valid_world_box

	in_valid :: proc(valid: World_Box, wraps: bool, place: [2]f64) -> bool {
		return(
			support.is_finite(place) &&
			place[1] >= valid.min.y &&
			place[1] <= valid.max.y &&
			(wraps || (place[0] >= valid.min.x && place[0] <= valid.max.x)) \
		)
	}

	if spherical, is_spherical := metric.(Distance_Metric_Spherical);
	   is_spherical && abs(lat) >= 90.0 - POLE_EPSILON_DEG {
		place := [1][2]f64{NO_WORLD}
		crs_mapping_world_from_lat_lngs(mapping, {coord}, place[:])
		if !in_valid(valid, wraps, place[0]) || !crs_mapping_has_lat_lng(mapping, place[0]) {
			return Local_Ground_Frame_Unavailable{}
		}
		pole := Pole.North if lat >= 0.0 else Pole.South
		return Local_Ground_Frame_At_Pole {
			pole = pole,
			metric = pole_ground_frame(mapping, place[0], coord, spherical.radius_m),
		}
	}

	samples := frame_sample_coords(coord)
	sampled := [5][2]f64{NO_WORLD, NO_WORLD, NO_WORLD, NO_WORLD, NO_WORLD}
	crs_mapping_world_from_lat_lngs(mapping, samples[:], sampled[:])
	if !in_valid(valid, wraps, sampled[0]) || !crs_mapping_has_lat_lng(mapping, sampled[0]) {
		return Local_Ground_Frame_Unavailable{}
	}
	return frame_from_samples(coord, sampled, metric, world_mapping_world_extent_meters(self))
}

// The metric `Ground_Frame` at each place in the world square of
// `places`, into `frames`, which is as long: nil where the projection
// has no location of its own, the metric is singular (as at a cylindrical
// projection's poles), or the projection has no place a step east or
// north of it.
//
// Equivalent to `world_mapping_local_ground_frames` mapped through
// `local_ground_frame_metric_frame`.
world_mapping_ground_frames :: proc(self: ^World_Mapping, places: [][2]f64, frames: []Maybe(Ground_Frame)) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	classified := make([]Local_Ground_Frame, len(places), context.temp_allocator)
	slice.fill(classified, Local_Ground_Frame(Local_Ground_Frame_Unavailable{}))
	world_mapping_local_ground_frames(self, places, classified)
	for i in 0 ..< min(len(frames), len(classified)) {
		frame, ok := local_ground_frame_metric_frame(classified[i])
		frames[i] = frame if ok else nil
	}
}

// `frame` of the world square in units `tile_units` times smaller, a tile's;
// nil where there is none or it isn't finite.
@(private = "file")
frame_in_tile_units :: proc(frame: Maybe(Ground_Frame), tile_units: f64) -> Maybe(Ground_Frame) {
	world_frame, has_frame := frame.?
	if !has_frame {
		return nil
	}
	tile_frame := ground_frame_scaled(world_frame, tile_units)
	return tile_frame if ground_frame_is_finite(tile_frame) else nil
}

// `world_mapping_ground_frames` at each point of `tile`, in the tile's
// units (`EXTENT` across it), with the frames in the same units. Returns
// memory from `allocator`.
@(require_results)
world_mapping_tile_ground_frames :: proc(
	self: ^World_Mapping,
	tile: ^Canonical_Tile_ID,
	points: [][2]i16,
	allocator := context.allocator,
) -> []Maybe(Ground_Frame) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(allocator == context.temp_allocator)
	tiles := support.powi(f64(2.0), i32(tile.z))
	tile_units := f64(EXTENT) * tiles
	corner := [2]f64{f64(tile.x), f64(tile.y)}
	places := make([][2]f64, len(points), context.temp_allocator)
	for point, i in points {
		places[i] = (corner + ([2]f64)(point) / f64(EXTENT)) / tiles
	}
	frames := make([dynamic]Maybe(Ground_Frame), len(places), allocator)
	world_mapping_ground_frames(self, places, frames[:])
	for &frame in frames {
		frame = frame_in_tile_units(frame, tile_units)
	}
	return frames[:]
}

// `world_mapping_ground_frames` at one point of `tile`, in the tile's
// units (`EXTENT` across it), with the frame in the same units.
@(require_results)
world_mapping_tile_ground_frame :: proc(
	self: ^World_Mapping,
	tile: ^Canonical_Tile_ID,
	point: [2]f64,
) -> (
	frame: Ground_Frame,
	ok: bool,
) {
	tiles := support.powi(f64(2.0), i32(tile.z))
	tile_units := f64(EXTENT) * tiles
	place := ([2]f64{f64(tile.x), f64(tile.y)} + point / f64(EXTENT)) / tiles
	frames: [1]Maybe(Ground_Frame)
	world_mapping_ground_frames(self, {place}, frames[:])
	return frame_in_tile_units(frames[0], tile_units).?
}

// The places in the world square of a lng/lat box sampled on a grid,
// 17 points on a side with its edges and corners, and how far its edges
// stray from the lines between neighboring samples, which a shape that
// holds the samples grows by to hold the box. Corners alone miss most of
// a box whose edges curve, as a parallel does around a pole, and the
// inside of the box matters where a projection runs off to infinity.
// Returns memory from `allocator`; free it with `box_samples_destroy`.
@(require_results)
world_mapping_lng_lat_box_samples :: proc(
	self: ^World_Mapping,
	bounds: ^Lat_Lng_Bounds,
	allocator := context.allocator,
) -> Box_Samples {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(allocator == context.temp_allocator)
	coords := box_sample_coords(bounds, context.temp_allocator)
	world := make([][2]f64, len(coords), context.temp_allocator)
	world_mapping_world_from_lat_lngs(self, coords[:], world)
	return box_samples_make(world, allocator)
}

// The rectangle in the world square around a lng/lat box, as
// `box_samples_world_box` finds it from the box's samples (or directly
// from its corners on rectilinear Web Mercator).
@(require_results)
world_mapping_lng_lat_box_to_world_box :: proc(self: ^World_Mapping, bounds: ^Lat_Lng_Bounds) -> World_Box {
	if plane_equal(self.plane, Plane_Mercator{}) {
		if lat_lng_bounds_is_empty(bounds) {
			nan := math.nan_f64()
			return {min = {nan, nan}, max = {nan, nan}}
		}
		sw := mercator_point({mercator_latitude(bounds.sw.lat), bounds.sw.lon})
		ne := mercator_point({mercator_latitude(bounds.ne.lat), bounds.ne.lon})
		return {
			min = {support.min_num(sw[0], ne[0]), support.min_num(sw[1], ne[1])},
			max = {support.max_num(sw[0], ne[0]), support.max_num(sw[1], ne[1])},
		}
	}
	samples := world_mapping_lng_lat_box_samples(self, bounds)
	defer box_samples_destroy(&samples)
	return box_samples_world_box(&samples)
}

// A mapping crosses as the name of its registered projection, or none for
// Mercator's, and the reading side takes the mapping that the
// `Style_Registry` in its context has by that name.
// impl(Wire)
world_mapping_write :: proc(self: ^World_Mapping, w: ^mln_wire.Writer) {
	mapping, is_registered := self.plane.(^Crs_Mapping)
	mln_wire.wire_write(&is_registered, w)
	if is_registered {
		mln_wire.write_str(w, mapping.crs.name)
	}
}

// Reads what `world_mapping_write` wrote: a clone of the registry's mapping
// (free it with `world_mapping_destroy`), or Mercator.
// impl(Wire)
world_mapping_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == World_Mapping {
	registered := mln_wire.wire_read(bool, r) or_return
	if !registered {
		return {}, true
	}
	name := mln_wire.read_str(r) or_return
	registry, found := mln_wire.context_part(r.context_, Style_Registry)
	if !found {
		mln_wire.reader_fail(r, "a projection without a registry to resolve it against")
		return {}, false
	}
	projection := style_registry_projection(registry, name)
	if projection == nil || map_projection_is_spherical(projection) {
		mln_wire.reader_fail(r, "unknown projection")
		return {}, false
	}
	world := map_projection_world(projection)
	return world_mapping_clone(&world), true
}

// The ground distance in meters between two geographic coordinates on a
// sphere of radius `radius_m` (meters): by the haversine formula, which keeps
// centimeter accuracy across a few pixels at the highest zooms, where the
// spherical law of cosines rounds them to nothing.
@(private = "file")
ground_distance :: proc(a, b: Crs_Lat_Lng, radius_m: f64) -> f64 {
	lat_a, lat_b := math.to_radians(a.latitude), math.to_radians(b.latitude)
	half_latitude := (lat_b - lat_a) / 2.0
	half_longitude := math.to_radians(b.longitude - a.longitude) / 2.0
	haversine :=
		support.powi(math.sin(half_latitude), 2) +
		math.cos(lat_a) * math.cos(lat_b) * support.powi(math.sin(half_longitude), 2)
	chord := math.sqrt(haversine)
	// Rounding can take it past 1; a NaN stays NaN.
	return 2.0 * radius_m * support.asin(1.0 if chord > 1.0 else chord)
}

// `latitude` within Web Mercator's limit, past which Mercator puts every
// location on the world square's edge.
@(private = "file")
mercator_latitude :: proc(latitude: f64) -> f64 {
	return clamp_f64(latitude, -LATITUDE_MAX, LATITUDE_MAX)
}

// How many meters on the ground a world unit of Web Mercator spans at
// `latitude`, kept within Mercator's limit: the length of the parallel.
@(private = "file")
mercator_meters_per_world_unit :: proc(latitude: f64) -> f64 {
	return math.cos(deg2rad(mercator_latitude(latitude))) * (math.PI * 2.0) * EARTH_RADIUS_M
}

// How far north of the equator Web Mercator puts `latitude`, in radians,
// in a world 2π wide: asinh(tan φ), which is ln(tan(π/4 + φ/2)) and stays
// finite at the poles.
@(private = "file")
mercator_north :: proc(latitude: f64) -> f64 {
	return support.asinh(support.tan(deg2rad(latitude)))
}

// The latitude in degrees that Web Mercator puts `north` of the equator, in
// a world 2π wide: the inverse of `mercator_north`.
@(private = "file")
mercator_latitude_at :: proc(north: f64) -> f64 {
	return rad2deg(support.atan(support.sinh(north)))
}

// Web Mercator's places of `coords` into `places`, each latitude through
// `latitude` first: NaN where a coordinate isn't finite.
@(private = "file")
mercator_places :: proc(coords: []Crs_Lat_Lng, places: [][2]f64, $latitude: proc(latitude: f64) -> f64) {
	for i in 0 ..< min(len(places), len(coords)) {
		coord := coords[i]
		if crs_lat_lng_is_finite(coord) {
			places[i] = mercator_point({latitude(coord.latitude), coord.longitude})
		} else {
			places[i] = NO_WORLD
		}
	}
}

// Web Mercator's place in the world square of a geographic coordinate.
@(private = "file")
mercator_point :: proc(coord: Crs_Lat_Lng) -> [2]f64 {
	return {0.5 + coord.longitude / DEGREES_MAX, 0.5 - mercator_north(coord.latitude) / (math.PI * 2.0)}
}

// The geographic coordinate of a place in Web Mercator's world square, the
// inverse of `mercator_point`; NaN where the place isn't finite.
@(private = "file")
mercator_lat_lng :: proc(place: [2]f64) -> Crs_Lat_Lng {
	x, y := place.x, place.y
	return {mercator_latitude_at((0.5 - y) * (math.PI * 2.0)), (x - 0.5) * DEGREES_MAX}
}
