package mln_engine

import "base:intrinsics"

import mln_gfx "mln:gfx"
import "mln:support"

// The renderer's buffers of its backend's `Gpu`, each with one owner.

// The bytes a uniform or storage buffer takes are a multiple of this, so
// that a binding covers a shader's whole struct where the renderer writes
// less than it reads, and small buffers can share a larger one at offsets
// any device can bind.
@(private = "file")
UNIFORM_BUFFER_ALIGNMENT :: 256

// A buffer of the context's `Gpu`, which goes to the context's release queue
// when it drops, and which the rendering stats count until the context destroys
// it. Its owner drops the bindings and geometry made of it no later than the
// buffer; draws that share one hold a `^Buffer` of `support.arc_create(buffer,
// buffer_destroy, allocator)`. The header `arc` is zero in a buffer held by
// value.
//
// Free it with `buffer_destroy`; the zero value owns nothing.
@(private)
Buffer :: struct {
	using arc: support.Arc,
	id:        mln_gfx.Buffer_Id,
	size:      int,
	usage:     mln_gfx.Buffer_Usage,
	queue:     ^Release_Queue, // Strong.
}

// The buffer `id` of `usage`, which writes of up to `size` bytes fit
// in, and which goes to `queue_` when it drops. Takes a reference of its own to
// `queue_`.
@(private, require_results)
buffer_make :: proc(id: mln_gfx.Buffer_Id, usage: mln_gfx.Buffer_Usage, size: int, queue_: ^Release_Queue) -> Buffer {
	return {id = id, size = size, usage = usage, queue = support.arc_clone(queue_)}
}

// Gives the buffer to its release queue. Does nothing for the zero value.
// Leaves the zero value but for `arc`.
@(private)
buffer_destroy :: proc(self: ^Buffer) {
	if self.queue == nil {
		return
	}
	release_queue_push(self.queue, Draw_Release_Buffer{self.id, self.usage, allocated_size(self.usage, self.size)})
	support.arc_release(self.queue)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// The label of a buffer of `usage`.
@(private, require_results)
label :: proc(usage: mln_gfx.Buffer_Usage) -> string {
	switch usage {
	case .Vertex:
		return "vertex buffer"
	case .Index:
		return "index buffer"
	case .Uniform:
		return "uniform buffer"
	case .Storage:
		return "storage buffer"
	}
	return ""
}

// The bytes the GPU buffer of a buffer of `usage` and `size` bytes takes.
@(private, require_results)
allocated_size :: proc(usage: mln_gfx.Buffer_Usage, size: int) -> int {
	switch usage {
	case .Vertex, .Index:
		return support.next_multiple_of(max(size, 1), 4)
	case .Uniform, .Storage:
		return support.next_multiple_of(max(size, 1), UNIFORM_BUFFER_ALIGNMENT)
	}
	return 0
}

// Adds `sign` buffers of `usage` taking `allocated` bytes each to the live
// buffers of `stats`.
@(private)
count :: proc(stats: ^mln_gfx.Rendering_Stats, usage: mln_gfx.Buffer_Usage, allocated: int, sign: i32) {
	bytes_ := abs(int(sign)) * allocated
	add :: proc(mem_: ^int, sign: i32, bytes_: int) {
		mem_^ = max(mem_^ - bytes_, 0) if sign < 0 else intrinsics.saturating_add(mem_^, bytes_)
	}
	stats.num_buffers += sign
	add(&stats.mem_buffers, sign, bytes_)
	num: ^i32
	mem_: ^int
	switch usage {
	case .Vertex:
		num, mem_ = &stats.num_vertex_buffers, &stats.mem_vertex_buffers
	case .Index:
		num, mem_ = &stats.num_index_buffers, &stats.mem_index_buffers
	case .Uniform, .Storage:
		num, mem_ = &stats.num_uniform_buffers, &stats.mem_uniform_buffers
	}
	num^ += sign
	add(mem_, sign, bytes_)
}

// Counts a write of `bytes_` to a buffer of `usage` in `stats`. Every
// nonempty write of a uniform or storage buffer counts; of a vertex or
// index buffer, only an `update` of one made earlier.
@(private)
count_write :: proc(stats: ^mln_gfx.Rendering_Stats, usage: mln_gfx.Buffer_Usage, bytes_: int, update: bool) {
	if bytes_ == 0 {
		return
	}
	switch usage {
	case .Uniform, .Storage:
		stats.num_uniform_updates += 1
		stats.uniform_update_bytes += u64(bytes_)
		return
	case .Vertex:
		if !update {
			return
		}
		stats.vertex_update_bytes += u64(bytes_)
	case .Index:
		if !update {
			return
		}
		stats.index_update_bytes += u64(bytes_)
	}
	stats.buffer_updates += 1
	stats.buffer_obj_updates += 1
	stats.buffer_update_bytes += u64(bytes_)
}
