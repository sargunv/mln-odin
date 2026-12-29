package mln_builtins

@(require) import mln_engine "mln:engine" // feature: layer-background
@(require) import mln_style "mln:style" // feature: layer-background

// The background layer type, which `background_register` adds to a registry:
// its programs, the blocks they read, and their text in each language.

when FEATURE_LAYER_BACKGROUND {
	// Adds the `background` layer type. Fails when an earlier registration took its
	// name. The error lives in temp memory.
	background_register :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error) {
		return mln_engine.registry_builder_add_layer_type(builder, &render_background_layer_type)
	}
}
