// Projection plugins of planar coordinate reference systems: `Epsg3413_Plugin`
// (polar stereographic), `Epsg4326_Plugin` (equirectangular) and
// `Planar_Plugin` (floor plans and other maps that are not of the Earth).
//
// They are built solely on the plugin SDK, so they register alike on an
// in-process registry and over the C plugin ABI. `register` adds the first two;
// a `Planar_Plugin` is made for the bounds of its plane.
package mln_plugins_projections

import mln_plugin "mln:plugin_sdk"

// Registers the standard CRS projection plugins (`EPSG:3413` and `EPSG:4326`)
// on `registrar`.
register :: proc(registrar: ^mln_plugin.Plugin_Registrar) -> (err: mln_plugin.Error) {
	mln_plugin.plugin_registrar_add_projection_plugin(
		registrar,
		epsg3413_plugin_make(),
		&epsg3413_plugin_type,
	) or_return
	return mln_plugin.plugin_registrar_add_projection_plugin(registrar, Epsg4326_Plugin{}, &epsg4326_plugin_type)
}
