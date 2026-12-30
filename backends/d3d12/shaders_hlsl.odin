package mln_backends_d3d12

// HLSL declarations for the root signature. Each descriptor set has its own
// register space. Buffer registers match their descriptor bindings. Each
// texture's sampler index selects a descriptor in the shared heap.

import "core:fmt"
import "core:strings"
import mln_gfx "mln:gfx"

@(private)
ROOT_CONSTANT_SPACE :: u32(len(mln_gfx.Descriptor_Set_Type))
@(private)
SAMPLER_HEAP_SPACE :: ROOT_CONSTANT_SPACE + 1
@(private)
COMPARISON_SAMPLER_HEAP_SPACE :: SAMPLER_HEAP_SPACE + 1
@(private)
SPECIAL_CONSTANTS_REGISTER :: 1
@(private)
SPECIAL_CONSTANTS_VALUES :: u32(2)
@(private)
SAMPLER_INDEX_REGISTER :: u32(mln_gfx.IMAGE_TEXTURE_COUNT)

// The HLSL of `stage` in the variant of `key`: its defines, the declarations of
// what the stage reads, the prelude and `source`.
//
// Returns memory from `allocator`; the error's text lives in temp memory.
@(private)
compose :: proc(
	key: ^mln_gfx.Shader_Key,
	stage: mln_gfx.Stage,
	source: ^mln_gfx.Hlsl_Source,
	allocator := context.allocator,
) -> (
	text: string,
	err: Maybe(string),
) {
	out := strings.builder_make(allocator)
	defer if err != nil {
		strings.builder_destroy(&out)
	}
	for define in mln_gfx.shader_key_define_values(key, context.temp_allocator) {
		fmt.sbprintf(&out, "#define %s %s\n", define.name, define.value)
	}
	declare_buffers(&out, key, stage) or_return
	declare_textures(&out, key, stage)
	strings.write_string(&out, PRELUDE_COMMON)
	switch stage {
	case .Vertex:
		declare_inputs(&out, key, uses_draw_offsets(source.vertex))
		switch key.program.projection {
		case .Per_Draw:
			strings.write_string(&out, "#define MLN_PROJECTION projectionVector[ubo_index]\n")
		case .Own:
			strings.write_string(&out, "#define MLN_PROJECTION projection\n")
		case .None:
		}
		strings.write_string(&out, PRELUDE_VERTEX)
		strings.write_string(&out, key.program.sources.vertex_prelude.hlsl)
	case .Fragment:
		strings.write_string(&out, PRELUDE_FRAGMENT)
		if mln_gfx.program_fragment_reads_paint_params(key.program) {
			strings.write_string(&out, PRELUDE_FOG)
		}
	}
	strings.write_string(&out, source.shared)
	strings.write_byte(&out, '\n')
	for section in stage == .Vertex ? source.vertex : source.fragment {
		strings.write_string(&out, section)
		strings.write_byte(&out, '\n')
	}
	return strings.to_string(out), nil
}

// A block as an element of a buffer of `stride`.
@(private = "file")
Declared_Struct :: struct {
	name:   string,
	stride: int,
}

