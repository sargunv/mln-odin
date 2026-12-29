package mln_plugins_projections

import "core:math"
import mln_plugin "mln:plugin_sdk"

// Style `projection.type` name for `Epsg4326_Plugin`.
EPSG_4326_NAME :: "EPSG:4326"

// Equatorial meters per degree on a sphere of radius `MEAN_EARTH_RADIUS_M`.
@(private = "file")
METERS_PER_DEGREE :: f64(math.TAU * mln_plugin.MEAN_EARTH_RADIUS_M / 360.0)

// Equirectangular / Plate Carrée (`EPSG:4326`) projection plugin.
//
// Tile `0/0/0` has `origin = (-180°, 90°)` and `extent_at_zoom0 = 360°`.
// `valid_bounds` restricts tile coverage and camera clamping to the top half
// (`[-180°, -90°]..[180°, 90°]`), matching standard two-tile zoom-1
// (`1/0/0` = western hemisphere, `1/1/0` = eastern hemisphere) EPSG:4326
// grids while keeping horizontal world wrapping enabled.
Epsg4326_Plugin :: struct {}

// The type of `Epsg4326_Plugin`, which `register` adds. It owns nothing, so
// `destroy` is nil. The batch slots are nil, so a batch is converted pair by
// pair.
@(rodata)
epsg4326_plugin_type := mln_plugin.Projection_Plugin_Type(Epsg4326_Plugin) {
	desc    = epsg4326_plugin_desc,
	forward = epsg4326_plugin_forward,
	inverse = epsg4326_plugin_inverse,
}

@(require_results)
epsg4326_plugin_desc :: proc(plugin: ^Epsg4326_Plugin) -> mln_plugin.Projection_Desc {
	desc := mln_plugin.projection_desc_make(
		EPSG_4326_NAME,
		mln_plugin.Tile_Matrix_Set{{-180.0, 90.0}, 360.0},
		{-90.0, 90.0},
	)
	desc.valid_bounds = mln_plugin.Crs_Bounds{{-180.0, -90.0}, {180.0, 90.0}}
	desc.meters_per_unit = METERS_PER_DEGREE
	desc.wraps = true
	return desc
}

// No result for a non-finite coordinate or a latitude outside `[-90, 90]`.
@(require_results)
epsg4326_plugin_forward :: proc(
	plugin: ^Epsg4326_Plugin,
	coord: mln_plugin.Lat_Lng,
) -> (
	point: mln_plugin.Crs_Point,
	ok: bool,
) {
	if !mln_plugin.lat_lng_is_finite(coord) || !(-90.0 <= coord.latitude && coord.latitude <= 90.0) {
		return {}, false
	}
	return mln_plugin.Crs_Point{coord.longitude, coord.latitude}, true
}

// No result for a non-finite point or `y` outside `[-90, 90]`.
@(require_results)
epsg4326_plugin_inverse :: proc(
	plugin: ^Epsg4326_Plugin,
	point: mln_plugin.Crs_Point,
) -> (
	coord: mln_plugin.Lat_Lng,
	ok: bool,
) {
	if !mln_plugin.crs_point_is_finite(point) || !(-90.0 <= point.y && point.y <= 90.0) {
		return {}, false
	}
	return mln_plugin.Lat_Lng{point.y, point.x}, true
}
