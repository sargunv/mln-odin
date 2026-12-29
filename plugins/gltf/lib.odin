// The `org.maplibre.mlnrs.plugin.gltf` layer plugin, `Gltf_Plugin`: binary glTF
// 2.0 (`.glb`) 3D models at the point features of a geometry source.
//
// Models are decoded on a worker, drawn instanced, lit by the style's
// directional and ambient light, cast and receive shadows, and stand on the
// terrain and the globe.
package mln_plugins_gltf

import mln_plugin "mln:plugin_sdk"

// Registers `Gltf_Plugin` on `registrar`.
register :: proc(registrar: ^mln_plugin.Plugin_Registrar) -> (err: mln_plugin.Error) {
	return mln_plugin.plugin_registrar_add_layer_plugin(registrar, Gltf_Plugin{}, &gltf_plugin_type)
}
