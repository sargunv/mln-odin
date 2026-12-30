package mln_builtins

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

// A layer chooses the vertex prelude for its row storage. Fixed rows use a whole
// texel. Variable rows select their fields by offset.

// Not written after start.
@(private)
rows_texture := mln_gfx.vertex_prelude_make(WGSL_ROWS_TEXTURE, MSL_ROWS_TEXTURE, HLSL_ROWS_TEXTURE, GLSL_ROWS_TEXTURE)

// Not written after start.
@(private)
rows_buffer := mln_gfx.vertex_prelude_make(WGSL_ROWS_BUFFER, MSL_ROWS_BUFFER, HLSL_ROWS_BUFFER, GLSL_ROWS_BUFFER)

// Not written after start.
@(private)
rows_fixed_texture := mln_gfx.vertex_prelude_make(
	WGSL_ROWS_FIXED_TEXTURE,
	MSL_ROWS_FIXED_TEXTURE,
	HLSL_ROWS_FIXED_TEXTURE,
	GLSL_ROWS_FIXED_TEXTURE,
)

// Not written after start.
@(private)
rows_fixed_buffer := mln_gfx.vertex_prelude_make(
	WGSL_ROWS_FIXED_BUFFER,
	MSL_ROWS_FIXED_BUFFER,
	HLSL_ROWS_FIXED_BUFFER,
	GLSL_ROWS_FIXED_BUFFER,
)

// The row of a vertex's or instance's feature.
@(private)
ROW_FEATURE :: mln_gfx.Attribute {
	name     = "feature",
	format   = .U_Int,
	variants = mln_gfx.Variants_Per_Vertex{},
}

// The rows' texture, for a program of a device that reads no storage buffer in
// its vertex stage.
@(private)
ROW_TEXTURE :: mln_gfx.Program_Texture {
	name     = "feature_rows",
	read     = .Texels,
	stages   = .Vertex,
	variants = mln_gfx.Variants_Per_Vertex{},
}

// The rows' storage buffer, at the slot 0 of vertices. Not written after start.
@(private)
row_buffer := mln_gfx.program_buffer_only_in(
	mln_gfx.program_buffer_vertices("featureRows", 0, .Float4),
	mln_gfx.Variants_Per_Vertex{},
)

// The define of a program's variants whose rows hold one stop per field.
@(private)
SOURCE_ROWS_DEFINE :: "SOURCE_ROWS"
@(private)
SOURCE_ROWS :: mln_gfx.Define(SOURCE_ROWS_DEFINE)

// `program`, which reads its rows from a texture, as the program `name` that reads
// them directly from a storage buffer among `buffers`, on devices that can. Its
// stages have the helpers `prelude`, and `spirv` are its Vulkan modules. It
// borrows its arguments, which are static.
@(private, require_results)
rows_buffer_program :: proc "contextless" (
	program: mln_gfx.Program,
	name: string,
	buffers: []mln_gfx.Program_Buffer,
	textures: []mln_gfx.Program_Texture,
	prelude: mln_gfx.Vertex_Prelude,
	spirv: []u8,
) -> mln_gfx.Program {
	from_buffer := program
	from_buffer.name = name
	from_buffer.buffers = buffers
	from_buffer.textures = textures
	from_buffer.sources = mln_gfx.sources_spirv(program.sources, spirv)
	from_buffer.sources.vertex_prelude = prelude
	// Its vertex stages read no storage buffers.
	from_buffer.sources.glsl_es = nil
	return from_buffer
}

// `key` with `SOURCE_ROWS` where the rows that its variant reads are
// `source_only`: a variant that reads every value from its uniforms reads none.
@(private, require_results)
rows_shader :: proc(key: mln_gfx.Shader_Key, source_only: bool) -> mln_gfx.Shader_Key {
	key := key
	if source_only && mln_gfx.shader_key_includes(&key, mln_gfx.Variants_Per_Vertex{}) {
		return mln_gfx.shader_key_with_define(key, SOURCE_ROWS)
	}
	return key
}

// The field of a row that a binder's attribute `attribute` reads.
@(private)
Row_Field :: struct {
	binder:    ^mln_engine.Paint_Property_Binder_Base, // Borrowed: valid while the binders live.
	attribute: int,
}

// A nibble for the stride in texels, then one per field in shader order. Each
// unit is one scalar's stops, one float for source rows and two otherwise.
@(private, require_results)
rows_layout :: proc(
	rows: ^mln_engine.Interleaved_Vertex_Buffer,
	source_only: bool,
	fields: [$N]Row_Field,
) -> u32 where N <=
	7 {
	unit: u32 = 4 if source_only else 8
	layout := u32(rows.stride / mln_engine.ROW_ALIGNMENT)
	for field, i in fields {
		_, bytes_, ok := mln_engine.paint_property_binder_base_attribute(field.binder, rows, field.attribute)
		if ok {
			layout |= (bytes_ / unit) << uint(4 * (i + 1))
		}
	}
	return layout
}

// Pairs each feature's vertices with its row on the worker, after tessellation:
// appends to `indexed` what `make_` makes of each of `vertices` and its feature's
// row. `ends` holds where each feature's vertices end. Only the indexed geometry
// crosses to the render thread: `vertices` are left empty.
@(private)
rows_interleave :: proc(
	vertices: ^mln_engine.Geometry_List($V),
	indexed: ^mln_engine.Geometry_List($R),
	ends: []int,
	$make_: proc(vertex: V, row: u32) -> R,
) {
	positions := mln_engine.geometry_list_values(vertices)
	rows := mln_engine.geometry_list_values(indexed)
	reserve(rows, len(rows) + len(positions))
	first := 0
	for end, feature in ends {
		for vertex in positions[first:max(first, end)] {
			append(rows, make_(vertex, u32(feature)))
		}
		first = max(first, end)
	}
	allocator := positions.allocator
	delete(positions^)
	positions^ = make([dynamic]V, allocator)
}
