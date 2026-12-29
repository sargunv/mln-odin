#+test
#+private file
package mln_engine

import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

c_ :: mln_style.canonical_tile_id_make

o :: overscaled_tile_id_from_zxy

ow :: overscaled_tile_id_make

u :: unwrapped_tile_id_make

uw :: proc(wrap: i16, canonical: mln_style.Canonical_Tile_ID) -> Unwrapped_Tile_ID {
	return {wrap, canonical}
}

@(test)
tile__tile_id__tile_id_test__overscaled_ids_order_by_zoom_then_overscaling :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, ow(4, 0, c_(4, 2, 3)), o(4, 2, 3))
	for other in ([]Overscaled_Tile_ID{ow(5, 0, c_(4, 2, 3)), o(4, 2, 4), o(4, 3, 3), o(5, 2, 3)}) {
		testing.expect(t, o(4, 2, 3) != other)
	}
	for overscaled_z in u8(5) ..= 7 {
		testing.expect(t, overscaled_tile_id_cmp(o(4, 2, 3), ow(overscaled_z, 0, c_(4, 2, 3))) == .Less)
	}
}

@(test)
tile__tile_id__tile_id_test__an_overscaled_id_scales_overscales_and_unwraps :: proc(t: ^testing.T) {
	testkit.begin(t)
	Factor_Case :: struct {
		z:      u8, // overscaled zoom
		factor: u32, // overscale factor
	}
	for c in ([]Factor_Case{{4, 1}, {5, 2}, {6, 4}, {7, 8}}) {
		testing.expect_value(t, overscaled_tile_id_overscale_factor(ow(c.z, 0, c_(4, 2, 3))), c.factor)
	}
	testing.expect_value(t, overscaled_tile_id_overscale_factor(ow(31, 0, c_(0, 0, 0))), 2_147_483_648)

	Scaled_Case :: struct {
		z:         u8, // zoom
		canonical: mln_style.Canonical_Tile_ID, // scaled
	}
	scaled := []Scaled_Case{{0, c_(0, 0, 0)}, {1, c_(1, 0, 0)}, {2, c_(2, 0, 0)}, {3, c_(3, 1, 1)}, {4, c_(4, 2, 3)}}
	for c in scaled {
		testing.expect_value(t, overscaled_tile_id_scaled_to(o(4, 2, 3), c.z), ow(c.z, 0, c.canonical))
	}
	for z in ([]u8{5, 8, 32}) {
		testing.expect_value(t, overscaled_tile_id_scaled_to(o(4, 2, 3), z), ow(z, 0, c_(4, 2, 3)))
		testing.expect_value(t, unwrapped_tile_id_overscale_to(u(4, 2, 3), z), ow(z, 0, c_(4, 2, 3)))
	}

	Unwrap_Case :: struct {
		z:    u8,
		wrap: i16,
	}
	for c in ([]Unwrap_Case{{4, 0}, {4, -1}, {4, 1}, {5, 0}, {5, -1}, {5, 1}}) {
		testing.expect_value(t, overscaled_tile_id_to_unwrapped(ow(c.z, c.wrap, c_(4, 2, 3))), uw(c.wrap, c_(4, 2, 3)))
	}
}

@(test)
tile__tile_id__tile_id_test__an_overscaled_id_is_a_child_of_its_ancestors_in_its_world :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile :: proc(z: u8, wrap: i16) -> Overscaled_Tile_ID {
		return ow(z, wrap, c_(4, 2, 3))
	}
	Case :: struct {
		child:    Overscaled_Tile_ID,
		parent:   Overscaled_Tile_ID,
		expected: bool, // is a child
	}
	cases := []Case {
		{o(2, 0, 0), o(3, 1, 1), false},
		{o(3, 1, 1), o(3, 1, 1), false},
		{o(4, 2, 3), o(3, 1, 1), true},
		{tile(5, 0), o(3, 1, 1), true},
		{tile(7, 0), o(3, 1, 1), true},
		{tile(6, -1), o(3, 1, 1), false},
		{o(4, 2, 3), tile(5, 0), false},
		{tile(5, 0), tile(5, 0), false},
		{tile(6, 0), tile(5, 0), true},
		{tile(7, 0), tile(5, 0), true},
		{tile(7, 1), tile(5, 0), false},
		{tile(7, 0), tile(6, -1), false},
		{tile(7, 0), ow(5, 0, c_(4, 0, 0)), false},
		{tile(4, 0), ow(5, 0, c_(3, 1, 1)), false},
	}
	for c in cases {
		testing.expectf(
			t,
			overscaled_tile_id_is_child_of(c.child, c.parent) == c.expected,
			"%v of %v",
			display_overscaled(c.child),
			display_overscaled(c.parent),
		)
	}
}

