package mln_builtins

import "base:runtime"
import "core:math/linalg"
import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// The cross-tile symbol index gives a label one id in every tile that has
// it, so placement can fade it continuously as tiles of other zooms, newer
// buckets or other wraps replace the ones that showed it.
//
// Each symbol layer has a `Layer_Index` of the tiles it places. A symbol
// a bucket adds takes the id of a symbol already indexed when they:
// - are in the same tile (an earlier bucket), a parent tile or a child
//   tile, from buckets with the same leader layer,
// - have the same key (their text, or icon),
// - and lie within one cell of each other on a grid of 256 cells per tile
//   side at the coarser tile's zoom (2 to 4 px as the tile shows).
//
// The tiles are matched from the lowest zoom up, and each tile's symbols in
// its bucket's order. Each id goes to at most one symbol per zoom, so two
// symbols of a child never take one parent symbol's id. A symbol without a
// match takes a new id. In an overscaled tile, symbols outside the viewport
// take no id until a placement refreshes the tile's viewport with them in
// view; each refresh gives up the ids of symbols that left the viewport while
// symbols that stay in view keep theirs.
//
// The index runs in the frame's placement step, reading buckets immutably
// (`mln_engine.Laid_Buckets`) and writing per-world-copy ids into
// `Symbol_Placement_State`.
//
// An id is a `u32` that is never 0: 0 stands for none.

// What adding a layer to the index changed.
@(private)
Add_Layer_Result :: struct {
	buckets_added:   bool,
	buckets_removed: bool,
}

// The index of every symbol layer the renderer places.
//
// Make it with `cross_tile_symbol_index_default`, and free it with
// `cross_tile_symbol_index_destroy`.
@(private)
Cross_Tile_Symbol_Index :: struct {
	// By the layer's id.
	layers:             mln_style.Sorted_Map(string, Layer_Index), // Owned, with its ids.
	// Ids are unique across layers, and outlive `cross_tile_symbol_index_reset`.
	ids:                Id_Allocator,
	// The instance ids of the buckets a layer places, as
	// `cross_tile_symbol_index_index_layer` collects them.
	current_bucket_ids: map[u32]struct{}, // Owned.
	allocator:          runtime.Allocator,
}

// An index of no layer. Returns memory from `allocator`; free it with
// `cross_tile_symbol_index_destroy`.
@(private, require_results)
cross_tile_symbol_index_default :: proc(allocator := context.allocator) -> Cross_Tile_Symbol_Index {
	return {
		layers = mln_style.sorted_map_make(
			string,
			Layer_Index,
			proc(id: ^string) {delete(id^)},
			layer_index_destroy,
			allocator = allocator,
		),
		current_bucket_ids = make(map[u32]struct{}, allocator),
		allocator = allocator,
	}
}

@(private)
cross_tile_symbol_index_destroy :: proc(self: ^Cross_Tile_Symbol_Index) {
	mln_style.sorted_map_destroy(&self.layers)
	delete(self.current_bucket_ids)
	self^ = {}
}

