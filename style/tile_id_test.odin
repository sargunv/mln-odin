#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "mln:support/testkit"

c_ :: proc(z: u8, x, y: u32) -> Canonical_Tile_ID {
	return canonical_tile_id_make(z, x, y)
}

@(test)
tile_id__tests__ids_order_by_zoom_then_x_then_y :: proc(t: ^testing.T) {
	testkit.begin(t)
	sorted := [?]Canonical_Tile_ID{c_(0, 0, 0), c_(1, 0, 1), c_(1, 1, 0), c_(4, 2, 3), c_(4, 3, 2), c_(5, 0, 0)}
	is_sorted := true
	for i in 1 ..< len(sorted) {
		if canonical_tile_id_cmp(sorted[i - 1], sorted[i]) != .Less {
			is_sorted = false
		}
	}
	testing.expectf(t, is_sorted, "%v", sorted)
}

@(test)
tile_id__tests__a_tile_is_a_child_of_its_ancestors_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	child := c_(4, 2, 3)
	for ancestor in ([]Canonical_Tile_ID{c_(3, 1, 1), c_(2, 0, 0), c_(1, 0, 0), c_(0, 0, 0)}) {
		testing.expectf(t, canonical_tile_id_is_child_of(child, ancestor), "%v", display(ancestor))
	}
	testing.expect(t, !canonical_tile_id_is_child_of(c_(0, 0, 0), c_(0, 0, 0)))
	for other in ([]Canonical_Tile_ID{c_(4, 2, 3), c_(5, 4, 6), c_(4, 2, 4), c_(3, 2, 2), c_(2, 1, 0), c_(1, 0, 1)}) {
		testing.expectf(t, !canonical_tile_id_is_child_of(child, other), "%v", display(other))
	}
}

// At zoom 32, where a shift by the zoom difference to 0 overflows.
@(test)
tile_id__tests__the_deepest_tile_is_a_child_of_its_ancestors :: proc(t: ^testing.T) {
	testkit.begin(t)
	max_child := c_(32, max(u32), max(u32))
	testing.expect(t, !canonical_tile_id_is_child_of(max_child, max_child))
	for z in u8(0) ..< 32 {
		xy := u32((u64(1) << z) - 1)
		testing.expectf(t, canonical_tile_id_is_child_of(max_child, c_(z, xy, xy)), "z = %v", z)
	}
}

@(test)
tile_id__tests__scaled_to_is_the_ancestor_or_the_first_descendant :: proc(t: ^testing.T) {
	testkit.begin(t)
	base := c_(4, 5, 13)
	Case :: struct {
		z:        u8,
		expected: Canonical_Tile_ID,
	}
	cases := []Case {
		{0, c_(0, 0, 0)},
		{1, c_(1, 0, 1)},
		{3, c_(3, 2, 6)},
		{4, base},
		{5, c_(5, 10, 26)},
		{18, c_(18, 81920, 212_992)},
		{32, c_(32, 1_342_177_280, 3_489_660_928)},
	}
	for c in cases {
		got := canonical_tile_id_scaled_to(base, c.z)
		testing.expectf(t, got == c.expected, "z = %v: got %v, want %v", c.z, got, c.expected)
	}
	testing.expect_value(t, canonical_tile_id_scaled_to(c_(32, 524_298, 0), 0), c_(0, 0, 0))
}

@(test)
tile_id__tests__children_are_the_four_tiles_one_zoom_down :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		canonical_tile_id_children(c_(4, 2, 3)),
		[4]Canonical_Tile_ID{c_(5, 4, 6), c_(5, 4, 7), c_(5, 5, 6), c_(5, 5, 7)},
	)
	testing.expect_value(
		t,
		canonical_tile_id_children(c_(0, 0, 0)),
		[4]Canonical_Tile_ID{c_(1, 0, 0), c_(1, 0, 1), c_(1, 1, 0), c_(1, 1, 1)},
	)
}

