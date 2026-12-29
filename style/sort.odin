package mln_style

import "base:intrinsics"
import "core:slice"
import "mln:support"

// Stable sorts that share one compiled sort algorithm.
//
// A generic sort compiles again for each element type and comparison, several
// KiB of Wasm each. These sort a list of indices through one copy, and then
// move the elements into place. That costs an indirect call per comparison, so
// they are for sorts off the hot path, such as of a query's results, a style's
// images or a frame's few tiles, not of a tile's vertices. Sorts of up to 128
// elements allocate nothing (their indices sit in temp memory otherwise).

// The most elements whose indices a sort keeps on the stack (file docs).
@(private)
INLINE :: 128

// Sorts `v` by `compare`, keeping equal elements in their order, as
// `slice.sort_by` does (file docs). The second form gives `data` to each
// `compare`.
sort_by :: proc {
	sort_by_plain,
	sort_by_data,
}

sort_by_plain :: proc(v: []$T, compare: proc(a, b: ^T) -> slice.Ordering) {
	sort_by_data(v, proc(a, b: ^T, compare: proc(a, b: ^T) -> slice.Ordering) -> slice.Ordering {
			return compare(a, b)
		}, compare)
}

sort_by_data :: proc(v: []$T, compare: proc(a, b: ^T, data: $D) -> slice.Ordering, data: D) {
	if len(v) < 2 {
		return
	}
	inline: [INLINE]int
	order := inline[:len(v)] if len(v) <= INLINE else make([]int, len(v), context.temp_allocator)
	for &index, i in order {
		index = i
	}
	Items :: struct {
		v:       []T,
		compare: proc(a, b: ^T, data: D) -> slice.Ordering,
		data:    D,
	}
	items := Items{v, compare, data}
	sort_indices_by(order, proc(a, b: int, items: ^Items) -> slice.Ordering {
			return items.compare(&items.v[a], &items.v[b], items.data)
		}, &items)
	permute(v, order)
}

// Sorts `v` by the key `f` gives each element, keeping equal elements in
// their order, as `slice.sort_by_key` does (file docs). The second form
// gives `data` to each `f`.
sort_by_key :: proc {
	sort_by_key_plain,
	sort_by_key_data,
}

sort_by_key_plain :: proc(v: []$T, f: proc(item: ^T) -> $K) where intrinsics.type_is_ordered(K) {
	sort_by_data(v, proc(a, b: ^T, f: proc(item: ^T) -> K) -> slice.Ordering {
			return slice.cmp(f(a), f(b))
		}, f)
}

sort_by_key_data :: proc(v: []$T, f: proc(item: ^T, data: $D) -> $K, data: D) where intrinsics.type_is_ordered(K) {
	Key :: struct {
		f:    proc(item: ^T, data: D) -> K,
		data: D,
	}
	sort_by_data(v, proc(a, b: ^T, key: Key) -> slice.Ordering {
		return slice.cmp(key.f(a, key.data), key.f(b, key.data))
	}, Key{f, data})
}

// Sorts `indices` by `compare` of the indices and `data`, keeping equal ones
// in their order (file docs).
sort_indices_by :: proc(indices: []int, compare: proc(a, b: int, data: $D) -> slice.Ordering, data: D) {
	Compare :: struct {
		call: proc(a, b: int, data: D) -> slice.Ordering,
		data: D,
	}
	compare := Compare{compare, data}
	// `ok` is false for a `compare` that is no total order: `indices` is then
	// some permutation of itself.
	_ = support.sort_by_cmp_with_data(indices, proc(a, b: int, data: rawptr) -> slice.Ordering {
			compare := (^Compare)(data)
			return compare.call(a, b, compare.data)
		}, &compare)
}

// Moves the element at `order[i]` of `v` to `i`, for each `i`, following
// each cycle of the permutation once. `order` is left as `0..<len(v)`.
@(private = "file")
permute :: proc(v: []$T, order: []int) {
	for start in 0 ..< len(v) {
		// `v[place]` holds the element first at `start`, until the cycle
		// comes back to it.
		place := start
		for {
			from := order[place]
			order[place] = place
			if from == start {
				break
			}
			slice.swap(v, place, from)
			place = from
		}
	}
}