// Gives the symbols of new buckets the layer `id` places, `placed`, of
// `buckets`, their cross-tile ids in `bucket_states`, and forgets the buckets
// of the layer that aren't live: those not in `live_bucket_ids`, the instance ids
// of the buckets that the caller keeps states of, tiles out of view among them, to
// which it adds the buckets it indexes; or, with nil, those the layer no longer
// places. So a tile that leaves the view and comes back stays indexed. Buckets that
// are indexed already keep their ids until
// `cross_tile_symbol_index_update_layer_viewports` runs before a placement. `ground`
// is the ground the symbols stand on, where terrain draws, or nil. Copies `id`.
@(private)
cross_tile_symbol_index_index_layer :: proc(
	self: ^Cross_Tile_Symbol_Index,
	id: string,
	placed: []Bucket_Placement_Data,
	view: ^mln_engine.View,
	ground: ^mln_engine.Terrain_Elevation,
	buckets: ^mln_engine.Laid_Buckets,
	bucket_states: ^map[mln_engine.Changed_Buckets_Wrapped]Symbol_Placement_State,
	live_bucket_ids: ^map[u32]struct{},
) -> Add_Layer_Result {
	index := mln_style.sorted_map_get_or_insert_with(
		&self.layers,
		id,
		proc(self: ^Cross_Tile_Symbol_Index) -> Layer_Index {
			return layer_index_default(self.allocator)
		},
		self,
	)

	live := live_bucket_ids
	if live == nil {
		live = &self.current_bucket_ids
		clear(live)
	}
	buckets_added := false
	for &item in placed {
		if !is_first_range(&item) {
			continue
		}
		bucket_id := mln_engine.laid_buckets_id(buckets, &item.bucket) or_continue
		state := (&bucket_states[{bucket = bucket_id, wrap = item.tile.id.wrap}]) or_continue
		tile := item.tile.overscaled_id
		if state.bucket_instance_id == 0 || !layer_index_mark_existing(index, tile, state.bucket_instance_id) {
			bucket := mln_engine.laid_buckets_get(buckets, Symbol_Bucket, &item.bucket)
			if bucket == nil {
				continue
			}
			if state.bucket_instance_id == 0 {
				state.bucket_instance_id = mln_engine.next_bucket_instance_id()
			}
			viewport := Index_Viewport{view, item.tile.id, &item.tile.projection, ground}
			buckets_added |= layer_index_add_bucket(index, tile, bucket, state, &self.ids, viewport)
		}
		live[state.bucket_instance_id] = {}
	}
	buckets_removed := layer_index_remove_stale_buckets(index, live)
	return {buckets_added = buckets_added, buckets_removed = buckets_removed}
}

// Brings the ids of the overscaled buckets that the layer `id` has indexed, of
// those it places, to the view, right before a placement runs.
@(private)
cross_tile_symbol_index_update_layer_viewports :: proc(
	self: ^Cross_Tile_Symbol_Index,
	id: string,
	placed: []Bucket_Placement_Data,
	view: ^mln_engine.View,
	ground: ^mln_engine.Terrain_Elevation,
	buckets: ^mln_engine.Laid_Buckets,
	bucket_states: ^map[mln_engine.Changed_Buckets_Wrapped]Symbol_Placement_State,
) {
	index := mln_style.sorted_map_get(&self.layers, id) or_else nil
	if index == nil {
		return
	}
	for &item in placed {
		tile := item.tile.overscaled_id
		if !is_first_range(&item) || mln_engine.overscaled_tile_id_overscale_factor(tile) <= 1 {
			continue
		}
		bucket_id := mln_engine.laid_buckets_id(buckets, &item.bucket) or_continue
		state := (&bucket_states[{bucket = bucket_id, wrap = item.tile.id.wrap}]) or_continue
		bucket := mln_engine.laid_buckets_get(buckets, Symbol_Bucket, &item.bucket)
		if bucket == nil {
			continue
		}
		viewport := Index_Viewport{view, item.tile.id, &item.tile.projection, ground}
		layer_index_refresh_viewport(index, tile, bucket, state, &self.ids, viewport)
	}
}

// Whether `item` is a whole bucket, or the first of its sort key ranges: a bucket
// split by sort key is indexed once, from its first range.
@(private = "file", require_results)
is_first_range :: proc(item: ^Bucket_Placement_Data) -> bool {
	range, split := item.sort_key_range.?
	return !split || range.start == 0
}

// The camera over a tile, and the ground its symbols stand on, where terrain
// draws, or nil. Borrowed: valid until the index has read it.
@(private)
Index_Viewport :: struct {
	view:       ^mln_engine.View,
	tile:       mln_engine.Unwrapped_Tile_ID,
	projection: ^mln_engine.Projection_Data,
	ground:     ^mln_engine.Terrain_Elevation,
}

