#+test
#+private file
package mln_third_party_etagere

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

atlas_is_empty :: proc(atlas: ^Atlas_Allocator) -> bool {
	shelf_idx := atlas.first_shelf

	for shelf_idx != SHELF_INDEX_NONE {
		shelf := &atlas.shelves[int(shelf_idx)]
		if !shelf.is_empty {
			return false
		}

		shelf_idx = shelf.next
	}

	return true
}

atlas_size :: proc(atlas: ^Atlas_Allocator) -> Size {
	if atlas.flip_xy {
		return {atlas.size.y, atlas.size.x}
	}
	return atlas.size
}

// The rectangle of the allocation `id`; fails the test for a stale id.
atlas_get :: proc(t: ^testing.T, atlas: ^Atlas_Allocator, id: Alloc_Id) -> Rectangle {
	index := int(u16(id))
	item := &atlas.items[index]

	testing.expect(t, item.allocated)
	testing.expect_value(t, item.generation, alloc_id_generation(id))

	shelf := &atlas.shelves[int(item.shelf)]

	rectangle := Rectangle {
		min = {i32(item.x), i32(shelf.y)},
		max = {i32(item.x + item.width), i32(shelf.y + shelf.height)},
	}

	if atlas.flip_xy {
		rectangle.min.x, rectangle.min.y = rectangle.min.y, rectangle.min.x
		rectangle.max.x, rectangle.max.y = rectangle.max.y, rectangle.max.x
	}

	return rectangle
}

// The allocations, in item order.
atlas_iter :: proc(atlas: ^Atlas_Allocator, allocator := context.temp_allocator) -> []Allocation {
	allocations := make([dynamic]Allocation, allocator)
	for &item, idx in atlas.items {
		if !item.allocated {
			continue
		}
		shelf := &atlas.shelves[int(item.shelf)]

		alloc := Allocation {
			rectangle = Rectangle {
				min = {i32(item.x), i32(shelf.y)},
				max = {i32(item.x + item.width), i32(shelf.y + shelf.height)},
			},
			id = alloc_id_make(u16(idx), item.generation),
		}

		if atlas.flip_xy {
			alloc.rectangle.min.x, alloc.rectangle.min.y = alloc.rectangle.min.y, alloc.rectangle.min.x
			alloc.rectangle.max.x, alloc.rectangle.max.y = alloc.rectangle.max.y, alloc.rectangle.max.x
		}

		append(&allocations, alloc)
	}
	return allocations[:]
}

// An allocation that must succeed.
allocate_unwrap :: proc(t: ^testing.T, atlas: ^Atlas_Allocator, size: Size, loc := #caller_location) -> Allocation {
	allocation, ok := atlas_allocator_allocate(atlas, size)
	testing.expectf(t, ok, "allocate(%v) returned None", size, loc = loc)
	return allocation
}

// A deallocation that must succeed.
deallocate :: proc(t: ^testing.T, atlas: ^Atlas_Allocator, id: Alloc_Id, loc := #caller_location) {
	err := atlas_allocator_deallocate(atlas, id)
	testing.expectf(t, err == "", "deallocate(%v) failed: %v", id, err, loc = loc)
}

@(test)
port__allocator__test_simple :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas, err := atlas_allocator_with_options(
		{2048, 2048},
		Allocator_Options{alignment = {4, 8}, vertical_shelves = false, num_columns = 2},
	)
	defer atlas_allocator_destroy(&atlas)
	testing.expect_value(t, err, "")

	testing.expect(t, atlas_is_empty(&atlas))
	testing.expect_value(t, atlas.allocated_space, 0)

	a1 := allocate_unwrap(t, &atlas, {20, 30})
	a2 := allocate_unwrap(t, &atlas, {30, 40})
	a3 := allocate_unwrap(t, &atlas, {20, 30})

	testing.expect(t, a1.id != a2.id)
	testing.expect(t, a1.id != a3.id)
	testing.expect(t, !atlas_is_empty(&atlas))

	deallocate(t, &atlas, a1.id)
	deallocate(t, &atlas, a2.id)
	deallocate(t, &atlas, a3.id)

	testing.expect(t, atlas_is_empty(&atlas))
	testing.expect_value(t, atlas.allocated_space, 0)
}

