package mln_engine

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// A source's tiles, in its cover or its cache, and which of them each
// update renders. `source_tiles_update_cover` is the pyramid update: the ideal
// and prefetched covers of the view, the tiles that stand in for those that
// haven't loaded, the cache, wrap jumps and fade holds.

// How many times the tiles in view the cache keeps, at least.
@(private = "file")
VIEWS_CACHED :: 3

// The most views that the cache of a pitched one holds as it turns, which a
// narrow viewport would raise without end.
@(private = "file")
MAX_ORBIT_WEDGES :: 20.0

// The most tiles that the cache keeps for the size of the cover.
@(private = "file")
MAX_VIEW_CACHE_SIZE :: 256

// The coarsest zoom a source can start at and still have its whole first
// level kept loaded on the globe: four tiles, no more than a view's prefetch
// cover holds.
@(private)
GLOBE_BASE_LEVEL_MAX_ZOOM :: u8(1)

// The largest planet, as its radius over the viewport's longer side, whose
// base level is kept loaded. Up to here that side spans about 29 degrees of
// arc or more, so a fling across a few view widths reaches ground that no
// tile loaded for the view covers.
@(private)
GLOBE_BASE_LEVEL_MAX_RADIUS :: f64(2.0)

// What `source_tiles_update_cover` takes in. Built on the caller's stack; every
// field borrows, valid until the update ends.
@(private)
Cover_Update :: struct {
	// The source's visible layers, in style order.
	layers:          []^Erased_Evaluated_Layer, // Borrowed: valid until the update ends.
	// Feature transforms attached to `layers` in this style version.
	transforms:      ^Source_Transforms, // Borrowed: valid until the update ends.
	needs_rendering: bool,
	needs_relayout:  bool,
	// The DEM tiles that the terrain reads, of the terrain's source: they
	// are kept loaded, with or without a layer, and render nothing.
	terrain_reads:   []Data_Tile_ID, // Borrowed: valid until the update ends.
	// Auxiliary geometry tiles kept loaded for feature transforms on other
	// sources, with or without visible layers of their own.
	aux_reads:       []Data_Tile_ID, // Borrowed: valid until the update ends.
	parameters:      ^Tile_Parameters, // Borrowed: valid until the update ends.
	style_source:    ^mln_style.Source, // Borrowed: valid until the update ends.
	// What the source's origin said its tiles cover.
	cover:           Cover,
}

// Free it with `source_tiles_slot_destroy`.
@(private)
Source_Tiles_Slot :: struct {
	tile:  Tile, // Owned.
	// `source_tiles_slot_set_place` sets it, with the load's order.
	place: Place,
}

// Frees the tile's contents on this thread.
@(private)
source_tiles_slot_destroy :: proc(self: ^Source_Tiles_Slot) {
	tile_destroy(&self.tile)
	self^ = {}
}

// Moves the tile to `place`, whose order its requests take.
@(private)
source_tiles_slot_set_place :: proc(self: ^Source_Tiles_Slot, place: Place) {
	self.place = place
	tile_store_loading_load_set_order(&self.tile.load, place_order(place))
}

@(private)
Place :: union #no_nil {
	Place_Cover,
	Place_Cached,
}

@(private)
Place_Cover :: struct {
	// `TILE_LOAD_ORDER_UNWANTED` until the cover retains the tile.
	order: Tile_Load_Order,
}

@(private)
Place_Cached :: struct {
	// The cache lets go of the lowest `since` first.
	since: u64,
}

// A cached tile's requests and jobs come after the cover's.
@(private)
place_order :: proc(self: Place) -> Tile_Load_Order {
	cover, ok := self.(Place_Cover)
	return cover.order if ok else TILE_LOAD_ORDER_UNWANTED
}

@(private)
place_is_cached :: proc(self: Place) -> bool {
	_, cached := self.(Place_Cached)
	return cached
}

// How many placements an entry the view leaves stays rendered for: the
// first fades its symbols out and the second ends the fade.
@(private = "file")
PLACEMENTS_HELD_FOR_FADE :: u64(2)

// A tile an update renders under one unwrapped id. Free it with
// `rendered_destroy`.
@(private)
Rendered :: struct {
	key:             Data_Tile_ID,
	// For an entry the view left, held so that its symbols fade out, how
	// many placements had committed when it left.
	held_since:      Maybe(u64),
	// Whether only the sun sees the tile. Its symbols may still fade out
	// (`held_since`).
	shadow_only:     bool,
	// The time of the continuous update that started rendering the entry,
	// since it last did, from which a layer that fades tiles in fades it.
	shown_since:     Maybe(time.Tick),
	// Whether the tile draws a visible layer here.
	needs_rendering: bool,
	// How the tile fades, while it does.
	fade:            Maybe(Source_Tiles_Tile_Fade),
	// The parts of the tile's extent drawn here.
	mask:            Tile_Mask, // Owned.
}

@(private)
rendered_destroy :: proc(self: ^Rendered) {
	tile_mask_destroy(&self.mask)
	self^ = {}
}

// How a raster tile that an update renders fades, for the layers that fade
// tiles (`Layer_Type.tile_fade`).
@(private)
Source_Tiles_Tile_Fade :: struct {
	// The loaded tile above it, whose image it blends with: the tile it fades
	// in from, or out to. nil for a tile that fades in over what is under it.
	parent:  Maybe(Data_Tile_ID),
	// How long the fade has run at the update's time: since the tile first
	// showed, for one that fades in, or since the parent did.
	elapsed: time.Duration,
	// Whether the tile fades in, rather than out to its parent, which
	// replaces it.
	fade_in: bool,
}

@(private, require_results)
rendered_ideal :: proc(key: Data_Tile_ID) -> Rendered {
	return {key = key, mask = Tile_Mask_Whole{}}
}

@(private = "file")
rendered_is_held :: proc(self: ^Rendered) -> bool {
	return self.held_since != nil
}

// Whether the entry stays for its symbols' fade alone, casting no shadow.
@(private = "file")
rendered_is_held_only :: proc(self: ^Rendered) -> bool {
	return self.held_since != nil && !self.shadow_only
}

// A tile that `source_tiles_rendered_next` gives: a view of the source's tiles,
// valid until they or what they render change.
@(private)
Rendered_Tile :: struct {
	id:            Unwrapped_Tile_ID,
	tile:          ^Tile, // Borrowed: valid until the source's tiles change.
	// Where the tile is among the source's tiles (`source_tiles_contents_at`).
	slot:          int,
	// The entry is no longer ideal, and stays so that its symbols fade out.
	hold_for_fade: bool,
	// Whether only the sun sees the tile.
	shadow_only:   bool,
	// How the tile fades, while it does.
	fade:          Maybe(Source_Tiles_Tile_Fade),
	// The parts of the tile's extent drawn here.
	mask:          ^Tile_Mask, // Borrowed: valid until the next update.
}

when FEATURE_BENCH {
	@(private = "file")
	Source_Tiles_Ideal :: [dynamic]Overscaled_Tile_ID
} else {
	@(private = "file")
	Source_Tiles_Ideal :: struct {}
}

// `Source_Tiles.bounds_world_box`'s tuple: the mapping, the bounds, and the
// bounds in the mapping's world square.
@(private)
Source_Tiles_Bounds_World_Box :: struct {
	world:     mln_style.World_Mapping, // Owned.
	bounds:    mln_style.Lat_Lng_Bounds,
	world_box: mln_style.World_Box,
}

