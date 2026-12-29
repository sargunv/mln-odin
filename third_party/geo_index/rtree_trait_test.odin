#+test
#+private file
package mln_third_party_geo_index

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

@(test)
port__rtree__builder__test__does_not_panic_length_1_tree :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := r_tree_builder_make(f64, 1)
	r_tree_builder_add(&builder, -20., -20., 1020., 1020.)
	tree, err := r_tree_builder_finish(builder)
	defer r_tree_destroy(&tree)
	testing.expect_value(t, err, nil)
	result := r_tree_search(&tree, 0., 0., 0., 0.)
	defer delete(result, context.allocator)
	testing.expect(t, slice.equal(result, []u32{0}))
}

@(test)
port__rtree__builder__test__build_hilbert_index_with_various_items :: proc(t: ^testing.T) {
	testkit.begin(t)
	num_items_arr := [?]u32{0, 1, 4, 8, 16, 20, 40, 80}
	for num_items in num_items_arr {
		build_index_with_various_items(t, num_items)
	}
}

build_index_with_various_items :: proc(t: ^testing.T, num_items: u32) {
	builder := r_tree_builder_make(f64, num_items)
	for i in 0 ..< num_items {
		r_tree_builder_add(&builder, f64(i), f64(i), f64(i), f64(i))
	}
	tree, err := r_tree_builder_finish(builder)
	defer r_tree_destroy(&tree)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, tree.metadata.num_items, num_items)
	if num_items == 0 {
		results := r_tree_search(&tree, 0., 0., 0., 0.)
		defer delete(results, context.allocator)
		testing.expect(t, len(results) == 0)
	} else {
		for i in 0 ..< num_items {
			results := r_tree_search(&tree, f64(i), f64(i), f64(i), f64(i))
			defer delete(results, context.allocator)
			testing.expectf(t, slice.equal(results, []u32{i}), "%d items: search %d gave %v", num_items, i, results)
		}
	}
}

// `num` evenly spaced values from `start` to `stop`, in temp memory.
linspace :: proc(start: int, stop: int, num: int, endpoint: bool) -> []f64 {
	div := num - 1 if endpoint else num
	step := f64(stop - start) / f64(div)
	out := make([]f64, num, context.temp_allocator)
	for i in 0 ..< num {
		out[i] = f64(start) + step * f64(i)
	}
	return out
}

// https://github.com/mourner/flatbush/pull/65
@(test)
port__rtree__index__tests__quicksort_should_work_with_an_inbalanced_dataset :: proc(t: ^testing.T) {
	testkit.begin(t)
	n := 15000
	builder := r_tree_builder_make(f64, u32(2 * n))

	items := linspace(0, 1000, n, true)
	items2 := linspace(0, 1000, n, true)

	for item in items {
		r_tree_builder_add(&builder, item, 0., item, 0.)
	}

	for item in items2 {
		r_tree_builder_add(&builder, item, 0., item, 0.)
	}

	index, err := r_tree_builder_finish(builder)
	defer r_tree_destroy(&index)
	testing.expect_value(t, err, nil)

	results := r_tree_search(&index, -100., -1., 15000., 1.)
	delete(results, context.allocator)
}

Overflow_Probe :: struct {
	ctx:         runtime.Context,
	err:         Geo_Index_Error,
	num_results: int,
}

