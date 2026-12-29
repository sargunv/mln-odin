package mln_third_party_geo_index

// Used only in generic bodies and parametric types, which a library check without tests does
// not type-check; `@(require)` keeps them from reading as unused there.
@(require) import "core:math"

@(require) import "mln:support"

// The number of nodes in an R-tree and, for each level, the position after its
// last box, in memory from `allocator`.
@(private)
compute_num_nodes :: proc(
	num_items: u32,
	node_size: u16,
	allocator := context.allocator,
) -> (
	num_nodes: int,
	level_bounds: [dynamic]int,
) {
	n := int(num_items)
	num_nodes = n
	level_bounds = make([dynamic]int, 0, 1, allocator)
	append(&level_bounds, n * 4)
	for n > 1 {
		n = support.saturating_cast(int, math.ceil(f64(n) / f64(node_size)))
		num_nodes += n
		append(&level_bounds, num_nodes * 4)
	}
	return num_nodes, level_bounds
}

// Binary search for the first value in the array bigger than the given.
@(private)
upper_bound :: proc(value: int, arr: []int) -> int {
	i := 0
	j := len(arr) - 1

	for i < j {
		m := (i + j) >> 1
		if arr[m] > value {
			j = m
		} else {
			i = m + 1
		}
	}

	return arr[i]
}
