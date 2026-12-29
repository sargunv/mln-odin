package mln_plugin_sdk

// Options & callback info

// GeoJSON tiling defaults for a geometry (`Source_Kind_Options`) plugin source.
Geometry_Source_Options :: struct {
	buffer:    Maybe(u32),
	tolerance: Maybe(f64),
	clip:      Maybe(bool),
	wrap:      Maybe(bool),
}

// Elevation defaults for a raster-DEM (`Source_Kind_Options`) plugin source.
Raster_Dem_Source_Options :: struct {
	encoding: Maybe(Raster_Encoding),
}

// Kind of tiles a plugin source supplies together with its kind-specific defaults.
Source_Kind_Options :: union #no_nil {
	Geometry_Source_Options,
	Source_Kind_Options_Raster,
	Raster_Dem_Source_Options,
}
Source_Kind_Options_Raster :: struct {}

// Configuration and defaults for registering a `Source_Plugin`.
//
// When style JSON creates a source of this type, standard members (`minzoom`,
// `maxzoom`, `tileSize`, `scheme`, `bounds`, `attribution`, and kind-specific
// members such as `encoding`, `buffer`, `tolerance`, `clip`, and `wrap`)
// override these defaults for that source instance, while the raw JSON object
// is passed to `source_plugin_fetch_tile` and `source_plugin_cancel_tile`.
Source_Type_Options :: struct {
	name:             string, // Borrowed: valid while the plugin lives.
	kind:             Source_Kind_Options,
	min_zoom:         Maybe(f64),
	max_zoom:         Maybe(f64),
	tile_size:        Maybe(u32),
	scheme:           Maybe(Tile_Scheme),
	bounds:           Maybe(Lat_Lng_Bounds),
	attribution:      Maybe(string), // Borrowed: valid while the plugin lives.
	fetches_optional: Maybe(bool),
}

// Creates options for a geometry (GeoJSON / MVT / MLT) plugin source with default tiling options.
@(require_results)
source_type_options_geometry :: proc(name: string) -> Source_Type_Options {
	return {name = name, kind = Geometry_Source_Options{}}
}

// Creates options for a raster image plugin source.
@(require_results)
source_type_options_raster :: proc(name: string) -> Source_Type_Options {
	return {name = name, kind = Source_Kind_Options_Raster{}}
}

// Creates options for a raster-DEM plugin source with default elevation options.
@(require_results)
source_type_options_raster_dem :: proc(name: string) -> Source_Type_Options {
	return {name = name, kind = Raster_Dem_Source_Options{}}
}

// Answer passed to `tile_request_deliver`. Its text and bytes are borrowed:
// valid until the call it is passed to returns.
Tile_Response :: union #no_nil {
	Tile_Response_Geo_Json,
	Tile_Response_Mvt,
	Tile_Response_Mlt,
	Tile_Response_Encoded_Image,
	Tile_Response_Empty,
	Tile_Response_Missing,
	Tile_Response_Error,
}
// UTF-8 GeoJSON payload for a geometry source.
Tile_Response_Geo_Json :: struct {
	json:  string, // Borrowed: valid until the call it is passed to returns.
	times: Tile_Times,
}
// Mapbox Vector Tile bytes for a geometry source; empty delivers an empty tile.
Tile_Response_Mvt :: struct {
	bytes: []u8, // Borrowed: valid until the call it is passed to returns.
	times: Tile_Times,
}
// MapLibre Tile bytes for a geometry source; empty delivers an empty tile.
Tile_Response_Mlt :: struct {
	bytes: []u8, // Borrowed: valid until the call it is passed to returns.
	times: Tile_Times,
}
// Encoded image bytes (PNG, JPEG, or WebP) for a raster or raster-dem source.
Tile_Response_Encoded_Image :: struct {
	bytes: []u8, // Borrowed: valid until the call it is passed to returns.
	times: Tile_Times,
}
// Valid empty tile for any source kind.
Tile_Response_Empty :: struct {
	times: Tile_Times,
}
// No tile at this ID; allows the map to fall back to ancestor tiles.
Tile_Response_Missing :: struct {}
// Tile load failure with message and retry flag.
Tile_Response_Error :: struct {
	message:  string, // Borrowed: valid until the call it is passed to returns.
	retrying: bool,
}

// Borrowed metadata passed to `source_plugin_fetch_tile`.
Tile_Fetch_Info :: struct {
	source_id:       string, // Borrowed: valid until the call it is passed to returns.
	options_json:    string, // Borrowed: valid until the call it is passed to returns.
	tile_id:         Canonical_Tile_Id,
	necessity:       Tile_Necessity,
	// Name of the active map projection (`"mercator"` or a registered CRS name).
	// Borrowed: valid until the call it is passed to returns.
	projection_name: string,
	// Tile bounding box in the active projection's CRS coordinates.
	tile_bounds:     Crs_Bounds,
}

// Borrowed metadata passed to `source_plugin_cancel_tile`.
Tile_Cancel_Info :: struct {
	source_id:    string, // Borrowed: valid until the call it is passed to returns.
	options_json: string, // Borrowed: valid until the call it is passed to returns.
	tile_id:      Canonical_Tile_Id,
}

// Tile requests

// Owned async tile delivery handle passed to `source_plugin_fetch_tile`.
//
// May be sent to any thread and answered asynchronously via
// `tile_request_deliver`. Destroying it without answering
// (`tile_request_destroy`) releases the request cleanly (treated by the
// renderer as missing/cancelled). Crosses threads.
Tile_Request :: struct {
	using vtable: ^Tile_Request_VTable,
}

// Destroys an unanswered request, which the renderer treats as
// missing/cancelled. Nil is allowed.
tile_request_destroy :: proc(request: ^Tile_Request) {
	if request != nil {
		request->destroy()
	}
}

// Delivers `response` to the renderer and consumes this request. Takes
// ownership of `request`.
tile_request_deliver :: proc(request: ^Tile_Request, response: Tile_Response) -> Error {
	return request->deliver(response)
}

// Source plugins

// A custom tile source type, implemented by a plugin and called by a host.
// Crosses threads.
Source_Plugin :: struct {
	using vtable: ^Source_Plugin_VTable,
}

Source_Plugin_VTable :: struct {
	options:     proc(plugin: ^Source_Plugin) -> Source_Type_Options,
	fetch_tile:  proc(plugin: ^Source_Plugin, info: Tile_Fetch_Info, request: ^Tile_Request),
	// nil: does nothing.
	cancel_tile: proc(plugin: ^Source_Plugin, info: Tile_Cancel_Info),
	// Destroys the plugin, which the host owns; nil when it owns nothing.
	destroy:     proc(plugin: ^Source_Plugin),
}

// Returns the source type's name, data kind, and default tiling options.
source_plugin_options :: proc(plugin: ^Source_Plugin) -> Source_Type_Options {
	return plugin->options()
}

// Called when the renderer needs a tile.
//
// Answer synchronously or move `request` to another thread/task and call
// `tile_request_deliver`. Takes ownership of `request`.
source_plugin_fetch_tile :: proc(plugin: ^Source_Plugin, info: Tile_Fetch_Info, request: ^Tile_Request) {
	plugin->fetch_tile(info, request)
}

// Called when the renderer no longer needs a previously requested tile.
source_plugin_cancel_tile :: proc(plugin: ^Source_Plugin, info: Tile_Cancel_Info) {
	if plugin.cancel_tile != nil {
		plugin->cancel_tile(info)
	}
}
