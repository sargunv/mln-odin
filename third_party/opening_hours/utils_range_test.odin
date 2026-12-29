#+test
#+private file
package mln_third_party_opening_hours

import "core:slice"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

@(test)
port__utils__range__test__test_unions :: proc(t: ^testing.T) {
	testkit.begin(t)
	ranges := slice.clone_to_dynamic([]support.Range(int){{1, 5}, {0, 1}, {3, 7}, {8, 9}})
	union_ := ranges_union(ranges, slice.cmp_proc(int))
	defer delete(union_, context.allocator)
	testing.expect(t, slice.equal(union_, []support.Range(int){{0, 7}, {8, 9}}))
}

@(test)
port__utils__range__test__test_intersection :: proc(t: ^testing.T) {
	testkit.begin(t)
	cmp := slice.cmp_proc(int)
	testing.expect(
		t,
		testkit.maybe(range_intersection(support.Range(int){0, 1}, support.Range(int){1, 2}, cmp)) == nil,
	)
	r1, ok1 := range_intersection(support.Range(int){0, 3}, support.Range(int){1, 2}, cmp)
	testing.expect(t, ok1)
	testing.expect_value(t, r1, support.Range(int){1, 2})
	r2, ok2 := range_intersection(support.Range(int){0, 3}, support.Range(int){2, 4}, cmp)
	testing.expect(t, ok2)
	testing.expect_value(t, r2, support.Range(int){2, 3})
}
