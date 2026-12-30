package mln_gfx

import "core:fmt"

// The descriptor sets that the Vulkan and D3D12 backends bind a program's
// resources in, whose set and binding numbers its GLSL has too.
//
// A layer's storage buffer and its uniform block can have the same id in
// different programs. Each has a binding of its own, as the layout fixes the
// type of a binding's descriptor.

// A descriptor set of a pipeline's layout. Its number is the set's index in
// Vulkan and its register space in D3D12.
Descriptor_Set_Type :: enum u8 {
	Global,
	Layer,
	Drawable_Uniform,
	Drawable_Image,
}

// The id of the buffer at `binding` of the set, if there is one.
@(require_results)
descriptor_set_type_buffer_id :: proc(self: Descriptor_Set_Type, binding: u32) -> (id: Buffer_Binding, ok: bool) {
	switch self {
	case .Global:
		return buffer_range_buffer(GLOBAL_UNIFORMS, int(binding))
	case .Layer:
		id, ok = buffer_range_buffer(LAYER_STORAGE, int(binding))
		if !ok {
			id, ok = buffer_range_buffer(LAYER_UNIFORMS, int(binding))
		}
		return
	case .Drawable_Uniform:
		id, ok = buffer_range_buffer(DRAW_UNIFORMS, int(binding))
		if !ok {
			id, ok = buffer_range_buffer(VERTICES, int(binding))
		}
		return
	case .Drawable_Image:
	}
	return {}, false
}

// The buffers of a type's sets; none for the image set.
@(rodata)
BUFFER_SET_SHAPES := [Descriptor_Set_Type]Buffer_Set_Shape {
	.Global = {uniform = GLOBAL_UNIFORM_COUNT},
	.Layer = {storage = LAYER_STORAGE_COUNT, uniform = LAYER_UNIFORM_COUNT},
	.Drawable_Uniform = {uniform = DRAWABLE_UNIFORM_COUNT, vertex = DRAWABLE_VERTEX_COUNT},
	.Drawable_Image = {},
}

// The descriptors of a buffer set: `storage` storage buffers from binding 0,
// then `uniform` uniform buffers, then `vertex` storage buffers that bind
// vertex buffers.
Buffer_Set_Shape :: struct {
	storage: int,
	uniform: int,
	vertex:  int,
}

// How many bindings the set has.
@(require_results)
buffer_set_shape_len :: proc(self: Buffer_Set_Shape) -> int {
	return self.storage + self.uniform + self.vertex
}

// Whether `binding` is a storage buffer's, rather than a uniform buffer's.
@(require_results)
buffer_set_shape_is_storage :: proc(self: Buffer_Set_Shape, binding: int) -> bool {
	return binding < self.storage || binding >= self.storage + self.uniform
}

// The uniform buffers of the global set, bound at their ids: the paint
// parameters and the global index.
GLOBAL_UNIFORM_COUNT :: int(GLOBAL_INDEX_ID) + 1

// The storage buffers of the layer set: the bindings from 0 (`layerSSBOStartId`
// in the GLSL), for the ids from `VERTEX_DRAW_ID` up to that of the storage
// buffer that both stages read.
LAYER_STORAGE_COUNT :: int(FIRST_UNIFORM_ID) + 1 - int(VERTEX_DRAW_ID)
// The uniform buffers of the layer set: the bindings from
// `LAYER_STORAGE_COUNT` (`layerUBOStartId` in the GLSL).
LAYER_UNIFORM_COUNT :: BUFFER_IDS - int(FIRST_UNIFORM_ID)

// The uniform buffers of the drawable set: the bindings from 0
// (`drawableUBOStartId` in the GLSL).
DRAWABLE_UNIFORM_COUNT :: BUFFER_IDS - int(VERTEX_DRAW_ID)

// The vertex buffers of the drawable set, which the shaders read as storage
// buffers: the bindings after its uniform buffers, for the ids from
// `FIRST_VERTICES_ID`.
DRAWABLE_VERTEX_COUNT :: VERTICES_SLOTS

// The number of texture slots in the image set.
IMAGE_TEXTURE_COUNT :: MAX_TEXTURES
// The binding of the image set's first sampler. The first three textures bind
// from 0 and their samplers after them, as compiled plugin shaders have them.
// Each further texture and its sampler follow those six bindings as a pair.
IMAGE_SAMPLER_START :: 3

// A contiguous run of buffer ids with the same type of descriptor.
@(private = "file")
Buffer_Range :: struct {
	first_id:      int,
	first_binding: int,
	count:         int,
}

@(private = "file")
buffer_range_binding :: proc(self: Buffer_Range, id: Buffer_Binding) -> (binding: u32, ok: bool) {
	offset := buffer_binding_index(id) - self.first_id
	if offset < 0 || offset >= self.count {
		return 0, false
	}
	return u32(self.first_binding + offset), true
}

@(private = "file")
buffer_range_buffer :: proc(self: Buffer_Range, binding: int) -> (id: Buffer_Binding, ok: bool) {
	offset := binding - self.first_binding
	if offset < 0 || offset >= self.count {
		return {}, false
	}
	return buffer_binding_make(self.first_id + offset)
}

