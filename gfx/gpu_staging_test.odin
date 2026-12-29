#+test
#+private file
package mln_gfx

import "core:slice"
import "core:testing"
import "mln:support/testkit"

// An error that says nothing; nil is success.
Unit_Error :: Maybe(struct {})

// Memory named by the order it was made in.
take :: proc(
	t: ^testing.T,
	pages: ^Staging_Pages(int),
	made: ^int,
	serial: u64,
	completed: u64,
	size: u64,
	loc := #caller_location,
) -> (
	int,
	u64,
) {
	new_ :: proc(size: u64, made: ^int) -> (memory: int, err: Unit_Error) {
		made^ += 1
		return made^, nil
	}
	memory, offset, err := staging_pages_take(pages, serial, completed, size, 16, new_, made)
	if err != nil || memory == nil {
		testing.fail_now(t, "take", loc)
	}
	return memory^, offset
}

expect_taken :: proc(
	t: ^testing.T,
	memory: int,
	offset: u64,
	want_memory: int,
	want_offset: u64,
	message := "",
	loc := #caller_location,
) {
	testing.expectf(
		t,
		memory == want_memory && offset == want_offset,
		"(%v, %v) != (%v, %v) %s",
		memory,
		offset,
		want_memory,
		want_offset,
		message,
		loc = loc,
	)
}

@(test)
gpu__staging__tests__writes_share_a_page_within_a_batch_and_reuse_it_after :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := staging_pages_make(int)
	defer staging_pages_destroy(&pages)
	made := 0
	memory, offset := take(t, &pages, &made, 1, 0, 10)
	expect_taken(t, memory, offset, 1, 0)
	memory, offset = take(t, &pages, &made, 1, 0, 10)
	expect_taken(t, memory, offset, 1, 16, "after the first, aligned")
	memory, offset = take(t, &pages, &made, 1, 0, STAGING_PAGE)
	expect_taken(t, memory, offset, 2, 0, "past the room left")
	memory, offset = take(t, &pages, &made, 2, 0, 10)
	expect_taken(t, memory, offset, 3, 0, "batch 1's pages are in flight")
	memory, offset = take(t, &pages, &made, 3, 1, 10)
	expect_taken(t, memory, offset, 1, 0, "batch 1 finished")
	memory, offset = take(t, &pages, &made, 4, 3, STAGING_PAGE + 1)
	expect_taken(t, memory, offset, 4, 0, "its own memory")
	memory, _ = take(t, &pages, &made, 5, 4, 10)
	testing.expect(t, memory != 4, "not the larger write's memory")
}

push_freed :: proc(memory: int, freed: ^[dynamic]int) {
	append(freed, memory)
}

@(test)
gpu__staging__tests__trim_keeps_only_unfinished_pages_and_a_few_finished_ones :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := staging_pages_make(int)
	defer staging_pages_destroy(&pages)
	made := 0
	for _ in 0 ..< 4 {
		take(t, &pages, &made, 1, 0, STAGING_PAGE)
	}
	take(t, &pages, &made, 1, 0, STAGING_PAGE + 1)
	take(t, &pages, &made, 2, 0, 10)
	freed := make([dynamic]int)
	defer delete(freed)
	staging_pages_trim(&pages, 1, push_freed, &freed)
	testing.expectf(t, slice.equal(freed[:], []int{3, 4, 5}), "%v: past the kept pages, and the larger one", freed)
	memory, offset := take(t, &pages, &made, 2, 1, 10)
	expect_taken(t, memory, offset, 6, 16, "the latest page stays current")
	staging_pages_free(&pages, push_freed, &freed)
	testing.expectf(t, slice.equal(freed[:], []int{3, 4, 5, 1, 2, 6}), "%v", freed)
}