// https://github.com/apache/sedona-db/issues/659: a plain quicksort recurses
// O(n) deep in the worst case.
@(test)
port__rtree__index__tests__quicksort_should_not_stackoverflow_with_large_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Use a thread with a small stack to make the test fail reliably
	// without needing a huge number of items.
	probe := Overflow_Probe {
		ctx = context,
	}
	attr: posix.pthread_attr_t
	testing.expect_value(t, posix.pthread_attr_init(&attr), posix.Errno.NONE)
	testing.expect_value(t, posix.pthread_attr_setstacksize(&attr, 512 * 1024), posix.Errno.NONE) // 512 KB
	thread: posix.pthread_t
	run :: proc "c" (arg: rawptr) -> rawptr {
		probe := (^Overflow_Probe)(arg)
		context = probe.ctx
		n: u32 = 20_000
		builder := r_tree_builder_make(f64, n)

		// Points along x=0 with a handful of outliers. This creates
		// a distribution of sort values (hilbert or x-center) where
		// the median-of-three pivot consistently picks the majority
		// value, producing maximally skewed partitions.
		for i in 0 ..< n {
			x := f64(i) * 100.0 if i % 1000 == 0 else 0.0
			r_tree_builder_add(&builder, x, f64(i), x + 1.0, f64(i) + 1.0)
		}

		tree: R_Tree(f64)
		tree, probe.err = r_tree_builder_finish(builder)
		defer r_tree_destroy(&tree)

		// Sanity-check the tree is usable after building.
		results := r_tree_search(&tree, -1.0, -1.0, 1.0, 20001.0)
		probe.num_results = len(results)
		delete(results, context.allocator)
		return nil
	}
	testing.expect_value(t, posix.pthread_create(&thread, &attr, run, &probe), posix.Errno.NONE)
	testing.expect_value(t, posix.pthread_join(thread), posix.Errno.NONE)
	posix.pthread_attr_destroy(&attr)

	testing.expect_value(t, probe.err, nil)
	testing.expectf(
		t,
		probe.num_results > 19_000,
		"expected most items to fall within the query window, got %d",
		probe.num_results,
	)
}

// The boxes of flatbush's own test, in temp memory.
flatbush_js_test_data :: proc(t: ^testing.T) -> []f64 {
	path := testkit.package_file("testdata/data1_input.raw")
	buffer, err := os.read_entire_file(path, context.temp_allocator)
	testing.expectf(t, err == nil, "could not read %s", path)
	boxes := make([]f64, len(buffer) / 8, context.temp_allocator)
	copy(slice.to_bytes(boxes), buffer)
	return boxes
}

// The tree of those boxes.
flatbush_js_test_index :: proc(t: ^testing.T) -> R_Tree(f64) {
	boxes_buf := flatbush_js_test_data(t)
	builder := r_tree_builder_make(f64, u32(len(boxes_buf) / 4))
	for i := 0; i + 4 <= len(boxes_buf); i += 4 {
		min_x := boxes_buf[i]
		min_y := boxes_buf[i + 1]
		max_x := boxes_buf[i + 2]
		max_y := boxes_buf[i + 3]
		r_tree_builder_add(&builder, min_x, min_y, max_x, max_y)
	}
	tree, err := r_tree_builder_finish(builder)
	testing.expect_value(t, err, nil)
	return tree
}

@(test)
port__rtree__trait__test__js__performs_bbox_search :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := flatbush_js_test_data(t)
	index := flatbush_js_test_index(t)
	defer r_tree_destroy(&index)
	ids := r_tree_search(&index, 40., 40., 60., 60.)
	defer delete(ids, context.allocator)

	results := make([dynamic]int, context.temp_allocator)
	for id in ids {
		append(&results, support.saturating_cast(int, data[4 * int(id)]))
		append(&results, support.saturating_cast(int, data[4 * int(id) + 1]))
		append(&results, support.saturating_cast(int, data[4 * int(id) + 2]))
		append(&results, support.saturating_cast(int, data[4 * int(id) + 3]))
	}

	slice.sort(results[:])

	expected := [?]int{57, 59, 58, 59, 48, 53, 52, 56, 40, 42, 43, 43, 43, 41, 47, 43}
	slice.sort(expected[:])

	testing.expect(t, slice.equal(results[:], expected[:]))
}

// Brute-force search: scan all input boxes and return indices that intersect the query box.
brute_force_search :: proc(boxes: []f64, min_x: f64, min_y: f64, max_x: f64, max_y: f64) -> []u32 {
	results := make([dynamic]u32, context.temp_allocator)
	for i := 0; i + 4 <= len(boxes); i += 4 {
		b_min_x := boxes[i]
		b_min_y := boxes[i + 1]
		b_max_x := boxes[i + 2]
		b_max_y := boxes[i + 3]
		if max_x >= b_min_x && max_y >= b_min_y && min_x <= b_max_x && min_y <= b_max_y {
			append(&results, u32(i / 4))
		}
	}
	return results[:]
}

