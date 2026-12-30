package mln_backends_metal

// A program's MSL declarations, written from the program: the structs of the
// blocks it reads, its vertex stage's input, and the parameters of each
// stage's main function for the buffers and textures the stage reads, within
// `#if`s for what only some variants read.
//
// - A block is a struct of its name, `alignas(16)`, which reads a `Vec3` as
//   a `packed_float3`. A storage buffer's block is padded to the buffer's
//   stride.
// - A buffer is `device const`, a reference to its block, or a pointer to
//   the elements of a storage buffer or the words of a vertex buffer, by the
//   buffer's name at the buffer index of its id. A stage that reads a
//   storage buffer reads the draw's index into it, `uboIndex`.
// - A texture is a `texture2d<float>` of its name at the texture index of
//   its slot (with `access::read` where its texels are read, otherwise
//   `access::sample`), or `depth2d<float, access::sample>` for a depth-compare
//   texture, paired with `<name>_sampler` at the sampler index of its slot.
// - The vertex stage's input is `VertexStage`, of each attribute by its name
//   at `[[attribute(<location>)]]`. A property's attribute is in the variants
//   that read the property per vertex, as the pair of values that its
//   zoom-dependent values are: a `float2` of a property of one value.

import "core:fmt"
import "core:slice"
import "core:strings"
import mln_gfx "mln:gfx"

// The placeholder that a vertex function's source names after its own
// parameters, where the parameters of what the vertex stage reads go.
@(private)
VERTEX_BINDINGS :: "MLN_VERTEX_BINDINGS"
// The fragment function's counterpart of `VERTEX_BINDINGS`.
@(private)
FRAGMENT_BINDINGS :: "MLN_FRAGMENT_BINDINGS"

// The structs of the blocks that `program` reads, the engine's paint
// parameters and projection first, which the prelude reads too, each once.
// Fails where a block's struct would differ between two of its buffers.
//
// Returns memory from `allocator`; the error's text lives in temp memory.
@(private)
blocks :: proc(program: ^mln_gfx.Program, allocator := context.allocator) -> (out: string, err: mln_gfx.Gpu_Error) {
	Block_Written :: struct {
		name: string,
		size: int,
	}
	Block_Stride :: struct {
		block:  ^mln_gfx.Block,
		stride: Maybe(int),
	}
	written := make([dynamic]Block_Written, context.temp_allocator)
	b := strings.builder_make(allocator)
	// The engine's blocks, then those of the program's buffers and its
	// projection's.
	all := make([dynamic]Block_Stride, context.temp_allocator)
	append(&all, Block_Stride{&mln_gfx.global_paint_params_ubo_block, nil})
	append(&all, Block_Stride{&mln_gfx.projection_ubo_block, nil})
	for &buffer in program.buffers {
		if block := mln_gfx.program_buffer_block(&buffer); block != nil {
			append(&all, Block_Stride{block, mln_gfx.program_buffer_stride(&buffer)})
		}
	}
	if projection := mln_gfx.program_projection_buffer(program); projection != nil {
		if block := mln_gfx.program_buffer_block(projection); block != nil {
			append(&all, Block_Stride{block, mln_gfx.program_buffer_stride(projection)})
		}
	}
	next: for entry in all {
		block := entry.block
		size := entry.stride.? or_else block.size
		for earlier in written {
			if earlier.name != block.name {
				continue
			}
			if earlier.size != size {
				strings.builder_destroy(&b)
				return "", mln_gfx.Gpu_Error_Invalid(
					fmt.tprintf("%s reads %s with strides %d and %d", program.name, block.name, earlier.size, size),
				)
			}
			continue next
		}
		append(&written, Block_Written{block.name, size})
		declare_struct(&b, block, size)
	}
	return strings.to_string(b), nil
}

