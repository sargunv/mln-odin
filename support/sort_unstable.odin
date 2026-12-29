package mln_support

import "base:intrinsics"
import "core:slice"

// Unstable sorts and selections that order equal elements in one fixed way:
// which of several equal elements comes first is part of what these return, and
// that order reaches rendered images, whose expected files pin it. core:slice's
// sorts order ties differently. The algorithm is ipnsort: a quicksort with
// small sorts at its leaves, which falls back to heapsort.
//
// It picks its partition and its small sort by facts about the elements, and
// each choice orders ties its own way. `Sort_Element` gives these facts for the
// element type that the pinned order was made with; the zero value takes
// `size_of(T)` and a type of plain values, which is right for scalars and small
// structs of them. Elements that never tie sort the same whatever it says.
// Where they can tie, pass what differs from Odin's: a string counts 24 bytes
// there and has 16 here, and a type that owns memory is `not_copy`:
// `support.sort_unstable_by_key(items, key, {size = 32, not_copy = true})`.
//
// A comparator that is not a strict weak order leaves the slice a permutation
// of its input in an unspecified order.
Sort_Element :: struct {
	size:       int, // 0 takes `size_of(T)`
	not_copy:   bool, // the pinned order is of a type that is not copied as plain bytes, as one that owns something
	not_freeze: bool, // the pinned order is of a type that holds an atomic, a lock or another field written through shared pointers
}

// Sorts ascending by `<`.
sort_unstable :: proc(s: []$T, elem := Sort_Element{}) where intrinsics.type_is_ordered(T) {
	unit: u8
	ipnsort_entry(s, &unit, proc(_: ^u8, a, b: ^T) -> bool {return a^ < b^}, elem)
}

// Sorts by whether one element orders before another.
sort_unstable_by :: proc(s: []$T, less: proc(a, b: T) -> bool, elem := Sort_Element{}) {
	f := less
	ipnsort_entry(s, &f, proc(f: ^proc(a, b: T) -> bool, a, b: ^T) -> bool {return f^(a^, b^)}, elem)
}

sort_unstable_by_cmp :: proc(s: []$T, cmp: proc(a, b: T) -> slice.Ordering, elem := Sort_Element{}) {
	f := cmp
	ipnsort_entry(
		s,
		&f,
		proc(f: ^proc(a, b: T) -> slice.Ordering, a, b: ^T) -> bool {return f^(a^, b^) == .Less},
		elem,
	)
}

// Sorts by `key(a) < key(b)`, calling `key` for both in every comparison.
sort_unstable_by_key :: proc(
	s: []$T,
	key: proc(x: T) -> $K,
	elem := Sort_Element{},
) where intrinsics.type_is_ordered(K) {
	f := key
	ipnsort_entry(s, &f, proc(f: ^proc(x: T) -> K, a, b: ^T) -> bool {
			ka := f^(a^)
			kb := f^(b^)
			return ka < kb
		}, elem)
}

// `sort_unstable_by` with captures: `data` is passed to every `less` call.
sort_unstable_by_with_data :: proc(
	s: []$T,
	less: proc(a, b: T, data: rawptr) -> bool,
	data: rawptr,
	elem := Sort_Element{},
) {
	env := Sort_Less_Env(T){less, data}
	ipnsort_entry(s, &env, proc(e: ^Sort_Less_Env(T), a, b: ^T) -> bool {return e.less(a^, b^, e.data)}, elem)
}

// `sort_unstable_by_cmp` with captures: `data` is passed to every `cmp` call.
sort_unstable_by_cmp_with_data :: proc(
	s: []$T,
	cmp: proc(a, b: T, data: rawptr) -> slice.Ordering,
	data: rawptr,
	elem := Sort_Element{},
) {
	env := Sort_Cmp_Env(T){cmp, data}
	ipnsort_entry(s, &env, proc(e: ^Sort_Cmp_Env(T), a, b: ^T) -> bool {return e.cmp(a^, b^, e.data) == .Less}, elem)
}

