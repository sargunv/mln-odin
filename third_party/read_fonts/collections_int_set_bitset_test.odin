#+test
#+private file
package mln_third_party_read_fonts

// What the tests collect is in temp memory. `hash_set_contains(x, y)` is
// whether a hash set that holds `x` finds `y`: equal hashes and equal values.

import "base:intrinsics"
import "core:crypto/siphash"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// ---- helpers ----

// The members, in temp memory.
collect_set :: proc(set: ^U32_Set) -> []u32 {
	out := make([dynamic]u32, context.temp_allocator)
	it := u32_set_iter(set)
	for v in u32_set_iter_next(&it) {
		append(&out, v)
	}
	return out[:]
}

// The members from the last to the first, in temp memory.
collect_set_rev :: proc(set: ^U32_Set) -> []u32 {
	out := make([dynamic]u32, context.temp_allocator)
	it := u32_set_iter(set)
	for v in u32_set_iter_next_back(&it) {
		append(&out, v)
	}
	return out[:]
}

// The members from `value` on, in temp memory.
collect_set_from :: proc(set: ^U32_Set, value: u32) -> []u32 {
	out := make([dynamic]u32, context.temp_allocator)
	it := u32_set_iter_from(set, value)
	for v in u32_set_iter_from_iter_next(&it) {
		append(&out, v)
	}
	return out[:]
}

// A `RangeInclusive<u32>`.
Inclusive :: [2]u32

// The ranges of members, in temp memory.
collect_set_ranges :: proc(set: ^U32_Set) -> []Inclusive {
	out := make([dynamic]Inclusive, context.temp_allocator)
	it := u32_set_iter_ranges(set)
	for {
		start, end, ok := u32_set_range_iter_next(&it)
		if !ok {
			break
		}
		append(&out, Inclusive{start, end})
	}
	return out[:]
}

// What the cursor yields, in temp memory.
collect_page :: proc(it: Bit_Page_Iter) -> []u32 {
	it := it
	out := make([dynamic]u32, context.temp_allocator)
	for v in bit_page_iter_next(&it) {
		append(&out, v)
	}
	return out[:]
}

// What the cursor yields from its end, in temp memory.
collect_page_rev :: proc(it: Bit_Page_Iter) -> []u32 {
	it := it
	out := make([dynamic]u32, context.temp_allocator)
	for v in bit_page_iter_next_back(&it) {
		append(&out, v)
	}
	return out[:]
}

// What the cursor yields, in temp memory.
collect_bits :: proc(it: Bitpage_Iter) -> []u32 {
	it := it
	out := make([dynamic]u32, context.temp_allocator)
	for v in bitpage_iter_next(&it) {
		append(&out, v)
	}
	return out[:]
}

// The page's ranges of members, in temp memory.
collect_page_ranges :: proc(page: ^Bit_Page) -> []Inclusive {
	out := make([dynamic]Inclusive, context.temp_allocator)
	it := bit_page_iter_ranges(page)
	for {
		start, end, ok := bitpage_range_iter_next(&it)
		if !ok {
			break
		}
		append(&out, Inclusive{start, end})
	}
	return out[:]
}

expect_slice :: proc(t: ^testing.T, got: $T/[]$E, want: []E, loc := #caller_location) -> bool {
	return testing.expectf(t, slice.equal(got, want), "got %v, want %v", got, want, loc = loc)
}

// SipHash-1-3 with zero keys.
Default_Hasher :: struct {
	state: siphash.Context,
}

default_hasher_make :: proc() -> (h: Default_Hasher) {
	key: [siphash.KEY_SIZE]u8
	siphash.init(&h.state, key[:], 1, 3)
	return
}

default_hasher_write :: proc(h: ^Default_Hasher, bytes_: []u8) {
	siphash.update(&h.state, bytes_)
}

default_hasher_finish :: proc(h: ^Default_Hasher) -> u64 {
	state := h.state
	hash: u64
	siphash.final(&state, &hash)
	return hash
}

u32_set_hash_value :: proc(set: ^U32_Set) -> u64 {
	h := default_hasher_make()
	u32_set_hash(set, &h, default_hasher_write)
	return default_hasher_finish(&h)
}

bit_page_hash_value :: proc(page: ^Bit_Page) -> u64 {
	h := default_hasher_make()
	bit_page_hash(page, &h, default_hasher_write)
	return default_hasher_finish(&h)
}

hash_set_contains :: proc(a, b: ^U32_Set) -> bool {
	return u32_set_hash_value(a) == u32_set_hash_value(b) && u32_set_equal(a, b)
}

page_hash_set_contains :: proc(a, b: ^Bit_Page) -> bool {
	return bit_page_hash_value(a) == bit_page_hash_value(b) && bit_page_equal(a, b)
}

// ---- bitset.rs ----

@(test)
port__collections__int_set__bitset__test__len :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)
	testing.expect_value(t, bitset.length, 0)
	testing.expect(t, u32_set_is_empty(&bitset))
}

@(test)
port__collections__int_set__bitset__test__from_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := u32_set_empty()
	defer u32_set_destroy(&expected)
	u32_set_extend(&expected, {2, 8, 13})

	a := u32_set_from_iter({2, 8, 13})
	defer u32_set_destroy(&a)
	testing.expect(t, u32_set_equal(&a, &expected))
	b := u32_set_from_iter({8, 2, 13})
	defer u32_set_destroy(&b)
	testing.expect(t, u32_set_equal(&b, &expected))
}

@(test)
port__collections__int_set__bitset__test__iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)
	u32_set_insert(&bitset, 3)
	u32_set_insert(&bitset, 8)
	u32_set_insert(&bitset, 534)
	u32_set_insert(&bitset, 700)
	u32_set_insert(&bitset, 10000)
	u32_set_insert(&bitset, 10001)
	u32_set_insert(&bitset, 10002)

	v := collect_set(&bitset)
	expect_slice(t, v, []u32{3, 8, 534, 700, 10000, 10001, 10002})
}

bitset_check_iter_ranges :: proc(t: ^testing.T, ranges: []Inclusive, loc := #caller_location) {
	set := u32_set_empty()
	defer u32_set_destroy(&set)
	for range in ranges {
		u32_set_insert_range(&set, range[0], range[1])
	}
	items := collect_set_ranges(&set)
	expect_slice(t, items, ranges, loc)
}

@(test)
port__collections__int_set__bitset__test__iter_ranges :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset_check_iter_ranges(t, {{0, 0}})
	bitset_check_iter_ranges(t, {{4578, 4578}})
	bitset_check_iter_ranges(t, {{0, 10}, {4578, 4583}})
	bitset_check_iter_ranges(t, {{0, 700}})
	bitset_check_iter_ranges(t, {{353, 737}})

	bitset_check_iter_ranges(t, {{max(u32), max(u32)}})
	bitset_check_iter_ranges(t, {{max(u32) - 10, max(u32)}})
	bitset_check_iter_ranges(t, {{0, 5}, {max(u32) - 5, max(u32)}})

	bitset_check_iter_ranges(t, {{0, 511}, {513, 517}})
	bitset_check_iter_ranges(t, {{512, 1023}, {1025, 1027}})

	bitset_check_iter_ranges(t, {{1792, 2650}})
}

@(test)
port__collections__int_set__bitset__test__iter_ranges_zero_pages :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := u32_set_empty()
	defer u32_set_destroy(&set)

	u32_set_insert(&set, 1000)
	u32_set_insert_range(&set, 300, 511)
	u32_set_remove(&set, 1000)

	items := collect_set_ranges(&set)
	expect_slice(t, items, []Inclusive{{300, 511}})
}

@(test)
port__collections__int_set__bitset__test__iter_backwards :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)

	u32_set_insert_range(&bitset, 1, 6)
	{
		it := u32_set_iter(&bitset)
		v, ok := u32_set_iter_next(&it)
		testing.expect(t, ok && v == 1)
		v, ok = u32_set_iter_next_back(&it)
		testing.expect(t, ok && v == 6)
		v, ok = u32_set_iter_next_back(&it)
		testing.expect(t, ok && v == 5)
		v, ok = u32_set_iter_next(&it)
		testing.expect(t, ok && v == 2)
		v, ok = u32_set_iter_next(&it)
		testing.expect(t, ok && v == 3)
		v, ok = u32_set_iter_next(&it)
		testing.expect(t, ok && v == 4)
		_, ok = u32_set_iter_next(&it)
		testing.expect(t, !ok)
		_, ok = u32_set_iter_next_back(&it)
		testing.expect(t, !ok)
	}

	u32_set_insert_range(&bitset, 700, 701)
	{
		it := u32_set_iter(&bitset)
		v, ok := u32_set_iter_next(&it)
		testing.expect(t, ok && v == 1)
		v, ok = u32_set_iter_next_back(&it)
		testing.expect(t, ok && v == 701)
		v, ok = u32_set_iter_next_back(&it)
		testing.expect(t, ok && v == 700)
		v, ok = u32_set_iter_next_back(&it)
		testing.expect(t, ok && v == 6)
		v, ok = u32_set_iter_next_back(&it)
		testing.expect(t, ok && v == 5)
		v, ok = u32_set_iter_next(&it)
		testing.expect(t, ok && v == 2)
		v, ok = u32_set_iter_next(&it)
		testing.expect(t, ok && v == 3)
		v, ok = u32_set_iter_next(&it)
		testing.expect(t, ok && v == 4)
		_, ok = u32_set_iter_next(&it)
		testing.expect(t, !ok)
		_, ok = u32_set_iter_next_back(&it)
		testing.expect(t, !ok)
	}

	v := collect_set_rev(&bitset)
	expect_slice(t, []u32{701, 700, 6, 5, 4, 3, 2, 1}, v)
}