// What tells whether a symbol of `bucket` is in the viewport. Borrowed: valid as
// long as `self` is.
@(private = "file", require_results)
index_viewport_open :: proc(
	self: Index_Viewport,
	bucket: ^Symbol_Bucket,
) -> (
	projector: mln_engine.Tile_Projector,
	heights: Symbol_Heights,
) {
	return {
		view = self.view,
		tile_id = self.tile,
		data = self.projection^,
	}, symbol_heights_make(self.ground, self.tile, &bucket.layout.symbol_layout_properties)
}

// Shifts every indexed tile's wrap by `wrap_delta` when the camera crosses
// the antimeridian so labels keep their cross-tile ids across the jump.
@(private)
cross_tile_symbol_index_handle_wrap_jump :: proc(self: ^Cross_Tile_Symbol_Index, wrap_delta: i16) {
	for &layer in mln_style.sorted_map_values(&self.layers) {
		layer_index_handle_wrap_jump(&layer, wrap_delta)
	}
}

// Forgets the buckets of every layer whose numbers aren't in `live`.
@(private)
cross_tile_symbol_index_remove_stale_buckets :: proc(self: ^Cross_Tile_Symbol_Index, live: ^map[u32]struct{}) {
	for &layer in mln_style.sorted_map_values(&self.layers) {
		_ = layer_index_remove_stale_buckets(&layer, live)
	}
}

// Forgets the layers whose ids `keep`, which gets `data`, refuses.
@(private)
cross_tile_symbol_index_retain_layers :: proc(
	self: ^Cross_Tile_Symbol_Index,
	keep: proc(id: string, data: $D) -> bool,
	data: D,
) {
	Keep :: struct {
		keep: proc(id: string, data: D) -> bool,
		data: D,
	}
	mln_style.sorted_map_retain(
		&self.layers,
		proc(id: string, _: ^Layer_Index, keep: Keep) -> bool {return keep.keep(id, keep.data)},
		Keep{keep, data},
	)
}

// Forgets every layer.
@(private)
cross_tile_symbol_index_reset :: proc(self: ^Cross_Tile_Symbol_Index) {
	mln_style.sorted_map_clear(&self.layers)
}

// Hands out cross-tile ids, each new until the `u32`s wrap around.
@(private)
Id_Allocator :: struct {
	last: u32,
}

// An id, never 0.
@(private = "file")
id_allocator_allocate :: proc(self: ^Id_Allocator) -> u32 {
	self.last += 1
	if self.last == 0 {
		self.last = 1
	}
	return self.last
}

// One layer's indexed tiles.
//
// Make it with `layer_index_default`, and free it with `layer_index_destroy`.
@(private)
Layer_Index :: struct {
	// Sorted by tile, so by zoom first.
	tiles:     [dynamic]Tile_Index, // Owned.
	// The ids the symbols of each zoom have, as `{zoom, id}`.
	used:      map[Layer_Index_Used]struct{}, // Owned.
	allocator: runtime.Allocator,
}

// A zoom and an id of a symbol in a tile at it.
//
// Odin hashes and compares the padding of a map key too, so make one as a whole
// literal.
@(private = "file")
Layer_Index_Used :: struct {
	zoom: u8,
	id:   u32,
}

// An index of no tile. Returns memory from `allocator`; free it with
// `layer_index_destroy`.
@(private, require_results)
layer_index_default :: proc(allocator := context.allocator) -> Layer_Index {
	return {
		tiles = make([dynamic]Tile_Index, allocator),
		used = make(map[Layer_Index_Used]struct{}, allocator),
		allocator = allocator,
	}
}

@(private)
layer_index_destroy :: proc(self: ^Layer_Index) {
	support.destroy_list(&self.tiles, tile_index_destroy)
	delete(self.used)
	self^ = {}
}