// Reorders `s` so that `s[index]` is the element a sort would put there,
// everything before it orders no later and everything after it no earlier. When
// `index` is not in `s`, `s` is left as it is and `ok` is false.
select_nth_unstable_by :: proc(
	s: []$T,
	index: int,
	less: proc(a, b: T) -> bool,
	elem := Sort_Element{},
) -> (
	ok: bool,
) {
	f := less
	return partition_at_index(
		s,
		index,
		&f,
		proc(f: ^proc(a, b: T) -> bool, a, b: ^T) -> bool {return f^(a^, b^)},
		elem,
	)
}

// `select_nth_unstable_by` with captures: `data` is passed to every `less` call.
select_nth_unstable_by_with_data :: proc(
	s: []$T,
	index: int,
	less: proc(a, b: T, data: rawptr) -> bool,
	data: rawptr,
	elem := Sort_Element{},
) -> (
	ok: bool,
) {
	env := Sort_Less_Env(T){less, data}
	return partition_at_index(
		s,
		index,
		&env,
		proc(e: ^Sort_Less_Env(T), a, b: ^T) -> bool {return e.less(a^, b^, e.data)},
		elem,
	)
}

select_nth_unstable_by_cmp :: proc(
	s: []$T,
	index: int,
	cmp: proc(a, b: T) -> slice.Ordering,
	elem := Sort_Element{},
) -> (
	ok: bool,
) {
	f := cmp
	return partition_at_index(
		s,
		index,
		&f,
		proc(f: ^proc(a, b: T) -> slice.Ordering, a, b: ^T) -> bool {return f^(a^, b^) == .Less},
		elem,
	)
}

select_nth_unstable_by_key :: proc(
	s: []$T,
	index: int,
	key: proc(x: T) -> $K,
	elem := Sort_Element{},
) -> (
	ok: bool,
) where intrinsics.type_is_ordered(K) {
	f := key
	return partition_at_index(s, index, &f, proc(f: ^proc(x: T) -> K, a, b: ^T) -> bool {
			ka := f^(a^)
			kb := f^(b^)
			return ka < kb
		}, elem)
}

@(private)
Sort_Less_Env :: struct($T: typeid) {
	less: proc(a, b: T, data: rawptr) -> bool,
	data: rawptr,
}

@(private)
Sort_Cmp_Env :: struct($T: typeid) {
	cmp:  proc(a, b: T, data: rawptr) -> slice.Ordering,
	data: rawptr,
}

// How elements of a type are sorted once few are left.
@(private = "file")
Small_Sort :: enum u8 {
	Fallback, // insertion sort up to 16 elements
	General, // `small_sort_general` up to 32 elements
	Network, // `small_sort_network` up to 32 elements
}

@(private = "file")
Sort_Plan :: struct {
	small:     Small_Sort,
	threshold: int, // the most elements that the small sort takes
	presort8:  bool, // `small_sort_general` presorts with `sort8_stable` (size <= 16)
	hoare:     bool, // `partition_hoare_branchy_cyclic` (size > 96), else Lomuto
}

@(private)
MAX_LEN_ALWAYS_INSERTION_SORT :: 20
@(private)
SMALL_SORT_FALLBACK_THRESHOLD :: 16
@(private)
SMALL_SORT_GENERAL_THRESHOLD :: 32
@(private)
SMALL_SORT_GENERAL_SCRATCH_LEN :: SMALL_SORT_GENERAL_THRESHOLD + 16
@(private = "file")
SMALL_SORT_NETWORK_THRESHOLD :: 32
@(private = "file")
SMALL_SORT_NETWORK_SCRATCH_LEN :: SMALL_SORT_NETWORK_THRESHOLD
@(private = "file")
MAX_STACK_ARRAY_SIZE :: 4096
@(private = "file")
MAX_BRANCHLESS_PARTITION_SIZE :: 96
@(private)
PSEUDO_MEDIAN_REC_THRESHOLD :: 64
@(private = "file")
SELECT_INSERTION_SORT_THRESHOLD :: 16

