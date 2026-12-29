package mln_third_party_i_key_sort

// Copies `src` into `buf` grouped by bin, each bin's elements in their order
// in `src`, and returns where each bin lies. `buf` is cleared and resized to
// `len(src)`, growing with its own allocator.
@(private)
bin_layout_spread_with_uninit_buffer :: proc(
	layout: ^Bin_Layout($K),
	src: []$T,
	buf: ^[dynamic]T,
	$key: proc(x: ^T) -> K,
) -> Mapper {
	clear(buf)

	// Not zeroed, as the spread writes every slot.
	non_zero_resize(buf, len(src))
	return bin_layout_spread_with_buffer(layout, src, buf[:], key)
}

// Copies `src` into `buf` (of the same length) grouped by bin, each bin's
// elements in their order in `src`, and returns where each bin lies.
@(private)
bin_layout_spread_with_buffer :: proc(layout: ^Bin_Layout($K), src: []$T, buf: []T, $key: proc(x: ^T) -> K) -> Mapper {
	mapper := mapper_make(bin_layout_count(layout))
	for &a in src {
		mapper_inc_bin_count(&mapper, bin_layout_index(layout, key(&a)))
	}

	mapper_init_indices(&mapper)

	for &val in src {
		index := mapper_next_index(&mapper, bin_layout_index(layout, key(&val)))
		buf[index] = val
	}

	return mapper
}
