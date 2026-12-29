package mln_third_party_i_tree

import "base:intrinsics"

@(private)
HEAP32_SUB_CAPACITY :: u32(32 - 1)
// The base-2 logarithm of 32.
@(private)
HEAP32_POWER :: u32(5)

@(private)
heap32_range_to_intersect_mask :: proc(start: u32, end: u32) -> u64 {
	assert(start <= end)
	assert(end < 32)

	// Intersected nodes form one contiguous interval on each heap level.
	mask: u64
	for level in u32(0) ..= HEAP32_POWER {
		offset := HEAP32_SUB_CAPACITY >> level
		mask |= u64_fill(offset + (start >> level), offset + (end >> level))
	}
	return mask
}

@(private)
heap32_range_to_place_mask :: proc(start: u32, end: u32) -> u64 {
	assert(start <= end)
	assert(end < 32)

	if end - start == 31 {
		return 1
	}

	// Use one-based heap indices while merging complete sibling pairs.
	// Unpaired boundary nodes belong to the minimal cover of the range.
	left := start + 32
	right := end + 32
	mask: u64
	for left <= right {
		if left & 1 != 0 {
			mask |= u64(1) << (left - 1)
			left += 1
		}
		if right & 1 == 0 {
			mask |= u64(1) << (right - 1)
			right -= 1
		}
		left >>= 1
		right >>= 1
	}
	return mask
}

@(private)
heap32_order_to_heap_index :: proc(order: u32) -> u32 {
	return order + HEAP32_SUB_CAPACITY
}

// The positions of a mask's set bits, lowest first.
@(private)
Bit_Iter :: struct {
	value: u64,
}

@(private)
bit_iter_next :: proc(self: ^Bit_Iter) -> (pos: int, ok: bool) {
	if self.value == 0 {
		return
	}
	pos = int(intrinsics.count_trailing_zeros(self.value))
	self.value &= self.value - 1
	return pos, true
}
