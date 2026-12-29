package mln_plugin_sdk

import "mln:support"

// Earth's mean radius in meters (IUGG), used by `DISTANCE_METRIC_EARTH`.
MEAN_EARTH_RADIUS_M :: f64(6_371_008.8)

// A 2D point in a coordinate reference system's planar coordinates.
Crs_Point :: struct {
	x: f64,
	y: f64,
}
#assert(size_of(Crs_Point) == 16)
#assert(offset_of(Crs_Point, y) == 8)

// Sentinel value indicating a position outside the projection's domain.
CRS_POINT_INVALID :: Crs_Point{F64_NAN, F64_NAN}

@(require_results)
crs_point_is_finite :: proc(p: Crs_Point) -> bool {
	return support.is_finite(p.x) && support.is_finite(p.y)
}

// An axis-aligned rectangle in CRS coordinates (`min.x < max.x`, `min.y < max.y`,
// with `y` growing north/up).
Crs_Bounds :: struct {
	min: Crs_Point,
	max: Crs_Point,
}
#assert(size_of(Crs_Bounds) == 32)
#assert(offset_of(Crs_Bounds, max) == 16)

@(require_results)
crs_bounds_is_valid :: proc(b: Crs_Bounds) -> bool {
	return crs_point_is_finite(b.min) && crs_point_is_finite(b.max) && b.min.x < b.max.x && b.min.y < b.max.y
}

// Square power-of-two quadtree tile grid over a CRS plane: tile `0/0/0` has
// top-left corner `origin` (`min_x`, `max_y`) and side length
// `extent_at_zoom0` in CRS units, and each zoom level splits every tile into
// four.
Tile_Matrix_Set :: struct {
	// Top-left corner of tile `0/0/0` (`min_x`, `max_y`) in CRS units.
	origin:          Crs_Point,
	// Side length of tile `0/0/0` in CRS units (`> 0`).
	extent_at_zoom0: f64,
}
#assert(size_of(Tile_Matrix_Set) == 24)
#assert(offset_of(Tile_Matrix_Set, extent_at_zoom0) == 16)

// Full CRS bounds of tile `0/0/0`.
@(require_results)
tile_matrix_set_full_bounds :: proc(tms: Tile_Matrix_Set) -> Crs_Bounds {
	return {{tms.origin.x, tms.origin.y - tms.extent_at_zoom0}, {tms.origin.x + tms.extent_at_zoom0, tms.origin.y}}
}

// CRS bounds of XYZ tile `(z, x, y)` (where `y = 0` is the northernmost row).
@(require_results)
tile_matrix_set_tile_bounds :: proc(tms: Tile_Matrix_Set, z: u8, x, y: u32) -> Crs_Bounds {
	tiles := support.powi(f64(2.0), i32(z))
	tile_extent := tms.extent_at_zoom0 / tiles
	min_x := tms.origin.x + f64(x) * tile_extent
	max_x := min_x + tile_extent
	max_y := tms.origin.y - f64(y) * tile_extent
	min_y := max_y - tile_extent
	return {{min_x, min_y}, {max_x, max_y}}
}

// How ground distances (such as meters per pixel) are measured in a CRS.
Distance_Metric :: union #no_nil {
	Distance_Metric_Spherical,
	Distance_Metric_Planar,
}
// Great-circle distance on a sphere of radius `radius_m` (meters).
Distance_Metric_Spherical :: struct {
	radius_m: f64,
}
// Flat Euclidean distance in CRS coordinates scaled by `meters_per_unit`.
Distance_Metric_Planar :: struct {}

// Earth's mean spherical radius (`MEAN_EARTH_RADIUS_M`).
DISTANCE_METRIC_EARTH :: Distance_Metric(Distance_Metric_Spherical{radius_m = MEAN_EARTH_RADIUS_M})

