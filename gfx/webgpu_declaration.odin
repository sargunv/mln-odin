package mln_gfx

// A variant's WGSL declarations, written from its program: the structs of
// the blocks it reads, its vertex input, and the variables of its buffers,
// textures and samplers. Its bind group layouts follow from the same bindings.

import "core:fmt"
import "core:slice"
import "core:strings"

// The group of the buffers, each at the binding of its id.
WEBGPU_BUFFER_GROUP :: 0
// The group of the textures: of the texture at slot `s`, its sampler at
// binding `2s` and the texture at `2s + 1`.
WEBGPU_TEXTURE_GROUP :: 1

// A slot's sampler and texture bindings, even where the sampler is omitted.
@(require_results)
webgpu_texture_bindings :: proc(slot: Texture_Slot) -> (sampler: u32, texture: u32) {
	sampler = 2 * u32(slot)
	return sampler, sampler + 1
}

// The struct of the draw's index, `globalIndex`, a `u32` padded to the size of
// an index table's entry.
@(private = "file")
GLOBAL_INDEX_STRUCT :: "struct GlobalIndexUBO {\n    value: u32,\n    pad0: vec3<u32>,\n};\n"

// How a draw supplies its element index to the shader's storage buffers.
Webgpu_Draw_Index :: union {
	// It has none: nil.
	Webgpu_Draw_Index_Immediate,
	// A dynamic uniform in the bind group of this number, after the buffers and
	// textures.
	Webgpu_Draw_Index_Uniform,
}
Webgpu_Draw_Index_Immediate :: struct {}
Webgpu_Draw_Index_Uniform :: distinct u32

// What a variant of a program declares: the WGSL of its stages'
// declarations, and the bindings its layouts have.
Webgpu_Declaration :: struct {
	// The structs and the variables, which both stages declare.
	declarations: string, // Owned.
	// The vertex stage's input, `VertexInput`; empty for a program
	// without attributes.
	vertex_input: string, // Owned.
	// One entry per logical buffer or texture, buffers first.
	reads:        []Shader_Binding, // Owned.
	buffers:      []Webgpu_Layout_Entry, // Owned.
	textures:     []Webgpu_Layout_Entry, // Owned.
	index:        Webgpu_Draw_Index,
}

// Frees what `webgpu_declaration_make` made in `allocator`.
webgpu_declaration_destroy :: proc(self: ^Webgpu_Declaration, allocator := context.allocator) {
	delete(self.declarations, allocator)
	delete(self.vertex_input, allocator)
	delete(self.reads, allocator)
	delete(self.buffers, allocator)
	delete(self.textures, allocator)
	self^ = {}
}