// Moves the indexed tiles by `wrap_delta` world copies east when the
// camera wraps across the antimeridian, so that labels don't flash out
// and in. Uniformly shifting wraps preserves sorted tile order.
@(private = "file")
layer_index_handle_wrap_jump :: proc(self: ^Layer_Index, wrap_delta: i16) {
	for &index in self.tiles {
		index.tile = mln_engine.overscaled_tile_id_shifted(index.tile, wrap_delta)
	}
}

// Where `tile` is among the tiles, or where it would go (`found` false).
@(private = "file")
layer_index_position :: proc(self: ^Layer_Index, tile: mln_engine.Overscaled_Tile_ID) -> (index: int, found: bool) {
	return slice.binary_search_by(
		self.tiles[:],
		tile,
		proc(index: Tile_Index, tile: mln_engine.Overscaled_Tile_ID) -> slice.Ordering {
			return mln_engine.overscaled_tile_id_cmp(index.tile, tile)
		},
	)
}

// Whether `bucket_instance_id` is indexed already for `tile`. It moves the
// bucket's entry of another wrap to `tile`, and has the next placement refresh
// the viewport of an overscaled tile.
@(private = "file")
layer_index_mark_existing :: proc(
	self: ^Layer_Index,
	tile: mln_engine.Overscaled_Tile_ID,
	bucket_instance_id: u32,
) -> bool {
	at, found := layer_index_position(self, tile)
	if !found {
		// During globe-to-Mercator blending, individual tiles can change
		// wrap without a global wrap jump; `symbol_placement_prepare`
		// migrates their state (and `bucket_instance_id`), so rekey the
		// matching index entry here.
		at = layer_index_rewrap(self, tile, bucket_instance_id) or_return
	}
	if self.tiles[at].bucket_instance_id != bucket_instance_id {
		return false
	}
	if mln_engine.overscaled_tile_id_overscale_factor(tile) > 1 {
		self.tiles[at].viewport_current = false
	}
	return true
}

// Gives `bucket`'s symbols, in `tile`, their ids in `state`, and indexes
// them in place of the bucket indexed for `tile` before. Returns false at once
// when the bucket is indexed already for `tile`, whose ids
// `layer_index_refresh_viewport` brings to the view.
@(private)
layer_index_add_bucket :: proc(
	self: ^Layer_Index,
	tile: mln_engine.Overscaled_Tile_ID,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	ids: ^Id_Allocator,
	viewport: Index_Viewport,
) -> bool {
	if layer_index_mark_existing(self, tile, state.bucket_instance_id) {
		return false
	}
	if previous, found := layer_index_position(self, tile); found {
		// The new bucket replaces this one, and may take its ids. Its
		// symbols stay indexed until the new ones have matched them.
		for symbol in self.tiles[previous].symbols {
			delete_key(&self.used, Layer_Index_Used{zoom = tile.overscaled_z, id = symbol.id})
		}
	}

	if len(state.cross_tile_ids) != len(bucket.symbol_instances) {
		resize(&state.cross_tile_ids, len(bucket.symbol_instances))
	}
	changed := false
	// The symbols still without an id, in the bucket's order.
	unmatched := make([dynamic]int, 0, len(bucket.symbol_instances), self.allocator)
	state.has_uninitialized_symbols = false
	if mln_engine.overscaled_tile_id_overscale_factor(tile) > 1 {
		projector, heights := index_viewport_open(viewport, bucket)
		for &symbol, i in bucket.symbol_instances {
			// An overscaled tile might be only partly in view: the symbols
			// out of view, where they stand, wait for a later viewport
			// refresh.
			if symbol_in_viewport(&projector, heights, &symbol) {
				append(&unmatched, i)
			} else {
				changed |= symbol_placement_state_set_cross_tile_id(state, i, 0)
				state.has_uninitialized_symbols = true
			}
		}
	} else {
		for i in 0 ..< len(bucket.symbol_instances) {
			append(&unmatched, i)
		}
	}
	changed |= layer_index_match_symbols(self, tile, bucket, state, unmatched, ids)
	if changed {
		state.cross_tile_ids_revision += 1
	}
	layer_index_store(self, tile, bucket, state)
	return true
}

