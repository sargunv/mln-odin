#+test
#+private file
package mln_third_party_serde_json

import "core:strings"
import "core:testing"

import "mln:support/testkit"

keys :: proc(object: Object) -> string {
	b := strings.builder_make(context.temp_allocator)
	for m in object {
		strings.write_string(&b, m.key)
	}
	return strings.to_string(b)
}

new_object :: proc(names: string) -> Object {
	object := object_make()
	for i in 0 ..< len(names) {
		object_insert(&object, strings.clone(names[i:i + 1]), u64(i))
	}
	return object
}

@(test)
port__map__insert_keeps_insertion_order_and_replaces_in_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	object := new_object("cab")
	defer object_destroy(&object)
	testing.expect_value(t, keys(object), "cab")
	old, replaced := object_insert(&object, strings.clone("a"), value_from_str("new"))
	testing.expect(t, replaced && value_equal(old, u64(1)))
	testing.expect_value(t, keys(object), "cab")
	v, ok := object_get(object, "a")
	testing.expect(t, ok && value_equal(v, "new"))
	testing.expect(t, object_contains_key(object, "b"))
	testing.expect(t, !object_contains_key(object, "z"))
	_, found := object_get(object, "z")
	testing.expect(t, !found)
}

@(test)
port__map__remove_swaps_and_shift_remove_keeps_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	object := new_object("abcd")
	defer object_destroy(&object)
	v, ok := object_remove(&object, "a")
	testing.expect(t, ok && value_equal(v, u64(0)))
	testing.expect_value(t, keys(object), "dbc")
	v, ok = object_shift_remove(&object, "d")
	testing.expect(t, ok && value_equal(v, u64(3)))
	testing.expect_value(t, keys(object), "bc")
	_, ok = object_swap_remove(&object, "zz")
	testing.expect(t, !ok)
	_, ok = object_shift_remove(&object, "zz")
	testing.expect(t, !ok)
	removed, _ := object_swap_remove(&object, "c")
	testing.expect(t, value_equal(removed, u64(2)))
	testing.expect_value(t, keys(object), "b")
}

@(test)
port__map__entry_or_insert_adds_only_missing_keys :: proc(t: ^testing.T) {
	testkit.begin(t)
	object := new_object("ab")
	defer object_destroy(&object)
	existing := object_entry_or_insert(&object, strings.clone("a"), value_from_str("dropped"))
	testing.expect(t, value_equal(existing^, u64(0)))
	added := object_entry_or_insert(&object, strings.clone("type"), value_from_str("vector"))
	testing.expect(t, value_equal(added^, "vector"))
	testing.expect_value(t, keys(object), "abtype")
	p := object_member(&object, "b")
	p^ = true
	testing.expect(t, value_equal(value_index(Value(object), "b"), true))
	testing.expect(t, object_member(&object, "zz") == nil)
}

@(test)
port__map__extend_and_from_iter_insert_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	object := new_object("ab")
	defer object_destroy(&object)
	other := new_object("cad")
	object_extend(&object, &other)
	testing.expect_value(t, keys(object), "abcd")
	a, _ := object_get(object, "a")
	testing.expect(t, value_equal(a, u64(1)))
	testing.expect_value(t, len(other), 0)

	members := []Member {
		{strings.clone("x"), u64(1)},
		{strings.clone("y"), value_from_str("s")},
		{strings.clone("x"), value_from_str("last")},
	}
	collected := object_from_iter(members)
	defer object_destroy(&collected)
	testing.expect_value(t, keys(collected), "xy")
	x, _ := object_get(collected, "x")
	testing.expect(t, value_equal(x, "last"))
	object_destroy(&collected)
	object_destroy(&collected)
}
