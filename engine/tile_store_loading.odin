package mln_engine

import "base:intrinsics"
import "mln:support"

// What the engine keeps of a tile's loading, beside its origin's state of
// it. Each load takes a value of the source's counter, and its replies
// arrive in the store's inbox naming it; the store hands one to the tile
// only while that load is the tile's latest.

// What a tile's origin says of the times of its data: when it was
// modified, when it expires, and until when it may be shown at all, which
// the cache keeps to.
Tile_Times :: struct {
	// When the data was last modified, if known.
	modified:     Maybe(Timestamp),
	// When the data stops being fresh; nil if it never does, or isn't
	// known.
	expires:      Maybe(Timestamp),
	// When the data may no longer be shown until its origin loads it
	// again; nil if it always may. A tile in the cache whose time has
	// come goes as the view needs it again, rather than show its data,
	// and a new tile loads in its place.
	usable_until: Maybe(Timestamp),
}

// Whether the data may still be shown at `now`.
@(private)
tile_times_is_usable :: proc(self: ^Tile_Times, now: Timestamp) -> bool {
	until, ok := self.usable_until.?
	return !ok || until > now
}

// Where a tile's latest load stands, independent of what the tile shows and
// what its worker pipeline is doing.
@(private)
Load_Status :: union #no_nil {
	// Waiting for first answer, an explicit refresh (`reload`), or a retry.
	Load_Status_Loading,
	// Origin delivered data/empty/missing or kept existing data.
	Load_Status_Ready,
	// Last load or worker job failed. `retrying` = `fail_retrying` (cache evicts non-renderable).
	Load_Status_Failed,
}

@(private)
Load_Status_Loading :: struct {}

@(private)
Load_Status_Ready :: struct {}

@(private)
Load_Status_Failed :: struct {
	retrying: bool,
}

// Which tiles may stand in for a non-renderable tile during cover planning.
@(private)
Stand_In :: union #no_nil {
	// Normal tile: children or any ancestor may stand in while non-renderable.
	Stand_In_Normal,
	// Source confirmed no tile here: no children/prefetched stand-ins; only ancestors
	// down to `lowest_zoom` (or any ancestor if nil) may stand in.
	Stand_In_Missing,
}

@(private)
Stand_In_Normal :: struct {}

@(private)
Stand_In_Missing :: struct {
	lowest_zoom: Maybe(u8),
}

// The zooms `stand_in_parent_zooms` gives: `start` up to and without `end`,
// from the last. A plain value.
@(private)
Stand_In_Parent_Zooms_Iter :: struct {
	start, end: u8,
}

// Parent zooms eligible to serve the read, nearest first.
@(private)
stand_in_parent_zooms :: proc(
	self: Stand_In,
	zoom: u8,
	source_min: u8,
	max_overscale: Maybe(u8),
) -> Stand_In_Parent_Zooms_Iter {
	lowest := source_min
	if missing, ok := self.(Stand_In_Missing); ok {
		lowest = max(missing.lowest_zoom.? or_else source_min, source_min)
	}
	start := lowest
	if max_, ok := max_overscale.?; ok {
		start = max(lowest, intrinsics.saturating_sub(zoom, max_))
	}
	return {start = start, end = zoom}
}

// The next zoom, one above the one after it.
@(private)
stand_in_parent_zooms_next :: proc(it: ^Stand_In_Parent_Zooms_Iter) -> (zoom: u8, ok: bool) {
	if it.start >= it.end {
		return 0, false
	}
	it.end -= 1
	return it.end, true
}

// A tile's loading: what the cover asks of it, its latest load, and its
// origin's state of it. Free it with `tile_store_loading_load_destroy`.
@(private)
Tile_Store_Loading_Load :: struct {
	// How much the cover last needed the tile; nil until assigned.
	necessity:      Maybe(Tile_Necessity),
	// When the tile's requests start among those waiting, shared with
	// them.
	order:          Request_Order, // Owned.
	// The load whose replies apply.
	current:        Maybe(u64),
	// Where the tile's latest load stands.
	status:         Load_Status,
	// Which tiles may stand in while this tile is non-renderable.
	stand_in:       Stand_In,
	// The tile has done what it can while optional.
	tried_optional: bool,
	// The `tile_origin_source_version` this tile has caught up to.
	source_version: u64,
	times:          Tile_Times,
	// The origin's state of the tile: zero until the origin starts the tile,
	// and while one of its hooks has it.
	state:          support.Erased, // Owned.
}

// A new tile's loading, whose requests wait behind every other tile's
// until a cover retains it. Returns memory from `allocator`; free it with
// `tile_store_loading_load_destroy`.
@(private)
tile_store_loading_load_make :: proc(allocator := context.allocator) -> Tile_Store_Loading_Load {
	order := request_order_default(allocator)
	request_order_set(&order, u32(TILE_LOAD_ORDER_UNWANTED))
	return {order = order, status = Load_Status_Loading{}, stand_in = Stand_In_Normal{}}
}

// Destroys the origin's state, which lets go of what it holds, such as open
// requests.
@(private)
tile_store_loading_load_destroy :: proc(self: ^Tile_Store_Loading_Load) {
	request_order_destroy(&self.order)
	support.erased_destroy(&self.state)
	self^ = {}
}

// How much the cover currently needs the tile (`Optional` before first assignment).
@(private)
tile_store_loading_load_necessity :: proc(self: ^Tile_Store_Loading_Load) -> Tile_Necessity {
	return self.necessity.? or_else .Optional
}

// Whether the tile's latest load has answered (ready or failed), rather
// than still waiting for an answer.
@(private)
tile_store_loading_load_is_settled :: proc(self: ^Tile_Store_Loading_Load) -> bool {
	_, loading := self.status.(Load_Status_Loading)
	return !loading
}

// Whether the origin's last word on the tile was `fail_retrying`: the
// cache evicts such a non-renderable tile rather than wait out a retry.
@(private)
tile_store_loading_load_is_failed_retrying :: proc(self: ^Tile_Store_Loading_Load) -> bool {
	failed, ok := self.status.(Load_Status_Failed)
	return ok && failed.retrying
}

// Whether the replies of load `load` apply.
@(private)
tile_store_loading_load_awaits :: proc(self: ^Tile_Store_Loading_Load, load: u64) -> bool {
	return self.current == load
}

// Sets when the tile's network request starts among those waiting,
// including one that waits now.
@(private)
tile_store_loading_load_set_order :: proc(self: ^Tile_Store_Loading_Load, order: Tile_Load_Order) {
	request_order_set(&self.order, u32(order))
}
