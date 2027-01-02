package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Pyramid cover planning and fade helpers for `Source_Tiles`.

// What a cover update builds and drops by its end, which the next update
// fills again rather than allocating anew.
//
// Make it with `cover_scratch_default`, and free it with
// `cover_scratch_destroy`.
@(private)
Cover_Scratch :: struct {
	// Reusable planning buffers and output of `plan_cover`.
	plan:                Cover_Plan, // Owned.
	// What the update before rendered.
	previously_rendered: mln_style.Sorted_Map(Unwrapped_Tile_ID, Rendered), // Owned.
	// Previous-frame entries relocated to another wrap on the globe in the
	// current planning pass.
	relocated_prev:      map[Unwrapped_Tile_ID]struct{}, // Owned.
	// Canonical tiles newly added during `plan_cover` that already received
	// `tile_update_set_style` inline, so finalization does not lay them out a second
	// time.
	newly_added:         map[Data_Tile_ID]struct{}, // Owned.
	// Snapshot of entries left behind from `previously_rendered` for fade-out holds.
	previously:          [dynamic]Cover_Scratch_Previously, // Owned.
	// Snapshot of currently rendered entries during `fade_tiles`.
	fade_rendered:       [dynamic]Cover_Scratch_Fade_Rendered, // Owned.
	// Snapshot of previously rendered entries during `fade_tiles`.
	fade_previously:     [dynamic]Cover_Scratch_Fade_Previously, // Owned.
	// Scratch renderables list for `update_tile_masks`.
	mask_renderables:    [dynamic]Cover_Scratch_Mask_Renderable, // Owned.
	// Scratch occluders list for `update_tile_masks`.
	mask_occluders:      [dynamic]Unwrapped_Tile_ID, // Owned.
	// Scratch output masks for `update_tile_masks`.
	mask_results:        [dynamic]Tile_Mask, // Owned, with the masks.
	wanted:              Wanted_Tiles, // Owned.
	// The cover's tiles the plan didn't retain.
	stale:               [dynamic]Data_Tile_ID, // Owned.
}

// An entry's id, its tile, and its `Rendered.held_since`.
@(private)
Cover_Scratch_Previously :: struct {
	id:         Unwrapped_Tile_ID,
	key:        Data_Tile_ID,
	held_since: Maybe(u64),
}

// An entry's id, its tile, its `Rendered.shown_since` and its `Rendered.fade`.
@(private)
Cover_Scratch_Fade_Rendered :: struct {
	id:          Unwrapped_Tile_ID,
	key:         Data_Tile_ID,
	shown_since: Maybe(time.Tick),
	fade:        Maybe(Source_Tiles_Tile_Fade),
}

// An entry's id, its tile and its `Rendered.shown_since`.
@(private)
Cover_Scratch_Fade_Previously :: struct {
	id:          Unwrapped_Tile_ID,
	key:         Data_Tile_ID,
	shown_since: Maybe(time.Tick),
}

// An entry's id, and whether it needs a mask: an element of `update_tile_masks`'
// `renderables`.
@(private)
Cover_Scratch_Mask_Renderable :: struct {
	id:         Unwrapped_Tile_ID,
	needs_mask: bool,
}

// Returns memory from `allocator`; free it with `cover_scratch_destroy`.
@(private, require_results)
cover_scratch_default :: proc(allocator := context.allocator) -> Cover_Scratch {
	return {
		plan = cover_plan_default(allocator),
		previously_rendered = source_tiles_rendered_default(allocator),
		relocated_prev = make(map[Unwrapped_Tile_ID]struct{}, allocator),
		newly_added = make(map[Data_Tile_ID]struct{}, allocator),
		previously = make([dynamic]Cover_Scratch_Previously, allocator),
		fade_rendered = make([dynamic]Cover_Scratch_Fade_Rendered, allocator),
		fade_previously = make([dynamic]Cover_Scratch_Fade_Previously, allocator),
		mask_renderables = make([dynamic]Cover_Scratch_Mask_Renderable, allocator),
		mask_occluders = make([dynamic]Unwrapped_Tile_ID, allocator),
		mask_results = make([dynamic]Tile_Mask, allocator),
		wanted = make(Wanted_Tiles, allocator),
		stale = make([dynamic]Data_Tile_ID, allocator),
	}
}

