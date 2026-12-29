#+test
#+private file
package mln_backends_webgpu

import "core:slice"
import "core:testing"
import "mln:support/testkit"

@(private = "file")
Test_Write :: struct {
	buffer: u32,
	offset: u64,
	data:   []u8,
	padded: u64,
}

@(private = "file")
Test_Copy :: struct {
	buffer: u32,
	offset: u64,
	data:   []u8,
}

// Expects the copies that upload `writes` to be `expected`, of `size` bytes in
// all.
@(private = "file")
expect_upload :: proc(t: ^testing.T, writes: []Test_Write, expected: []Test_Copy, size: u64, loc := #caller_location) {
	pending := pending_make()
	defer pending_destroy(&pending)
	for w in writes {
		pending_gather(&pending, w.buffer, w.offset, w.data, w.padded)
	}
	planned := pending_plan(&pending)
	testing.expect_value(t, planned, size, loc)
	upload := make([]u8, int(planned))
	defer delete(upload)
	pending_fill(&pending, upload)
	if !testing.expect_value(t, len(pending.runs), len(expected), loc) {
		return
	}
	for run, i in pending.runs {
		testing.expect_value(t, run.buffer, expected[i].buffer, loc)
		testing.expect_value(t, run.offset, expected[i].offset, loc)
		bytes := upload[run.at:run.at + run.size]
		testing.expectf(t, slice.equal(bytes, expected[i].data), "%v, not %v", bytes, expected[i].data, loc = loc)
	}
}

@(test)
writes__tests__merges_touching_writes_into_one_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_upload(
		t,
		{
			{1, 8, {3, 3, 3, 3}, 4},
			{0, 0, {1, 1, 1, 1}, 4},
			{1, 0, {2, 2, 2, 2, 2, 2, 2, 2}, 8},
			{0, 8, {4, 4, 4, 4}, 4},
		},
		{{0, 0, {1, 1, 1, 1}}, {0, 8, {4, 4, 4, 4}}, {1, 0, {2, 2, 2, 2, 2, 2, 2, 2, 3, 3, 3, 3}}},
		20,
	)
}

@(test)
writes__tests__later_writes_win_where_they_overlap :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_upload(
		t,
		{
			{0, 4, {1, 1, 1, 1, 1, 1, 1, 1}, 8},
			{0, 0, {2, 2, 2, 2, 2, 2, 2, 2}, 8},
			{0, 8, {3, 3, 3, 3}, 4},
			{0, 4, {4, 4, 4, 4}, 4},
		},
		{{0, 0, {2, 2, 2, 2, 4, 4, 4, 4, 3, 3, 3, 3}}},
		12,
	)
}

@(test)
writes__tests__padding_joins_writes_to_neighboring_slots :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_upload(
		t,
		{{0, 0, {1, 1, 1, 1}, 8}, {0, 8, {2, 2, 2, 2}, 8}},
		{{0, 0, {1, 1, 1, 1, 0, 0, 0, 0, 2, 2, 2, 2, 0, 0, 0, 0}}},
		16,
	)
}
