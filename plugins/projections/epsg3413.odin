package mln_plugins_projections

import "core:c/libc"
import "core:math"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// Style `projection.type` name for `Epsg3413_Plugin`.
EPSG_3413_NAME :: "EPSG:3413"

// WGS 84 ellipsoid semi-major axis in meters and flattening.
@(private = "file")
SEMI_MAJOR_AXIS :: f64(6_378_137.0)
// `1.0 / 298.257_223_563` as an f64 division rounds it. The compiler folds a
// constant expression exactly and rounds once, one ulp above this.
@(private = "file")
FLATTENING :: f64(0h3F6B_775A_84F3_E128)

// Latitude of true scale and central meridian pointing down from the North
// Pole, in degrees.
@(private = "file")
TRUE_SCALE_LATITUDE :: f64(70.0)
@(private = "file")
CENTRAL_MERIDIAN :: f64(-45.0)

// NSIDC Sea Ice Polar Stereographic North (`EPSG:3413`), by the formulas of
// Snyder's *Map Projections: A Working Manual* (1987): forward by (15-9),
// (14-15), (21-34), (21-30), and (21-31); inverse by (20-18), (21-40), (7-13),
// the series (3-5), and (20-16).
//
// Tile `0/0/0` is the square `8,388,608 m` on a side centered on the North
// Pole (`origin = (-4_194_304, 4_194_304)`), matching NASA GIBS.
Epsg3413_Plugin :: struct {
	eccentricity: f64,
	rho_per_t:    f64,
	series:       [4]f64,
}

// `epsg3413_plugin_make()`.
@(require_results)
epsg3413_plugin_default :: proc() -> Epsg3413_Plugin {
	return epsg3413_plugin_make()
}

// Creates an `EPSG:3413` projection registered under `EPSG_3413_NAME`.
@(require_results)
epsg3413_plugin_make :: proc() -> Epsg3413_Plugin {
	// A variable, so that each operation below rounds: the compiler folds a
	// constant expression exactly.
	flattening := FLATTENING
	e2 := flattening * (2.0 - flattening)
	eccentricity := math.sqrt(e2)
	latitude := math.to_radians(TRUE_SCALE_LATITUDE)
	sin, cos := support.sin_cos(latitude)
	m := cos / math.sqrt(1.0 - e2 * support.powi(sin, 2))
	e4, e6, e8 := support.powi(e2, 2), support.powi(e2, 3), support.powi(e2, 4)
	return {
		eccentricity = eccentricity,
		rho_per_t = SEMI_MAJOR_AXIS * m / snyder_t(eccentricity, latitude),
		series = {
			e2 / 2.0 + 5.0 * e4 / 24.0 + e6 / 12.0 + 13.0 * e8 / 360.0,
			7.0 * e4 / 48.0 + 29.0 * e6 / 240.0 + 811.0 * e8 / 11_520.0,
			7.0 * e6 / 120.0 + 81.0 * e8 / 1_120.0,
			4_279.0 * e8 / 161_280.0,
		},
	}
}

// Snyder's `t` of a latitude in radians on an ellipsoid of eccentricity `e`:
// 0 at the North Pole, growing toward the South Pole.
@(private = "file")
snyder_t :: proc(e: f64, latitude: f64) -> f64 {
	e_sin := e * math.sin(latitude)
	return libc.tan(math.PI / 4 - latitude / 2.0) / math.pow((1.0 - e_sin) / (1.0 + e_sin), e / 2.0)
}

// The type of `Epsg3413_Plugin`, which `register` adds. It owns nothing, so
// `destroy` is nil. The batch slots are nil, so a batch is converted pair by
// pair.
@(rodata)
epsg3413_plugin_type := mln_plugin.Projection_Plugin_Type(Epsg3413_Plugin) {
	desc    = epsg3413_plugin_desc,
	forward = epsg3413_plugin_forward,
	inverse = epsg3413_plugin_inverse,
}

@(require_results)
epsg3413_plugin_desc :: proc(plugin: ^Epsg3413_Plugin) -> mln_plugin.Projection_Desc {
	return mln_plugin.projection_desc_make(
		EPSG_3413_NAME,
		mln_plugin.Tile_Matrix_Set{{-4_194_304.0, 4_194_304.0}, 8_388_608.0},
		{-53.0, 90.0},
	)
}

// No result for a non-finite coordinate or a latitude outside `(-90, 90]`.
@(require_results)
epsg3413_plugin_forward :: proc(
	plugin: ^Epsg3413_Plugin,
	coord: mln_plugin.Lat_Lng,
) -> (
	point: mln_plugin.Crs_Point,
	ok: bool,
) {
	if !mln_plugin.lat_lng_is_finite(coord) || coord.latitude <= -90.0 || coord.latitude > 90.0 {
		return {}, false
	}
	rho := plugin.rho_per_t * snyder_t(plugin.eccentricity, math.to_radians(coord.latitude))
	sin, cos := support.sin_cos(math.to_radians(coord.longitude - CENTRAL_MERIDIAN))
	return mln_plugin.Crs_Point{rho * sin, -rho * cos}, true
}

// No result for a non-finite point.
@(require_results)
epsg3413_plugin_inverse :: proc(
	plugin: ^Epsg3413_Plugin,
	point: mln_plugin.Crs_Point,
) -> (
	coord: mln_plugin.Lat_Lng,
	ok: bool,
) {
	if !mln_plugin.crs_point_is_finite(point) {
		return {}, false
	}
	a, b, c, d := plugin.series[0], plugin.series[1], plugin.series[2], plugin.series[3]
	chi := math.PI / 2 - 2.0 * libc.atan(libc.hypot(point.x, point.y) / plugin.rho_per_t)
	latitude :=
		chi + a * math.sin(2.0 * chi) + b * math.sin(4.0 * chi) + c * math.sin(6.0 * chi) + d * math.sin(8.0 * chi)
	longitude := CENTRAL_MERIDIAN + math.to_degrees(libc.atan2(point.x, -point.y))
	return mln_plugin.Lat_Lng{math.to_degrees(latitude), support.rem_euclid(longitude + 180.0, 360.0) - 180.0}, true
}