@(private)
cover_scratch_destroy :: proc(self: ^Cover_Scratch) {
	cover_plan_destroy(&self.plan)
	mln_style.sorted_map_destroy(&self.previously_rendered)
	delete(self.relocated_prev)
	delete(self.newly_added)
	delete(self.previously)
	delete(self.fade_rendered)
	delete(self.fade_previously)
	delete(self.mask_renderables)
	delete(self.mask_occluders)
	support.destroy_list(&self.mask_results, tile_mask_destroy)
	wanted_tiles_destroy(&self.wanted)
	delete(self.stale)
	self^ = {}
}

// Whether every tile of the source's minimum zoom is kept loaded: on the
// globe, for a source whose first level is a few tiles, while the planet is
// small enough in the view that it soon turns to its far side, and while the
// search for a loaded parent reaches that level from the tiles of the view.
@(private)
keeps_globe_base_level :: proc(
	parameters: ^Tile_Parameters,
	zoom_range: mln_style.Range(u8),
	tile_zoom: i32,
	max_parent_overscale_factor: Maybe(u8),
) -> bool {
	state := parameters.view
	if !view_is_globe(state) || zoom_range.min > GLOBE_BASE_LEVEL_MAX_ZOOM {
		return false
	}
	if factor, ok := max_parent_overscale_factor.?; ok && tile_zoom - i32(zoom_range.min) > i32(factor) {
		return false
	}
	size := view_size(state)
	radius := view_globe_radius(state)
	return radius <= GLOBE_BASE_LEVEL_MAX_RADIUS * f64(max(size.width, size.height))
}

// The tiles a view wants: its ideal, prefetched, and terrain-read tiles. Free it
// with `wanted_tiles_destroy`; `cover_scratch_default` makes the one an update
// fills.
@(private)
Wanted_Tiles :: distinct map[Data_Tile_ID]struct{} // Owned.

@(private)
wanted_tiles_destroy :: proc(self: ^Wanted_Tiles) {
	delete(self^)
	self^ = {}
}

// Makes `ids` the wanted tiles.
@(private)
wanted_tiles_set :: proc(self: ^Wanted_Tiles, ids: []Data_Tile_ID) {
	clear(self)
	for id in ids {
		self^[id] = {}
	}
}

// Whether `id` is a direct wanted target of the current cover update.
@(private)
wanted_tiles_contains :: proc(self: ^Wanted_Tiles, id: Data_Tile_ID) -> bool {
	return id in self^
}

// Whether `id` is a wanted tile or next to one at its zoom level. A view
// that turns or swings back and forth shows such tiles at its edges for
// moments at a time.
@(private)
wanted_tiles_is_near :: proc(self: ^Wanted_Tiles, id: Data_Tile_ID) -> bool {
	// A source's zoom can be past what an `i64` counts, so the shift is masked.
	// The neighbours are literals, as `canonical_tile_id_make` asserts a zoom
	// of at most 32.
	z := id.canonical.z
	tiles := i64(1) << (z & 63)
	x, y := i64(id.canonical.x), i64(id.canonical.y)
	for ny in y - 1 ..= y + 1 {
		if ny < 0 || ny >= tiles {
			continue
		}
		for column in x - 1 ..= x + 1 {
			nx := u32(support.rem_euclid(column, tiles))
			if data_tile_id_make(id.overscaled_z, {z = z, x = nx, y = u32(ny)}) in self^ {
				return true
			}
		}
	}
	return false
}

// The ideal and prefetched tile covers and source-bounds range computed for
// one cover update. Free it with `desired_covers_destroy`.
@(private)
Desired_Covers :: struct {
	ideal:      []Overscaled_Tile_ID, // Owned.
	coarse:     []Data_Tile_ID, // Owned.
	tile_range: Maybe(Tile_Range),
	allocator:  runtime.Allocator, // the covers'
}

@(private)
desired_covers_destroy :: proc(self: ^Desired_Covers) {
	delete(self.ideal, self.allocator)
	delete(self.coarse, self.allocator)
	self^ = {}
}

