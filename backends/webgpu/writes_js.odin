package mln_backends_webgpu

// Uploads the gathered writes to buffers, before the work that reads them.

import "base:runtime"
import "core:fmt"
import "core:math"
import mln_gfx "mln:gfx"

// Writes up to this size are gathered; larger ones go to the queue.
@(private = "file")
GATHERED :: 64 << 10

// The writes of a `Web_Gpu` since its last submission. Make one with
// `writes_make`; free it with `writes_destroy`.
@(private)
Writes :: struct {
	pending:      Pending, // Owned.
	// The buffer that uploads go through; the zero object before the first.
	staging:      Object, // Owned.
	staging_size: u64,
	upload:       [dynamic]u8, // Owned.
	copies:       [dynamic]u32, // Owned.
	// Whether a write went to the queue, whose submission the next flush makes.
	queue_writes: bool,
}

// Returns memory from `allocator`; free it with `writes_destroy`.
@(private, require_results)
writes_make :: proc(allocator: runtime.Allocator) -> Writes {
	return {
		pending = pending_make(allocator),
		upload = make([dynamic]u8, allocator),
		copies = make([dynamic]u32, allocator),
	}
}

@(private)
writes_destroy :: proc(self: ^Writes) {
	pending_destroy(&self.pending)
	object_destroy_resource(self.staging)
	delete(self.upload)
	delete(self.copies)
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
// `buffer`. What must go once the queue is done with it goes to `deferred`.
@(private)
writes_write_from_host :: proc(
	self: ^Writes,
	device: ^Device,
	buffer: Object,
	offset: u64,
	array: Object,
	size: int,
	deferred: ^[dynamic]Object,
) -> mln_gfx.Gpu_Error {
	if size == 0 {
		return nil
	}
	if pending_overlaps(&self.pending, u32(buffer), offset, u64(size)) {
		submit(device_queue(device), writes_encode(self, device, deferred), {})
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

// Uploads the gathered writes, and returns the encoder of the copies that put
// them into place, for the caller to submit ahead of the work that reads them;
// the zero object where none are needed.
@(private, require_results)
writes_encode :: proc(self: ^Writes, device: ^Device, deferred: ^[dynamic]Object) -> Object {
	pending := &self.pending
	size := pending_plan(pending)
	if size == 0 {
		return {}
	}
	defer pending_clear(pending)
	queue := device_queue(device)
	limit := u64(device.shared.info.max_buffer_size)
	// A single run needs no staging buffer. A batch past the device's limit still
	// fits when it goes one destination at a time.
	if len(pending.runs) == 1 || size > limit {
		for &run in pending.runs {
			bytes: []u8
			if run.end - run.first == 1 {
				w := &pending.writes[pending.order[run.first].index]
				bytes = pending.data[w.at:w.at + w.size]
			} else {
				resize(&self.upload, int(run.size))
				pending_fill_run(pending, &run, self.upload[:])
				bytes = self.upload[:]
			}
			buffer_write(queue, Object(run.buffer), f64(run.offset), raw_data(bytes), i32(len(bytes)))
		}
		return {}
	}
	resize(&self.upload, int(size))
	pending_fill(pending, self.upload[:])
	if self.staging == {} || self.staging_size < size {
		if self.staging != {} {
			append(deferred, self.staging)
		}
		self.staging_size = min(max(u64(math.next_power_of_two(int(size))), GATHERED), limit)
		self.staging = buffer_create(device_object(device), f64(self.staging_size), {.Copy_Src, .Copy_Dst})
	}
	buffer_write(queue, self.staging, 0, raw_data(self.upload), i32(len(self.upload)))
	clear(&self.copies)
	for run in pending.runs {
		append(&self.copies, u32(run.at), run.buffer, u32(run.offset), u32(run.size))
	}
	encoder := encoder_create(device_object(device))
	buffers_copy(encoder, self.staging, raw_data(self.copies), i32(len(self.copies)))
	return encoder
}