// One source's tiles (file docs). A value that may move, but not while an
// update, or a pointer that one of its procs returned, borrows it. Make it with
// `source_tiles_make`, and free it with `source_tiles_destroy`.
@(private)
Source_Tiles :: struct {
	info:                         Source_Info, // Owned.
	tiles:                        mln_style.Sorted_Map(Data_Tile_ID, Source_Tiles_Slot), // Owned.
	// Stamps the tiles that enter the cache.
	cache_clock:                  u64,
	cache_size:                   int,
	// The largest cache that the cover asked for since the view was last level, so
	// that a cover that gets smaller as the view turns or tilts back doesn't
	// evict the tiles of the views around it. 0 while the view is level, and
	// after the tiles or the cached ones were let go to save memory.
	pitched_cache_high_water:     int,
	// Number of tiles currently in `Place_Cached`.
	cached_count:                 int,
	// Raised when `tiles` loses a tile, so that layers look for what they keep of
	// it only then.
	removals:                     u64,
	// Whether the active world wraps horizontally across the antimeridian.
	world_wraps:                  bool,
	rendered:                     mln_style.Sorted_Map(Unwrapped_Tile_ID, Rendered), // Owned.
	// The last update's ideal tiles that only the sun sees, sorted.
	shadow_only:                  [dynamic]Unwrapped_Tile_ID, // Owned.
	// Ideal regions whose search for a stand-in stopped without finding one,
	// sorted by id, so coarser ancestors standing in for neighbors don't
	// paint over them.
	occluders:                    [dynamic]Unwrapped_Tile_ID, // Owned.
	// The subset of `occluders` that overlap a rendered ancestor of a
	// geometry source, so clipped layers stencil them out.
	clip_occluders:               [dynamic]Unwrapped_Tile_ID, // Owned.
	cache_enabled:                bool,
	last_subdivision_granularity: mln_style.Subdivision_Granularity_Setting,
	// The highest `symbol-height-offset` seen since the tiles were last
	// cleared, in meters. It doesn't fall when the tile that held it
	// unloads, or the tile could not come back while its symbols show.
	max_content_elevation:        f32,
	style:                        ^Source_Style, // Strong. Nil for none.
	// The layers' values of the last update, with which it synced the rendered
	// tiles' contents, and how often they changed (`Synced_Style.version`).
	// `style` keeps older ones while those lay out the same.
	evaluated_layers:             [dynamic]^Erased_Evaluated_Layer, // Owned; each Strong.
	evaluated_version:            u64,
	// The source's bounds in the world square of a registered projection,
	// with the mapping and the bounds it was found for.
	bounds_world_box:             Maybe(Source_Tiles_Bounds_World_Box), // Owned.
	// The source-bounds tile range computed by the last cover update, used
	// when resolving auxiliary tiles against this source.
	last_tile_range:              Maybe(Tile_Range),
	// What each cover update builds, kept for the allocations.
	scratch:                      Cover_Scratch, // Owned.
	// The buckets whose paint an update animated, for the frame's
	// `source_tiles_coalesce_feature_state`.
	animated:                     [dynamic]Simple_Identity, // Owned.
	// The last update's ideal cover, inside the source's bounds, for the
	// benchmarks' measure of what a frame shows (bench.odin).
	ideal:                        Source_Tiles_Ideal, // Owned; feature: bench.
	// The allocator of every container above and of what they hold but the
	// tiles, which come from `info.allocator`.
	allocator:                    runtime.Allocator,
}

// Takes ownership of `info`. Returns memory from `allocator`; free it with
// `source_tiles_destroy`.
@(private, require_results)
source_tiles_make :: proc(info: Source_Info, allocator := context.allocator) -> Source_Tiles {
	source := Source_Tiles {
		info                         = info,
		tiles                        = source_tiles_tiles_default(allocator),
		world_wraps                  = true,
		rendered                     = source_tiles_rendered_default(allocator),
		shadow_only                  = make([dynamic]Unwrapped_Tile_ID, allocator),
		occluders                    = make([dynamic]Unwrapped_Tile_ID, allocator),
		clip_occluders               = make([dynamic]Unwrapped_Tile_ID, allocator),
		cache_enabled                = true,
		last_subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		evaluated_layers             = make([dynamic]^Erased_Evaluated_Layer, allocator),
		scratch                      = cover_scratch_default(allocator),
		animated                     = make([dynamic]Simple_Identity, allocator),
		allocator                    = allocator,
	}
	when FEATURE_BENCH {
		source.ideal = make([dynamic]Overscaled_Tile_ID, allocator)
	}
	return source
}

// The tiles report nothing and their contents free on this thread, unlike
// `source_tiles_clear_all`'s.
@(private)
source_tiles_destroy :: proc(self: ^Source_Tiles) {
	source_info_destroy(&self.info)
	mln_style.sorted_map_destroy(&self.tiles)
	mln_style.sorted_map_destroy(&self.rendered)
	delete(self.shadow_only)
	delete(self.occluders)
	delete(self.clip_occluders)
	support.arc_release(self.style)
	for layer in self.evaluated_layers {
		erased_evaluated_layer_release(layer)
	}
	delete(self.evaluated_layers)
	if kept, ok := &self.bounds_world_box.?; ok {
		mln_style.world_mapping_destroy(&kept.world)
	}
	cover_scratch_destroy(&self.scratch)
	delete(self.animated)
	when FEATURE_BENCH {
		delete(self.ideal)
	}
	self^ = {}
}

// An empty map of a source's tiles, which it owns. Returns memory from
// `allocator`.
@(private = "file", require_results)
source_tiles_tiles_default :: proc(
	allocator: runtime.Allocator,
) -> mln_style.Sorted_Map(Data_Tile_ID, Source_Tiles_Slot) {
	return mln_style.sorted_map_make(
		Data_Tile_ID,
		Source_Tiles_Slot,
		nil,
		source_tiles_slot_destroy,
		data_tile_id_cmp,
		allocator,
	)
}

// An empty map of what an update renders, which it owns. Returns memory from
// `allocator`.
@(private, require_results)
source_tiles_rendered_default :: proc(
	allocator: runtime.Allocator,
) -> mln_style.Sorted_Map(Unwrapped_Tile_ID, Rendered) {
	return mln_style.sorted_map_make(
		Unwrapped_Tile_ID,
		Rendered,
		nil,
		rendered_destroy,
		unwrapped_tile_id_cmp,
		allocator,
	)
}

// Destroys the entry it replaces. Takes ownership of `entry`.
@(private)
source_tiles_insert_rendered :: proc(self: ^Source_Tiles, id: Unwrapped_Tile_ID, entry: Rendered) {
	if old, replaced := mln_style.sorted_map_insert(&self.rendered, id, entry); replaced {
		rendered_destroy(&old)
	}
}

// Whether the source has tile `id` and can render it.
@(private)
source_tiles_is_renderable :: proc(self: ^Source_Tiles, id: Data_Tile_ID) -> bool {
	tile := source_tiles_tile(self, id)
	return tile != nil && tile_is_renderable(tile)
}

// Whether tile `id` shows that it has no data.
@(private = "file")
source_tiles_shows_empty :: proc(self: ^Source_Tiles, id: Data_Tile_ID) -> bool {
	tile := source_tiles_tile(self, id)
	contents := tile_contents(tile) if tile != nil else nil
	if contents == nil {
		return false
	}
	_, empty := contents.(Contents_Empty)
	return empty
}

// The tile above `id` at zoom `z`. Unlike
// `mln_style.canonical_tile_id_scaled_to`, it takes zooms past 32, which a
// source's can be.
@(private)
source_tiles_scaled_to :: proc(id: mln_style.Canonical_Tile_ID, z: u8) -> mln_style.Canonical_Tile_ID {
	return data_tile_id_scaled_to(data_tile_id_from_canonical_tile_id(id), z).canonical
}

// The tiles from `min_zoom` to `max_zoom` inside the source's `bounds`
// in `world`, caching the projected rectangle while the mapping and the
// bounds stay unchanged.
@(private = "file")
source_tiles_tile_range :: proc(
	self: ^Source_Tiles,
	world: ^mln_style.World_Mapping,
	bounds: ^mln_style.Lat_Lng_Bounds,
	min_zoom, max_zoom: u8,
) -> Tile_Range {
	world_box: mln_style.World_Box
	kept, ok := &self.bounds_world_box.?
	if ok &&
	   mln_style.world_mapping_equal(kept.world, world^) &&
	   mln_style.lat_lng_bounds_equal(&kept.bounds, bounds) {
		world_box = kept.world_box
	} else {
		world_box = mln_style.world_mapping_lng_lat_box_to_world_box(world, bounds)
		if ok {
			mln_style.world_mapping_destroy(&kept.world)
		}
		self.bounds_world_box = Source_Tiles_Bounds_World_Box {
			world     = mln_style.world_mapping_clone(world),
			bounds    = bounds^,
			world_box = world_box,
		}
	}
	return tile_range_from_world_box_for(world, &world_box, min_zoom, max_zoom)
}

// nil without such a tile. Borrowed: valid until the source's tiles change.
@(private)
source_tiles_tile :: proc(self: ^Source_Tiles, id: Data_Tile_ID) -> ^Tile {
	slot, found := mln_style.sorted_map_get(&self.tiles, id)
	return &slot.tile if found else nil
}

// What tells a layer which tiles `self`, or nil for no source with tiles, has.
// Borrows `self`.
@(private, require_results)
source_tiles_stored :: proc(self: ^Source_Tiles) -> Stored_Tiles {
	if self == nil {
		return {}
	}
	return {removals = self.removals, has = {call = proc(env: rawptr, id: Data_Tile_ID) -> bool {
				return source_tiles_tile((^Source_Tiles)(env), id) != nil
			}, env = self}}
}

@(private)
source_tiles_is_in_cover :: proc(self: ^Source_Tiles, id: Data_Tile_ID) -> bool {
	slot, found := mln_style.sorted_map_get(&self.tiles, id)
	return found && !place_is_cached(slot.place)
}

// Whether `canonical` lies within the source bounds computed by the last
// cover update (always true for unbounded sources).
@(private)
source_tiles_contains_in_bounds :: proc(self: ^Source_Tiles, canonical: mln_style.Canonical_Tile_ID) -> bool {
	range, ok := &self.last_tile_range.?
	return !ok || tile_range_contains(range, canonical)
}

// Tile `id`, with where it is among the tiles (`source_tiles_contents_at`).
// Borrowed: valid until the source's tiles change.
@(private)
source_tiles_tile_at :: proc(self: ^Source_Tiles, id: Data_Tile_ID) -> (slot: int, tile: ^Tile, ok: bool) {
	slot = mln_style.sorted_map_index_of(&self.tiles, id) or_return
	_, entry := mln_style.sorted_map_get_index(&self.tiles, slot) or_return
	return slot, &entry.tile, true
}

