package mln_backends_webgpu

// Uploads the gathered writes to buffers, before the work that reads them.

import "base:runtime"
import "core:fmt"
import mln_gfx "mln:gfx"

// Writes up to this size are gathered; larger ones go to the queue.
@(private = "file")
GATHERED :: 64 << 10

// The writes of a `Web_Gpu` since its last submission. Make one with
// `writes_make`; free it with `writes_destroy`.
@(private)
Writes :: struct {
	pending:      Pending, // Owned.
	// What `buffers_write` takes, empty between flushes.
	words:        [dynamic]u32, // Owned.
	// Whether a write went to the queue since the last submission.
	queue_writes: bool,
}

// Returns memory from `allocator`; free it with `writes_destroy`.
@(private, require_results)
writes_make :: proc(allocator: runtime.Allocator) -> Writes {
	return {pending = pending_make(allocator), words = make([dynamic]u32, allocator)}
}

@(private)
writes_destroy :: proc(self: ^Writes) {
	pending_destroy(&self.pending)
	delete(self.words)
	self^ = {}
}

// Destroys a `GPUBuffer` or `GPUTexture`, and frees its number. Nothing for the
// zero object.
@(private)
object_destroy_resource :: proc(object: Object) {
	if object != {} {
		list := object
		destroy_all(&list, 1)
	}
}

// Writes `data` at `offset` of `buffer`, and zeros after it up to `padded` bytes
// where the write is gathered.
@(private)
writes_write :: proc(self: ^Writes, device: ^Device, buffer: Object, offset: u64, data: []u8, padded: u64) {
	if len(data) == 0 {
		return
	}
	if len(data) <= GATHERED || pending_overlaps(&self.pending, u32(buffer), offset, u64(len(data))) {
		pending_gather(&self.pending, u32(buffer), offset, data, padded)
		return
	}
	buffer_write(device_queue(device), buffer, f64(offset), raw_data(data), i32(len(data)))
	self.queue_writes = true
}

// Writes the first `size` bytes of `array`, a `Uint8Array`, at `offset` of
// `buffer`.
@(private)
writes_write_from_host :: proc(
	self: ^Writes,
	device: ^Device,
	buffer: Object,
	offset: u64,
	array: Object,
	size: int,
) -> mln_gfx.Gpu_Error {
	if size == 0 {
		return nil
	}
	if pending_overlaps(&self.pending, u32(buffer), offset, u64(size)) {
		writes_flush(self, device)
	}
	if error := host_bytes_write(device_queue(device), buffer, f64(offset), array, i32(size)); error != 0 {
		return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("writing a JS array: %s", take_text(error)))
	}
	self.queue_writes = true
	return nil
}

@(private, require_results)
writes_is_empty :: proc(self: ^Writes) -> bool {
	return !self.queue_writes && len(self.pending.writes) == 0
}

// Uploads the gathered writes, ahead of what goes to the queue next.
@(private)
writes_flush :: proc(self: ^Writes, device: ^Device) {
	pending := &self.pending
	if len(pending.writes) == 0 {
		return
	}
	pending_prepare(pending, &self.words)
	buffers_write(
		device_queue(device),
		raw_data(pending.data),
		i32(len(pending.data)),
		raw_data(self.words),
		i32(len(self.words)),
	)
	pending_clear(pending)
	self.queue_writes = true
}