@(private = "file")
declare_buffers :: proc(
	out: ^strings.Builder,
	key: ^mln_gfx.Shader_Key,
	stage: mln_gfx.Stage,
) -> (
	err: Maybe(string),
) {
	structs := make([dynamic]Declared_Struct, context.temp_allocator)
	indexed := false
	buffers := mln_gfx.shader_key_buffers(key)
	for buffer in mln_gfx.shader_key_buffers_next(&buffers) {
		if !mln_gfx.stage_reads(stage, buffer.stages) {
			continue
		}
		set, binding, found := mln_gfx.buffer_binding(buffer)
		if !found {
			return fmt.tprintf("no binding for %s", buffer.name)
		}
		class: rune
		ty: string
		switch kind in buffer.kind {
		case mln_gfx.Buffer_Kind_Uniform:
			class = 'b'
			ty = fmt.tprintf("ConstantBuffer<%s>", declare_struct(out, &structs, (^mln_gfx.Block)(kind), kind.size))
		case mln_gfx.Buffer_Kind_Draw_Uniform:
			class = 'b'
			ty = fmt.tprintf("ConstantBuffer<%s>", declare_struct(out, &structs, (^mln_gfx.Block)(kind), kind.size))
		case mln_gfx.Buffer_Kind_Storage:
			if !indexed {
				fmt.sbprintf(out, "cbuffer Draw : register(b0, space%d) {{ uint ubo_index; }};\n", ROOT_CONSTANT_SPACE)
				indexed = true
			}
			class = 't'
			ty = fmt.tprintf("StructuredBuffer<%s>", declare_struct(out, &structs, kind.block, kind.stride))
		case mln_gfx.Vertex_Word:
			class = 't'
			switch kind {
			case .Uint:
				ty = "StructuredBuffer<uint>"
			case .Float:
				ty = "StructuredBuffer<float>"
			case .Float4:
				ty = "StructuredBuffer<float4>"
			}
		}
		fmt.sbprintf(out, "%s %s : register(%r%d, space%d);\n", ty, buffer.name, class, binding, u32(set))
	}
	return nil
}

// Declares `block` as an element of `stride` bytes, once, and returns the
// struct's name, in temp memory or the block's.
@(private = "file")
declare_struct :: proc(
	out: ^strings.Builder,
	structs: ^[dynamic]Declared_Struct,
	block: ^mln_gfx.Block,
	stride: int,
) -> string {
	// A program may bind the same block with different storage strides.
	name := stride == block.size ? block.name : fmt.tprintf("%s_%d", block.name, stride)
	for declared in structs {
		if declared == {block.name, stride} {
			return name
		}
	}
	append(structs, Declared_Struct{block.name, stride})
	fmt.sbprintf(out, "struct %s {{\n", name)
	for member in block.members {
		ty: string
		switch member_type in member.ty {
		case mln_gfx.Member_Type_Float:
			ty = "float"
		case mln_gfx.Member_Type_Int:
			ty = "int"
		case mln_gfx.Member_Type_Uint:
			ty = "uint"
		case mln_gfx.Member_Type_Vec2:
			ty = "float2"
		case mln_gfx.Member_Type_Vec3:
			ty = "float3"
		case mln_gfx.Member_Type_Vec4:
			ty = "float4"
		case mln_gfx.Member_Type_Uvec4:
			ty = "uint4"
		case mln_gfx.Member_Type_Mat4:
			ty = "column_major float4x4"
		case int:
			fmt.sbprintf(out, "    float4 %s[%d];\n", member.name, member_type)
			continue
		}
		fmt.sbprintf(out, "    %s %s;\n", ty, member.name)
	}
	// The stride of a StructuredBuffer is the size of its element type.
	// A union of per-draw blocks uses the largest member's stride.
	if stride > block.size {
		fmt.sbprintf(out, "    float4 mln_pad[%d];\n", (stride - block.size) / 16)
	}
	strings.write_string(out, "};\n")
	return name
}

@(private = "file")
declare_textures :: proc(out: ^strings.Builder, key: ^mln_gfx.Shader_Key, stage: mln_gfx.Stage) {
	space := u32(mln_gfx.Descriptor_Set_Type.Drawable_Image)
	indices, samplers, comparison_samplers: bool
	textures := mln_gfx.shader_key_textures(key)
	for slot, texture in mln_gfx.shader_key_textures_next(&textures) {
		if !mln_gfx.stage_reads(stage, texture.stages) {
			continue
		}
		compare := mln_gfx.program_texture_is_depth_compare(texture)
		ty := compare ? "float" : "float4"
		fmt.sbprintf(out, "Texture2D<%s> %s_texture : register(t%d, space%d);\n", ty, texture.name, u32(slot), space)
		if !mln_gfx.program_texture_sampled(texture) {
			continue
		}
		if !indices {
			fmt.sbprintf(
				out,
				"StructuredBuffer<uint> sampler_indices : register(t%d, space%d);\n",
				SAMPLER_INDEX_REGISTER,
				space,
			)
			indices = true
		}
		sampler, heap := "SamplerState", "samplers"
		register, declared := SAMPLER_HEAP_SPACE, &samplers
		if compare {
			sampler, heap = "SamplerComparisonState", "comparison_samplers"
			register, declared = COMPARISON_SAMPLER_HEAP_SPACE, &comparison_samplers
		}
		if !declared^ {
			fmt.sbprintf(out, "%s %s[%d] : register(s0, space%d);\n", sampler, heap, SAMPLER_HEAP_SIZE, register)
			declared^ = true
		}
		fmt.sbprintf(out, "#define %s_sampler %s[sampler_indices[%d]]\n", texture.name, heap, u32(slot))
	}
}

