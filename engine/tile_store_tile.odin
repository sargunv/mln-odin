package mln_engine

import "core:strings"
import "mln:support"

// A tile: plain data the tile store owns. It shows its last contents while
// newer data or work is pending.

// How much the view needs a tile: a required tile is one the view
// needs; an optional one is only a fallback or a prefetch the view can do
// without, or waits in the cache. An origin may only take low-cost
// actions to get an optional tile's data, such as looking in a cache.
Tile_Necessity :: enum u8 {
	// Only a fallback, a prefetch or a cached tile.
	Optional,
	// A tile the view needs.
	Required,
}

// When a tile's network request starts among the requests that wait for a
// connection, and its jobs among the other tiles'; lower starts sooner.
// Every tile's comes after the requests for anything else (styles,
// sources, sprites, glyphs), which leave theirs at zero.
@(private)
Tile_Load_Order :: distinct u32

@(private = "file")
TILE_LOAD_ORDER_RANKS :: u32(1 << 24)

// A tile that no cover of the current view holds.
@(private)
TILE_LOAD_ORDER_UNWANTED :: Tile_Load_Order(max(u32))

// The `rank`th tile that the coarse cover of the current view retains:
// there are few of them, and each gives a large part of the view
// something to show.
@(private, require_results)
tile_load_order_coarse :: proc(rank: int) -> Tile_Load_Order {
	return tile_load_order_band(1, rank)
}

// The `rank`th tile that the ideal cover of the current view retains.
@(private, require_results)
tile_load_order_ideal :: proc(rank: int) -> Tile_Load_Order {
	return tile_load_order_band(2, rank)
}

@(private = "file")
tile_load_order_band :: proc(band: u32, rank: int) -> Tile_Load_Order {
	return Tile_Load_Order(band * TILE_LOAD_ORDER_RANKS + min(u32(rank), TILE_LOAD_ORDER_RANKS - 1))
}

// derive(Debug)
Tile_Operation :: enum u8 {
	// A read request from the cache
	Requested_From_Cache,
	// A read request from the online source
	Requested_From_Network,
	// Tile data from the network has been retrieved
	Load_From_Network,
	// Tile data from the cache has been retrieved
	Load_From_Cache,
	// Background processing of tile data has been initiated
	Start_Parse,
	// Background processing of tile data has been completed
	End_Parse,
	// An error occurred while loading the tile
	Error,
	// Loading of a tile was cancelled
	Cancelled,
}

// The contents a tile shows. Make it with `shown_make`, which sets its
// `Feature_State_Target` face, and free it with `shown_destroy`.
@(private)
Shown :: struct {
	// The interface that `source_feature_state_coalesce_changes` takes.
	feature_state_target:  Feature_State_Target,
	contents:              Contents, // Owned.
	// The feature state version the contents' buckets hold; 0 for none.
	feature_state_version: u64,
	// The layout's answer resolved glyphs or images that changed since: no
	// first try starts with it.
	answer_outdated:       bool,
}

// Takes ownership of `contents`.
@(private)
shown_make :: proc(contents: Contents, feature_state_version: u64) -> Shown {
	return {
		feature_state_target = {vtable = &shown_vtable},
		contents = contents,
		feature_state_version = feature_state_version,
	}
}

// Frees the contents on this thread; `release` frees them on the workers.
@(private)
shown_destroy :: proc(self: ^Shown) {
	contents_destroy(&self.contents)
	self^ = {}
}

@(private = "file", rodata)
shown_vtable := Feature_State_Target_VTable {
	feature_state_version = shown_feature_state_version,
	set_feature_state     = shown_set_feature_state,
}

@(private = "file")
shown_feature_state_version :: proc(self: ^Feature_State_Target) -> ^u64 {
	return &container_of(self, Shown, "feature_state_target").feature_state_version
}

@(private = "file")
shown_set_feature_state :: proc(
	self: ^Feature_State_Target,
	states: ^Layer_Feature_States,
	changed: ^Changed_Buckets,
) {
	shown := container_of(self, Shown, "feature_state_target")
	if contents := contents_geometry(&shown.contents); contents != nil {
		geometry_contents_set_feature_state(contents, states, changed)
	}
}

