#+build !linux:android
package mln_gfx

// The systems without Android's hardware buffers.

Hardware_Buffer :: distinct rawptr

@(require_results)
hardware_buffer_allocate :: proc(size: Size, usage: u64) -> (buffer: Hardware_Buffer, err: Error) {
	return nil, error_unsupported("Android hardware buffers are only supported on Android")
}

@(require_results)
hardware_buffer_size :: proc(buffer: Hardware_Buffer) -> (size: Size, err: Error) {
	return {}, error_unsupported("Android hardware buffers are only supported on Android")
}

hardware_buffer_acquire :: proc(buffer: Hardware_Buffer) {}

hardware_buffer_release :: proc(buffer: Hardware_Buffer) {}