// Static configuration of a projection plugin.
Projection_Desc :: struct {
	// Namespaced name as written in style JSON `projection.type` (must contain
	// `:` or `.`, such as `"EPSG:3413"` or `"org.maplibre.mlnrs.plugin.planar"`).
	// Borrowed: valid while the plugin lives.
	name:            string,
	tile_matrix_set: Tile_Matrix_Set,
	// Valid rectangle inside tile `0/0/0` in CRS coordinates. Tile cover skips
	// tiles outside this rectangle, camera constraints stay inside it, and
	// out-of-domain inverse lookups clamp to it first.
	valid_bounds:    Crs_Bounds,
	// `[south, north]` latitude clipping range in degrees (`-90 <= south <
	// north <= 90`) used when reprojecting GeoJSON lines and polygons.
	latitude_range:  [2]f64,
	// Meters per CRS unit (`1.0` for meter-based CRSs, `0.3048` for
	// international feet, etc.).
	meters_per_unit: f64,
	// Whether the world repeats horizontally across world copies and wraps
	// longitudes across ±180°. When `true`, `valid_bounds` must span the full
	// horizontal width of `tile_matrix_set`.
	wraps:           bool,
	// How ground distances are measured.
	distance_metric: Distance_Metric,
}

// Creates a descriptor covering the full zoom-0 square with
// `meters_per_unit = 1.0`, `wraps = false`, and `DISTANCE_METRIC_EARTH`.
@(require_results)
projection_desc_make :: proc(
	name: string,
	tile_matrix_set: Tile_Matrix_Set,
	latitude_range: [2]f64,
) -> Projection_Desc {
	return {
		name = name,
		tile_matrix_set = tile_matrix_set,
		valid_bounds = tile_matrix_set_full_bounds(tile_matrix_set),
		latitude_range = latitude_range,
		meters_per_unit = 1.0,
		distance_metric = DISTANCE_METRIC_EARTH,
	}
}

// A custom planar coordinate reference system and its quadtree tile grid,
// implemented by a plugin over its own type `P`. Register it with
// `plugin_registrar_add_projection_plugin`.
//
// Conversions must be orientation-preserving (right-handed with CRS `+y` up:
// rotated grids such as polar or south-west CRSs are supported, reflected
// grids are not). Implementations must be thread-safe because coordinate
// conversion runs concurrently on map, render, GeoJSON, tile layout worker, and
// snapshot projection threads. Crosses threads.
Projection_Plugin_Type :: struct($P: typeid) {
	// Returns the projection's name, tile matrix set, valid bounds, latitude
	// clipping range, units, wrapping flag, and distance metric.
	desc:          proc(plugin: ^P) -> Projection_Desc,
	// Converts a WGS84 geographic coordinate to planar CRS coordinates; `ok`
	// is false if it is outside the projection's domain.
	forward:       proc(plugin: ^P, coord: Lat_Lng) -> (point: Crs_Point, ok: bool),
	// Converts planar CRS coordinates to a WGS84 geographic coordinate;
	// `ok` is false if it is outside the projection's domain.
	inverse:       proc(plugin: ^P, point: Crs_Point) -> (coord: Lat_Lng, ok: bool),
	// Converts a batch of WGS84 coordinates into `out` (same length). Override
	// it for a batch-oriented backend such as PROJ or SIMD kernels.
	// Out-of-domain inputs write `CRS_POINT_INVALID` (`NaN`). nil: calls
	// `forward` for each pair of `out` and `coords`.
	forward_batch: proc(plugin: ^P, coords: []Lat_Lng, out: []Crs_Point),
	// Converts a batch of CRS points into `out` (same length). Override it
	// for a batch-oriented backend such as PROJ or SIMD kernels.
	// Out-of-domain inputs write `LAT_LNG_INVALID` (`NaN`). nil: calls
	// `inverse` for each pair of `out` and `points`.
	inverse_batch: proc(plugin: ^P, points: []Crs_Point, out: []Lat_Lng),
	// nil when `P` owns nothing.
	destroy:       proc(plugin: ^P),
}