@(test)
tile_id__tests__displays_as_z_x_y :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, display(c_(4, 2, 3)), "4/2/3")
}

@(test)
tile_id__tests__try_new_accepts_only_tiles_of_the_pyramid :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		z:    u8,
		x, y: u32,
		ok:   bool,
	}
	cases := [?]Case{{0, 0, 0, true}, {32, max(u32), 0, true}, {33, 0, 0, false}, {1, 2, 0, false}, {1, 0, 2, false}}
	for c in cases {
		_, err := canonical_tile_id_make_checked(c.z, c.x, c.y)
		testing.expectf(t, (err == nil) == c.ok, "%v/%v/%v", c.z, c.x, c.y)
	}
}

// The text of a tile id, in temp memory.
display :: proc(id: Canonical_Tile_ID) -> string {
	b := strings.builder_make(context.temp_allocator)
	canonical_tile_id_format(&b, id)
	return strings.to_string(b)
}

// Differential tests. The oracle that wrote the hashes and the texts is not in
// this tree.

FNV_OFFSET :: u64(0xcbf29ce484222325)

fnv_byte :: proc(hash_: ^u64, b: u8) {
	hash_^ = (hash_^ ~ u64(b)) * 0x100000001b3
}

fnv_u64 :: proc(hash_: ^u64, value: u64) {
	bytes_ := transmute([8]u8)u64le(value)
	for b in bytes_ {
		fnv_byte(hash_, b)
	}
}

SEED :: u64(0x9e3779b97f4a7c15)

// The oracle's xorshift64.
rng_next :: proc(state: ^u64) -> u64 {
	state^ ~= state^ << 13
	state^ ~= state^ >> 7
	state^ ~= state^ << 17
	return state^
}

rng_below :: proc(state: ^u64, n: int) -> int {
	return int((rng_next(state) >> 32) % u64(n))
}

fnv_id :: proc(hash_: ^u64, id: Canonical_Tile_ID) {
	fnv_u64(hash_, u64(id.z))
	fnv_u64(hash_, u64(id.x))
	fnv_u64(hash_, u64(id.y))
}

@(test)
port__tile_id__random_ids_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := SEED
	hash_ := FNV_OFFSET
	kin := 0
	for _ in 0 ..< 100_000 {
		z := u8(rng_below(&state, 33))
		x := u32(rng_next(&state) % (1 << z))
		y := u32(rng_next(&state) % (1 << z))
		id := c_(z, x, y)
		to := u8(rng_below(&state, 33))
		scaled := canonical_tile_id_scaled_to(id, to)
		fnv_id(&hash_, scaled)
		if z < 32 {
			for child in canonical_tile_id_children(id) {
				fnv_id(&hash_, child)
			}
		}
		kin += int(canonical_tile_id_is_child_of(id, scaled)) + int(canonical_tile_id_is_child_of(scaled, id))
		other := c_(to, scaled.x ~ u32(to > 3), scaled.y)
		kin += int(canonical_tile_id_is_child_of(id, other))
	}
	testing.expect_value(t, kin, 108284)
	testing.expect_value(t, hash_, 0xb91a49aef10bcb25)
}

@(test)
port__tile_id__try_new_says_what_is_wrong :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		z:       u8,
		x, y:    u32,
		message: string,
	}
	cases := [?]Case {
		{33, 1, 2, "tile zoom 33 exceeds maximum 32"},
		{3, 8, 2, "tile coordinates (8, 2) out of range for zoom 3"},
		{3, 7, 9, "tile coordinates (7, 9) out of range for zoom 3"},
	}
	for c in cases {
		_, err := canonical_tile_id_make_checked(c.z, c.x, c.y)
		testing.expectf(t, error_equal(err, error_invalid_argument(c.message)), "%v/%v/%v", c.z, c.x, c.y)
	}
	id, err := canonical_tile_id_make_checked(32, max(u32), max(u32))
	testing.expect(t, err == nil && id == Canonical_Tile_ID{z = 32, x = max(u32), y = max(u32)})
}