@(private = "file")
GLOBAL_UNIFORMS :: Buffer_Range{0, 0, GLOBAL_UNIFORM_COUNT}
@(private = "file")
LAYER_STORAGE :: Buffer_Range{int(VERTEX_DRAW_ID), 0, LAYER_STORAGE_COUNT}
@(private = "file")
LAYER_UNIFORMS :: Buffer_Range{int(FIRST_UNIFORM_ID), LAYER_STORAGE_COUNT, LAYER_UNIFORM_COUNT}
@(private = "file")
DRAW_UNIFORMS :: Buffer_Range{int(VERTEX_DRAW_ID), 0, DRAWABLE_UNIFORM_COUNT}
@(private = "file")
VERTICES :: Buffer_Range{int(FIRST_VERTICES_ID), DRAWABLE_UNIFORM_COUNT, DRAWABLE_VERTEX_COUNT}

// The set and binding of a program's buffer, if its id is valid for its kind.
@(require_results)
buffer_binding :: proc(buffer: Program_Buffer) -> (set: Descriptor_Set_Type, binding: u32, ok: bool) {
	range: Buffer_Range
	switch _ in buffer.kind {
	case Buffer_Kind_Uniform:
		if buffer_binding_index(buffer.id) < GLOBAL_UNIFORM_COUNT {
			set, range = .Global, GLOBAL_UNIFORMS
		} else {
			set, range = .Layer, LAYER_UNIFORMS
		}
	case Buffer_Kind_Storage:
		set, range = .Layer, LAYER_STORAGE
	case Buffer_Kind_Draw_Uniform:
		set, range = .Drawable_Uniform, DRAW_UNIFORMS
	case Vertex_Word:
		set, range = .Drawable_Uniform, VERTICES
	}
	binding, ok = buffer_range_binding(range, buffer.id)
	return
}

// The binding in the image set of the program's texture at `slot`.
@(require_results)
image_texture_binding :: proc(slot: Texture_Slot) -> u32 {
	return u32(slot) if slot < IMAGE_SAMPLER_START else 2 * u32(slot)
}

// The binding in the image set of the sampler of the program's texture at
// `slot`.
@(require_results)
image_sampler_binding :: proc(slot: Texture_Slot) -> u32 {
	return IMAGE_SAMPLER_START + u32(slot) if slot < IMAGE_SAMPLER_START else 2 * u32(slot) + 1
}

// The size of the push constants of the general pipeline layout: the draw's
// index into its layer's storage buffers (`int ubo_index`).
UBO_INDEX_PUSH_CONSTANT_SIZE :: size_of(u32)

// What a binding of the descriptor sets names.
Resource :: union #no_nil {
	// A buffer, by its id.
	Buffer_Binding,
	// A texture, by its slot.
	Resource_Texture,
	// The sampler of the texture at the slot.
	Resource_Sampler,
}
Resource_Texture :: distinct Texture_Slot
Resource_Sampler :: distinct Texture_Slot

// The type and the resource of `binding` in the set of index `set`, as
// `buffer_binding`, `image_texture_binding` and `image_sampler_binding` place
// them. Not `ok` for an unknown set or a binding past those of its set.
@(require_results)
resource_at :: proc(set, binding: u32) -> (type: Descriptor_Set_Type, resource: Resource, ok: bool) {
	if set >= len(Descriptor_Set_Type) {
		return
	}
	type = Descriptor_Set_Type(set)
	if type != .Drawable_Image {
		id := descriptor_set_type_buffer_id(type, binding) or_return
		return type, id, true
	}
	for i in 0 ..< MAX_TEXTURES {
		slot := Texture_Slot(i)
		if image_texture_binding(slot) == binding {
			return type, Resource_Texture(slot), true
		} else if image_sampler_binding(slot) == binding {
			return type, Resource_Sampler(slot), true
		}
	}
	return {}, {}, false
}

// `resource_at`, failing with `Gpu_Error_Invalid` for a binding that no set has
// and for a texture that `program` doesn't declare. The error's text lives in
// temp memory.
@(require_results)
resource_for :: proc(
	program: ^Program,
	set, binding: u32,
) -> (
	type: Descriptor_Set_Type,
	resource: Resource,
	err: Gpu_Error,
) {
	ok: bool
	type, resource, ok = resource_at(set, binding)
	if !ok {
		message := fmt.tprintf("%s: no binding %d in descriptor set %d", program.name, binding, set)
		return {}, {}, Gpu_Error_Invalid(message)
	}
	slot: int
	switch r in resource {
	case Buffer_Binding:
		return
	case Resource_Texture:
		slot = int(r)
	case Resource_Sampler:
		slot = int(r)
	}
	if slot >= len(program.textures) || program_texture_is_unused(&program.textures[slot]) {
		message := fmt.tprintf("%s: no texture at slot %d of set %d", program.name, slot, set)
		return {}, {}, Gpu_Error_Invalid(message)
	}
	return
}
