package mln_engine

import "core:slice"
import mln_style "mln:style"
import "mln:support"

// Single-pass tile cover planning: decides which canonical `Data_Tile_ID`s to
// retain (with monotonically merged necessity and load priority), which
// renderable tiles stand in for unready ideal tiles (per world copy), and
// which uncovered ideal regions occlude coarser ancestors.

// State of an existing cover tile observed in a single lookup during cover
// planning.
@(private)
Tile_Status :: struct {
	renderable:     bool,
	tried_optional: bool,
	loaded:         bool,
	// Which tiles may stand in while this tile is non-renderable.
	stand_in:       Stand_In,
}

// How strongly a tile should be kept and loaded after cover planning.
@(private)
Retained_Tile :: struct {
	necessity: Tile_Necessity,
	order:     Tile_Load_Order,
}

// Storage callbacks used by `plan_cover`.
//
// An implementation embeds it, sets its own vtable and finds itself with
// `container_of`.
@(private)
Cover_Storage :: struct {
	vtable: ^Cover_Storage_VTable,
}

// No slot may be nil.
@(private)
Cover_Storage_VTable :: struct {
	status:              proc(self: ^Cover_Storage, id: Data_Tile_ID) -> (status: Tile_Status, ok: bool),
	ensure:              proc(
		self: ^Cover_Storage,
		id: Data_Tile_ID,
		necessity: Tile_Necessity,
		order: Tile_Load_Order,
	) -> (
		status: Tile_Status,
		ok: bool,
	),
	for_each_renderable: proc(
		self: ^Cover_Storage,
		max_zoom: u8,
		f: support.Closure(proc(env: rawptr, id: Data_Tile_ID)),
	),
}

// Current status of `id` in the active cover (not ok if absent or cached).
// Refreshes a stale tile before reading its status.
@(private)
cover_storage_status :: proc(self: ^Cover_Storage, id: Data_Tile_ID) -> (status: Tile_Status, ok: bool) {
	return self.vtable.status(self, id)
}

// Ensures `id` is in the active cover (popping from cache or adding a new
// tile), applies non-downgrading necessity / priority / refresh hooks, and
// returns its resulting status (not ok if creation was declined).
@(private)
cover_storage_ensure :: proc(
	self: ^Cover_Storage,
	id: Data_Tile_ID,
	necessity: Tile_Necessity,
	order: Tile_Load_Order,
) -> (
	status: Tile_Status,
	ok: bool,
) {
	return self.vtable.ensure(self, id, necessity, order)
}

// Visits every currently renderable tile in the active cover with
// `canonical.z <= max_zoom`. `f` is a borrowed closure.
@(private)
cover_storage_for_each_renderable :: proc(
	self: ^Cover_Storage,
	max_zoom: u8,
	f: support.Closure(proc(env: rawptr, id: Data_Tile_ID)),
) {
	self.vtable.for_each_renderable(self, max_zoom, f)
}

// All inputs to `plan_cover`. Built on the stack; never stored.
@(private)
Cover_Request :: struct {
	// Ideal view cover tiles, ordered nearest-first (may span multiple wraps).
	ideal:                       []Overscaled_Tile_ID, // Borrowed: valid while the cover is planned.
	// Coarse prefetch tiles (pan-ahead + globe base level), load-only.
	coarse:                      []Data_Tile_ID, // Borrowed: valid while the cover is planned.
	// DEM reads, each served by a single tile covering the read.
	terrain_reads:               []Data_Tile_ID, // Borrowed: valid while the cover is planned.
	// Geometry reads for feature transforms, with the same fallback as rendered tiles.
	aux_reads:                   []Data_Tile_ID, // Borrowed: valid while the cover is planned.
	// Source's zoom range.
	zoom_range:                  mln_style.Range(u8),
	// Maximum overscale factor allowed for parent stand-ins.
	max_parent_overscale_factor: Maybe(u8),
	// Optional source bounds in canonical tile coordinates. May be nil.
	tile_range:                  ^Tile_Range, // Borrowed: valid while the cover is planned.
}