@(test)
port__allocator__test_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	alignment := Size{8, 16}

	atlas, err := atlas_allocator_with_options(
		{2000, 1000},
		Allocator_Options{alignment = alignment, vertical_shelves = true, num_columns = 1},
	)
	defer atlas_allocator_destroy(&atlas)
	testing.expect_value(t, err, "")
	testing.expect(t, atlas_is_empty(&atlas))
	testing.expect_value(t, atlas.allocated_space, 0)

	a1 := allocate_unwrap(t, &atlas, {20, 30})
	a2 := allocate_unwrap(t, &atlas, {30, 40})
	a3 := allocate_unwrap(t, &atlas, {20, 30})

	testing.expect(t, a1.id != a2.id)
	testing.expect(t, a1.id != a3.id)
	testing.expect(t, !atlas_is_empty(&atlas))

	for id in atlas_iter(&atlas) {
		testing.expect(t, id == a1 || id == a2 || id == a3)
	}

	testing.expect_value(t, a1.rectangle.min.x % alignment.x, 0)
	testing.expect_value(t, a1.rectangle.min.y % alignment.y, 0)
	testing.expect_value(t, a2.rectangle.min.x % alignment.x, 0)
	testing.expect_value(t, a2.rectangle.min.y % alignment.y, 0)
	testing.expect_value(t, a3.rectangle.min.x % alignment.x, 0)
	testing.expect_value(t, a3.rectangle.min.y % alignment.y, 0)

	testing.expect(t, box2_d_size(a1.rectangle).x >= 20)
	testing.expect(t, box2_d_size(a1.rectangle).y >= 30)
	testing.expect(t, box2_d_size(a2.rectangle).x >= 30)
	testing.expect(t, box2_d_size(a2.rectangle).y >= 40)
	testing.expect(t, box2_d_size(a3.rectangle).x >= 20)
	testing.expect(t, box2_d_size(a3.rectangle).y >= 30)

	deallocate(t, &atlas, a1.id)
	deallocate(t, &atlas, a2.id)
	deallocate(t, &atlas, a3.id)

	testing.expect(t, atlas_is_empty(&atlas))
	testing.expect_value(t, atlas.allocated_space, 0)
}

@(test)
port__allocator__vertical :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := DEFAULT_OPTIONS
	options.num_columns = 2
	options.vertical_shelves = true
	atlas, err := atlas_allocator_with_options({128, 256}, options)
	defer atlas_allocator_destroy(&atlas)
	testing.expect_value(t, err, "")

	testing.expect_value(t, atlas_size(&atlas), Size{128, 256})

	a := allocate_unwrap(t, &atlas, {32, 16})
	b := allocate_unwrap(t, &atlas, {16, 32})

	testing.expect(t, box2_d_size(a.rectangle).x >= 32)
	testing.expect(t, box2_d_size(a.rectangle).y >= 16)

	testing.expect(t, box2_d_size(b.rectangle).x >= 16)
	testing.expect(t, box2_d_size(b.rectangle).y >= 32)

	c := allocate_unwrap(t, &atlas, {128, 128})

	for _ in atlas_iter(&atlas) {}

	deallocate(t, &atlas, a.id)
	deallocate(t, &atlas, b.id)
	deallocate(t, &atlas, c.id)

	for _ in atlas_iter(&atlas) {}

	testing.expect(t, atlas_is_empty(&atlas))
	testing.expect_value(t, atlas.allocated_space, 0)
}