// The tree's buffer is the one flatbush writes for the same boxes.
@(test)
port__test__integration__test_flatbush_js_test_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	input_data := flatbush_js_test_data(t)
	num_items := len(input_data) / 4

	// Build the tree
	tree := flatbush_js_test_index(t)
	defer r_tree_destroy(&tree)
	tree_buf := tree.buffer

	// Verify metadata
	testing.expect_value(t, int(tree.metadata.num_items), num_items)

	// Also verify against the JS reference: same buffer length, same header, same metadata
	js_path := testkit.package_file("testdata/data1_flatbush_js.raw")
	js_buf, err := os.read_entire_file(js_path, context.temp_allocator)
	testing.expectf(t, err == nil, "could not read %s", js_path)
	testing.expectf(t, len(tree_buf) == len(js_buf), "Tree buffer length should match JS reference")
	testing.expectf(
		t,
		len(js_buf) >= 8 && slice.equal(tree_buf[:8], js_buf[:8]),
		"Header bytes should match JS reference",
	)
	if len(js_buf) >= 8 {
		js_node_size := u16(js_buf[2]) | u16(js_buf[3]) << 8
		js_num_items := u32(js_buf[4]) | u32(js_buf[5]) << 8 | u32(js_buf[6]) << 16 | u32(js_buf[7]) << 24
		js_metadata, js_err := r_tree_metadata_make(f64, js_num_items, js_node_size)
		defer r_tree_metadata_destroy(&js_metadata)
		testing.expect_value(t, js_err, nil)
		m := &tree.metadata
		testing.expectf(
			t,
			m.node_size == js_metadata.node_size &&
			m.num_items == js_metadata.num_items &&
			m.num_nodes == js_metadata.num_nodes &&
			slice.equal(m.level_bounds[:], js_metadata.level_bounds[:]) &&
			m.nodes_byte_length == js_metadata.nodes_byte_length &&
			m.indices_byte_length == js_metadata.indices_byte_length,
			"Tree metadata should match JS reference",
		)
	}

	// Functional correctness: search results should match brute-force for several query boxes
	query_boxes := [?][4]f64 {
		{0.0, 0.0, 1000.0, 1000.0}, // everything
		{0.0, 0.0, 10.0, 10.0}, // small corner
		{40.0, 40.0, 60.0, 60.0}, // middle region
		{100.0, 100.0, 200.0, 200.0}, // larger region
		{200.0, 200.0, 300.0, 300.0}, // upper region
		{500.0, 500.0, 600.0, 600.0}, // should be empty for this dataset
		{10.0, 20.0, 80.0, 90.0}, // arbitrary rectangle
	}

	for q in query_boxes {
		tree_results := r_tree_search(&tree, q[0], q[1], q[2], q[3])
		defer delete(tree_results, context.allocator)
		brute_results := brute_force_search(input_data, q[0], q[1], q[2], q[3])
		slice.sort(tree_results)
		slice.sort(brute_results)
		testing.expectf(
			t,
			slice.equal(tree_results, brute_results),
			"Search results mismatch for query box (%v, %v, %v, %v)",
			q[0],
			q[1],
			q[2],
			q[3],
		)
	}
}

@(test)
port__rtree__doc_example :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Create an RTree
	builder := r_tree_builder_make(f64, 3)
	r_tree_builder_add(&builder, 0., 0., 2., 2.)
	r_tree_builder_add(&builder, 1., 1., 3., 3.)
	r_tree_builder_add(&builder, 2., 2., 4., 4.)
	tree, err := r_tree_builder_finish(builder)
	defer r_tree_destroy(&tree)
	testing.expect_value(t, err, nil)

	// Perform a search
	result := r_tree_search(&tree, 0.5, 0.5, 1.5, 1.5)
	defer delete(result, context.allocator)
	testing.expect(t, slice.equal(result, []u32{0, 1}))
}

@(test)
port__rtree__index__r_tree_metadata__data_buffer_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	metadata, err := r_tree_metadata_make(f64, 25000, 16)
	defer r_tree_metadata_destroy(&metadata)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, r_tree_metadata_data_buffer_length(&metadata), 960_092)
}

@(test)
port__rtree__index__metadata_rejects_node_size_below_two :: proc(t: ^testing.T) {
	testkit.begin(t)
	for node_size in ([]u16{0, 1}) {
		_, err := r_tree_metadata_make(i32, 10, node_size)
		testing.expect_value(t, err, Geo_Index_Error_General("assertion failed: (2..=65535).contains(&node_size)"))
		builder, builder_err := r_tree_builder_make_with_node_size(i32, 10, node_size)
		testing.expect_value(
			t,
			builder_err,
			Geo_Index_Error_General("assertion failed: (2..=65535).contains(&node_size)"),
		)
		testing.expect(t, builder.data == nil)
	}
}

