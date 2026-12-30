package mln_backends_gl

// A program's GL ES declarations, written from the program: the std140
// uniform blocks of the engine's and the program's buffers that each stage
// reads, its textures' samplers and its attributes, in the variants that
// read each, at the precisions of shaders_precision.odin, which the program's
// GL ES declarations (`mln_gfx.Glsl_Es_Declarations`) give.
//
// - Each uniform block has an instance of the buffer's name, so shared GLSL
//   reads `<buffer>.<member>` across OpenGL and Vulkan without member-name
//   collisions. A program reads the engine's projection through
//   `MLN_PROJECTION_<member>`, which only a program with a projection
//   defines, with `MLN_PROJECTION`, and the draw's element of a storage
//   buffer through `MLN_<buffer>_<member>`, or `MLN_<buffer>_<member>(i)` of
//   an array.
// - A storage buffer's block is a window of its elements (`Element_Array`):
//   an array of structs of the block's members, which the buffer's name, a
//   macro, indexes at the draw's element. A draw binds the window that holds
//   its element and sets `mln_global_index`, the draw's global index, and
//   `mln_<buffer>_offset`, the element of the window at global index 0.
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

// The uniform that holds a draw's global index, in a stage that reads
// elements of a storage buffer.
@(private)
GLOBAL_INDEX :: "mln_global_index"

// The uniform that holds the element of the storage buffer `buffer` that the
// window a draw binds holds at global index 0. Returns memory from
// `allocator`.
@(private)
@(require_results)
element_offset :: proc(buffer: string, allocator := context.allocator) -> string {
	return fmt.aprintf("mln_%s_offset", buffer, allocator = allocator)
}

// The engine's declarations that `stage`'s prelude reads: in a stage that
// reads elements of storage buffers, the draw's global index, and in the
// vertex stage of a program with a projection, its block and
// `MLN_PROJECTION`. GL binds windows of storage buffers at multiples of
// `alignment` bytes. In temp memory.
@(private)
declare_engine :: proc(
	program: ^mln_gfx.Program,
	stage: mln_gfx.Stage,
	alignment: int,
	packed: bool,
) -> (
	declarations: string,
	err: Maybe(string),
) {
	out := strings.builder_make(context.temp_allocator)
	if reads_windowed_elements(program, stage, alignment, packed) or_return {
		strings.write_string(&out, "uniform highp int " + GLOBAL_INDEX + ";\n")
	}
	if stage != .Vertex || program.projection == .None {
		return strings.to_string(out), nil
	}
	block := &mln_gfx.projection_ubo_block
	defaults := &mln_gfx.glsl_es_declarations_default
	if program.projection == .Per_Draw {
		elements := element_array_make(block.size, alignment, packed) or_return
		if element_array_is_window(elements) {
			name := mln_gfx.projection_buffer.name
			declare_elements(&out, defaults, block, name, elements)
			fmt.sbprintf(&out, "#define MLN_PROJECTION %s\n", name)
			mln_gfx.write_member_macros(&out, "MLN_PROJECTION", name, block)
			return strings.to_string(out), nil
		}
	}
	declare_block(&out, defaults, block, "projection")
	strings.write_string(&out, "#define MLN_PROJECTION projection\n")
	mln_gfx.write_member_macros(&out, "MLN_PROJECTION", "projection", block)
	return strings.to_string(out), nil
}

// Whether `stage` of `program` indexes any storage buffer through a packed
// window (requiring `mln_global_index`).
@(private = "file")
reads_windowed_elements :: proc(
	program: ^mln_gfx.Program,
	stage: mln_gfx.Stage,
	alignment: int,
	packed: bool,
) -> (
	reads: bool,
	err: Maybe(string),
) {
	if !packed {
		return false, nil
	}
	if stage == .Vertex && program.projection == .Per_Draw {
		elements := element_array_make(mln_gfx.projection_ubo_block.size, alignment, packed) or_return
		if element_array_is_window(elements) {
			return true, nil
		}
	}
	for read in program_blocks(program) {
		storage := read.buffer.kind.(mln_gfx.Buffer_Kind_Storage) or_continue
		if !mln_gfx.stage_reads(stage, read.stages) {
			continue
		}
		elements := element_array_make(storage.stride, alignment, packed) or_return
		if element_array_is_window(elements) {
			return true, nil
		}
	}
	return false, nil
}

