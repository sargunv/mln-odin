package mln_third_party_geo_index

// The parameters of `hilbert_sort`: the size of the tree and the extent of its
// boxes.
Sort_Params :: struct($N: typeid) {
	num_items: int,
	node_size: int,
	min_x:     N,
	min_y:     N,
	max_x:     N,
	max_y:     N,
}