@(test)
port__rtree__builder__finish_reports_a_wrong_item_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := r_tree_builder_make(i32, 3)
	r_tree_builder_add(&builder, 1, 2, 3, 4)
	tree, err := r_tree_builder_finish(builder)
	testing.expect_value(t, err, Geo_Index_Error_General("Added 1 items when expected 3."))
	testing.expect(t, tree.buffer == nil)
}

@(test)
port__rtree__builder__destroy_frees_an_unfinished_builder :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := r_tree_builder_make(i32, 40)
	r_tree_builder_add(&builder, 1, 2, 3, 4)
	r_tree_builder_destroy(&builder)
	testing.expect(t, builder.data == nil)
	testing.expect(t, builder.metadata.level_bounds == nil)
	r_tree_builder_destroy(&builder)
}

// The sort and the permutation. The tests check invariants, not one order.

cmp_u32 :: proc(a, b: u32) -> slice.Ordering {
	return slice.cmp(a, b)
}

// Assert the k-block invariant: max of block i <= min of block i+1.
assert_k_block_invariant :: proc(t: ^testing.T, arr: []u32, k: int, loc := #caller_location) {
	if len(arr) <= k {
		return
	}
	num_blocks := (len(arr) + k - 1) / k

	for b in 0 ..< num_blocks - 1 {
		block_start := b * k
		block_end := min((b + 1) * k, len(arr))
		next_start := block_end
		next_end := min((b + 2) * k, len(arr))

		block_max := slice.max(arr[block_start:block_end])
		next_min := slice.min(arr[next_start:next_end])

		testing.expectf(
			t,
			block_max <= next_min,
			"k-block invariant violated: block %d max (%d) > block %d min (%d), k=%d, arr=%v",
			b,
			block_max,
			b + 1,
			next_min,
			k,
			arr,
			loc = loc,
		)
	}
}

// Assert that `arr` contains exactly the same elements as `expected` (as a multiset).
assert_same_elements :: proc(t: ^testing.T, arr: []u32, expected: []u32, loc := #caller_location) {
	a := slice.clone(arr, context.temp_allocator)
	b := slice.clone(expected, context.temp_allocator)
	slice.sort(a)
	slice.sort(b)
	testing.expectf(t, slice.equal(a, b), "element sets differ", loc = loc)
}

shuffle :: proc(arr: []u32, rng: ^Rng) {
	for i := len(arr) - 1; i > 0; i -= 1 {
		j := int(rng_below(rng, u64(i + 1)))
		slice.swap(arr, i, j)
	}
}

@(test)
port__rtree__sort__util__test__k_block_sort_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	arr: [dynamic]u32
	for k in 1 ..< 10 {
		k_block_sort_by(arr[:], k, cmp_u32)
		testing.expect(t, len(arr) == 0)
	}
}

@(test)
port__rtree__sort__util__test__k_block_sort_single_element :: proc(t: ^testing.T) {
	testkit.begin(t)
	arr := [?]u32{42}
	for k in 1 ..< 10 {
		k_block_sort_by(arr[:], k, cmp_u32)
		testing.expect(t, slice.equal(arr[:], []u32{42}))
	}
}

@(test)
port__rtree__sort__util__test__k_block_sort_already_sorted :: proc(t: ^testing.T) {
	testkit.begin(t)
	for k in 1 ..< 20 {
		for len_ in 0 ..< 20 {
			original := make([]u32, len_, context.temp_allocator)
			for i in 0 ..< len_ {
				original[i] = u32(i)
			}
			arr := slice.clone(original, context.temp_allocator)
			k_block_sort_by(arr, k, cmp_u32)
			assert_same_elements(t, arr, original)
			assert_k_block_invariant(t, arr, k)
		}
	}
}

@(test)
port__rtree__sort__util__test__k_block_sort_reverse_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	for k in 1 ..< 20 {
		for len_ in 0 ..< 20 {
			original := make([]u32, len_, context.temp_allocator)
			expected := make([]u32, len_, context.temp_allocator)
			for i in 0 ..< len_ {
				original[i] = u32(len_ - 1 - i)
				expected[i] = u32(i)
			}
			arr := slice.clone(original, context.temp_allocator)
			k_block_sort_by(arr, k, cmp_u32)
			assert_same_elements(t, arr, expected)
			assert_k_block_invariant(t, arr, k)
		}
	}
}