@(test)
port__allocator__clear :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas, err := atlas_allocator_make({2048, 2048})
	defer atlas_allocator_destroy(&atlas)
	testing.expect_value(t, err, "")

	// Run a workload a few hundred times to make sure clearing properly resets
	// everything.
	for _ in 0 ..< 500 {
		testing.expect_value(t, atlas_allocator_init(&atlas), "")
		testing.expect_value(t, atlas.allocated_space, 0)

		allocate_unwrap(t, &atlas, {8, 2})
		allocate_unwrap(t, &atlas, {2, 8})
		allocate_unwrap(t, &atlas, {16, 512})
		allocate_unwrap(t, &atlas, {34, 34})
		allocate_unwrap(t, &atlas, {34, 34})
		allocate_unwrap(t, &atlas, {34, 34})
		allocate_unwrap(t, &atlas, {34, 34})
		allocate_unwrap(t, &atlas, {2, 8})
		allocate_unwrap(t, &atlas, {2, 8})
		allocate_unwrap(t, &atlas, {8, 2})
		allocate_unwrap(t, &atlas, {2, 8})
		allocate_unwrap(t, &atlas, {8, 2})
		allocate_unwrap(t, &atlas, {8, 8})
		allocate_unwrap(t, &atlas, {8, 8})
		allocate_unwrap(t, &atlas, {8, 8})
		allocate_unwrap(t, &atlas, {8, 8})
		allocate_unwrap(t, &atlas, {82, 80})
		allocate_unwrap(t, &atlas, {56, 56})
		allocate_unwrap(t, &atlas, {64, 66})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {40, 40})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {256, 52})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {256, 52})
		allocate_unwrap(t, &atlas, {256, 52})
		allocate_unwrap(t, &atlas, {256, 52})
		allocate_unwrap(t, &atlas, {256, 52})
		allocate_unwrap(t, &atlas, {256, 52})
		allocate_unwrap(t, &atlas, {256, 52})
		allocate_unwrap(t, &atlas, {155, 52})
		allocate_unwrap(t, &atlas, {256, 52})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {24, 24})
		allocate_unwrap(t, &atlas, {64, 64})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {84, 84})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {8, 2})
		allocate_unwrap(t, &atlas, {34, 34})
		allocate_unwrap(t, &atlas, {34, 34})
		allocate_unwrap(t, &atlas, {192, 192})
		allocate_unwrap(t, &atlas, {192, 192})
		allocate_unwrap(t, &atlas, {52, 52})
		allocate_unwrap(t, &atlas, {144, 144})
		allocate_unwrap(t, &atlas, {192, 192})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {144, 144})
		allocate_unwrap(t, &atlas, {24, 24})
		allocate_unwrap(t, &atlas, {192, 192})
		allocate_unwrap(t, &atlas, {192, 192})
		allocate_unwrap(t, &atlas, {432, 243})
		allocate_unwrap(t, &atlas, {32, 32})
		allocate_unwrap(t, &atlas, {8, 2})
		allocate_unwrap(t, &atlas, {2, 8})
		allocate_unwrap(t, &atlas, {9, 9})
		allocate_unwrap(t, &atlas, {14, 14})
		allocate_unwrap(t, &atlas, {14, 14})
		allocate_unwrap(t, &atlas, {14, 14})
		allocate_unwrap(t, &atlas, {14, 14})
		allocate_unwrap(t, &atlas, {8, 8})
		allocate_unwrap(t, &atlas, {27, 27})
		allocate_unwrap(t, &atlas, {27, 27})
		allocate_unwrap(t, &atlas, {27, 27})
		allocate_unwrap(t, &atlas, {27, 27})
		allocate_unwrap(t, &atlas, {11, 12})
		allocate_unwrap(t, &atlas, {29, 28})
		allocate_unwrap(t, &atlas, {32, 32})

		for _ in atlas_iter(&atlas) {}
		free_all(context.temp_allocator)
	}
}

@(test)
port__allocator__fuzz_01 :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		s := i32(65472)

		{
			atlas, _ := atlas_allocator_make({s, 64})
			defer atlas_allocator_destroy(&atlas)
			alloc := allocate_unwrap(t, &atlas, {s, 64})
			testing.expect_value(t, box2_d_size(alloc.rectangle).x, s)
			testing.expect_value(t, box2_d_size(alloc.rectangle).y, 64)
		}

		{
			atlas, _ := atlas_allocator_make({64, s})
			defer atlas_allocator_destroy(&atlas)
			alloc := allocate_unwrap(t, &atlas, {64, s})
			testing.expect_value(t, box2_d_size(alloc.rectangle).x, 64)
			testing.expect_value(t, box2_d_size(alloc.rectangle).y, s)
		}

		{
			atlas, _ := atlas_allocator_make({s, 64})
			defer atlas_allocator_destroy(&atlas)
			alloc := allocate_unwrap(t, &atlas, {s - 1, 64})
			testing.expect_value(t, box2_d_size(alloc.rectangle).x, s)
			testing.expect_value(t, box2_d_size(alloc.rectangle).y, 64)
		}

		{
			atlas, _ := atlas_allocator_make({64, s})
			defer atlas_allocator_destroy(&atlas)
			alloc := allocate_unwrap(t, &atlas, {64, s - 1})
			testing.expect_value(t, box2_d_size(alloc.rectangle).x, 64)
			testing.expect_value(t, box2_d_size(alloc.rectangle).y, s)
		}
	}

	// Because of potential alignment we won't necessarily
	// succeed at allocation something this big
	s := i32(max(u16))

	{
		atlas, _ := atlas_allocator_make({s, 64})
		defer atlas_allocator_destroy(&atlas)
		if alloc, ok := atlas_allocator_allocate(&atlas, {s, 64}); ok {
			testing.expect_value(t, box2_d_size(alloc.rectangle).x, s)
			testing.expect_value(t, box2_d_size(alloc.rectangle).y, 64)
		}
	}

	{
		atlas, _ := atlas_allocator_make({64, s})
		defer atlas_allocator_destroy(&atlas)
		if alloc, ok := atlas_allocator_allocate(&atlas, {64, s}); ok {
			testing.expect_value(t, box2_d_size(alloc.rectangle).x, 64)
			testing.expect_value(t, box2_d_size(alloc.rectangle).y, s)
		}
	}
}

