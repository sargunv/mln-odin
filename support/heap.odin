package mln_support

import "base:runtime"
import "core:c/libc"

// The alignment of every block of the C heap.
@(private = "file")
HEAP_ALIGNMENT :: 2 * size_of(rawptr)

// The process heap: the root allocator of ffi/c's entry context, of program
// mains and of `process_allocator` by default. A failed allocation or resize
// aborts, except inside a `fallible_scope`, so that the library's procs return
// no `Allocator_Error`. Callable from any thread, before `context` is set.
heap_allocator :: proc "contextless" () -> runtime.Allocator { 	// lint: static-getter (called as base:runtime's is)
	return {procedure = heap_allocator_proc}
}

// The C heap as an allocator. `runtime.heap_allocator`, which Windows keeps,
// aligns the blocks itself: each is larger by a header, and one of a stricter
// alignment than a pointer's is copied whenever it grows.
@(private = "file")
heap_allocator_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	when ODIN_OS == .Windows {
		bytes, err := runtime.heap_allocator_proc(data, mode, size, alignment, old_memory, old_size, loc)
		if err == .Out_Of_Memory {
			allocation_failed(size, loc)
		}
		return bytes, err
	} else {
		block: rawptr
		switch mode {
		case .Alloc, .Alloc_Non_Zeroed:
			block = heap_alloc(size, alignment, mode == .Alloc)
		case .Resize, .Resize_Non_Zeroed:
			if alignment <= HEAP_ALIGNMENT {
				block = libc.realloc(old_memory, uint(size))
			} else if block = heap_alloc(size, alignment, false); block != nil {
				runtime.mem_copy_non_overlapping(block, old_memory, min(old_size, size))
				libc.free(old_memory)
			}
			if block != nil && mode == .Resize && size > old_size {
				runtime.mem_zero(([^]byte)(block)[old_size:], size - old_size)
			}
		case .Free:
			libc.free(old_memory)
			return nil, nil
		case .Query_Features:
			if set := (^runtime.Allocator_Mode_Set)(old_memory); set != nil {
				set^ = {.Alloc, .Alloc_Non_Zeroed, .Free, .Resize, .Resize_Non_Zeroed, .Query_Features}
			}
			return nil, nil
		case .Free_All, .Query_Info:
			return nil, .Mode_Not_Implemented
		}
		if block == nil {
			allocation_failed(size, loc)
			return nil, .Out_Of_Memory
		}
		return ([^]byte)(block)[:size], nil
	}
}

@(private = "file", require_results)
heap_alloc :: proc(size, alignment: int, zeroed: bool) -> rawptr {
	if alignment <= HEAP_ALIGNMENT {
		return libc.calloc(1, uint(size)) if zeroed else libc.malloc(uint(size))
	}
	// The size has to be a multiple of the alignment.
	block := libc.aligned_alloc(uint(alignment), runtime.align_forward_uint(uint(size), uint(alignment)))
	if block != nil && zeroed {
		runtime.mem_zero(block, size)
	}
	return block
}