@(test)
port__rtree__sort__util__test__k_block_sort_all_equal_elements :: proc(t: ^testing.T) {
	testkit.begin(t)
	arr: [50]u32
	slice.fill(arr[:], 7)
	expected := arr
	k_block_sort_by(arr[:], 4, cmp_u32)
	testing.expect(t, arr == expected)
}

@(test)
port__rtree__sort__util__test__k_block_sort_random_fuzz :: proc(t: ^testing.T) {
	testkit.begin(t)
	for seed in u64(1) ..= 20 {
		rng := Rng{seed}
		for k in 1 ..< 20 {
			for len_ in 0 ..< 20 {
				arr := make([]u32, len_, context.temp_allocator)
				expected := make([]u32, len_, context.temp_allocator)
				for i in 0 ..< len_ {
					arr[i] = u32(i)
					expected[i] = u32(i)
				}
				shuffle(arr, &rng)

				k_block_sort_by(arr, k, cmp_u32)
				assert_same_elements(t, arr, expected)
				if len_ > 0 {
					assert_k_block_invariant(t, arr, k)
				}
			}
		}
	}
}

// Build test data: boxes[i] = [i*10, i*10+1, i*10+2, i*10+3], indices[i] = i; in temp memory.
make_test_data :: proc(n: int) -> (boxes: []f64, indices: []u16) {
	boxes = make([]f64, n * 4, context.temp_allocator)
	indices = make([]u16, n, context.temp_allocator)
	for i in 0 ..< n {
		v := f64(i) * 10.0
		boxes[4 * i] = v
		boxes[4 * i + 1] = v + 1.0
		boxes[4 * i + 2] = v + 2.0
		boxes[4 * i + 3] = v + 3.0
		indices[i] = u16(i)
	}
	return
}

// Verify that after applying permutation `perm`, boxes and indices at
// position `i` correspond to the original item at `perm[i]`.
verify_permutation_result :: proc(
	t: ^testing.T,
	perm: []u32,
	boxes: []$F,
	indices: []$I,
	orig_boxes: []F,
	orig_indices: []I,
	loc := #caller_location,
) {
	for src, i in perm {
		src := int(src)
		bi := i * 4
		bs := src * 4
		testing.expectf(
			t,
			slice.equal(boxes[bi:bi + 4], orig_boxes[bs:bs + 4]),
			"box mismatch at position %d: expected item from original position %d",
			i,
			src,
			loc = loc,
		)
		testing.expectf(
			t,
			indices[i] == orig_indices[src],
			"index mismatch at position %d: expected item from original position %d",
			i,
			src,
			loc = loc,
		)
	}
}

@(test)
port__rtree__sort__util__test__apply_permutation_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	for n in ([]int{0, 1, 2, 5, 16, 100}) {
		orig_boxes, orig_indices := make_test_data(n)
		boxes, indices :=
			slice.clone(orig_boxes, context.temp_allocator), slice.clone(orig_indices, context.temp_allocator)
		perm := make([]u32, n, context.temp_allocator)
		for i in 0 ..< n {
			perm[i] = u32(i)
		}
		perm_copy := slice.clone(perm, context.temp_allocator)

		apply_permutation(perm, boxes, Indices(indices))

		verify_permutation_result(t, perm_copy, boxes, indices, orig_boxes, orig_indices)
	}
}

@(test)
port__rtree__sort__util__test__apply_permutation_reverse :: proc(t: ^testing.T) {
	testkit.begin(t)
	for n in ([]int{0, 1, 2, 5, 16, 100}) {
		orig_boxes, orig_indices := make_test_data(n)
		boxes, indices :=
			slice.clone(orig_boxes, context.temp_allocator), slice.clone(orig_indices, context.temp_allocator)
		perm := make([]u32, n, context.temp_allocator)
		for i in 0 ..< n {
			perm[i] = u32(n - 1 - i)
		}
		perm_copy := slice.clone(perm, context.temp_allocator)

		apply_permutation(perm, boxes, Indices(indices))

		verify_permutation_result(t, perm_copy, boxes, indices, orig_boxes, orig_indices)
	}
}

