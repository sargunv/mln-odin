package mln_engine

// What one draw call of a mesh draws: `index_count` of the mesh's indexes
// from `first_index`, each counted from the vertex `base_vertex`, for
// `instance_count` instances from `first_instance`. A range without
// indexes draws nothing.
// derive(Wire)
Draw_Range :: struct {
	first_index:    u32,
	index_count:    u32,
	base_vertex:    i32,
	first_instance: u32,
	instance_count: u32,
}

// The first `index_count` indexes, from the first vertex, of one
// instance.
//
// Contextless, so that a package variable's initializer can call it.
@(require_results)
draw_range_indexes :: proc "contextless" (index_count: int) -> Draw_Range {
	return {index_count = u32(index_count), instance_count = 1}
}