// Whether the plan draws `id` for the sun alone: `extra` holds the ideal tiles
// that only the sun sees, sorted. A stand-in is as visible as the region it
// covers, so one shared with a tile of the camera's is the camera's too.
@(private, require_results)
desired_covers_shadow_only :: proc(self: ^Desired_Covers, id: Unwrapped_Tile_ID, extra: []Unwrapped_Tile_ID) -> bool {
	holds :: proc(extra: []Unwrapped_Tile_ID, id: Unwrapped_Tile_ID) -> bool {
		_, found := slice.binary_search_by(extra, id, unwrapped_tile_id_cmp)
		return found
	}
	if holds(extra, id) {
		return true
	}
	for tile in extra {
		if unwrapped_tile_id_is_child_of(id, tile) {
			return true
		}
		if unwrapped_tile_id_is_child_of(tile, id) {
			for ideal in self.ideal {
				region := overscaled_tile_id_to_unwrapped(ideal)
				if unwrapped_tile_id_is_child_of(region, id) && !holds(extra, region) {
					return false
				}
			}
			return true
		}
	}
	return false
}

// Refreshes an active cover tile if its recorded `source_version` lags behind
// its origin, applying `.Optional` necessity first when `id` is not a direct
// target of the current cover update.
@(private)
refresh_if_stale_fallback :: proc(
	source: ^Source_Tiles,
	id: Data_Tile_ID,
	wanted: ^Wanted_Tiles,
	ctx: ^Store_Context,
) {
	if source.info.origin == nil {
		return
	}
	version := erased_origin_source_version(source.info.origin)
	slot, found := mln_style.sorted_map_get(&source.tiles, id)
	if !found || place_is_cached(slot.place) || slot.tile.load.source_version == version {
		return
	}
	if tile, ok := source_tiles_begin_update(source, id, ctx); ok {
		if !wanted_tiles_contains(wanted, id) {
			tile_update_set_necessity(&tile, .Optional)
		}
		tile_update_refresh_if_stale(&tile)
		source_tiles_end_update(source, &tile)
	}
}

// `Cover_Storage` adapter over `Source_Tiles` for `plan_cover`, which takes
// `&storage.cover_storage`. Built on the stack by `cover_tile_storage_make`;
// never stored.
@(private)
Cover_Tile_Storage :: struct {
	cover_storage: Cover_Storage,
	source:        ^Source_Tiles, // Borrowed: valid while the cover is planned.
	ctx:           ^Store_Context, // Borrowed: valid while the cover is planned.
	style:         ^Source_Style, // Borrowed: valid while the cover is planned.
	parameters:    ^Tile_Parameters, // Borrowed: valid while the cover is planned.
	wanted:        ^Wanted_Tiles, // Borrowed: valid while the cover is planned.
	newly_added:   ^map[Data_Tile_ID]struct{}, // Borrowed: valid while the cover is planned.
}

@(private = "file", rodata)
cover_tile_storage_vtable := Cover_Storage_VTable {
	status              = cover_tile_storage_status,
	ensure              = cover_tile_storage_ensure,
	for_each_renderable = cover_tile_storage_for_each_renderable,
}

@(private, require_results)
cover_tile_storage_make :: proc(
	source: ^Source_Tiles,
	ctx: ^Store_Context,
	style: ^Source_Style,
	parameters: ^Tile_Parameters,
	wanted: ^Wanted_Tiles,
	newly_added: ^map[Data_Tile_ID]struct{},
) -> Cover_Tile_Storage {
	return {
		cover_storage = {vtable = &cover_tile_storage_vtable},
		source = source,
		ctx = ctx,
		style = style,
		parameters = parameters,
		wanted = wanted,
		newly_added = newly_added,
	}
}

@(private = "file")
cover_tile_storage_read_status :: proc(
	self: ^Cover_Tile_Storage,
	id: Data_Tile_ID,
) -> (
	status: Tile_Status,
	ok: bool,
) {
	slot := mln_style.sorted_map_get(&self.source.tiles, id) or_return
	if place_is_cached(slot.place) {
		return
	}
	status = {
		renderable     = tile_is_renderable(&slot.tile),
		tried_optional = slot.tile.load.tried_optional,
		loaded         = tile_is_complete(&slot.tile),
		stand_in       = slot.tile.load.stand_in,
	}
	return status, true
}

@(private = "file")
cover_tile_storage_status :: proc(self: ^Cover_Storage, id: Data_Tile_ID) -> (status: Tile_Status, ok: bool) {
	storage := container_of(self, Cover_Tile_Storage, "cover_storage")
	refresh_if_stale_fallback(storage.source, id, storage.wanted, storage.ctx)
	return cover_tile_storage_read_status(storage, id)
}

