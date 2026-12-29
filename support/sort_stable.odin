package mln_support

import "base:intrinsics"
import "core:slice"

// A stable sort with a fixed sequence of comparisons, for a comparator that has
// side effects or is not a strict weak order. For one that is a strict weak
// order any stable sort gives the same result: call `slice.stable_sort_by` or
// `slice.stable_sort_by_cmp`, which allocate nothing. The algorithm is
// driftsort: it merges the runs it finds, and sorts what has none with a stable
// quicksort.
//
// `ok` is false where the small sort notices that the comparator is not a
// strict weak order: the slice is then a permutation of its input, and no
// further comparison runs.
//
// Pass `elem` where the elements differ from those that the pinned order was
// made with (`Sort_Element`, sort_unstable.odin): the choice of the small sort
// and the size of the scratch buffer follow from it. `not_copy` does not matter
// here. The scratch buffer, up to half the slice's length in Odin elements past
// 4 KiB, comes from `context.allocator` and is freed before returning.

// Sorts by whether `a` orders before `b`; `data` is passed to every `less`
// call.
sort_by_with_data :: proc(
	s: []$T,
	less: proc(a, b: T, data: rawptr) -> bool,
	data: rawptr,
	elem := Sort_Element{},
) -> (
	ok: bool,
) {
	env := Sort_Less_Env(T){less, data}
	return driftsort_entry(s, &env, proc(e: ^Sort_Less_Env(T), a, b: ^T) -> bool {return e.less(a^, b^, e.data)}, elem)
}

// `data` is passed to every `cmp` call.
sort_by_cmp_with_data :: proc(
	s: []$T,
	cmp: proc(a, b: T, data: rawptr) -> slice.Ordering,
	data: rawptr,
	elem := Sort_Element{},
) -> (
	ok: bool,
) {
	env := Sort_Cmp_Env(T){cmp, data}
	return driftsort_entry(
		s,
		&env,
		proc(e: ^Sort_Cmp_Env(T), a, b: ^T) -> bool {return e.cmp(a^, b^, e.data) == .Less},
		elem,
	)
}

// How elements of a type are sorted, decided once.
@(private = "file")
Stable_Plan :: struct {
	freeze:    bool, // `small_sort_general_with_scratch`, else insertion sort
	threshold: int, // the most elements that the small sort takes
	presort8:  bool, // presort with `sort8_stable` (size <= 16)
}

// The bytes up to which the scratch buffer is as long as the slice, not half as
// long.
@(private = "file")
MAX_FULL_ALLOC_BYTES :: 8_000_000

// The size of the scratch buffer on the stack.
@(private = "file")
STACK_SCRATCH_BYTES :: 4096

@(private = "file")
Stack_Scratch :: struct #align (64) {
	bytes: [STACK_SCRATCH_BYTES]u8,
}

// The most that `min_good_run_len` is for a slice no longer than the square of
// this.
@(private = "file")
MIN_SQRT_RUN_LEN :: 64

@(private = "file")
driftsort_entry :: proc(v: []$T, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool, elem: Sort_Element) -> bool {
	size := elem.size if elem.size > 0 else size_of(T)
	if size == 0 {
		return true // zero-sized elements are all equal
	}
	n := len(v)
	if n < 2 {
		return true
	}
	if n <= MAX_LEN_ALWAYS_INSERTION_SORT {
		insertion_sort_shift_left(v, 1, ctx, less)
		return true
	}

	// `max(n - n / 2, min(n, 8 MB / size), 48)` elements, or 4 KiB of them if
	// that is more. The length counts, too: it decides when runs merge lazily.
	max_full_alloc := MAX_FULL_ALLOC_BYTES / size
	alloc_len := max(n - n / 2, min(n, max_full_alloc), SMALL_SORT_GENERAL_SCRATCH_LEN)
	stack_len := STACK_SCRATCH_BYTES / size
	scratch_len := stack_len if stack_len >= alloc_len else alloc_len

	stack: Stack_Scratch = ---
	scratch: []T
	heap: bool
	if scratch_len * size_of(T) <= STACK_SCRATCH_BYTES && align_of(T) <= align_of(Stack_Scratch) {
		scratch = ([^]T)(&stack.bytes)[:scratch_len]
	} else {
		scratch = make([]T, scratch_len)
		heap = true
	}
	defer if heap {
		delete(scratch)
	}

	plan := Stable_Plan {
		freeze    = !elem.not_freeze,
		threshold = SMALL_SORT_FALLBACK_THRESHOLD if elem.not_freeze else SMALL_SORT_GENERAL_THRESHOLD,
		presort8  = size <= 16,
	}
	// Small inputs take small sorts and merges only (eager mode).
	eager_sort := n <= plan.threshold * 2
	return drift_sort(v, scratch, eager_sort, ctx, less, &plan)
}

