package mln_backends_glsl

// A program's GLSL declarations, written from the program: what each stage
// reads of the engine's and the program's buffers, textures and attributes,
// at the sets and bindings of the descriptor sets (`mln_gfx.buffer_binding`) and
// at the attributes' locations, in the variants that read each.
//
// - A uniform block declares its members and has the buffer's name, but for
//   a block whose struct the stage declares too (the engine's projection, in
//   a vertex stage), which is the one member, of the buffer's name, of a
//   block without one.
// - A storage buffer is a block of the buffer's name, of an array of its
//   block's struct padded to the buffer's stride, `elements`; a vertex
//   buffer one of its `words`. A member of the draw's element is
//   `MLN_<buffer>_<member>`, and `MLN_<buffer>_<member>(i)` of an array, as
//   the projection's are `MLN_PROJECTION_<member>`.
// - A texture is `<name>_texture`, and the sampler of one that a stage
//   samples `<name>_sampler`, combined via `#define u_<name>` so shared GLSL
//   can sample or fetch `u_<name>` as GL ES does.
// - A stage that reads a storage buffer reads the draw's index into it from
//   the push constants, `constant.ubo_index`.
// - An attribute is `a_<name>`. A property's attribute is in the variants
//   that read the property per vertex, as the pair of values that its
//   zoom-dependent values are: a `vec2` of a property of one value.

import "core:fmt"
import "core:slice"
import "core:strings"
import mln_gfx "mln:gfx"

// What `stage` reads of the engine's declarations, which the stage's
// prelude reads: the paint parameters, where the program reads them in the
// stage, and the struct of a projection block, in a vertex stage. Returns
// memory from `allocator`; the error lives in temp memory.
@(private)
declare_engine :: proc(
	program: ^mln_gfx.Program,
	stage: mln_gfx.Stage,
	allocator := context.allocator,
) -> (
	declarations: string,
	err: Maybe(string),
) {
	out := strings.builder_make(allocator)
	if stages, reads := program.paint_params.?; reads && mln_gfx.stage_reads(stage, stages) {
		declare_buffer(&out, &mln_gfx.paint_params_buffer, nil) or_return
	}
	if stage == .Vertex {
		declare_struct(&out, &mln_gfx.projection_ubo_block, 0)
	}
	return strings.to_string(out), nil
}

// The declarations of what `stage` reads of `program`: its attributes, its
// buffers with its projection and the push constants, and its textures.
// Fails for a buffer whose id has no binding of its kind in the descriptor
// sets. Returns memory from `allocator`; the error lives in temp memory.
@(private)
declare_program :: proc(
	program: ^mln_gfx.Program,
	stage: mln_gfx.Stage,
	allocator := context.allocator,
) -> (
	declarations: string,
	err: Maybe(string),
) {
	out := strings.builder_make(allocator)
	// The structs the stage declares.
	structs := make([dynamic]string, context.temp_allocator)
	if stage == .Vertex {
		append(&structs, mln_gfx.projection_ubo_block.name)
		locations := mln_gfx.program_locations(program)
		for location, _, attribute in mln_gfx.program_locations_next(&locations) {
			ty := input_type(attribute, mln_gfx.program_is_property(program, attribute))
			mln_gfx.write_conditional(
				&out,
				mln_gfx.program_attribute_condition(program, attribute, context.temp_allocator),
				fmt.tprintf("layout(location = %d) in %s a_%s;\n", location, ty, attribute.name),
			)
		}
	}
	buffers := make([dynamic]^mln_gfx.Program_Buffer, context.temp_allocator)
	for &buffer in program.buffers {
		if mln_gfx.stage_reads(stage, buffer.stages) {
			append(&buffers, &buffer)
		}
	}
	if projection := mln_gfx.program_projection_buffer(program); projection != nil {
		if mln_gfx.stage_reads(stage, projection.stages) {
			append(&buffers, projection)
		}
	}
	slice.stable_sort_by_cmp(buffers[:], proc(a, b: ^mln_gfx.Program_Buffer) -> slice.Ordering {
		return mln_gfx.buffer_binding_cmp(a.id, b.id)
	})
	for buffer in buffers {
		if _, storage := buffer.kind.(mln_gfx.Buffer_Kind_Storage); storage {
			strings.write_string(&out, "layout(push_constant) uniform Constants {\n    int ubo_index;\n} constant;\n")
			break
		}
	}
	for buffer in buffers {
		declaration := strings.builder_make(context.temp_allocator)
		declare_buffer(&declaration, buffer, structs[:]) or_return
		mln_gfx.write_conditional(
			&out,
			mln_gfx.program_variant_condition(program, buffer.variants, context.temp_allocator),
			strings.to_string(declaration),
		)
		if storage, ok := buffer.kind.(mln_gfx.Buffer_Kind_Storage); ok {
			append(&structs, storage.block.name)
		}
	}
	if stage == .Vertex {
		switch program.projection {
		case .None:
		case .Per_Draw:
			access := "projectionVector.elements[constant.ubo_index]"
			fmt.sbprintf(&out, "#define MLN_PROJECTION %s\n", access)
			mln_gfx.write_member_macros(&out, "MLN_PROJECTION", access, &mln_gfx.projection_ubo_block)
		case .Own:
			strings.write_string(&out, "#define MLN_PROJECTION projection\n")
			mln_gfx.write_member_macros(&out, "MLN_PROJECTION", "projection", &mln_gfx.projection_ubo_block)
		}
	}
	for &texture, slot in program.textures {
		if mln_gfx.program_texture_is_unused(&texture) || !mln_gfx.stage_reads(stage, texture.stages) {
			continue
		}
		mln_gfx.write_conditional(
			&out,
			mln_gfx.program_variant_condition(program, texture.variants, context.temp_allocator),
			texture_declarations(&texture, mln_gfx.Texture_Slot(slot), context.temp_allocator),
		)
	}
	return strings.to_string(out), nil
}