@(test)
port__allocator__fuzz_02 :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas, _ := atlas_allocator_make({1000, 1000})
	defer atlas_allocator_destroy(&atlas)

	_, ok := atlas_allocator_allocate(&atlas, {255, 65599})
	testing.expect(t, !ok)
}

@(test)
port__allocator__fuzz_03 :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas, _ := atlas_allocator_make({1000, 1000})
	defer atlas_allocator_destroy(&atlas)

	sizes := []Size{{999, 128}, {168492810, 10}, {45, 96}, {-16711926, 0}}

	allocations := make([dynamic]Allocation)
	defer delete(allocations)
	allocated_space := i32(0)

	for size in sizes {
		if alloc, ok := atlas_allocator_allocate(&atlas, size); ok {
			append(&allocations, alloc)
			allocated_space += box2_d_area(alloc.rectangle)
			testing.expect_value(t, allocated_space, atlas.allocated_space)
		}
	}

	for &alloc in allocations {
		deallocate(t, &atlas, alloc.id)

		allocated_space -= box2_d_area(alloc.rectangle)
		testing.expect_value(t, allocated_space, atlas.allocated_space)
	}

	testing.expect_value(t, atlas.allocated_space, 0)
}

@(test)
port__allocator__fuzz_04 :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas, _ := atlas_allocator_make({1000, 1000})
	defer atlas_allocator_destroy(&atlas)

	_, ok := atlas_allocator_allocate(&atlas, {2560, 2147483647})
	testing.expect(t, !ok)
}

@(test)
port__allocator__issue_17_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas, _ := atlas_allocator_make({1024, 1024})
	defer atlas_allocator_destroy(&atlas)

	a := allocate_unwrap(t, &atlas, {100, 300})
	b := allocate_unwrap(t, &atlas, {500, 200})

	testing.expect_value(t, a.rectangle, atlas_get(t, &atlas, a.id))
	testing.expect_value(t, b.rectangle, atlas_get(t, &atlas, b.id))

	deallocate(t, &atlas, a.id)

	c := allocate_unwrap(t, &atlas, {300, 200})

	testing.expect_value(t, b.rectangle, atlas_get(t, &atlas, b.id))
	testing.expect_value(t, c.rectangle, atlas_get(t, &atlas, c.id))

	deallocate(t, &atlas, c.id)
	deallocate(t, &atlas, b.id)
}

@(test)
port__allocator__issue_17_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas, _ := atlas_allocator_make({1000, 1000})
	defer atlas_allocator_destroy(&atlas)

	_, ok1 := atlas_allocator_allocate(&atlas, {100, 1001})
	testing.expect(t, !ok1)
	_, ok2 := atlas_allocator_allocate(&atlas, {1001, 1000})
	testing.expect(t, !ok2)
	a := allocate_unwrap(t, &atlas, {1000, 1000})

	testing.expect_value(t, a.rectangle, atlas_get(t, &atlas, a.id))

	deallocate(t, &atlas, a.id)
}

@(test)
port__allocator__issue_35 :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas, _ := atlas_allocator_make({1000, 1000})
	defer atlas_allocator_destroy(&atlas)
	// This creates a shelf that takes the entire height of the
	// atlas.
	a := allocate_unwrap(t, &atlas, {100, 1000})
	// The atlas's ony shelf would be a poor fit because the height
	// is 5 times larger than the allocation, but it is the only
	// one so the allocator should take it and manage to allocate.
	b := allocate_unwrap(t, &atlas, {900, 200})

	deallocate(t, &atlas, a.id)
	deallocate(t, &atlas, b.id)
}

