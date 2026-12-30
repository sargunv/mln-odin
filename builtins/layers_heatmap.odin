package mln_builtins

import mln_engine "mln:engine"
import mln_style "mln:style"

// The heatmap layer type, which `heatmap_register` adds to a registry: its
// programs, the blocks they read, and their text in each language.

// Upper bound on `heatmap-radius` in logical pixels, matching the heatmap
// shaders' clamp so extreme finite values do not overflow float32 extrusion
// precision or query expansion.
@(private)
MAX_HEATMAP_RADIUS :: f32(2048.0)

// Adds the `heatmap` layer type. Fails when an earlier registration took its
// name. The error lives in temp memory.
heatmap_register :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error) {
	return mln_engine.registry_builder_add_layer_type(builder, &render_heatmap_layer_type)
}

// The corners of the heatmap texture's quad. Returns memory from `allocator`;
// free it with `delete`.
@(private, require_results)
heatmap_texture_vertices :: proc(allocator := context.allocator) -> []Heatmap_Texture_Layout_Vertex {
	vertices := make([dynamic]Heatmap_Texture_Layout_Vertex, 0, 4, allocator)
	append(
		&vertices,
		Heatmap_Texture_Layout_Vertex{a1 = {0, 0}},
		Heatmap_Texture_Layout_Vertex{a1 = {1, 0}},
		Heatmap_Texture_Layout_Vertex{a1 = {0, 1}},
		Heatmap_Texture_Layout_Vertex{a1 = {1, 1}},
	)
	return vertices[:]
}