// Reusable scratch buffers and output of `plan_cover`.
//
// Make one with `cover_plan_default`; free it with `cover_plan_destroy`.
@(private)
Cover_Plan :: struct {
	// Index of each retained tile in `retained`, for O(1) monotonic merges.
	// Only this file reads it.
	retained_index:  map[Data_Tile_ID]int, // Owned.
	// Retained canonical tiles in deterministic first-retained order, with
	// their monotonically merged necessity and load priority.
	retained:        [dynamic]Cover_Plan_Retained, // Owned.
	// The response serving each terrain read. A missing read with no
	// eligible parent keeps its own response, which means flat ground.
	terrain:         map[Data_Tile_ID]Data_Tile_ID, // Owned.
	// Tiles to render, keyed by unwrapped position (first tile wins).
	rendered:        mln_style.Sorted_Map(Unwrapped_Tile_ID, Data_Tile_ID), // Owned.
	// Sorted, deduplicated ideal regions whose ancestor search came up empty.
	occluders:       [dynamic]Unwrapped_Tile_ID, // Owned.
	// Next ideal-band rank available for post-plan fade holds.
	next_ideal_rank: int,
}

// A retained tile's id and its entry.
@(private)
Cover_Plan_Retained :: struct {
	id:   Data_Tile_ID,
	tile: Retained_Tile,
}

// An empty plan. Returns memory from `allocator`; free it with
// `cover_plan_destroy`.
@(private, require_results)
cover_plan_default :: proc(allocator := context.allocator) -> Cover_Plan {
	return {
		retained_index = make(map[Data_Tile_ID]int, allocator),
		retained = make([dynamic]Cover_Plan_Retained, allocator),
		terrain = make(map[Data_Tile_ID]Data_Tile_ID, allocator),
		rendered = mln_style.sorted_map_make(
			Unwrapped_Tile_ID,
			Data_Tile_ID,
			nil,
			nil,
			unwrapped_tile_id_cmp,
			allocator,
		),
		occluders = make([dynamic]Unwrapped_Tile_ID, allocator),
	}
}

@(private)
cover_plan_destroy :: proc(self: ^Cover_Plan) {
	delete(self.retained_index)
	delete(self.retained)
	delete(self.terrain)
	mln_style.sorted_map_destroy(&self.rendered)
	delete(self.occluders)
	self^ = {}
}

// Empties the plan, keeping its memory.
@(private = "file")
cover_plan_clear :: proc(self: ^Cover_Plan) {
	clear(&self.retained_index)
	clear(&self.retained)
	clear(&self.terrain)
	mln_style.sorted_map_clear(&self.rendered)
	clear(&self.occluders)
	self.next_ideal_rank = 0
}

// Whether `id` is retained in this plan.
@(private, require_results)
cover_plan_is_retained :: proc(self: ^Cover_Plan, id: Data_Tile_ID) -> bool {
	return id in self.retained_index
}

when ODIN_TEST {
	// Looks up the retained entry for `id`, or nil. Borrowed: valid until the
	// plan changes.
	@(private, require_results)
	cover_plan_get_retained :: proc(self: ^Cover_Plan, id: Data_Tile_ID) -> ^Retained_Tile {
		index, found := self.retained_index[id]
		if !found || index >= len(self.retained) {
			return nil
		}
		return &self.retained[index].tile
	}
}

// Retains `id` with monotonic merging: `.Required` upgrades `.Optional`,
// and a lower `Tile_Load_Order` (higher priority) wins. Returns whether `id`
// was newly inserted.
@(private)
cover_plan_retain :: proc(
	self: ^Cover_Plan,
	id: Data_Tile_ID,
	necessity: Tile_Necessity,
	order: Tile_Load_Order,
) -> bool {
	_, index, vacant, _ := map_entry(&self.retained_index, id)
	if !vacant {
		if index^ < len(self.retained) {
			entry := &self.retained[index^].tile
			if necessity == .Required {
				entry.necessity = .Required
			}
			if order < entry.order {
				entry.order = order
			}
		}
		return false
	}
	index^ = len(self.retained)
	append(&self.retained, Cover_Plan_Retained{id, {necessity, order}})
	return true
}

