#+test
#+private file
package mln_third_party_i_key_sort

import "core:slice"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

@(test)
port__sort__serial__slice_two_keys_cmp__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 2)
}

@(test)
port__sort__serial__slice_two_keys_cmp__tests__test_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 5)
}

@(test)
port__sort__serial__slice_two_keys_cmp__tests__test_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 10)
}

@(test)
port__sort__serial__slice_two_keys_cmp__tests__test_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 20)
}

@(test)
port__sort__serial__slice_two_keys_cmp__tests__test_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 40)
}

@(test)
port__sort__serial__slice_two_keys_cmp__tests__test_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 100)
}

test :: proc(t: ^testing.T, count: int) {
	org := reversed_2d_array(count)
	defer delete(org, context.allocator)
	arr := slice.clone(org)
	defer delete(arr)
	buf := make([dynamic]Triple)
	defer delete(buf)
	bin_sort_by_two_keys_then_by_and_uninit_buffer(arr, &buf, triple_key_0, triple_key_1, triple_cmp_2, {})

	sort_triples(org)
	testing.expect(t, slice.equal(arr, org))
}

Triple :: struct {
	a: u32,
	b: i32,
	c: i32,
}

triple_key_0 :: proc(a: ^Triple) -> u32 {return a.a}
triple_key_1 :: proc(a: ^Triple) -> i32 {return a.b}
triple_cmp_2 :: proc(a, b: ^Triple) -> slice.Ordering {return slice.cmp(a.c, b.c)}

sort_triples :: proc(org: []Triple) {
	support.sort_unstable_by(org, proc(a, b: Triple) -> bool {
		if a.a != b.a {
			return a.a < b.a
		}
		if a.b != b.b {
			return a.b < b.b
		}
		return a.c < b.c
	})
}

reversed_2d_array :: proc(count: int) -> []Triple {
	arr := make([dynamic]Triple, 0, count * count * count)
	for i := u32(count); i > 0; i -= 1 {
		for x := i32(count) - 1; x >= 0; x -= 1 {
			for y := i32(count) - 1; y >= 0; y -= 1 {
				append(&arr, Triple{i - 1, x, y})
			}
		}
	}

	return arr[:]
}