@(test)
port__collections__int_set__bitset__test__iter_from :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		bitset := u32_set_empty()
		defer u32_set_destroy(&bitset)
		u32_set_extend(&bitset, {5, 7, 10, 1250, 1300, 3001})

		expect_slice(t, collect_set_from(&bitset, 0), []u32{5, 7, 10, 1250, 1300, 3001})

		expect_slice(t, collect_set_from(&bitset, 4), []u32{5, 7, 10, 1250, 1300, 3001})
		expect_slice(t, collect_set_from(&bitset, 5), []u32{5, 7, 10, 1250, 1300, 3001})
		expect_slice(t, collect_set_from(&bitset, 6), []u32{7, 10, 1250, 1300, 3001})

		expect_slice(t, collect_set_from(&bitset, 10), []u32{10, 1250, 1300, 3001})

		expect_slice(t, collect_set_from(&bitset, 700), []u32{1250, 1300, 3001})

		expect_slice(t, collect_set_from(&bitset, 1250), []u32{1250, 1300, 3001})
		expect_slice(t, collect_set_from(&bitset, 1251), []u32{1300, 3001})

		expect_slice(t, collect_set_from(&bitset, 3000), []u32{3001})
		expect_slice(t, collect_set_from(&bitset, 3001), []u32{3001})
		testing.expect_value(t, len(collect_set_from(&bitset, 3002)), 0)
		testing.expect_value(t, len(collect_set_from(&bitset, 5000)), 0)
		testing.expect_value(t, len(collect_set_from(&bitset, max(u32))), 0)

		u32_set_insert(&bitset, max(u32))
		expect_slice(t, collect_set_from(&bitset, max(u32)), []u32{max(u32)})
		expect_slice(t, collect_set_from(&bitset, max(u32) - 1), []u32{max(u32)})
	}

	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)
	u32_set_extend(&bitset, {510, 511, 512})

	expect_slice(t, collect_set_from(&bitset, 509), []u32{510, 511, 512})
	expect_slice(t, collect_set_from(&bitset, 510), []u32{510, 511, 512})
	expect_slice(t, collect_set_from(&bitset, 511), []u32{511, 512})
	expect_slice(t, collect_set_from(&bitset, 512), []u32{512})
	testing.expect(t, len(collect_set_from(&bitset, 513)) == 0)
}

// The value that a search found, or `want` nil for none.
expect_found :: proc(t: ^testing.T, value: u32, ok: bool, want: Maybe(u32), loc := #caller_location) -> bool {
	got: Maybe(u32)
	if ok {
		got = value
	}
	return testing.expect_value(t, got, want, loc)
}

expect_next_after :: proc(t: ^testing.T, set: ^U32_Set, value: u32, want: Maybe(u32), loc := #caller_location) {
	next, ok := u32_set_next_after(set, value)
	expect_found(t, next, ok, want, loc)
}

expect_next_absent_after :: proc(t: ^testing.T, set: ^U32_Set, value: u32, want: Maybe(u32), loc := #caller_location) {
	next, ok := u32_set_next_absent_after(set, value)
	expect_found(t, next, ok, want, loc)
}

@(test)
port__collections__int_set__bitset__test__next_after :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)
	expect_next_after(t, &bitset, 0, nil)
	expect_next_after(t, &bitset, max(u32), nil)

	u32_set_extend(&bitset, {5, 7, 10, 63, 64, 511, 512, 1250, 1300, 3001})
	expect_next_after(t, &bitset, 0, 5)
	expect_next_after(t, &bitset, 4, 5)
	expect_next_after(t, &bitset, 5, 7)
	expect_next_after(t, &bitset, 10, 63)
	// across element boundaries within a page
	expect_next_after(t, &bitset, 63, 64)
	expect_next_after(t, &bitset, 64, 511)
	// across page boundaries
	expect_next_after(t, &bitset, 511, 512)
	expect_next_after(t, &bitset, 512, 1250)
	expect_next_after(t, &bitset, 700, 1250)
	expect_next_after(t, &bitset, 1300, 3001)
	expect_next_after(t, &bitset, 3001, nil)
	expect_next_after(t, &bitset, max(u32), nil)

	u32_set_insert(&bitset, max(u32))
	expect_next_after(t, &bitset, 3001, max(u32))
	expect_next_after(t, &bitset, max(u32) - 1, max(u32))
	expect_next_after(t, &bitset, max(u32), nil)

	// Pages emptied by removal are skipped.
	u32_set_remove_range(&bitset, 512, 3001)
	expect_next_after(t, &bitset, 64, 511)
	expect_next_after(t, &bitset, 511, max(u32))
}

@(test)
port__collections__int_set__bitset__test__next_after_matches_iter_from :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)
	u32_set_extend(&bitset, {0, 1, 62, 63, 64, 127, 128, 500, 511, 512, 1023, 1024, 2000})
	for value in u32(0) ..= 2100 {
		it := u32_set_iter_from(&bitset, value + 1)
		want, want_ok := u32_set_iter_from_iter_next(&it)
		next, ok := u32_set_next_after(&bitset, value)
		testing.expectf(t, next == want && ok == want_ok, "value %d", value)
	}
}

@(test)
port__collections__int_set__bitset__test__next_after_with_stale_page_lookup :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)
	u32_set_extend(&bitset, {1000, 1100})
	// Caches the page map index of the page holding 1000 and 1100.
	expect_next_after(t, &bitset, 1000, 1100)
	expect_next_absent_after(t, &bitset, 999, 1001)

	// Inserting an earlier page shifts the page map indices.
	u32_set_insert(&bitset, 5)
	expect_next_after(t, &bitset, 1000, 1100)
	expect_next_after(t, &bitset, 0, 5)
	expect_next_after(t, &bitset, 5, 1000)
	expect_next_absent_after(t, &bitset, 999, 1001)
	expect_next_absent_after(t, &bitset, 4, 6)
}

@(test)
port__collections__int_set__bitset__test__next_absent_after :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		bitset := u32_set_empty()
		defer u32_set_destroy(&bitset)
		expect_next_absent_after(t, &bitset, 0, 1)
		expect_next_absent_after(t, &bitset, max(u32) - 1, max(u32))
		expect_next_absent_after(t, &bitset, max(u32), nil)

		u32_set_extend(&bitset, {5, 6, 7, 63, 64})
		expect_next_absent_after(t, &bitset, 3, 4)
		expect_next_absent_after(t, &bitset, 4, 8)
		expect_next_absent_after(t, &bitset, 7, 8)
		// across element boundaries within a page
		expect_next_absent_after(t, &bitset, 62, 65)

		// Full pages are skipped, whether or not the next page exists.
		u32_set_insert_range(&bitset, 1000, 2047)
		expect_next_absent_after(t, &bitset, 999, 2048)
		u32_set_insert_range(&bitset, 2048, 2500)
		expect_next_absent_after(t, &bitset, 999, 2501)
		expect_next_absent_after(t, &bitset, 2500, 2501)

		// Pages emptied by removal hold no members.
		u32_set_remove_range(&bitset, 1000, 2500)
		expect_next_absent_after(t, &bitset, 999, 1000)
	}

	// Every value up to max(u32) is a member.
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)
	u32_set_insert_range(&bitset, max(u32) - 1000, max(u32))
	expect_next_absent_after(t, &bitset, max(u32) - 2000, max(u32) - 1999)
	expect_next_absent_after(t, &bitset, max(u32) - 1002, max(u32) - 1001)
	expect_next_absent_after(t, &bitset, max(u32) - 1001, nil)
	expect_next_absent_after(t, &bitset, max(u32) - 1, nil)
}

@(test)
port__collections__int_set__bitset__test__next_absent_after_matches_contains :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)
	u32_set_extend(&bitset, {0, 1, 2, 62, 63, 64, 127, 128, 500, 511, 512, 513})
	u32_set_insert_range(&bitset, 1024, 1535)
	u32_set_insert_range(&bitset, 1600, 2100)
	for value in u32(0) ..= 2200 {
		want := value + 1
		for u32_set_contains(&bitset, want) {
			want += 1
		}
		next, ok := u32_set_next_absent_after(&bitset, value)
		testing.expectf(t, ok && next == want, "value %d", value)
	}
}

@(test)
port__collections__int_set__bitset__test__extend :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := []u32{3, 8, 534, 700, 10000, 10001, 10002}
	values_unsorted := []u32{10000, 3, 534, 700, 8, 10001, 10002}

	s1 := u32_set_empty()
	defer u32_set_destroy(&s1)
	s2 := u32_set_empty()
	defer u32_set_destroy(&s2)
	s3 := u32_set_empty()
	defer u32_set_destroy(&s3)
	s4 := u32_set_empty()
	defer u32_set_destroy(&s4)
	testing.expect_value(t, s1.length, 0)

	u32_set_extend(&s1, values)
	u32_set_extend_unsorted(&s2, values)
	u32_set_extend(&s3, values_unsorted)
	u32_set_extend_unsorted(&s4, values_unsorted)

	expect_slice(t, collect_set(&s1), values)
	expect_slice(t, collect_set(&s2), values)
	expect_slice(t, collect_set(&s3), values)
	expect_slice(t, collect_set(&s4), values)

	testing.expect_value(t, s1.length, 7)
	testing.expect_value(t, s2.length, 7)
	testing.expect_value(t, s3.length, 7)
	testing.expect_value(t, s4.length, 7)
}

@(test)
port__collections__int_set__bitset__test__insert_unordered :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)

	testing.expect(t, !u32_set_contains(&bitset, 0))
	testing.expect(t, !u32_set_contains(&bitset, 768))
	testing.expect(t, !u32_set_contains(&bitset, 1678))

	testing.expect(t, u32_set_insert(&bitset, 0))
	testing.expect(t, u32_set_insert(&bitset, 1678))
	testing.expect(t, u32_set_insert(&bitset, 768))

	testing.expect(t, u32_set_contains(&bitset, 0))
	testing.expect(t, u32_set_contains(&bitset, 768))
	testing.expect(t, u32_set_contains(&bitset, 1678))

	testing.expect(t, !u32_set_contains(&bitset, 1))
	testing.expect(t, !u32_set_contains(&bitset, 769))
	testing.expect(t, !u32_set_contains(&bitset, 1679))

	testing.expect_value(t, bitset.length, 3)
}

