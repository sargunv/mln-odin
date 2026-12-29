package mln_ffi_c

import "core:math/bits"
import "core:mem"
import "mln:support"

// `web.h`: linear memory for a browser host's descriptors, and the release of
// the JavaScript objects that it lends the library.
//
// The library has neither a table of those objects nor the rest of the browser
// build's exports.

// Only a browser build has objects to release.
@(private)
mln_web_object_release :: proc(object: mln_web_object) {
}

// Whether memory can have this size and alignment: `align` is a power of two,
// and `size` rounded up to it is at most `max(int)`.
@(private = "file", require_results)
is_layout :: proc(size: uint, align: uint) -> bool {
	return bits.is_power_of_two(align) && size <= uint(max(int)) + 1 - align
}

// nil for no bytes, for a size and an `align` that `is_layout` refuses, and
// when there is no memory.
@(private)
mln_web_alloc :: proc(size: uint, align: uint) -> rawptr {
	if !is_layout(size, align) || size == 0 {
		return nil
	}
	// Without the memory the result is nil, rather than the end of the process.
	support.fallible_scope()
	bytes, _ := mem.alloc_bytes_non_zeroed(int(size), int(align), support.process_allocator())
	return raw_data(bytes)
}

// `pointer` is null or what `mln_web_alloc(size, align)` returned, not freed
// yet.
@(private)
mln_web_free :: proc(pointer: rawptr, size: uint, align: uint) {
	if pointer == nil {
		return
	}
	if is_layout(size, align) {
		mem.free_with_size(pointer, int(size), support.process_allocator())
	}
}