// What tile `id` shows, which is at `slot` of the tiles if they haven't changed
// since `source_tiles_rendered` said so; nil if it shows nothing. Borrowed:
// valid until the tile shows others.
@(private)
source_tiles_contents_at :: proc(self: ^Source_Tiles, id: Data_Tile_ID, slot: Maybe(int)) -> ^Contents {
	if index, ok := slot.?; ok {
		if key, entry, found := mln_style.sorted_map_get_index(&self.tiles, index); found && key == id {
			return tile_contents(&entry.tile)
		}
	}
	tile := source_tiles_tile(self, id)
	return tile_contents(tile) if tile != nil else nil
}

// The index of tile `id` among the tiles, which is `slot` if they
// haven't changed since `source_tiles_rendered` said so.
@(private = "file")
source_tiles_index_at :: proc(self: ^Source_Tiles, id: Data_Tile_ID, slot: Maybe(int)) -> (index: int, ok: bool) {
	if at, has_slot := slot.?; has_slot {
		if key, _, found := mln_style.sorted_map_get_index(&self.tiles, at); found && key == id {
			return at, true
		}
	}
	return mln_style.sorted_map_index_of(&self.tiles, id)
}

// Readies the buckets of what tile `id` shows for the frame's draws,
// finding its atlas pages' textures in `atlas`.
@(private)
source_tiles_upload_at :: proc(
	self: ^Source_Tiles,
	id: Data_Tile_ID,
	slot: Maybe(int),
	atlas: ^Dynamic_Texture_Atlas,
	context_: ^Draw_Context,
) {
	index, has_index := source_tiles_index_at(self, id, slot)
	if !has_index {
		return
	}
	_, entry, found := mln_style.sorted_map_get_index(&self.tiles, index)
	if !found {
		return
	}
	contents := tile_contents(&entry.tile)
	if contents == nil {
		return
	}
	geometry := contents_geometry(contents)
	if geometry == nil {
		return
	}
	tile_atlas_textures_resolve(&geometry.textures, atlas)
	if geometry_contents_needs_upload(geometry) {
		geometry.bucket_geometry.sparse = self.info.sparse
		geometry_contents_upload(geometry, context_)
	}
}

// Adds a new tile `id` to the cover, laid out with `params`, which its origin
// starts before it joins the tiles. `ok` is false while the source has no
// origin.
@(private)
source_tiles_add_tile :: proc(
	self: ^Source_Tiles,
	id: Data_Tile_ID,
	params: Layout_Params,
	store: ^Store_Context,
) -> (
	ok: bool,
) {
	tile := source_info_make_tile(&self.info, id, params) or_return
	starting := tile_update_make(&self.info, &tile, store)
	tile_update_start(&starting)
	tile_update_report(&starting)
	source_tiles_insert(self, tile)
	if starting.installed {
		source_tiles_contents_installed(self, id)
	}
	return true
}

// Shifts the world-copy wraps of rendered entries and occluders by
// `wrap_delta` when the camera's longitude wraps across the antimeridian.
// Canonical tiles in `self.tiles` are wrap-free and stay untouched.
//
// The occluders move with the entries they are of: a source whose
// origin gives no cover, as one whose data is loading, draws with both
// as they were until its cover updates.
//
// The cover clamps root wraps tightly around the camera, so a wrap jump
// never overflows `i16` and shifting uniformly preserves sorted order.
@(private)
source_tiles_shift_rendered_wraps :: proc(self: ^Source_Tiles, wrap_delta: i16) {
	for &id in mln_style.sorted_map_keys(&self.rendered) {
		id = unwrapped_tile_id_shifted(id, wrap_delta)
	}
	for &id in self.occluders {
		id = unwrapped_tile_id_shifted(id, wrap_delta)
	}
	for &id in self.clip_occluders {
		id = unwrapped_tile_id_shifted(id, wrap_delta)
	}
}

// The source's tiles, in the cover and in the cache, by id. Borrowed:
// valid while the source's tiles are unchanged.
@(private)
source_tiles_slots :: proc(self: ^Source_Tiles) -> []Source_Tiles_Slot {
	return mln_style.sorted_map_values(&self.tiles)
}

// The cursor of `source_tiles_cover`: the slot it looks at next.
@(private)
Source_Tiles_Cover_Iter :: struct {
	source: ^Source_Tiles, // Borrowed: valid while the source's tiles are unchanged.
	index:  int,
}

// The tiles in the cover, by id. Loop with
// `for tile in source_tiles_cover_next(&it)`.
@(private)
source_tiles_cover :: proc(self: ^Source_Tiles) -> Source_Tiles_Cover_Iter {
	return {source = self}
}

// The next tile of the cover. Borrowed: valid while the source's tiles are
// unchanged.
@(private)
source_tiles_cover_next :: proc(it: ^Source_Tiles_Cover_Iter) -> (tile: ^Tile, ok: bool) {
	slots := mln_style.sorted_map_values(&it.source.tiles)
	for it.index < len(slots) {
		slot := &slots[it.index]
		it.index += 1
		if !place_is_cached(slot.place) {
			return &slot.tile, true
		}
	}
	return nil, false
}

// Takes ownership of `tile`, and destroys the one it replaces.
@(private)
source_tiles_insert :: proc(self: ^Source_Tiles, tile: Tile) {
	tile := tile
	tile_store_loading_load_set_order(&tile.load, TILE_LOAD_ORDER_UNWANTED)
	old, replaced := mln_style.sorted_map_insert(
		&self.tiles,
		tile.id,
		Source_Tiles_Slot{tile = tile, place = Place_Cover{order = TILE_LOAD_ORDER_UNWANTED}},
	)
	if replaced {
		if place_is_cached(old.place) {
			self.cached_count = max(self.cached_count - 1, 0)
		}
		source_tiles_slot_destroy(&old)
	}
}

@(private, require_results)
source_tiles_is_loaded :: proc(self: ^Source_Tiles) -> bool {
	cover := source_tiles_cover(self)
	for tile in source_tiles_cover_next(&cover) {
		if !tile_is_complete(tile) || !tile_resources_settled(tile) {
			return false
		}
	}
	return true
}

// The cursor of `source_tiles_updates`: the tile it changes now, and the ids of
// those that showed new contents.
@(private)
Source_Tiles_Updates_Iter :: struct {
	source:    ^Source_Tiles, // Borrowed: valid for the loop.
	store:     ^Store_Context, // Borrowed: valid for the loop.
	index:     int, // The next slot's.
	tile:      Tile_Update,
	installed: [dynamic]Data_Tile_ID, // In temp memory.
}

// Changes the source's tiles in turn, as `source_tiles_begin_update` does one.
// Loop to the end, as that is when the tiles that show new contents trade
// borders: `for tile, slot in source_tiles_updates_next(&it)`.
@(private, require_results)
source_tiles_updates :: proc(self: ^Source_Tiles, store: ^Store_Context) -> Source_Tiles_Updates_Iter {
	return {source = self, store = store, installed = make([dynamic]Data_Tile_ID, context.temp_allocator)}
}

@(private)
source_tiles_updates_next :: proc(
	it: ^Source_Tiles_Updates_Iter,
) -> (
	tile: ^Tile_Update,
	slot: ^Source_Tiles_Slot,
	ok: bool,
) {
	if it.index > 0 {
		tile_update_report(&it.tile)
		if it.tile.installed {
			append(&it.installed, it.tile.tile.id)
		}
	}
	slots := source_tiles_slots(it.source)
	if it.index == len(slots) {
		for id in it.installed {
			source_tiles_contents_installed(it.source, id)
		}
		return
	}
	slot = &slots[it.index]
	it.index += 1
	it.tile = tile_update_make(&it.source.info, &slot.tile, it.store)
	return &it.tile, slot, true
}

// Begins a change of tile `id`: the only way to change its load, its pipeline
// and what it shows. End it with `source_tiles_end_update`. `ok` is false
// without such a tile.
@(private, require_results)
source_tiles_begin_update :: proc(
	self: ^Source_Tiles,
	id: Data_Tile_ID,
	store: ^Store_Context,
) -> (
	tile: Tile_Update,
	ok: bool,
) {
	slot := mln_style.sorted_map_get(&self.tiles, id) or_return
	return tile_update_make(&self.info, &slot.tile, store), true
}

// Ends the change of `tile`. A DEM tile that shows new contents trades
// borders with its neighbours.
@(private)
source_tiles_end_update :: proc(self: ^Source_Tiles, tile: ^Tile_Update) {
	tile_update_report(tile)
	if tile.installed {
		source_tiles_contents_installed(self, tile.tile.id)
	}
}