@(test)
port__collections__int_set__bitset__test__remove :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)

	testing.expect(t, u32_set_insert(&bitset, 0))
	testing.expect(t, u32_set_insert(&bitset, 511))
	testing.expect(t, u32_set_insert(&bitset, 512))
	testing.expect(t, u32_set_insert(&bitset, 1678))
	testing.expect(t, u32_set_insert(&bitset, 768))

	testing.expect_value(t, bitset.length, 5)

	testing.expect(t, !u32_set_remove(&bitset, 12))
	testing.expect(t, u32_set_remove(&bitset, 511))
	testing.expect(t, u32_set_remove(&bitset, 512))
	testing.expect(t, !u32_set_remove(&bitset, 512))

	testing.expect_value(t, bitset.length, 3)
	testing.expect(t, u32_set_contains(&bitset, 0))
	testing.expect(t, !u32_set_contains(&bitset, 511))
	testing.expect(t, !u32_set_contains(&bitset, 512))
}

@(test)
port__collections__int_set__bitset__test__remove_all :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)
	u32_set_extend(&bitset, {5, 7, 11, 18, 620, 2000})

	testing.expect_value(t, bitset.length, 6)

	u32_set_remove_all(&bitset, {7, 11, 13, 18, 620})
	testing.expect_value(t, bitset.length, 2)
	expect_slice(t, collect_set(&bitset), []u32{5, 2000})
}

@(test)
port__collections__int_set__bitset__test__remove_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		bitset := u32_set_empty()
		defer u32_set_destroy(&bitset)
		u32_set_extend(&bitset, {5, 7, 11, 18, 511, 620, 1023, 1024, 1200})
		testing.expect_value(t, bitset.length, 9)
		u32_set_remove_range(&bitset, 7, 620)
		testing.expect_value(t, bitset.length, 4)
		expect_slice(t, collect_set(&bitset), []u32{5, 1023, 1024, 1200})
	}

	{
		bitset := u32_set_empty()
		defer u32_set_destroy(&bitset)
		u32_set_extend(&bitset, {5, 7, 11, 18, 511, 620, 1023, 1024, 1200})
		u32_set_remove_range(&bitset, 7, 1024)
		testing.expect_value(t, bitset.length, 2)
		expect_slice(t, collect_set(&bitset), []u32{5, 1200})
	}

	{
		bitset := u32_set_empty()
		defer u32_set_destroy(&bitset)
		u32_set_extend(&bitset, {5, 7, 11, 18, 511, 620, 1023, 1024, 1200})
		u32_set_remove_range(&bitset, 2000, 2100)
		testing.expect_value(t, bitset.length, 9)
		expect_slice(t, collect_set(&bitset), []u32{5, 7, 11, 18, 511, 620, 1023, 1024, 1200})
	}

	// Remove all from one page
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)
	u32_set_extend(&bitset, {1001, 1002, 1003, 1004})
	u32_set_remove_range(&bitset, 1002, 1003)
	testing.expect(t, u32_set_contains(&bitset, 1001))
	testing.expect(t, !u32_set_contains(&bitset, 1002))
	testing.expect(t, !u32_set_contains(&bitset, 1003))
	testing.expect(t, u32_set_contains(&bitset, 1004))

	u32_set_remove_range(&bitset, 100, 200)
	testing.expect(t, u32_set_contains(&bitset, 1001))
	testing.expect(t, !u32_set_contains(&bitset, 1002))
	testing.expect(t, !u32_set_contains(&bitset, 1003))
	testing.expect(t, u32_set_contains(&bitset, 1004))

	u32_set_remove_range(&bitset, 100, 1001)
	testing.expect(t, !u32_set_contains(&bitset, 1001))
	testing.expect(t, !u32_set_contains(&bitset, 1002))
	testing.expect(t, !u32_set_contains(&bitset, 1003))
	testing.expect(t, u32_set_contains(&bitset, 1004))
}

@(test)
port__collections__int_set__bitset__test__remove_range_boundary :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := u32_set_empty()
	defer u32_set_destroy(&set)

	u32_set_remove_range(&set, max(u32) - 10, max(u32))
	testing.expect(t, !u32_set_contains(&set, max(u32)))
	u32_set_insert_range(&set, max(u32) - 10, max(u32))
	testing.expect(t, u32_set_contains(&set, max(u32)))
	u32_set_remove_range(&set, max(u32) - 10, max(u32))
	testing.expect(t, !u32_set_contains(&set, max(u32)))

	u32_set_remove_range(&set, 0, 10)
	testing.expect(t, !u32_set_contains(&set, 0))
	u32_set_insert_range(&set, 0, 10)
	testing.expect(t, u32_set_contains(&set, 0))
	u32_set_remove_range(&set, 0, 10)
	testing.expect(t, !u32_set_contains(&set, 0))
}

@(test)
port__collections__int_set__bitset__test__remove_to_empty_page :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)

	u32_set_insert(&bitset, 793)
	u32_set_insert(&bitset, 43)
	u32_set_remove(&bitset, 793)

	testing.expect(t, u32_set_contains(&bitset, 43))
	testing.expect(t, !u32_set_contains(&bitset, 793))
	testing.expect_value(t, bitset.length, 1)
}

@(test)
port__collections__int_set__bitset__test__insert_max_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)
	testing.expect(t, !u32_set_contains(&bitset, max(u32)))
	testing.expect(t, u32_set_insert(&bitset, max(u32)))
	testing.expect(t, u32_set_contains(&bitset, max(u32)))
	testing.expect(t, !u32_set_contains(&bitset, max(u32) - 1))
	testing.expect_value(t, bitset.length, 1)
}

@(test)
port__collections__int_set__bitset__test__contains_index_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_from_iter({10, 11, 12, 2023})
	defer u32_set_destroy(&bitset)
	// contains() internally uses a cache of last page index
	// ensure that outward contains() returns are unnaffected
	// by the ordering of calls.
	testing.expect(t, !u32_set_contains(&bitset, 9))
	testing.expect(t, u32_set_contains(&bitset, 10))
	testing.expect(t, u32_set_contains(&bitset, 11))
	testing.expect(t, u32_set_contains(&bitset, 12))

	testing.expect(t, !u32_set_contains(&bitset, 1200))
	testing.expect(t, !u32_set_contains(&bitset, 2022))
	testing.expect(t, u32_set_contains(&bitset, 2023))
	testing.expect(t, !u32_set_contains(&bitset, 2024))

	testing.expect(t, u32_set_contains(&bitset, 2023))
	testing.expect(t, u32_set_contains(&bitset, 11))

	testing.expect(t, !u32_set_contains(&bitset, 5000))
	testing.expect(t, u32_set_contains(&bitset, 11))
	testing.expect(t, u32_set_contains(&bitset, 2023))
	testing.expect(t, u32_set_contains(&bitset, 12))
	testing.expect(t, !u32_set_contains(&bitset, 2024))
	testing.expect(t, !u32_set_contains(&bitset, 13))

	// Caching should also work correctly if the page map is modified between lookups
	u32_set_clear(&bitset)
	u32_set_insert(&bitset, 2024)
	u32_set_insert(&bitset, 13)

	testing.expect(t, u32_set_contains(&bitset, 13))
	testing.expect(t, !u32_set_contains(&bitset, 12))

	testing.expect(t, u32_set_contains(&bitset, 2024))
	testing.expect(t, !u32_set_contains(&bitset, 2023))
}

check_process :: proc(
	t: ^testing.T,
	a, b, expected: []u32,
	op: proc(a: ^U32_Set, b: ^U32_Set),
	loc := #caller_location,
) {
	result := u32_set_from_iter(a)
	defer u32_set_destroy(&result)
	b_set := u32_set_from_iter(b)
	defer u32_set_destroy(&b_set)
	expected_set := u32_set_from_iter(expected)
	defer u32_set_destroy(&expected_set)

	op(&result, &b_set)
	testing.expect(t, u32_set_equal(&result, &expected_set), loc = loc)
	testing.expect_value(t, result.length, expected_set.length, loc = loc)
}

@(test)
port__collections__int_set__bitset__test__union :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_process(t, {}, {5}, {5}, proc(a, b: ^U32_Set) {u32_set_union(a, b)})
	check_process(t, {128}, {5}, {128, 5}, proc(a, b: ^U32_Set) {u32_set_union(a, b)})
	check_process(t, {128}, {}, {128}, proc(a, b: ^U32_Set) {u32_set_union(a, b)})
	check_process(t, {1280}, {5}, {5, 1280}, proc(a, b: ^U32_Set) {u32_set_union(a, b)})
	check_process(t, {5}, {1280}, {5, 1280}, proc(a, b: ^U32_Set) {u32_set_union(a, b)})
}

@(test)
port__collections__int_set__bitset__test__intersect :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_process(t, {}, {5}, {}, proc(a, b: ^U32_Set) {u32_set_intersect(a, b)})
	check_process(t, {5}, {}, {}, proc(a, b: ^U32_Set) {u32_set_intersect(a, b)})
	check_process(t, {1, 5, 9}, {5, 7}, {5}, proc(a, b: ^U32_Set) {u32_set_intersect(a, b)})
	check_process(t, {1, 1000, 2000}, {1000}, {1000}, proc(a, b: ^U32_Set) {u32_set_intersect(a, b)})
	check_process(t, {1000}, {1, 1000, 2000}, {1000}, proc(a, b: ^U32_Set) {u32_set_intersect(a, b)})
	check_process(t, {1, 1000, 2000}, {1000, 5000}, {1000}, proc(a, b: ^U32_Set) {u32_set_intersect(a, b)})
}

@(test)
port__collections__int_set__bitset__test__subtract :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_process(t, {}, {5}, {}, proc(a, b: ^U32_Set) {u32_set_subtract(a, b)})
	check_process(t, {5}, {}, {5}, proc(a, b: ^U32_Set) {u32_set_subtract(a, b)})
	check_process(t, {5, 1000}, {1000}, {5}, proc(a, b: ^U32_Set) {u32_set_subtract(a, b)})
	check_process(t, {5, 1000}, {5}, {1000}, proc(a, b: ^U32_Set) {u32_set_subtract(a, b)})
}

