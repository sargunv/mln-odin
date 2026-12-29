package mln_style

// Planar coordinate reference systems that a map can draw in: an app
// registers each with its registry, and a style's `projection.type` names
// one. A `World_Mapping` maps geographic coordinates to and from the world
// square that a map draws in: Web Mercator's, or a registered projection's.

import "base:runtime"
import "core:math"
import "core:strings"
import "mln:support"

// The earth's mean radius in meters (IUGG), used by `DISTANCE_METRIC_EARTH`.
MEAN_EARTH_RADIUS_M :: f64(6_371_008.8)

// Latitude margin in degrees within which a point is treated as lying at a
// geographic pole (~1.1 m), where meridians converge and true North has no
// unique direction.
POLE_EPSILON_DEG :: f64(1e-5)

// A geographic pole.
Pole :: enum {
	North,
	South,
}

// Where true geographic North points in a map view: an `f64` is the clockwise
// angle in degrees from screen-up to true geographic North, in `(-180, 180]`; a
// `Pole` is the geographic pole that the queried point lies at, where meridians
// converge and North has no unique direction. The zero value is unavailable.
North_Direction :: union #no_nil {
	North_Direction_Unavailable,
	f64,
	Pole,
}

// The active projection has no geographic North (for example, a planar
// projection), or the queried point is out of domain or occluded on the
// far side of the globe.
North_Direction_Unavailable :: struct {}

// Returns the clockwise angle in degrees if `North_Direction` is an angle, or
// nil at a pole or when unavailable.
@(require_results)
north_direction_angle_degrees :: proc(self: North_Direction) -> Maybe(f64) {
	switch deg in self {
	case f64:
		return deg
	case Pole, North_Direction_Unavailable:
	}
	return nil
}

// Wraps an angle in degrees to `(-180, 180]`, normalizing `-0.0` to `0.0` and
// `-180.0` to `180.0`.
@(require_results)
wrap_degrees_signed :: proc(degrees: f64) -> f64 {
	wrapped := support.rem_euclid(degrees + 180.0, 360.0) - 180.0
	switch {
	case wrapped == 0.0:
		return 0.0
	case wrapped <= -180.0:
		return 180.0
	}
	return wrapped
}

// A 2D point in a coordinate reference system's planar coordinates. Its layout
// is the plugin ABI's.
Crs_Point :: struct {
	x: f64,
	y: f64,
}
#assert(size_of(Crs_Point) == 16)
#assert(offset_of(Crs_Point, x) == 0)
#assert(offset_of(Crs_Point, y) == 8)

// Sentinel value indicating a position outside the projection's domain.
CRS_POINT_INVALID :: Crs_Point{f64(0h7FF8_0000_0000_0000), f64(0h7FF8_0000_0000_0000)}

@(require_results)
crs_point_is_finite :: proc(self: Crs_Point) -> bool {
	return support.is_finite(self.x) && support.is_finite(self.y)
}

// A geographic coordinate in degrees (`latitude`, `longitude`) passed to or
// returned from a `Crs_Converter`. May hold `CRS_LAT_LNG_INVALID` (`NaN`)
// when a CRS point lies outside the projection's domain. Its layout is the
// plugin ABI's.
Crs_Lat_Lng :: struct {
	latitude:  f64,
	longitude: f64,
}
#assert(size_of(Crs_Lat_Lng) == 16)
#assert(offset_of(Crs_Lat_Lng, latitude) == 0)
#assert(offset_of(Crs_Lat_Lng, longitude) == 8)

// Sentinel value indicating no geographic location exists at a CRS point.
CRS_LAT_LNG_INVALID :: Crs_Lat_Lng{f64(0h7FF8_0000_0000_0000), f64(0h7FF8_0000_0000_0000)}

@(require_results)
crs_lat_lng_is_finite :: proc(self: Crs_Lat_Lng) -> bool {
	return support.is_finite(self.latitude) && support.is_finite(self.longitude)
}

@(require_results)
crs_lat_lng_from_lat_lng :: proc(value: Lat_Lng) -> Crs_Lat_Lng {
	return {value.lat, value.lon}
}

