#+test
#+private file
package mln_support

import "base:runtime"
import "core:mem"
import "core:testing"
import "mln:support/testkit"

@(test)
port__oom__fallible_scope_returns_the_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	failing: mem.Arena
	backing: [64]u8
	mem.arena_init(&failing, backing[:])
	root := Abort_On_Oom{mem.arena_allocator(&failing)}
	a := abort_on_oom(&root)
	small, ok_err := make([]u8, 16, a)
	testing.expect_value(t, ok_err, runtime.Allocator_Error.None)
	testing.expect_value(t, len(small), 16)
	{
		fallible_scope()
		_, err := make([]u8, 1024, a)
		testing.expect_value(t, err, runtime.Allocator_Error.Out_Of_Memory)
		{
			fallible_scope() // scopes nest
			_, err = make([]u8, 2048, a)
			testing.expect_value(t, err, runtime.Allocator_Error.Out_Of_Memory)
		}
		_, err = make([]u8, 4096, a) // still inside the outer scope
		testing.expect_value(t, err, runtime.Allocator_Error.Out_Of_Memory)
	}
	again, err := make([]u8, 8, a) // success passes through outside a scope
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	testing.expect_value(t, len(again), 8)
}

@(test)
port__oom__root_allocators_abort_on_failure :: proc(t: ^testing.T) {
	testkit.begin(t)
	h := heap_allocator()
	p := process_allocator()
	testing.expect(t, h.procedure == p.procedure) // both wrapped by abort_on_oom
	b, err := make([]u8, 32, h)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	delete(b, h)
}