@(test)
port__allocator__bad_fit :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Allocate items with heights that are far appart and enough vertical
	// space in the atlas. All three allocations should end up in their own
	// shelf.
	a := Size{100, 300}
	b := Size{100, 100}
	c := Size{100, 30}
	// Try multiple permutations of the allocation order.
	orders := [6][3]Size{{a, b, c}, {c, b, a}, {a, c, b}, {c, a, b}, {b, a, c}, {b, c, a}}
	for order in orders {
		s1, s2, s3 := order[0], order[1], order[2]
		atlas, _ := atlas_allocator_make({1000, 1000})
		defer atlas_allocator_destroy(&atlas)

		a1 := allocate_unwrap(t, &atlas, s1)
		a2 := allocate_unwrap(t, &atlas, s2)
		a3 := allocate_unwrap(t, &atlas, s3)

		testing.expect(t, a1.rectangle.min.y != a2.rectangle.min.y)
		testing.expect(t, a2.rectangle.min.y != a3.rectangle.min.y)
		testing.expect(t, a1.rectangle.min.y != a3.rectangle.min.y)
		testing.expect(t, a1.rectangle.max.y != a2.rectangle.max.y)
		testing.expect(t, a2.rectangle.max.y != a3.rectangle.max.y)
		testing.expect(t, a1.rectangle.max.y != a3.rectangle.max.y)

		deallocate(t, &atlas, a1.id)
		deallocate(t, &atlas, a2.id)
		deallocate(t, &atlas, a3.id)
	}
}

@(test)
port__allocator__max_items :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas, _ := atlas_allocator_make({4096, 4096})
	defer atlas_allocator_destroy(&atlas)

	testing.expect_value(t, atlas.allocated_space, 0)
	testing.expect(t, atlas_is_empty(&atlas))
	full := allocate_unwrap(t, &atlas, {4096, 4096})
	deallocate(t, &atlas, full.id)
	testing.expect_value(t, atlas.allocated_space, 0)
	testing.expect(t, atlas_is_empty(&atlas))

	ids := make([dynamic]Alloc_Id, context.temp_allocator)
	for {
		a := atlas_allocator_allocate(&atlas, {1, 1 if len(ids) % 2 == 0 else 20}) or_break
		append(&ids, a.id)
	}

	#reverse for id in ids {
		deallocate(t, &atlas, id)
	}

	testing.expect_value(t, atlas.allocated_space, 0)
	testing.expect(t, atlas_is_empty(&atlas))
	allocate_unwrap(t, &atlas, {4096, 4096})
}

// The package's example.
@(test)
port__lib__doc_example :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas, err := atlas_allocator_make({1000, 1000})
	defer atlas_allocator_destroy(&atlas)
	testing.expect_value(t, err, "")

	a := allocate_unwrap(t, &atlas, {100, 100})
	b := allocate_unwrap(t, &atlas, {900, 200})

	deallocate(t, &atlas, a.id)

	c := allocate_unwrap(t, &atlas, {300, 200})

	deallocate(t, &atlas, c.id)
	deallocate(t, &atlas, b.id)
}

// Misuse is an error that says what was wrong.
@(test)
port__allocator__misuse_errors_carry_the_panic_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		atlas, err := atlas_allocator_make({0, 10})
		defer atlas_allocator_destroy(&atlas)
		testing.expect_value(t, err, "assertion failed: self.size.width > 0")
		testing.expect_value(t, len(atlas.shelves), 0)
	}
	{
		atlas, err := atlas_allocator_make({64, 64})
		defer atlas_allocator_destroy(&atlas)
		testing.expect_value(t, err, "")
		a := allocate_unwrap(t, &atlas, {10, 10})
		deallocate(t, &atlas, a.id)
		testing.expect_value(t, atlas_allocator_deallocate(&atlas, a.id), "assertion failed: allocated")
	}
}

// One line of testdata/scripts.tsv, in the oracle's text form.
format_allocation :: proc(allocation: Allocation, ok: bool) -> string {
	if !ok {
		return "none"
	}
	r := allocation.rectangle
	return fmt.tprintf("%d,%d,%d,%d,%d", u32(allocation.id), r.min.x, r.min.y, r.max.x, r.max.y)
}

// `err` as the oracle writes it: `ok`, or `panic:` and the escaped message.
format_error :: proc(err: Error) -> string {
	if err == "" {
		return "ok"
	}
	escaped, _ := strings.replace_all(string(err), "\\", "\\\\", context.temp_allocator)
	escaped, _ = strings.replace_all(escaped, "\n", "\\n", context.temp_allocator)
	escaped, _ = strings.replace_all(escaped, "\t", "\\t", context.temp_allocator)
	return fmt.tprintf("panic:%s", escaped)
}

