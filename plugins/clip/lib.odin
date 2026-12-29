// The `org.maplibre.mlnrs.plugin.clip` layer type and the feature transform
// behind it (https://github.com/maplibre/mln-rs/tree/main/crates/plugins/clip):
// a clip layer draws nothing, and its polygons cut away, or keep, the parts of
// other layers' features that they cover.
//
// `register` adds the layer type, its two extension members
// (`org.maplibre.mlnrs.plugin:clip-layers` and
// `org.maplibre.mlnrs.plugin:clip-mode`) and the transform to a registry,
// in-process or over the C plugin ABI.
package mln_plugins_clip

import mln_plugin "mln:plugin_sdk"

// Registers the `org.maplibre.mlnrs.plugin.clip` layer type, its style members
// (`org.maplibre.mlnrs.plugin:clip-layers` and
// `org.maplibre.mlnrs.plugin:clip-mode`), and its geometry-clipping feature
// transform.
//
// Fails if `registrar` already has a layer type, member, or feature transform
// with one of those names.
register :: proc(registrar: ^mln_plugin.Plugin_Registrar) -> (err: mln_plugin.Error) {
	mln_plugin.plugin_registrar_add_member_plugin(registrar, Clip_Layers_Member{}, &clip_layers_member_type) or_return
	mln_plugin.plugin_registrar_add_member_plugin(registrar, Clip_Mode_Member{}, &clip_mode_member_type) or_return
	mln_plugin.plugin_registrar_add_layer_plugin(registrar, Clip_Layer_Plugin{}, &clip_layer_plugin_type) or_return
	return mln_plugin.plugin_registrar_add_feature_transform_plugin(registrar, Clip_Transform{}, &clip_transform_type)
}