// Brings the ids of `bucket`, indexed already for the overscaled `tile`, to the
// view, but not when this frame's `layer_index_add_bucket` did. Returns whether an
// id changed.
@(private)
layer_index_refresh_viewport :: proc(
	self: ^Layer_Index,
	tile: mln_engine.Overscaled_Tile_ID,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	ids: ^Id_Allocator,
	viewport: Index_Viewport,
) -> bool {
	if mln_engine.overscaled_tile_id_overscale_factor(tile) <= 1 && !state.has_uninitialized_symbols {
		return false
	}
	at := layer_index_position(self, tile) or_return
	index := &self.tiles[at]
	if index.bucket_instance_id != state.bucket_instance_id || index.viewport_current {
		return false
	}
	projector, heights := index_viewport_open(viewport, bucket)
	changed := layer_index_update_viewport(self, at, &projector, bucket, state, ids, heights)
	index.viewport_current = true
	return changed
}

// Brings the ids of `bucket`, indexed already as `self.tiles[at]`, whose
// tile is overscaled with symbols out of view, to the view: a symbol that
// left it gives up its id, and one that came into it takes one, as a
// new bucket's symbols do. The symbols that stayed in view keep theirs,
// so a label doesn't fade out and in while the view pans over it.
// Returns whether an id changed; the index stays as it is if none did.
@(private = "file")
layer_index_update_viewport :: proc(
	self: ^Layer_Index,
	at: int,
	projector: ^mln_engine.Tile_Projector,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	ids: ^Id_Allocator,
	heights: Symbol_Heights,
) -> bool {
	if len(state.cross_tile_ids) != len(bucket.symbol_instances) {
		resize(&state.cross_tile_ids, len(bucket.symbol_instances))
	}
	tile := self.tiles[at].tile
	// The symbols that came into view, in the bucket's order.
	entered := make([dynamic]int, self.allocator)
	left := false
	out_of_view := false
	for &symbol, i in bucket.symbol_instances {
		in_view := symbol_in_viewport(projector, heights, &symbol)
		out_of_view |= !in_view
		id := symbol_placement_state_cross_tile_id(state, i)
		if id != 0 && !in_view {
			delete_key(&self.used, Layer_Index_Used{zoom = tile.overscaled_z, id = id})
			symbol_placement_state_set_cross_tile_id(state, i, 0)
			left = true
		} else if id == 0 && in_view {
			append(&entered, i)
		}
	}
	state.has_uninitialized_symbols = out_of_view
	if !left && len(entered) == 0 {
		delete(entered)
		return false
	}
	// Every symbol that came into view takes an id, so the ids changed.
	layer_index_match_symbols(self, tile, bucket, state, entered, ids)
	state.cross_tile_ids_revision += 1
	tile_index_rebuild(&self.tiles[at], bucket, state)
	return true
}

// The ids the symbols of each zoom have, and the zoom of the tile that takes
// ids. Borrowed: valid during the match.
@(private = "file")
Match_Symbols_Env :: struct {
	used: ^map[Layer_Index_Used]struct{},
	z:    u8,
}

// Takes `id` at the tile's zoom if no symbol at it has the id yet, and returns
// whether it did.
@(private = "file")
match_symbols_claim :: proc(claim: ^Match_Symbols_Env, id: u32) -> bool {
	key := Layer_Index_Used {
		zoom = claim.z,
		id   = id,
	}
	if key in claim.used {
		return false
	}
	claim.used[key] = {}
	return true
}

