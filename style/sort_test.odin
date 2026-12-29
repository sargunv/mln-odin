#+test
#+private file
package mln_style

import "core:slice"
import "core:testing"
import "mln:support/testkit"

@(test)
sort__tests__sort_by_matches_the_standard_stable_sort :: proc(t: ^testing.T) {
	testkit.begin(t)
	Element :: struct {
		key:   u32,
		index: int,
	}
	// Lengths on both sides of `INLINE`, with many equal keys.
	for len_ in ([]int{0, 1, 2, 7, INLINE, INLINE + 1, 200}) {
		v := make([dynamic]Element, 0, len_)
		defer delete(v)
		for i in 0 ..< len_ {
			append(&v, Element{(u32(i) * 7919) % 5, i})
		}
		expected := slice.clone_to_dynamic(v[:])
		defer delete(expected)
		slice.sort_by_key(expected[:], proc(e: Element) -> u32 {return e.key})
		sorted := slice.clone_to_dynamic(v[:])
		defer delete(sorted)
		sort_by_key(sorted[:], proc(e: ^Element) -> u32 {return e.key})
		testing.expectf(t, slice.equal(sorted[:], expected[:]), "len %v", len_)

		indices := make([dynamic]int, 0, len_)
		defer delete(indices)
		for i := len_ - 1; i >= 0; i -= 1 {
			append(&indices, i)
		}
		sort_indices_by(indices[:], proc(a, b: int, v: ^[dynamic]Element) -> slice.Ordering {
				return slice.cmp(v[a].key, v[b].key)
			}, &v)
		expected_indices := make([dynamic]int, 0, len_)
		defer delete(expected_indices)
		for i := len_ - 1; i >= 0; i -= 1 {
			append(&expected_indices, i)
		}
		slice.sort_by_with_data(expected_indices[:], proc(a, b: int, user_data: rawptr) -> bool {
				v := (^[dynamic]Element)(user_data)
				return v[a].key < v[b].key
			}, &v)
		testing.expectf(t, slice.equal(indices[:], expected_indices[:]), "len %v", len_)
	}
}
