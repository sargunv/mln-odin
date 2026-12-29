#+test
#+private file
package mln_support

import "core:mem"
import "core:testing"
import "mln:support/testkit"

@(test)
port__shared_string__clones_share_one_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := shared_string_create("road")
	b := arc_clone(a)
	testing.expect(t, a == b)
	testing.expect(t, raw_data(a.text) == raw_data(b.text))
	testing.expect_value(t, arc_strong_count(a), 2)
	arc_release(a)
	testing.expect_value(t, shared_string_text(b), "road")
	arc_release(b)
	testing.expect_value(t, shared_string_text(nil), "")
}

@(test)
port__shared_string__equal_text_is_not_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := shared_string_create("x")
	b := shared_string_create("x")
	testing.expect(t, a != b) // Arc::ptr_eq
	testing.expect_value(t, shared_string_text(a), shared_string_text(b)) // Arc<str> ==
	empty := shared_string_create("")
	testing.expect_value(t, shared_string_text(empty), "")
	arc_release(a)
	arc_release(b)
	arc_release(empty)
}

@(test)
port__shared_string__header_is_aligned_on_any_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	backing: [256]u8
	arena: mem.Arena
	mem.arena_init(&arena, backing[:])
	a := mem.arena_allocator(&arena)
	_, _ = mem.alloc(1, 1, a) // leaves the arena's offset odd
	s := shared_string_create("odd", a)
	testing.expect_value(t, uintptr(s) % align_of(Shared_String), 0)
	testing.expect_value(t, shared_string_text(s), "odd")
	arc_release(s)
}