// Gives the symbols `unmatched` of `bucket`, in `tile`, the ids of
// their matches in the tiles indexed, from the lowest zoom up, or new
// ones. Returns whether that changed an id. Takes ownership of `unmatched`.
@(private = "file")
layer_index_match_symbols :: proc(
	self: ^Layer_Index,
	tile: mln_engine.Overscaled_Tile_ID,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	unmatched: [dynamic]int,
	ids: ^Id_Allocator,
) -> bool {
	unmatched := unmatched
	defer delete(unmatched)
	changed := false
	for &index in self.tiles {
		if len(unmatched) == 0 {
			break
		}
		z := index.tile.overscaled_z
		related :=
			mln_engine.overscaled_tile_id_is_child_of(index.tile, tile) if z > tile.overscaled_z else index.tile == mln_engine.overscaled_tile_id_scaled_to(tile, z)
		if related && index.bucket_leader_id.text == bucket.bucket_leader_id.text {
			kept := 0
			for i in unmatched {
				if i >= len(bucket.symbol_instances) {
					continue
				}
				symbol := &bucket.symbol_instances[i]
				key := symbol_instance_pools_key(&bucket.symbol_instance_pools, symbol)
				claim := Match_Symbols_Env {
					used = &self.used,
					z    = tile.overscaled_z,
				}
				id := tile_index_find_match(&index, key, symbol.anchor.point, tile.canonical, &claim)
				if id != 0 {
					changed |= symbol_placement_state_set_cross_tile_id(state, i, id)
				} else {
					unmatched[kept] = i
					kept += 1
				}
			}
			resize(&unmatched, kept)
		}
	}

	for i in unmatched {
		id := id_allocator_allocate(ids)
		self.used[{zoom = tile.overscaled_z, id = id}] = {}
		changed |= symbol_placement_state_set_cross_tile_id(state, i, id)
	}
	return changed
}

// Indexes `bucket`'s symbols with ids for `tile`, in place of what was
// indexed for it.
@(private = "file")
layer_index_store :: proc(
	self: ^Layer_Index,
	tile: mln_engine.Overscaled_Tile_ID,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
) {
	index := tile_index_make(tile, bucket, state, self.allocator)
	at, found := layer_index_position(self, tile)
	if found {
		tile_index_destroy(&self.tiles[at])
		self.tiles[at] = index
	} else {
		// Few tiles are indexed per layer and each index is large: grow from 4
		// by doubling, where the first item of a `[dynamic]` makes room for 8.
		if len(self.tiles) == cap(self.tiles) {
			reserve(&self.tiles, max(4, 2 * cap(self.tiles)))
		}
		inject_at(&self.tiles, at, index)
	}
}

// Moves the index of the bucket `bucket_instance_id` at `tile`'s zoom
// and canonical tile, in another wrap, to `tile`, and returns where it
// is now; `ok` is false where there is none.
@(private = "file")
layer_index_rewrap :: proc(
	self: ^Layer_Index,
	tile: mln_engine.Overscaled_Tile_ID,
	bucket_instance_id: u32,
) -> (
	rewrapped: int,
	ok: bool,
) {
	from := -1
	for &index, i in self.tiles {
		if index.bucket_instance_id == bucket_instance_id &&
		   index.tile.overscaled_z == tile.overscaled_z &&
		   index.tile.canonical == tile.canonical {
			from = i
			break
		}
	}
	if from < 0 {
		return 0, false
	}
	index := self.tiles[from]
	ordered_remove(&self.tiles, from)
	index.tile = tile
	to, _ := layer_index_position(self, tile)
	inject_at(&self.tiles, to, index)
	return to, true
}

// Forgets the buckets not in `current`. Returns whether it forgot any.
@(private)
layer_index_remove_stale_buckets :: proc(self: ^Layer_Index, current: ^map[u32]struct{}) -> bool {
	before := len(self.tiles)
	kept := 0
	for i in 0 ..< before {
		index := &self.tiles[i]
		if index.bucket_instance_id in current {
			self.tiles[kept] = index^
			kept += 1
			continue
		}
		for symbol in index.symbols {
			delete_key(&self.used, Layer_Index_Used{zoom = index.tile.overscaled_z, id = symbol.id})
		}
		tile_index_destroy(index)
	}
	resize(&self.tiles, kept)
	return len(self.tiles) != before
}

