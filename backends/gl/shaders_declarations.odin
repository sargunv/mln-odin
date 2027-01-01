package mln_backends_gl

// A program's GL ES declarations, written from the program: the blocks of the
// engine's and the program's buffers that each stage reads, its textures'
// samplers and its attributes, in the variants that read each, at the
// precisions of shaders_precision.odin, which the program's GL ES
// declarations (`mln_gfx.Glsl_Es_Declarations`) give.
//
// - A program reads a member of a uniform buffer as `<buffer>.<member>`, as
//   its GLSL for Vulkan does, one of the draw's element of a storage buffer
//   as `MLN_<buffer>_<member>`, or `MLN_<buffer>_<member>(i)` of an array,
//   and one of its projection as `MLN_PROJECTION_<member>`. Only a program
//   with a projection defines `MLN_PROJECTION`.
// - A block is a std140 uniform block, of a storage buffer one of a single
//   element, whose instance has the buffer's name. With plain uniforms, one
//   of a uniform buffer is instead a uniform struct of that name, and the
//   projection's and an element of a storage buffer are a uniform for each
//   member (`member_uniform_name`), which the member's macro reads. GL then
//   removes those that a program doesn't read, such as the globe's in a flat
//   projection, and no draw sets them.
// - The blocks that both stages read come first, in both stages: SwiftShader
//   misreads a fragment stage whose blocks shared with the vertex stage
//   don't come first, in the vertex stage's order
//   (maplibre/maplibre-native#4625).
// - A texture is the sampler `u_<name>`, which samples the texture unit of
//   its slot: a `samplerExternalOES` in a variant that samples it as an
//   external texture (define `EXTERNAL_u_<name>`), otherwise a `sampler2D`.
// - An attribute is `a_<name>`, at its location, of floats, which GL
//   converts its format to. A property's attribute is in the variants that
//   read the property per vertex, as the pair of values that its
//   zoom-dependent values are: a `vec2` of a property of one value.

import "core:fmt"
import "core:strings"
import mln_gfx "mln:gfx"

// The uniform of the member `member` of `buffer`'s block, in a program with plain
// uniforms. In temp memory.
@(private)
@(require_results)
member_uniform_name :: proc(buffer: ^mln_gfx.Program_Buffer, member: string) -> string {
	if buffer.id == mln_gfx.Buffer_Binding(mln_gfx.PROJECTION_ID) {
		return fmt.tprintf("mln_u_projection_%s", member)
	}
	if _, is_storage := buffer.kind.(mln_gfx.Buffer_Kind_Storage); is_storage {
		return fmt.tprintf("mln_u_%s_%s", buffer.name, member)
	}
	return fmt.tprintf("%s.%s", buffer.name, member)
}

// The engine's declarations that `stage`'s prelude reads: in the vertex stage
// of a program with a projection, its block, `MLN_PROJECTION` and
// `MLN_PROJECTION_<member>`. In temp memory.
@(private)
declare_engine :: proc(program: ^mln_gfx.Program, stage: mln_gfx.Stage, plain_uniforms: bool) -> string {
	if stage != .Vertex || program.projection == .None {
		return ""
	}
	out := strings.builder_make(context.temp_allocator)
	block := &mln_gfx.projection_ubo_block
	name := "projection"
	if plain_uniforms {
		declarations := &mln_gfx.glsl_es_declarations_default
		declare_flat(&out, declarations, block, &mln_gfx.projection_buffer, "MLN_PROJECTION")
		strings.write_string(&out, "#define MLN_PROJECTION\n")
		return strings.to_string(out)
	}
	declare_block(&out, &mln_gfx.glsl_es_declarations_default, block, name, false)
	strings.write_string(&out, "#define MLN_PROJECTION\n")
	mln_gfx.write_member_macros(&out, "MLN_PROJECTION", name, block)
	return strings.to_string(out)
}

