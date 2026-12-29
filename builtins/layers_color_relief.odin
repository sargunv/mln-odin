package mln_builtins

@(require) import mln_engine "mln:engine" // feature: layer-color-relief
@(require) import mln_style "mln:style" // feature: layer-color-relief

// The color relief layer type, which `color_relief_register` adds to a
// registry: its programs, the blocks they read, and their text in each language.

when FEATURE_LAYER_COLOR_RELIEF {
	// Adds the `color-relief` layer type. Fails when an earlier registration took its
	// name. The error lives in temp memory.
	color_relief_register :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error) {
		return mln_engine.registry_builder_add_layer_type(builder, &render_color_relief_layer_type)
	}
}