// An axis-aligned rectangle in CRS coordinates (`min.x < max.x`, `min.y < max.y`,
// with `y` growing north/up). Its layout is the plugin ABI's.
Crs_Bounds :: struct {
	min: Crs_Point,
	max: Crs_Point,
}
#assert(size_of(Crs_Bounds) == 32)
#assert(offset_of(Crs_Bounds, min) == 0)
#assert(offset_of(Crs_Bounds, max) == 16)

@(require_results)
crs_bounds_is_valid :: proc(self: Crs_Bounds) -> bool {
	return(
		crs_point_is_finite(self.min) &&
		crs_point_is_finite(self.max) &&
		self.min.x < self.max.x &&
		self.min.y < self.max.y \
	)
}

// How ground distances (such as meters per pixel) are measured in a CRS. The
// default is `DISTANCE_METRIC_EARTH`, not the zero value.
Distance_Metric :: union #no_nil {
	Distance_Metric_Spherical,
	Distance_Metric_Planar,
}

// Great-circle distance on a sphere of radius `radius_m` (in meters)
// between geographic coordinates.
Distance_Metric_Spherical :: struct {
	radius_m: f64,
}

// Flat Euclidean distance in CRS coordinates multiplied by
// `Crs.meters_per_unit`. Suitable for indoor floor plans, CAD, or
// non-geographic planar maps.
Distance_Metric_Planar :: struct {}

// Earth's mean spherical radius (`MEAN_EARTH_RADIUS_M`).
DISTANCE_METRIC_EARTH :: Distance_Metric(Distance_Metric_Spherical{radius_m = MEAN_EARTH_RADIUS_M})

// Converts positions between WGS84 geographic coordinates and a coordinate
// reference system's planar coordinates, a batch at a time. A position that
// has no answer comes out as `CRS_POINT_INVALID` / `CRS_LAT_LNG_INVALID`
// (`NaN`). Conversions must be orientation-preserving (right-handed with CRS
// `+y` up: rotated grids such as polar or south-west CRSs are supported,
// reflected grids are not). The map calls it concurrently from any thread.
//
// An implementation embeds this struct and finds itself with `container_of`;
// its vtable's `destroy` frees it. Crosses threads.
Crs_Converter :: struct {
	vtable: ^Crs_Converter_VTable,
}

Crs_Converter_VTable :: struct {
	forward: proc(converter: ^Crs_Converter, coords: []Crs_Lat_Lng, out: []Crs_Point),
	inverse: proc(converter: ^Crs_Converter, points: []Crs_Point, out: []Crs_Lat_Lng),
	// Frees the implementation.
	destroy: proc(converter: ^Crs_Converter),
}

// Converts each geographic coordinate in `coords` to CRS coordinates in
// `out`, which has the same length.
crs_converter_forward :: proc(converter: ^Crs_Converter, coords: []Crs_Lat_Lng, out: []Crs_Point) {
	converter.vtable.forward(converter, coords, out)
}

// Converts each CRS point in `points` to geographic coordinates in `out`,
// which has the same length.
crs_converter_inverse :: proc(converter: ^Crs_Converter, points: []Crs_Point, out: []Crs_Lat_Lng) {
	converter.vtable.inverse(converter, points, out)
}

// The square, power-of-two quad tile grid over a coordinate reference
// system's plane (an OGC Two Dimensional Tile Matrix Set quadtree): tile
// 0/0/0 is the square of side `extent_at_zoom0` whose top-left corner is
// `origin` (`min_x`, `max_y`), and each zoom level splits every tile into
// four.
Tile_Matrix_Set :: struct {
	// The CRS coordinates of the top-left corner of tile 0/0/0 (`min_x`,
	// `max_y`).
	origin:          Crs_Point,
	// The side of tile 0/0/0, in the CRS's units (`> 0`).
	extent_at_zoom0: f64,
}

