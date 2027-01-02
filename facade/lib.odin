// Package mln_facade is a MapLibre map renderer: the API of `mln_engine`,
// assembled with `mln_builtins`. Call `context_` to create a passive, shared
// `Context` preloaded with the built-in `registry`, then create single-owner
// `Map`s that drive style loading, camera state, queries, and an attached GPU
// `Map_Target` directly on the caller's thread, without a thread of their own.
// `mln_builtins`' `map_*` procs (`mln_builtins.map_add_geojson_source`, ...)
// add GeoJSON and image sources to a `Map` (`Geo_Json_Source_Options`,
// `parse_geojson`).
//
// The names here are aliases, and the procs that work on a type are its own
// package's (`mln_engine.map_render`, ...): an app imports the packages that it
// calls (`mln:engine`, `mln:style`, `mln:builtins`, ...) beside this one.
// The tile worker codec's encoding (`mln_wire`) is internal to mln-rs:
// a layer type's buckets only fill in its reader and writer procs.
//
// The library logs through `support.log_event` and installs no subscriber. An
// app that wants every event installs one with `support.log_set_global`; the
// events of the app's own threads also reach its `context.logger`, as lines of
// text or by `support.subscriber_logger` as they are. An event's
// target is `<package>::<event>`, where the event says what logged it, as the C
// API's log events do: `mln_style::parse_style`, `mln_engine::database`,
// `mln_mtl::render`. The offline database's errors carry their SQLite or
// I/O error code in a `code` field. An event is a static message plus named
// fields, such as `source_id` or `error`, for a subscriber to filter and
// format.
//
// A package that adds a custom layer writes a `mln_plugin.Layer_Plugin_Type`
// and registers it in the `mln_engine.Registry_Builder` of the map's
// `mln_engine.Registry` via `mln_engine.registry_builder_add_layer_plugin`
// (`mln_engine.context_with_registry`). Lower-level engine-internal layer and
// source contracts are gathered in layer.odin and source.odin.
//
// `context_` registers every built-in layer and source type. An app
// that draws only some of them builds its registry from `mln_builtins`' parts
// instead: the expression functions and projections, and only the layer and
// source types it uses. Only what it registers is linked in.
//
// ```odin
// make_context :: proc(options: ^mln_facade.Context_Options) -> (value: mln_facade.Context, ok: bool) {
// 	builder := mln_engine.registry_builder_make()
// 	defer mln_engine.registry_builder_destroy(&builder)
// 	if mln_style.register_builtin_functions(&builder.functions) != nil do return
// 	if mln_engine.register_builtin_projections(&builder) != nil do return
// 	if mln_builtins.background_register(&builder) != nil do return
// 	if mln_builtins.fill_register(&builder) != nil do return
// 	if mln_builtins.line_register(&builder) != nil do return
// 	if mln_builtins.symbol_register(&builder) != nil do return
// 	if mln_engine.registry_builder_add_source_type(&builder, &mln_builtins.vector_source_type) != nil do return
// 	registry := mln_engine.registry_builder_build(builder)
// 	builder = {}
// 	err: mln_facade.Error
// 	value, err = mln_engine.context_with_registry(options, registry)
// 	return value, err == nil
// }
// ```
//
// GeoJSON is `mln:third_party/geojson`'s and feature geometry is
// `mln:third_party/geo_types`'.
//
// The Metal backend, `mln_mtl` (`mln:backends/metal`), is on by default on
// Apple platforms (`-define:MLN_ENGINE_METAL`), and that package is empty
// elsewhere. The Vulkan backend, `mln:backends/vulkan`, is on by default on Linux,
// Android and Windows and optional on macOS (`-define:MLN_ENGINE_VULKAN` with
// `-define:MLN_GFX_SPIRV`). The Direct3D 12 backend, `mln:backends/d3d12`, is on by
// default on Windows (`-define:MLN_ENGINE_D3D12` with `-define:MLN_GFX_HLSL`) and
// compiles its shaders with DXC's `dxcompiler.dll`, which a program ships beside it. The
// OpenGL backend, `mln:backends/gl`, is on by default on
// Linux and Android (`-define:MLN_ENGINE_GL` with `-define:MLN_GFX_GLSL_ES`), which draw
// with it where there is no Vulkan. In browsers it is the WebGPU backend,
// `mln:backends/webgpu` (`-define:MLN_ENGINE_WEBGPU`), whose device comes on a later
// turn of the event loop: `mln_engine.map_set_target_async` waits for it. A module for
// browsers without WebGPU turns it off, and the OpenGL backend on, which is WebGL2 there.
//
// All but WebGPU's keep the pipelines they compile in a cache directory of
// the user's, so that the next process doesn't compile them again.
// `mln_gfx.set_directory` moves the directory or turns the cache off.
//
// The `sqlite-cache` feature (`-define:MLN_ENGINE_SQLITE_CACHE`), on by
// default but in browsers and on Android, which don't have it, gives a `Context`
// its cache database: the ambient cache, offline regions and `mbtiles://`
// sources. An app that doesn't need the cache database can turn the feature off:
//
// ```sh
// odin build app -collection:mln=odin -define:MLN_ENGINE_SQLITE_CACHE=false
// ```
//
// Without it, `Context_Options.cache_path` and `mln_engine.context_offline`
// fail with `Error_Kind.Unsupported`. Add the `memory-cache` feature to keep an
// ambient cache in memory instead:
// `mln_engine.context_set_maximum_ambient_cache_size` and
// `mln_engine.context_run_cache_database_operation` then work on it. On Android
// that feature is on by default. Without
// either feature they fail with `Error_Kind.Unsupported` too. With both
// features, SQLite is used and `memory-cache` has no effect.
//
// ```sh
// odin build app -collection:mln=odin -define:MLN_ENGINE_SQLITE_CACHE=false -define:MLN_ENGINE_MEMORY_CACHE=true
// ```
//
// The `locale` feature (`-define:MLN_STYLE_LOCALE`), on by default, has the
// expressions `collator` and `number-format`, which call the platform's locale
// services. Without it, a style that uses one has an unknown expression.
//
// The `spatial-expressions` feature (`-define:MLN_STYLE_SPATIAL_EXPRESSIONS`), on
// by default, has the expressions `within` and `distance`. Without it, a style that
// uses one has an unknown expression.
//
// The `pmtiles` feature (`-define:MLN_ENGINE_PMTILES`), on by default, reads the
// archives of `pmtiles://` URLs.
//
// The `mvt` feature (`-define:MLN_ENGINE_MVT`), on by default, decodes Mapbox
// Vector Tiles. An app whose styles have none, such as one that draws only
// GeoJSON, raster or MLT sources, can turn it off to leave the MVT decoder out of
// its binary; MVT sources then draw nothing, and the first MVT tile logs a warning.
//
// The `mlt` feature (`-define:MLN_ENGINE_MLT`), on by default, decodes the
// tiles of vector sources whose `encoding` is `"mlt"`. An app whose styles have
// none can turn it off to leave the MLT decoder out of its binary; MLT sources
// then draw nothing, and the first MLT tile logs a warning. By default the
// decoder reads v1 layers. The `mlt-v2` feature (`-define:MLN_ENGINE_MLT_V2`),
// off by default, also reads experimental v2 vector layers, including their
// vertex heights. Without it, the decoder skips v2 layers in mixed tiles.
package mln_facade

