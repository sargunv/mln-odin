package mln_backends_vulkan

import "core:fmt"
import mln_gfx "mln:gfx"
import "mln:support"
import vk "vendor:vulkan"

// The descriptor set layouts of gfx's `Descriptor_Set_Type`s, the pipeline layout
// made of them, and the pools that the sets are allocated from.

// The most buffers a set has.
@(private)
MAX_BUFFER_BINDINGS :: 8
#assert(mln_gfx.GLOBAL_UNIFORM_COUNT <= MAX_BUFFER_BINDINGS)
#assert(mln_gfx.LAYER_STORAGE_COUNT + mln_gfx.LAYER_UNIFORM_COUNT <= MAX_BUFFER_BINDINGS)
#assert(mln_gfx.DRAWABLE_UNIFORM_COUNT + mln_gfx.DRAWABLE_VERTEX_COUNT <= MAX_BUFFER_BINDINGS)

// How many storage buffers the vertex stage of a pipeline reads at most with the
// bindings of vertex buffers, which a device's
// `maxPerStageDescriptorStorageBuffers` has to allow: the layer set's but its
// fragment-only one, and the vertex buffers.
@(private)
VERTEX_STAGE_STORAGE_BUFFERS :: mln_gfx.LAYER_STORAGE_COUNT - 1 + mln_gfx.DRAWABLE_VERTEX_COUNT

// The buffers of the sets of `type`: with `vertex_buffers`, the storage buffers
// that bind vertex buffers too (`Caps.binds_vertex_buffers`).
@(private)
@(require_results)
buffer_shape :: proc(type: mln_gfx.Descriptor_Set_Type, vertex_buffers: bool) -> mln_gfx.Buffer_Set_Shape {
	shape := mln_gfx.BUFFER_SET_SHAPES[type]
	if !vertex_buffers {
		shape.vertex = 0
	}
	return shape
}

// The stages that read the buffer at `binding` of a set of `type`: all but the
// fragment stage for a layer's vertex-only buffer and for a vertex buffer, and all
// but the vertex stage for a layer's fragment-only buffer.
@(private = "file")
buffer_stages :: proc(type: mln_gfx.Descriptor_Set_Type, binding: u32) -> vk.ShaderStageFlags {
	id, _ := mln_gfx.descriptor_set_type_buffer_id(type, binding)
	switch buffer in id {
	case mln_gfx.Vertices_Binding:
		return {.VERTEX}
	case mln_gfx.Block_Binding:
		if type == .Layer && buffer == mln_gfx.VERTEX_DRAW_ID {
			return {.VERTEX}
		} else if type == .Layer && buffer == mln_gfx.FRAGMENT_DRAW_ID {
			return {.FRAGMENT}
		}
	}
	return {.VERTEX, .FRAGMENT}
}

@(private)
Pool_Info :: struct {
	pool:           vk.DescriptorPool, // Owned by who destroys the `Descriptor_Pool_Growable`.
	remaining_sets: u32,
	// The sets given back, for the next allocations.
	unused_sets:    [dynamic]vk.DescriptorSet, // Owned; the sets are the pool's.
}

// The pools the sets of a type come from. Each new pool is `GROW_FACTOR` times the
// size of the last.
@(private)
Descriptor_Pool_Growable :: struct {
	max_sets:                    u32,
	descriptor_storage_per_set:  u32,
	descriptor_uniforms_per_set: u32,
	descriptor_textures_per_set: u32,
	pools:                       [dynamic]Pool_Info, // Owned.
	current_pool_index:          Maybe(int),
}

@(private = "file")
GROW_FACTOR :: f32(1.5)

// No pools yet: the first set makes the first, of `max_sets` sets. Returns memory
// from `allocator`; free it with `descriptor_pool_growable_destroy`.
@(private)
@(require_results)
descriptor_pool_growable_make :: proc(
	max_sets, storage_per_set, uniforms_per_set, textures_per_set: u32,
	allocator := context.allocator,
) -> Descriptor_Pool_Growable {
	return {
		max_sets = max_sets,
		descriptor_storage_per_set = storage_per_set,
		descriptor_uniforms_per_set = uniforms_per_set,
		descriptor_textures_per_set = textures_per_set,
		pools = make([dynamic]Pool_Info, allocator),
	}
}

