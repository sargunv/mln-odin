// The `org.maplibre.mlnrs.plugin.ngon` layer plugin, `Ngon_Plugin`: a layer of
// a geometry source that draws a regular polygon, of 3 to 360 corners, at each
// of its points.
//
// It is built solely on the plugin SDK, so it registers alike on an in-process
// registry and over the C plugin ABI.
package mln_plugins_ngon

import mln_plugin "mln:plugin_sdk"

// Registers `Ngon_Plugin` on `registrar`.
register :: proc(registrar: ^mln_plugin.Plugin_Registrar) -> (err: mln_plugin.Error) {
	return mln_plugin.plugin_registrar_add_layer_plugin(registrar, Ngon_Plugin{}, &ngon_plugin_type)
}
