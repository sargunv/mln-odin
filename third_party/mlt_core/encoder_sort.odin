package mln_third_party_mlt_core

// Feature reordering for the optimizer.
//
// Feature indexes are `u32`: every MLT stream counts its values in one, so no
// tile has more features.

import "core:math/linalg"
import "mln:support"

// Controls how features inside a layer are reordered before encoding.
//
// Reordering features changes their position in every parallel column
// (geometry, ID, and all properties simultaneously), so the caller must
// opt in explicitly.
Sort_Strategy :: enum {
	// Preserve the original feature order - no reordering is applied.
	Unsorted,

	// Sort features by the Z-order (Morton) curve index of their first vertex.
	//
	// Fast to compute.  Spatially close features end up adjacent in the
	// stream, improving RLE run lengths for location-correlated properties
	// and CPU cache locality during client-side decoding.
	Spatial_Morton,

	// Sort features by the Hilbert curve index of their first vertex.
	//
	// Slower to compute than Morton but achieves superior spatial locality.
	Spatial_Hilbert,

	// Sort features by their feature ID in ascending order.
	Id,

	// Start at the origin, then repeatedly take the feature whose first vertex is nearest the last vertex of the previous one.
	//
	// Features enter at their stored first vertex and leave at the vertex they store last, rings wound as stored.
	// Features without a vertex come last.
	Chain,
}

// Reorder features by `strategy`, using `params` as the curve normalization
// for `.Spatial_Morton` / `.Spatial_Hilbert`.
//
// `params` is taken as a parameter (rather than recomputed here) so the
// same scan feeds the encoder's dictionary builders, see
// `curve_params`.
//
// `.Unsorted` is a no-op; layers with ≤1 feature are
// trivially unchanged.
tile_layer_sort :: proc(self: ^Tile_Layer, strategy: Sort_Strategy, params: Curve_Params) {
	if strategy == .Unsorted {
		return
	}
	order := sort_order(self, strategy, params, false)
	defer order_destroy(&order)
	features := self.features
	self.features = make([dynamic]Tile_Feature, 0, len(features), self.allocator)
	// The order is a permutation, so each feature moves once.
	it := order_iter(&order)
	for f in order_iter_next(&it) {
		append(&self.features, features[f])
	}
	delete(features)
}

// The order `strategy` puts the features of `source` in, for features staged with vertex sort when `vertex_sort`.
//
// Returns memory from `allocator`; free it with `order_destroy`.
@(private, require_results)
sort_order :: proc(
	source: ^$S,
	strategy: Sort_Strategy,
	params: Curve_Params,
	vertex_sort: bool,
	allocator := context.allocator,
) -> Order {
	len_ := layer_source_feature_count(source)
	switch strategy {
	case .Unsorted:
		return Order_Stored(len_)
	case .Spatial_Morton, .Spatial_Hilbert:
		curve_key := morton_sort_key if strategy == .Spatial_Morton else hilbert_sort_key
		keys := make([]u64, len_)
		defer delete(keys)
		for f in 0 ..< len_ {
			if c, ok := layer_source_first_coord(source, f); ok {
				keys[f] = u64(curve_key(c, params))
			} else {
				keys[f] = max(u64)
			}
		}
		return Order_Permuted(permutation(keys, proc(a, b: u64) -> bool {
					return a < b
				}, allocator))
	case .Id:
		keys := make([]Maybe(u64), len_)
		defer delete(keys)
		for f in 0 ..< len_ {
			keys[f] = layer_source_id(source, f)
		}
		return Order_Permuted(
			permutation(
				keys,
				proc(a, b: Maybe(u64)) -> bool {
					x, x_ok := a.?
					y, y_ok := b.?
					// Features without an id come first.
					if !x_ok || !y_ok {
						return !x_ok && y_ok
					}
					return x < y
				},
				allocator,
			),
		)
	case .Chain:
		return Order_Permuted(chain(source, vertex_sort, allocator))
	}
	return Order_Stored(len_)
}

// The features at each site, by index, and how many of them the walk has visited.
@(private = "file")
Site_Features :: struct {
	queues: [][dynamic]int,
	next:   []int,
}