// Web Mercator's grid (`EPSG:3857` meters), used by `mercator`, `globe`,
// and `vertical-perspective`: tile 0/0/0 spans half the equator each way
// from the origin.
TILE_MATRIX_SET_WEB_MERCATOR :: Tile_Matrix_Set {
	origin          = {-math.PI * EARTH_RADIUS_M, math.PI * EARTH_RADIUS_M},
	extent_at_zoom0 = 2.0 * math.PI * EARTH_RADIUS_M,
}

// The full CRS bounds covered by tile `0/0/0`.
@(require_results)
tile_matrix_set_full_bounds :: proc(self: ^Tile_Matrix_Set) -> Crs_Bounds {
	return {
		min = {self.origin.x, self.origin.y - self.extent_at_zoom0},
		max = {self.origin.x + self.extent_at_zoom0, self.origin.y},
	}
}

// The CRS bounds covered by XYZ tile `(z, x, y)` (where `y = 0` is the
// northernmost row).
@(require_results)
tile_matrix_set_tile_bounds :: proc(self: ^Tile_Matrix_Set, z: u8, x, y: u32) -> Crs_Bounds {
	tiles := support.powi(f64(2.0), i32(z))
	tile_extent := self.extent_at_zoom0 / tiles
	min_x := self.origin.x + f64(x) * tile_extent
	max_x := min_x + tile_extent
	max_y := self.origin.y - f64(y) * tile_extent
	min_y := max_y - tile_extent
	return {min = {min_x, min_y}, max = {max_x, max_y}}
}

// Converts CRS bounds inside tile `0/0/0` to normalized `[0, 1]` world
// square coordinates (with `y` growing down).
@(private, require_results)
tile_matrix_set_world_box_from_crs_bounds :: proc(self: ^Tile_Matrix_Set, bounds: Crs_Bounds) -> World_Box {
	extent := self.extent_at_zoom0
	min_x := support.clamp_nan((bounds.min.x - self.origin.x) / extent, 0.0, 1.0)
	max_x := support.clamp_nan((bounds.max.x - self.origin.x) / extent, 0.0, 1.0)
	min_y := support.clamp_nan((self.origin.y - bounds.max.y) / extent, 0.0, 1.0)
	max_y := support.clamp_nan((self.origin.y - bounds.min.y) / extent, 0.0, 1.0)
	return {min = {min_x, min_y}, max = {max_x, max_y}}
}

// A planar coordinate reference system and the tile grid over it, which a
// map draws in when its style's `projection.type` names it. Every tiled
// source of the map is taken to be cut in that grid, and its tiles draw as
// they are. The CRS plane is right-handed (orientation-preserving with `+y`
// up; rotations are supported, reflections are not).
//
// Held by value (`crs_make`, `crs_identity`) or behind a refcount
// (`support.arc_create(crs, crs_destroy, allocator)`).
// Free a value with `crs_destroy`, which leaves `arc` as it is.
Crs :: struct {
	using arc:       support.Arc,
	// The namespaced name that `projection.type` gives, such as `EPSG:2193`
	// or `org.maplibre.mlnrs.plugin.planar`. Bare names without a colon or dot are
	// reserved for built-in style-spec projections. Owned.
	name:            string,
	converter:       ^Crs_Converter, // Owned.
	tile_matrix_set: Tile_Matrix_Set,
	// Valid rectangle inside tile `0/0/0` in CRS coordinates. Tile cover
	// skips tiles outside this box, camera constraints stay inside it, and
	// out-of-domain inverse queries clamp to it first.
	valid_bounds:    Crs_Bounds,
	// `[south, north]` latitude clipping range in degrees (`-90 <= south <
	// north <= 90`) used when reprojecting GeoJSON lines and polygons.
	latitude_range:  [2]f64,
	// Meters per CRS unit (`1.0` for meter-based CRSs, `0.3048` for
	// international feet, etc.). Scales heights (terrain, extrusions,
	// hillshade, camera altitude) and planar distances.
	meters_per_unit: f64,
	// Whether the world repeats horizontally across world copies and wraps
	// longitudes across ±180°. When `true`, `valid_bounds` must span the full
	// horizontal width of `tile_matrix_set`.
	wraps:           bool,
	// How ground distances (e.g. meters per pixel) are measured.
	distance_metric: Distance_Metric,
	// Frees `name`; `arc.allocator` is the refcounted block's.
	name_allocator:  runtime.Allocator,
}

