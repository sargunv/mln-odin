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
//   of a uniform buffer is instead a uniform struct of that name, and an
//   element of a storage buffer an array of `vec4`s (`element_uniform`),
//   whose parts the members' macros read.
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

// The uniform array that holds the draw's element of the storage buffer
// `buffer`, of a program with plain uniforms. Returns memory from
// `allocator`.
@(private)
@(require_results)
element_uniform :: proc(buffer: string, allocator := context.allocator) -> string {
	return fmt.aprintf("mln_ub_%s", buffer, allocator = allocator)
}

// Whether an element of `block` is an array of `uvec4`s with plain uniforms,
// rather than of `vec4`s: one with integers is, as a GPU may flush the bits of
// a small integer to zero in a float.
@(private)
@(require_results)
block_has_integers :: proc(block: ^mln_gfx.Block) -> bool {
	for member in block.members {
		if mln_gfx.member_is_pad(member) {
			continue
		}
		#partial switch _ in member.ty {
		case mln_gfx.Member_Type_Int, mln_gfx.Member_Type_Uint, mln_gfx.Member_Type_Uvec4:
			return true
		}
	}
	return false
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
	if plain_uniforms && program.projection == .Per_Draw {
		declare_element(&out, block, mln_gfx.projection_buffer.name, "MLN_PROJECTION")
		strings.write_string(&out, "#define MLN_PROJECTION\n")
		return strings.to_string(out)
	}
	name := "projection"
	declare_block(&out, &mln_gfx.glsl_es_declarations_default, block, name, plain_uniforms)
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
		declare_element(&out, block, buffer.name, prefix)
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

// Writes the uniform array of an element of `block` of the storage buffer
// `name`, and the macros `<prefix>_<member>` that read its members.
@(private = "file")
declare_element :: proc(out: ^strings.Builder, block: ^mln_gfx.Block, name, prefix: string) {
	has_integers := block_has_integers(block)
	array := element_uniform(name, context.temp_allocator)
	vector := "uvec4" if has_integers else "vec4"
	fmt.sbprintf(out, "uniform highp %s %s[%d];\n", vector, array, block.size / 16)
	floats :: proc(raw: string, from_integers: bool) -> string {
		return fmt.tprintf("uintBitsToFloat(%s)", raw) if from_integers else raw
	}
	lanes := "xyzw"
	for member in block.members {
		if mln_gfx.member_is_pad(member) {
			continue
		}
		slot, lane := member.offset / 16, member.offset % 16 / 4
		vec := fmt.tprintf("%s[%d]", array, slot)
		scalar := fmt.tprintf("%s.%c", vec, lanes[lane])
		value: string
		switch _ in member.ty {
		case mln_gfx.Member_Type_Float:
			value = floats(scalar, has_integers)
		case mln_gfx.Member_Type_Int:
			value = fmt.tprintf("int(%s)", scalar)
		case mln_gfx.Member_Type_Uint:
			value = scalar
		case mln_gfx.Member_Type_Vec2:
			value = floats(fmt.tprintf("%s.%s", vec, "xy" if lane == 0 else "zw"), has_integers)
		case mln_gfx.Member_Type_Vec3:
			value = floats(fmt.tprintf("%s.xyz", vec), has_integers)
		case mln_gfx.Member_Type_Vec4:
			value = floats(vec, has_integers)
		case mln_gfx.Member_Type_Uvec4:
			value = vec
		case mln_gfx.Member_Type_Mat4:
			columns: [4]string
			for &column, i in columns {
				column = floats(fmt.tprintf("%s[%d]", array, slot + i), has_integers)
			}
			value = fmt.tprintf("mat4(%s)", strings.join(columns[:], ", ", context.temp_allocator))
		case int:
			value = floats(fmt.tprintf("%s[%d + int(mln_i)]", array, slot), has_integers)
			fmt.sbprintf(out, "#define %s_%s(mln_i) %s\n", prefix, member.name, value)
			continue
		}
		fmt.sbprintf(out, "#define %s_%s %s\n", prefix, member.name, value)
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
		fmt.sbprintf(out, "    %s vec4 %s[%d];\n", precision, member.name, count)
		return
	}
	fmt.sbprintf(out, "    %s %s %s;\n", precision, ty, member.name)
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