// The features of `source` in the order a walk from the origin visits them, always stepping to the feature whose first vertex is nearest the vertex stored last.
// Features that start at one position wait in index order behind a single site.
//
// Returns memory from `allocator`; free it with `delete`.
@(private = "file")
chain :: proc(source: ^$S, vertex_sort: bool, allocator := context.allocator) -> [dynamic]u32 {
	len_ := layer_source_feature_count(source)
	// Only looked up, never iterated.
	site_of := make(map[[2]i32]int)
	defer delete(site_of)
	sites := make([dynamic][2]i32)
	defer delete(sites)
	queues := make([dynamic][dynamic]int)
	defer {
		for q in queues {
			delete(q)
		}
		delete(queues)
	}
	without := make([dynamic]int)
	defer delete(without)
	for feature in 0 ..< len_ {
		start, ok := layer_source_first_coord(source, feature)
		if !ok {
			append(&without, feature)
			continue
		}
		site, found := site_of[start]
		if !found {
			append(&sites, start)
			append(&queues, make([dynamic]int))
			site = len(sites) - 1
			site_of[start] = site
		}
		append(&queues[site], feature)
	}
	order := make([dynamic]int, 0, len_)
	defer delete(order)
	tree := site_tree_make(sites[:])
	defer site_tree_destroy(&tree)
	next := make([]int, len(sites))
	defer delete(next)
	values := empty_geometry(source, false)
	defer geometry_values_destroy(&values)
	stager := geometry_stager_vertex_sorted(geometry_stager_make(&values), vertex_sort)
	defer geometry_stager_destroy(&stager)
	at := [2]i32{0, 0}
	features := Site_Features {
		queues = queues[:],
		next   = next,
	}
	for {
		// A site at `at` is the only one that near.
		site, found := site_of[at]
		if !found || next[site] == len(queues[site]) {
			site = site_tree_nearest(&tree, sites[:], at, features) or_break
		}
		feature := queues[site][next[site]]
		next[site] += 1
		if next[site] == len(queues[site]) {
			site_tree_remove(&tree, site)
		}
		append(&order, feature)
		layer_source_push_geometry(source, feature, &stager)
		moves := geometry_stager_finish_feature(&stager)
		vertex_moves_destroy(&moves)
		at = geometry_stager_last_vertex(&stager)
	}
	append(&order, ..without[:])
	out := make([dynamic]u32, 0, len(order), allocator)
	for f in order {
		append(&out, u32(f))
	}
	return out
}

// Sites in a 2-d tree whose subtrees count the sites not yet removed, so a search skips the emptied ones.
// Each subtree is a range of `slots` with its root in the middle.
@(private = "file")
Site_Tree :: struct {
	// The site at each slot.
	slots:   [dynamic]u32,
	// The slot of each site.
	slot_of: [dynamic]u32,
	// The bounding box of the subtree rooted at each slot.
	min:     [dynamic][2]i32,
	max:     [dynamic][2]i32,
	// Whether the subtree rooted at each slot splits on x rather than y.
	split_x: [dynamic]bool,
	// How many sites of the subtree rooted at each slot are not removed.
	live:    [dynamic]u32,
	// Whether the site at each slot is removed.
	removed: [dynamic]bool,
}

// Free with `site_tree_destroy`.
@(private = "file")
site_tree_make :: proc(sites: [][2]i32) -> Site_Tree {
	len_ := len(sites)
	tree := Site_Tree {
		slots   = make([dynamic]u32, len_),
		slot_of = make([dynamic]u32, len_),
		min     = make([dynamic][2]i32, len_),
		max     = make([dynamic][2]i32, len_),
		split_x = make([dynamic]bool, len_),
		live    = make([dynamic]u32, len_),
		removed = make([dynamic]bool, len_),
	}
	for &s, i in tree.slots {
		s = u32(i)
	}
	site_tree_build(&tree, sites, 0, len_)
	for site, slot in tree.slots {
		tree.slot_of[site] = u32(slot)
	}
	return tree
}

@(private = "file")
site_tree_destroy :: proc(self: ^Site_Tree) {
	delete(self.slots)
	delete(self.slot_of)
	delete(self.min)
	delete(self.max)
	delete(self.split_x)
	delete(self.live)
	delete(self.removed)
	self^ = {}
}

// The order of sites along an axis: by the coordinate on it, then by the other.
@(private = "file")
Site_Order :: struct {
	sites:   [][2]i32,
	split_x: bool,
}

@(private = "file")
site_order_less :: proc(a, b: u32, data: rawptr) -> bool {
	order := (^Site_Order)(data)
	p, q := order.sites[a], order.sites[b]
	if order.split_x {
		return p.x < q.x || (p.x == q.x && p.y < q.y)
	}
	return p.y < q.y || (p.y == q.y && p.x < q.x)
}

