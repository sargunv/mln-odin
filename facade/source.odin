package mln_facade

import mln_engine "mln:engine"
import mln_style "mln:style"

// Register a `Tile_Source_Type` to supply tiles from a callback. For
// example, to serve raster tiles from memory:
//
// ```odin
// Images :: map[mln_style.Canonical_Tile_ID]mln_engine.Data
//
// serve :: proc(env: rawptr, request: mln_facade.Tile_Request) {
// 	image, found := (^Images)(env)[request.id]
// 	reply: mln_facade.Tile_Reply = mln_engine.Tile_Reply_Empty{}
// 	if found {
// 		reply = mln_engine.Tile_Payload(mln_engine.Tile_Payload_Image(support.arc_clone(image)))
// 	}
// 	mln_engine.tile_request_respond(request, reply)
// }
//
// // `images` outlives the map.
// add_aerial :: proc(
// 	map_: ^mln_facade.Map,
// 	photos: ^mln_facade.Tile_Source_Type,
// 	images: ^Images,
// ) -> (
// 	tiles: mln_facade.Tile_Invalidator,
// 	err: mln_facade.Error,
// ) {
// 	source: mln_style.Source
// 	source, tiles = mln_engine.tile_source_type_source(
// 		photos,
// 		"aerial",
// 		mln_engine.TILE_SOURCE_OPTIONS_DEFAULT,
// 		{call = serve, env = images},
// 	) or_return
// 	err = mln_engine.map_add_source(map_, source)
// 	return tiles, err
// }
// ```
//
// `photos` is what `mln_engine.tile_source_type_register(&builder, "photos",
// .Raster)` returns, for the `mln_engine.Registry_Builder` of the map's
// registry, which `mln_builtins.register_builtins(&builder)` fills with the
// built-in types.
//
// A provider can also move the request to a worker and use
// `mln_engine.tile_request_on_cancel` to stop work. Call
// `mln_engine.tile_invalidator_invalidate` or
// `mln_engine.tile_invalidator_invalidate_all` when the underlying data changes.
//
// Use `mln_engine.tile_source_type_register_json` for sources declared in a
// style. Builtins' sources_custom.odin handles style options, encoded tiles
// and cutting GeoJSON features into tiles.
//
// For a source type with its own loading policy, implement the engine half
// (`Source_Type_Type`, with its description's `Source_Loading_Load`, its
// `Supply` of tiles from a `Tile_Origin_Type` delivering `Tile_Payload` or of a
// `Source_Image`), the style half (`Style_Source_Type` and its
// `Source_Type_Info`), and the registration
// (`mln_engine.registry_builder_add_source_type`).
//
// Engine's source.odin describes the contract. What an origin fetches with
// and the tiles it delivers are those of engine's `storage*` and `tile*` files.

Cover :: mln_engine.Cover
Described :: mln_engine.Described
Fetch :: mln_engine.Fetch
Source_Loading_Load :: mln_engine.Source_Loading_Load
Load_Context :: mln_engine.Load_Context
Source_Map_Settings :: mln_engine.Source_Map_Settings
Offline_Resources :: mln_engine.Offline_Resources
Origin_Update :: mln_engine.Origin_Update
Replier :: mln_engine.Replier
Source_Image :: mln_engine.Source_Image
Source_Pixels :: mln_engine.Source_Pixels
Source_Type_Type :: mln_engine.Source_Type_Type
Supply :: mln_engine.Supply
Tile_Invalidator :: mln_engine.Tile_Invalidator
Tile_Necessity :: mln_engine.Tile_Necessity
Tile_Operation :: mln_engine.Tile_Operation
Tile_Origin_Type :: mln_engine.Tile_Origin_Type
Tile_Payload :: mln_engine.Tile_Payload
Tile_Reply :: mln_engine.Tile_Reply
Tile_Request :: mln_engine.Tile_Request
Tile_Selection :: mln_engine.Tile_Selection
Tile_Source_Options :: mln_engine.Tile_Source_Options
Tile_Source_Type :: mln_engine.Tile_Source_Type
Tile_Times :: mln_engine.Tile_Times

Erased_Description :: mln_style.Erased_Description
Source_Common :: mln_style.Source_Common
Source_Data :: mln_style.Source_Data
Source_Type_Info :: mln_style.Source_Type_Info
Style_Source_Type :: mln_style.Style_Source_Type