// Whether any vertex HLSL section references `first_vertex` or
// `first_instance` as a whole identifier outside comments.
@(private)
uses_draw_offsets :: proc(sections: []string) -> bool {
	for section in sections {
		if contains_draw_offset_ident(section) {
			return true
		}
	}
	return false
}

@(private = "file")
contains_draw_offset_ident :: proc(source: string) -> bool {
	rest := source
	for len(rest) > 0 {
		if strings.has_prefix(rest, "//") {
			end := strings.index_byte(rest, '\n')
			rest = end < 0 ? "" : rest[end:]
			continue
		}
		if strings.has_prefix(rest, "/*") {
			end := strings.index(rest[2:], "*/")
			rest = end < 0 ? "" : rest[2 + end + 2:]
			continue
		}
		switch rest[0] {
		case 'a' ..= 'z', 'A' ..= 'Z', '_':
			end := 1
			ident: for end < len(rest) {
				switch rest[end] {
				case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':
					end += 1
				case:
					break ident
				}
			}
			if rest[:end] == "first_vertex" || rest[:end] == "first_instance" {
				return true
			}
			rest = rest[end:]
		case:
			rest = rest[1:]
		}
	}
	return false
}

@(private = "file")
declare_inputs :: proc(out: ^strings.Builder, key: ^mln_gfx.Shader_Key, draw_offsets: bool) {
	if draw_offsets {
		fmt.sbprintf(
			out,
			"cbuffer DrawOffsets : register(b%d, space%d) {{ uint first_vertex; uint first_instance; }};\n",
			SPECIAL_CONSTANTS_REGISTER,
			ROOT_CONSTANT_SPACE,
		)
	}
	program := key.program
	any_input := false
	locations := mln_gfx.program_locations(program)
	for location, _, attribute in mln_gfx.program_locations_next(&locations) {
		if !mln_gfx.shader_key_reads(key, attribute) {
			continue
		}
		if !any_input {
			strings.write_string(out, "struct VertexInput {\n")
			any_input = true
		}
		ty := input_type(attribute.format, mln_gfx.program_is_property(program, attribute))
		fmt.sbprintf(out, "    %s a_%s : LOC%d;\n", ty, attribute.name, location)
	}
	if any_input {
		strings.write_string(out, "};\n")
	}
}

// The HLSL type that reads an attribute of `format`. A float paint property
// supplies two stops for interpolation.
@(private = "file")
input_type :: proc(format: mln_gfx.Attribute_Data_Type, property: bool) -> string {
	switch format {
	case .Float:
		return property ? "float2" : "float"
	case .Float2:
		return "float2"
	case .Float3:
		return "float3"
	case .Float4, .U_Byte4_Normalized:
		return "float4"
	case .Byte, .Short, .Int:
		return "int"
	case .Byte2, .Short2, .Int2:
		return "int2"
	case .Byte3, .Short3, .Int3:
		return "int3"
	case .Byte4, .Short4, .Int4:
		return "int4"
	case .U_Byte, .U_Short, .U_Int:
		return "uint"
	case .U_Byte2, .U_Short2, .U_Int2:
		return "uint2"
	case .U_Byte3, .U_Short3, .U_Int3:
		return "uint3"
	case .U_Byte4, .U_Short4, .U_Int4:
		return "uint4"
	}
	return "float"
}
