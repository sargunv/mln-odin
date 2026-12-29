// The `org.maplibre.mlnrs.plugin.location-puck` layer plugin,
// `Location_Puck_Plugin`: a layer without a source that draws a device's
// location at one geographic position, with a puck, its heading arrow and
// sector, its accuracy circle and a shadow.
//
// It is built solely on the plugin SDK, so it registers alike on an in-process
// registry and over the C plugin ABI.
package mln_plugins_location_puck

import mln_plugin "mln:plugin_sdk"

// Registers `Location_Puck_Plugin` on `registrar`.
register :: proc(registrar: ^mln_plugin.Plugin_Registrar) -> (err: mln_plugin.Error) {
	return mln_plugin.plugin_registrar_add_layer_plugin(registrar, Location_Puck_Plugin{}, &location_puck_plugin_type)
}