@(private = "file")
source_tiles_contents_installed :: proc(self: ^Source_Tiles, id: Data_Tile_ID) {
	if self.info.kind != .Dem || !source_tiles_is_renderable(self, id) {
		return
	}
	// Out of its slot while it trades borders with the neighbours'.
	slot, found := mln_style.sorted_map_get(&self.tiles, id)
	if !found {
		return
	}
	shown, ok := slot.tile.shown.?
	if !ok {
		return
	}
	slot.tile.shown = nil
	it := neighbors(id, self.world_wraps)
	for offset, neighbor in neighbors_next(&it) {
		border_slot := mln_style.sorted_map_get(&self.tiles, neighbor) or_continue
		border := (&border_slot.tile.shown.?) or_continue
		backfill_pair(&shown.contents, &border.contents, offset)
	}
	slot.tile.shown = shown
}

// The continuous update's time, with how long the source's layers fade
// its tiles for, if they do: raster tiles, not under terrain, whose
// drapes keep what they drew.
@(private = "file")
source_tiles_tile_fade :: proc(
	self: ^Source_Tiles,
	update: ^Cover_Update,
) -> (
	now_: time.Tick,
	duration: time.Duration,
	ok: bool,
) {
	parameters := update.parameters
	now_ = parameters.time.? or_return
	if self.info.kind != .Raster || parameters.terrain != nil {
		return {}, 0, false
	}
	for layer in update.layers {
		duration = max(duration, erased_layer_type_tile_fade(erased_evaluated_layer_entry(layer), layer))
	}
	return now_, duration, duration != 0
}

@(private)
source_tiles_update_cover :: proc(self: ^Source_Tiles, update: ^Cover_Update, ctx: ^Store_Context) {
	parameters := update.parameters
	self.world_wraps = mln_style.world_mapping_wraps(view_world(parameters.view))
	subdivision_granularity := parameters.subdivision_granularity
	transforms_changed := self.style != nil && !source_transforms_equal(self.style.transforms, update.transforms)
	relayout :=
		update.needs_relayout || transforms_changed || subdivision_granularity != self.last_subdivision_granularity
	self.last_subdivision_granularity = subdivision_granularity
	self.info.synchronous = update.cover.synchronous

	if relayout {
		source_tiles_cache_clear(self, ctx)
		self.max_content_elevation = 0.0
	}

	// Nothing renders or reads them: the cover's tiles go to the cache,
	// or go.
	if !update.needs_rendering && len(update.terrain_reads) == 0 && len(update.aux_reads) == 0 {
		source_tiles_release_cover_when_idle(self, relayout, ctx)
		return
	}

	source_tiles_update_raster_pixels(self, update.layers, ctx)

	fade: Maybe(Source_Tiles_Apply_Cover_Fade)
	if now_, duration, fades := source_tiles_tile_fade(self, update); fades {
		fade = Source_Tiles_Apply_Cover_Fade{now_, duration}
	}
	desired := source_tiles_compute_desired_covers(self, update, self.allocator)
	defer desired_covers_destroy(&desired)
	self.last_tile_range = desired.tile_range

	when FEATURE_BENCH {
		clear(&self.ideal)
		range, bounded := &desired.tile_range.?
		for id in desired.ideal {
			if !bounded || tile_range_contains(range, id.canonical) {
				append(&self.ideal, id)
			}
		}
	}

	// A tile that failed in the cache goes before the cover could take it
	// back: there it would wait for a retry that may never come.
	source_tiles_cache_release_loading(self, ctx, proc(id: Data_Tile_ID) -> bool {return true})

	// Taken out, as the calls below borrow both. The zero value stands in
	// meanwhile.
	scratch := self.scratch
	self.scratch = {}
	source_tiles_apply_cover(self, update, &desired, relayout, fade, &scratch, ctx)
	source_tiles_reconcile_cache_and_stale_tiles(self, update, &desired, &scratch, relayout, ctx)
	source_tiles_update_rendered_layers_and_masks(self, update, relayout, ctx, &scratch)
	self.scratch = scratch
}

@(private = "file")
source_tiles_release_cover_when_idle :: proc(self: ^Source_Tiles, relayout: bool, ctx: ^Store_Context) {
	cover := make([dynamic]Data_Tile_ID, context.temp_allocator)
	tiles := source_tiles_cover(self)
	for tile in source_tiles_cover_next(&tiles) {
		append(&cover, tile.id)
	}
	for id in cover {
		if relayout {
			source_tiles_release(self, id, ctx)
			continue
		}
		// Optional, so that their expiry requests nothing; one that
		// hasn't loaded stops loading, and goes.
		source_tiles_set_necessity(self, id, ctx, .Optional)
		if source_tiles_is_renderable(self, id) {
			source_tiles_cache_add_untrimmed(self, id, ctx)
		} else {
			source_tiles_release(self, id, ctx)
		}
	}
	source_tiles_cache_trim(self, ctx)
	// So are the tiles that went on loading in the cache.
	source_tiles_cache_release_loading(self, ctx, proc(id: Data_Tile_ID) -> bool {return false})
	mln_style.sorted_map_clear(&self.rendered)
	clear(&self.occluders)
	clear(&self.clip_occluders)
	self.last_tile_range = nil
	when FEATURE_BENCH {
		clear(&self.ideal)
	}
}

// Returns memory from `allocator`; free it with `desired_covers_destroy`.
@(private = "file", require_results)
source_tiles_compute_desired_covers :: proc(
	self: ^Source_Tiles,
	update: ^Cover_Update,
	allocator := context.allocator,
) -> Desired_Covers {
	parameters := update.parameters
	view := parameters.view
	min_zoom := f64(
		view_projection_zoom_for_apparent(
			&view_params(view).projection,
			Apparent_Zoom(parameters.min_zoom),
			view_center(view, .Unwrapped).lat,
		),
	)
	zoom := mln_style.clamp_f64(view_zoom(view) + parameters.tile_lod_zoom_shift, min_zoom, parameters.max_zoom)

	style_source := update.style_source
	zoom_range := update.cover.zoom_range
	tile_size := update.cover.tile_size
	info := &update.cover
	overscaled_zoom := covering_zoom_level(zoom, info.round_zoom, tile_size)
	tile_zoom: i32 = max(overscaled_zoom, 0)
	pan_zoom: i32 = i32(zoom_range.max)

	source_prefetch_zoom_delta := style_source.common.prefetch_zoom_delta
	max_parent_tile_overscale_factor := style_source.common.max_overscale_factor

	clear(&self.shadow_only)
	ideal_tiles, pan_tiles: []Overscaled_Tile_ID

	requested_zoom := zoom + support.log2(mln_style.TILE_SIZE_D / f64(tile_size))
	content := source_tiles_content_elevations(self, update.layers)
	extended: View
	defer view_destroy(&extended)
	if f64(content.min) < view_params(view).min_content_elevation {
		extended = view_with_min_content_elevation(view, f64(content.min), allocator)
		view = &extended
	}
	tile_cover_parameters := tile_cover_parameters_make(view)
	tile_cover_parameters.zoom_tolerance = parameters.tile_lod_zoom_tolerance
	tile_cover_parameters.requested_zoom = requested_zoom
	tile_cover_parameters.round_zoom = info.round_zoom
	tile_cover_parameters.max_content_elevation = f64(content.max)
	// A raster tile's pixels stay inside it, and in tile mode the one
	// tile draws its neighbors' features from its buffer.
	tile_cover_parameters.content_overflows = self.info.kind == .Geometry && parameters.mode != .Tile

	// While terrain draws, every source's cover holds the tiles under
	// raised ground, as the terrain's does. Only a source that cuts
	// overscaled tiles loads them at a deeper zoom.
	cover_of :: proc(
		update: ^Cover_Update,
		parameters: ^Tile_Cover_Parameters,
		z: u8,
		overscaled_z: Maybe(u8),
		allocator: runtime.Allocator,
	) -> []Overscaled_Tile_ID {
		zoom_range := update.cover.zoom_range
		overscaled := overscaled_z if update.cover.overscale else nil
		if terrain := update.parameters.terrain; terrain != nil {
			return terrain_tile_cover(parameters, z, zoom_range, overscaled, &terrain.ranges, allocator)
		}
		return tile_store_tile_cover(parameters, z, zoom_range, overscaled, allocator)
	}

	// A source that only the terrain reads covers nothing of the view.
	// Tiles near the camera can be finer than the nominal zoom, so a
	// view below the source's lowest zoom is covered too, and the cover
	// skips the tiles below that zoom one by one.
	if update.needs_rendering {
		ideal_zoom: i32 = min(i32(zoom_range.max), tile_zoom)

		// Past the highest zoom level, draw that level's tiles larger.
		if !info.overscale {
			tile_zoom = ideal_zoom
		}

		if parameters.mode == .Continuous && info.prefetch {
			// Lower zoom levels show something sooner, for some bandwidth.
			prefetch_zoom_delta: u8 = source_prefetch_zoom_delta.? or_else parameters.prefetch_zoom_delta
			if prefetch_zoom_delta != 0 {
				pan_zoom = max(tile_zoom - i32(prefetch_zoom_delta), i32(zoom_range.min))
			}

			if pan_zoom < ideal_zoom {
				// The prefetch's level of detail falls off from its own,
				// coarser zoom, using the same shifted/clamped zoom base as
				// the ideal cover (clamped at `pan_zoom` when `min_zoom`
				// bounds the prefetch zoom).
				pan_requested_zoom := f64(pan_zoom) + (requested_zoom - support.floor(requested_zoom))
				pan_parameters := tile_cover_parameters
				pan_parameters.requested_zoom = pan_requested_zoom
				pan_parameters.round_zoom = false
				pan_tiles = cover_of(update, &pan_parameters, u8(pan_zoom), nil, context.temp_allocator)
			}
		}

		if parameters.shadow_displacement != {} &&
		   self.info.kind == .Geometry &&
		   !view_is_globe(view) &&
		   ideal_zoom > 0 {
			ideal_tiles = shadow_tile_cover(
				&tile_cover_parameters,
				u8(ideal_zoom),
				zoom_range,
				u8(tile_zoom) if info.overscale else nil,
				&parameters.terrain.ranges if parameters.terrain != nil else nil,
				parameters.shadow_displacement,
				&self.shadow_only,
				allocator,
			)
		} else {
			ideal_tiles = cover_of(update, &tile_cover_parameters, u8(ideal_zoom), u8(tile_zoom), allocator)
		}

		// The globe cover leaves out the far side of the planet, so a
		// view turned there would find no parent to draw until its tiles
		// load. The source's whole first level stays loaded with the
		// prefetched tiles, ahead of them, and is drawn only where the
		// search for a loaded parent reaches it.
		if parameters.mode == .Continuous &&
		   info.prefetch &&
		   keeps_globe_base_level(parameters, zoom_range, tile_zoom, max_parent_tile_overscale_factor) {
			base_tiles := globe_level_cover(
				&tile_cover_parameters,
				zoom_range.min,
				zoom_range,
				u8(tile_zoom),
				context.temp_allocator,
			)
			append(&base_tiles, ..pan_tiles)
			pan_tiles = base_tiles[:]
		}
		if parameters.mode == .Tile && !info.round_zoom && len(ideal_tiles) > 1 {
			tile := strings.builder_make(context.temp_allocator)
			overscaled_tile_id_format(&tile, ideal_tiles[0])
			support.log_event(
				.Warn,
				LOG_TARGET_GENERAL,
				"The camera options cover several tiles, but Tile mode takes only one",
				{"count", u64(len(ideal_tiles))},
				{"tile", strings.to_string(tile)},
			)
			ideal_tiles = ideal_tiles[:1]
		}
	}

	// A cover gives a tile near the camera a zoom finer than the nominal
	// one where its size on screen calls for it, up to the source's
	// maximum.
	tile_range: Maybe(Tile_Range)
	if bounds, bounded := &update.cover.bounds.?; bounded {
		tile_range = source_tiles_tile_range(self, view_world(parameters.view), bounds, zoom_range.min, zoom_range.max)
	}

	coarse := make([dynamic]Data_Tile_ID, 0, len(pan_tiles), allocator)
	for id in pan_tiles {
		append(&coarse, overscaled_tile_id_data_id(id))
	}

	return {ideal = ideal_tiles, coarse = coarse[:], tile_range = tile_range, allocator = allocator}
}

