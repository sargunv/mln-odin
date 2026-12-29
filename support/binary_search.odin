package mln_support

import "base:intrinsics"
import "core:slice"

// Binary searches that probe the same elements for every slice of a length: the
// range is halved without stopping at an equal element. Which one of several
// equal elements they find, and where a search of an unsorted slice ends, is
// part of what callers see. core:slice's `binary_search_by` finds the first
// equal one.

// The index of an element for which `f` gives `.Equal`, the last one probed if
// there are several; not found, the index at which `key` would be inserted.
// `f(item, key)` orders the item against the key.
@(require_results)
binary_search_by :: proc(s: []$T, key: $K, f: proc(item: T, key: K) -> slice.Ordering) -> (index: int, found: bool) {
	size := len(s)
	if size == 0 {
		return 0, false
	}
	base := 0
	for size > 1 {
		half := size / 2
		mid := base + half
		cmp := f(s[mid], key)
		base = base if cmp == .Greater else mid
		size -= half
	}
	cmp := f(s[base], key)
	if cmp == .Equal {
		return base, true
	}
	return base + int(cmp == .Less), false
}

// `binary_search_by` with the order of `<`.
@(require_results)
binary_search :: proc(s: []$T, x: T) -> (index: int, found: bool) where intrinsics.type_is_ordered(T) {
	when intrinsics.type_is_string(T) {
		return binary_search_by(s, x, string_cmp)
	} else {
		return binary_search_by(s, x, proc(item, x: T) -> slice.Ordering {return slice.cmp(item, x)})
	}
}

// `binary_search_by` that compares `f(item)` with `key` by `<`.
@(require_results)
binary_search_by_key :: proc(
	s: []$T,
	key: $K,
	f: proc(item: T) -> K,
) -> (
	index: int,
	found: bool,
) where intrinsics.type_is_ordered(K) {
	size := len(s)
	if size == 0 {
		return 0, false
	}
	base := 0
	for size > 1 {
		half := size / 2
		mid := base + half
		if !(f(s[mid]) > key) {
			base = mid
		}
		size -= half
	}
	k := f(s[base])
	if k == key {
		return base, true
	}
	return base + int(k < key), false
}
