package mln_plugin_sdk

import "mln:support"

// Which shader stages read a buffer, paint parameters, or texture.
Shader_Stages :: enum {
	Vertex,
	Fragment,
	Both,
}

// How a shader program receives its tile/frame projection uniforms.
Projection_Uniforms :: enum {
	None,
	Per_Draw,
	Own,
}

// Which compiled shader variants include a buffer, attribute, or texture.
// The zero value is `Variants_All`.
Variants :: union #no_nil {
	Variants_All,
	Variants_Standing,
	Variants_Per_Vertex,
	string, // Those with this define. Borrowed: valid until the program descriptor is dropped.
}
Variants_All :: struct {}
Variants_Standing :: struct {}
Variants_Per_Vertex :: struct {}

// Member type inside a shader uniform or storage block.
Block_Member_Type :: union #no_nil {
	Block_Member_Type_Float,
	Block_Member_Type_Int,
	Block_Member_Type_Uint,
	Block_Member_Type_Vec2,
	Block_Member_Type_Vec3,
	Block_Member_Type_Vec4,
	Block_Member_Type_Mat4,
	u32, // An array of this many 4-vectors.
}
Block_Member_Type_Float :: struct {}
Block_Member_Type_Int :: struct {}
Block_Member_Type_Uint :: struct {}
Block_Member_Type_Vec2 :: struct {}
Block_Member_Type_Vec3 :: struct {}
Block_Member_Type_Vec4 :: struct {}
Block_Member_Type_Mat4 :: struct {}

// Field description inside a `Block_Desc`.
Block_Member :: struct {
	name:   string, // Borrowed: valid until the program descriptor is dropped.
	ty:     Block_Member_Type,
	offset: u32,
}

// Std140/std430 buffer block layout description.
Block_Desc :: struct {
	name:      string, // Borrowed: valid until the program descriptor is dropped.
	byte_size: u32,
	members:   []Block_Member, // Borrowed: valid until the program descriptor is dropped.
}

// Binding kind for a shader buffer.
Buffer_Kind :: enum {
	Uniform,
	Draw_Uniform,
	Storage,
	Vertices_Uint,
	Vertices_Float,
}

// Descriptor for one uniform, storage, or vertex-data buffer declared by a program.
Buffer_Desc :: struct {
	name:           string, // Borrowed: valid until the program descriptor is dropped.
	kind:           Buffer_Kind,
	slot:           u32,
	stages:         Shader_Stages,
	variants:       Variants,
	block:          Maybe(Block_Desc),
	storage_stride: u32,
}

// Vertex or instance attribute data format.
Attribute_Format :: enum {
	Byte,
	Byte2,
	Byte3,
	Byte4,
	U_Byte,
	U_Byte2,
	U_Byte3,
	U_Byte4,
	Short,
	Short2,
	Short3,
	Short4,
	U_Short,
	U_Short2,
	U_Short3,
	U_Short4,
	Int,
	Int2,
	Int3,
	Int4,
	U_Int,
	U_Int2,
	U_Int3,
	U_Int4,
	Float,
	Float2,
	Float3,
	Float4,
	U_Byte4_Normalized,
}

// Vertex or instance attribute declared by a program.
Attribute_Desc :: struct {
	name:     string, // Borrowed: valid until the program descriptor is dropped.
	format:   Attribute_Format,
	variants: Variants,
}

@(require_results)
attribute_desc_standing :: proc(name: string, format: Attribute_Format) -> Attribute_Desc {
	return {name = name, format = format, variants = Variants_Standing{}}
}

// How a shader samples a texture binding.
Texture_Read :: enum {
	Filtered,
	Unfiltered,
	Texels,
	// Depth texture sampled with hardware comparison filtering (shadow maps).
	Depth_Compare,
}

// Texture binding slot declared by a program.
//
// Use `TEXTURE_DESC_UNUSED` for an unoccupied slot to keep binding indices
// aligned with shader source declarations.
Texture_Desc :: struct {
	name:     string, // Borrowed: valid until the program descriptor is dropped.
	read:     Texture_Read,
	stages:   Shader_Stages,
	variants: Variants,
}

// Placeholder for an unused texture slot.
TEXTURE_DESC_UNUSED :: Texture_Desc {
	read     = .Filtered,
	stages   = .Fragment,
	variants = Variants_All{},
}

// GLSL ES precision qualifier.
Glsl_Precision :: enum {
	Low,
	Medium,
	High,
}

// WGSL shader source strings.
Wgsl_Source :: struct {
	vertex:   string, // Borrowed: valid until the program descriptor is dropped.
	fragment: string, // Borrowed: valid until the program descriptor is dropped.
	prelude:  string, // Borrowed: valid until the program descriptor is dropped.
}

// Metal Shading Language source strings.
//
// The vertex and fragment functions' parameter lists end with the
// placeholders `MLN_VERTEX_BINDINGS` and `MLN_FRAGMENT_BINDINGS`, where the
// host puts the parameters of the buffers and textures that each stage
// reads, `paintParams` among them, as in
// `half4 fragment fragmentMain(FragmentStage in [[stage_in]] MLN_FRAGMENT_BINDINGS)`.
Msl_Source :: struct {
	vertex_main_function:   string, // Borrowed: valid until the program descriptor is dropped.
	fragment_main_function: string, // Borrowed: valid until the program descriptor is dropped.
	source:                 string, // Borrowed: valid until the program descriptor is dropped.
	fast_math:              bool,
}