// The tuple of `source_tiles_apply_cover`'s `fade`, what
// `source_tiles_tile_fade` returned: the update's time and the fade's duration.
@(private = "file")
Source_Tiles_Apply_Cover_Fade :: struct {
	now:      time.Tick,
	duration: time.Duration,
}

// `scratch` is the source's own, which the update took out of it.
@(private = "file")
source_tiles_apply_cover :: proc(
	self: ^Source_Tiles,
	update: ^Cover_Update,
	desired: ^Desired_Covers,
	relayout: bool,
	fade: Maybe(Source_Tiles_Apply_Cover_Fade),
	scratch: ^Cover_Scratch,
	ctx: ^Store_Context,
) {
	parameters := update.parameters
	style := source_tiles_source_style(self, update.layers, update.transforms, parameters)
	defer support.arc_release(style)

	tile_range, _ := &desired.tile_range.?
	request := Cover_Request {
		ideal                       = desired.ideal,
		coarse                      = desired.coarse,
		terrain_reads               = update.terrain_reads,
		aux_reads                   = update.aux_reads,
		zoom_range                  = update.cover.zoom_range,
		max_parent_overscale_factor = update.style_source.common.max_overscale_factor,
		tile_range                  = tile_range,
	}
	is_globe := view_is_globe(parameters.view)
	has_placing_layers := false
	for layer in update.layers {
		if erased_layer_type_places(erased_evaluated_layer_entry(layer)) {
			has_placing_layers = true
			break
		}
	}
	commits := parameters.placement_commits

	mln_style.sorted_map_clear(&scratch.previously_rendered)
	self.rendered, scratch.previously_rendered = scratch.previously_rendered, self.rendered
	clear(&scratch.relocated_prev)
	clear(&scratch.newly_added)
	wanted := make(
		[dynamic]Data_Tile_ID,
		0,
		len(desired.ideal) + len(desired.coarse) + len(update.terrain_reads) + len(update.aux_reads),
		context.temp_allocator,
	)
	for id in desired.ideal {
		append(&wanted, overscaled_tile_id_data_id(id))
	}
	append(&wanted, ..desired.coarse)
	append(&wanted, ..update.terrain_reads)
	append(&wanted, ..update.aux_reads)
	wanted_tiles_set(&scratch.wanted, wanted[:])

	// `Cover_Tile_Storage` runs inline creation, non-downgrading necessity
	// hooks, and stale-version refreshes before returning tile statuses, so
	// `plan_cover` resolves the final cover and ancestor fallbacks in one
	// pass.
	{
		storage := cover_tile_storage_make(self, ctx, style, parameters, &scratch.wanted, &scratch.newly_added)
		plan_cover(&storage.cover_storage, &request, &scratch.plan)
	}

	clear(&self.occluders)
	append(&self.occluders, ..scratch.plan.occluders[:])

	plan_rendered := mln_style.sorted_map_iter(&scratch.plan.rendered)
	for id, key_ref in mln_style.sorted_map_iter_next(&plan_rendered) {
		key := key_ref^
		previous, has_previous := mln_style.sorted_map_get(&scratch.previously_rendered, id)
		if !has_previous || previous.key != key {
			previous = nil
			if is_globe {
				// On the globe a canonical tile occupies one wrap at a time;
				// when blending into or out of Mercator moves it to another
				// wrap, transfer its rendered state so it neither re-fades nor
				// holds the departed wrap for fade-out.
				it := mln_style.sorted_map_iter(&scratch.previously_rendered)
				for prev_id, prev in mln_style.sorted_map_iter_next(&it) {
					if prev_id.canonical == id.canonical &&
					   prev.key == key &&
					   !mln_style.sorted_map_contains_key(&scratch.plan.rendered, prev_id) &&
					   prev_id not_in scratch.relocated_prev {
						scratch.relocated_prev[prev_id] = {}
						previous = prev
						break
					}
				}
			}
		}
		// Fades start from the update that starts rendering the entry, and
		// keep their start time and fade-in parent while it stays rendered.
		entry := rendered_ideal(key)
		entry.shadow_only = desired_covers_shadow_only(desired, id, self.shadow_only[:])
		entry.shown_since = previous.shown_since if previous != nil else parameters.time
		if previous != nil {
			if previous_fade, ok := previous.fade.?; ok && previous_fade.fade_in {
				entry.fade = previous_fade
			}
		}
		source_tiles_insert_rendered(self, id, entry)
	}

	// An entry the view left stays, held, until enough placements have
	// committed since it left, when the source draws any placing layers. A tile
	// that the camera left for the sun alone fades its symbols out too.
	clear(&scratch.previously)
	if has_placing_layers {
		it := mln_style.sorted_map_iter(&scratch.previously_rendered)
		for id, entry in mln_style.sorted_map_iter_next(&it) {
			if entry.shadow_only && !rendered_is_held(entry) || id in scratch.relocated_prev {
				continue
			}
			if current, stays := mln_style.sorted_map_get(&self.rendered, id); !stays || current.shadow_only {
				append(&scratch.previously, Cover_Scratch_Previously{id, entry.key, entry.held_since})
			}
		}
	}
	for left in scratch.previously {
		unwrapped, key := left.id, left.key
		refresh_if_stale_fallback(self, key, &scratch.wanted, ctx)
		tile := source_tiles_tile(self, key)
		if tile == nil || !tile_is_renderable(tile) {
			continue
		}
		held_since := left.held_since.? or_else commits
		if tile_fades_out(tile) && commits < held_since + PLACEMENTS_HELD_FOR_FADE {
			if current, stays := mln_style.sorted_map_get(&self.rendered, unwrapped); stays {
				if current.key == key {
					current.held_since = held_since
				}
				continue
			}
			entry := rendered_ideal(key)
			entry.held_since = held_since
			// Optional, so that it requests nothing.
			cover_plan_retain_optional_tail(&scratch.plan, key)
			source_tiles_insert_rendered(self, unwrapped, entry)
		}
	}

	if fades, ok := fade.?; ok {
		fade_tiles(self, fades.now, fades.duration, scratch, ctx)
	} else {
		for &entry in mln_style.sorted_map_values(&self.rendered) {
			entry.fade = nil
		}
	}

	// Finalize retained tiles once per canonical tile: apply final merged
	// priority, any `.Required` to `.Optional` downgrades, and relayout,
	// pixel-ratio and glyph style updates for tiles not already styled
	// on creation.
	// Every rendered, held, and fade tile was already refreshed before
	// entering `self.rendered`.
	for retained in scratch.plan.retained {
		key := retained.id
		slot, found := mln_style.sorted_map_get(&self.tiles, key)
		if !found || place_is_cached(slot.place) {
			continue
		}
		source_tiles_slot_set_place(slot, Place_Cover{order = retained.tile.order})
		tile := source_tiles_begin_update(self, key, ctx) or_continue
		defer source_tiles_end_update(self, &tile)
		tile_update_set_necessity(&tile, retained.tile.necessity)
		if key in scratch.newly_added {
			continue // Styled already.
		}
		// A new pixel ratio lays the tile out again, as do a new
		// glyphs URL and new font faces, whose glyphs its labels then
		// get, without the relayout that drops the cached tiles.
		layout := pipeline_layout(&tile.tile.pipeline)
		laid_out_otherwise :=
			layout != nil &&
			(layout.params.pixel_ratio != parameters.pixel_ratio ||
					(layout.style != nil && !source_style_glyphs_as(layout.style, style)))
		if relayout || laid_out_otherwise {
			tile_update_set_style(&tile, style, parameters.pixel_ratio, parameters.subdivision_granularity)
		}
	}
}

