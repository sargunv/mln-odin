package mln_engine

import "core:mem"
import "core:slice"

import mln_gfx "mln:gfx"

// Uniform and storage buffers by id, which their array owns: the owner of the
// array drops the bindings made of a buffer that it replaces. Make it with
// `uniform_buffer_array_make`; free it with `uniform_buffer_array_destroy`.
@(private)
Uniform_Buffer_Array :: struct {
	buffers:             [mln_gfx.BUFFER_IDS]Maybe(Buffer), // Owned.
	// Last bytes written to each uniform (non-storage) slot, so unchanged
	// per-layer uniform blocks skip redundant GPU writes on moving frames.
	uniform_bytes:       [dynamic]Uniform_Buffer_Array_Uniform_Byte, // Owned.
	// Failure epoch that `uniform_bytes` is valid for.
	write_failure_epoch: u64,
	epoch:               u64,
}

// A slot, and the bytes last written to it.
@(private)
Uniform_Buffer_Array_Uniform_Byte :: struct {
	binding: mln_gfx.Block_Binding,
	bytes:   [dynamic]u8, // Owned.
}

// Destroys the buffers, in id order, and frees the bytes.
@(private)
uniform_buffer_array_destroy :: proc(self: ^Uniform_Buffer_Array) {
	for &slot in self.buffers {
		if buffer, ok := &slot.?; ok {
			buffer_destroy(buffer)
		}
	}
	for written in self.uniform_bytes {
		delete(written.bytes)
	}
	delete(self.uniform_bytes)
	self^ = {}
}

// An array without buffers, which keeps the bytes it wrote in memory from
// `allocator`. Free it with `uniform_buffer_array_destroy`.
@(private, require_results)
uniform_buffer_array_make :: proc(allocator := context.allocator) -> Uniform_Buffer_Array {
	return {uniform_bytes = make([dynamic]Uniform_Buffer_Array_Uniform_Byte, allocator)}
}

// The buffer `id`, or nil if the array has none. Borrowed: valid until a write
// replaces it.
@(private, require_results)
uniform_buffer_array_get :: proc(self: ^Uniform_Buffer_Array, id: mln_gfx.Block_Binding) -> ^Buffer {
	buffer, ok := &self.buffers[id].?
	return buffer if ok else nil
}

// Writes `data`, plain data, to the uniform buffer `id`, first making one if
// there is none or `data` doesn't fit in it. Returns whether it replaced one,
// whose bindings the array's owner then drops.
@(private, require_results)
uniform_buffer_array_write_pod :: proc(
	self: ^Uniform_Buffer_Array,
	gpu: ^mln_gfx.Gpu,
	id: mln_gfx.Block_Binding,
	data: ^$T,
	device: ^Resources_Device,
) -> bool {
	return uniform_buffer_array_write(self, gpu, id, mem.ptr_to_bytes(data), false, device)
}

// Writes `data`, the bytes of a block, to the uniform buffer `id`, as
// `uniform_buffer_array_write_pod` does.
@(private, require_results)
uniform_buffer_array_write_uniform :: proc(
	self: ^Uniform_Buffer_Array,
	gpu: ^mln_gfx.Gpu,
	id: mln_gfx.Block_Binding,
	data: []u8,
	device: ^Resources_Device,
) -> bool {
	return uniform_buffer_array_write(self, gpu, id, data, false, device)
}

// Writes `data` to the storage buffer `id`, as
// `uniform_buffer_array_write_pod` does.
@(private)
uniform_buffer_array_write_storage :: proc(
	self: ^Uniform_Buffer_Array,
	gpu: ^mln_gfx.Gpu,
	id: mln_gfx.Block_Binding,
	data: []u8,
	device: ^Resources_Device,
) -> bool {
	return uniform_buffer_array_write(self, gpu, id, data, true, device)
}

// The id of the buffer in `slot`, if it has one.
@(private = "file", require_results)
slot_id :: proc(slot: ^Maybe(Buffer)) -> (id: mln_gfx.Buffer_Id, ok: bool) {
	buffer := (&slot.?) or_return
	return buffer.id, true
}

@(private = "file")
uniform_buffer_array_write :: proc(
	self: ^Uniform_Buffer_Array,
	gpu: ^mln_gfx.Gpu,
	id: mln_gfx.Block_Binding,
	data: []u8,
	storage: bool,
	device: ^Resources_Device,
) -> bool {
	if !storage {
		failure_epoch := device.write_failure_epoch
		if self.write_failure_epoch != failure_epoch {
			for written in self.uniform_bytes {
				delete(written.bytes)
			}
			clear(&self.uniform_bytes)
			self.write_failure_epoch = failure_epoch
		}
		buffer := uniform_buffer_array_get(self, id)
		if buffer != nil && buffer.usage == .Uniform && buffer.size >= len(data) {
			for written in self.uniform_bytes {
				if written.binding == id && slice.equal(written.bytes[:], data) {
					return false
				}
			}
		}
	}
	slot := &self.buffers[id]
	before, had := slot_id(slot)
	replaced := resources_device_write_uniforms(device, gpu, slot, data, storage)
	after, has := slot_id(slot)
	if has != had || after != before {
		self.epoch = resources_device_next_uniform_epoch(device)
	}
	if !storage && !resources_device_failed(device) && has {
		for &written in self.uniform_bytes {
			if written.binding == id {
				clear(&written.bytes)
				append(&written.bytes, ..data)
				return replaced
			}
		}
		append(
			&self.uniform_bytes,
			Uniform_Buffer_Array_Uniform_Byte{id, slice.clone_to_dynamic(data, self.uniform_bytes.allocator)},
		)
	} else {
		for written, i in self.uniform_bytes {
			if written.binding == id {
				delete(written.bytes)
				ordered_remove(&self.uniform_bytes, i)
				break // A slot has one entry.
			}
		}
	}
	return replaced
}
