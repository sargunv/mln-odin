// The `org.maplibre.mlnrs.plugin.image-process` layer plugin,
// `Image_Process_Plugin`, and its source and operations. `register` adds them
// to a registry, in-process or over the C plugin ABI.
//
// An image-process layer plans its operations into passes (plan.odin) and draws
// each pass but the last into a scratch target of its own (layer.odin), with
// its program (program.odin, with its text in msl_darwin.odin).
package mln_plugins_image_process

import mln_plugin "mln:plugin_sdk"

// Adds to `registrar` the `org.maplibre.mlnrs.plugin.image-process` layer type and its
// source and operations. Shared targets require the host to enable experimental style features.
register :: proc(registrar: ^mln_plugin.Plugin_Registrar) -> (err: mln_plugin.Error) {
	mln_plugin.plugin_registrar_add_member_plugin(registrar, Source_Member{}, &source_member_type) or_return
	mln_plugin.plugin_registrar_add_member_plugin(registrar, Operations_Member{}, &operations_member_type) or_return
	mln_plugin.plugin_registrar_add_layer_plugin(
		registrar,
		Image_Process_Plugin{},
		&image_process_plugin_type,
	) or_return
	return nil
}
