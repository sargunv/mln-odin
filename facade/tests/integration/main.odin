#+test
// Package mln_facade_tests_integration tests the map as an app uses it:
// `mln:facade`, which is `mln_engine.Map` with the types of `mln:builtins`.
//
// - support*.odin: the harness that the tests share.
// - backend*.odin: what a GPU backend decides: shared render targets, targets
//   that are resized, and shaders at another pixel ratio.
// - clear_color.odin: the map's clear color behind uncovered pixels,
//   translucent backgrounds, and globes.
// - empty_tiles.odin: the tiles of a source that are empty or that its tileset
//   doesn't have.
// - feature_state.odin: the feature state that a map keeps and draws.
// - font_faces.odin: the fallback font faces of a map's options.
// - global_state.odin: the style's global state, as layers draw it.
// - globe.odin: maps drawn as a globe: their tiles and symbols.
// - hillshade.odin: the work a hillshade does across a continuous map's frames.
// - image_sources.odin: image sources: where they draw, and those without an
//   image yet.
// - layer_updates.odin: layers that change after they drew.
// - queries.odin: rendered and source queries through filters, global state and
//   zoom, and in the style's projection.
// - recycle_map.odin: maps that load one style after another.
// - registered_projection_geojson.odin: GeoJSON sources tiled again when the
//   style's registered projection changes.
// - requested_images.odin: the images that layers ask for, and the names that
//   are no image.
// - source_tiles*.odin: the built-in source types' tiles as a map sees them
//   load.
// - style_images.odin: the style's images, as icons.
// - style_loading.odin: styles from the cache and the network, and what they
//   report and request (feature: sqlite-cache).
// - symbol_placement.odin: symbol placement and its fades in continuous maps.
// - terrain_dem_tiles.odin: maps over terrain whose DEM tiles are missing or
//   let go of.
// - tile_loading.odin: the tiles that a map loads for its view, and what it
//   draws meanwhile.
// - tile_release.odin: what layers hold and draw as they leave their zoom
//   range.
// - tile_requests.odin: tile and glyph requests, and maps whose requests fail.
package mln_facade_tests_integration