// The declaration of the variant of `key`.
//
// A variant reads each of the program's buffers, textures and attributes that
// its `Variants` include, and of an attribute of a property, only where it
// reads the property per vertex, without its `HAS_UNIFORM_u_<name>`. It reads
// the paint parameters where the program does, its projection as the program's
// `projection` says, and `globalIndex` where it reads a storage buffer: as
// immediate data with `immediates`. Fails where a block's struct would differ
// between two of its buffers.
//
// Returns memory from `allocator`; free it with `webgpu_declaration_destroy`.
// The error's text lives in temp memory.
webgpu_declaration_make :: proc(
	key: ^Shader_Key,
	immediates: bool,
	allocator := context.allocator,
) -> (
	declaration: Webgpu_Declaration,
	err: Gpu_Error,
) {
	program := key.program
	structs := webgpu_structs_make(context.temp_allocator)
	webgpu_structs_add(&structs, &global_paint_params_ubo_block) or_return
	// The prelude's functions take a projection.
	webgpu_structs_add(&structs, &projection_ubo_block) or_return
	variables := strings.builder_make(context.temp_allocator)
	reads := make([dynamic]Shader_Binding, context.temp_allocator)
	buffers := make([dynamic]Webgpu_Layout_Entry, context.temp_allocator)
	textures := make([dynamic]Webgpu_Layout_Entry, context.temp_allocator)
	indexed := false
	buffers_ := shader_key_buffers(key)
	for buffer in shader_key_buffers_next(&buffers_) {
		buffer := buffer
		kind: Webgpu_Binding_Kind
		space, ty: string
		switch b in buffer.kind {
		case Buffer_Kind_Uniform:
			webgpu_structs_add(&structs, (^Block)(b)) or_return
			kind, space, ty = .Uniform, "uniform", b.name
		case Buffer_Kind_Draw_Uniform:
			webgpu_structs_add(&structs, (^Block)(b)) or_return
			kind, space, ty = .Uniform, "uniform", b.name
		case Buffer_Kind_Storage:
			indexed = true
			webgpu_structs_add(&structs, b.block, b.stride) or_return
			kind, space, ty = .Storage, "storage, read", fmt.tprintf("array<%s>", b.block.name)
		case Vertex_Word:
			words := [Vertex_Word]string {
				.Uint   = "array<u32>",
				.Float  = "array<f32>",
				.Float4 = "array<vec4<f32>>",
			}
			kind, space, ty = .Storage, "storage, read", words[b]
		}
		binding := u32(buffer_binding_index(buffer.id))
		fmt.sbprintf(
			&variables,
			"@group(%d) @binding(%d) var<%s> %s: %s;\n",
			WEBGPU_BUFFER_GROUP,
			binding,
			space,
			buffer.name,
			ty,
		)
		append(&reads, Shader_Binding_Buffer{id = buffer.id, min_size = u64(program_buffer_min_size(&buffer))})
		append(&buffers, Webgpu_Layout_Entry{binding, buffer.stages, kind})
	}
	textures_ := shader_key_textures(key)
	for slot, texture in shader_key_textures_next(&textures_) {
		sampler, binding := webgpu_texture_bindings(slot)
		depth_compare := program_texture_is_depth_compare(texture)
		append(&reads, Shader_Binding_Texture{slot = slot, depth_compare = depth_compare})
		if program_texture_sampled(texture) {
			kind: Webgpu_Binding_Kind
			switch texture.read {
			case .Filtered, .Texels:
				kind = .Filtering
			case .Unfiltered:
				kind = .Non_Filtering
			case .Depth_Compare:
				kind = .Comparison
			}
			fmt.sbprintf(
				&variables,
				"@group(%d) @binding(%d) var %s_sampler: %s;\n",
				WEBGPU_TEXTURE_GROUP,
				sampler,
				texture.name,
				"sampler_comparison" if depth_compare else "sampler",
			)
			append(&textures, Webgpu_Layout_Entry{sampler, texture.stages, kind})
		}
		ty, kind := "texture_2d<f32>", Webgpu_Binding_Kind.Unfilterable_Float
		if depth_compare {
			ty, kind = "texture_depth_2d", .Depth
		} else if program_texture_filterable(texture) {
			kind = .Float
		}
		fmt.sbprintf(
			&variables,
			"@group(%d) @binding(%d) var %s: %s;\n",
			WEBGPU_TEXTURE_GROUP,
			binding,
			texture.name,
			ty,
		)
		append(&textures, Webgpu_Layout_Entry{binding, texture.stages, kind})
	}
	index: Webgpu_Draw_Index
	if indexed && immediates {
		strings.write_string(
			&variables,
			"struct GlobalIndexUBO { value: u32, };\nvar<immediate> globalIndex: GlobalIndexUBO;\n",
		)
		index = Webgpu_Draw_Index_Immediate{}
	} else if indexed {
		group := u32(WEBGPU_TEXTURE_GROUP) if len(textures) == 0 else WEBGPU_TEXTURE_GROUP + 1
		fmt.sbprintf(
			&variables,
			"@group(%d) @binding(%d) var<uniform> globalIndex: GlobalIndexUBO;\n",
			group,
			int(GLOBAL_INDEX_ID),
		)
		index = Webgpu_Draw_Index_Uniform(group)
		strings.write_string(&structs.text, GLOBAL_INDEX_STRUCT)
	}

	vertex_input := strings.builder_make(context.temp_allocator)
	locations := program_locations(program)
	for location, _, attribute in program_locations_next(&locations) {
		if !shader_key_reads(key, attribute) {
			continue
		}
		if strings.builder_len(vertex_input) == 0 {
			strings.write_string(&vertex_input, "struct VertexInput {\n")
		}
		ty := input_type(attribute, program_is_property(program, attribute))
		fmt.sbprintf(&vertex_input, "    @location(%d) %s: %s,\n", location, attribute.name, ty)
	}
	if strings.builder_len(vertex_input) != 0 {
		strings.write_string(&vertex_input, "};\n")
	}

	return Webgpu_Declaration {
			declarations = strings.concatenate(
				{strings.to_string(structs.text), strings.to_string(variables)},
				allocator,
			),
			vertex_input = strings.clone(strings.to_string(vertex_input), allocator),
			reads = slice.clone(reads[:], allocator),
			buffers = slice.clone(buffers[:], allocator),
			textures = slice.clone(textures[:], allocator),
			index = index,
		},
		nil
}