@(private = "file")
sort_plan :: proc "contextless" ($T: typeid, elem: Sort_Element) -> (plan: Sort_Plan) {
	size := elem.size if elem.size > 0 else size_of(T)
	switch {
	case elem.not_freeze:
		plan.small = .Fallback
	case !elem.not_copy && size <= 8 && size * SMALL_SORT_NETWORK_SCRATCH_LEN <= MAX_STACK_ARRAY_SIZE:
		plan.small = .Network
	case size * SMALL_SORT_GENERAL_SCRATCH_LEN <= MAX_STACK_ARRAY_SIZE:
		plan.small = .General
	case:
		plan.small = .Fallback
	}
	plan.threshold = SMALL_SORT_FALLBACK_THRESHOLD if plan.small == .Fallback else SMALL_SORT_GENERAL_THRESHOLD
	plan.presort8 = size <= 16
	plan.hoare = size > MAX_BRANCHLESS_PARTITION_SIZE
	return
}

@(private = "file")
ipnsort_entry :: proc(v: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool, elem: Sort_Element) {
	if (elem.size if elem.size > 0 else size_of(T)) == 0 {
		return // zero-sized elements are all equal
	}
	if len(v) < 2 {
		return
	}
	if len(v) <= MAX_LEN_ALWAYS_INSERTION_SORT {
		insertion_sort_shift_left(v, 1, ctx, less)
		return
	}
	plan := sort_plan(T, elem)
	ipnsort(v, ctx, less, &plan)
}

@(private = "file")
ipnsort :: proc(v: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool, plan: ^Sort_Plan) {
	run_len, was_reversed := find_existing_run(v, ctx, less)
	if run_len == len(v) {
		if was_reversed {
			slice.reverse(v)
		}
		return
	}
	// Limit the number of imbalanced partitions to `2 * floor(log2(len))`.
	limit := 2 * ilog2(len(v) | 1)
	quicksort(v, nil, limit, ctx, less, plan)
}

@(private)
ilog2 :: proc "contextless" (x: int) -> u32 {
	return u32(63 - intrinsics.count_leading_zeros(u64(x)))
}

// The length of the sorted run at the start, and whether it is strictly
// descending.
@(private)
find_existing_run :: proc(
	v: []$T,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
) -> (
	run_len: int,
	strictly_descending: bool,
) {
	n := len(v)
	if n < 2 {
		return n, false
	}
	run_len = 2
	strictly_descending = less(ctx, &v[1], &v[0])
	if strictly_descending {
		for run_len < n && less(ctx, &v[run_len], &v[run_len - 1]) {
			run_len += 1
		}
	} else {
		for run_len < n && !less(ctx, &v[run_len], &v[run_len - 1]) {
			run_len += 1
		}
	}
	return
}

// Sorts `v`, allowing `limit` imbalanced partitions. `ancestor_pivot` is the
// element just before `v` in the original slice, if any.
@(private = "file")
quicksort :: proc(
	v: []$T,
	ancestor_pivot: ^T,
	limit: u32,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
	plan: ^Sort_Plan,
) {
	v, ancestor_pivot, limit := v, ancestor_pivot, limit
	for {
		if len(v) <= plan.threshold {
			small_sort(v, ctx, less, plan)
			return
		}
		// Too many bad pivots: heapsort keeps the worst case O(n log n).
		if limit == 0 {
			heapsort(v, ctx, less)
			return
		}
		limit -= 1

		pivot_pos := choose_pivot(v, ctx, less)

		// A pivot equal to the predecessor is the smallest element: split
		// off the elements equal to it and go on with the greater ones.
		if ancestor_pivot != nil && !less(ctx, ancestor_pivot, &v[pivot_pos]) {
			num_lt := partition(v, pivot_pos, true, ctx, less, plan)
			v = v[num_lt + 1:]
			ancestor_pivot = nil
			continue
		}

		num_lt := partition(v, pivot_pos, false, ctx, less, plan)
		left := v[:num_lt]
		pivot := &v[num_lt]
		right := v[num_lt + 1:]

		quicksort(left, ancestor_pivot, limit, ctx, less, plan)

		v = right
		ancestor_pivot = pivot
	}
}

