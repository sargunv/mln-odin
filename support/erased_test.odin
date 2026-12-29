#+test
#+private file
package mln_support

import "core:testing"
import "mln:support/testkit"

Owned :: struct {
	text:  string, // Owned.
	drops: ^int,
}

owned_destroy :: proc(o: ^Owned) {
	delete(o.text)
	o.drops^ += 1
}

owned_make :: proc(drops: ^int) -> Owned {
	b := make([]u8, 3)
	copy(b, "abc")
	return {text = string(b), drops = drops}
}

@(test)
port__erased__owned_box_drops_once_and_downcasts_by_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := 0
	e := erased_make(owned_make(&drops), owned_destroy)
	o, ok := erased_get(e, Owned)
	testing.expect(t, ok)
	testing.expect_value(t, o.text, "abc")
	_, ok = erased_get(e, int)
	testing.expect(t, !ok)
	erased_destroy(&e)
	erased_destroy(&e) // zero now
	testing.expect_value(t, drops, 1)
	_, ok = erased_get(e, Owned)
	testing.expect(t, !ok)
}

@(test)
port__erased__borrowed_value_is_left_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := u32(5)
	e := erased_borrow(&x)
	p, ok := erased_get(e, u32)
	testing.expect(t, ok && p == &x)
	p^ = 6
	erased_destroy(&e)
	testing.expect_value(t, x, 6)
	plain := erased_make(u8(1)) // owns nothing: no destroy_value
	v, is_u8 := erased_get(plain, u8)
	testing.expect(t, is_u8 && v^ == 1)
	erased_destroy(&plain)
}

@(test)
port__erased__a_lent_value_is_an_any_of_its_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	e := erased_make(u32(5))
	defer erased_destroy(&e)
	lent := erased_lend(e)
	p, ok := &lent.(u32)
	testing.expect(t, ok && p == e.ptr)
	other, is_i32 := &lent.(i32)
	testing.expect(t, !is_i32 && other == nil)
	testing.expect(t, erased_lend({}) == nil)
}

@(test)
port__erased__arc_erased_drops_with_the_last_release :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := 0
	p := arc_erased_create(erased_make(owned_make(&drops), owned_destroy))
	q := arc_clone(p)
	o, ok := arc_erased_get(q, Owned)
	testing.expect(t, ok)
	testing.expect_value(t, o.text, "abc")
	_, ok = arc_erased_get(q, string)
	testing.expect(t, !ok)
	_, ok = arc_erased_get(nil, Owned)
	testing.expect(t, !ok)
	arc_release(p)
	testing.expect_value(t, drops, 0)
	arc_release(q)
	testing.expect_value(t, drops, 1)
}