// Whether `symbol`'s anchor, standing at `heights`, is in the viewport as
// `is_in_viewport` tells.
@(private = "file")
symbol_in_viewport :: proc(
	projector: ^mln_engine.Tile_Projector,
	heights: Symbol_Heights,
	symbol: ^Symbol_Instance,
) -> bool {
	heights := heights
	point := symbol.anchor.point
	return is_in_viewport(projector, point, symbol_heights_at(&heights, point, symbol.height_offset))
}

// Whether `point`, `elevation` meters above sea level, is in the viewport
// or within a viewport's width or height of it, which covers the area of
// the zoom below.
@(private = "file")
is_in_viewport :: proc(projector: ^mln_engine.Tile_Projector, point: [2]f32, elevation: f32) -> bool {
	EDGE :: f64(2.0)
	place := ([2]f64)(point)
	projected := mln_engine.tile_projector_project_as_drawn(projector, &place, f64(elevation))
	p := projected.point
	return(
		!mln_engine.tile_projector_is_behind_camera_or_horizon(projector, &projected) &&
		abs(p.x) < EDGE &&
		abs(p.y) < EDGE \
	)
}

// The cell, on the grid of tiles at zoom `grid_z`, of `anchor` in `tile`.
// The grid has 256 cells per tile side.
@(private = "file")
grid_cell :: proc(anchor: [2]f32, tile: mln_style.Canonical_Tile_ID, grid_z: u8) -> [2]i64 {
	extent := f64(mln_style.EXTENT)
	scale := 256.0 / extent * support.powi(f64(2.0), i32(grid_z) - i32(tile.z))
	place := [2]f64{f64(tile.x), f64(tile.y)} * extent + ([2]f64)(anchor)
	cell := linalg.floor(place * scale)
	return {support.saturating_cast(i64, cell.x), support.saturating_cast(i64, cell.y)}
}

// A bucket's symbols that have an id, in one tile.
//
// Free it with `tile_index_destroy`.
@(private = "file")
Tile_Index :: struct {
	tile:               mln_engine.Overscaled_Tile_ID,
	bucket_instance_id: u32,
	bucket_leader_id:   ^support.Shared_String, // Strong.
	// Whether the ids of an overscaled tile are those of this frame's view.
	viewport_current:   bool,
	// The keys of `symbols`, end to end, in one allocation rather than one
	// each.
	keys:               [dynamic]u8, // Owned.
	// Sorted by key, and in the bucket's order among equal keys.
	symbols:            [dynamic]Indexed_Symbol, // Owned.
}

@(private = "file")
Indexed_Symbol :: struct {
	// Where its key is in `keys`.
	key_start: u32,
	key_len:   u32,
	id:        u32, // Never 0.
	// Its cell on the tile's grid.
	cell:      [2]i64,
}

// The index of `bucket`'s symbols that have an id in `state`. Returns memory
// from `allocator`; free it with `tile_index_destroy`.
@(private = "file", require_results)
tile_index_make :: proc(
	tile: mln_engine.Overscaled_Tile_ID,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	allocator := context.allocator,
) -> Tile_Index {
	index := Tile_Index {
		tile               = tile,
		bucket_instance_id = state.bucket_instance_id,
		bucket_leader_id   = support.arc_clone(bucket.bucket_leader_id),
		viewport_current   = true,
		keys               = make([dynamic]u8, allocator),
		symbols            = make([dynamic]Indexed_Symbol, allocator),
	}
	tile_index_rebuild(&index, bucket, state)
	return index
}

