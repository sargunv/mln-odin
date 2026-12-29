#+test
#+private file
package mln_support

import "base:runtime"
import "core:testing"
import "mln:support/testkit"

@(test)
port__oom__fallible_scope_returns_the_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	// More than any heap has. Outside a scope it aborts, which
	// context_test.odin checks in a process of its own.
	TOO_MUCH :: 1 << 62
	heap := heap_allocator()
	for alignment in ([?]int{8, 64}) {
		fallible_scope()
		_, err := runtime.mem_alloc_bytes(TOO_MUCH, alignment, heap)
		testing.expect_value(t, err, runtime.Allocator_Error.Out_Of_Memory)
		{
			fallible_scope() // scopes nest
			_, err = runtime.mem_alloc_bytes(TOO_MUCH, alignment, heap)
			testing.expect_value(t, err, runtime.Allocator_Error.Out_Of_Memory)
		}
		// Still inside the outer scope. The block stays as it was.
		block := make([]u8, 16, heap)
		defer delete(block, heap)
		block[15] = 1
		_, err = runtime.mem_resize(raw_data(block), 16, TOO_MUCH, alignment, heap)
		testing.expect_value(t, err, runtime.Allocator_Error.Out_Of_Memory)
		testing.expect_value(t, block[15], 1)
	}
}

@(test)
port__oom__root_allocators_abort_on_failure :: proc(t: ^testing.T) {
	testkit.begin(t)
	h := heap_allocator()
	p := process_allocator()
	testing.expect(t, h.procedure == p.procedure)
	b, err := make([]u8, 32, h)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	delete(b, h)
}