// How many tiles the cache keeps for a cover of `tiles` tiles in `view`. A pitched
// view sees far along a wedge as wide as its field of view, and turned all the way
// around it passes over a ring of them.
@(private = "file", require_results)
source_tiles_view_cache_size :: proc(view: ^View, tiles: int) -> int {
	views := f64(VIEWS_CACHED)
	size := view_size(view)
	pitch_factor := 1.0 - math.cos(abs(view_pitch(view)))
	if pitch_factor > 0.0 && size.width > 0 && size.height > 0 {
		aspect := f64(size.width) / f64(size.height)
		horizontal_fov := 2.0 * support.atan(support.tan(view_fov(view) * 0.5) * aspect)
		if horizontal_fov > 0.0 {
			wedges := clamp(math.TAU / horizontal_fov, VIEWS_CACHED, MAX_ORBIT_WEDGES)
			views += pitch_factor * (wedges - VIEWS_CACHED) * 0.75
		}
	}
	return min(support.saturating_cast(int, support.ceil(f64(tiles) * views)), MAX_VIEW_CACHE_SIZE)
}

@(private = "file")
source_tiles_reconcile_cache_and_stale_tiles :: proc(
	self: ^Source_Tiles,
	update: ^Cover_Update,
	desired: ^Desired_Covers,
	scratch: ^Cover_Scratch,
	relayout: bool,
	ctx: ^Store_Context,
) {
	parameters := update.parameters
	tile_size := update.cover.tile_size
	if self.cache_enabled {
		size := view_size(parameters.view)
		// One more tile on each axis, as a view seldom starts at a tile's edge.
		width_tiles := f64(size.width) / f64(tile_size) + 1.0
		height_tiles := f64(size.height) / f64(tile_size) + 1.0
		conservative_cache_size := support.saturating_cast(
			int,
			width_tiles * height_tiles * (parameters.max_zoom - parameters.min_zoom + 1.0) * 0.5,
		)
		view_cache_size := source_tiles_view_cache_size(
			parameters.view,
			len(desired.ideal) + len(update.terrain_reads) + len(update.aux_reads),
		)
		if view_pitch(parameters.view) != 0.0 {
			self.pitched_cache_high_water = max(self.pitched_cache_high_water, view_cache_size)
			view_cache_size = self.pitched_cache_high_water
		} else {
			self.pitched_cache_high_water = 0
		}
		source_tiles_cache_set_size(self, max(conservative_cache_size, view_cache_size), ctx)
	} else {
		self.pitched_cache_high_water = 0
		source_tiles_cache_set_size(self, 0, ctx)
	}

	// A tile that leaves the view while it loads goes on loading in the
	// cache while it is next to the view's tiles: a view that turns back
	// and forth needs the tiles at its corners for moments too short to
	// load them each time. A tile the view has left further behind, such
	// as one of a zoom level that a fast zoom passed, stops loading, since
	// it would hold up the requests and workers the view's tiles need. A
	// tile whose load failed isn't loading: it goes, and is requested
	// anew if the view comes back, rather than wait out a backoff.
	source_tiles_cache_release_loading(
		self,
		ctx,
		proc(id: Data_Tile_ID, wanted: ^Wanted_Tiles) -> bool {return wanted_tiles_is_near(wanted, id)},
		&scratch.wanted,
	)

	// The cover's tiles that weren't retained go to the cache, or go.
	clear(&scratch.stale)
	cover := source_tiles_cover(self)
	for tile in source_tiles_cover_next(&cover) {
		if !cover_plan_is_retained(&scratch.plan, tile.id) {
			append(&scratch.stale, tile.id)
		}
	}
	for id in scratch.stale {
		tile := source_tiles_tile(self, id)
		if tile == nil {
			continue
		}
		renderable := tile_is_renderable(tile)
		loading_near :=
			tile_store_loading_load_necessity(&tile.load) == .Required &&
			!tile_store_loading_load_is_failed_retrying(&tile.load) &&
			wanted_tiles_is_near(&scratch.wanted, id)
		if relayout {
			source_tiles_release(self, id, ctx)
		} else if renderable {
			source_tiles_set_necessity(self, id, ctx, .Optional)
			source_tiles_cache_add_untrimmed(self, id, ctx)
		} else if loading_near {
			// Still loading, near the view: it keeps its necessity and
			// goes on loading in the cache.
			source_tiles_cache_add_untrimmed(self, id, ctx)
		} else {
			// A fallback that looked only in the cache, and found nothing
			// there, loads nothing: kept, it would only push the tiles
			// that the view needed out of the cache. A tile still loading
			// far from the view stops loading, and so does one that failed.
			source_tiles_set_necessity(self, id, ctx, .Optional)
			source_tiles_release(self, id, ctx)
		}
	}
	source_tiles_cache_trim(self, ctx)
}