// Moves the elements that order before `v[pivot]` to the front, then the pivot,
// and returns their count. With `less_or_equal` it is the elements that do not
// order after the pivot.
@(private = "file")
partition :: proc(
	v: []$T,
	pivot: int,
	less_or_equal: bool,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
	plan: ^Sort_Plan,
) -> int {
	if len(v) == 0 {
		return 0
	}
	v[0], v[pivot] = v[pivot], v[0]
	rest := v[1:]
	num_lt :=
		partition_hoare_branchy_cyclic(rest, &v[0], less_or_equal, ctx, less) if plan.hoare else partition_lomuto_branchless_cyclic(rest, &v[0], less_or_equal, ctx, less)
	v[0], v[num_lt] = v[num_lt], v[0]
	return num_lt
}

@(private = "file")
partition_test :: #force_inline proc(
	elem, pivot: ^$T,
	less_or_equal: bool,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
) -> bool {
	return !less(ctx, pivot, elem) if less_or_equal else less(ctx, elem, pivot)
}

// A Lomuto partition whose swaps form one cycle through a gap, opened by
// lifting out `v[0]` and closed with it at the end.
@(private = "file")
partition_lomuto_branchless_cyclic :: proc(
	v: []$T,
	pivot: ^T,
	less_or_equal: bool,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
) -> int {
	n := len(v)
	if n == 0 {
		return 0
	}
	gap_value := v[0]
	gap_pos := 0
	num_lt := 0
	for right in 1 ..< n {
		right_is_lt := partition_test(&v[right], pivot, less_or_equal, ctx, less)
		v[gap_pos] = v[num_lt]
		v[num_lt] = v[right]
		gap_pos = right
		num_lt += int(right_is_lt)
	}
	right_is_lt := partition_test(&gap_value, pivot, less_or_equal, ctx, less)
	v[gap_pos] = v[num_lt]
	v[num_lt] = gap_value
	num_lt += int(right_is_lt)
	return num_lt
}

// A Hoare partition, for elements over 96 bytes, whose out-of-place pairs move
// through one gap.
@(private = "file")
partition_hoare_branchy_cyclic :: proc(
	v: []$T,
	pivot: ^T,
	less_or_equal: bool,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
) -> int {
	n := len(v)
	if n == 0 {
		return 0
	}
	left := 0
	right := n
	has_gap := false
	gap_pos := 0
	gap_value: T
	for {
		// The first element that does not order before the pivot.
		for left < right && partition_test(&v[left], pivot, less_or_equal, ctx, less) {
			left += 1
		}
		// The last element that orders before it.
		for {
			right -= 1
			if left >= right || partition_test(&v[right], pivot, less_or_equal, ctx, less) {
				break
			}
		}
		if left >= right {
			break
		}
		if !has_gap {
			has_gap = true
			gap_value = v[left]
		} else {
			v[gap_pos] = v[left]
		}
		gap_pos = right
		v[left] = v[right]
		left += 1
	}
	if has_gap {
		v[gap_pos] = gap_value
	}
	return left
}

@(private = "file")
heapsort :: proc(v: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) {
	n := len(v)
	for i := n + n / 2 - 1; i >= 0; i -= 1 {
		sift_idx := 0
		if i >= n {
			sift_idx = i - n
		} else {
			v[0], v[i] = v[i], v[0]
		}
		sift_down(v[:min(i, n)], sift_idx, ctx, less)
	}
}

// Restores the max-heap `v`, in which only `v[node]` may be less than its
// children.
@(private = "file")
sift_down :: proc(v: []$T, node: int, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) {
	node := node
	n := len(v)
	for {
		child := 2 * node + 1
		if child >= n {
			break
		}
		if child + 1 < n {
			child += int(less(ctx, &v[child], &v[child + 1]))
		}
		if !less(ctx, &v[node], &v[child]) {
			break
		}
		v[node], v[child] = v[child], v[node]
		node = child
	}
}