// The declarations of what `stage` of `program` reads: its attributes, its
// blocks, with the paint parameters', and its textures' samplers, those of
// the texture slots that are `external` as external ones, as the program's
// GL ES `declarations` qualify them. Fails for a vertex buffer, which GL ES
// binds as attributes. In temp memory.
@(private)
declare_program :: proc(
	program: ^mln_gfx.Program,
	declarations: ^mln_gfx.Glsl_Es_Declarations,
	stage: mln_gfx.Stage,
	plain_uniforms: bool,
	external: []bool,
) -> (
	text: string,
	err: Maybe(string),
) {
	out := strings.builder_make(context.temp_allocator)
	if stage == .Vertex {
		locations := mln_gfx.program_locations(program)
		for location, _, attribute in mln_gfx.program_locations_next(&locations) {
			mln_gfx.write_conditional(
				&out,
				mln_gfx.program_attribute_condition(program, attribute, context.temp_allocator),
				fmt.tprintf(
					"layout(location = %d) in %s %s a_%s;\n",
					location,
					mln_gfx.precision_qualifier(precision_attribute(declarations, attribute)),
					input_type(program, attribute),
					attribute.name,
				),
			)
		}
	}
	blocks := program_blocks(program)
	for shared in ([2]bool{true, false}) {
		for read in blocks {
			if (read.stages == .Both) != shared || !mln_gfx.stage_reads(stage, read.stages) {
				continue
			}
			declaration := declare_buffer(read.buffer, declarations, plain_uniforms) or_return
			condition := mln_gfx.program_variant_condition(program, read.buffer.variants, context.temp_allocator)
			mln_gfx.write_conditional(&out, condition, declaration)
		}
	}
	for &texture, slot in program.textures {
		if mln_gfx.program_texture_is_unused(&texture) || !mln_gfx.stage_reads(stage, texture.stages) {
			continue
		}
		sampler := "samplerExternalOES" if external[slot] else "sampler2D"
		precision := ""
		if precision_highp_sampler(declarations, &texture) {
			precision = "highp "
		}
		if mln_gfx.program_texture_is_depth_compare(&texture) {
			// GLSL ES 3.00 has no default precision for `sampler2DShadow`.
			precision, sampler = "highp ", "sampler2DShadow"
		}
		mln_gfx.write_conditional(
			&out,
			mln_gfx.program_variant_condition(program, texture.variants, context.temp_allocator),
			fmt.tprintf("uniform %s%s u_%s;\n", precision, sampler, texture.name),
		)
	}
	return strings.to_string(out), nil
}

// A buffer that a program's stages read, and the stages that do.
@(private)
Block_Read :: struct {
	buffer: ^mln_gfx.Program_Buffer, // Borrowed: static.
	stages: mln_gfx.Stages,
}

// The buffers whose blocks `program`'s stages declare, but the projection's,
// with the stages that read each: the paint parameters, if the program reads
// them, and the program's own. In temp memory.
@(private)
@(require_results)
program_blocks :: proc(program: ^mln_gfx.Program) -> []Block_Read {
	reads := make([dynamic]Block_Read, 0, len(program.buffers) + 1, context.temp_allocator)
	if stages, ok := program.paint_params.?; ok {
		append(&reads, Block_Read{&mln_gfx.paint_params_buffer, stages})
	}
	for &buffer in program.buffers {
		append(&reads, Block_Read{&buffer, buffer.stages})
	}
	return reads[:]
}

// The buffers whose blocks `program`'s stages declare: its projection's, and
// those of `program_blocks`. In temp memory.
@(private)
@(require_results)
program_block_buffers :: proc(program: ^mln_gfx.Program) -> []^mln_gfx.Program_Buffer {
	buffers := make([dynamic]^mln_gfx.Program_Buffer, 0, len(program.buffers) + 2, context.temp_allocator)
	if projection := mln_gfx.program_projection_buffer(program); projection != nil {
		append(&buffers, projection)
	}
	for read in program_blocks(program) {
		append(&buffers, read.buffer)
	}
	return buffers[:]
}