@(test)
port__collections__int_set__bitset__test__reversed_subtract :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_process(t, {}, {5}, {5}, proc(a, b: ^U32_Set) {u32_set_reversed_subtract(a, b)})
	check_process(t, {5}, {}, {}, proc(a, b: ^U32_Set) {u32_set_reversed_subtract(a, b)})
	check_process(t, {1000}, {5, 1000}, {5}, proc(a, b: ^U32_Set) {u32_set_reversed_subtract(a, b)})
	check_process(t, {5}, {5, 1000}, {1000}, proc(a, b: ^U32_Set) {u32_set_reversed_subtract(a, b)})
}

set_for_range :: proc(first: u32, last: u32) -> U32_Set {
	set := u32_set_empty()
	for i in first ..= last {
		u32_set_insert(&set, i)
	}
	return set
}

@(test)
port__collections__int_set__bitset__test__insert_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	for range in ([?][2]u32{{0, 0}, {0, 364}, {0, 511}, {512, 1023}, {0, 1023}, {364, 700}, {364, 6000}}) {
		set := u32_set_empty()
		defer u32_set_destroy(&set)
		u32_set_insert_range(&set, range[0], range[1])
		want := set_for_range(range[0], range[1])
		defer u32_set_destroy(&want)
		testing.expectf(t, u32_set_equal(&set, &want), "%v", range)
		testing.expectf(t, set.length == u64(range[1] - range[0] + 1), "%v", range)
	}
}

@(test)
port__collections__int_set__bitset__test__insert_range_on_existing :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := u32_set_empty()
	defer u32_set_destroy(&set)
	u32_set_insert(&set, 700)
	u32_set_insert(&set, 2000)
	u32_set_insert_range(&set, 32, 4000)
	want := set_for_range(32, 4000)
	defer u32_set_destroy(&want)
	testing.expect(t, u32_set_equal(&set, &want))
	testing.expect_value(t, set.length, 4000 - 32 + 1)
}

@(test)
port__collections__int_set__bitset__test__insert_range_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := u32_set_empty()
	defer u32_set_destroy(&set)
	u32_set_insert_range(&set, max(u32), max(u32))
	testing.expect(t, u32_set_contains(&set, max(u32)))
	testing.expect_value(t, set.length, 1)
}

@(test)
port__collections__int_set__bitset__test__clear :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset := u32_set_empty()
	defer u32_set_destroy(&bitset)

	u32_set_insert(&bitset, 13)
	u32_set_insert(&bitset, 670)
	testing.expect(t, u32_set_contains(&bitset, 13))
	testing.expect(t, u32_set_contains(&bitset, 670))

	u32_set_clear(&bitset)
	testing.expect(t, !u32_set_contains(&bitset, 13))
	testing.expect(t, !u32_set_contains(&bitset, 670))
	testing.expect_value(t, bitset.length, 0)
}

@(test)
port__collections__int_set__bitset__test__hash_and_eq :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset1 := u32_set_empty()
	defer u32_set_destroy(&bitset1)
	bitset2 := u32_set_empty()
	defer u32_set_destroy(&bitset2)
	bitset3 := u32_set_empty()
	defer u32_set_destroy(&bitset3)
	bitset4 := u32_set_empty()
	defer u32_set_destroy(&bitset4)

	u32_set_insert(&bitset1, 43)
	u32_set_insert(&bitset1, 793)

	u32_set_insert(&bitset2, 793)
	u32_set_insert(&bitset2, 43)

	u32_set_insert(&bitset3, 43)
	u32_set_insert(&bitset3, 793)
	u32_set_insert(&bitset3, 794)

	u32_set_insert(&bitset4, 0)

	empty1 := u32_set_empty()
	defer u32_set_destroy(&empty1)
	empty2 := u32_set_empty()
	defer u32_set_destroy(&empty2)
	testing.expect(t, u32_set_equal(&empty1, &empty2))
	testing.expect(t, u32_set_equal(&bitset1, &bitset2))
	testing.expect(t, !u32_set_equal(&bitset1, &bitset3))
	testing.expect(t, !u32_set_equal(&bitset2, &bitset3))
	testing.expect(t, u32_set_equal(&bitset4, &bitset4))

	testing.expect(t, hash_set_contains(&bitset1, &bitset2))
	testing.expect(t, !hash_set_contains(&bitset1, &bitset3))
}

@(test)
port__collections__int_set__bitset__test__hash_and_eq_with_empty_pages :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset1 := u32_set_empty()
	defer u32_set_destroy(&bitset1)
	bitset2 := u32_set_empty()
	defer u32_set_destroy(&bitset2)
	bitset3 := u32_set_empty()
	defer u32_set_destroy(&bitset3)

	u32_set_insert(&bitset1, 43)

	u32_set_insert(&bitset2, 793)
	u32_set_insert(&bitset2, 43)
	u32_set_remove(&bitset2, 793)

	u32_set_insert(&bitset3, 43)
	u32_set_insert(&bitset3, 793)

	testing.expect(t, u32_set_equal(&bitset1, &bitset2))
	testing.expect(t, !u32_set_equal(&bitset1, &bitset3))

	testing.expect(t, hash_set_contains(&bitset1, &bitset2))
}

@(test)
port__collections__int_set__bitset__test__hash_and_eq_ignore_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	bitset1 := u32_set_from_iter({5, 1027})
	defer u32_set_destroy(&bitset1)
	bitset2 := u32_set_from_iter({5, 1027})
	defer u32_set_destroy(&bitset2)

	// Modify the internal last page index cache to point at different pages.
	testing.expect(t, u32_set_contains(&bitset1, 1027))
	testing.expect(t, u32_set_contains(&bitset2, 5))

	// Hash, eq, cmp should be unnaffected:
	testing.expect(t, u32_set_equal(&bitset1, &bitset2))
	testing.expect(t, u32_set_cmp(&bitset1, &bitset2) == .Equal)
	testing.expect(t, hash_set_contains(&bitset1, &bitset2))
}

assert_ord :: proc(t: ^testing.T, lhs, rhs: []u32, ord: slice.Ordering, loc := #caller_location) {
	a := u32_set_from_iter(lhs)
	defer u32_set_destroy(&a)
	b := u32_set_from_iter(rhs)
	defer u32_set_destroy(&b)
	got := u32_set_cmp(&a, &b)
	testing.expectf(t, got == ord, "%v, %v: got %v, want %v", lhs, rhs, got, ord, loc = loc)
}

@(test)
port__collections__int_set__bitset__test__ordering :: proc(t: ^testing.T) {
	testkit.begin(t)
	EMPTY := [0]u32{}
	assert_ord(t, EMPTY[:], EMPTY[:], .Equal)
	assert_ord(t, EMPTY[:], {0}, .Less)
	assert_ord(t, {0}, {0}, .Equal)
	assert_ord(t, {0, 1, 2}, {1, 2, 3}, .Less)
	assert_ord(t, {0, 1, 4}, {1, 2, 3}, .Less)
	assert_ord(t, {1, 2, 3}, {0, 2, 4}, .Greater)
	assert_ord(t, {5, 4, 0}, {1, 2, 3}, .Less) // out of order
	assert_ord(t, {1, 2, 3}, {1, 2, 3, 4}, .Less) // out of order
	assert_ord(t, {2, 3, 4}, {1, 2, 3, 4, 5}, .Greater) // out of order

	assert_ord(t, {1000, 2000, 3000}, {1000, 2000, 3000, 4000}, .Less) // out of order
	assert_ord(t, {1000, 1001}, {1000, 2000}, .Less) // out of order
	assert_ord(t, {2000, 3000, 4000}, {1000, 2000, 3000, 4000, 5000}, .Greater) // out of order
}

assert_intersects :: proc(t: ^testing.T, lhs, rhs: ^U32_Set, expected: bool, loc := #caller_location) {
	testing.expect_value(t, u32_set_intersects_set(lhs, rhs), expected, loc = loc)
	testing.expect_value(t, u32_set_intersects_set(rhs, lhs), expected, loc = loc)
}

@(test)
port__collections__int_set__bitset__test__intersects :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		a := u32_set_from_iter({2, 4, 5, 2057, 7000})
		defer u32_set_destroy(&a)
		b := u32_set_from_iter({3})
		defer u32_set_destroy(&b)
		c := u32_set_from_iter({2058})
		defer u32_set_destroy(&c)
		d := u32_set_from_iter({2057, 3000})
		defer u32_set_destroy(&d)
		e := u32_set_from_iter({3, 7000})
		defer u32_set_destroy(&e)

		assert_intersects(t, &a, &b, false)
		assert_intersects(t, &a, &c, false)
		assert_intersects(t, &e, &d, false)

		assert_intersects(t, &a, &d, true)
		assert_intersects(t, &a, &e, true)
		assert_intersects(t, &b, &e, true)
	}

	// Check that page map population orderdoes not impact the check
	a := u32_set_empty()
	defer u32_set_destroy(&a)
	u32_set_insert(&a, 4000)
	u32_set_insert(&a, 0)

	b := u32_set_from_iter({4000})
	defer u32_set_destroy(&b)

	assert_intersects(t, &a, &b, true)
}

@(test)
port__collections__int_set__bitset__test__is_subset :: proc(t: ^testing.T) {
	testkit.begin(t)
	empty := u32_set_empty()
	defer u32_set_destroy(&empty)
	a := u32_set_from_iter({2, 4, 5, 2057, 7000})
	defer u32_set_destroy(&a)
	b := u32_set_from_iter({2, 4, 5, 2057, 7000, 8000})
	defer u32_set_destroy(&b)
	c := u32_set_from_iter({2, 4, 5})
	defer u32_set_destroy(&c)
	d := u32_set_from_iter({2, 4, 6, 2057, 7000}) // same len as a, different element on page 0
	defer u32_set_destroy(&d)
	e := u32_set_from_iter({2, 4, 5, 3000, 7000}) // same len as a, different major page
	defer u32_set_destroy(&e)

	testing.expect(t, u32_set_is_subset(&empty, &empty))
	testing.expect(t, u32_set_is_subset(&empty, &a))
	testing.expect(t, u32_set_is_subset(&a, &a))
	testing.expect(t, u32_set_is_subset(&a, &b))
	testing.expect(t, u32_set_is_subset(&c, &a))
	testing.expect(t, u32_set_is_subset(&c, &b))

	// Fails via length check:
	testing.expect(t, !u32_set_is_subset(&b, &a))
	testing.expect(t, !u32_set_is_subset(&a, &c))
	testing.expect(t, !u32_set_is_subset(&a, &empty))

	// Fails via bitwise check (same len):
	testing.expect(t, !u32_set_is_subset(&a, &d))
	testing.expect(t, !u32_set_is_subset(&d, &a))

	// Fails via page matching check (different major page, same len):
	testing.expect(t, !u32_set_is_subset(&a, &e))
	testing.expect(t, !u32_set_is_subset(&e, &a))

	// Test with empty pages present in self
	a_with_empty_page := u32_set_empty()
	defer u32_set_destroy(&a_with_empty_page)
	u32_set_insert(&a_with_empty_page, 100)
	u32_set_insert(&a_with_empty_page, 2057)
	u32_set_remove(&a_with_empty_page, 100) // page for 100 remains in page_map but is empty
	testing.expect(t, u32_set_is_subset(&a_with_empty_page, &b))
}

