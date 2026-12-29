#+test
#+private file
package mln_third_party_pmtiles

import "core:strings"
import "core:testing"

import "mln:support/testkit"

// Writes `value` as a varint at the end of `buf`.
push_varint :: proc(buf: ^[dynamic]u8, value: u64) {
	n := value
	for n >= 0x80 {
		append(buf, 0b1000_0000 | u8(n & 0x7f))
		n >>= 7
	}
	append(buf, u8(n))
}

entry_tile_range :: proc(t: ^testing.T, tile_id: u64, run_length: u32, valid: bool) {
	// A directory with a single entry: count, tile id, run length, length, offset + 1
	buf := make([dynamic]u8)
	defer delete(buf)
	push_varint(&buf, 1)
	push_varint(&buf, tile_id)
	push_varint(&buf, u64(run_length))
	push_varint(&buf, 1)
	push_varint(&buf, 1)

	result, err := directory_try_from_bytes(buf[:])
	defer directory_destroy(&result)
	if valid {
		testing.expect(t, err == nil)
		entries := result.entries
		if !testing.expect_value(t, len(entries), 1) {
			return
		}
		testing.expect_value(t, entries[0].tile_id, tile_id)
		testing.expect_value(t, entries[0].run_length, run_length)
		// `iter_coords().count()`: the run's tile ids, each a valid `TileId`
		count := 0
		for current in u32(0) ..< entries[0].run_length {
			_, id_err := tile_id_make(entries[0].tile_id + u64(current))
			testing.expect(t, id_err == nil, "invalid entry data")
			count += 1
		}
		testing.expect_value(t, count, int(run_length))
	} else {
		_, is_invalid := err.(Pmt_Error_Invalid_Entry)
		testing.expect(t, is_invalid)
	}
}

@(test)
port__directory__tests__entry_tile_range__case_1_tile_at_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	entry_tile_range(t, MAX_TILE_ID, 1, true)
}

@(test)
port__directory__tests__entry_tile_range__case_2_run_ending_at_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	entry_tile_range(t, MAX_TILE_ID - 1, 2, true)
}

@(test)
port__directory__tests__entry_tile_range__case_3_leaf_past_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	entry_tile_range(t, max(u64), 0, true)
}

@(test)
port__directory__tests__entry_tile_range__case_4_tile_past_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	entry_tile_range(t, MAX_TILE_ID + 1, 1, false)
}

@(test)
port__directory__tests__entry_tile_range__case_5_run_past_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	entry_tile_range(t, MAX_TILE_ID, 2, false)
}

@(test)
port__directory__tests__entry_tile_range__case_6_run_overflows_u64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	entry_tile_range(t, max(u64), 2, false)
}

malformed_directory :: proc(t: ^testing.T, bytes_: []u8) {
	result, err := directory_try_from_bytes(bytes_)
	defer directory_destroy(&result)
	_, is_invalid := err.(Pmt_Error_Invalid_Entry)
	b := strings.builder_make(context.temp_allocator)
	pmt_error_format(&b, err)
	testing.expectf(t, is_invalid, "%s", strings.to_string(b))
}

@(test)
port__directory__tests__malformed_directory__case_1_too_many_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	malformed_directory(t, {0x80, 0x80, 0x80, 0x80, 0x80, 0x20})
}

@(test)
port__directory__tests__malformed_directory__case_2_varint_too_long :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes: [12]u8
	for &b in bytes {
		b = 0xFF
	}
	malformed_directory(t, bytes[:])
}

@(test)
port__directory__tests__malformed_directory__case_3_varint_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	malformed_directory(t, {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x02})
}

@(test)
port__directory__tests__malformed_directory__case_4_length_over_u32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	malformed_directory(t, {1, 0, 1, 0x80, 0x80, 0x80, 0x80, 0x20, 1})
}

@(test)
port__directory__tests__malformed_directory__case_5_zero_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	malformed_directory(t, {1, 0, 1, 0, 1})
}

@(test)
port__directory__tests__malformed_directory__case_6_tile_id_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	malformed_directory(t, {2, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01, 1, 1, 1, 1, 1, 1, 1})
}

