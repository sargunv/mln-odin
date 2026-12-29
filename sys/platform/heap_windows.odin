package mln_sys_platform// lint: os-token (the browser's is base:runtime's, which support/heap.odin calls)

import win32 "core:sys/windows"

// The process's heap, in the shape of the C heap that heap_unix.odin has. Every
// block is aligned for two pointers, and nil is no memory.
//
// Windows frees a block of a stricter alignment by another call than a plain one,
// and `heap_free` isn't told which it has. So each block starts after a header,
// which holds the address that the system gave.

@(private = "file")
Header :: struct #align (2 * size_of(rawptr)) {
	base: rawptr,
}

@(require_results)
heap_alloc :: proc "contextless" (size: uint) -> rawptr {
	return alloc(size, 0)
}

// `heap_alloc_zeroed(count, size)`: a block of `count * size` zeros.
@(require_results)
heap_alloc_zeroed :: proc "contextless" (count, size: uint) -> rawptr {
	if size != 0 && count > max(uint) / size {
		return nil
	}
	return alloc(count * size, win32.HEAP_ZERO_MEMORY)
}

// `heap_alloc_aligned(alignment, size)`: `size` is a multiple of `alignment`,
// which is a power of two.
@(require_results)
heap_alloc_aligned :: proc "contextless" (alignment, size: uint) -> rawptr {
	// The address that the system gives is aligned for the header, so the next one
	// that is aligned for the block, but not itself, has room for it before.
	step := max(alignment, align_of(Header))
	if size > max(uint) - step {
		return nil
	}
	base := win32.HeapAlloc(win32.GetProcessHeap(), 0, size + step)
	if base == nil {
		return nil
	}
	return block_make(base, (uintptr(base) + uintptr(step)) &~ uintptr(step - 1))
}

// Gives `block`, which can be nil, `size` bytes, where it is or at another
// address, which is only aligned for two pointers; on nil, it is as it was.
@(require_results)
heap_resize :: proc "contextless" (block: rawptr, size: uint) -> rawptr {
	if block == nil {
		return heap_alloc(size)
	}
	old_base := header_of(block).base
	offset := uintptr(block) - uintptr(old_base)
	if size > max(uint) - uint(offset) {
		return nil
	}
	base := win32.HeapReAlloc(win32.GetProcessHeap(), 0, old_base, size + uint(offset))
	if base == nil {
		return nil
	}
	return block_make(base, uintptr(base) + offset)
}

heap_free :: proc "contextless" (block: rawptr) {
	if block != nil {
		win32.HeapFree(win32.GetProcessHeap(), 0, header_of(block).base)
	}
}

@(private = "file", require_results)
alloc :: proc "contextless" (size: uint, flags: win32.DWORD) -> rawptr {
	if size > max(uint) - size_of(Header) {
		return nil
	}
	base := win32.HeapAlloc(win32.GetProcessHeap(), flags, size + size_of(Header))
	if base == nil {
		return nil
	}
	return block_make(base, uintptr(base) + size_of(Header))
}

@(private = "file", require_results)
block_make :: proc "contextless" (base: rawptr, address: uintptr) -> rawptr {
	block := rawptr(address)
	header_of(block).base = base
	return block
}

@(private = "file", require_results)
header_of :: proc "contextless" (block: rawptr) -> ^Header {
	return &([^]Header)(block)[-1]
}