@(test)
port__collections__int_set__bitset__test__intersection_len :: proc(t: ^testing.T) {
	testkit.begin(t)
	empty := u32_set_empty()
	defer u32_set_destroy(&empty)
	a := u32_set_from_iter({2, 4, 5, 2057, 7000})
	defer u32_set_destroy(&a)
	b := u32_set_from_iter({4, 5, 2057, 9000})
	defer u32_set_destroy(&b)
	c := u32_set_from_iter({1, 3, 10000})
	defer u32_set_destroy(&c)

	testing.expect_value(t, u32_set_intersection_len(&empty, &a), 0)
	testing.expect_value(t, u32_set_intersection_len(&a, &empty), 0)
	testing.expect_value(t, u32_set_intersection_len(&a, &a), 5)

	testing.expect_value(t, u32_set_intersection_len(&a, &b), 3)
	testing.expect_value(t, u32_set_intersection_len(&b, &a), 3)

	testing.expect_value(t, u32_set_intersection_len(&a, &c), 0)
	testing.expect_value(t, u32_set_intersection_len(&c, &a), 0)
}

// ---- bitpage.rs ----

// Create a new page with all bits set.
bit_page_make_ones :: proc() -> Bit_Page {
	page: Bit_Page
	for &elem in page.storage {
		elem = max(Element)
	}
	page.length = PAGE_SIZE * ELEM_BITS
	return page
}

bit_page_from_iter :: proc(iter: []u32) -> Bit_Page {
	out := Bit_Page{}
	for v in iter {
		bit_page_insert(&out, v)
	}
	return out
}

@(test)
port__collections__int_set__bitpage__test__test_iter_bit_indices :: proc(t: ^testing.T) {
	testkit.begin(t)
	items := collect_bits(bitpage_iter_make(0))
	testing.expect_value(t, len(items), 0)

	items = collect_bits(bitpage_iter_make(1))
	expect_slice(t, items, []u32{0})

	items = collect_bits(bitpage_iter_make(0b1100))
	expect_slice(t, items, []u32{2, 3})

	items = collect_bits(bitpage_iter_make(1 << 63))
	expect_slice(t, items, []u32{63})

	items = collect_bits(bitpage_iter_make((1 << 47) | (1 << 63)))
	expect_slice(t, items, []u32{47, 63})

	all := collect_bits(bitpage_iter_make(max(Element)))
	all_max, max_ok := slice.max(all)
	testing.expect(t, max_ok && all_max == ELEM_BITS - 1)
	all_min, min_ok := slice.min(all)
	testing.expect(t, min_ok && all_min == 0)
}

@(test)
port__collections__int_set__bitpage__test__test_iter_bit_indices_backwards :: proc(t: ^testing.T) {
	testkit.begin(t)
	v: u32
	ok: bool
	{
		it := bitpage_iter_make(0)
		_, ok = bitpage_iter_next(&it)
		testing.expect(t, !ok)
		_, ok = bitpage_iter_next_back(&it)
		testing.expect(t, !ok)
	}

	{
		it := bitpage_iter_make((1 << 1) | (1 << 2) | (1 << 3) | (1 << 4) | (1 << 5) | (1 << 6))
		v, ok = bitpage_iter_next(&it)
		testing.expect(t, ok && v == 1)
		v, ok = bitpage_iter_next_back(&it)
		testing.expect(t, ok && v == 6)
		v, ok = bitpage_iter_next_back(&it)
		testing.expect(t, ok && v == 5)
		v, ok = bitpage_iter_next(&it)
		testing.expect(t, ok && v == 2)
		v, ok = bitpage_iter_next(&it)
		testing.expect(t, ok && v == 3)
		v, ok = bitpage_iter_next(&it)
		testing.expect(t, ok && v == 4)
		_, ok = bitpage_iter_next(&it)
		testing.expect(t, !ok)
		_, ok = bitpage_iter_next_back(&it)
		testing.expect(t, !ok)
	}

	{
		it := bitpage_iter_make(1)
		v, ok = bitpage_iter_next_back(&it)
		testing.expect(t, ok && v == 0)
		_, ok = bitpage_iter_next_back(&it)
		testing.expect(t, !ok)
	}

	{
		it := bitpage_iter_make(1 << 63)
		v, ok = bitpage_iter_next_back(&it)
		testing.expect(t, ok && v == 63)
		_, ok = bitpage_iter_next_back(&it)
		testing.expect(t, !ok)
	}

	{
		it := bitpage_iter_make((1 << 63) | (1 << 62))
		v, ok = bitpage_iter_next_back(&it)
		testing.expect(t, ok && v == 63)
		v, ok = bitpage_iter_next_back(&it)
		testing.expect(t, ok && v == 62)
		_, ok = bitpage_iter_next_back(&it)
		testing.expect(t, !ok)
	}

	{
		it := bitpage_iter_make((1 << 63) | (1 << 32))
		v, ok = bitpage_iter_next_back(&it)
		testing.expect(t, ok && v == 63)
		v, ok = bitpage_iter_next_back(&it)
		testing.expect(t, ok && v == 32)
		_, ok = bitpage_iter_next_back(&it)
		testing.expect(t, !ok)
	}
}

expect_first_from :: proc(t: ^testing.T, page: ^Bit_Page, value: u32, want: Maybe(u32), loc := #caller_location) {
	first, ok := bit_page_first_from(page, value)
	expect_found(t, first, ok, want, loc)
}

expect_first_absent_from :: proc(
	t: ^testing.T,
	page: ^Bit_Page,
	value: u32,
	want: Maybe(u32),
	loc := #caller_location,
) {
	first, ok := bit_page_first_absent_from(page, value)
	expect_found(t, first, ok, want, loc)
}

@(test)
port__collections__int_set__bitpage__test__first_from :: proc(t: ^testing.T) {
	testkit.begin(t)
	page: Bit_Page
	expect_first_from(t, &page, 0, nil)
	expect_first_from(t, &page, 511, nil)

	page = bit_page_from_iter({3, 63, 64, 200, 511})
	expect_first_from(t, &page, 0, 3)
	expect_first_from(t, &page, 3, 3)
	expect_first_from(t, &page, 4, 63)
	expect_first_from(t, &page, 63, 63)
	expect_first_from(t, &page, 64, 64)
	expect_first_from(t, &page, 65, 200)
	expect_first_from(t, &page, 201, 511)
	expect_first_from(t, &page, 511, 511)
	// values are taken modulo the page width
	expect_first_from(t, &page, 512 + 4, 63)

	page = bit_page_make_ones()
	for value in 0 ..< PAGE_BITS {
		expect_first_from(t, &page, value, value)
	}
}

@(test)
port__collections__int_set__bitpage__test__first_absent_from :: proc(t: ^testing.T) {
	testkit.begin(t)
	page := bit_page_make_ones()
	expect_first_absent_from(t, &page, 0, nil)
	expect_first_absent_from(t, &page, 511, nil)

	for v in ([]u32{3, 63, 64, 200, 511}) {
		bit_page_remove(&page, v)
	}
	expect_first_absent_from(t, &page, 0, 3)
	expect_first_absent_from(t, &page, 3, 3)
	expect_first_absent_from(t, &page, 4, 63)
	expect_first_absent_from(t, &page, 63, 63)
	expect_first_absent_from(t, &page, 64, 64)
	expect_first_absent_from(t, &page, 65, 200)
	expect_first_absent_from(t, &page, 201, 511)
	expect_first_absent_from(t, &page, 511, 511)
	// values are taken modulo the page width
	expect_first_absent_from(t, &page, 512 + 4, 63)

	page = {}
	for value in 0 ..< PAGE_BITS {
		expect_first_absent_from(t, &page, value, value)
	}
}

@(test)
port__collections__int_set__bitpage__test__page_init :: proc(t: ^testing.T) {
	testkit.begin(t)
	page := Bit_Page{}
	testing.expect_value(t, page.length, 0)
	testing.expect(t, bit_page_is_empty(&page))
}

@(test)
port__collections__int_set__bitpage__test__page_init_ones :: proc(t: ^testing.T) {
	testkit.begin(t)
	page := bit_page_make_ones()
	testing.expect_value(t, page.length, 512)
	testing.expect(t, !bit_page_is_empty(&page))
}

@(test)
port__collections__int_set__bitpage__test__page_contains_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	page := Bit_Page{}
	testing.expect(t, !bit_page_contains(&page, 0))
	testing.expect(t, !bit_page_contains(&page, 1))
	testing.expect(t, !bit_page_contains(&page, 75475))
}

@(test)
port__collections__int_set__bitpage__test__page_contains_all :: proc(t: ^testing.T) {
	testkit.begin(t)
	page := bit_page_make_ones()
	testing.expect(t, bit_page_contains(&page, 0))
	testing.expect(t, bit_page_contains(&page, 1))
	testing.expect(t, bit_page_contains(&page, 75475))
}

@(test)
port__collections__int_set__bitpage__test__page_insert :: proc(t: ^testing.T) {
	testkit.begin(t)
	for val in u32(0) ..= 1025 {
		page := Bit_Page{}
		testing.expectf(t, !bit_page_contains(&page, val), "unexpected %d (1)", val)
		bit_page_insert(&page, val)
		testing.expectf(t, bit_page_contains(&page, val), "missing %d", val)
		testing.expectf(t, !bit_page_contains(&page, val - 1), "unexpected %d (2)", val)
	}
}