import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"

Features :: mln_builtins.Features
Geo_Json_Source_Options :: mln_builtins.Geo_Json_Source_Options
Page :: mln_builtins.Page
parse_geojson :: mln_builtins.parse_geojson
registry :: mln_builtins.registry

// Creates a shared `Context` populated with the built-in `registry`.
//
// Borrows `options` and copies what the context keeps of them. Returns memory
// from `allocator`, which the context's threads also use; free it with
// `mln_engine.context_destroy`. The error lives in temp memory.
context_ :: proc(options: ^Context_Options, allocator := context.allocator) -> (value: Context, err: Error) {
	return mln_engine.context_with_registry(options, registry(), allocator)
}

Axis_Elasticity :: mln_engine.Axis_Elasticity
Bearing_Limit :: mln_engine.Bearing_Limit
Camera_Elasticity :: mln_engine.Camera_Elasticity
Camera_Fit_Area :: mln_engine.Camera_Fit_Area
Camera_Fit_Options :: mln_engine.Camera_Fit_Options
Camera_Fit_Update :: mln_engine.Camera_Fit_Update
Camera_Projection :: mln_engine.Camera_Projection
Clip_Depth_Range :: mln_gfx.Clip_Depth_Range
Frame_Transform :: mln_engine.Frame_Transform
Globe_Pan_Mode :: mln_engine.Globe_Pan_Mode
Logical_Extent :: mln_engine.Logical_Extent
North_Direction :: mln_style.North_Direction
Padding_Keep :: mln_engine.Padding_Keep
Pitch_Limit :: mln_engine.Pitch_Limit
Pole :: mln_style.Pole
Projected_Location :: mln_engine.Projected_Location
Spring :: mln_engine.Spring
Tile_Options :: mln_engine.Tile_Options
View_Converter :: mln_engine.View_Converter
Viewport_Options :: mln_engine.Viewport_Options

Gpu_Image :: mln_gfx.Gpu_Image
Image_Frame :: mln_engine.Image_Frame
Weak_Gpu_Image :: mln_gfx.Weak_Gpu_Image

Map_Snapshot :: mln_engine.Map_Snapshot

Rendered_Query_Geometry :: mln_engine.Rendered_Query_Geometry
Rendered_Query_Options :: mln_engine.Rendered_Query_Options
Source_Query_Options :: mln_engine.Source_Query_Options

Cache_Database_Operation :: mln_engine.Cache_Database_Operation
Resource_Provider :: mln_engine.Resource_Provider
Resource_Request :: mln_engine.Resource_Request
is_managed_http_header :: mln_engine.is_managed_http_header

Network_Controller :: mln_engine.Network_Controller
Network_Guard :: mln_engine.Network_Guard
Network_Mode :: mln_engine.Network_Mode
Network_Status :: mln_engine.Network_Status
Network_Reachability :: mln_engine.Status

Context :: mln_engine.Context
Context_Options :: mln_engine.Context_Options
Feature_State :: mln_engine.Feature_State
Feature_State_Selector :: mln_engine.Feature_State_Selector
Map :: mln_engine.Map
Map_Options :: mln_engine.Map_Options
Map_Target :: mln_engine.Map_Target
Offline :: mln_engine.Offline
network_mode :: mln_engine.network_mode
network_status :: mln_engine.network_status
set_network_mode :: mln_engine.set_network_mode

Error :: mln_style.Error
Error_Kind :: mln_style.Error_Kind