@(private = "file")
cover_tile_storage_ensure :: proc(
	self: ^Cover_Storage,
	id: Data_Tile_ID,
	necessity: Tile_Necessity,
	order: Tile_Load_Order,
) -> (
	status: Tile_Status,
	ok: bool,
) {
	storage := container_of(self, Cover_Tile_Storage, "cover_storage")
	source, parameters := storage.source, storage.parameters
	newly_added := false
	if !source_tiles_is_in_cover(source, id) && !source_tiles_cache_pop(source, id, storage.ctx) {
		params := Layout_Params {
			mode                    = parameters.mode,
			pixel_ratio             = parameters.pixel_ratio,
			subdivision_granularity = parameters.subdivision_granularity,
			first_load              = true,
		}
		source_tiles_add_tile(source, id, params, storage.ctx) or_return
		newly_added = true
		storage.newly_added[id] = {}
	}
	if slot, found := mln_style.sorted_map_get(&source.tiles, id); found {
		source_tiles_slot_set_place(slot, Place_Cover{order = order})
	}
	has_origin := source.info.origin != nil
	version := erased_origin_source_version(source.info.origin) if has_origin else 0
	if tile, begun := source_tiles_begin_update(source, id, storage.ctx); begun {
		if newly_added {
			tile_update_set_style(&tile, storage.style, parameters.pixel_ratio, parameters.subdivision_granularity)
		}
		stale := has_origin && tile.tile.load.source_version != version
		if tile.tile.load.necessity == nil ||
		   necessity == .Required ||
		   (stale && !wanted_tiles_contains(storage.wanted, id)) {
			tile_update_set_necessity(&tile, necessity)
		}
		tile_update_refresh_if_stale(&tile)
		source_tiles_end_update(source, &tile)
	}
	return cover_tile_storage_read_status(storage, id)
}

@(private = "file")
cover_tile_storage_for_each_renderable :: proc(
	self: ^Cover_Storage,
	max_zoom: u8,
	f: support.Closure(proc(env: rawptr, id: Data_Tile_ID)),
) {
	storage := container_of(self, Cover_Tile_Storage, "cover_storage")
	source := storage.source
	if source.info.origin != nil {
		version := erased_origin_source_version(source.info.origin)
		stale := make([dynamic]Data_Tile_ID, context.temp_allocator)
		cover := source_tiles_cover(source)
		for tile in source_tiles_cover_next(&cover) {
			if tile.id.canonical.z <= max_zoom && tile.load.source_version != version {
				append(&stale, tile.id)
			}
		}
		for id in stale {
			refresh_if_stale_fallback(source, id, storage.wanted, storage.ctx)
		}
	}
	cover := source_tiles_cover(source)
	for tile in source_tiles_cover_next(&cover) {
		if tile_is_renderable(tile) && tile.id.canonical.z <= max_zoom {
			f.call(f.env, tile.id)
		}
	}
}