// A run's length and whether it is sorted yet.
@(private = "file")
Drift_Run :: struct {
	len:    int,
	sorted: bool,
}

// The powersort merge loop over existing runs, which sorts a run only when a
// merge needs it. In `eager_sort` mode every run is small-sorted at once,
// keeping the worst case O(n log n).
@(private = "file")
drift_sort :: proc(
	v: []$T,
	scratch: []T,
	eager_sort: bool,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
	plan: ^Stable_Plan,
) -> bool {
	n := len(v)
	if n < 2 {
		return true
	}
	scale_factor := merge_tree_scale_factor(n)

	// The length from which an existing run is worth keeping: sqrt(n), and for
	// small inputs at most half the input.
	min_good_run_len :=
		min(n - n / 2, MIN_SQRT_RUN_LEN) if n <= MIN_SQRT_RUN_LEN * MIN_SQRT_RUN_LEN else sqrt_approx(n)

	// The powersort stack: `runs[i]` and the desired depth of the merge node
	// between it and the run after it, strictly increasing from index 1.
	stack_len := 0
	runs: [66]Drift_Run = ---
	desired_depths: [66]u8 = ---

	scan_idx := 0
	prev_run := Drift_Run{0, true} // the initial dummy run
	for {
		// The next run and the desired depth of the merge node between it and
		// `prev_run`; past the end, a dummy run at root depth collapses the
		// whole tree.
		next_run: Drift_Run
		desired_depth: u8
		if scan_idx < n {
			next_run = create_run(v[scan_idx:], scratch, min_good_run_len, eager_sort, ctx, less, plan) or_return
			desired_depth = merge_tree_depth(scan_idx - prev_run.len, scan_idx, scan_idx + next_run.len, scale_factor)
		} else {
			next_run = {0, true}
		}

		// Merge the earlier runs whose merge nodes want to be deeper than the
		// one between `prev_run` and `next_run`.
		for stack_len > 1 && desired_depths[stack_len - 1] >= desired_depth {
			left := runs[stack_len - 1]
			merged_len := left.len + prev_run.len
			merge_start_idx := scan_idx - merged_len
			prev_run = logical_merge(v[merge_start_idx:scan_idx], scratch, left, prev_run, ctx, less, plan) or_return
			stack_len -= 1
		}
		runs[stack_len] = prev_run
		desired_depths[stack_len] = desired_depth
		stack_len += 1

		if scan_idx >= n {
			break
		}
		scan_idx += next_run.len
		prev_run = next_run
	}

	if !prev_run.sorted {
		return stable_quicksort(v, scratch, ctx, less, plan)
	}
	return true
}

// `ceil(2^62 / n)`, which maps [0, n) onto [0, 2^62).
@(private = "file")
merge_tree_scale_factor :: proc "contextless" (n: int) -> u64 {
	return ((u64(1) << 62) + u64(n) - 1) / u64(n)
}

// The desired depth of the merge node between `[left, mid)` and `[mid, right)`:
// the leading zeros of where their scaled midpoints first differ. The products
// may wrap.
@(private = "file")
merge_tree_depth :: proc "contextless" (left, mid, right: int, scale_factor: u64) -> u8 {
	x := u64(left) + u64(mid)
	y := u64(mid) + u64(right)
	return u8(intrinsics.count_leading_zeros((scale_factor * x) ~ (scale_factor * y)))
}

// 2^((1 + floor(log2 n)) / 2), improved by one Newton step.
@(private = "file")
sqrt_approx :: proc "contextless" (n: int) -> int {
	ilog := ilog2(n | 1)
	shift := (ilog + 1) / 2
	return ((1 << shift) + (n >> shift)) / 2
}

