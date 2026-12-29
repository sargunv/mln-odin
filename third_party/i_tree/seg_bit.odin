package mln_third_party_i_tree

// The bits `start ..= end` set.
@(private)
u64_fill :: proc(start: u32, end: u32) -> u64 {
	return ((u64(1) << (end - start + 1)) - 1) << start
}
