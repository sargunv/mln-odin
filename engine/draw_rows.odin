package mln_engine

import "core:strings"

import mln_gfx "mln:gfx"

// A bucket stores data-driven paint once per feature. A vertex selects a row by
// index. The row is read from a storage buffer where supported, otherwise from an
// unfiltered RGBA32F texture.

// Byte alignment of a whole RGBA32F texel.
ROW_ALIGNMENT :: 16

// The shaders split a linear texel index at bit 10.
@(private = "file")
ROW_TEXELS :: 1 << 10

// The row of a vertex's feature in its bucket's rows.
Feature_Row_Vertex :: struct {
	row: u32,
}
#assert(size_of(Feature_Row_Vertex) == 4)
#assert(offset_of(Feature_Row_Vertex, row) == 0)

@(rodata)
feature_row_vertex_attributes := [?]Vertex_Attribute {
	{name = "feature", format = .U_Int, offset = u32(offset_of(Feature_Row_Vertex, row))},
}

// How a program samples the rows' texture: texel by texel.
@(private)
ROW_SAMPLER :: mln_gfx.Sampler_State {
	filter         = .Nearest,
	wrap_u         = .Clamp,
	wrap_v         = .Clamp,
	max_anisotropy = 1,
}

// Makes `texels`, a layer's rows, the texels of their texture, and returns its
// size: `ROW_TEXELS` a line, with the last line padded.
@(private, require_results)
row_texels :: proc(texels: ^[dynamic]u8) -> mln_gfx.Size {
	count := max((len(texels) + ROW_ALIGNMENT - 1) / ROW_ALIGNMENT, 1)
	width := min(count, ROW_TEXELS)
	height := (count + ROW_TEXELS - 1) / ROW_TEXELS
	resize(texels, width * height * ROW_ALIGNMENT)
	return {u32(width), u32(height)}
}

// The GPU data shared by the meshes of a layer in one tile. Free it with
// `feature_rows_destroy`.
Feature_Rows :: union #no_nil {
	Vertex_Buffer, // Owned.
	Texture, // Owned.
}

// Frees the handle. The zero value frees nothing.
feature_rows_destroy :: proc(self: ^Feature_Rows) {
	switch &rows in self {
	case Vertex_Buffer:
		vertex_buffer_destroy(&rows)
	case Texture:
		store_shared_destroy(&rows)
	}
	self^ = {}
}

// The uploaded `rows`; not ok where they hold no field or no row. Reuses the
// bucket's upload for static paint. Dynamic paint stays in the bucket for the
// next edit. A new handle: free it with `feature_rows_destroy`.
@(require_results)
feature_rows_upload :: proc(
	res: ^Resources,
	geometry: ^Bucket_Geometry,
	rows: ^Interleaved_Vertex_Buffer,
) -> (
	uploaded: Feature_Rows,
	ok: bool,
) {
	if rows.stride == 0 || rows.vertex_count == 0 {
		return
	}
	values := &rows.shared_vertex_vector
	if res.context_.caps.binds_vertex_buffers {
		if geometry_list_is_moved(values) {
			return bucket_vertices(geometry, values)
		}
		return resources_dynamic_vertices(res, geometry_list_data(values)), true
	}
	if geometry_list_is_moved(values) {
		return row_texture(geometry, rows)
	}
	uploaded = resources_texture(res, .Rgba32_Float, ROW_SAMPLER)
	feature_rows_update(&uploaded, res, rows)
	return uploaded, true
}

// Updates dynamic rows without replacing the resource shared by the tile's
// meshes; static ones, which the bucket's upload moved, stay as they are. The
// buffer upload compares the old values and writes only the changed span.
feature_rows_update :: proc(self: ^Feature_Rows, res: ^Resources, rows: ^Interleaved_Vertex_Buffer) {
	if geometry_list_is_moved(&rows.shared_vertex_vector) {
		return
	}
	values := geometry_list_data(&rows.shared_vertex_vector)
	switch &uploaded in self {
	case Vertex_Buffer:
		if !resources_update_vertices(res, &uploaded, values) {
			resources_fail(res, "An update changed the number of paint rows")
		}
	case Texture:
		texels := make([dynamic]u8, 0, len(values) + ROW_ALIGNMENT, context.temp_allocator)
		append(&texels, ..values)
		size := row_texels(&texels)
		if err := resources_write_texture(res, &uploaded, texels[:], size); err != nil {
			message := strings.builder_make(context.temp_allocator)
			strings.write_string(&message, "couldn't write feature rows: ")
			mln_gfx.gpu_error_format(&message, err)
			resources_fail(res, strings.to_string(message))
		}
	}
}

// Makes `mesh` read the rows from the storage buffer `buffer` or the texture
// `slot`, whichever holds them.
feature_rows_bind :: proc(
	self: ^Feature_Rows,
	res: ^Resources,
	mesh: ^Objects_Mesh,
	buffer: mln_gfx.Vertices_Binding,
	slot: mln_gfx.Texture_Slot,
) {
	switch &rows in self {
	case Vertex_Buffer:
		objects_mesh_read_as_storage(mesh, res, buffer, vertex_buffer_clone(&rows))
	case Texture:
		objects_mesh_set_texture(mesh, res, slot, &rows)
	}
}