// HLSL 2021 source required for D3D12. Both stages see the variant's
// defines, generated declarations, backend helpers and `shared` before
// their own `main` entry point. Use `shared` for the struct passed from
// the vertex stage to the pixel stage, including `SV_Position`.
//
// `VertexInput` has a field `a_<name>` for each active attribute. Buffers
// use their declared names. Read per-draw storage at `[ubo_index]`.
// Matrices are column-major and transform a vector with `mul(matrix, v)`.
// A texture named `image` becomes `image_texture`, with `image_sampler`
// for sampled reads. If the vertex stage references `first_vertex` or
// `first_instance`, D3D12 declares and binds the draw's base vertex and
// first instance offsets automatically. The pixel stage returns a color
// with `SV_Target`.
Hlsl_Source :: struct {
	shared:   string, // Borrowed: valid until the program descriptor is dropped.
	vertex:   string, // Borrowed: valid until the program descriptor is dropped.
	fragment: string, // Borrowed: valid until the program descriptor is dropped.
}

// GLSL ES precision override for members of a uniform block.
Glsl_Es_Member_Precision :: struct {
	block_name:   string, // Borrowed: valid until the program descriptor is dropped.
	precision:    Glsl_Precision,
	member_names: []string, // Borrowed: valid until the program descriptor is dropped.
}

// GLSL ES precision override for vertex attributes.
Glsl_Es_Attribute_Precision :: struct {
	precision:       Glsl_Precision,
	attribute_names: []string, // Borrowed: valid until the program descriptor is dropped.
}

// GLSL ES 3.00 shader source strings and precision overrides.
Glsl_Es_Source :: struct {
	vertex:               string, // Borrowed: valid until the program descriptor is dropped.
	fragment:             string, // Borrowed: valid until the program descriptor is dropped.
	member_precisions:    []Glsl_Es_Member_Precision, // Borrowed: valid until the program descriptor is dropped.
	attribute_precisions: []Glsl_Es_Attribute_Precision, // Borrowed: valid until the program descriptor is dropped.
	highp_samplers:       []string, // Borrowed: valid until the program descriptor is dropped.
}

// Returns `bytes_`, a Vulkan shader pack, for `Program_Desc.spirv`.
@(require_results)
vulkan_pack :: proc(bytes_: []u8) -> []u8 {
	return bytes_
}

// Complete multi-backend shader program descriptor.
Program_Desc :: struct {
	name:                string, // Borrowed: valid until the descriptor is dropped.
	buffers:             []Buffer_Desc, // Borrowed: valid until the descriptor is dropped.
	// The stages that read the frame's paint parameters, which the host
	// declares to them as `paintParams`. The fog (shaders.odin) reads them in
	// the fragment stage.
	paint_params:        Maybe(Shader_Stages),
	projection:          Projection_Uniforms,
	// Whether the vertex stage honors `projection.depth_offset` in
	// `applyLayerDepth` on non-globe projections (positive for a fixed `[0, 1]`
	// viewport sublayer depth, negative to flatten clip Z to `0.0` under a
	// per-layer viewport depth range). Requires a `projection` other than `.None`.
	clip_layer_depth:    bool,
	attributes:          []Attribute_Desc, // Borrowed: valid until the descriptor is dropped.
	instance_attributes: []Attribute_Desc, // Borrowed: valid until the descriptor is dropped.
	textures:            []Texture_Desc, // Borrowed: valid until the descriptor is dropped.
	properties:          []string, // Borrowed: valid until the descriptor is dropped.
	wgsl:                Maybe(Wgsl_Source),
	msl:                 Maybe(Msl_Source),
	hlsl:                Maybe(Hlsl_Source),
	// Versioned Vulkan shader pack generated by `mln_glsl` for this layout.
	// Include every projection and extra define combination the meshes use.
	// nil: none. Borrowed: valid until the descriptor is dropped.
	spirv:               []u8,
	glsl_es:             Maybe(Glsl_Es_Source),
}

// How many textures a program can sample: a `Texture_Slot` is below it.
MAX_TEXTURES :: 3

// The slot of one of a program's textures, from `program_texture_slot`,
// which a mesh of the program binds the texture at.
Texture_Slot :: distinct u32

// The id that a mesh of a program binds one of the program's buffers at,
// from `program_buffer_id`.
Buffer_Binding :: distinct u32

// Owned handle to a validated host shader program. Crosses threads.
Program :: struct {
	owner:        ^support.Arc, // the implementation's header
	using vtable: ^Program_VTable,
}

// Another strong reference to the same host program. Free with `program_destroy`.
@(require_results)
program_clone :: proc(program: ^Program) -> ^Program {
	return support.arc_clone(program)
}

// Releases a strong reference. Nil is allowed.
program_destroy :: proc(program: ^Program) {
	if program != nil {
		support.arc_release(program.owner)
	}
}

// Resolves the binding id of a named buffer declared by this program.
program_buffer_id :: proc(program: ^Program, name: string) -> (binding: Buffer_Binding, err: Error) {
	id := program->buffer_id(name) or_return
	return Buffer_Binding(id), nil
}

// Resolves the slot of a named texture declared by this program.
program_texture_slot :: proc(program: ^Program, name: string) -> (slot: Texture_Slot, err: Error) {
	host_slot := program->texture_slot(name) or_return
	if int(host_slot) >= MAX_TEXTURES {
		return 0, error_invalid_argumentf(
			"the host gave texture '%s' slot %d, past the maximum (%d)",
			name,
			host_slot,
			MAX_TEXTURES,
		)
	}
	return Texture_Slot(host_slot), nil
}