// Returns the merged load order `id` would have if retained now.
@(private)
cover_plan_merged_order :: proc(self: ^Cover_Plan, id: Data_Tile_ID, order: Tile_Load_Order) -> Tile_Load_Order {
	index, found := self.retained_index[id]
	if !found || index >= len(self.retained) {
		return order
	}
	return min(self.retained[index].tile.order, order)
}

// Retains a post-plan fallback tile (held for symbol fade-out or raster
// tile fade) as `.Optional` at the tail of the ideal load band.
@(private)
cover_plan_retain_optional_tail :: proc(self: ^Cover_Plan, id: Data_Tile_ID) {
	order := tile_load_order_ideal(self.next_ideal_rank)
	if cover_plan_retain(self, id, .Optional, order) {
		self.next_ideal_rank += 1
	}
}

@(private = "file")
is_renderable :: proc(storage: ^Cover_Storage, id: Data_Tile_ID) -> bool {
	status, ok := cover_storage_status(storage, id)
	return ok && status.renderable
}

// Renders `key` at `id`, unless a tile is there already.
@(private = "file")
render_first :: proc(plan: ^Cover_Plan, id: Unwrapped_Tile_ID, key: Data_Tile_ID) {
	mln_style.entry_or_insert(mln_style.sorted_map_entry(&plan.rendered, id), key)
}

@(private = "file")
next_order :: proc(render: bool, rank: int) -> Tile_Load_Order {
	return tile_load_order_ideal(rank) if render else tile_load_order_coarse(rank)
}

@(private = "file")
retain_in_band :: proc(plan: ^Cover_Plan, id: Data_Tile_ID, necessity: Tile_Necessity, render: bool, rank: ^int) {
	if cover_plan_retain(plan, id, necessity, next_order(render, rank^)) {
		rank^ += 1
	}
}

// `tile_range` may be nil.
@(private = "file")
ensure_tile :: proc(
	storage: ^Cover_Storage,
	id: Data_Tile_ID,
	necessity: Tile_Necessity,
	order: Tile_Load_Order,
	tile_range: ^Tile_Range,
	plan: ^Cover_Plan,
) -> (
	status: Tile_Status,
	ok: bool,
) {
	if tile_range != nil && !tile_range_contains(tile_range, id.canonical) {
		cover_storage_status(storage, id) or_return
	}
	return cover_storage_ensure(storage, id, necessity, cover_plan_merged_order(plan, id, order))
}

// Checks whether renderable direct children (or an overzoomed child) already
// cover `ideal_data_tile_id`.
@(private = "file")
probe_children :: proc(
	storage: ^Cover_Storage,
	ideal_data_tile_id: Data_Tile_ID,
	ideal_render_tile_id: Unwrapped_Tile_ID,
	wrap: i16,
	zoom_range_max: u8,
	stand_in: Stand_In,
	render: bool,
	plan: ^Cover_Plan,
	rank: ^int,
) -> (
	fully_covered: bool,
	found_any_child: bool,
) {
	if _, missing := stand_in.(Stand_In_Missing); missing {
		return false, false
	}
	child_z := i32(ideal_data_tile_id.overscaled_z) + 1
	if child_z > i32(zoom_range_max) {
		child_z_u8, fits := support.try_int_cast(u8, child_z)
		if !fits {
			return false, false
		}
		child_data_tile_id := data_tile_id_scaled_to(ideal_data_tile_id, child_z_u8)
		if is_renderable(storage, child_data_tile_id) {
			retain_in_band(plan, child_data_tile_id, .Optional, render, rank)
			if render {
				render_first(plan, ideal_render_tile_id, child_data_tile_id)
			}
			return true, true
		}
		return false, false
	}

	child_z_u8 := u8(child_z)
	covered := true
	found_any := false
	// Not `mln_style`'s children of a canonical tile, which asserts that a zoom
	// is at most 32: the world copy's children are the same tiles.
	for child_render_tile_id in unwrapped_tile_id_children(ideal_render_tile_id) {
		child_tile_id := child_render_tile_id.canonical
		child_data_tile_id := data_tile_id_make(child_z_u8, child_tile_id)
		if is_renderable(storage, child_data_tile_id) {
			retain_in_band(plan, child_data_tile_id, .Optional, render, rank)
			if render {
				render_first(plan, {wrap, child_tile_id}, child_data_tile_id)
			}
			found_any = true
		} else {
			covered = false
		}
	}
	return covered, found_any
}

