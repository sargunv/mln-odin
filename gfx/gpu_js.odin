package mln_gfx// lint: os-token (only a browser's host has JavaScript values)

import "mln:support"
import web "mln:sys/web"

// Writes `array`, a `Uint8Array`, at `offset` bytes into `buffer`, from the
// browser's memory where the backend does, and zeros after them up to a multiple
// of 4. `offset` is one.
gpu_write_buffer_from_host :: proc(gpu: ^Gpu, buffer: Buffer_Id, offset: u64, array: web.Object) -> Gpu_Error {
	if gpu.vtable.write_buffer_from_host != nil {
		return gpu.vtable.write_buffer_from_host(gpu, buffer, offset, array)
	}
	size := web.bytes_size(array)
	copied := make([]u8, support.next_multiple_of(size, 4), context.temp_allocator)
	web.bytes_copy(array, 0, copied[:size])
	return gpu_write_buffer(gpu, buffer, offset, copied)
}
