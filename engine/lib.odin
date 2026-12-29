// Package mln_engine is the map engine: a map's state and what draws it, for any
// GPU backend.
//
// A `Map` has a style, a camera and the feature state of its sources, and takes
// commands and gestures. Its renderer (`Renderer`) loads the tiles of the
// sources, has workers lay them out into buckets, places the symbols and draws
// frames. The package also has the caches, the offline database and the network
// behind a map's resources (`File_Source`), images, text and queries.
//
// A `Registry` says which layer and source types there are: `Layer_Type` is what
// a layer type implements. The built-in types are in mln_builtins, the style's
// data model is in mln_style, and the GPU's interface is in mln_gfx.
package mln_engine

import "core:time"

// The log targets of this package's events. Each names the event that
// `mln_c` reports it under (`mln_c::logging`).
@(private)
LOG_TARGET_GENERAL :: "mln_engine::general"
@(private)
LOG_TARGET_DATABASE :: "mln_engine::database"
@(private)
LOG_TARGET_HTTP_REQUEST :: "mln_engine::http_request"
@(private)
LOG_TARGET_PARSE_TILE :: "mln_engine::parse_tile"
@(private)
LOG_TARGET_SPRITE :: "mln_engine::sprite"
@(private)
LOG_TARGET_SETUP :: "mln_engine::setup"
@(private)
LOG_TARGET_PARSE_STYLE :: "mln_engine::parse_style"
@(private)
LOG_TARGET_RENDER :: "mln_engine::render"
@(private)
LOG_TARGET_STYLE :: "mln_engine::style"
@(private)
LOG_TARGET_GLYPH :: "mln_engine::glyph"
@(private)
LOG_TARGET_TIMING :: "mln_engine::timing"

// Whether `a` comes before `b`.
@(private, require_results)
tick_before :: proc(a, b: time.Tick) -> bool {
	return time.tick_diff(a, b) > 0
}

// Everything in `items`, which goes on empty in the same allocator. The caller
// owns the list and what is in it.
@(private, require_results)
take_all :: proc(items: ^[dynamic]$T) -> [dynamic]T {
	taken := items^
	items^ = make([dynamic]T, taken.allocator)
	return taken
}