@(test)
port__rtree__sort__util__test__apply_permutation_single_cycle :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Rotate all elements: perm = [1, 2, 3, ..., n-1, 0]
	n := 8
	orig_boxes, orig_indices := make_test_data(n)
	boxes, indices :=
		slice.clone(orig_boxes, context.temp_allocator), slice.clone(orig_indices, context.temp_allocator)
	perm := make([]u32, n, context.temp_allocator)
	for i in 0 ..< n {
		perm[i] = u32((i + 1) % n)
	}
	perm_copy := slice.clone(perm, context.temp_allocator)

	apply_permutation(perm, boxes, Indices(indices))

	verify_permutation_result(t, perm_copy, boxes, indices, orig_boxes, orig_indices)
}

@(test)
port__rtree__sort__util__test__apply_permutation_u32_indices :: proc(t: ^testing.T) {
	testkit.begin(t)
	// with u32 indices
	n := 10
	orig_boxes, _ := make_test_data(n)
	boxes := slice.clone(orig_boxes, context.temp_allocator)
	orig_u32_indices := make([]u32, n, context.temp_allocator)
	perm := make([]u32, n, context.temp_allocator)
	for i in 0 ..< n {
		orig_u32_indices[i] = u32(i)
		perm[i] = u32(n - 1 - i)
	}
	u32_indices := slice.clone(orig_u32_indices, context.temp_allocator)
	perm_copy := slice.clone(perm, context.temp_allocator)

	apply_permutation(perm, boxes, Indices(u32_indices))

	verify_permutation_result(t, perm_copy, boxes, u32_indices, orig_boxes, orig_u32_indices)
}

@(test)
port__rtree__sort__util__test__apply_permutation_from_packed_pairs :: proc(t: ^testing.T) {
	testkit.begin(t)
	n := 10
	orig_boxes, orig_indices := make_test_data(n)
	boxes, indices :=
		slice.clone(orig_boxes, context.temp_allocator), slice.clone(orig_indices, context.temp_allocator)

	perm := make([]u32, n, context.temp_allocator)
	packed := make([]Perm_Pair(u32), n, context.temp_allocator)
	for i in 0 ..< n {
		perm[i] = u32(n - 1 - i)
		packed[i] = {u32(i), perm[i]}
	}

	apply_permutation(packed, boxes, Indices(indices))

	verify_permutation_result(t, perm, boxes, indices, orig_boxes, orig_indices)
}

@(test)
port__rtree__sort__util__test__apply_permutation_random_fuzz :: proc(t: ^testing.T) {
	testkit.begin(t)
	for seed in u64(1) ..= 20 {
		rng := Rng{seed}
		for n in 0 ..< 100 {
			orig_boxes, orig_indices := make_test_data(n)
			boxes, indices :=
				slice.clone(orig_boxes, context.temp_allocator), slice.clone(orig_indices, context.temp_allocator)
			perm := make([]u32, n, context.temp_allocator)
			for i in 0 ..< n {
				perm[i] = u32(i)
			}
			shuffle(perm, &rng)
			perm_copy := slice.clone(perm, context.temp_allocator)

			apply_permutation(perm, boxes, Indices(indices))

			verify_permutation_result(t, perm_copy, boxes, indices, orig_boxes, orig_indices)
		}
		free_all(context.temp_allocator)
	}
}

// The oracle's generator (testdata/README.md): xorshift64.
Rng :: struct {
	state: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	x := r.state
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	r.state = x
	return x
}

rng_unit :: proc(r: ^Rng) -> f64 {
	return f64(rng_next(r) >> 11) * (1.0 / 9007199254740992.0)
}

rng_below :: proc(r: ^Rng, m: u64) -> u64 {
	return rng_next(r) % m
}

fnv1a64 :: proc(data: []u8) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for b in data {
		h ~= u64(b)
		h *= 0x100000001b3
	}
	return h
}

extremes := [7]i32{min(i32), min(i32) + 1, -1, 0, 1, max(i32) - 1, max(i32)}
dups := [5][4]i32{{0, 0, 10, 10}, {5, 5, 6, 6}, {100, 0, 110, 10}, {0, 100, 10, 110}, {50, 50, 60, 60}}

