// Layers and an expression for debugging a map by eye:
//
// - `Collision_Boxes_Plugin` (`org.maplibre.mlnrs.plugin.collision-boxes`): a
//   layer without a source that draws the boxes and circles symbol placement
//   tested for the frame's labels and icons, by whether they placed.
// - `Tile_Boundaries_Plugin` (`org.maplibre.mlnrs.plugin.tile-boundaries`): a
//   layer of a source of any type that draws the edges and ids of the tiles the
//   source renders.
// - `Tile_Debug_Color_Plugin` (`org.maplibre.mlnrs.plugin.tile-debug-color`):
//   an expression that hashes a tile's canonical `(z, x, y)` into a color.
//
// They are built solely on the plugin SDK, so they register alike on an
// in-process registry and over the C plugin ABI.
package mln_plugins_debug_overlays

import mln_plugin "mln:plugin_sdk"

// Registers all debug overlay layers and expressions on `registrar`.
register :: proc(registrar: ^mln_plugin.Plugin_Registrar) -> (err: mln_plugin.Error) {
	mln_plugin.plugin_registrar_add_layer_plugin(
		registrar,
		Collision_Boxes_Plugin{},
		&collision_boxes_plugin_type,
	) or_return
	mln_plugin.plugin_registrar_add_layer_plugin(
		registrar,
		Tile_Boundaries_Plugin{},
		&tile_boundaries_plugin_type,
	) or_return
	return mln_plugin.plugin_registrar_add_expression_plugin(
		registrar,
		Tile_Debug_Color_Plugin{},
		&tile_debug_color_plugin_type,
	)
}