// The declarations of `texture`, at `slot`: the texture, its sampler where a
// stage samples it, and `u_<name>`. Returns memory from `allocator`.
@(private = "file")
texture_declarations :: proc(
	texture: ^mln_gfx.Program_Texture,
	slot: mln_gfx.Texture_Slot,
	allocator := context.allocator,
) -> string {
	out := strings.builder_make(allocator)
	name := texture.name
	set := u32(mln_gfx.Descriptor_Set_Type.Drawable_Image)
	fmt.sbprintf(
		&out,
		"layout(set = %d, binding = %d) uniform texture2D %s_texture;\n",
		set,
		mln_gfx.image_texture_binding(slot),
		name,
	)
	if !mln_gfx.program_texture_sampled(texture) {
		fmt.sbprintf(&out, "#define u_%s %s_texture\n", name, name)
		return strings.to_string(out)
	}
	sampler, combined := "sampler", "sampler2D"
	if mln_gfx.program_texture_is_depth_compare(texture) {
		sampler, combined = "samplerShadow", "sampler2DShadow"
	}
	binding := mln_gfx.image_sampler_binding(slot)
	fmt.sbprintf(&out, "layout(set = %d, binding = %d) uniform %s %s_sampler;\n", set, binding, sampler, name)
	fmt.sbprintf(&out, "#define u_%s %s(%s_texture, %s_sampler)\n", name, combined, name, name)
	return strings.to_string(out)
}

// The GLSL type that reads `attribute`, a property's if `property`.
@(private = "file")
input_type :: proc(attribute: ^mln_gfx.Attribute, property: bool) -> string {
	switch attribute.format {
	case .Float:
		return "vec2" if property else "float"
	case .Float2:
		return "vec2"
	case .Float3:
		return "vec3"
	case .Float4, .U_Byte4_Normalized:
		return "vec4"
	case .Byte, .Short, .Int:
		return "int"
	case .Byte2, .Short2, .Int2:
		return "ivec2"
	case .Byte3, .Short3, .Int3:
		return "ivec3"
	case .Byte4, .Short4, .Int4:
		return "ivec4"
	case .U_Byte, .U_Short, .U_Int:
		return "uint"
	case .U_Byte2, .U_Short2, .U_Int2:
		return "uvec2"
	case .U_Byte3, .U_Short3, .U_Int3:
		return "uvec3"
	case .U_Byte4, .U_Short4, .U_Int4:
		return "uvec4"
	}
	return "float"
}