parse_i32 :: proc(s: string) -> (i32, bool) {
	v, ok := strconv.parse_i64_of_base(s, 10)
	if !ok || v < i64(min(i32)) || v > i64(max(i32)) {
		return 0, false
	}
	return i32(v), true
}

// At most this many mismatches are reported.
MAX_REPORTED :: 20

// Replays every script of testdata/scripts.tsv through this package and
// compares each call's result and the allocated space after it with the
// oracle's. Where the oracle panics on an index out of bounds in `allocate` (an
// atlas left with no shelf), no allocation is returned.
@(test)
port__allocator__scripts_match_etagere :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Cloned: the loop frees the temp allocator after every row.
	path := strings.clone(testkit.package_file("testdata/scripts.tsv"))
	defer delete(path)
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(read_err))
		return
	}
	defer delete(data)

	atlas: Atlas_Allocator
	defer atlas_allocator_destroy(&atlas)
	have_atlas := false
	script := ""
	checked := 0
	mismatches := 0
	line_no := 0
	text := string(data)
	for row in strings.split_lines_iterator(&text) {
		line_no += 1
		defer free_all(context.temp_allocator)
		if row == "" || row[0] == '#' {
			continue
		}
		fields := strings.split(row, "\t", context.temp_allocator)
		got, want: string
		bad := false
		switch fields[0] {
		case "script":
			atlas_allocator_destroy(&atlas)
			have_atlas = false
			script = fields[1] if len(fields) > 1 else ""
			err: Error
			if len(fields) == 6 && fields[2] == "new" {
				w, ok_w := parse_i32(fields[3])
				h, ok_h := parse_i32(fields[4])
				if !ok_w || !ok_h {
					bad = true
					break
				}
				atlas, err = atlas_allocator_make({w, h})
				want = fields[5]
			} else if len(fields) == 10 && fields[2] == "options" {
				v: [6]i32
				for i in 0 ..< 6 {
					ok: bool
					if v[i], ok = parse_i32(fields[3 + i]); !ok {
						bad = true
					}
				}
				if bad {
					break
				}
				options := Allocator_Options {
					alignment        = {v[2], v[3]},
					vertical_shelves = v[4] != 0,
					num_columns      = v[5],
				}
				atlas, err = atlas_allocator_with_options({v[0], v[1]}, options)
				want = fields[9]
			} else {
				bad = true
				break
			}
			have_atlas = err == ""
			got = format_error(err)
		case "alloc":
			if len(fields) != 5 || !have_atlas {
				bad = true
				break
			}
			w, ok_w := parse_i32(fields[1])
			h, ok_h := parse_i32(fields[2])
			if !ok_w || !ok_h {
				bad = true
				break
			}
			allocation, ok := atlas_allocator_allocate(&atlas, {w, h})
			want = fmt.tprintf("%s\t%s", fields[3], fields[4])
			if strings.has_prefix(fields[3], "panic:index out of bounds") {
				// The atlas has no shelf.
				want = fmt.tprintf("none\t%s", fields[4])
			}
			got = fmt.tprintf("%s\t%d", format_allocation(allocation, ok), atlas.allocated_space)
		case "free":
			if len(fields) != 4 || !have_atlas {
				bad = true
				break
			}
			id, ok_id := strconv.parse_u64_of_base(fields[1], 10)
			if !ok_id || id > u64(max(u32)) {
				bad = true
				break
			}
			err := atlas_allocator_deallocate(&atlas, Alloc_Id(id))
			want = fmt.tprintf("%s\t%s", fields[2], fields[3])
			got = fmt.tprintf("%s\t%d", format_error(err), atlas.allocated_space)
		case:
			bad = true
		}
		if bad {
			testing.expectf(t, false, "%s:%d: malformed row", path, line_no)
			return
		}
		checked += 1
		if got != want {
			mismatches += 1
			if mismatches <= MAX_REPORTED {
				testing.expectf(t, false, "%s:%d (%s): %s gives %q, want %q", path, line_no, script, row, got, want)
			}
		}
	}
	testing.expectf(t, mismatches == 0, "%d of %d rows differ from etagere", mismatches, checked)
	testing.expectf(t, checked > 0, "no rows in %s", path)
}