page_for_range_zeroes :: proc(first: u32, last: u32) -> Bit_Page {
	page := Bit_Page{}
	for i in first ..= last {
		bit_page_insert(&page, i)
	}
	return page
}

@(test)
port__collections__int_set__bitpage__test__page_insert_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	for range in ([?][2]u32{{0, 0}, {0, 1}, {1, 15}, {5, 63}, {64, 67}, {69, 72}, {69, 127}, {32, 345}, {512 + 32, 512 + 345}, {0, 511}}) {
		page := Bit_Page{}
		bit_page_insert_range(&page, range[0], range[1])
		want := page_for_range_zeroes(range[0], range[1])
		testing.expectf(t, bit_page_equal(&page, &want), "%v", range)
	}
}

@(test)
port__collections__int_set__bitpage__test__page_insert_return :: proc(t: ^testing.T) {
	testkit.begin(t)
	page := Bit_Page{}
	testing.expect(t, bit_page_insert(&page, 123))
	testing.expect(t, !bit_page_insert(&page, 123))
}

@(test)
port__collections__int_set__bitpage__test__page_remove :: proc(t: ^testing.T) {
	testkit.begin(t)
	for val in u32(0) ..= 1025 {
		page := bit_page_make_ones()
		testing.expectf(t, bit_page_contains(&page, val), "missing %d (1)", val)
		testing.expect(t, bit_page_remove(&page, val))
		testing.expect(t, !bit_page_remove(&page, val))
		testing.expectf(t, !bit_page_contains(&page, val), "unexpected %d", val)
		testing.expectf(t, bit_page_contains(&page, val - 1), "missing %d (2)", val)
	}
}

page_for_range_ones :: proc(first: u32, last: u32) -> Bit_Page {
	page := bit_page_make_ones()
	for i in first ..= last {
		bit_page_remove(&page, i)
	}
	return page
}

@(test)
port__collections__int_set__bitpage__test__page_remove_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	for exclude_range in ([?][2]u32{{0, 0}, {0, 1}, {1, 15}, {5, 63}, {64, 67}, {69, 72}, {69, 127}, {32, 345}, {0, 511}, {512 + 32, 512 + 345}}) {
		page := bit_page_make_ones()
		bit_page_remove_range(&page, exclude_range[0], exclude_range[1])
		want := page_for_range_ones(exclude_range[0], exclude_range[1])
		testing.expectf(t, bit_page_equal(&page, &want), "%v", exclude_range)
	}
}

@(test)
port__collections__int_set__bitpage__test__clear :: proc(t: ^testing.T) {
	testkit.begin(t)
	zeroes := Bit_Page{}
	ones := bit_page_make_ones()

	bit_page_clear(&zeroes)
	testing.expect_value(t, zeroes.length, 0)
	it := bit_page_iter(&zeroes)
	_, ok := bit_page_iter_next(&it)
	testing.expect(t, !ok)

	bit_page_insert_range(&zeroes, 10, 300)
	bit_page_clear(&zeroes)
	testing.expect_value(t, zeroes.length, 0)
	it = bit_page_iter(&zeroes)
	_, ok = bit_page_iter_next(&it)
	testing.expect(t, !ok)

	bit_page_clear(&ones)
	testing.expect_value(t, ones.length, 0)
	it = bit_page_iter(&ones)
	_, ok = bit_page_iter_next(&it)
	testing.expect(t, !ok)
}

@(test)
port__collections__int_set__bitpage__test__remove_to_empty_page :: proc(t: ^testing.T) {
	testkit.begin(t)
	page := Bit_Page{}

	bit_page_insert(&page, 13)
	testing.expect(t, !bit_page_is_empty(&page))

	bit_page_remove(&page, 13)
	testing.expect(t, bit_page_is_empty(&page))
}

@(test)
port__collections__int_set__bitpage__test__page_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	page := Bit_Page{}

	bit_page_insert(&page, 0)
	bit_page_insert(&page, 12)
	bit_page_insert(&page, 13)
	bit_page_insert(&page, 63)
	bit_page_insert(&page, 64)
	bit_page_insert(&page, 511)
	bit_page_insert(&page, 23)
	bit_page_insert(&page, 400)
	bit_page_insert(&page, 78)

	items := collect_page(bit_page_iter(&page))
	expect_slice(t, items, []u32{0, 12, 13, 23, 63, 64, 78, 400, 511})
}

@(test)
port__collections__int_set__bitpage__test__page_iter_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	page := Bit_Page{}
	bit_page_insert(&page, 0)
	it := bit_page_iter(&page)
	v, ok := bit_page_iter_next_back(&it)
	testing.expect(t, ok && v == 0)
	_, ok = bit_page_iter_next(&it)
	testing.expect(t, !ok)
}

@(test)
port__collections__int_set__bitpage__test__page_iter_from :: proc(t: ^testing.T) {
	testkit.begin(t)
	page := Bit_Page{}
	items := collect_page(bit_page_iter_from(&page, 0))
	testing.expect(t, len(items) == 0)
	items = collect_page(bit_page_iter_from(&page, 256))
	testing.expect(t, len(items) == 0)

	bit_page_insert(&page, 1)
	bit_page_insert(&page, 12)
	bit_page_insert(&page, 13)
	bit_page_insert(&page, 63)
	bit_page_insert(&page, 64)
	bit_page_insert(&page, 511)
	bit_page_insert(&page, 23)
	bit_page_insert(&page, 400)
	bit_page_insert(&page, 78)

	items = collect_page(bit_page_iter_from(&page, 0))
	expect_slice(t, items, []u32{1, 12, 13, 23, 63, 64, 78, 400, 511})

	bit_page_insert(&page, 0)
	items = collect_page(bit_page_iter_from(&page, 0))
	expect_slice(t, items, []u32{0, 1, 12, 13, 23, 63, 64, 78, 400, 511})

	items = collect_page(bit_page_iter_from(&page, 1))
	expect_slice(t, items, []u32{1, 12, 13, 23, 63, 64, 78, 400, 511})

	items = collect_page(bit_page_iter_from(&page, 2))
	expect_slice(t, items, []u32{12, 13, 23, 63, 64, 78, 400, 511})

	items = collect_page(bit_page_iter_from(&page, 63))
	expect_slice(t, items, []u32{63, 64, 78, 400, 511})

	items = collect_page(bit_page_iter_from(&page, 256))
	expect_slice(t, items, []u32{400, 511})

	items = collect_page(bit_page_iter_from(&page, 511))
	expect_slice(t, items, []u32{511})

	items = collect_page(bit_page_iter_from(&page, 512)) // page has 511 values, so 512 wraps around and acts like '0'
	expect_slice(t, items, []u32{0, 1, 12, 13, 23, 63, 64, 78, 400, 511})

	items = collect_page(bit_page_iter_from(&page, 515)) // page has 511 values, so 515 wraps around and acts like '3'
	expect_slice(t, items, []u32{12, 13, 23, 63, 64, 78, 400, 511})

	items = collect_page(bit_page_iter_from(&page, 390))
	expect_slice(t, items, []u32{400, 511})

	items = collect_page(bit_page_iter_from(&page, 400))
	expect_slice(t, items, []u32{400, 511})

	items = collect_page(bit_page_iter_from(&page, 401))
	expect_slice(t, items, []u32{511})
}

@(test)
port__collections__int_set__bitpage__test__page_iter_after_rev :: proc(t: ^testing.T) {
	testkit.begin(t)
	page := Bit_Page{}
	items := collect_page(bit_page_iter_from(&page, 0))
	testing.expect(t, len(items) == 0)
	items = collect_page(bit_page_iter_from(&page, 256))
	testing.expect(t, len(items) == 0)

	bit_page_insert(&page, 1)
	bit_page_insert(&page, 12)
	bit_page_insert(&page, 13)
	bit_page_insert(&page, 63)
	bit_page_insert(&page, 64)
	bit_page_insert(&page, 511)
	bit_page_insert(&page, 23)
	bit_page_insert(&page, 400)
	bit_page_insert(&page, 78)

	items = collect_page_rev(bit_page_iter_from(&page, 0))
	expect_slice(t, items, []u32{511, 400, 78, 64, 63, 23, 13, 12, 1})

	bit_page_insert(&page, 0)
	items = collect_page_rev(bit_page_iter_from(&page, 0))
	expect_slice(t, items, []u32{511, 400, 78, 64, 63, 23, 13, 12, 1, 0})

	items = collect_page_rev(bit_page_iter_from(&page, 1))
	expect_slice(t, items, []u32{511, 400, 78, 64, 63, 23, 13, 12, 1})

	items = collect_page_rev(bit_page_iter_from(&page, 63))
	expect_slice(t, items, []u32{511, 400, 78, 64, 63})

	items = collect_page_rev(bit_page_iter_from(&page, 256))
	expect_slice(t, items, []u32{511, 400})

	items = collect_page_rev(bit_page_iter_from(&page, 512))
	expect_slice(t, items, []u32{511, 400, 78, 64, 63, 23, 13, 12, 1, 0})

	items = collect_page_rev(bit_page_iter_from(&page, 390))
	expect_slice(t, items, []u32{511, 400})

	items = collect_page_rev(bit_page_iter_from(&page, 400))
	expect_slice(t, items, []u32{511, 400})

	items = collect_page_rev(bit_page_iter_from(&page, 401))
	expect_slice(t, items, []u32{511})
}

bitpage_check_iter_ranges :: proc(t: ^testing.T, ranges: []Inclusive, loc := #caller_location) {
	page := Bit_Page{}
	for range in ranges {
		bit_page_insert_range(&page, range[0], range[1])
	}
	items := collect_page_ranges(&page)
	expect_slice(t, items, ranges, loc)
}

