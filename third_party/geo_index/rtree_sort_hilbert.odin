package mln_third_party_geo_index

// Used only in generic bodies and parametric types, which a library check without tests does
// not type-check; `@(require)` keeps them from reading as unused there.
@(require) import "core:math"
@(require) import "core:slice"

@(require) import "mln:support"

// Sorts the boxes of a builder along a Hilbert curve over the builder's extent,
// in blocks of `params.node_size`, moving `indices` with them. The scratch
// comes from `allocator`.
hilbert_sort :: proc(params: ^Sort_Params($N), boxes: []N, indices: Indices, allocator := context.allocator) {
	width := params.max_x - params.min_x
	height := params.max_y - params.min_y
	hilbert_max := f64((1 << 16) - 1)

	// Each item's Hilbert value and its index.
	pairs := make([]Perm_Pair(u32), params.num_items, allocator)
	defer delete(pairs, allocator)
	for &pair, i in pairs {
		min_x, min_y, max_x, max_y := boxes[4 * i], boxes[4 * i + 1], boxes[4 * i + 2], boxes[4 * i + 3]
		x := support.saturating_cast(
			u32,
			math.floor(hilbert_max * (f64(min_x + max_x) / 2.0 - f64(params.min_x)) / f64(width)),
		)
		y := support.saturating_cast(
			u32,
			math.floor(hilbert_max * (f64(min_y + max_y) / 2.0 - f64(params.min_y)) / f64(height)),
		)
		pair = {hilbert(x, y), u32(i)}
	}

	// sort items by their Hilbert value (for packing later)
	k_block_sort_by(pairs, params.node_size, proc(a, b: Perm_Pair(u32)) -> slice.Ordering {
		return slice.cmp(a.key, b.key)
	})
	apply_permutation(pairs, boxes, indices, allocator)
}

// The index of a point on the Hilbert curve of order 16.
//
// From static_aabb2d_index (MIT or Apache-2.0)
// https://github.com/jbuckmccready/static_aabb2d_index/blob/9e6add59d77b74d4de0ac32159db47fbcb3acc28/src/static_aabb2d_index.rs#L486C1-L544C2
@(private = "file")
hilbert :: proc(x: u32, y: u32) -> u32 {
	// Fast Hilbert curve algorithm by http://threadlocalmutex.com/
	// From https://github.com/rawrunprotected/hilbert_curves (public domain)
	a_1 := x ~ y
	b_1 := 0xFFFF ~ a_1
	c_1 := 0xFFFF ~ (x | y)
	d_1 := x & (y ~ 0xFFFF)

	a_2 := a_1 | (b_1 >> 1)
	b_2 := (a_1 >> 1) ~ a_1
	c_2 := ((c_1 >> 1) ~ (b_1 & (d_1 >> 1))) ~ c_1
	d_2 := ((a_1 & (c_1 >> 1)) ~ (d_1 >> 1)) ~ d_1

	a_1 = a_2
	b_1 = b_2
	c_1 = c_2
	d_1 = d_2
	a_2 = (a_1 & (a_1 >> 2)) ~ (b_1 & (b_1 >> 2))
	b_2 = (a_1 & (b_1 >> 2)) ~ (b_1 & ((a_1 ~ b_1) >> 2))
	c_2 ~= (a_1 & (c_1 >> 2)) ~ (b_1 & (d_1 >> 2))
	d_2 ~= (b_1 & (c_1 >> 2)) ~ ((a_1 ~ b_1) & (d_1 >> 2))

	a_1 = a_2
	b_1 = b_2
	c_1 = c_2
	d_1 = d_2
	a_2 = (a_1 & (a_1 >> 4)) ~ (b_1 & (b_1 >> 4))
	b_2 = (a_1 & (b_1 >> 4)) ~ (b_1 & ((a_1 ~ b_1) >> 4))
	c_2 ~= (a_1 & (c_1 >> 4)) ~ (b_1 & (d_1 >> 4))
	d_2 ~= (b_1 & (c_1 >> 4)) ~ ((a_1 ~ b_1) & (d_1 >> 4))

	a_1 = a_2
	b_1 = b_2
	c_1 = c_2
	d_1 = d_2
	c_2 ~= (a_1 & (c_1 >> 8)) ~ (b_1 & (d_1 >> 8))
	d_2 ~= (b_1 & (c_1 >> 8)) ~ ((a_1 ~ b_1) & (d_1 >> 8))

	a_1 = c_2 ~ (c_2 >> 1)
	b_1 = d_2 ~ (d_2 >> 1)

	i0 := x ~ y
	i1 := b_1 | (0xFFFF ~ (i0 | a_1))

	i0 = (i0 | (i0 << 8)) & 0x00FF_00FF
	i0 = (i0 | (i0 << 4)) & 0x0F0F_0F0F
	i0 = (i0 | (i0 << 2)) & 0x3333_3333
	i0 = (i0 | (i0 << 1)) & 0x5555_5555

	i1 = (i1 | (i1 << 8)) & 0x00FF_00FF
	i1 = (i1 | (i1 << 4)) & 0x0F0F_0F0F
	i1 = (i1 | (i1 << 2)) & 0x3333_3333
	i1 = (i1 | (i1 << 1)) & 0x5555_5555

	return (i1 << 1) | i0
}