// The declarations of what `stage` of `program` reads: its attributes, its
// blocks, with the paint parameters', and its textures' samplers, those of
// the texture slots that are `external` as external ones, as the program's
// GL ES `declarations` qualify them. GL binds windows of storage buffers at
// multiples of `alignment` bytes. Fails for a vertex buffer, which GL ES
// binds as attributes, and a storage buffer whose elements no window holds.
// In temp memory.
@(private)
declare_program :: proc(
	program: ^mln_gfx.Program,
	declarations: ^mln_gfx.Glsl_Es_Declarations,
	stage: mln_gfx.Stage,
	alignment: int,
	packed: bool,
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
			declaration := declare_buffer(read.buffer, declarations, alignment, packed) or_return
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

// The declaration of `buffer`. Fails for a vertex buffer, which GL ES binds as
// attributes, and a storage buffer whose elements no window holds. In temp
// memory.
@(private = "file")
declare_buffer :: proc(
	buffer: ^mln_gfx.Program_Buffer,
	declarations: ^mln_gfx.Glsl_Es_Declarations,
	alignment: int,
	packed: bool,
) -> (
	declaration: string,
	err: Maybe(string),
) {
	block := mln_gfx.program_buffer_block(buffer)
	if block == nil {
		return "", fmt.tprintf("GL ES binds vertex buffer %s as attributes", buffer.name)
	}
	out := strings.builder_make(context.temp_allocator)
	storage, is_storage := buffer.kind.(mln_gfx.Buffer_Kind_Storage)
	is_window := false
	if is_storage {
		elements := element_array_make(storage.stride, alignment, packed) or_return
		is_window = element_array_is_window(elements)
		if is_window {
			declare_elements(&out, declarations, block, buffer.name, elements)
		}
	}
	if !is_window {
		declare_block(&out, declarations, block, buffer.name)
	}
	if is_storage {
		mln_gfx.write_member_macros(&out, fmt.tprintf("MLN_%s", buffer.name), buffer.name, block)
	}
	return strings.to_string(out), nil
}

// Writes the uniform block of `block`, whose instance is `name`.
@(private = "file")
declare_block :: proc(
	out: ^strings.Builder,
	declarations: ^mln_gfx.Glsl_Es_Declarations,
	block: ^mln_gfx.Block,
	name: string,
) {
	fmt.sbprintf(out, "layout(std140) uniform %s {{\n", block.name)
	for member in block.members {
		declare_member(out, declarations, block, member)
	}
	fmt.sbprintf(out, "}} %s;\n", name)
}

// Writes the declarations of the storage buffer `name` of elements of
// `block`, a window of `elements` of them: the struct of an element, padded
// to the elements' stride, the block of the window, the uniform of the
// window's offset, and `name`, which reads the draw's element.
@(private = "file")
declare_elements :: proc(
	out: ^strings.Builder,
	declarations: ^mln_gfx.Glsl_Es_Declarations,
	block: ^mln_gfx.Block,
	name: string,
	elements: Element_Array,
) {
	fmt.sbprintf(out, "struct %sElement {{\n", block.name)
	for member in block.members {
		declare_member(out, declarations, block, member)
	}
	// `element_array_make` makes the stride a multiple of 16 past the block.
	padding := max(elements.stride - block.size, 0) / 16
	if padding > 0 {
		fmt.sbprintf(out, "    highp vec4 mln_padding[%d];\n", padding)
	}
	offset := element_offset(name, context.temp_allocator)
	strings.write_string(out, "};\n")
	fmt.sbprintf(out, "layout(std140) uniform %s {{\n", block.name)
	fmt.sbprintf(out, "    %sElement elements[%d];\n", block.name, elements.len)
	fmt.sbprintf(out, "}} %s_window;\n", name)
	fmt.sbprintf(out, "uniform highp int %s;\n", offset)
	fmt.sbprintf(out, "#define %s %s_window.elements[" + GLOBAL_INDEX + " + %s]\n", name, name, offset)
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
