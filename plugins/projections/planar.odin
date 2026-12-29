package mln_plugins_projections

import "base:runtime"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// Default style `projection.type` name for `Planar_Plugin`.
PLANAR_NAME :: "org.maplibre.mlnrs.plugin.planar"

// Flat Euclidean coordinate system for indoor floor plans, CAD drawings, or
// non-Earth maps.
//
// The valid plane covers `bounds` (`[min_x, max_x] × [min_y, max_y]`) inside
// a square tile `0/0/0` whose side is `max(width, height)` anchored at the
// top-left corner `(min_x, max_y)`. Ground distances and height scaling use
// `Distance_Metric_Planar` and the configured `meters_per_unit`.
//
// Because MapLibre camera and GeoJSON APIs carry coordinates as WGS 84
// `Lat_Lng`, `Planar_Plugin` maps the plane linearly around `bounds`'s center
// onto `[-45°, 45°]` along the longer axis (with 1:1 aspect ratio), so every
// point inside `bounds` (and up to 2× outside) has an exact, invertible
// `Lat_Lng` representation. Use `planar_plugin_inverse` and
// `planar_plugin_forward` to convert floor-plan coordinates when setting
// camera targets or building GeoJSON features.
Planar_Plugin :: struct {
	name:             string, // Owned.
	bounds:           mln_plugin.Crs_Bounds,
	extent:           f64,
	center:           mln_plugin.Crs_Point,
	degrees_per_unit: f64,
	meters_per_unit:  f64,
	allocator:        runtime.Allocator,
}

// Returns memory from `allocator`; free with `planar_plugin_destroy`.
@(require_results)
planar_plugin_clone :: proc(plugin: ^Planar_Plugin, allocator := context.allocator) -> Planar_Plugin {
	result := plugin^
	result.name = strings.clone(plugin.name, allocator)
	result.allocator = allocator
	return result
}

planar_plugin_destroy :: proc(plugin: ^Planar_Plugin) {
	delete(plugin.name, plugin.allocator)
	plugin^ = {}
}

// Creates a flat planar projection over `[0, width] × [0, height]` in
// meters, registered under `PLANAR_NAME` (`"org.maplibre.mlnrs.plugin.planar"`).
// Returns memory from `allocator`; free with `planar_plugin_destroy`.
@(require_results)
planar_plugin_make :: proc(width, height: f64, allocator := context.allocator) -> Planar_Plugin {
	return planar_plugin_with_bounds(mln_plugin.Crs_Bounds{{0.0, 0.0}, {width, height}}, allocator)
}

// Creates a flat planar projection over `bounds`, registered under
// `PLANAR_NAME`. Call `planar_plugin_name` to override the registered name.
// Returns memory from `allocator`; free with `planar_plugin_destroy`.
@(require_results)
planar_plugin_with_bounds :: proc(bounds: mln_plugin.Crs_Bounds, allocator := context.allocator) -> Planar_Plugin {
	extent := support.max_num(bounds.max.x - bounds.min.x, bounds.max.y - bounds.min.y)
	center := mln_plugin.Crs_Point {
		support.midpoint(bounds.min.x, bounds.max.x),
		support.midpoint(bounds.min.y, bounds.max.y),
	}
	return {
		name = strings.clone(PLANAR_NAME, allocator),
		bounds = bounds,
		extent = extent,
		center = center,
		degrees_per_unit = 90.0 / extent,
		meters_per_unit = 1.0,
		allocator = allocator,
	}
}

// Sets the registered projection name (must contain `:` or `.`). Takes
// ownership of `plugin`; `name` is copied with the plugin's allocator.
@(require_results)
planar_plugin_name :: proc(plugin: Planar_Plugin, name: string) -> Planar_Plugin {
	result := plugin
	result.name = strings.clone(name, plugin.allocator)
	delete(plugin.name, plugin.allocator)
	return result
}

// Sets the length of one CRS unit in meters (default `1.0`; e.g. `0.3048`
// for international feet). Takes ownership of `plugin`.
@(require_results)
planar_plugin_meters_per_unit :: proc(plugin: Planar_Plugin, meters_per_unit: f64) -> Planar_Plugin {
	result := plugin
	result.meters_per_unit = meters_per_unit
	return result
}

// The type of `Planar_Plugin`. The batch slots are nil, so a batch is converted
// pair by pair.
@(rodata)
planar_plugin_type := mln_plugin.Projection_Plugin_Type(Planar_Plugin) {
	desc    = planar_plugin_desc,
	forward = planar_plugin_forward,
	inverse = planar_plugin_inverse,
	destroy = planar_plugin_destroy,
}

// The descriptor's `name` borrows `plugin`.
@(require_results)
planar_plugin_desc :: proc(plugin: ^Planar_Plugin) -> mln_plugin.Projection_Desc {
	desc := mln_plugin.projection_desc_make(
		plugin.name,
		mln_plugin.Tile_Matrix_Set{{plugin.bounds.min.x, plugin.bounds.max.y}, plugin.extent},
		{-90.0, 90.0},
	)
	desc.valid_bounds = plugin.bounds
	desc.meters_per_unit = plugin.meters_per_unit
	desc.distance_metric = mln_plugin.Distance_Metric_Planar{}
	return desc
}

// No result for a non-finite coordinate.
@(require_results)
planar_plugin_forward :: proc(
	plugin: ^Planar_Plugin,
	coord: mln_plugin.Lat_Lng,
) -> (
	point: mln_plugin.Crs_Point,
	ok: bool,
) {
	if !mln_plugin.lat_lng_is_finite(coord) {
		return {}, false
	}
	return mln_plugin.Crs_Point {
			plugin.center.x + coord.longitude / plugin.degrees_per_unit,
			plugin.center.y + coord.latitude / plugin.degrees_per_unit,
		},
		true
}

// No result for a non-finite point or one that maps outside `[-90, 90]`
// latitude or `[-180, 180]` longitude.
@(require_results)
planar_plugin_inverse :: proc(
	plugin: ^Planar_Plugin,
	point: mln_plugin.Crs_Point,
) -> (
	coord: mln_plugin.Lat_Lng,
	ok: bool,
) {
	if !mln_plugin.crs_point_is_finite(point) {
		return {}, false
	}
	latitude := (point.y - plugin.center.y) * plugin.degrees_per_unit
	longitude := (point.x - plugin.center.x) * plugin.degrees_per_unit
	if -90.0 <= latitude && latitude <= 90.0 && -180.0 <= longitude && longitude <= 180.0 {
		return mln_plugin.Lat_Lng{latitude, longitude}, true
	}
	return {}, false
}