// The index of a pivot for `v`, of 8 elements or more: the median of three, or
// a recursive pseudomedian of more in a long slice.
@(private)
choose_pivot :: proc(v: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) -> int {
	len_div_8 := len(v) / 8
	a := 0
	b := len_div_8 * 4
	c := len_div_8 * 7
	if len(v) < PSEUDO_MEDIAN_REC_THRESHOLD {
		return median3(v, a, b, c, ctx, less)
	}
	return median3_rec(v, a, b, c, len_div_8, ctx, less)
}

@(private)
median3_rec :: proc(v: []$T, a, b, c_, n: int, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) -> int {
	a, b, c_ := a, b, c_
	if n * 8 >= PSEUDO_MEDIAN_REC_THRESHOLD {
		n8 := n / 8
		a = median3_rec(v, a, a + n8 * 4, a + n8 * 7, n8, ctx, less)
		b = median3_rec(v, b, b + n8 * 4, b + n8 * 7, n8, ctx, less)
		c_ = median3_rec(v, c_, c_ + n8 * 4, c_ + n8 * 7, n8, ctx, less)
	}
	return median3(v, a, b, c_, ctx, less)
}

@(private)
median3 :: proc(v: []$T, a, b, c_: int, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) -> int {
	x := less(ctx, &v[a], &v[b])
	y := less(ctx, &v[a], &v[c_])
	if x == y {
		// Both false: b, c <= a, take max(b, c); both true: a < b, c, take
		// min(b, c). XOR with x picks which.
		z := less(ctx, &v[b], &v[c_])
		return c_ if z != x else b
	}
	// c <= a < b or b <= a < c.
	return a
}

@(private = "file")
small_sort :: proc(v: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool, plan: ^Sort_Plan) {
	switch plan.small {
	case .Fallback:
		if len(v) >= 2 {
			insertion_sort_shift_left(v, 1, ctx, less)
		}
	case .General:
		small_sort_general(v, ctx, less, plan)
	case .Network:
		small_sort_network(v, ctx, less)
	}
}

// Presorts the two halves in a scratch on the stack, extends them by insertion,
// and merges them back from both ends.
@(private = "file")
small_sort_general :: proc(v: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool, plan: ^Sort_Plan) {
	n := len(v)
	if n < 2 {
		return
	}
	scratch_array: [SMALL_SORT_GENERAL_SCRATCH_LEN]T = ---
	scratch := scratch_array[:]
	len_div_2 := n / 2

	// Until the final merge `v` is only read, so a comparator fault before
	// it leaves `v` as it was.
	presorted_len := 1
	if plan.presort8 && n >= 16 {
		if !sort8_stable(v, scratch, scratch[n:], ctx, less) ||
		   !sort8_stable(v[len_div_2:], scratch[len_div_2:], scratch[n + 8:], ctx, less) {
			return
		}
		presorted_len = 8
	} else if n >= 8 {
		sort4_stable(v, scratch, ctx, less)
		sort4_stable(v[len_div_2:], scratch[len_div_2:], ctx, less)
		presorted_len = 4
	} else {
		scratch[0] = v[0]
		scratch[len_div_2] = v[len_div_2]
	}

	for offset in ([2]int{0, len_div_2}) {
		src := v[offset:]
		dst := scratch[offset:]
		desired_len := len_div_2 if offset == 0 else n - len_div_2
		for i in presorted_len ..< desired_len {
			dst[i] = src[i]
			insert_tail(dst, i, ctx, less)
		}
	}

	if !bidirectional_merge(scratch[:n], v, ctx, less) {
		// The scratch is a permutation of `v`.
		copy(v, scratch[:n])
	}
}

// Sorts the halves of `v`, or all of it when it is short, and merges them.
@(private = "file")
small_sort_network :: proc(v: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) {
	n := len(v)
	if n < 2 {
		return
	}
	if n < 18 {
		small_sort_network_region(v, ctx, less)
		return
	}
	small_sort_network_region(v[:n / 2], ctx, less)
	small_sort_network_region(v[n / 2:], ctx, less)

	scratch: [SMALL_SORT_NETWORK_SCRATCH_LEN]T = ---
	if bidirectional_merge(v, scratch[:n], ctx, less) {
		copy(v, scratch[:n])
	}
}