// Merges two adjacent runs when either is sorted or together they don't fit the
// scratch, sorting an unsorted one first; else leaves them as one unsorted run.
@(private = "file")
logical_merge :: proc(
	v: []$T,
	scratch: []T,
	left, right: Drift_Run,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
	plan: ^Stable_Plan,
) -> (
	run: Drift_Run,
	ok: bool,
) {
	n := len(v)
	can_fit_in_scratch := n <= len(scratch)
	if !can_fit_in_scratch || left.sorted || right.sorted {
		if !left.sorted {
			stable_quicksort(v[:left.len], scratch, ctx, less, plan) or_return
		}
		if !right.sorted {
			stable_quicksort(v[left.len:], scratch, ctx, less, plan) or_return
		}
		merge(v, scratch, left.len, ctx, less)
		return {n, true}, true
	}
	return {n, false}, true
}

// The next run of `v`: an existing one of at least `min_good_run_len`, reversed
// if it is strictly descending; else, in eager mode, a small-sorted run of up
// to the small-sort threshold, or an unsorted run of `min_good_run_len`.
@(private = "file")
create_run :: proc(
	v: []$T,
	scratch: []T,
	min_good_run_len: int,
	eager_sort: bool,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
	plan: ^Stable_Plan,
) -> (
	run: Drift_Run,
	ok: bool,
) {
	n := len(v)
	if n >= min_good_run_len {
		run_len, was_reversed := find_existing_run(v, ctx, less)
		if run_len >= min_good_run_len {
			if was_reversed {
				slice.reverse(v[:run_len])
			}
			return {run_len, true}, true
		}
	}
	if eager_sort {
		// A length that goes straight to the small sort.
		eager_run_len := min(plan.threshold, n)
		stable_quicksort_limit(v[:eager_run_len], scratch, 0, nil, ctx, less, plan) or_return
		return {eager_run_len, true}, true
	}
	return {min(min_good_run_len, n), false}, true
}

// Quicksort with at most `2 * floor(log2(len))` imbalanced partitions.
@(private = "file")
stable_quicksort :: proc(
	v: []$T,
	scratch: []T,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
	plan: ^Stable_Plan,
) -> bool {
	limit := 2 * ilog2(len(v) | 1)
	return stable_quicksort_limit(v, scratch, limit, nil, ctx, less, plan)
}

// Sorts `v`, allowing `limit` imbalanced partitions. `left_ancestor_pivot` is a
// copy of the pivot that split off the elements before `v`, if any; never one
// for elements that are `not_freeze`.
@(private = "file")
stable_quicksort_limit :: proc(
	v: []$T,
	scratch: []T,
	limit: u32,
	left_ancestor_pivot: ^T,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
	plan: ^Stable_Plan,
) -> bool {
	v, limit, left_ancestor_pivot := v, limit, left_ancestor_pivot
	for {
		if len(v) <= plan.threshold {
			return stable_small_sort(v, scratch, ctx, less, plan)
		}
		// Too many bad pivots: driftsort in eager mode keeps O(n log n).
		if limit == 0 {
			return drift_sort(v, scratch, true, ctx, less, plan)
		}
		limit -= 1

		pivot_pos := choose_pivot(v, ctx, less)
		pivot_copy := v[pivot_pos]
		pivot_ref: ^T = &pivot_copy if plan.freeze else nil

		// A pivot equal to the left ancestor's: split off the elements equal
		// to it and go on with the greater ones (O(n log k) for k distinct
		// values).
		perform_equal_partition := left_ancestor_pivot != nil && !less(ctx, left_ancestor_pivot, &v[pivot_pos])
		left_partition_len := 0
		if !perform_equal_partition {
			left_partition_len = stable_partition(v, scratch, pivot_pos, false, false, ctx, less)
			perform_equal_partition = left_partition_len == 0
		}
		if perform_equal_partition {
			mid_eq := stable_partition(v, scratch, pivot_pos, true, true, ctx, less)
			v = v[mid_eq:]
			left_ancestor_pivot = nil
			continue
		}

		// The left side in the next iteration, the right side by recursion.
		stable_quicksort_limit(v[left_partition_len:], scratch, limit, pivot_ref, ctx, less, plan) or_return
		v = v[:left_partition_len]
	}
}