@(private = "file")
source_tiles_update_rendered_layers_and_masks :: proc(
	self: ^Source_Tiles,
	update: ^Cover_Update,
	relayout_requested: bool,
	ctx: ^Store_Context,
	scratch: ^Cover_Scratch,
) {
	parameters := update.parameters
	if !slice.equal(self.evaluated_layers[:], update.layers) {
		// Retained before the old ones go: most of them are the same.
		for layer in update.layers {
			erased_evaluated_layer_retain(layer)
		}
		for layer in self.evaluated_layers {
			erased_evaluated_layer_release(layer)
		}
		clear(&self.evaluated_layers)
		append(&self.evaluated_layers, ..update.layers)
		self.evaluated_version += 1
	}
	relayout := make([dynamic]Data_Tile_ID, context.temp_allocator)
	for &entry in mln_style.sorted_map_values(&self.rendered) {
		entry.needs_rendering = false
		slot := mln_style.sorted_map_get(&self.tiles, entry.key) or_continue
		assert(tile_is_renderable(&slot.tile))
		// The contents to sync with the layers' values, nil where every layer
		// has to be asked.
		geometry: ^Geometry_Contents
		if contents := tile_contents(&slot.tile); contents != nil && !rendered_is_held_only(&entry) {
			geometry, _ = contents.(^Geometry_Contents)
		}
		if geometry != nil && !relayout_requested {
			if synced, ok := geometry.synced_style.?; ok && synced.version == self.evaluated_version {
				entry.needs_rendering = synced.draws
				continue
			}
		}
		place := Repaint_Place {
			tile       = &entry.key,
			world      = view_world(parameters.view),
			states     = &self.info.feature_state.current_states,
			transforms = update.transforms,
		}
		for layer_properties in update.layers {
			if rendered_is_held_only(&entry) &&
			   !erased_layer_type_fades_tiles(erased_evaluated_layer_entry(layer_properties)) {
				continue
			}
			updated := tile_layer_properties_updated(&slot.tile, layer_properties, &place)
			entry.needs_rendering |= updated.draws
			if bucket, ok := updated.animated.?; ok {
				append(&self.animated, bucket)
			}
			if updated.relayout {
				append(&relayout, entry.key)
			}
		}
		if geometry != nil {
			geometry.synced_style = Synced_Style{self.evaluated_version, entry.needs_rendering}
		}
	}
	// A tile whose buckets couldn't write a layer's new values lays out with
	// them.
	if len(relayout) != 0 {
		style := source_tiles_source_style(self, update.layers, update.transforms, parameters)
		defer support.arc_release(style)
		for key in relayout {
			tile := source_tiles_begin_update(self, key, ctx) or_continue
			defer source_tiles_end_update(self, &tile)
			tile_update_set_style(&tile, style, parameters.pixel_ratio, parameters.subdivision_granularity)
		}
	}

	geometry := self.info.kind == .Geometry
	if geometry {
		clear(&self.clip_occluders)
		if len(self.occluders) != 0 && !mln_style.sorted_map_is_empty(&self.rendered) {
			for occ in self.occluders {
				for z in 0 ..< occ.canonical.z {
					above := Unwrapped_Tile_ID{occ.wrap, source_tiles_scaled_to(occ.canonical, z)}
					if mln_style.sorted_map_contains_key(&self.rendered, above) {
						append(&self.clip_occluders, occ)
						break
					}
				}
			}
		}
		// A finer tile can replace part of a fallback on any source,
		// even while ordinary tiles load. At one zoom with no empty
		// descendants, every tile still has its initial whole mask.
		if len(self.clip_occluders) == 0 {
			ids := mln_style.sorted_map_keys(&self.rendered)
			same_zoom := true
			for &id in ids {
				same_zoom &&= id.canonical.z == ids[0].canonical.z
			}
			if same_zoom {
				return
			}
		}
	}
	// Every rendered tile that draws, every shown empty tile (204),
	// and every ideal region whose stand-in search came up empty
	// occludes coarser ancestors above it.
	clear(&scratch.mask_renderables)
	clear(&scratch.mask_occluders)
	it := mln_style.sorted_map_iter(&self.rendered)
	for id, entry in mln_style.sorted_map_iter_next(&it) {
		// A shown vector tile owns its area even if it has no
		// features for the layer. A tile held only for symbols owns none.
		fade, fades := entry.fade.?
		shown := !rendered_is_held_only(entry) && (!fades || fade.fade_in)
		occludes :=
			shown if geometry else entry.needs_rendering || (shown && source_tiles_shows_empty(self, entry.key))
		append(&scratch.mask_renderables, Cover_Scratch_Mask_Renderable{id, entry.needs_rendering && occludes})
		if occludes {
			append(&scratch.mask_occluders, id)
		}
	}
	if len(self.occluders) != 0 {
		append(&scratch.mask_occluders, ..self.occluders[:])
		support.sort_unstable_by_cmp(scratch.mask_occluders[:], unwrapped_tile_id_cmp)
		distinct_ := slice.unique(scratch.mask_occluders[:])
		resize(&scratch.mask_occluders, len(distinct_))
	}
	update_tile_masks(scratch.mask_renderables[:], scratch.mask_occluders[:], &scratch.mask_results)
	rendered := mln_style.sorted_map_values(&self.rendered)
	for &mask, i in scratch.mask_results {
		if i < len(rendered) {
			tile_mask_destroy(&rendered[i].mask)
			rendered[i].mask = mask
		} else {
			tile_mask_destroy(&mask)
		}
	}
	// The entries own the masks now.
	clear(&scratch.mask_results)
}

// The bounds of the vertex heights that `layer` draws. Vertex heights affect only
// layers that draw them.
@(private, require_results)
source_tiles_height_range :: proc(
	self: ^Source_Tiles,
	layer: ^Erased_Evaluated_Layer,
) -> (
	range: Maybe(mln_style.Range(f32)),
) {
	if len(self.info.height_ranges) == 0 || !erased_layer_type_draws_heights(erased_evaluated_layer_entry(layer)) {
		return nil
	}
	name := mln_style.erased_layer_style_base(erased_evaluated_layer_style(layer)).source_layer
	if known, ok := self.info.height_ranges[name]; ok {
		range = known
	}
	return
}

// Raises the high-water mark of the content elevation, such as
// `symbol-height-offset` or `fill-extrusion-height`, to `layers`' and the
// cover's. Vertex heights have their own lifetime, as the source can
// replace them without a change to the style.
@(private = "file")
source_tiles_content_elevations :: proc(
	self: ^Source_Tiles,
	layers: []^Erased_Evaluated_Layer,
) -> mln_style.Range(f32) {
	heights: mln_style.Range(f32)
	max_ := self.max_content_elevation
	// Only the buckets know the heights of an expression.
	expression_layers := make([dynamic]^mln_style.Erased_Layer_Style, context.temp_allocator)
	for layer in layers {
		max_ = support.max_num(max_, erased_evaluated_layer_evaluated_content_elevation(layer))
		if range, ok := source_tiles_height_range(self, layer).?; ok {
			heights.min = support.min_num(heights.min, range.min)
			heights.max = support.max_num(heights.max, range.max)
		}
		style := erased_evaluated_layer_style(layer)
		undefined := true
		if elevation := mln_style.erased_layer_style_content_elevation(style); elevation != nil {
			switch height_offset in elevation {
			case mln_style.Property_Value_Undefined:
			case f32:
				undefined = false
				max_ = support.max_num(max_, height_offset)
			case mln_style.Property_Expression(f32):
				undefined = false
				append(&expression_layers, style)
			}
		}
		if undefined && mln_style.erased_layer_style_reports_bucket_elevation(style) {
			append(&expression_layers, style)
		}
	}
	if len(expression_layers) != 0 {
		cover := source_tiles_cover(self)
		for tile in source_tiles_cover_next(&cover) {
			contents := tile_contents(tile)
			if contents == nil {
				continue
			}
			for layer in expression_layers {
				if bucket := contents_bucket(contents, layer); bucket != nil {
					max_ = support.max_num(max_, erased_bucket_max_elevation(bucket))
				}
			}
		}
	}
	self.max_content_elevation = max_
	return {min = heights.min, max = support.max_num(heights.max, max_)}
}

@(private = "file")
source_tiles_set_necessity :: proc(
	self: ^Source_Tiles,
	id: Data_Tile_ID,
	ctx: ^Store_Context,
	necessity: Tile_Necessity,
) {
	if tile, ok := source_tiles_begin_update(self, id, ctx); ok {
		tile_update_set_necessity(&tile, necessity)
		source_tiles_end_update(self, &tile)
	}
}

@(private)
source_tiles_release :: proc(self: ^Source_Tiles, id: Data_Tile_ID, ctx: ^Store_Context) {
	if slot, removed := mln_style.sorted_map_remove(&self.tiles, id); removed {
		if place_is_cached(slot.place) {
			self.cached_count = max(self.cached_count - 1, 0)
		}
		self.removals += 1
		retire(&self.info, slot.tile, ctx)
	}
}

// Lets go of cached tile `id`. One still loading is made optional
// first, so that a custom source hears its load stop.
@(private = "file")
source_tiles_evict :: proc(self: ^Source_Tiles, id: Data_Tile_ID, ctx: ^Store_Context) {
	if tile := source_tiles_tile(self, id); tile != nil && !tile_is_renderable(tile) {
		source_tiles_set_necessity(self, id, ctx, .Optional)
	}
	source_tiles_release(self, id, ctx)
}

@(private = "file")
source_tiles_oldest_cached :: proc(self: ^Source_Tiles) -> (id: Data_Tile_ID, ok: bool) {
	oldest: u64
	for &slot in mln_style.sorted_map_values(&self.tiles) {
		cached := slot.place.(Place_Cached) or_continue
		if !ok || cached.since < oldest {
			oldest, id, ok = cached.since, slot.tile.id, true
		}
	}
	return id, ok
}

@(private = "file")
source_tiles_cache_trim :: proc(self: ^Source_Tiles, ctx: ^Store_Context) {
	if self.cached_count <= self.cache_size {
		return
	}
	excess := self.cached_count - self.cache_size
	if excess == 1 {
		if oldest, ok := source_tiles_oldest_cached(self); ok {
			source_tiles_evict(self, oldest, ctx)
		}
		return
	}
	Cached :: struct {
		since: u64,
		id:    Data_Tile_ID,
	}
	cached := make([dynamic]Cached, context.temp_allocator)
	for &slot in mln_style.sorted_map_values(&self.tiles) {
		if place, ok := slot.place.(Place_Cached); ok {
			append(&cached, Cached{place.since, slot.tile.id})
		}
	}
	if len(cached) > excess {
		support.select_nth_unstable_by_key(cached[:], excess, proc(tile: Cached) -> u64 {return tile.since})
		resize(&cached, excess)
	}
	for tile in cached {
		source_tiles_evict(self, tile.id, ctx)
	}
}

// Moves cover tile `id` into the cache without trimming; the caller trims
// once after moving a batch of departing tiles.
@(private = "file")
source_tiles_cache_add_untrimmed :: proc(self: ^Source_Tiles, id: Data_Tile_ID, ctx: ^Store_Context) {
	if self.cache_size == 0 {
		source_tiles_evict(self, id, ctx)
		return
	}
	slot, found := mln_style.sorted_map_get(&self.tiles, id)
	if !found {
		return
	}
	if !place_is_cached(slot.place) {
		self.cached_count += 1
	}
	self.cache_clock += 1
	source_tiles_slot_set_place(slot, Place_Cached{since = self.cache_clock})
}