// Walks ancestors of `ideal_data_tile_id` down to the allowed stand-in zoom.
// Returns the first renderable ancestor.
@(private = "file")
ascend_parents :: proc(
	storage: ^Cover_Storage,
	ideal_data_tile_id: Data_Tile_ID,
	ideal_status: Tile_Status,
	request: ^Cover_Request,
	render: bool,
	plan: ^Cover_Plan,
	rank: ^int,
) -> (
	parent: Data_Tile_ID,
	ok: bool,
) {
	parent_has_tried_optional := ideal_status.tried_optional
	parent_is_loaded := ideal_status.loaded
	parents := stand_in_parent_zooms(
		ideal_status.stand_in,
		ideal_data_tile_id.overscaled_z,
		request.zoom_range.min,
		request.max_parent_overscale_factor,
	)
	for z in stand_in_parent_zooms_next(&parents) {
		parent_data_tile_id := data_tile_id_scaled_to(ideal_data_tile_id, z)
		necessity: Tile_Necessity = .Required if parent_is_loaded else .Optional
		parent_status: Tile_Status
		has_status: bool
		if parent_has_tried_optional || parent_is_loaded {
			order := next_order(render, rank^)
			parent_status, has_status = ensure_tile(
				storage,
				parent_data_tile_id,
				necessity,
				order,
				request.tile_range,
				plan,
			)
		} else {
			parent_status, has_status = cover_storage_status(storage, parent_data_tile_id)
		}

		if !has_status {
			continue
		}
		retain_in_band(plan, parent_data_tile_id, necessity, render, rank)

		// Adopt an existing parent's cache probe so a ready grandparent in
		// cache can stand in, but only escalate to network (`.Required`)
		// once every finer tile down to this parent finished without data.
		parent_has_tried_optional = parent_status.tried_optional
		parent_is_loaded &= parent_status.loaded

		if parent_status.renderable {
			return parent_data_tile_id, true
		}
	}

	return {}, false
}

// A target's tile, and the world copy it renders in: an element of
// `plan_targets`' `targets`.
@(private = "file")
Plan_Targets_Target :: struct {
	id:   Data_Tile_ID,
	wrap: i16,
}

