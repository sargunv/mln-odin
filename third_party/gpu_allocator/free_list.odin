package mln_third_party_gpu_allocator

import "core:strings"
import "mln:support"

// What a part of a block holds. A GPU may keep linear and other resources apart
// by pages (Vulkan's `bufferImageGranularity`).
Allocation_Type :: enum u8 {
	Free,
	// A buffer, or an image with linear tiling.
	Linear,
	// An image with another tiling.
	Non_Linear,
}

// The id of a chunk in its block. 0 is no chunk.
Chunk_ID :: distinct u64

// A part of a block, which `prev` and `next` link with its neighbors. No two
// neighbors are free.
@(private)
Memory_Chunk :: struct {
	size:            u64,
	offset:          u64,
	allocation_type: Allocation_Type,
	name:            string, // Owned: empty while free.
	next:            Chunk_ID,
	prev:            Chunk_ID,
}

// The parts of a block of `size` bytes: which are free, and which hold an
// allocation. It only counts bytes, and never touches the memory.
Free_List_Allocator :: struct {
	size:             u64,
	allocated:        u64,
	chunk_id_counter: Chunk_ID, // the id of the next chunk
	chunks:           map[Chunk_ID]Memory_Chunk, // Owned.
	free_chunks:      map[Chunk_ID]struct{}, // Owned: the ids of the free ones of `chunks`.
}

// A block of `size` bytes, all free. Returns memory from `allocator`; free it
// with `free_list_allocator_destroy`.
@(require_results)
free_list_allocator_make :: proc(size: u64, allocator := context.allocator) -> Free_List_Allocator {
	self := Free_List_Allocator {
		size             = size,
		chunk_id_counter = 2,
		chunks           = make(map[Chunk_ID]Memory_Chunk, allocator),
		free_chunks      = make(map[Chunk_ID]struct{}, allocator),
	}
	self.chunks[1] = {
		size = size,
	}
	self.free_chunks[1] = {}
	return self
}

free_list_allocator_destroy :: proc(self: ^Free_List_Allocator) {
	for _, chunk in self.chunks {
		delete(chunk.name, self.chunks.allocator)
	}
	delete(self.chunks)
	delete(self.free_chunks)
	self^ = {}
}

@(private = "file")
align_down :: proc(val, alignment: u64) -> u64 {
	return val & ~(alignment - 1)
}

@(private = "file")
align_up :: proc(val, alignment: u64) -> u64 {
	return align_down(val + alignment - 1, alignment)
}

// Whether the last byte of the part at `offset_a` is on the page of `offset_b`,
// which comes after it.
@(private = "file")
is_on_same_page :: proc(offset_a, size_a, offset_b, page_size: u64) -> bool {
	return align_down(offset_a + size_a - 1, page_size) == align_down(offset_b, page_size)
}

// Whether parts of the two types may not share a page.
@(private = "file")
has_granularity_conflict :: proc(a, b: Allocation_Type) -> bool {
	return a != .Free && b != .Free && a != b
}