// Free it with `tile_destroy`, or with `retire`, which frees its contents on
// the workers.
@(private)
Tile :: struct {
	id:       Data_Tile_ID,
	load:     Tile_Store_Loading_Load, // Owned.
	pipeline: Pipeline, // Owned.
	shown:    Maybe(Shown), // Owned.
}

// Frees the contents on this thread; `retire` frees them on the workers.
@(private)
tile_destroy :: proc(self: ^Tile) {
	tile_store_loading_load_destroy(&self.load)
	pipeline_destroy(&self.pipeline)
	if shown, ok := &self.shown.?; ok {
		shown_destroy(shown)
	}
	self^ = {}
}

// The contents the tile shows; nil for a tile that shows none. Borrowed: valid
// until the tile shows others.
@(private)
tile_contents :: proc(self: ^Tile) -> ^Contents {
	shown, ok := &self.shown.?
	return &shown.contents if ok else nil
}

// Whether the tile can draw, if only some of its layers.
@(private)
tile_is_renderable :: proc(self: ^Tile) -> bool {
	return self.shown != nil
}

@(private)
tile_is_settled :: proc(self: ^Tile) -> bool {
	return tile_store_loading_load_is_settled(&self.load)
}

// Whether the tile has done all it can to become renderable, which it
// may not be.
@(private)
tile_is_complete :: proc(self: ^Tile) -> bool {
	return tile_store_loading_load_is_settled(&self.load) && !pipeline_is_active(&self.pipeline)
}

// Whether every file that the tile's shown buckets draw with has loaded
// or failed.
@(private)
tile_resources_settled :: proc(self: ^Tile) -> bool {
	contents := tile_contents(self)
	if contents == nil {
		return true
	}
	geometry := contents_geometry(contents)
	return geometry == nil || layout_buckets_resources_settled(&geometry.result.layer_render_data)
}

@(private)
tile_has_work :: proc(self: ^Tile) -> bool {
	return pipeline_has_work(&self.pipeline)
}

// Whether the tile's render entries are held after they're no longer
// ideal, so that its symbols fade out.
@(private)
tile_fades_out :: proc(self: ^Tile) -> bool {
	layout := pipeline_layout(&self.pipeline)
	return layout != nil && layout.params.mode == .Continuous
}

// The dependencies of the layout shown and of the one under way, nil for none.
// Borrowed: valid until the tile changes.
@(private, require_results)
tile_dependencies :: proc(self: ^Tile) -> (shown, under_way: ^Dependencies) {
	if contents := tile_contents(self); contents != nil {
		if geometry := contents_geometry(contents); geometry != nil {
			shown = geometry.deps
		}
	}
	if layout := pipeline_layout(&self.pipeline); layout != nil {
		under_way = layout_dependencies(layout)
	}
	return
}

// Gives the tile's contents a layer's new values, which its buckets write again
// from its data at `place` where they changed
// (`contents_layer_properties_updated`). Borrows `layer_properties`, and retains
// it if the contents take it.
@(private)
tile_layer_properties_updated :: proc(
	self: ^Tile,
	layer_properties: ^Erased_Evaluated_Layer,
	place: ^Repaint_Place,
) -> Layer_Update {
	shown, ok := &self.shown.?
	return contents_layer_properties_updated(&shown.contents, layer_properties, place) if ok else {}
}

@(private)
tile_dump_debug_logs :: proc(self: ^Tile, kind: Tile_Kind) {
	kind_names := [Tile_Kind]string {
		.Geometry = "Geometry",
		.Raster   = "Raster",
		.Dem      = "RasterDEM",
	}
	id := strings.builder_make(context.temp_allocator)
	data_tile_id_format(&id, self.id)
	support.log_event(
		.Info,
		LOG_TARGET_GENERAL,
		"tile debug state",
		{"kind", support.Str(kind_names[kind])},
		{"id", strings.to_string(id)},
		{"renderable", tile_is_renderable(self)},
		{"complete", tile_is_complete(self)},
		{"loaded", tile_is_settled(self)},
	)
}
