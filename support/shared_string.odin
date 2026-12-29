package mln_support

import "base:runtime"

// A reference-counted, immutable string, in one block with its header. `==`
// compares identity; compare `shared_string_text` for the text. Retain it with
// `arc_clone`, release it with `arc_release`. Crosses threads.
Shared_String :: struct {
	using arc: Arc,
	text:      string, // Owned: in the same block as the header.
}

// Copies `s` into a new block with one strong reference. Returns memory from
// `allocator`; release it with `arc_release`.
@(require_results)
shared_string_create :: proc(s: string, allocator := context.allocator) -> ^Shared_String {
	block, _ := runtime.mem_alloc_non_zeroed(size_of(Shared_String) + len(s), align_of(Shared_String), allocator)
	p := (^Shared_String)(raw_data(block))
	text := block[size_of(Shared_String):]
	copy(text, s)
	p^ = {
		arc = {strong = 1, weak = 1, allocator = allocator},
		text = string(text),
	}
	return p
}

// The text, borrowed from `p` while a reference is held; "" for nil.
@(require_results)
shared_string_text :: proc "contextless" (p: ^Shared_String) -> string {
	return p.text if p != nil else ""
}