// Frees the pools and their sets, which no command that hasn't finished uses.
@(private)
descriptor_pool_growable_destroy :: proc(self: ^Descriptor_Pool_Growable, device: ^Vulkan_Device) {
	for pool in self.pools {
		device.DestroyDescriptorPool(device.handle, pool.pool, nil)
		delete(pool.unused_sets)
	}
	delete(self.pools)
	self^ = {}
}

@(private = "file")
descriptor_pool_growable_add :: proc(
	self: ^Descriptor_Pool_Growable,
	device: ^Vulkan_Device,
) -> (
	index: int,
	ok: bool,
) {
	scale: f32 = 1
	for _ in self.pools {
		scale *= GROW_FACTOR
	}
	max_sets := support.saturating_cast(u32, f32(self.max_sets) * scale)
	sizes: [4]vk.DescriptorPoolSize
	size_count: u32
	for size in ([4]vk.DescriptorPoolSize{{.STORAGE_BUFFER, self.descriptor_storage_per_set}, {.UNIFORM_BUFFER, self.descriptor_uniforms_per_set}, {.SAMPLED_IMAGE, self.descriptor_textures_per_set}, {.SAMPLER, self.descriptor_textures_per_set}}) {
		if size.descriptorCount > 0 {
			sizes[size_count] = {size.type, max_sets * size.descriptorCount}
			size_count += 1
		}
	}
	info := vk.DescriptorPoolCreateInfo {
		sType         = .DESCRIPTOR_POOL_CREATE_INFO,
		maxSets       = max_sets,
		poolSizeCount = size_count,
		pPoolSizes    = &sizes[0],
	}
	pool: vk.DescriptorPool
	if device.CreateDescriptorPool(device.handle, &info, nil, &pool) != .SUCCESS {
		return 0, false
	}
	append(
		&self.pools,
		Pool_Info {
			pool = pool,
			remaining_sets = max_sets,
			unused_sets = make([dynamic]vk.DescriptorSet, self.pools.allocator),
		},
	)
	return len(self.pools) - 1, true
}

// A set with `layout`, and the index of the pool it is from, for
// `descriptor_pool_growable_give_back`. Not `ok` when the device refuses.
@(private)
@(require_results)
descriptor_pool_growable_allocate :: proc(
	self: ^Descriptor_Pool_Growable,
	device: ^Vulkan_Device,
	layout: vk.DescriptorSetLayout,
) -> (
	set: vk.DescriptorSet,
	pool_index: int,
	ok: bool,
) {
	current, has_current := self.current_pool_index.?
	if !has_current || (len(self.pools[current].unused_sets) == 0 && self.pools[current].remaining_sets == 0) {
		// A pool with sets given back, then one with room for more, then a new one.
		current = -1
		for pool, i in self.pools {
			if len(pool.unused_sets) > 0 {
				current = i
				break
			}
			if current < 0 && pool.remaining_sets > 0 {
				current = i
			}
		}
		if current < 0 {
			current = descriptor_pool_growable_add(self, device) or_return
		}
		self.current_pool_index = current
	}
	pool := &self.pools[current]
	if len(pool.unused_sets) > 0 {
		return pop(&pool.unused_sets), current, true
	}
	layout := layout
	info := vk.DescriptorSetAllocateInfo {
		sType              = .DESCRIPTOR_SET_ALLOCATE_INFO,
		descriptorPool     = pool.pool,
		descriptorSetCount = 1,
		pSetLayouts        = &layout,
	}
	if device.AllocateDescriptorSets(device.handle, &info, &set) != .SUCCESS {
		return 0, 0, false
	}
	pool.remaining_sets -= 1
	return set, current, true
}