@(test)
tile__tile_id__tile_id_test__an_unwrapped_id_wraps_x_into_its_world_and_clamps_y :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		z:           u8,
		x:           i64,
		y:           i64,
		canonical_x: u32,
		canonical_y: u32,
		wrap:        i16,
	}
	cases := []Case {
		{0, 0, 0, 0, 0, 0},
		{0, 1, 0, 0, 0, 1},
		{0, 4, 0, 0, 0, 4},
		{0, -1, 0, 0, 0, -1},
		{0, 0, 1, 0, 0, 0},
		{0, 0, -1, 0, 0, 0},
		{18, 262_143, 0, 262_143, 0, 0},
		{18, 262_144, 0, 0, 0, 1},
		{2, 4, 3, 0, 3, 1},
		{1, -2, 1, 0, 1, -1},
		{1, -1, 0, 1, 0, -1},
		// Past what a `u32` row and an `i16` wrap hold.
		{1, 0, 4_294_967_296, 0, 1, 0},
		{32, 0, max(i64), 0, max(u32), 0},
		{0, min(i64), 0, 0, 0, min(i16)},
		{1, max(i64), 0, 1, 0, max(i16)},
		{0, 40_000, 0, 0, 0, max(i16)},
	}
	for c in cases {
		got := u(c.z, c.x, c.y)
		want := uw(c.wrap, c_(c.z, c.canonical_x, c.canonical_y))
		testing.expectf(t, got == want, "%v/%v/%v: got %v, want %v", c.z, c.x, c.y, got, want)
	}

	testing.expect(t, unwrapped_tile_id_cmp(u(0, 0, 0), u(1, 0, 0)) == .Less)
	testing.expect(t, unwrapped_tile_id_cmp(u(1, 0, 0), u(0, 1, 0)) == .Less)
	testing.expect_value(
		t,
		unwrapped_tile_id_children(u(0, 0, 0)),
		[4]Unwrapped_Tile_ID{u(1, 0, 0), u(1, 0, 1), u(1, 1, 0), u(1, 1, 1)},
	)
	testing.expect_value(
		t,
		unwrapped_tile_id_children(u(0, -1, 0)),
		[4]Unwrapped_Tile_ID{u(1, -2, 0), u(1, -2, 1), u(1, -1, 0), u(1, -1, 1)},
	)
}

@(test)
tile__tile_id__tile_id_test__ids_format_as_zoom_x_y_and_wrap_or_overscaled_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, display_overscaled(ow(6, 0, c_(4, 2, 3))), "4/2/3=>6")
	testing.expect_value(t, display_overscaled(ow(6, 1, c_(4, 2, 3))), "4/2/3+1=>6")
	testing.expect_value(t, display_overscaled(ow(6, -2, c_(4, 2, 3))), "4/2/3-2=>6")
	b := strings.builder_make(context.temp_allocator)
	data_tile_id_format(&b, data_tile_id_make(6, c_(4, 2, 3)))
	testing.expect_value(t, strings.to_string(b), "4/2/3=>6")
	testing.expect_value(t, display_unwrapped(uw(1, c_(4, 2, 3))), "4/2/3+1")
	testing.expect_value(t, display_unwrapped(uw(-1, c_(4, 2, 3))), "4/2/3-1")
	testing.expect_value(t, display_unwrapped(uw(0, c_(4, 2, 3))), "4/2/3+0")
}

@(test)
tile__tile_id__tile_id_test__overscaled_try_new_rejects_a_zoom_below_the_canonical_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		overscaled_z: u8,
		ok:           bool,
	}
	for c in ([]Case{{4, true}, {6, true}, {3, false}}) {
		_, err := overscaled_tile_id_try_make(c.overscaled_z, 0, c_(4, 2, 3))
		testing.expectf(t, (err == nil) == c.ok, "%v", c.overscaled_z)
	}
}

// In temp memory.
display_overscaled :: proc(id: Overscaled_Tile_ID) -> string {
	b := strings.builder_make(context.temp_allocator)
	overscaled_tile_id_format(&b, id)
	return strings.to_string(b)
}

// In temp memory.
display_unwrapped :: proc(id: Unwrapped_Tile_ID) -> string {
	b := strings.builder_make(context.temp_allocator)
	unwrapped_tile_id_format(&b, id)
	return strings.to_string(b)
}
