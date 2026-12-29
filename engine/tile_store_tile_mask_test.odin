#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(test)
tile_store__tile_mask__tests__normalizes_and_stamps :: proc(t: ^testing.T) {
	testkit.begin(t)
	c_ :: mln_style.canonical_tile_id_make
	whole: Tile_Mask = Tile_Mask_Whole{}
	empty: Tile_Mask = Tile_Mask_Empty{}

	collected_whole := tile_mask_from_iter({c_(0, 0, 0)})
	defer tile_mask_destroy(&collected_whole)
	testing.expect(t, tile_mask_equal(&whole, &collected_whole))
	collected_empty := tile_mask_from_iter({})
	defer tile_mask_destroy(&collected_empty)
	testing.expect(t, tile_mask_equal(&empty, &collected_empty))
	a := tile_mask_from_iter({c_(1, 1, 0), c_(1, 0, 1), c_(1, 1, 0)})
	defer tile_mask_destroy(&a)
	b := tile_mask_from_iter({c_(1, 0, 0), c_(1, 1, 1)})
	defer tile_mask_destroy(&b)
	testing.expect(t, slice.equal(tile_mask_parts(&a), []mln_style.Canonical_Tile_ID{c_(1, 0, 1), c_(1, 1, 0)}))
	testing.expect(t, tile_mask_stamp(&whole) != tile_mask_stamp(&empty))
	testing.expect(t, tile_mask_stamp(&a) != tile_mask_stamp(&whole))
	testing.expect(t, tile_mask_stamp(&a) != tile_mask_stamp(&b))
}

// The hash, the order and the clone of a mask, and its stamp, against the
// values that the oracle wrote.
@(test)
port__tile_store__tile_mask__hashes_stamps_and_orders_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		mask:  Tile_Mask,
		hash:  u64,
		stamp: u64,
	}
	// In `tile_mask_cmp`'s order.
	cases := [?]Case {
		{Tile_Mask_Whole{}, 0xbd60acb658c79e45, 0},
		{Tile_Mask_Empty{}, 0x1e9f734161d62dd9, 1},
		{tile_mask_from_iter({{1, 1, 0}, {1, 0, 1}}), 0xbef4f4d7f699b612, 0xc36b4fb69710c695},
		{tile_mask_from_iter({{20, 0x1234, 0xfedcc}, {20, 0x1234, 0xfedcb}}), 0x836c0f377720572, 0xdaf6a0663dab7264},
	}
	defer for &c_ in cases {
		tile_mask_destroy(&c_.mask)
		tile_mask_destroy(&c_.mask)
	}
	for &a, i in cases {
		hasher := support.hasher_make()
		tile_mask_hash(&a.mask, &hasher)
		testing.expect_value(t, support.hasher_finish(&hasher), a.hash)
		testing.expect_value(t, tile_mask_stamp(&a.mask), a.stamp)
		clone := tile_mask_clone(&a.mask)
		defer tile_mask_destroy(&clone)
		testing.expect(t, tile_mask_equal(&a.mask, &clone))
		for &b, j in cases {
			testing.expect_value(t, tile_mask_cmp(&clone, &b.mask), slice.cmp(i, j))
		}
	}
	// A part more sorts after.
	longer := tile_mask_from_iter({{1, 0, 1}, {1, 1, 0}, {1, 1, 1}})
	defer tile_mask_destroy(&longer)
	testing.expect_value(t, tile_mask_cmp(&cases[2].mask, &longer), slice.Ordering.Less)
	testing.expect_value(t, tile_mask_cmp(&longer, &cases[2].mask), slice.Ordering.Greater)
	testing.expect(t, tile_mask_is_whole(&cases[0].mask) && !tile_mask_is_empty(&cases[0].mask))
	testing.expect(t, tile_mask_is_empty(&cases[1].mask) && len(tile_mask_parts(&cases[1].mask)) == 0)
	testing.expect_value(t, len(tile_mask_parts(&cases[0].mask)), 1)
	testing.expect_value(t, len(tile_mask_parts(&cases[2].mask)), 2)
}
