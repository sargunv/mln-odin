#+test
#+private file
package mln_support

import "core:mem"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

@(test)
port__shared_slice__clones_share_one_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	src := []u32{3, 1, 4}
	a := shared_slice_create(src)
	b := arc_clone(a)
	testing.expect(t, a == b)
	testing.expect_value(t, arc_strong_count(a), 2)
	testing.expect(t, raw_data(a.items) != raw_data(src)) // copied
	arc_release(a)
	items := shared_slice_items(b)
	testing.expect_value(t, len(items), 3)
	testing.expect_value(t, items[2], 4)
	arc_release(b)
	testing.expect_value(t, len(shared_slice_items((^Shared_Slice(u32))(nil))), 0)

	empty := shared_slice_create([]u32{})
	testing.expect_value(t, len(shared_slice_items(empty)), 0)
	arc_release(empty)
}

Owner :: struct {
	name:  string,
	order: ^[dynamic]string,
}

@(test)
port__shared_slice__last_release_drops_each_element_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	dropped := make([dynamic]string, context.temp_allocator)
	v := make([dynamic]Owner)
	append(&v, Owner{"a", &dropped}, Owner{"b", &dropped}, Owner{"c", &dropped})
	p := shared_slice_from_dynamic(v, proc(o: ^Owner) {append(o.order, o.name)})
	q := arc_clone(p)
	arc_release(p)
	testing.expect_value(t, len(dropped), 0)
	arc_release(q)
	testing.expect_value(t, len(dropped), 3)
	if len(dropped) == 3 {
		testing.expect_value(t, dropped[0], "a")
		testing.expect_value(t, dropped[1], "b")
		testing.expect_value(t, dropped[2], "c")
	}
}

// The strings are freed with the block's allocator, whatever the releasing
// thread's `context.allocator` is.
@(test)
port__shared_slice__elements_are_dropped_with_the_blocks_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	v := make([dynamic]string)
	append(&v, strings.clone("a"), strings.clone("b"))
	p := shared_slice_from_dynamic(v, proc(s: ^string) {delete(s^)})
	{
		context.allocator = mem.panic_allocator()
		arc_release(p)
	}
}

@(test)
port__shared_slice__header_and_items_are_aligned_on_any_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	backing: [512]u8
	arena: mem.Arena
	mem.arena_init(&arena, backing[:])
	a := mem.arena_allocator(&arena)
	_, _ = mem.alloc(1, 1, a) // leaves the arena's offset odd
	Wide :: struct #align (32) {
		x: u8,
	}
	p := shared_slice_create([]Wide{{1}, {2}}, allocator = a)
	testing.expect_value(t, uintptr(p) % align_of(Shared_Slice(Wide)), 0)
	testing.expect_value(t, uintptr(raw_data(p.items)) % 32, 0)
	testing.expect_value(t, p.items[1].x, 2)
	arc_release(p)
	q := shared_slice_create([]u8{7}, allocator = a)
	testing.expect_value(t, uintptr(q) % align_of(Shared_Slice(u8)), 0)
	testing.expect_value(t, shared_slice_items(q)[0], 7)
	arc_release(q)
}