// Moves the elements that order before `v[pivot_pos]` to the front, keeping
// their order and that of the rest, and returns their count. The pivot is never
// compared with itself; it goes left when `pivot_goes_left`. With
// `less_or_equal` it is the elements that do not order after the pivot.
// `scratch` is at least as long as `v`.
@(private = "file")
stable_partition :: proc(
	v, scratch: []$T,
	pivot_pos: int,
	pivot_goes_left: bool,
	less_or_equal: bool,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
) -> int {
	n := len(v)
	pivot := &v[pivot_pos]
	num_left := 0
	scratch_rev := n
	scan := 0
	loop_end_pos := pivot_pos
	for {
		for scan < loop_end_pos {
			towards_left := !less(ctx, pivot, &v[scan]) if less_or_equal else less(ctx, &v[scan], pivot)
			partition_one(v, scratch, &scan, &num_left, &scratch_rev, towards_left)
		}
		if loop_end_pos == n {
			break
		}
		partition_one(v, scratch, &scan, &num_left, &scratch_rev, pivot_goes_left)
		loop_end_pos = n
	}
	// The elements that went left, then the others back in input order.
	copy(v[:num_left], scratch[:num_left])
	for i in 0 ..< n - num_left {
		v[num_left + i] = scratch[n - 1 - i]
	}
	return num_left
}

// An element that goes left fills `scratch` from the front, any other from the
// back, in reverse.
@(private = "file")
partition_one :: #force_inline proc "contextless" (
	v, scratch: []$T,
	scan, num_left, scratch_rev: ^int,
	towards_left: bool,
) {
	scratch_rev^ -= 1
	dst := (0 if towards_left else scratch_rev^) + num_left^
	scratch[dst] = v[scan^]
	num_left^ += int(towards_left)
	scan^ += 1
}

@(private = "file")
stable_small_sort :: proc(
	v, scratch: []$T,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
	plan: ^Stable_Plan,
) -> bool {
	if !plan.freeze {
		if len(v) >= 2 {
			insertion_sort_shift_left(v, 1, ctx, less)
		}
		return true
	}
	return small_sort_general_with_scratch(v, scratch, ctx, less, plan)
}

// Presorts the two halves in the scratch, extends them by insertion, and merges
// them back from both ends. False when the comparator turns out not to be a
// total order. `scratch` has at least 16 elements more than `v`.
@(private = "file")
small_sort_general_with_scratch :: proc(
	v, scratch: []$T,
	ctx: ^$C,
	$less: proc(ctx: ^C, a, b: ^T) -> bool,
	plan: ^Stable_Plan,
) -> bool {
	n := len(v)
	if n < 2 {
		return true
	}
	len_div_2 := n / 2

	// Until the final merge `v` is only read, so a comparator fault before
	// it leaves `v` as it was.
	presorted_len := 1
	if plan.presort8 && n >= 16 {
		sort8_stable(v, scratch, scratch[n:], ctx, less) or_return
		sort8_stable(v[len_div_2:], scratch[len_div_2:], scratch[n + 8:], ctx, less) or_return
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
		return false
	}
	return true
}

// Merges the sorted runs `v[:mid]` and `v[mid:]`, copying the shorter one into
// `scratch` and merging from the front if it is the left one, else from the
// back.
@(private = "file")
merge :: proc(v, scratch: []$T, mid: int, ctx: ^$C, $less: proc(ctx: ^C, a, b: ^T) -> bool) {
	n := len(v)
	if mid == 0 || mid >= n || len(scratch) < min(mid, n - mid) {
		return
	}
	left_len := mid
	right_len := n - mid
	left_is_shorter := left_len <= right_len
	save_base := 0 if left_is_shorter else mid
	save_len := left_len if left_is_shorter else right_len
	copy(scratch[:save_len], v[save_base:save_base + save_len])

	// `scratch[start:end]` is what is left of the shorter run, and goes to
	// `v[dst:]` at the end.
	start := 0
	end := save_len
	dst := save_base
	if left_is_shorter {
		// The left run from the scratch, the right one in place.
		right := mid
		for start != end && right != n {
			consume_left := !less(ctx, &v[right], &scratch[start])
			if consume_left {
				v[dst] = scratch[start]
				start += 1
			} else {
				v[dst] = v[right]
				right += 1
			}
			dst += 1
		}
	} else {
		// The left run in place, the right one from the scratch, from the back;
		// `dst` is the end of what is left of the left run.
		out := n
		for {
			left := dst - 1
			right := end - 1
			out -= 1
			consume_left := less(ctx, &scratch[right], &v[left])
			v[out] = v[left] if consume_left else scratch[right]
			dst = left + int(!consume_left)
			end = right + int(consume_left)
			if dst == 0 || end == 0 {
				break
			}
		}
	}
	copy(v[dst:dst + end - start], scratch[start:end])
}