// Arranges `slots[lo..hi]` into a subtree.
@(private = "file")
site_tree_build :: proc(self: ^Site_Tree, sites: [][2]i32, lo: int, hi: int) {
	if lo >= hi {
		return
	}
	min_ := sites[self.slots[lo]]
	max_ := min_
	for slot in self.slots[lo:hi] {
		c := sites[slot]
		min_ = linalg.min(min_, c)
		max_ = linalg.max(max_, c)
	}
	split_x := i64(max_.x) - i64(min_.x) >= i64(max_.y) - i64(min_.y)
	mid := lo + (hi - lo) / 2
	order := Site_Order{sites, split_x}
	support.select_nth_unstable_by_with_data(self.slots[lo:hi], mid - lo, site_order_less, &order)
	site_tree_build(self, sites, lo, mid)
	site_tree_build(self, sites, mid + 1, hi)
	self.min[mid] = min_
	self.max[mid] = max_
	self.split_x[mid] = split_x
	self.live[mid] = u32(hi - lo)
}

// The best candidate so far: its distance, its tie-break and its site.
@(private = "file")
Site_Best :: struct {
	d:    u64,
	t:    int,
	site: int,
}

// The site nearest `at` that is not removed, the one whose next feature has the lowest index of equally near ones.
@(private = "file")
site_tree_nearest :: proc(
	self: ^Site_Tree,
	sites: [][2]i32,
	at: [2]i32,
	features: Site_Features,
) -> (
	site: int,
	ok: bool,
) {
	best: Maybe(Site_Best)
	site_tree_search(self, sites, at, features, 0, len(self.slots), &best)
	b := best.? or_return
	return b.site, true
}

@(private = "file")
site_tree_search :: proc(
	self: ^Site_Tree,
	sites: [][2]i32,
	at: [2]i32,
	features: Site_Features,
	lo: int,
	hi: int,
	best: ^Maybe(Site_Best),
) {
	if lo >= hi {
		return
	}
	mid := lo + (hi - lo) / 2
	if self.live[mid] == 0 {
		return
	}
	clamped := [2]i32{clamp(at.x, self.min[mid].x, self.max[mid].x), clamp(at.y, self.min[mid].y, self.max[mid].y)}
	// Equally near sites may still win on their next feature.
	if b, ok := best.?; ok && distance(at, clamped) > b.d {
		return
	}
	site := int(self.slots[mid])
	if !self.removed[mid] {
		key_d := distance(at, sites[site])
		key_t := features.queues[site][features.next[site]]
		b, ok := best.?
		if !ok || key_d < b.d || (key_d == b.d && key_t < b.t) {
			best^ = Site_Best{key_d, key_t, site}
		}
	}
	below := at.x < sites[site].x if self.split_x[mid] else at.y < sites[site].y
	if below {
		site_tree_search(self, sites, at, features, lo, mid, best)
		site_tree_search(self, sites, at, features, mid + 1, hi, best)
	} else {
		site_tree_search(self, sites, at, features, mid + 1, hi, best)
		site_tree_search(self, sites, at, features, lo, mid, best)
	}
}

// Removes `site`, which must not be removed yet.
@(private = "file")
site_tree_remove :: proc(self: ^Site_Tree, site: int) {
	slot := int(self.slot_of[site])
	self.removed[slot] = true
	lo, hi := 0, len(self.slots)
	for {
		mid := lo + (hi - lo) / 2
		self.live[mid] -= 1
		if slot < mid {
			hi = mid
		} else if slot > mid {
			lo = mid + 1
		} else {
			return
		}
	}
}

// Feature indexes ordered by their `keys`, with ties in stored order, as a stable sort leaves them.
//
// Returns memory from `allocator`; free it with `delete`.
@(private = "file")
permutation :: proc(keys: []$K, less: proc(a, b: K) -> bool, allocator := context.allocator) -> [dynamic]u32 {
	Keyed :: struct {
		key: K,
		f:   u32,
	}
	less := less
	keyed := make([]Keyed, len(keys))
	defer delete(keyed)
	for key, f in keys {
		keyed[f] = Keyed{key, u32(f)}
	}
	// By the key, then by the index, which makes an unstable sort stable.
	support.sort_unstable_by_with_data(keyed, proc(a, b: Keyed, data: rawptr) -> bool {
			less := (cast(^proc(a, b: K) -> bool)data)^
			if less(a.key, b.key) {
				return true
			}
			if less(b.key, a.key) {
				return false
			}
			return a.f < b.f
		}, rawptr(&less))
	out := make([dynamic]u32, 0, len(keys), allocator)
	for k in keyed {
		append(&out, k.f)
	}
	return out
}

// Hilbert/Morton `Curve_Params` covering every coordinate of `source`.
@(private, require_results)
curve_params :: proc(source: ^$S) -> Curve_Params {
	min_val, max_val := max(i32), min(i32)
	it := layer_source_coords(source)
	for c in layer_source_coords_next(&it) {
		min_val = min(min_val, c.x, c.y)
		max_val = max(max_val, c.x, c.y)
	}
	return hilbert_curve_params_from_bounds(min_val, max_val)
}