@(test)
port__directory__tests__malformed_directory__case_7_offset_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	malformed_directory(t, {2, 0, 1, 1, 1, 2, 1, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01, 0})
}

dir_from :: proc(entries: []Dir_Entry) -> Directory {
	owned := make([dynamic]Dir_Entry, 0, len(entries))
	append(&owned, ..entries)
	return Directory{entries = owned}
}

new_tile_id :: proc(t: ^testing.T, id: u64) -> Tile_Id {
	id_, err := tile_id_make(id)
	testing.expect(t, err == nil)
	return id_
}

// TestFindTileMissing of go-pmtiles
@(test)
port__directory__tests__write_tests__find_tile_missing :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := dir_from({})
	defer directory_destroy(&dir)
	testing.expect(t, directory_find_tile_id(&dir, new_tile_id(t, 0)) == nil)
}

// TestFindTileFirstEntry of go-pmtiles
@(test)
port__directory__tests__write_tests__find_tile_first_entry :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := dir_from({Dir_Entry{tile_id = 100, offset = 1, length = 1, run_length = 1}})
	defer directory_destroy(&dir)
	entry := directory_find_tile_id(&dir, new_tile_id(t, 100))
	if entry == nil {
		testing.fail_now(t, "no entry for tile 100")
	}
	testing.expect_value(t, entry.offset, 1)
	testing.expect_value(t, entry.length, 1)
	testing.expect(t, directory_find_tile_id(&dir, new_tile_id(t, 101)) == nil)
}

// TestFindTileMultipleEntries of go-pmtiles
@(test)
port__directory__tests__write_tests__find_tile_multiple_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		// Tile found via run_length on a single entry
		dir := dir_from({Dir_Entry{tile_id = 100, offset = 1, length = 1, run_length = 2}})
		defer directory_destroy(&dir)
		entry := directory_find_tile_id(&dir, new_tile_id(t, 101))
		if entry == nil {
			testing.fail_now(t, "no entry for tile 101")
		}
		testing.expect_value(t, entry.offset, 1)
		testing.expect_value(t, entry.length, 1)
	}

	{
		// Tile found via run_length on a later entry
		dir := dir_from(
			{
				Dir_Entry{tile_id = 100, offset = 1, length = 1, run_length = 1},
				Dir_Entry{tile_id = 150, offset = 2, length = 2, run_length = 2},
			},
		)
		defer directory_destroy(&dir)
		entry := directory_find_tile_id(&dir, new_tile_id(t, 151))
		if entry == nil {
			testing.fail_now(t, "no entry for tile 151")
		}
		testing.expect_value(t, entry.offset, 2)
		testing.expect_value(t, entry.length, 2)
	}

	{
		// Tile found via run_length on the first of three entries
		dir := dir_from(
			{
				Dir_Entry{tile_id = 50, offset = 1, length = 1, run_length = 2},
				Dir_Entry{tile_id = 100, offset = 2, length = 2, run_length = 1},
				Dir_Entry{tile_id = 150, offset = 3, length = 3, run_length = 1},
			},
		)
		defer directory_destroy(&dir)
		entry := directory_find_tile_id(&dir, new_tile_id(t, 51))
		if entry == nil {
			testing.fail_now(t, "no entry for tile 51")
		}
		testing.expect_value(t, entry.offset, 1)
		testing.expect_value(t, entry.length, 1)
	}
}

// TestFindTileLeafSearch of go-pmtiles
@(test)
port__directory__tests__write_tests__find_tile_leaf_search :: proc(t: ^testing.T) {
	testkit.begin(t)
	// run_length == 0 marks a leaf directory pointer; find_tile_id returns
	// the leaf entry for any tile_id past it so the caller can fetch that leaf.
	dir := dir_from({Dir_Entry{tile_id = 100, offset = 1, length = 1, run_length = 0}})
	defer directory_destroy(&dir)
	entry := directory_find_tile_id(&dir, new_tile_id(t, 150))
	if entry == nil {
		testing.fail_now(t, "no entry for tile 150")
	}
	testing.expect_value(t, entry.offset, 1)
	testing.expect_value(t, entry.length, 1)
}