// Fades the rendered tiles that started rendering less than `duration` before
// `now_` in, each from the nearest loaded parent it started from, which stays
// loaded for it, or from nothing. A tile rendered before that one of them now
// covers stays rendered, fading out to it, while it fades in.
@(private)
fade_tiles :: proc(
	source: ^Source_Tiles,
	now_: time.Tick,
	duration: time.Duration,
	scratch: ^Cover_Scratch,
	ctx: ^Store_Context,
) {
	clear(&scratch.fade_rendered)
	rendered := mln_style.sorted_map_iter(&source.rendered)
	for id, entry in mln_style.sorted_map_iter_next(&rendered) {
		append(&scratch.fade_rendered, Cover_Scratch_Fade_Rendered{id, entry.key, entry.shown_since, entry.fade})
	}
	for shown in scratch.fade_rendered {
		id, key := shown.id, shown.key
		fade: Maybe(Source_Tiles_Tile_Fade)
		if since, ok := shown.shown_since.?; ok {
			// 0 for a time after `now`.
			elapsed := time.Duration(max(intrinsics.saturating_sub(now_._nsec, since._nsec), 0))
			if elapsed < duration {
				parent: Maybe(Data_Tile_ID)
				if started, has_started := shown.fade.?; has_started {
					started_from, has_parent := started.parent.?
					if has_parent && keep_parent(source, started_from, &scratch.plan, &scratch.wanted, ctx) {
						parent = started_from
					}
				} else {
					parent = keep_loaded_parent(source, key, &scratch.plan, &scratch.wanted, ctx)
				}
				fade = Source_Tiles_Tile_Fade {
					parent  = parent,
					elapsed = elapsed,
					fade_in = true,
				}
			}
		}
		if entry, found := mln_style.sorted_map_get(&source.rendered, id); found {
			entry.fade = fade
		}
	}

	clear(&scratch.fade_previously)
	previously_rendered := mln_style.sorted_map_iter(&scratch.previously_rendered)
	for id, entry in mln_style.sorted_map_iter_next(&previously_rendered) {
		append(&scratch.fade_previously, Cover_Scratch_Fade_Previously{id, entry.key, entry.shown_since})
	}
	for left in scratch.fade_previously {
		id, key, shown_since := left.id, left.key, left.shown_since
		if mln_style.sorted_map_contains_key(&source.rendered, id) || id in scratch.relocated_prev {
			continue
		}
		refresh_if_stale_fallback(source, key, &scratch.wanted, ctx)
		if !source_tiles_is_renderable(source, key) {
			continue
		}
		parent, above, covered := rendered_above(source, id)
		if !covered || !above.fade_in {
			continue
		}
		// Optional, so that it requests nothing.
		cover_plan_retain_optional_tail(&scratch.plan, key)
		entry := rendered_ideal(key)
		entry.shown_since = shown_since
		entry.fade = Source_Tiles_Tile_Fade {
			parent  = parent,
			elapsed = above.elapsed,
		}
		source_tiles_insert_rendered(source, id, entry)
	}
}

// The nearest loaded tile above `key`, which stays in the cover for this
// update (`keep_parent`).
@(private = "file")
keep_loaded_parent :: proc(
	source: ^Source_Tiles,
	key: Data_Tile_ID,
	plan: ^Cover_Plan,
	wanted: ^Wanted_Tiles,
	ctx: ^Store_Context,
) -> Maybe(Data_Tile_ID) {
	for z := int(key.overscaled_z) - 1; z >= 0; z -= 1 {
		parent := data_tile_id_scaled_to(key, u8(z))
		if keep_parent(source, parent, plan, wanted, ctx) {
			return parent
		}
	}
	return nil
}

// Keeps `parent`, a tile that another fades with, in the cover for this
// update, from the cache if need be; whether it can, loaded.
@(private = "file")
keep_parent :: proc(
	source: ^Source_Tiles,
	parent: Data_Tile_ID,
	plan: ^Cover_Plan,
	wanted: ^Wanted_Tiles,
	ctx: ^Store_Context,
) -> bool {
	in_cover := source_tiles_is_in_cover(source, parent)
	if !source_tiles_is_renderable(source, parent) || (!in_cover && !source_tiles_cache_pop(source, parent, ctx)) {
		return false
	}
	refresh_if_stale_fallback(source, parent, wanted, ctx)
	if !source_tiles_is_renderable(source, parent) {
		return false
	}
	// Optional, so that it requests nothing.
	cover_plan_retain_optional_tail(plan, parent)
	return true
}

// The nearest tile above `id` that the update renders, past those that fade
// out, with its fade, if it has one; `ok` is false if an uncovered ideal region
// sits between them.
@(private = "file")
rendered_above :: proc(
	source: ^Source_Tiles,
	id: Unwrapped_Tile_ID,
) -> (
	key: Data_Tile_ID,
	fade: Source_Tiles_Tile_Fade,
	ok: bool,
) {
	for z := int(id.canonical.z) - 1; z >= 0; z -= 1 {
		above := Unwrapped_Tile_ID{id.wrap, source_tiles_scaled_to(id.canonical, u8(z))}
		if _, occluded := support.binary_search_by(source.occluders[:], above, unwrapped_tile_id_cmp); occluded {
			return {}, {}, false
		}
		if entry, found := mln_style.sorted_map_get(&source.rendered, above); found {
			entry_fade, fades := entry.fade.?
			if !fades || entry_fade.fade_in {
				return entry.key, entry_fade, fades
			}
		}
	}
	return {}, {}, false
}
