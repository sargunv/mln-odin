#+test
#+private file
package mln_third_party_i_key_sort

import "core:slice"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

@(test)
port__sort__serial__slice_one_key__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 10)
}

@(test)
port__sort__serial__slice_one_key__tests__test_1x :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 18)
}

@(test)
port__sort__serial__slice_one_key__tests__test_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 100)
}

@(test)
port__sort__serial__slice_one_key__tests__test_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 1_000)
}

@(test)
port__sort__serial__slice_one_key__tests__test_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 10_000)
}

@(test)
port__sort__serial__slice_one_key__tests__test_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 100_000)
}

@(test)
port__sort__serial__slice_one_key__tests__test_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test(t, 1_000_000)
}

test :: proc(t: ^testing.T, count: int) {
	org := make([dynamic]int, 0, count)
	defer delete(org)
	for i := count - 1; i >= 0; i -= 1 {
		append(&org, i)
	}
	arr := slice.clone(org[:])
	defer delete(arr)
	buf := make([dynamic]int)
	defer delete(buf)
	bin_sort_by_one_key_and_uninit_buffer(arr, &buf, proc(a: ^int) -> int {return a^}, {})
	support.sort_unstable(org[:])
	testing.expect(t, slice.equal(arr, org[:]))
}