// Sorts `v`, which is not empty: a network for its first 9 or 13 elements,
// insertion for the rest.
@(private = "file")
small_sort_network_region :: proc(v: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) {
	presorted_len := 1
	if len(v) >= 13 {
		sorting_network(v, sort13_optimal[:], ctx, less)
		presorted_len = 13
	} else if len(v) >= 9 {
		sorting_network(v, sort9_optimal[:], ctx, less)
		presorted_len = 9
	}
	insertion_sort_shift_left(v, presorted_len, ctx, less)
}

// Swaps `v[a]` and `v[b]` for each pair of `network` when `v[b]` orders before
// `v[a]`.
@(private = "file")
sorting_network :: proc(v: []$T, network: [][2]u8, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) {
	for pair in network {
		a, b := int(pair[0]), int(pair[1])
		if less(ctx, &v[b], &v[a]) {
			v[a], v[b] = v[b], v[a]
		}
	}
}

// Sorts 9 elements (bertdobbelaere.github.io/sorting_networks.html).
@(private = "file", rodata)
sort9_optimal := [?][2]u8 {
	{0, 3},
	{1, 7},
	{2, 5},
	{4, 8},
	{0, 7},
	{2, 4},
	{3, 8},
	{5, 6},
	{0, 2},
	{1, 3},
	{4, 5},
	{7, 8},
	{1, 4},
	{3, 6},
	{5, 7},
	{0, 1},
	{2, 4},
	{3, 5},
	{6, 8},
	{2, 3},
	{4, 5},
	{6, 7},
	{1, 2},
	{3, 4},
	{5, 6},
}

// Sorts 13 elements.
@(private = "file", rodata)
sort13_optimal := [?][2]u8 {
	{0, 12},
	{1, 10},
	{2, 9},
	{3, 7},
	{5, 11},
	{6, 8},
	{1, 6},
	{2, 3},
	{4, 11},
	{7, 9},
	{8, 10},
	{0, 4},
	{1, 2},
	{3, 6},
	{7, 8},
	{9, 10},
	{11, 12},
	{4, 6},
	{5, 9},
	{8, 11},
	{10, 12},
	{0, 5},
	{3, 8},
	{4, 7},
	{6, 11},
	{9, 10},
	{0, 1},
	{2, 5},
	{6, 9},
	{7, 8},
	{10, 11},
	{1, 3},
	{2, 4},
	{5, 6},
	{9, 10},
	{1, 2},
	{3, 4},
	{5, 7},
	{6, 8},
	{2, 3},
	{4, 5},
	{6, 7},
	{8, 9},
	{3, 4},
	{5, 6},
}

// Sorts `v[:tail + 1]`, of which `v[:tail]` is sorted.
@(private)
insert_tail :: proc(v: []$T, tail: int, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) {
	sift := tail - 1
	if !less(ctx, &v[tail], &v[sift]) {
		return
	}
	tmp := v[tail]
	gap := tail
	for {
		v[gap] = v[sift]
		gap = sift
		if sift == 0 {
			break
		}
		sift -= 1
		if !less(ctx, &tmp, &v[sift]) {
			break
		}
	}
	v[gap] = tmp
}

// Sorts `v`, of which `v[:offset]` is sorted; `offset` is 1 to `len(v)`.
@(private)
insertion_sort_shift_left :: proc(v: []$T, offset: int, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) {
	for tail in offset ..< len(v) {
		insert_tail(v, tail, ctx, less)
	}
}

// Sorts `src[:4]` into `dst[:4]` with five comparisons, copying each element
// once.
@(private)
sort4_stable :: proc(src, dst: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) {
	// Stably create two pairs a <= b and c <= d.
	c1 := less(ctx, &src[1], &src[0])
	c2 := less(ctx, &src[3], &src[2])
	a := int(c1)
	b := int(!c1)
	c := 2 + int(c2)
	d := 2 + int(!c2)

	// Compare (a, c) and (b, d) for the min and max; the two left over keep
	// their stable order.
	c3 := less(ctx, &src[c], &src[a])
	c4 := less(ctx, &src[d], &src[b])
	lowest := c if c3 else a
	highest := b if c4 else d
	unknown_left := a if c3 else (c if c4 else b)
	unknown_right := d if c4 else (b if c3 else c)

	c5 := less(ctx, &src[unknown_right], &src[unknown_left])
	lo := unknown_right if c5 else unknown_left
	hi := unknown_left if c5 else unknown_right

	dst[0] = src[lowest]
	dst[1] = src[lo]
	dst[2] = src[hi]
	dst[3] = src[highest]
}