// One binding of a WebGPU bind group layout.
Webgpu_Layout_Entry :: struct {
	binding:    u32,
	visibility: Stages,
	kind:       Webgpu_Binding_Kind,
}

// What a binding holds: a buffer, a sampler of a kind, or a texture by the type
// of its samples.
Webgpu_Binding_Kind :: enum {
	Uniform,
	Storage,
	Filtering,
	Non_Filtering,
	Comparison,
	Depth,
	Float,
	Unfilterable_Float,
}

// The WGSL type that the vertex stage reads `attribute` as: of its
// format, but a property's float values as a pair, to mix by zoom.
@(private = "file")
input_type :: proc(attribute: ^Attribute, property: bool) -> string {
	switch attribute.format {
	case .Byte, .Short, .Int:
		return "i32"
	case .Byte2, .Short2, .Int2:
		return "vec2<i32>"
	case .Byte3, .Short3, .Int3:
		return "vec3<i32>"
	case .Byte4, .Short4, .Int4:
		return "vec4<i32>"
	case .U_Byte, .U_Short, .U_Int:
		return "u32"
	case .U_Byte2, .U_Short2, .U_Int2:
		return "vec2<u32>"
	case .U_Byte3, .U_Short3, .U_Int3:
		return "vec3<u32>"
	case .U_Byte4, .U_Short4, .U_Int4:
		return "vec4<u32>"
	case .Float:
		return "vec2<f32>" if property else "f32"
	case .Float2:
		return "vec2<f32>"
	case .Float3:
		return "vec3<f32>"
	case .Float4, .U_Byte4_Normalized:
		return "vec4<f32>"
	}
	return "f32"
}

// The structs of the blocks a variant reads, each once. A zero value has none
// and takes its memory from `context.allocator`.
@(private)
Webgpu_Structs :: struct {
	// Each block's name and size in WGSL.
	written: [dynamic]Webgpu_Struct_Written,
	text:    strings.Builder,
}

@(private)
Webgpu_Struct_Written :: struct {
	name: string, // Borrowed: static.
	size: int,
}

@(private)
webgpu_structs_make :: proc(allocator := context.allocator) -> Webgpu_Structs {
	return Webgpu_Structs {
		written = make([dynamic]Webgpu_Struct_Written, allocator),
		text = strings.builder_make(allocator),
	}
}

// Adds the struct of `block`, the element of an array `stride` bytes
// apart if `stride` is given: one larger than the block ends in
// padding, its last member's `@size`. Fails if the struct is written
// already with another size.
@(private)
webgpu_structs_add :: proc(self: ^Webgpu_Structs, block: ^Block, stride: Maybe(int) = nil) -> Gpu_Error {
	size := stride.? or_else block.size
	for written in self.written {
		if written.name != block.name {
			continue
		}
		if written.size == size {
			return nil
		}
		return Gpu_Error_Invalid(fmt.tprintf("%s is read with strides of %d and %d", block.name, written.size, size))
	}
	append(&self.written, Webgpu_Struct_Written{block.name, size})
	fmt.sbprintf(&self.text, "struct %s {{\n", block.name)
	padding := size - block.size
	for member, index in block.members {
		ty: string
		switch type in member.ty {
		case Member_Type_Float:
			ty = "f32"
		case Member_Type_Int:
			ty = "i32"
		case Member_Type_Uint:
			ty = "u32"
		case Member_Type_Vec2:
			ty = "vec2<f32>"
		case Member_Type_Vec3:
			ty = "vec3<f32>"
		case Member_Type_Vec4:
			ty = "vec4<f32>"
		case Member_Type_Uvec4:
			ty = "vec4<u32>"
		case Member_Type_Mat4:
			ty = "mat4x4<f32>"
		case int:
			ty = fmt.tprintf("array<vec4<f32>, %d>", type)
		}
		if index + 1 == len(block.members) && padding > 0 {
			member_size := block.size - member.offset
			fmt.sbprintf(&self.text, "    @size(%d) %s: %s,\n", member_size + padding, member.name, ty)
		} else {
			fmt.sbprintf(&self.text, "    %s: %s,\n", member.name, ty)
		}
	}
	strings.write_string(&self.text, "};\n")
	return nil
}
