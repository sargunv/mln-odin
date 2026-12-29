#+test
#+private file
package mln_third_party_i_key_sort

import "core:slice"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

@(test)
port__sort__two_keys__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 2)
}

@(test)
port__sort__two_keys__tests__test_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 10)
}

@(test)
port__sort__two_keys__tests__test_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 30)
}

@(test)
port__sort__two_keys__tests__test_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 100)
}

@(test)
port__sort__two_keys__tests__test_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 300)
}

@(test)
port__sort__two_keys__tests__test_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 1000)
}

@(test)
port__sort__two_keys__tests__test_dynamic_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	for i in 0 ..< 100 {
		test(t, i)
	}
}

// The example of the proc's comment.
@(test)
port__sort__two_keys__doc_example :: proc(t: ^testing.T) {
	testkit.begin(t)
	v := []Pair{{2, 1}, {1, 2}, {1, 0}}
	sort_by_two_keys(v, pair_key_0, pair_key_1)
	testing.expect(t, slice.equal(v, []Pair{{1, 0}, {1, 2}, {2, 1}}))
}

test :: proc(t: ^testing.T, count: int) {
	org := reversed_2d_array(count)
	defer delete(org, context.allocator)
	arr1 := slice.clone(org)
	defer delete(arr1)
	arr2 := slice.clone(org)
	defer delete(arr2)
	sort_by_two_keys(arr1, pair_key_0, pair_key_1)
	sort_by_two_keys(arr2, pair_key_0, pair_key_1)
	sort_pairs(org)
	testing.expect(t, slice.equal(arr1, org))
	testing.expect(t, slice.equal(arr2, org))
}

Pair :: struct {
	a: i32,
	b: i32,
}

pair_key_0 :: proc(a: ^Pair) -> i32 {return a.a}
pair_key_1 :: proc(a: ^Pair) -> i32 {return a.b}
sort_pairs :: proc(org: []Pair) {
	support.sort_unstable_by(org, proc(a, b: Pair) -> bool {
		if a.a != b.a {
			return a.a < b.a
		}
		return a.b < b.b
	})
}

reversed_2d_array :: proc(count: int) -> []Pair {
	arr := make([dynamic]Pair, 0, count * count)
	for x := i32(count) - 1; x >= 0; x -= 1 {
		for y := i32(count) - 1; y >= 0; y -= 1 {
			append(&arr, Pair{x, y})
		}
	}

	return arr[:]
}
