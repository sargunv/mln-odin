package mln_builtins

import mln_engine "mln:engine"
import mln_style "mln:style"

// The hillshade layer type, which `hillshade_register` adds to a registry: its
// programs, the blocks they read, and their text in each language.

// Adds the `hillshade` layer type. Fails when an earlier registration took its
// name. The error lives in temp memory.
hillshade_register :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error) {
	return mln_engine.registry_builder_add_layer_type(builder, &render_hillshade_layer_type)
}
