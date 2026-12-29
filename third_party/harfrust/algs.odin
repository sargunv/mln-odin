package mln_third_party_harfrust

import "core:slice"

// Sorts `items` by `compare`, keeping equal items in their original order.
//
// An insertion sort, so quadratic: for sequences known to be short.
@(private)
stable_sort_by :: proc(items: []$T, $compare: proc(a, b: T) -> slice.Ordering) {
	for i in 1 ..< len(items) {
		item := items[i]
		j := i
		for j > 0 && compare(items[j - 1], item) == .Greater {
			items[j] = items[j - 1]
			j -= 1
		}
		items[j] = item
	}
}

// Sorts `items` by `compare`, without allocating and without keeping equal
// items in their original order.
//
// A heap sort compiles to far less code per item type than `core:slice`'s
// sorts, and the sorts done while building a plan are small. Its order of equal
// items reaches the plan, so no other sort may replace it.
@(private)
sort_unstable_by :: proc(items: []$T, $compare: proc(a, b: T) -> slice.Ordering) {
	len_ := len(items)
	for root := len_ / 2 - 1; root >= 0; root -= 1 {
		sift_down(items, root, len_, compare)
	}
	for end := len_ - 1; end >= 1; end -= 1 {
		slice.swap(items, 0, end)
		sift_down(items, 0, end, compare)
	}
}

@(private = "file")
sift_down :: proc(items: []$T, root: int, end: int, $compare: proc(a, b: T) -> slice.Ordering) {
	root := root
	for {
		child := 2 * root + 1
		if child >= end {
			break
		}
		if child + 1 < end && compare(items[child], items[child + 1]) == .Less {
			child += 1
		}
		if compare(items[root], items[child]) != .Less {
			break
		}
		slice.swap(items, root, child)
		root = child
	}
}

// FLAG macro in harfbuzz.
@(private)
rb_flag :: #force_inline proc "contextless" (x: u32) -> u32 {
	return 1 << x
}

// FLAG_UNSAFE macro in harfbuzz.
@(private)
rb_flag_unsafe :: #force_inline proc(x: u32) -> u32 {
	return u32(1) << x if x < 32 else 0
}

// FLAG64 macro in harfbuzz.
@(private)
rb_flag64 :: #force_inline proc "contextless" (x: u32) -> u64 {
	return 1 << u64(x)
}

// FLAG64_UNSAFE macro in harfbuzz.
@(private)
rb_flag64_unsafe :: #force_inline proc(x: u32) -> u64 {
	return u64(1) << x if x < 64 else 0
}

// Encodes three unsigned integers in one 64-bit number.  If the inputs have more than 21 bits,
// values will be truncated / overlap, and might not decode exactly.
@(private)
HB_CODEPOINT_ENCODE3 :: proc "contextless" (x: u32, y: u32, z: u32) -> u64 {
	return (u64(x) << 42) | (u64(y) << 21) | u64(z)
}

@(private)
HB_CODEPOINT_DECODE3_1 :: proc "contextless" (v: u64) -> u32 {
	return u32(v >> 42)
}

@(private)
HB_CODEPOINT_DECODE3_2 :: proc "contextless" (v: u64) -> u32 {
	return u32((v >> 21) & 0x001F_FFFF)
}

@(private)
HB_CODEPOINT_DECODE3_3 :: proc "contextless" (v: u64) -> u32 {
	return u32(v & 0x001F_FFFF)
}

// Custom encoding used by hb-ucd.
@(private)
HB_CODEPOINT_ENCODE3_11_7_14 :: proc "contextless" (x: u32, y: u32, z: u32) -> u32 {
	return ((x & 0x07FF) << 21) | ((y & 0x007F) << 14) | (z & 0x3FFF)
}

@(private)
HB_CODEPOINT_DECODE3_11_7_14_1 :: proc "contextless" (v: u32) -> u32 {
	return v >> 21
}

@(private)
HB_CODEPOINT_DECODE3_11_7_14_2 :: proc "contextless" (v: u32) -> u32 {
	return ((v >> 14) & 0x007F) | 0x0300
}

@(private)
HB_CODEPOINT_DECODE3_11_7_14_3 :: proc "contextless" (v: u32) -> u32 {
	return v & 0x3FFF
}
