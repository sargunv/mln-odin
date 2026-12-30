package mln_backends_webgpu

// Gathers small writes to buffers, to upload them together. Writes that overlap
// keep their order.

import "core:slice"

// A gathered write: `size` bytes at `offset` in `buffer`, from `at` in the
// gathered data.
@(private)
Write :: struct {
	buffer: u32,
	offset: u64,
	at:     u64,
	size:   u64,
}

// The place of `Pending.writes[index]` in the order of the upload.
@(private = "file")
Ordered_Write :: struct {
	buffer: u32,
	offset: u64,
	index:  int,
}

// One write to the queue: `size` bytes at `offset` in `buffer`, made of the writes
// `order[first:end]`.
@(private)
Run :: struct {
	buffer:      u32,
	offset:      u64,
	size:        u64,
	first:       int,
	end:         int,
	// Whether its writes overlap, so must land in the order they came.
	overlapping: bool,
}

// The writes that wait for an upload. Make one with `pending_make`; free it with
// `pending_destroy`.
@(private)
Pending :: struct {
	data:   [dynamic]u8, // Owned.
	writes: [dynamic]Write, // Owned.
	// The writes by buffer and offset, and the runs they merge into, both by
	// `pending_plan`.
	order:  [dynamic]Ordered_Write, // Owned.
	runs:   [dynamic]Run, // Owned.
}

// No writes. Returns memory from `allocator`; free it with `pending_destroy`.
@(private, require_results)
pending_make :: proc(allocator := context.allocator) -> Pending {
	return {
		data = make([dynamic]u8, allocator),
		writes = make([dynamic]Write, allocator),
		order = make([dynamic]Ordered_Write, allocator),
		runs = make([dynamic]Run, allocator),
	}
}

@(private)
pending_destroy :: proc(self: ^Pending) {
	delete(self.data)
	delete(self.writes)
	delete(self.order)
	delete(self.runs)
	self^ = {}
}

// Gathers `data` and the zeros after it up to `padded` bytes.
@(private)
pending_gather :: proc(self: ^Pending, buffer: u32, offset: u64, data: []u8, padded: u64) {
	at := len(self.data)
	append(&self.data, ..data)
	resize(&self.data, at + int(padded))
	append(&self.writes, Write{buffer, offset, u64(at), padded})
}

// Whether a gathered write touches `size` bytes at `offset` of `buffer`: a write
// that goes to the queue directly would land before it.
@(private, require_results)
pending_overlaps :: proc(self: ^Pending, buffer: u32, offset: u64, size: u64) -> bool {
	for w in self.writes {
		if w.buffer == buffer && w.offset < offset + size && offset < w.offset + w.size {
			return true
		}
	}
	return false
}

// Merges the writes into runs.
@(private = "file")
pending_plan :: proc(self: ^Pending) {
	clear(&self.order)
	clear(&self.runs)
	for w, index in self.writes {
		append(&self.order, Ordered_Write{w.buffer, w.offset, index})
	}
	slice.sort_by_cmp(self.order[:], proc(a, b: Ordered_Write) -> slice.Ordering {
		if a.buffer != b.buffer {
			return slice.cmp(a.buffer, b.buffer)
		}
		if a.offset != b.offset {
			return slice.cmp(a.offset, b.offset)
		}
		return slice.cmp(a.index, b.index)
	})
	for ordered, n in self.order {
		w := &self.writes[ordered.index]
		if len(self.runs) > 0 {
			run := &self.runs[len(self.runs) - 1]
			end := run.offset + run.size
			if run.buffer == w.buffer && w.offset <= end {
				run.overlapping |= w.offset < end
				run.size = max(w.offset + w.size, end) - run.offset
				run.end = n + 1
				continue
			}
		}
		append(&self.runs, Run{buffer = w.buffer, offset = w.offset, size = w.size, first = n, end = n + 1})
	}
	for run in self.runs {
		if run.overlapping {
			slice.sort_by_key(
				self.order[run.first:run.end],
				proc(ordered: Ordered_Write) -> int {return ordered.index},
			)
		}
	}
}

// Replaces what `words` holds by the writes that upload the gathered ones, each run
// one of four words for `buffers_write`: its bytes' place in `Pending.data`, the
// buffer, the offset there and the size. A run of several writes has its bytes put
// together at the data's end.
@(private)
pending_prepare :: proc(self: ^Pending, words: ^[dynamic]u32) {
	clear(words)
	pending_plan(self)
	for run in self.runs {
		at := self.writes[self.order[run.first].index].at
		if run.end - run.first > 1 {
			at = u64(len(self.data))
			resize(&self.data, int(at + run.size))
			for ordered in self.order[run.first:run.end] {
				w := &self.writes[ordered.index]
				copy(self.data[at + w.offset - run.offset:], self.data[w.at:w.at + w.size])
			}
		}
		append(words, u32(at), run.buffer, u32(run.offset), u32(run.size))
	}
}

// Forgets the writes, and keeps the memory.
@(private)
pending_clear :: proc(self: ^Pending) {
	clear(&self.data)
	clear(&self.writes)
	clear(&self.runs)
}