// Creates a CRS with the full zoom-0 square as `valid_bounds`,
// `meters_per_unit = 1.0`, `wraps = false`, and `DISTANCE_METRIC_EARTH`.
// Takes ownership of `converter`; copies `name`. Returns memory from
// `allocator`; free it with `crs_destroy`.
@(require_results)
crs_make :: proc(
	name: string,
	converter: ^Crs_Converter,
	tile_matrix_set: Tile_Matrix_Set,
	latitude_range: [2]f64,
	allocator := context.allocator,
) -> Crs {
	tile_matrix_set := tile_matrix_set
	return {
		name = strings.clone(name, allocator),
		converter = converter,
		tile_matrix_set = tile_matrix_set,
		valid_bounds = tile_matrix_set_full_bounds(&tile_matrix_set),
		latitude_range = latitude_range,
		meters_per_unit = 1.0,
		distance_metric = DISTANCE_METRIC_EARTH,
		name_allocator = allocator,
	}
}

// Validates this CRS's custom namespaced name, tile matrix set, bounds,
// latitude range, units, and distance metric. The error's strings live in
// temp memory.
crs_validate :: proc(self: ^Crs) -> (err: Register_Error) {
	if !is_namespaced_projection_name(self.name) {
		return Register_Error_Projection_Name(strings.clone(self.name, context.temp_allocator))
	}
	invalid :: proc(self: ^Crs, reason: string) -> Register_Error {
		return Register_Error_Invalid_Projection{strings.clone(self.name, context.temp_allocator), reason}
	}
	origin, extent := self.tile_matrix_set.origin, self.tile_matrix_set.extent_at_zoom0
	if !crs_point_is_finite(origin) || !support.is_finite(extent) || extent <= 0.0 {
		return invalid(self, "tile matrix set needs a finite origin and a positive, finite extent")
	}
	if !crs_bounds_is_valid(self.valid_bounds) {
		return invalid(self, "valid_bounds must be finite with min.x < max.x and min.y < max.y")
	}
	full := tile_matrix_set_full_bounds(&self.tile_matrix_set)
	tol := 1e-9 * extent
	if self.valid_bounds.min.x < full.min.x - tol ||
	   self.valid_bounds.max.x > full.max.x + tol ||
	   self.valid_bounds.min.y < full.min.y - tol ||
	   self.valid_bounds.max.y > full.max.y + tol {
		return invalid(self, "valid_bounds must lie within the zoom 0 tile matrix set square")
	}
	if self.wraps &&
	   (abs(self.valid_bounds.min.x - full.min.x) > tol || abs(self.valid_bounds.max.x - full.max.x) > tol) {
		return invalid(self, "a wrapping projection's valid_bounds must span the full horizontal extent")
	}
	south, north := self.latitude_range[0], self.latitude_range[1]
	if !(south >= -90.0 && south <= 90.0) || !(north >= -90.0 && north <= 90.0) || south >= north {
		return invalid(self, "latitude_range must be finite [south, north] within [-90, 90] with south < north")
	}
	if !support.is_finite(self.meters_per_unit) || self.meters_per_unit <= 0.0 {
		return invalid(self, "meters_per_unit must be positive and finite")
	}
	if spherical, is_spherical := self.distance_metric.(Distance_Metric_Spherical);
	   is_spherical && (!support.is_finite(spherical.radius_m) || spherical.radius_m <= 0.0) {
		return invalid(self, "spherical distance metric radius_m must be positive and finite")
	}
	return nil
}

// The built-in identity projection (`"identity"`): longitude and latitude
// in degrees pass straight through onto a `180° × 180°` zoom-0 tile
// square centered on `(0°, 0°)`, whose units count as meters on a plane,
// so that its zoom 0 world is 180 m wide. Returns memory from `allocator`;
// free it with `crs_destroy`.
@(require_results)
crs_identity :: proc(allocator := context.allocator) -> Crs {
	name := Projection_Name(PROJECTION_NAME_IDENTITY)
	converter := new_clone(
		Identity_Converter{crs_converter = {vtable = &identity_converter_vtable}, allocator = allocator},
		allocator,
	)
	crs := crs_make(
		projection_name_as_str(&name),
		&converter.crs_converter,
		{origin = {-90.0, 90.0}, extent_at_zoom0 = 180.0},
		{-90.0, 90.0},
		allocator,
	)
	crs.distance_metric = Distance_Metric_Planar{}
	return crs
}

