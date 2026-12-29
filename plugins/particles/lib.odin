// The `org.maplibre.mlnrs.plugin.particle-overlay` layer plugin,
// `Particle_Overlay_Plugin`: a layer without a source that draws particles for
// weather and ambient effects (rain, snow, ash, embers), locked to a
// dual-octave 3D world volume around the camera.
//
// It is built solely on the plugin SDK, so it registers alike on an in-process
// registry and over the C plugin ABI.
package mln_plugins_particles

import mln_plugin "mln:plugin_sdk"

// Adds the `org.maplibre.mlnrs.plugin.particle-overlay` layer type to `registrar`.
//
// Fails if `registrar` already has a layer type of that name.
register :: proc(registrar: ^mln_plugin.Plugin_Registrar) -> (err: mln_plugin.Error) {
	return mln_plugin.plugin_registrar_add_layer_plugin(
		registrar,
		Particle_Overlay_Plugin{},
		&particle_overlay_plugin_type,
	)
}
