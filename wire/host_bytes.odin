package mln_wire

import "core:slice"
import web "mln:sys/web"

// Bytes that stay in a JavaScript `Uint8Array`, outside a WebAssembly module's memory.
//
// A tile worker's reply reaches the map's module as such arrays (payload.odin). The
// vertices and indices among them can go from there to the GPU
// (`GPUQueue.writeBuffer`) without a copy in the module's memory, and an encoded image
// to the browser's decoder; a reader that needs the bytes themselves copies them
// (`host_bytes_to_list`). The arrays that a module sends start out so too, copied out
// of its memory once (`host_bytes_from_slice`).
//
// Nothing changes the bytes of such an array. Only a browser's module has any.
//
// Free it with `host_bytes_destroy`.
Host_Bytes :: struct {
	array: web.Object, // Owned.
	len:   int,
}

// Takes ownership of `array`, a `Uint8Array`.
@(require_results)
host_bytes_make :: proc(array: web.Object) -> Host_Bytes {
	return {array = array, len = web.bytes_size(array)}
}

// A copy of `bytes_` in a new array, which can be transferred.
@(require_results)
host_bytes_from_slice :: proc(bytes_: []u8) -> Host_Bytes {
	return {array = web.bytes_make(bytes_), len = len(bytes_)}
}

// The same array.
@(require_results)
host_bytes_clone :: proc(self: ^Host_Bytes) -> Host_Bytes {
	return {array = web.object_clone(self.array), len = self.len}
}

host_bytes_destroy :: proc(self: ^Host_Bytes) {
	web.object_destroy(&self.array)
	self^ = {}
}

// A copy of the bytes, a whole number of the plain values `T`. Returns memory from
// `allocator`.
@(require_results)
host_bytes_to_list :: proc(self: ^Host_Bytes, $T: typeid, allocator := context.allocator) -> [dynamic]T {
	values := make([dynamic]T, self.len / size_of(T), allocator)
	if len(values) > 0 {
		web.bytes_copy(self.array, 0, slice.to_bytes(values[:]))
	}
	return values
}

@(require_results)
host_bytes_equal :: proc(a, b: ^Host_Bytes) -> bool {
	if a.len != b.len {
		return false
	}
	if web.object_equal(a.array, b.array) {
		return true
	}
	return slice.equal(
		host_bytes_to_list(a, u8, context.temp_allocator)[:],
		host_bytes_to_list(b, u8, context.temp_allocator)[:],
	)
}