// The i32 boxes the oracle makes for `kind`, in temp memory.
gen_r32_boxes :: proc(kind: string, seed: u64, n: int, param: u64) -> (boxes: [dynamic][4]i32, ok: bool) {
	rng := Rng{seed}
	boxes = make([dynamic][4]i32, 0, n, context.temp_allocator)
	for i in 0 ..< n {
		b: [4]i32
		switch kind {
		case "tile":
			x := i32(rng_below(&rng, 8448)) - 128
			y := i32(rng_below(&rng, 8448)) - 128
			w := i32(rng_below(&rng, param))
			h := i32(rng_below(&rng, param))
			b = {x, y, x + w, y + h}
		case "same":
			b = {1, 2, 3, 4}
		case "vline":
			b = {7, i32(i), 7, i32(i) + 1}
		case "extreme":
			b[0] = extremes[rng_below(&rng, 7)]
			b[1] = extremes[rng_below(&rng, 7)]
			b[2] = extremes[rng_below(&rng, 7)]
			b[3] = extremes[rng_below(&rng, 7)]
		case "dup":
			b = dups[rng_below(&rng, 5)]
		case:
			return nil, false
		}
		append(&boxes, b)
	}
	return boxes, true
}

// The f64 boxes the oracle makes for `kind`, in temp memory.
gen_r64_boxes :: proc(kind: string, seed: u64, n: int, param: u64) -> (boxes: [dynamic][4]f64, ok: bool) {
	rng := Rng{seed}
	boxes = make([dynamic][4]f64, 0, n, context.temp_allocator)
	for _ in 0 ..< n {
		b: [4]f64
		switch kind {
		case "uniform":
			x := rng_unit(&rng) * 1000.0
			y := rng_unit(&rng) * 1000.0
			w := rng_unit(&rng) * f64(param)
			h := rng_unit(&rng) * f64(param)
			b = {x, y, x + w, y + h}
		case "same":
			b = {1.0, 2.0, 3.0, 4.0}
		case:
			return nil, false
		}
		append(&boxes, b)
	}
	return boxes, true
}

parse_f64_hex :: proc(s: string) -> (f64, bool) {
	bits, ok := strconv.parse_u64_of_base(s, 16)
	return transmute(f64)bits, ok
}

parse_i32 :: proc(s: string) -> (i32, bool) {
	v, ok := strconv.parse_i64_of_base(s, 10)
	return i32(v), ok && v >= i64(min(i32)) && v <= i64(max(i32))
}

parse_ids :: proc(s: string) -> (ids: [dynamic]u32, ok: bool) {
	ids = make([dynamic]u32, context.temp_allocator)
	if s == "-" {
		return ids, true
	}
	for field in strings.split(s, ",", context.temp_allocator) {
		v := strconv.parse_u64_of_base(field, 10) or_return
		append(&ids, u32(v))
	}
	return ids, true
}

R_Query :: struct($N: typeid) {
	args: [4]N,
	ids:  [dynamic]u32,
}

R_Case :: struct($N: typeid) {
	name:      string,
	node_size: u16,
	n:         int,
	hash:      string,
	boxes:     [dynamic][4]N,
	queries:   [dynamic]R_Query(N),
}

R_Cases :: struct {
	r32: [dynamic]R_Case(i32),
	r64: [dynamic]R_Case(f64),
}