// Takes back a set of `descriptor_pool_growable_allocate`, for the next one.
@(private)
descriptor_pool_growable_give_back :: proc(self: ^Descriptor_Pool_Growable, pool_index: int, set: vk.DescriptorSet) {
	if pool_index < len(self.pools) {
		append(&self.pools[pool_index].unused_sets, set)
	}
}

// The layout of the sets of `type`, with the bindings of vertex buffers if
// `vertex_buffers`. The caller destroys it. The error's text lives in temp memory.
@(private)
@(require_results)
descriptor_set_layout_create :: proc(
	device: ^Device,
	type: mln_gfx.Descriptor_Set_Type,
	vertex_buffers: bool,
) -> (
	layout: vk.DescriptorSetLayout,
	problem: Maybe(string),
) {
	BINDINGS :: max(MAX_BUFFER_BINDINGS, 2 * mln_gfx.MAX_TEXTURES)
	bindings: [BINDINGS]vk.DescriptorSetLayoutBinding
	count: u32
	if type == .Drawable_Image {
		for i in 0 ..< mln_gfx.MAX_TEXTURES {
			slot := mln_gfx.Texture_Slot(i)
			bindings[count] = {
				binding         = mln_gfx.image_texture_binding(slot),
				descriptorType  = .SAMPLED_IMAGE,
				descriptorCount = 1,
				stageFlags      = {.VERTEX, .FRAGMENT},
			}
			bindings[count + 1] = {
				binding         = mln_gfx.image_sampler_binding(slot),
				descriptorType  = .SAMPLER,
				descriptorCount = 1,
				stageFlags      = {.VERTEX, .FRAGMENT},
			}
			count += 2
		}
	} else {
		shape := buffer_shape(type, vertex_buffers)
		count = u32(mln_gfx.buffer_set_shape_len(shape))
		for binding in 0 ..< count {
			storage := mln_gfx.buffer_set_shape_is_storage(shape, int(binding))
			bindings[binding] = {
				binding         = binding,
				descriptorType  = .STORAGE_BUFFER if storage else .UNIFORM_BUFFER,
				descriptorCount = 1,
				stageFlags      = buffer_stages(type, binding),
			}
		}
	}
	info := vk.DescriptorSetLayoutCreateInfo {
		sType        = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
		bindingCount = count,
		pBindings    = &bindings[0],
	}
	vulkan := &device.shared.device
	if result := vulkan.CreateDescriptorSetLayout(vulkan.handle, &info, nil, &layout); result != .SUCCESS {
		return 0, fmt.tprintf("Failed to create a descriptor set layout: %s", result_string(result))
	}
	device_set_debug_name(device, .DESCRIPTOR_SET_LAYOUT, u64(layout), fmt.tprintf("%vDescriptorSetLayout", type))
	return layout, nil
}

// A pipeline layout of the sets `layouts` and `push_constant_size` bytes of push
// constants, at most the 128 that every device has, which both stages read. The
// caller destroys it. The error's text lives in temp memory.
@(private)
@(require_results)
pipeline_layout_create :: proc(
	device: ^Device,
	layouts: []vk.DescriptorSetLayout,
	push_constant_size: u32,
	name: string,
) -> (
	layout: vk.PipelineLayout,
	problem: Maybe(string),
) {
	push_constants := vk.PushConstantRange {
		stageFlags = {.VERTEX, .FRAGMENT},
		size       = push_constant_size,
	}
	info := vk.PipelineLayoutCreateInfo {
		sType                  = .PIPELINE_LAYOUT_CREATE_INFO,
		setLayoutCount         = u32(len(layouts)),
		pSetLayouts            = raw_data(layouts),
		pushConstantRangeCount = 1,
		pPushConstantRanges    = &push_constants,
	}
	vulkan := &device.shared.device
	if result := vulkan.CreatePipelineLayout(vulkan.handle, &info, nil, &layout); result != .SUCCESS {
		return 0, fmt.tprintf("Failed to create a pipeline layout: %s", result_string(result))
	}
	device_set_debug_name(device, .PIPELINE_LAYOUT, u64(layout), name)
	return layout, nil
}