@(test)
port__collections__int_set__bitpage__test__iter_ranges :: proc(t: ^testing.T) {
	testkit.begin(t)
	// basic
	bitpage_check_iter_ranges(t, {})
	bitpage_check_iter_ranges(t, {{0, 5}})
	bitpage_check_iter_ranges(t, {{0, 0}, {5, 5}, {10, 10}})
	bitpage_check_iter_ranges(t, {{0, 5}, {12, 31}})
	bitpage_check_iter_ranges(t, {{12, 31}})
	bitpage_check_iter_ranges(t, {{71, 84}})
	bitpage_check_iter_ranges(t, {{273, 284}})
	bitpage_check_iter_ranges(t, {{0, 511}})

	// end of boundary
	bitpage_check_iter_ranges(t, {{511, 511}})
	bitpage_check_iter_ranges(t, {{500, 511}})
	bitpage_check_iter_ranges(t, {{400, 511}})
	bitpage_check_iter_ranges(t, {{0, 511}})

	// continuation ranges
	bitpage_check_iter_ranges(t, {{64, 127}})
	bitpage_check_iter_ranges(t, {{64, 127}, {129, 135}})
	bitpage_check_iter_ranges(t, {{64, 135}})
	bitpage_check_iter_ranges(t, {{71, 135}})
	bitpage_check_iter_ranges(t, {{71, 435}})
}

@(test)
port__collections__int_set__bitpage__test__union :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Bit_Page{}
	b := bit_page_from_iter({32, 400})
	c := bit_page_from_iter({32, 200})
	d := bit_page_from_iter({32, 200, 400})

	r := bit_page_union(&a, &b)
	testing.expect(t, bit_page_equal(&r, &b))
	r = bit_page_union(&b, &a)
	testing.expect(t, bit_page_equal(&r, &b))
	r = bit_page_union(&b, &c)
	testing.expect(t, bit_page_equal(&r, &d))
	r = bit_page_union(&c, &b)
	testing.expect(t, bit_page_equal(&r, &d))
}

@(test)
port__collections__int_set__bitpage__test__intersect :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Bit_Page{}
	b := bit_page_from_iter({32, 400})
	c := bit_page_from_iter({32, 200})
	d := bit_page_from_iter({32})

	r := bit_page_intersect(&a, &b)
	testing.expect(t, bit_page_equal(&r, &a))
	r = bit_page_intersect(&b, &a)
	testing.expect(t, bit_page_equal(&r, &a))
	r = bit_page_intersect(&b, &c)
	testing.expect(t, bit_page_equal(&r, &d))
	r = bit_page_intersect(&c, &b)
	testing.expect(t, bit_page_equal(&r, &d))
}

@(test)
port__collections__int_set__bitpage__test__subtract :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Bit_Page{}
	b := bit_page_from_iter({32, 400})
	c := bit_page_from_iter({32, 200})
	d := bit_page_from_iter({400})
	e := bit_page_from_iter({200})

	r := bit_page_subtract(&a, &b)
	testing.expect(t, bit_page_equal(&r, &a))
	r = bit_page_subtract(&b, &a)
	testing.expect(t, bit_page_equal(&r, &b))
	r = bit_page_subtract(&b, &c)
	testing.expect(t, bit_page_equal(&r, &d))
	r = bit_page_subtract(&c, &b)
	testing.expect(t, bit_page_equal(&r, &e))
}

@(test)
port__collections__int_set__bitpage__test__hash_and_eq :: proc(t: ^testing.T) {
	testkit.begin(t)
	page1 := Bit_Page{}
	page2 := Bit_Page{}
	page3 := Bit_Page{}

	bit_page_insert(&page1, 12)
	bit_page_insert(&page1, 300)

	bit_page_insert(&page2, 300)
	bit_page_insert(&page2, 12)
	_ = page2.length

	bit_page_insert(&page3, 300)
	bit_page_insert(&page3, 12)
	bit_page_insert(&page3, 23)

	testing.expect(t, bit_page_equal(&page1, &page2))
	testing.expect(t, !bit_page_equal(&page1, &page3))
	testing.expect(t, !bit_page_equal(&page2, &page3))

	testing.expect(t, page_hash_set_contains(&page1, &page2))
	testing.expect(t, !page_hash_set_contains(&page1, &page3))
}

assert_page_intersects :: proc(t: ^testing.T, lhs, rhs: ^Bit_Page, expected: bool, loc := #caller_location) {
	testing.expect_value(t, bit_page_intersects_set(lhs, rhs), expected, loc = loc)
	testing.expect_value(t, bit_page_intersects_set(rhs, lhs), expected, loc = loc)
}

@(test)
port__collections__int_set__bitpage__test__intersects :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Bit_Page{}
	b := bit_page_from_iter({32, 400})
	c := bit_page_from_iter({400})
	d := bit_page_from_iter({401})

	assert_page_intersects(t, &a, &b, false)
	assert_page_intersects(t, &a, &c, false)
	assert_page_intersects(t, &a, &d, false)

	assert_page_intersects(t, &b, &c, true)
	assert_page_intersects(t, &b, &d, false)

	assert_page_intersects(t, &c, &d, false)
}

@(test)
port__collections__int_set__bitpage__test__is_subset :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Bit_Page{}
	b := bit_page_from_iter({32, 400})
	c := bit_page_from_iter({32})
	d := bit_page_from_iter({32, 200, 400})
	e := bit_page_from_iter({32, 300})
	f := bit_page_from_iter({32, 200, 300})

	testing.expect(t, bit_page_is_subset(&a, &a))
	testing.expect(t, bit_page_is_subset(&a, &b))
	testing.expect(t, bit_page_is_subset(&a, &c))
	testing.expect(t, bit_page_is_subset(&a, &d))

	// self subset check
	testing.expect(t, bit_page_is_subset(&b, &b))
	testing.expect(t, bit_page_is_subset(&c, &c))
	testing.expect(t, bit_page_is_subset(&d, &d))
	testing.expect(t, bit_page_is_subset(&e, &e))
	testing.expect(t, bit_page_is_subset(&f, &f))

	// is subset where len a < len b
	testing.expect(t, bit_page_is_subset(&c, &b))
	testing.expect(t, bit_page_is_subset(&c, &d))
	testing.expect(t, bit_page_is_subset(&b, &d))

	// Fails via len a > len b
	testing.expect(t, !bit_page_is_subset(&b, &c))
	testing.expect(t, !bit_page_is_subset(&d, &b))
	testing.expect(t, !bit_page_is_subset(&d, &c))
	testing.expect(t, !bit_page_is_subset(&b, &a))

	// Fails via bitwise check (len a <= len b)
	testing.expect(t, !bit_page_is_subset(&b, &e))
	testing.expect(t, !bit_page_is_subset(&e, &b))
	testing.expect(t, !bit_page_is_subset(&b, &f))
}

@(test)
port__collections__int_set__bitpage__test__intersection_len :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Bit_Page{}
	b := bit_page_from_iter({32, 400})
	c := bit_page_from_iter({32, 200})
	d := bit_page_from_iter({32})

	testing.expect_value(t, bit_page_intersection_len(&a, &b), 0)
	testing.expect_value(t, bit_page_intersection_len(&b, &a), 0)

	testing.expect_value(t, bit_page_intersection_len(&b, &c), 1)
	testing.expect_value(t, bit_page_intersection_len(&c, &b), 1)
	testing.expect_value(t, bit_page_intersection_len(&b, &d), 1)
	testing.expect_value(t, bit_page_intersection_len(&d, &b), 1)

	testing.expect_value(t, bit_page_intersection_len(&b, &b), 2)
}

// ---- golden: testdata/collections-01/u32set.txt ----

GOLDEN_CASES :: 40
GOLDEN_STEPS :: 60
GOLDEN_DEBUG_MAX_LEN :: 1500

// SplitMix64, as the oracle has it.
Golden_Rng :: struct {
	state: u64,
}

golden_rng_next :: proc(r: ^Golden_Rng) -> u64 {
	r.state += 0x9E37_79B9_7F4A_7C15
	z := r.state
	z = (z ~ (z >> 30)) * 0xBF58_476D_1CE4_E5B9
	z = (z ~ (z >> 27)) * 0x94D0_49BB_1331_11EB
	return z ~ (z >> 31)
}

golden_rng_below :: proc(r: ^Golden_Rng, n: u64) -> u64 {
	return golden_rng_next(r) % n
}

golden_rng_value :: proc(r: ^Golden_Rng) -> u32 {
	switch golden_rng_below(r, 8) {
	case 0 ..= 2:
		return u32(golden_rng_below(r, 2048))
	case 3:
		k := u32(golden_rng_below(r, 16))
		off := u32(golden_rng_below(r, 5))
		return (k * 512 + off) - 2
	case 4:
		return max(u32) - u32(golden_rng_below(r, 1100))
	case 5:
		return u32(golden_rng_below(r, 1 << 20))
	case 6:
		return u32(golden_rng_next(r)) // the low 32 bits
	case:
		return 40000 + u32(golden_rng_below(r, 3000))
	}
}

golden_rng_range :: proc(r: ^Golden_Rng) -> (start: u32, end: u32) {
	start = golden_rng_value(r)
	length: u32
	switch golden_rng_below(r, 4) {
	case 0:
		length = 0
	case 1:
		length = u32(golden_rng_below(r, 70))
	case 2:
		length = u32(golden_rng_below(r, 1200))
	case:
		length = u32(golden_rng_below(r, 5000))
	}
	end = start + length if start <= max(u32) - length else max(u32) // saturating
	if golden_rng_below(r, 16) == 0 {
		return end, start
	}
	return start, end
}

// Temp memory.
golden_rng_list :: proc(r: ^Golden_Rng) -> []u32 {
	n := golden_rng_below(r, 12)
	v := make([dynamic]u32, context.temp_allocator)
	for _ in 0 ..< n {
		append(&v, golden_rng_value(r))
	}
	if golden_rng_below(r, 2) == 0 {
		slice.sort(v[:])
	}
	return v[:]
}

golden_ranges_digest :: proc(set: ^U32_Set) -> (n: int, h: u64) {
	h = 0xcbf2_9ce4_8422_2325
	it := u32_set_iter_ranges(set)
	for {
		start, end, ok := u32_set_range_iter_next(&it)
		if !ok {
			break
		}
		n += 1
		for v in ([2]u32{start, end}) {
			for i in u32(0) ..< 4 {
				h ~= u64((v >> (8 * i)) & 0xff)
				h *= 0x0000_0100_0000_01b3
			}
		}
	}
	return
}

