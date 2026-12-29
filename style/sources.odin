package mln_style

// The style halves of the specification's source types: their marker
// types, options, style JSON and edits. How their sources load and what
// they supply the renderer is the engine's half, in `mln_builtins`.
//
// Each type's file (`sources_tileset.odin`, `sources_geojson.odin`,
// `sources_image.odin`, `sources_video.odin`) is canonical for its marker
// type and options, and makes its sources.