// Writes the struct of `block`, padded to `size` bytes with `float4`s: a
// block's size is a multiple of 16.
@(private = "file")
declare_struct :: proc(out: ^strings.Builder, block: ^mln_gfx.Block, size: int) {
	name := block.name
	fmt.sbprintf(out, "struct alignas(16) %s {{\n", name)
	for member in block.members {
		member_name := member.name
		switch ty in member.ty {
		case mln_gfx.Member_Type_Float:
			fmt.sbprintf(out, "    float %s;\n", member_name)
		case mln_gfx.Member_Type_Int:
			fmt.sbprintf(out, "    int %s;\n", member_name)
		case mln_gfx.Member_Type_Uint:
			fmt.sbprintf(out, "    uint %s;\n", member_name)
		case mln_gfx.Member_Type_Vec2:
			fmt.sbprintf(out, "    float2 %s;\n", member_name)
		case mln_gfx.Member_Type_Vec3:
			fmt.sbprintf(out, "    packed_float3 %s;\n", member_name)
		case mln_gfx.Member_Type_Vec4:
			fmt.sbprintf(out, "    float4 %s;\n", member_name)
		case mln_gfx.Member_Type_Uvec4:
			fmt.sbprintf(out, "    uint4 %s;\n", member_name)
		case mln_gfx.Member_Type_Mat4:
			fmt.sbprintf(out, "    float4x4 %s;\n", member_name)
		case int:
			fmt.sbprintf(out, "    float4 %s[%d];\n", member_name, ty)
		}
	}
	for pad in 0 ..< max(size - block.size, 0) / 16 {
		fmt.sbprintf(out, "    float4 union_pad%d;\n", pad)
	}
	fmt.sbprintf(out, "}};\nstatic_assert(sizeof(%s) == %d, \"wrong size\");\n", name, size)
}

// The vertex stage's input, `VertexStage`, of `program`'s attributes; empty
// for a program without attributes. Returns memory from `allocator`.
@(private)
vertex_input :: proc(program: ^mln_gfx.Program, allocator := context.allocator) -> string {
	out := strings.builder_make(allocator)
	first := mln_gfx.program_locations(program)
	if _, _, _, any := mln_gfx.program_locations_next(&first); !any {
		return strings.to_string(out)
	}
	strings.write_string(&out, "struct VertexStage {\n")
	locations := mln_gfx.program_locations(program)
	for location, _, attribute in mln_gfx.program_locations_next(&locations) {
		ty := input_type(attribute, mln_gfx.program_is_property(program, attribute))
		mln_gfx.write_conditional(
			&out,
			mln_gfx.program_attribute_condition(program, attribute, context.temp_allocator),
			fmt.tprintf("    %s %s [[attribute(%d)]];\n", ty, attribute.name, location),
		)
	}
	strings.write_string(&out, "};\n")
	return strings.to_string(out)
}