// Moves cached tile `id` back into the cover, unless caching rules
// forbid using its data: then the tile goes, and one made anew holds its
// data back until it revalidates.
@(private)
source_tiles_cache_pop :: proc(self: ^Source_Tiles, id: Data_Tile_ID, ctx: ^Store_Context) -> bool {
	slot, found := mln_style.sorted_map_get(&self.tiles, id)
	if !found || !place_is_cached(slot.place) {
		return false
	}
	if !tile_times_is_usable(&slot.tile.load.times, now()) {
		source_tiles_evict(self, id, ctx)
		return false
	}
	source_tiles_slot_set_place(slot, Place_Cover{order = TILE_LOAD_ORDER_UNWANTED})
	self.cached_count = max(self.cached_count - 1, 0)
	return true
}

@(private = "file")
source_tiles_cache_set_size :: proc(self: ^Source_Tiles, size: int, ctx: ^Store_Context) {
	self.cache_size = size
	source_tiles_cache_trim(self, ctx)
}

@(private)
source_tiles_cache_clear :: proc(self: ^Source_Tiles, ctx: ^Store_Context) {
	cached := make([dynamic]Data_Tile_ID, context.temp_allocator)
	for &slot in mln_style.sorted_map_values(&self.tiles) {
		if place_is_cached(slot.place) {
			append(&cached, slot.tile.id)
		}
	}
	for id in cached {
		source_tiles_evict(self, id, ctx)
	}
}

// Lets go of the cached tiles still loading that `keep` turns
// down, and of those whose load failed.
@(private = "file")
source_tiles_cache_release_loading :: proc {
	source_tiles_cache_release_loading_plain,
	source_tiles_cache_release_loading_data,
}

@(private = "file")
source_tiles_cache_release_loading_plain :: proc(
	self: ^Source_Tiles,
	ctx: ^Store_Context,
	keep: proc(id: Data_Tile_ID) -> bool,
) {
	source_tiles_cache_release_loading_data(
		self,
		ctx,
		proc(id: Data_Tile_ID, keep: proc(id: Data_Tile_ID) -> bool) -> bool {return keep(id)},
		keep,
	)
}

@(private = "file")
source_tiles_cache_release_loading_data :: proc(
	self: ^Source_Tiles,
	ctx: ^Store_Context,
	keep: proc(id: Data_Tile_ID, data: $D) -> bool,
	data: D,
) {
	released := make([dynamic]Data_Tile_ID, context.temp_allocator)
	for &slot in mln_style.sorted_map_values(&self.tiles) {
		if place_is_cached(slot.place) &&
		   !tile_is_renderable(&slot.tile) &&
		   (tile_store_loading_load_is_failed_retrying(&slot.tile.load) || !keep(slot.tile.id, data)) {
			append(&released, slot.tile.id)
		}
	}
	for id in released {
		source_tiles_evict(self, id, ctx)
	}
}

// The cursor of `source_tiles_rendered`: the entry it looks at next.
@(private)
Source_Tiles_Rendered_Iter :: struct {
	source: ^Source_Tiles, // Borrowed: valid while the source's tiles are unchanged.
	index:  int,
}

// The tiles the last update rendered, by unwrapped id. Loop with
// `for tile in source_tiles_rendered_next(&it)`.
@(private)
source_tiles_rendered :: proc(self: ^Source_Tiles) -> Source_Tiles_Rendered_Iter {
	return {source = self}
}

// The next rendered tile, a view that is valid while the source's tiles are
// unchanged.
@(private)
source_tiles_rendered_next :: proc(it: ^Source_Tiles_Rendered_Iter) -> (tile: Rendered_Tile, ok: bool) {
	for it.index < mln_style.sorted_map_len(&it.source.rendered) {
		id, entry, _ := mln_style.sorted_map_get_index(&it.source.rendered, it.index)
		it.index += 1
		slot, slot_tile := source_tiles_tile_at(it.source, entry.key) or_continue
		tile = {
			id            = id,
			tile          = slot_tile,
			slot          = slot,
			hold_for_fade = rendered_is_held(entry),
			shadow_only   = entry.shadow_only,
			fade          = entry.fade,
			mask          = &entry.mask,
		}
		return tile, true
	}
	return {}, false
}

@(private, require_results)
source_tiles_rendered_count :: proc(self: ^Source_Tiles) -> int {
	return mln_style.sorted_map_len(&self.rendered)
}

// Brings the rendered tiles' buckets up to date with the source's
// feature state, and adds the buckets whose vertex data that changed to
// `changed`.
@(private)
source_tiles_coalesce_feature_state :: proc(self: ^Source_Tiles, changed: ^Changed_Buckets) {
	for bucket in self.animated {
		changed_buckets_mark(changed, bucket, {paint = true})
	}
	clear(&self.animated)
	tiles := make([dynamic]^Feature_State_Target, 0, mln_style.sorted_map_len(&self.rendered), context.temp_allocator)
	for &entry in mln_style.sorted_map_values(&self.rendered) {
		slot := mln_style.sorted_map_get(&self.tiles, entry.key) or_continue
		shown := (&slot.tile.shown.?) or_continue
		append(&tiles, &shown.feature_state_target)
	}
	source_feature_state_coalesce_changes(&self.info.feature_state, tiles[:], changed)
}

@(private)
source_tiles_set_cache_enabled :: proc(self: ^Source_Tiles, enable: bool) {
	self.cache_enabled = enable
}

@(private)
source_tiles_dump_debug_logs :: proc(self: ^Source_Tiles) {
	cover := source_tiles_cover(self)
	for tile in source_tiles_cover_next(&cover) {
		tile_dump_debug_logs(tile, self.info.kind)
	}
}

// Has the raster tiles decode to texels in memory while a plugin layer, which
// reads them, draws the source.
@(private = "file")
source_tiles_update_raster_pixels :: proc(
	self: ^Source_Tiles,
	layers: []^Erased_Evaluated_Layer,
	ctx: ^Store_Context,
) {
	pixels := false
	if self.info.kind == .Raster {
		for layer in layers {
			if erased_layer_type_dynamic(erased_evaluated_layer_entry(layer)) != nil {
				pixels = true
				break
			}
		}
	}
	self.info.raster_pixels = pixels
}

// The source's style for its layouts: the last one, while tiles laid out with it
// match the values. Returns a new strong reference; release it with
// `support.arc_release`.
@(private = "file", require_results)
source_tiles_source_style :: proc(
	self: ^Source_Tiles,
	layers: []^Erased_Evaluated_Layer,
	transforms: ^Source_Transforms,
	parameters: ^Tile_Parameters,
) -> ^Source_Style {
	style := source_style_resolve(
		self.style,
		layers,
		transforms,
		parameters.global_state,
		parameters.font_faces,
		parameters.glyph_url,
		view_world(parameters.view),
		self.allocator,
	)
	if style != self.style {
		support.arc_release(self.style)
		self.style = support.arc_clone(style)
	}
	return style
}

// Has the origin take in `source` as the style has it now, and keeps
// the cover it returns.
@(private)
source_tiles_update_origin :: proc(
	self: ^Source_Tiles,
	source: ^mln_style.Source,
	ctx: ^Store_Context,
	map_: ^Source_Map_Settings,
	needs_relayout: bool,
) -> Maybe(Cover) {
	self.world_wraps = mln_style.world_mapping_wraps(&map_.world)
	origin := self.info.origin
	if origin == nil {
		return nil
	}
	self.info.origin = nil
	cover := erased_origin_update(
		origin,
		Update_Parts{source = source, tiles = self, ctx = ctx, map_ = map_, needs_relayout = needs_relayout},
	)
	self.info.origin = origin
	self.info.cover = cover
	return cover
}

@(private)
source_tiles_clear_all :: proc(self: ^Source_Tiles, ctx: ^Store_Context) {
	self.info.data_version += 1
	source_info_clear_height_ranges(&self.info)
	self.max_content_elevation = 0.0
	self.pitched_cache_high_water = 0
	self.cached_count = 0
	mln_style.sorted_map_clear(&self.rendered)
	clear(&self.occluders)
	clear(&self.clip_occluders)
	self.last_tile_range = nil
	self.removals += 1
	tiles := self.tiles
	self.tiles = source_tiles_tiles_default(self.allocator)
	entries := mln_style.sorted_map_into_entries(tiles)
	defer delete(entries.values)
	defer delete(entries.keys)
	for slot in entries.values {
		retire(&self.info, slot.tile, ctx)
	}
}

// Whether the last update held an entry the view left, which waits for
// placements to fade its symbols out, or for the next update to drop
// it once they have.
@(private, require_results)
source_tiles_has_fading_tiles :: proc(self: ^Source_Tiles) -> bool {
	for &entry in mln_style.sorted_map_values(&self.rendered) {
		if rendered_is_held(&entry) {
			return true
		}
	}
	return false
}

// Whether a tile of the last update fades in or out.
@(private, require_results)
source_tiles_has_tile_fades :: proc(self: ^Source_Tiles) -> bool {
	for &entry in mln_style.sorted_map_values(&self.rendered) {
		if entry.fade != nil {
			return true
		}
	}
	return false
}
