package mln_builtins

import mln_engine "mln:engine"
import mln_style "mln:style"

// The circle layer type, which `circle_register` adds to a registry: its
// programs, the blocks they read, and their text in each language.

// Adds the `circle` layer type. Fails when an earlier registration took its
// name. The error lives in temp memory.
circle_register :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error) {
	return mln_engine.registry_builder_add_layer_type(builder, &render_circle_layer_type)
}
