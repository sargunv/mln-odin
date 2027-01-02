package mln_engine

import "core:slice"
import "core:strings"
import "mln:support"

// An ordered list of font names. An owner of one frees it with
// `font_stack_destroy`: its names come from the list's own allocator.
Font_Stack :: [dynamic]string

// The stack of the font `name` alone, which it copies. Returns memory from
// `allocator`; free it with `font_stack_destroy`.
@(private, require_results)
font_stack_make :: proc(name: string, allocator := context.allocator) -> Font_Stack {
	names := make(Font_Stack, 0, 1, allocator)
	append(&names, strings.clone(name, allocator))
	return names
}

// Copies the list and its names. Returns memory from `allocator`; free it with
// `font_stack_destroy`.
@(require_results)
font_stack_clone :: proc(font_stack: ^Font_Stack, allocator := context.allocator) -> Font_Stack {
	names := make(Font_Stack, 0, len(font_stack), allocator)
	for name in font_stack {
		append(&names, strings.clone(name, allocator))
	}
	return names
}

// Frees the names and the list, all with the list's own allocator.
font_stack_destroy :: proc(font_stack: ^Font_Stack) {
	for name in font_stack {
		delete(name, font_stack.allocator)
	}
	delete(font_stack^)
	font_stack^ = {}
}

// The same names in the same order.
@(require_results)
font_stack_equal :: proc(a, b: ^Font_Stack) -> bool {
	return slice.equal(a[:], b[:])
}

// Orders by the first name that differs, else the shorter list first. Style's
// `Sorted_Map` and `Sorted_Set` order their font stacks with it.
@(require_results)
font_stack_cmp :: proc(a, b: Font_Stack) -> slice.Ordering {
	for name, i in a[:min(len(a), len(b))] {
		if ordering := support.string_cmp(name, b[i]); ordering != .Equal {
			return ordering
		}
	}
	return slice.cmp(len(a), len(b))
}

// Joins the names with ",". Returns memory from `allocator`.
@(private, require_results)
font_stack_to_string :: proc(font_stack: ^Font_Stack, allocator := context.allocator) -> string {
	return strings.join(font_stack[:], ",", allocator)
}