// Frees `name` and destroys `converter`. Leaves the zero value but for `arc`.
crs_destroy :: proc(self: ^Crs) {
	delete(self.name, self.name_allocator)
	if self.converter != nil {
		self.converter.vtable.destroy(self.converter)
	}
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Writes `Crs { name: .., tile_matrix_set: .., valid_bounds: ..,
// latitude_range: .., meters_per_unit: .., wraps: .., distance_metric: .., .. }`,
// without the converter.
crs_debug_format :: proc(b: ^strings.Builder, self: ^Crs) {
	write_point :: proc(b: ^strings.Builder, point: Crs_Point) {
		strings.write_string(b, "CrsPoint { x: ")
		support.write_rust_debug_f64(b, point.x)
		strings.write_string(b, ", y: ")
		support.write_rust_debug_f64(b, point.y)
		strings.write_string(b, " }")
	}
	strings.write_string(b, "Crs { name: ")
	support.write_rust_debug_str(b, self.name)
	strings.write_string(b, ", tile_matrix_set: TileMatrixSet { origin: ")
	write_point(b, self.tile_matrix_set.origin)
	strings.write_string(b, ", extent_at_zoom0: ")
	support.write_rust_debug_f64(b, self.tile_matrix_set.extent_at_zoom0)
	strings.write_string(b, " }, valid_bounds: CrsBounds { min: ")
	write_point(b, self.valid_bounds.min)
	strings.write_string(b, ", max: ")
	write_point(b, self.valid_bounds.max)
	strings.write_string(b, " }, latitude_range: [")
	support.write_rust_debug_f64(b, self.latitude_range[0])
	strings.write_string(b, ", ")
	support.write_rust_debug_f64(b, self.latitude_range[1])
	strings.write_string(b, "], meters_per_unit: ")
	support.write_rust_debug_f64(b, self.meters_per_unit)
	strings.write_string(b, ", wraps: ")
	strings.write_string(b, "true" if self.wraps else "false")
	strings.write_string(b, ", distance_metric: ")
	switch metric in self.distance_metric {
	case Distance_Metric_Spherical:
		strings.write_string(b, "Spherical { radius_m: ")
		support.write_rust_debug_f64(b, metric.radius_m)
		strings.write_string(b, " }")
	case Distance_Metric_Planar:
		strings.write_string(b, "Planar")
	}
	strings.write_string(b, ", .. }")
}

// The identity projection's converter: `(longitude, latitude)` in degrees
// pass straight through as CRS `(x, y)`.
@(private = "file")
Identity_Converter :: struct {
	crs_converter: Crs_Converter,
	allocator:     runtime.Allocator, // Frees the converter.
}

@(private = "file", rodata)
identity_converter_vtable := Crs_Converter_VTable {
	forward = identity_converter_forward,
	inverse = identity_converter_inverse,
	destroy = identity_converter_destroy,
}

@(private = "file")
identity_converter_forward :: proc(converter: ^Crs_Converter, coords: []Crs_Lat_Lng, out: []Crs_Point) {
	for i in 0 ..< min(len(out), len(coords)) {
		out[i] = {coords[i].longitude, coords[i].latitude}
	}
}

@(private = "file")
identity_converter_inverse :: proc(converter: ^Crs_Converter, points: []Crs_Point, out: []Crs_Lat_Lng) {
	for i in 0 ..< min(len(out), len(points)) {
		out[i] = {points[i].y, points[i].x}
	}
}

@(private = "file")
identity_converter_destroy :: proc(converter: ^Crs_Converter) {
	self := container_of(converter, Identity_Converter, "crs_converter")
	free(self, self.allocator)
}