// Indexes the symbols of `bucket`, the same as before, that have an id in
// `state`. It keeps the allocations, as symbols enter and leave the view.
@(private = "file")
tile_index_rebuild :: proc(self: ^Tile_Index, bucket: ^Symbol_Bucket, state: ^Symbol_Placement_State) {
	pools := &bucket.symbol_instance_pools
	clear(&self.keys)
	clear(&self.symbols)
	if cap(self.symbols) == 0 {
		key_bytes, count := 0, 0
		for &symbol, i in bucket.symbol_instances {
			if symbol_placement_state_cross_tile_id(state, i) != 0 {
				key_bytes += len(symbol_instance_pools_key(pools, &symbol))
				count += 1
			}
		}
		reserve(&self.keys, key_bytes)
		reserve(&self.symbols, count)
	}
	for &symbol, i in bucket.symbol_instances {
		id := symbol_placement_state_cross_tile_id(state, i)
		if id == 0 {
			continue
		}
		key := symbol_instance_pools_key(pools, &symbol)
		append(
			&self.symbols,
			Indexed_Symbol {
				key_start = u32(len(self.keys)),
				key_len = u32(len(key)),
				id = id,
				cell = grid_cell(symbol.anchor.point, self.tile.canonical, self.tile.canonical.z),
			},
		)
		append(&self.keys, ..key)
	}
	// A stable sort, so symbols with one key stay in the bucket's order.
	keys := self.keys[:]
	slice.sort_by_cmp_with_data(self.symbols[:], proc(a, b: Indexed_Symbol, data: rawptr) -> slice.Ordering {
			a, b := a, b
			keys := (^[]u8)(data)^
			return support.string_cmp(string(key_of(keys, &a)), string(key_of(keys, &b)))
		}, &keys)
}

@(private = "file")
tile_index_destroy :: proc(self: ^Tile_Index) {
	support.arc_release(self.bucket_leader_id)
	delete(self.keys)
	delete(self.symbols)
	self^ = {}
}

// The id of the first symbol here that matches a symbol with `key` at
// `anchor` in `tile` and that `claim` takes, which it does if no symbol at
// `tile`'s zoom has the id yet; 0 for none.
@(private = "file")
tile_index_find_match :: proc(
	self: ^Tile_Index,
	key: []u8,
	anchor: [2]f32,
	tile: mln_style.Canonical_Tile_ID,
	claim: ^Match_Symbols_Env,
) -> u32 {
	keys := self.keys[:]
	key_text := string(key)
	// The first symbol whose key is not before `key`.
	start, end := 0, len(self.symbols)
	for start < end {
		middle := start + (end - start) / 2
		if string(key_of(keys, &self.symbols[middle])) < key_text {
			start = middle + 1
		} else {
			end = middle
		}
	}
	// The first after it with another key.
	last := len(self.symbols)
	for low := start; low < last; {
		middle := low + (last - low) / 2
		if string(key_of(keys, &self.symbols[middle])) == key_text {
			low = middle + 1
		} else {
			last = middle
		}
	}
	candidates := self.symbols[start:last]
	if len(candidates) == 0 {
		return 0
	}
	// Match on the coarser tile's grid within one cell, so parent-after-child
	// matches symmetrically with child-after-parent.
	grid_z := min(self.tile.canonical.z, tile.z)
	shift := u32(self.tile.canonical.z - grid_z)
	cell := grid_cell(anchor, tile, grid_z)
	for &symbol in candidates {
		indexed := [2]i64{}
		if shift < 64 {
			indexed = {symbol.cell.x >> shift, symbol.cell.y >> shift}
		}
		if glam.i64_vec2_max_element(glam.i64_vec2_abs(indexed - cell)) <= 1 && match_symbols_claim(claim, symbol.id) {
			return symbol.id
		}
	}
	return 0
}

// The key of `symbol`, in its index's `keys`. Borrowed: valid until `keys`
// changes.
@(private = "file")
key_of :: proc(keys: []u8, symbol: ^Indexed_Symbol) -> []u8 {
	return keys[symbol.key_start:][:symbol.key_len]
}
