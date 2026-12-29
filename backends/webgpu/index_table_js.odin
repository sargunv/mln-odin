package mln_backends_webgpu

// The index of each draw as a uniform, `globalIndex`, on a device that takes no
// immediate data: a buffer with an entry for each index, which a draw binds at
// its entry's offset.

import "core:math"
import "core:slice"

import mln_gfx "mln:gfx"
import "mln:support"
import web "mln:sys/web"

// The bytes of an entry: a `u32`, and WGSL's padding to a `vec3<u32>` after it.
@(private = "file")
ENTRY_SIZE :: 32

// How many entries the first buffer has.
@(private = "file")
INITIAL_CAPACITY :: 256

// The kind of its one layout entry, after those of `mln_gfx.Webgpu_Binding_Kind`.
@(private = "file")
DYNAMIC_INDEX_KIND :: len(mln_gfx.Webgpu_Binding_Kind)

// Make one with `index_table_make`; free it with `index_table_destroy`.
@(private)
Index_Table :: struct {
	// How many entries the device's largest buffer has.
	limit:      u32,
	layout:     Object, // Owned.
	// The bytes from one entry to the next, a multiple of WebGPU's alignment of a
	// dynamic offset.
	stride:     u32,
	// The buffer and its bind group, of `capacity` entries; the zero objects
	// before the first `index_table_reserve`.
	buffer:     Object, // Owned.
	bind_group: Object, // Owned.
	capacity:   u32,
}

@(private, require_results)
index_table_make :: proc(device: ^Device) -> Index_Table {
	info := &device.shared.info
	entry := [3]u32{u32(mln_gfx.GLOBAL_INDEX_ID), transmute(u32)Shader_Stages{.Vertex, .Fragment}, DYNAMIC_INDEX_KIND}
	stride := support.next_multiple_of(u32(ENTRY_SIZE), info.min_uniform_buffer_offset_alignment)
	return {
		layout = bind_group_layout_create(info.device, raw_data(entry[:]), len(entry)),
		stride = stride,
		limit = info.max_buffer_size / stride,
	}
}

@(private)
index_table_destroy :: proc(self: ^Index_Table) {
	web.object_destroy(&self.bind_group)
	object_destroy_resource(self.buffer)
	web.object_destroy(&self.layout)
	self^ = {}
}

// Whether a buffer of the device can have the entry of `index`.
@(private, require_results)
index_table_supports :: proc(self: ^Index_Table, index: u32) -> bool {
	return index < self.limit
}

@(private, require_results)
index_table_contains :: proc(self: ^Index_Table, index: u32) -> bool {
	return index < self.capacity
}

// Grows the table to have the entry of `index`, which `index_table_supports`.
// The buffer it replaces goes to `deferred`, since commands before may still
// read it, until their submission.
@(private)
index_table_reserve :: proc(self: ^Index_Table, device: ^Device, index: u32, deferred: ^[dynamic]Object) {
	capacity := min(max(u32(math.next_power_of_two(int(index) + 1)), INITIAL_CAPACITY), self.limit)
	contents := make([]u32, int(capacity) * int(self.stride / 4), context.temp_allocator)
	for i in 0 ..< capacity {
		contents[int(i) * int(self.stride / 4)] = i
	}
	bytes := slice.to_bytes(contents)
	buffer := buffer_create(device_object(device), f64(len(bytes)), {.Uniform, .Copy_Dst})
	buffer_write(device_queue(device), buffer, 0, raw_data(bytes), i32(len(bytes)))
	entry := [BIND_GROUP_WORDS]u32{u32(mln_gfx.GLOBAL_INDEX_ID), 0, u32(buffer), 0, ENTRY_SIZE}
	web.object_destroy(&self.bind_group)
	if self.buffer != {} {
		append(deferred, self.buffer)
	}
	self.bind_group = bind_group_create(device_object(device), self.layout, raw_data(entry[:]), len(entry))
	self.buffer = buffer
	self.capacity = capacity
}