// Writes the declaration of `buffer`, and the struct of its block where
// `structs` doesn't have it. Fails for an id that the descriptor sets have no
// binding of its kind for, which the constructors of `Program_Buffer` give
// none. The error lives in temp memory.
@(private = "file")
declare_buffer :: proc(
	out: ^strings.Builder,
	buffer: ^mln_gfx.Program_Buffer,
	structs: []string,
) -> (
	err: Maybe(string),
) {
	name := buffer.name
	set_type, binding, bound := mln_gfx.buffer_binding(buffer^)
	if !bound {
		return fmt.tprintf("the layout has no binding for buffer %s", name)
	}
	set := u32(set_type)
	switch kind in buffer.kind {
	case mln_gfx.Buffer_Kind_Uniform, mln_gfx.Buffer_Kind_Draw_Uniform:
		block := mln_gfx.program_buffer_block(buffer)
		if slice.contains(structs, block.name) {
			format := "layout(set = %d, binding = %d) uniform %sBlock {{\n    %s %s;\n}};\n"
			fmt.sbprintf(out, format, set, binding, block.name, block.name, name)
			return nil
		}
		fmt.sbprintf(out, "layout(set = %d, binding = %d) uniform %s {{\n", set, binding, block.name)
		write_members(out, block, 0)
		fmt.sbprintf(out, "}} %s;\n", name)
	case mln_gfx.Buffer_Kind_Storage:
		block := kind.block
		if !slice.contains(structs, block.name) {
			declare_struct(out, block, kind.stride)
		}
		format := "layout(std140, set = %d, binding = %d) readonly buffer %sVector {{\n    %s elements[];\n}} %s;\n"
		fmt.sbprintf(out, format, set, binding, block.name, block.name, name)
		if name != mln_gfx.projection_buffer.name {
			prefix := fmt.tprintf("MLN_%s", name)
			access := fmt.tprintf("%s.elements[constant.ubo_index]", name)
			mln_gfx.write_member_macros(out, prefix, access, block)
		}
	case mln_gfx.Vertex_Word:
		words := [mln_gfx.Vertex_Word]string {
			.Uint   = "uint",
			.Float  = "float",
			.Float4 = "vec4",
		}
		word := words[kind]
		format := "layout(std430, set = %d, binding = %d) readonly buffer %sWords {{\n    %s words[];\n}} %s;\n"
		fmt.sbprintf(out, format, set, binding, name, word, name)
	}
	return nil
}

// Writes the struct of `block`, padded to `stride` bytes.
@(private = "file")
declare_struct :: proc(out: ^strings.Builder, block: ^mln_gfx.Block, stride: int) {
	fmt.sbprintf(out, "struct %s {{\n", block.name)
	write_members(out, block, stride)
	strings.write_string(out, "};\n")
}

// Writes the members of `block`, padded to `stride` bytes with `vec4`s: a
// block's size is a multiple of 16.
@(private = "file")
write_members :: proc(out: ^strings.Builder, block: ^mln_gfx.Block, stride: int) {
	for member in block.members {
		ty: string
		switch count in member.ty {
		case mln_gfx.Member_Type_Float:
			ty = "float"
		case mln_gfx.Member_Type_Int:
			ty = "int"
		case mln_gfx.Member_Type_Uint:
			ty = "uint"
		case mln_gfx.Member_Type_Vec2:
			ty = "vec2"
		case mln_gfx.Member_Type_Vec3:
			ty = "vec3"
		case mln_gfx.Member_Type_Vec4:
			ty = "vec4"
		case mln_gfx.Member_Type_Uvec4:
			ty = "uvec4"
		case mln_gfx.Member_Type_Mat4:
			ty = "mat4"
		case int:
			fmt.sbprintf(out, "    vec4 %s[%d];\n", member.name, count)
			continue
		}
		fmt.sbprintf(out, "    %s %s;\n", ty, member.name)
	}
	for pad in 0 ..< max(stride - block.size, 0) / 16 {
		fmt.sbprintf(out, "    vec4 union_pad%d;\n", pad)
	}
}