// The parameters of `stage`'s main function for what it reads of the
// engine's and `program`'s buffers and textures, each on a line of its own
// after a comma, to follow the function's own parameters. Returns memory
// from `allocator`.
@(private)
parameters :: proc(program: ^mln_gfx.Program, stage: mln_gfx.Stage, allocator := context.allocator) -> string {
	buffers := make([dynamic]mln_gfx.Program_Buffer, context.temp_allocator)
	all := mln_gfx.program_all_buffers(program)
	for buffer in mln_gfx.program_all_buffers_next(&all) {
		if mln_gfx.stage_reads(stage, buffer.stages) {
			append(&buffers, buffer)
		}
	}
	slice.sort_by_cmp(buffers[:], proc(a, b: mln_gfx.Program_Buffer) -> slice.Ordering {
		return mln_gfx.buffer_binding_cmp(a.id, b.id)
	})
	out := strings.builder_make(allocator)
	index := false
	for buffer in buffers {
		if _, storage := buffer.kind.(mln_gfx.Buffer_Kind_Storage); storage {
			index = true
			break
		}
	}
	global_index := mln_gfx.Buffer_Binding(mln_gfx.GLOBAL_INDEX_ID)
	for &buffer in buffers {
		if index && mln_gfx.buffer_binding_cmp(buffer.id, global_index) == .Greater {
			fmt.sbprintf(&out, ", device const uint32_t& uboIndex [[buffer(%d)]]\n", int(mln_gfx.GLOBAL_INDEX_ID))
			index = false
		}
		name, id := buffer.name, mln_gfx.buffer_binding_index(buffer.id)
		line: string
		switch kind in buffer.kind {
		case mln_gfx.Buffer_Kind_Uniform:
			line = fmt.tprintf(", device const %s& %s [[buffer(%d)]]\n", kind.name, name, id)
		case mln_gfx.Buffer_Kind_Draw_Uniform:
			line = fmt.tprintf(", device const %s& %s [[buffer(%d)]]\n", kind.name, name, id)
		case mln_gfx.Buffer_Kind_Storage:
			line = fmt.tprintf(", device const %s* %s [[buffer(%d)]]\n", kind.block.name, name, id)
		case mln_gfx.Vertex_Word:
			words := [mln_gfx.Vertex_Word]string {
				.Uint   = "uint",
				.Float  = "float",
				.Float4 = "float4",
			}
			word := words[kind]
			line = fmt.tprintf(", device const %s* %s [[buffer(%d)]]\n", word, name, id)
		}
		mln_gfx.write_conditional(
			&out,
			mln_gfx.program_variant_condition(program, buffer.variants, context.temp_allocator),
			line,
		)
	}
	for &texture, slot in program.textures {
		if mln_gfx.program_texture_is_unused(&texture) || !mln_gfx.stage_reads(stage, texture.stages) {
			continue
		}
		line := texture_parameters(&texture, slot, context.temp_allocator)
		mln_gfx.write_conditional(
			&out,
			mln_gfx.program_variant_condition(program, texture.variants, context.temp_allocator),
			line,
		)
	}
	return strings.to_string(out)
}

// The parameters of `texture`, at `slot`: the texture, and its sampler
// where a stage samples it. Returns memory from `allocator`.
@(private = "file")
texture_parameters :: proc(texture: ^mln_gfx.Program_Texture, slot: int, allocator := context.allocator) -> string {
	name := texture.name
	if mln_gfx.program_texture_is_depth_compare(texture) {
		return fmt.aprintf(
			", depth2d<float, access::sample> %s [[texture(%d)]]\n, sampler %s_sampler [[sampler(%d)]]\n",
			name,
			slot,
			name,
			slot,
			allocator = allocator,
		)
	}
	if mln_gfx.program_texture_sampled(texture) {
		return fmt.aprintf(
			", texture2d<float, access::sample> %s [[texture(%d)]]\n, sampler %s_sampler [[sampler(%d)]]\n",
			name,
			slot,
			name,
			slot,
			allocator = allocator,
		)
	}
	return fmt.aprintf(", texture2d<float, access::read> %s [[texture(%d)]]\n", name, slot, allocator = allocator)
}

// The MSL type that reads `attribute`, a property's if `property`.
@(private = "file")
input_type :: proc(attribute: ^mln_gfx.Attribute, property: bool) -> string {
	switch attribute.format {
	case .Float:
		return property ? "float2" : "float"
	case .Float2:
		return "float2"
	case .Float3:
		return "float3"
	case .Float4, .U_Byte4_Normalized:
		return "float4"
	case .Byte:
		return "char"
	case .Byte2:
		return "char2"
	case .Byte3:
		return "char3"
	case .Byte4:
		return "char4"
	case .U_Byte:
		return "uchar"
	case .U_Byte2:
		return "uchar2"
	case .U_Byte3:
		return "uchar3"
	case .U_Byte4:
		return "uchar4"
	case .Short:
		return "short"
	case .Short2:
		return "short2"
	case .Short3:
		return "short3"
	case .Short4:
		return "short4"
	case .U_Short:
		return "ushort"
	case .U_Short2:
		return "ushort2"
	case .U_Short3:
		return "ushort3"
	case .U_Short4:
		return "ushort4"
	case .Int:
		return "int"
	case .Int2:
		return "int2"
	case .Int3:
		return "int3"
	case .Int4:
		return "int4"
	case .U_Int:
		return "uint"
	case .U_Int2:
		return "uint2"
	case .U_Int3:
		return "uint3"
	case .U_Int4:
		return "uint4"
	}
	return "float"
}