golden_state :: proc(b: ^strings.Builder, set: ^U32_Set) {
	n, h := golden_ranges_digest(set)
	fmt.sbprintf(b, "  len=%d ranges=%d digest=%016x\n", set.length, n, h)
}

// The values as a list, `[1, 2, 3]`.
golden_write_list :: proc(b: ^strings.Builder, v: []u32) {
	strings.write_byte(b, '[')
	for x, i in v {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		fmt.sbprintf(b, "%d", x)
	}
	strings.write_byte(b, ']')
}

Golden_Summary :: struct {
	count: u64,
	sum:   u64,
	head:  [dynamic]u32,
}

golden_summary_add :: proc(s: ^Golden_Summary, v: u32) {
	s.count += 1
	s.sum += u64(v)
	if len(s.head) < 16 {
		append(&s.head, v)
	}
}

golden_summary_write :: proc(b: ^strings.Builder, what: string, s: ^Golden_Summary) {
	fmt.sbprintf(b, "  %s n=%d sum=%d head=", what, s.count, s.sum)
	golden_write_list(b, s.head[:])
	strings.write_byte(b, '\n')
	delete(s.head)
}

golden_ord :: proc(o: slice.Ordering) -> string {
	switch o {
	case .Less:
		return "Less"
	case .Equal:
		return "Equal"
	case .Greater:
		return "Greater"
	}
	return ""
}

// Every field of the set, as the oracle writes it.
golden_debug_text :: proc(b: ^strings.Builder, set: ^U32_Set) {
	strings.write_string(b, "U32Set { pages: [")
	for &page, i in set.pages {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		bit_page_debug_format(b, &page)
	}
	strings.write_string(b, "], page_map: [")
	for info, i in set.page_map {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		// Written piece by piece: Odin's fmt reads `{`.
		strings.write_string(b, "PageInfo { index: ")
		fmt.sbprintf(b, "%d", info.index)
		strings.write_string(b, ", major_value: ")
		fmt.sbprintf(b, "%d", info.major_value)
		strings.write_string(b, " }")
	}
	strings.write_string(b, "], length: ")
	fmt.sbprintf(b, "%d", set.length)
	strings.write_string(b, ", last_page_map_index: ")
	fmt.sbprintf(b, "%d", u64(intrinsics.atomic_load_explicit(&set.last_page_map_index, .Relaxed)))
	strings.write_string(b, " }")
}

golden_debug :: proc(b: ^strings.Builder, name: string, set: ^U32_Set) {
	if set.length <= GOLDEN_DEBUG_MAX_LEN {
		fmt.sbprintf(b, "%s debug ", name)
		golden_debug_text(b, set)
		strings.write_byte(b, '\n')
	} else {
		fmt.sbprintf(b, "%s debug skipped len=%d\n", name, set.length)
	}
}

golden_u32set :: proc(b: ^strings.Builder) {
	NAMES :: [2]string{"A", "B"}
	for case_ in u64(0) ..< GOLDEN_CASES {
		rng := Golden_Rng{0x5EED_0000 + case_}
		fmt.sbprintf(b, "case %d\n", case_)
		sets := [2]U32_Set{u32_set_empty(), u32_set_empty()}
		defer u32_set_destroy(&sets[0])
		defer u32_set_destroy(&sets[1])
		for _ in 0 ..< GOLDEN_STEPS {
			w := int(golden_rng_below(&rng, 2))
			names := NAMES
			name := names[w]
			other_name := names[1 - w]
			op := golden_rng_below(&rng, 30)
			set := &sets[w]
			other := &sets[1 - w]
			switch op {
			case 0 ..= 2:
				v := golden_rng_value(&rng)
				r := u32_set_insert(set, v)
				fmt.sbprintf(b, "%s insert %d -> %v\n", name, v, r)
				golden_state(b, set)
			case 3, 4:
				s, e := golden_rng_range(&rng)
				u32_set_insert_range(set, s, e)
				fmt.sbprintf(b, "%s insert_range %d..=%d\n", name, s, e)
				golden_state(b, set)
			case 5:
				l := golden_rng_list(&rng)
				u32_set_extend_unsorted(set, l)
				fmt.sbprintf(b, "%s extend_unsorted ", name)
				golden_write_list(b, l)
				strings.write_byte(b, '\n')
				golden_state(b, set)
			case 6:
				l := golden_rng_list(&rng)
				u32_set_extend(set, l)
				fmt.sbprintf(b, "%s extend ", name)
				golden_write_list(b, l)
				strings.write_byte(b, '\n')
				golden_state(b, set)
			case 7:
				v := golden_rng_value(&rng)
				r := u32_set_remove(set, v)
				fmt.sbprintf(b, "%s remove %d -> %v\n", name, v, r)
				golden_state(b, set)
			case 8:
				l := golden_rng_list(&rng)
				u32_set_remove_all(set, l)
				fmt.sbprintf(b, "%s remove_all ", name)
				golden_write_list(b, l)
				strings.write_byte(b, '\n')
				golden_state(b, set)
			case 9:
				s, e := golden_rng_range(&rng)
				u32_set_remove_range(set, s, e)
				fmt.sbprintf(b, "%s remove_range %d..=%d\n", name, s, e)
				golden_state(b, set)
			case 10 ..= 12:
				k := 1 + golden_rng_below(&rng, 4)
				for _ in 0 ..< k {
					v := golden_rng_value(&rng)
					r := u32_set_contains(set, v)
					fmt.sbprintf(b, "%s contains %d -> %v\n", name, v, r)
				}
			case 13:
				if golden_rng_below(&rng, 8) == 0 {
					u32_set_clear(set)
					fmt.sbprintf(b, "%s clear\n", name)
					golden_state(b, set)
				} else {
					fmt.sbprintf(b, "%s len -> %d is_empty -> %v\n", name, set.length, u32_set_is_empty(set))
				}
			case 14:
				u32_set_union(set, other)
				fmt.sbprintf(b, "%s union %s\n", name, other_name)
				golden_state(b, set)
			case 15:
				u32_set_intersect(set, other)
				fmt.sbprintf(b, "%s intersect %s\n", name, other_name)
				golden_state(b, set)
			case 16:
				u32_set_subtract(set, other)
				fmt.sbprintf(b, "%s subtract %s\n", name, other_name)
				golden_state(b, set)
			case 17:
				u32_set_reversed_subtract(set, other)
				fmt.sbprintf(b, "%s reversed_subtract %s\n", name, other_name)
				golden_state(b, set)
			case 18:
				r := u32_set_intersects_set(set, other)
				fmt.sbprintf(b, "%s intersects_set %s -> %v\n", name, other_name, r)
			case 19:
				r1 := u32_set_is_subset(set, other)
				r2 := u32_set_is_subset(other, set)
				fmt.sbprintf(b, "%s is_subset %s -> %v reverse -> %v\n", name, other_name, r1, r2)
			case 20:
				r := u32_set_intersection_len(set, other)
				fmt.sbprintf(b, "%s intersection_len %s -> %d\n", name, other_name, r)
			case 21:
				c := u32_set_cmp(set, other)
				e := u32_set_equal(set, other)
				h := u32_set_hash_value(set) == u32_set_hash_value(other)
				fmt.sbprintf(b, "%s cmp %s -> %s eq -> %v hash_eq -> %v\n", name, other_name, golden_ord(c), e, h)
			case 22:
				fmt.sbprintf(b, "%s iter\n", name)
				s: Golden_Summary
				it := u32_set_iter(set)
				for v in u32_set_iter_next(&it) {
					golden_summary_add(&s, v)
				}
				golden_summary_write(b, "iter", &s)
			case 23:
				fmt.sbprintf(b, "%s iter_rev\n", name)
				s: Golden_Summary
				it := u32_set_iter(set)
				for v in u32_set_iter_next_back(&it) {
					golden_summary_add(&s, v)
				}
				golden_summary_write(b, "iter_rev", &s)
			case 24:
				it := u32_set_iter(set)
				fmt.sbprintf(b, "%s iter_mixed", name)
				for _ in 0 ..< 40 {
					back := golden_rng_below(&rng, 2) == 1
					v: u32
					ok: bool
					if back {
						v, ok = u32_set_iter_next_back(&it)
					} else {
						v, ok = u32_set_iter_next(&it)
					}
					if !ok {
						strings.write_string(b, " b-" if back else " f-")
						break
					}
					fmt.sbprintf(b, " %s%d", "b" if back else "f", v)
				}
				strings.write_byte(b, '\n')
			case 25:
				v := golden_rng_value(&rng)
				fmt.sbprintf(b, "%s iter_from %d\n", name, v)
				s: Golden_Summary
				it := u32_set_iter_from(set, v)
				for x in u32_set_iter_from_iter_next(&it) {
					golden_summary_add(&s, x)
				}
				golden_summary_write(b, "iter_from", &s)
			case 26:
				fmt.sbprintf(b, "%s iter_ranges [", name)
				it := u32_set_iter_ranges(set)
				first := true
				for {
					start, end, ok := u32_set_range_iter_next(&it)
					if !ok {
						break
					}
					if !first {
						strings.write_string(b, ", ")
					}
					first = false
					fmt.sbprintf(b, "%d..=%d", start, end)
				}
				strings.write_string(b, "]\n")
			case 27:
				clone := u32_set_clone(set)
				u32_set_destroy(other)
				other^ = clone
				fmt.sbprintf(b, "%s = %s.clone()\n", other_name, name)
				golden_state(b, other)
				golden_debug(b, other_name, other)
			case 28:
				golden_debug(b, name, set)
			case:
				fmt.sbprintf(b, "%s hash -> %016x\n", name, u32_set_hash_value(set))
			}
		}
		golden_debug(b, "A", &sets[0])
		golden_debug(b, "B", &sets[1])
	}
}

@(test)
port__collections__int_set__bitset__u32_set_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	golden_u32set(&b)
	golden_expect(t, "collections-01/u32set.txt", strings.to_string(b))
}
