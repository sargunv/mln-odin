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
Test_Upload :: struct {
	buffer: u32,
	offset: u32,
	data:   []u8,
}

// Expects the uploads of `writes` to be `expected`.
@(private = "file")
expect_upload :: proc(t: ^testing.T, writes: []Test_Write, expected: []Test_Upload, loc := #caller_location) {
	pending := pending_make()
	defer pending_destroy(&pending)
	for w in writes {
		pending_gather(&pending, w.buffer, w.offset, w.data, w.padded)
	}
	words: [dynamic]u32
	defer delete(words)
	pending_prepare(&pending, &words)
	if !testing.expect_value(t, len(words), 4 * len(expected), loc) {
		return
	}
	for upload, i in expected {
		at, buffer, offset, size := words[4 * i], words[4 * i + 1], words[4 * i + 2], words[4 * i + 3]
		testing.expect_value(t, buffer, upload.buffer, loc)
		testing.expect_value(t, offset, upload.offset, loc)
		bytes := pending.data[at:at + size]
		testing.expectf(t, slice.equal(bytes, upload.data), "%v, not %v", bytes, upload.data, loc = loc)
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
	)
}

@(test)
writes__tests__padding_joins_writes_to_neighboring_slots :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_upload(
		t,
		{{0, 0, {1, 1, 1, 1}, 8}, {0, 8, {2, 2, 2, 2}, 8}},
		{{0, 0, {1, 1, 1, 1, 0, 0, 0, 0, 2, 2, 2, 2, 0, 0, 0, 0}}},
	)
}

@(test)
writes__tests__single_write_run_points_directly_into_gathered_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	pending := pending_make()
	defer pending_destroy(&pending)
	pending_gather(&pending, 7, 16, {10, 20, 30, 40}, 4)
	words: [dynamic]u32
	defer delete(words)
	pending_prepare(&pending, &words)
	testing.expect_value(t, len(pending.data), 4)
	testing.expectf(t, slice.equal(words[:], []u32{0, 7, 16, 4}), "%v", words)
}
