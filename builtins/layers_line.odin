package mln_builtins

import mln_engine "mln:engine"
import mln_style "mln:style"

// The line layer type, which `line_register` adds to a registry: its programs,
// the blocks they read, and their MSL.

// Adds the `line` layer type. Fails when an earlier registration took its
// name. The error lives in temp memory.
line_register :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error) {
	return mln_engine.registry_builder_add_layer_type(builder, &render_line_layer_type)
}