// The cases of testdata/rtree.tsv in file order, in temp memory; ok false after failing the test.
read_r_cases :: proc(t: ^testing.T) -> (cases: R_Cases, ok: bool) {
	path := testkit.package_file("testdata/rtree.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return {}, false
	}
	cases.r32 = make([dynamic]R_Case(i32), context.temp_allocator)
	cases.r64 = make([dynamic]R_Case(f64), context.temp_allocator)
	is64 := false
	text := string(data)
	line_no := 0
	for row in strings.split_lines_iterator(&text) {
		line_no += 1
		if row == "" || row[0] == '#' {
			continue
		}
		fields := strings.split(row, "\t", context.temp_allocator)
		row_ok := true
		c32: ^R_Case(i32) = &cases.r32[len(cases.r32) - 1] if len(cases.r32) > 0 && !is64 else nil
		c64: ^R_Case(f64) = &cases.r64[len(cases.r64) - 1] if len(cases.r64) > 0 && is64 else nil
		switch fields[0] {
		case "case":
			if len(fields) != 6 || (fields[1] != "r32" && fields[1] != "r64") {
				row_ok = false
				break
			}
			node_size, ns_ok := strconv.parse_u64_of_base(fields[3], 10)
			n, n_ok := strconv.parse_u64_of_base(fields[4], 10)
			row_ok = ns_ok && n_ok
			is64 = fields[1] == "r64"
			if is64 {
				append(
					&cases.r64,
					R_Case(f64) {
						name = fields[2],
						node_size = u16(node_size),
						n = int(n),
						hash = fields[5],
						boxes = make([dynamic][4]f64, context.temp_allocator),
						queries = make([dynamic]R_Query(f64), context.temp_allocator),
					},
				)
			} else {
				append(
					&cases.r32,
					R_Case(i32) {
						name = fields[2],
						node_size = u16(node_size),
						n = int(n),
						hash = fields[5],
						queries = make([dynamic]R_Query(i32), context.temp_allocator),
					},
				)
			}
		case "gen":
			if (c32 == nil && c64 == nil) || len(fields) != 4 {
				row_ok = false
				break
			}
			seed, seed_ok := strconv.parse_u64_of_base(fields[2], 10)
			param, param_ok := strconv.parse_u64_of_base(fields[3], 10)
			gen_ok: bool
			if c64 != nil {
				c64.boxes, gen_ok = gen_r64_boxes(fields[1], seed, c64.n, param)
			} else {
				c32.boxes, gen_ok = gen_r32_boxes(fields[1], seed, c32.n, param)
			}
			row_ok = seed_ok && param_ok && gen_ok
		case "box":
			if c64 == nil || len(fields) != 5 {
				row_ok = false
				break
			}
			b: [4]f64
			for i in 0 ..< 4 {
				v, v_ok := parse_f64_hex(fields[i + 1])
				row_ok &&= v_ok
				b[i] = v
			}
			append(&c64.boxes, b)
		case "search":
			if (c32 == nil && c64 == nil) || len(fields) != 6 {
				row_ok = false
				break
			}
			ids, ids_ok := parse_ids(fields[5])
			row_ok = ids_ok
			if c64 != nil {
				q := R_Query(f64) {
					ids = ids,
				}
				for i in 0 ..< 4 {
					v, v_ok := parse_f64_hex(fields[i + 1])
					row_ok &&= v_ok
					q.args[i] = v
				}
				append(&c64.queries, q)
			} else {
				q := R_Query(i32) {
					ids = ids,
				}
				for i in 0 ..< 4 {
					v, v_ok := parse_i32(fields[i + 1])
					row_ok &&= v_ok
					q.args[i] = v
				}
				append(&c32.queries, q)
			}
		case:
			row_ok = false
		}
		if !row_ok {
			testing.expectf(t, false, "%s:%d: malformed row", path, line_no)
			return {}, false
		}
	}
	testing.expectf(t, len(cases.r32) > 0 && len(cases.r64) > 0, "no cases in %s", path)
	return cases, true
}

run_r_case :: proc(t: ^testing.T, c_: ^R_Case($N)) {
	testing.expectf(t, len(c_.boxes) == c_.n, "%s: %d boxes, expected %d", c_.name, len(c_.boxes), c_.n)
	builder, err := r_tree_builder_make_with_node_size(N, u32(c_.n), c_.node_size)
	testing.expect_value(t, err, nil)
	for b in c_.boxes {
		r_tree_builder_add(&builder, b[0], b[1], b[2], b[3])
	}
	tree, finish_err := r_tree_builder_finish(builder)
	defer r_tree_destroy(&tree)
	testing.expectf(t, finish_err == nil, "%s: %v", c_.name, finish_err)
	hash := fmt.tprintf("%016x", fnv1a64(tree.buffer))
	testing.expectf(t, hash == c_.hash, "%s: buffer hash %s, expected %s", c_.name, hash, c_.hash)
	for q in c_.queries {
		ids := r_tree_search(&tree, q.args[0], q.args[1], q.args[2], q.args[3])
		same := slice.equal(ids, q.ids[:])
		testing.expectf(t, same, "%s: search %v gave %v, expected %v", c_.name, q.args, ids, q.ids[:])
		delete(ids, context.allocator)
		if !same {
			break
		}
	}
}

// Builds each case's tree (i32, as a tile's feature index builds it, and f64)
// and compares its buffer's hash and every search's ids, in order, with the
// oracle's (testdata/rtree.tsv).
@(test)
port__rtree__golden_cases :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases, ok := read_r_cases(t)
	if !ok {
		return
	}
	for &c in cases.r32 {
		run_r_case(t, &c)
	}
	for &c in cases.r64 {
		run_r_case(t, &c)
	}
}