// Sorts `src[:8]` into `dst[:8]` through `scratch[:8]`. False when the
// comparator is not a total order.
@(private)
sort8_stable :: proc(src, dst, scratch: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) -> bool {
	sort4_stable(src, scratch, ctx, less)
	sort4_stable(src[4:], scratch[4:], ctx, less)
	return bidirectional_merge(scratch[:8], dst, ctx, less)
}

// Merges the sorted halves of `src` into `dst`, from the front and the back at
// once. False when the comparator is not a total order, leaving `dst` partly
// written.
@(private)
bidirectional_merge :: proc(src, dst: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) -> bool {
	n := len(src)
	len_div_2 := n / 2

	left := 0
	right := len_div_2
	out := 0
	left_rev := len_div_2 - 1
	right_rev := n - 1
	out_rev := n - 1

	for _ in 0 ..< len_div_2 {
		// The lesser of the two fronts.
		is_l := !less(ctx, &src[right], &src[left])
		dst[out] = src[left] if is_l else src[right]
		right += int(!is_l)
		left += int(is_l)
		out += 1

		// The greater of the two backs.
		is_l = !less(ctx, &src[right_rev], &src[left_rev])
		dst[out_rev] = src[right_rev] if is_l else src[left_rev]
		right_rev -= int(is_l)
		left_rev -= int(!is_l)
		out_rev -= 1
	}

	left_end := left_rev + 1
	right_end := right_rev + 1

	// Odd length: one element is left over.
	if n % 2 != 0 {
		left_nonempty := left < left_end
		dst[out] = src[left] if left_nonempty else src[right]
		left += int(left_nonempty)
		right += int(!left_nonempty)
	}

	return left == left_end && right == right_end
}

@(private = "file")
partition_at_index :: proc(
	v: []$T,
	index: int,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
	elem: Sort_Element,
) -> (
	ok: bool,
) {
	n := len(v)
	if index < 0 || index >= n {
		return false
	}
	switch {
	case (elem.size if elem.size > 0 else size_of(T)) == 0:
	// zero-sized elements are all equal
	case index == n - 1:
		max_idx := max_index(v, ctx, less)
		v[max_idx], v[index] = v[index], v[max_idx]
	case index == 0:
		min_idx := min_index(v, ctx, less)
		v[min_idx], v[index] = v[index], v[min_idx]
	case:
		plan := sort_plan(T, elem)
		partition_at_index_loop(v, index, nil, ctx, less, &plan)
	}
	return true
}

// Quickselect with the pivots of the sort; after 16 partitions, the median of
// medians.
@(private = "file")
partition_at_index_loop :: proc(
	v: []$T,
	index: int,
	ancestor_pivot: ^T,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
	plan: ^Sort_Plan,
) {
	v, index, ancestor_pivot := v, index, ancestor_pivot
	limit := 16
	for {
		if len(v) <= SELECT_INSERTION_SORT_THRESHOLD {
			if len(v) >= 2 {
				insertion_sort_shift_left(v, 1, ctx, less)
			}
			return
		}
		if limit == 0 {
			median_of_medians(v, index, ctx, less, plan)
			return
		}
		limit -= 1

		pivot_pos := choose_pivot(v, ctx, less)

		if ancestor_pivot != nil && !less(ctx, ancestor_pivot, &v[pivot_pos]) {
			num_lt := partition(v, pivot_pos, true, ctx, less, plan)
			mid := num_lt + 1
			if mid > index {
				return
			}
			v = v[mid:]
			index -= mid
			ancestor_pivot = nil
			continue
		}

		mid := partition(v, pivot_pos, false, ctx, less, plan)
		left := v[:mid]
		pivot := &v[mid]
		right := v[mid + 1:]

		if mid < index {
			v = right
			index -= mid + 1
			ancestor_pivot = pivot
		} else if mid > index {
			v = left
		} else {
			return
		}
	}
}