// Takes `size` bytes at a multiple of `alignment` from the smallest free part
// that fits them, the first in the block of several such, and returns their
// offset in the block. `alignment` and `granularity`, the page size that keeps
// the types of allocations apart, are powers of two. Copies `name`, which a
// leak's report names the allocation by. Free the chunk with
// `free_list_allocator_free`.
//
// Fails with `.Out_Of_Memory` when no free part fits.
free_list_allocator_allocate :: proc(
	self: ^Free_List_Allocator,
	size: u64,
	alignment: u64,
	allocation_type: Allocation_Type,
	granularity: u64,
	name: string,
) -> (
	offset: u64,
	chunk_id: Chunk_ID,
	err: Error,
) {
	if size > self.size - self.allocated {
		return 0, 0, .Out_Of_Memory
	}

	best_id: Chunk_ID
	best_chunk: ^Memory_Chunk
	best_offset, best_aligned_size: u64
	for id in self.free_chunks {
		chunk, found := &self.chunks[id]
		if !found {
			return 0, 0, .Internal
		}
		if chunk.size < size {
			continue
		}
		start := align_up(chunk.offset, alignment)
		if chunk.prev != 0 {
			previous, ok := &self.chunks[chunk.prev]
			if !ok {
				return 0, 0, .Internal
			}
			if is_on_same_page(previous.offset, previous.size, start, granularity) &&
			   has_granularity_conflict(previous.allocation_type, allocation_type) {
				start = align_up(start, granularity)
			}
		}
		aligned_size := start - chunk.offset + size
		if aligned_size > chunk.size {
			continue
		}
		if chunk.next != 0 {
			next, ok := &self.chunks[chunk.next]
			if !ok {
				return 0, 0, .Internal
			}
			if is_on_same_page(start, size, next.offset, granularity) &&
			   has_granularity_conflict(allocation_type, next.allocation_type) {
				continue
			}
		}
		if best_chunk == nil ||
		   chunk.size < best_chunk.size ||
		   chunk.size == best_chunk.size && chunk.offset < best_chunk.offset {
			best_id, best_chunk = id, chunk
			best_offset, best_aligned_size = start, aligned_size
		}
	}
	if best_chunk == nil {
		return 0, 0, .Out_Of_Memory
	}

	owned_name := strings.clone(name, self.chunks.allocator)
	if best_chunk.size > best_aligned_size {
		// The allocation takes the front of the free part.
		chunk_id = self.chunk_id_counter
		self.chunk_id_counter += 1
		chunk := Memory_Chunk {
			size            = best_aligned_size,
			offset          = best_chunk.offset,
			allocation_type = allocation_type,
			name            = owned_name,
			prev            = best_chunk.prev,
			next            = best_id,
		}
		best_chunk.prev = chunk_id
		best_chunk.offset += best_aligned_size
		best_chunk.size -= best_aligned_size
		if previous, found := &self.chunks[chunk.prev]; found {
			previous.next = chunk_id
		}
		self.chunks[chunk_id] = chunk // moves the others: `best_chunk` is no more
	} else {
		chunk_id = best_id
		best_chunk.allocation_type = allocation_type
		best_chunk.name = owned_name
		delete_key(&self.free_chunks, best_id)
	}
	self.allocated += best_aligned_size
	return best_offset, chunk_id, .None
}

// Frees the part `chunk_id` and joins it with the free ones beside it. Fails with
// `.Internal`, changing nothing, for one that isn't allocated.
free_list_allocator_free :: proc(self: ^Free_List_Allocator, chunk_id: Chunk_ID) -> Error {
	chunk, found := &self.chunks[chunk_id]
	if !found || chunk.allocation_type == .Free {
		return .Internal
	}
	chunk.allocation_type = .Free
	delete(chunk.name, self.chunks.allocator)
	chunk.name = ""
	self.allocated -= chunk.size
	self.free_chunks[chunk_id] = {}

	next_id, prev_id := chunk.next, chunk.prev
	if next, ok := &self.chunks[next_id]; ok && next.allocation_type == .Free {
		merge_free_chunks(self, chunk_id, next_id)
	}
	if prev, ok := &self.chunks[prev_id]; ok && prev.allocation_type == .Free {
		merge_free_chunks(self, prev_id, chunk_id)
	}
	return .None
}

// Joins the free chunk `right` to the free one before it, `left`.
@(private = "file")
merge_free_chunks :: proc(self: ^Free_List_Allocator, left, right: Chunk_ID) {
	_, removed := delete_key(&self.chunks, right)
	delete_key(&self.free_chunks, right)
	if chunk, ok := &self.chunks[left]; ok {
		chunk.next = removed.next
		chunk.size += removed.size
	}
	if next, ok := &self.chunks[removed.next]; ok {
		next.prev = left
	}
}

// Logs each allocation that was never freed.
@(private)
free_list_allocator_report_memory_leaks :: proc(
	self: ^Free_List_Allocator,
	memory_type_index: int,
	memory_block_index: int,
) {
	for id, chunk in self.chunks {
		if chunk.allocation_type == .Free {
			continue
		}
		support.log_event(
			.Warn,
			LOG_TARGET,
			"leak detected",
			{"memory_type", i64(memory_type_index)},
			{"memory_block", i64(memory_block_index)},
			{"chunk_id", u64(id)},
			{"size", chunk.size},
			{"offset", chunk.offset},
			{"name", chunk.name},
		)
	}
}