@(private = "file")
plan_targets :: proc(
	storage: ^Cover_Storage,
	targets: []Plan_Targets_Target,
	request: ^Cover_Request,
	render: bool,
	plan: ^Cover_Plan,
	rank: ^int,
) {
	zoom_range := request.zoom_range

	for target in targets {
		ideal_data_tile_id, wrap := target.id, target.wrap
		if render {
			// Auxiliary reads can break these: their source's TileJSON can have
			// a `minzoom` over its `maxzoom`, or change its zoom range after
			// they were collected.
			assert(ideal_data_tile_id.canonical.z >= zoom_range.min)
			assert(ideal_data_tile_id.canonical.z <= zoom_range.max)
		}
		assert(ideal_data_tile_id.overscaled_z >= ideal_data_tile_id.canonical.z)

		ideal_render_tile_id := Unwrapped_Tile_ID{wrap, ideal_data_tile_id.canonical}
		order := next_order(render, rank^)
		ideal_status := ensure_tile(
			storage,
			ideal_data_tile_id,
			.Required,
			order,
			request.tile_range,
			plan,
		) or_continue

		retain_in_band(plan, ideal_data_tile_id, .Required, render, rank)
		if ideal_status.renderable {
			if render {
				render_first(plan, ideal_render_tile_id, ideal_data_tile_id)
			}
			continue
		}

		covered, child_found := probe_children(
			storage,
			ideal_data_tile_id,
			ideal_render_tile_id,
			wrap,
			zoom_range.max,
			ideal_status.stand_in,
			render,
			plan,
			rank,
		)
		if covered {
			continue
		}

		if parent, ok := ascend_parents(storage, ideal_data_tile_id, ideal_status, request, render, plan, rank); ok {
			if render {
				render_first(plan, {wrap, parent.canonical}, parent)
			}
			continue
		}
		_, is_missing := ideal_status.stand_in.(Stand_In_Missing)
		if render && !child_found && !is_missing {
			Captures :: struct {
				ideal_data_tile_id: Data_Tile_ID,
				wrap:               i16,
				plan:               ^Cover_Plan,
				rank:               ^int,
			}
			captures := Captures{ideal_data_tile_id, wrap, plan, rank}
			visit := proc(env: rawptr, prefetched_id: Data_Tile_ID) {
				captured := (^Captures)(env)
				if data_tile_id_is_child_of(prefetched_id, captured.ideal_data_tile_id) {
					retain_in_band(captured.plan, prefetched_id, .Optional, true, captured.rank)
					render_first(captured.plan, {captured.wrap, prefetched_id.canonical}, prefetched_id)
				}
			}
			cover_storage_for_each_renderable(storage, zoom_range.max, {call = visit, env = &captures})
		}
		if render {
			append(&plan.occluders, ideal_render_tile_id)
		}
	}
}

// Plans cover retention, renderable stand-ins, and occluders for coarse
// prefetch, terrain reads, and ideal tiles in a single pass with shared
// scratch buffers.
@(private)
plan_cover :: proc(storage: ^Cover_Storage, request: ^Cover_Request, plan: ^Cover_Plan) {
	cover_plan_clear(plan)
	coarse_rank := 0
	ideal_rank := 0

	for id in request.coarse {
		assert(id.canonical.z >= request.zoom_range.min)
		// `id.canonical.z` can be over `zoom_range.max`: the globe's base level
		// is, for a source whose TileJSON has a `minzoom` over its `maxzoom`.
		assert(id.overscaled_z >= id.canonical.z)

		order := tile_load_order_coarse(coarse_rank)
		_, ensured := ensure_tile(storage, id, .Required, order, request.tile_range, plan)
		if ensured && cover_plan_retain(plan, id, .Required, order) {
			coarse_rank += 1
		}
	}

	// A terrain mesh samples one texture. Even a full set of children
	// cannot serve that read.
	for id in request.terrain_reads {
		order := tile_load_order_coarse(coarse_rank)
		status := ensure_tile(storage, id, .Required, order, request.tile_range, plan) or_continue
		retain_in_band(plan, id, .Required, false, &coarse_rank)
		selected, found := id, status.renderable
		if !found {
			selected, found = ascend_parents(storage, id, status, request, false, plan, &coarse_rank)
		}
		if found {
			plan.terrain[id] = selected
		} else if _, missing := status.stand_in.(Stand_In_Missing); missing {
			plan.terrain[id] = id
		}
	}

	if len(request.aux_reads) > 0 {
		targets := make([]Plan_Targets_Target, len(request.aux_reads), context.temp_allocator)
		for id, i in request.aux_reads {
			targets[i] = {id, 0}
		}
		plan_targets(storage, targets, request, false, plan, &coarse_rank)
	}

	if len(request.ideal) > 0 {
		targets := make([]Plan_Targets_Target, len(request.ideal), context.temp_allocator)
		for id, i in request.ideal {
			targets[i] = {overscaled_tile_id_data_id(id), id.wrap}
		}
		plan_targets(storage, targets, request, true, plan, &ideal_rank)
	}

	support.sort_unstable_by_cmp(plan.occluders[:], unwrapped_tile_id_cmp)
	resize(&plan.occluders, len(slice.unique(plan.occluders[:])))
	plan.next_ideal_rank = ideal_rank
}