// The index of the first of the least elements.
@(private = "file")
min_index :: proc(v: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) -> int {
	best := 0
	for i in 1 ..< len(v) {
		if less(ctx, &v[i], &v[best]) {
			best = i
		}
	}
	return best
}

// The index of the last of the greatest elements.
@(private = "file")
max_index :: proc(v: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) -> int {
	best := 0
	for i in 1 ..< len(v) {
		if less(ctx, &v[best], &v[i]) {
			best = i
		}
	}
	return best
}

// Puts the element that a sort would put at `k`, less than `len(v)`, there, in
// linear time.
@(private = "file")
median_of_medians :: proc(v: []$T, k: int, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool, plan: ^Sort_Plan) {
	v, k := v, k
	for {
		if len(v) <= SELECT_INSERTION_SORT_THRESHOLD {
			if len(v) >= 2 {
				insertion_sort_shift_left(v, 1, ctx, less)
			}
			return
		}
		if k == len(v) - 1 {
			max_idx := max_index(v, ctx, less)
			v[max_idx], v[k] = v[k], v[max_idx]
			return
		} else if k == 0 {
			min_idx := min_index(v, ctx, less)
			v[min_idx], v[k] = v[k], v[min_idx]
			return
		}

		p := median_of_ninthers(v, ctx, less, plan)
		if p == k {
			return
		} else if p > k {
			v = v[:p]
		} else {
			v = v[p + 1:]
			k -= p + 1
		}
	}
}

// Partitions `v` around a median of ninthers and returns the pivot's final
// index.
@(private = "file")
median_of_ninthers :: proc(v: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool, plan: ^Sort_Plan) -> int {
	n := len(v)
	frac := n / 12 if n <= 1024 else n / 64 if n <= 128 * 1024 else n / 1024

	pivot := frac / 2
	lo := n / 2 - pivot
	hi := frac + lo
	gap := (n - 9 * frac) / 4
	a := lo - 4 * frac - gap
	b := hi + gap
	for i in lo ..< hi {
		ninther(v, a, i - frac, b, a + 1, i, b + 1, a + 2, i + frac, b + 2, ctx, less)
		a += 3
		b += 3
	}

	median_of_medians(v[lo:lo + frac], pivot, ctx, less, plan)
	return partition(v, lo + pivot, false, ctx, less, plan)
}

// Moves the median of nine elements to `v[e]`.
@(private = "file")
ninther :: proc(v: []$T, a, b, c_, d, e, f, g, h, i: int, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) {
	b, d, f, h := b, d, f, h
	b = median_idx(v, a, b, c_, ctx, less)
	h = median_idx(v, g, h, i, ctx, less)
	if less(ctx, &v[h], &v[b]) {
		b, h = h, b
	}
	if less(ctx, &v[f], &v[d]) {
		d, f = f, d
	}
	if less(ctx, &v[e], &v[d]) {
		// do nothing
	} else if less(ctx, &v[f], &v[e]) {
		d = f
	} else {
		if less(ctx, &v[e], &v[b]) {
			v[e], v[b] = v[b], v[e]
		} else if less(ctx, &v[h], &v[e]) {
			v[e], v[h] = v[h], v[e]
		}
		return
	}
	if less(ctx, &v[d], &v[b]) {
		d = b
	} else if less(ctx, &v[h], &v[d]) {
		d = h
	}
	v[d], v[e] = v[e], v[d]
}

// The index of the median of three elements.
@(private = "file")
median_idx :: proc(v: []$T, a, b, c_: int, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) -> int {
	a, c_ := a, c_
	if less(ctx, &v[c_], &v[a]) {
		a, c_ = c_, a
	}
	if less(ctx, &v[c_], &v[b]) {
		return c_
	}
	if less(ctx, &v[b], &v[a]) {
		return a
	}
	return b
}