// The declaration of `buffer`. Fails for a vertex buffer, which GL ES binds as
// attributes. In temp memory.
@(private = "file")
declare_buffer :: proc(
	buffer: ^mln_gfx.Program_Buffer,
	declarations: ^mln_gfx.Glsl_Es_Declarations,
	plain_uniforms: bool,
) -> (
	declaration: string,
	err: Maybe(string),
) {
	block := mln_gfx.program_buffer_block(buffer)
	if block == nil {
		return "", fmt.tprintf("GL ES binds vertex buffer %s as attributes", buffer.name)
	}
	out := strings.builder_make(context.temp_allocator)
	prefix := fmt.tprintf("MLN_%s", buffer.name)
	_, is_storage := buffer.kind.(mln_gfx.Buffer_Kind_Storage)
	if plain_uniforms && is_storage {
		declare_flat(&out, declarations, block, buffer, prefix)
		return strings.to_string(out), nil
	}
	declare_block(&out, declarations, block, buffer.name, plain_uniforms)
	if is_storage {
		mln_gfx.write_member_macros(&out, prefix, buffer.name, block)
	}
	return strings.to_string(out), nil
}

// Writes the uniform block of `block`, whose instance is `name`, or with
// `plain` the uniform struct `name` of its members but the pads.
@(private = "file")
declare_block :: proc(
	out: ^strings.Builder,
	declarations: ^mln_gfx.Glsl_Es_Declarations,
	block: ^mln_gfx.Block,
	name: string,
	plain: bool,
) {
	fmt.sbprintf(out, "struct %s {{\n" if plain else "layout(std140) uniform %s {{\n", block.name)
	for member in block.members {
		if !plain || !mln_gfx.member_is_pad(member) {
			declare_member(out, declarations, block, member)
		}
	}
	if plain {
		fmt.sbprintf(out, "}};\nuniform %s %s;\n", block.name, name)
	} else {
		fmt.sbprintf(out, "}} %s;\n", name)
	}
}

// Writes a uniform for each member of `block`, the one of the projection or of the
// storage buffer `buffer`, and the macros `<prefix>_<member>` that read them.
@(private = "file")
declare_flat :: proc(
	out: ^strings.Builder,
	declarations: ^mln_gfx.Glsl_Es_Declarations,
	block: ^mln_gfx.Block,
	buffer: ^mln_gfx.Program_Buffer,
	prefix: string,
) {
	for member in block.members {
		if mln_gfx.member_is_pad(member) {
			continue
		}
		uniform := member_uniform_name(buffer, member.name)
		strings.write_string(out, "uniform ")
		declare_value(out, declarations, block, member, uniform)
		if _, is_array := member.ty.(int); is_array {
			fmt.sbprintf(out, "#define %s_%s(mln_i) %s[mln_i]\n", prefix, member.name, uniform)
		} else {
			fmt.sbprintf(out, "#define %s_%s %s\n", prefix, member.name, uniform)
		}
	}
}

// Writes the declaration of `member` of `block`, of a program of
// `declarations`.
@(private = "file")
declare_member :: proc(
	out: ^strings.Builder,
	declarations: ^mln_gfx.Glsl_Es_Declarations,
	block: ^mln_gfx.Block,
	member: mln_gfx.Member,
) {
	strings.write_string(out, "    ")
	declare_value(out, declarations, block, member, member.name)
}

// Writes the declaration of a value `name` of the type and the precision of
// `member` of `block`.
@(private = "file")
declare_value :: proc(
	out: ^strings.Builder,
	declarations: ^mln_gfx.Glsl_Es_Declarations,
	block: ^mln_gfx.Block,
	member: mln_gfx.Member,
	name: string,
) {
	precision := mln_gfx.precision_qualifier(precision_member(declarations, block, member))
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
		fmt.sbprintf(out, "%s vec4 %s[%d];\n", precision, name, count)
		return
	}
	fmt.sbprintf(out, "%s %s %s;\n", precision, ty, name)
}

// The GLSL type that reads `program`'s `attribute`: floats, as many as its
// format has, or two of a property of one.
@(private = "file")
input_type :: proc(program: ^mln_gfx.Program, attribute: ^mln_gfx.Attribute) -> string {
	switch attribute_format(attribute.format).components {
	case 1:
		return "vec2" if mln_gfx.program_is_property(program, attribute) else "float"
	case 2:
		return "vec2"
	case 3:
		return "vec3"
	}
	return "vec4"
}
