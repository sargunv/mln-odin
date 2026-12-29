// Two layers without a source for the space behind the sky: `Starfield_Plugin`
// (`org.maplibre.mlnrs.plugin.starfield`), stars fixed to the celestial sphere,
// and `Backdrop_Plugin` (`org.maplibre.mlnrs.plugin.backdrop`), a color, a
// gradient or a panorama.
package mln_plugins_space

import mln_plugin "mln:plugin_sdk"

// Registers both layers. List starfields before the backdrop in the style.
register :: proc(registrar: ^mln_plugin.Plugin_Registrar) -> (err: mln_plugin.Error) {
	mln_plugin.plugin_registrar_add_layer_plugin(registrar, Starfield_Plugin{}, &starfield_plugin_type) or_return
	return mln_plugin.plugin_registrar_add_layer_plugin(registrar, Backdrop_Plugin{}, &backdrop_plugin_type)
}
