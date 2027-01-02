package mln_engine

import "core:fmt"
import "core:slice"
import "core:strings"

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// The renderer's side of a style source: `Render_Source_Base` is shared across
// all sources, and `Render_Source` dispatches between tile-backed sources
// (whose tiles live in the `Tile_Store`) and image sources.

// A failed source has settled. Only a pending source needs another frame.
//
// Free it with `upload_status_destroy`.
@(private)
Upload_Status :: union #no_nil {
	Upload_Status_Pending,
	Upload_Status_Unchanged,
	Upload_Status_Updated,
	// Why the upload failed.
	string, // Owned.
}

@(private)
Upload_Status_Pending :: struct {}

@(private)
Upload_Status_Unchanged :: struct {}

@(private)
Upload_Status_Updated :: struct {
	rebound: bool,
}

// A failure's text came from `allocator`.
@(private)
upload_status_destroy :: proc(self: ^Upload_Status, allocator := context.allocator) {
	switch reason in self {
	case Upload_Status_Pending, Upload_Status_Unchanged, Upload_Status_Updated:
	case string:
		delete(reason, allocator)
	}
	self^ = Upload_Status_Pending{}
}

@(private)
Render_Tile_Parameters :: struct {
	transform: ^Transform_Parameters, // Borrowed: valid until the frame ends.
	// Whether a layer of the frame draws the source's tiles in
	// `Tile_Order.By_Y`, which `render_source_update_render_tiles` then sorts
	// them in.
	sort_by_y: bool,
}

// What every render source has, whatever its type. The source that holds it
// destroys `style_source`.
@(private)
Render_Source_Base :: struct {
	style_source: mln_style.Source, // Owned.
	enabled:      bool,
}

// An order a layer draws its source's tiles in.
Tile_Order :: enum {
	// By tile id, without the tiles held for fade.
	By_Id,
	// By opposite y position, so that the lower of two tiles' overlapping
	// symbols draw over the higher's.
	By_Y,
}

// A source whose tiles are in the tile store. Free it with
// `tile_source_destroy`.
@(private)
Tile_Source :: struct {
	base:             Render_Source_Base, // Owned.
	key:              Source_Key,
	max_zoom:         Maybe(u8),
	// Whether an update that needed relayout arrived while the origin had no
	// cover; applied on the next update that produces a cover.
	relayout_pending: bool,
	// Result of an earlier `render_source_update_origin` call in the same
	// frame, consumed by `render_source_update_with_transforms` so the origin
	// does not run twice.
	prepared_origin:  Maybe(Tile_Source_Prepared_Origin), // Owned.
	render_tiles:     [dynamic]Render_Tile, // Owned.
	order_by_id:      [dynamic]int, // Owned.
	// `order_by_id` with the tiles that only the sun sees; empty while there
	// are none.
	with_casters:     [dynamic]int, // Owned.
	order_by_y:       [dynamic]int, // Owned.
}

// The version of the source that the origin took in, and the cover it gave.
@(private)
Tile_Source_Prepared_Origin :: struct {
	source: mln_style.Source, // Owned.
	cover:  Maybe(Cover),
}

// The source's tiles stay in the store until `tile_store_remove_source`.
@(private)
tile_source_destroy :: proc(self: ^Tile_Source) {
	mln_style.source_destroy(&self.base.style_source)
	if prepared, ok := &self.prepared_origin.?; ok {
		mln_style.source_destroy(&prepared.source)
	}
	clear_render_tiles(&self.render_tiles)
	delete(self.render_tiles)
	delete(self.order_by_id)
	delete(self.with_casters)
	delete(self.order_by_y)
	self^ = {}
}

// Destroys the tiles and keeps the storage.
@(private = "file")
clear_render_tiles :: proc(tiles: ^[dynamic]Render_Tile) {
	support.destroy_all(tiles[:], render_tile_destroy)
	clear(tiles)
}

@(private)
tile_source_sort_by_y :: proc(self: ^Tile_Source, bearing: f64) {
	Env :: struct {
		tiles:    []Render_Tile,
		rotation: [2]f64,
	}
	tiles := self.render_tiles[:]
	rotation := glam.d_vec2_from_angle(bearing)
	order := &self.order_by_y
	for &tile, i in tiles {
		if !tile.fade_parent_only && (!tile.shadow_only || tile.tile_hold_for_fade) {
			append(order, i)
		}
	}
	unwrapped :: proc(rotation: [2]f64, id: Unwrapped_Tile_ID) -> [2]f64 {
		x := f64(id.wrap) * support.powi(f64(2.0), i32(id.canonical.z)) + f64(id.canonical.x)
		return glam.d_vec2_rotate(rotation, [2]f64{x, f64(id.canonical.y)})
	}
	env := Env{tiles, rotation}
	mln_style.sort_indices_by(order[:], proc(a, b: int, env: ^Env) -> slice.Ordering {
			a, b := env.tiles[a].id, env.tiles[b].id
			pa := unwrapped(env.rotation, a)
			pb := unwrapped(env.rotation, b)
			if by_zoom := slice.cmp(b.canonical.z, a.canonical.z); by_zoom != .Equal {
				return by_zoom
			}
			if by_row := support.total_cmp(pa.y, pb.y); by_row != .Equal {
				return by_row
			}
			return support.total_cmp(pa.x, pb.x)
		}, &env)
}

@(private = "file")
tile_source_fade_parent :: proc(
	self: ^Tile_Source,
	source: ^Source_Tiles,
	parent: Overscaled_Tile_ID,
	parameters: ^Render_Tile_Parameters,
	tile_index: ^map[Overscaled_Tile_ID]int,
) -> Maybe(int) {
	if index, ok := tile_index[parent]; ok {
		return index
	}
	slot, tile, found := source_tiles_tile_at(source, overscaled_tile_id_data_id(parent))
	if !found {
		return nil
	}
	render_tile := render_tile_make(overscaled_tile_id_to_unwrapped(parent), tile, slot, false)
	render_tile.fade_parent_only = true
	render_tile_set_projection(&render_tile, parameters.transform)
	index := len(self.render_tiles)
	append(&self.render_tiles, render_tile)
	tile_index[parent] = index
	return index
}

// Copies the view's world and takes a reference of its own to `file_source`,
// which can be nil. Free the result with `source_map_settings_destroy`.
@(private = "file", require_results)
map_settings :: proc(
	mode: Map_Mode,
	pixel_ratio: f32,
	view: ^View,
	max_zoom: f64,
	file_source: ^File_Source,
) -> Source_Map_Settings {
	return {
		mode = mode,
		pixel_ratio = pixel_ratio,
		world = mln_style.world_mapping_clone(view_world(view)),
		max_zoom = max_zoom,
		file_source = file_source_retain(file_source),
	}
}

// Free it with `render_source_destroy`.
@(private)
Render_Source :: union #no_nil {
	Tile_Source,
	Render_Image_Source,
}

@(private)
render_source_destroy :: proc(self: ^Render_Source) {
	switch &source in self {
	case Tile_Source:
		tile_source_destroy(&source)
	case Render_Image_Source:
		render_image_source_destroy(&source)
	}
	self^ = Tile_Source{}
}

// Borrowed: valid while the source is.
@(private)
render_source_base :: proc(self: ^Render_Source) -> ^Render_Source_Base {
	switch &source in self {
	case Tile_Source:
		return &source.base
	case Render_Image_Source:
		return &source.base
	}
	return nil
}

@(private)
render_source_is_enabled :: proc(self: ^Render_Source) -> bool {
	return render_source_base(self).enabled
}

@(private)
render_source_is_loaded :: proc(self: ^Render_Source, store: ^Tile_Store) -> bool {
	switch &source in self {
	case Tile_Source:
		tiles := &store.sources[source.key]
		return tiles == nil || source_tiles_is_loaded(tiles)
	case Render_Image_Source:
		return render_image_source_is_loaded(&source)
	}
	return false
}

when ODIN_TEST {
	// `render_source_update_with_transforms` without transforms and auxiliary
	// reads. Takes ownership of `style_source`.
	@(private)
	render_source_update :: proc(
		self: ^Render_Source,
		store: ^Tile_Store,
		style_source: mln_style.Source,
		layers: []^Erased_Evaluated_Layer,
		needs_rendering: bool,
		needs_relayout: bool,
		parameters: ^Tile_Parameters,
	) {
		transforms := source_transforms_default()
		defer source_transforms_destroy(&transforms)
		render_source_update_with_transforms(
			self,
			store,
			style_source,
			layers,
			&transforms,
			nil,
			needs_rendering,
			needs_relayout,
			parameters,
		)
	}
}

// Takes ownership of `style_source`; borrows the rest for the call.
@(private)
render_source_update_with_transforms :: proc(
	self: ^Render_Source,
	store: ^Tile_Store,
	style_source: mln_style.Source,
	layers: []^Erased_Evaluated_Layer,
	transforms: ^Source_Transforms,
	aux_reads: []Data_Tile_ID,
	needs_rendering: bool,
	needs_relayout: bool,
	parameters: ^Tile_Parameters,
) {
	switch &ts in self {
	case Tile_Source:
		mln_style.source_destroy(&ts.base.style_source)
		ts.base.style_source = style_source
		ts.base.enabled = needs_rendering
		prepared, was_prepared := ts.prepared_origin.?
		ts.prepared_origin = nil
		defer mln_style.source_destroy(&prepared.source)
		source, found := &store.sources[ts.key]
		ctx := &store.ctx
		if !found {
			return
		}
		needs_relayout := needs_relayout
		if !needs_relayout {
			needs_relayout = ts.relayout_pending
			ts.relayout_pending = false
		}
		given: Maybe(Cover)
		if was_prepared && !needs_relayout && mln_style.source_ptr_eq(&prepared.source, &ts.base.style_source) {
			given = prepared.cover
		} else {
			map_ := map_settings(
				parameters.mode,
				parameters.pixel_ratio,
				parameters.view,
				parameters.max_zoom,
				parameters.file_source,
			)
			defer source_map_settings_destroy(&map_)
			given = source_tiles_update_origin(source, &ts.base.style_source, ctx, &map_, needs_relayout)
		}
		cover, has_cover := given.?
		if !has_cover {
			ts.relayout_pending = needs_relayout
			return
		}
		ts.max_zoom = cover.zoom_range.max
		terrain_reads: []Data_Tile_ID
		if terrain := parameters.terrain;
		   terrain != nil && terrain.source_id == mln_style.source_id(&ts.base.style_source) {
			terrain_reads = terrain.dem_tiles[:]
		}
		update := Cover_Update {
			layers          = layers,
			transforms      = transforms,
			needs_rendering = needs_rendering,
			needs_relayout  = needs_relayout,
			terrain_reads   = terrain_reads,
			aux_reads       = aux_reads,
			parameters      = parameters,
			style_source    = &ts.base.style_source,
			cover           = cover,
		}
		source_tiles_update_cover(source, &update, ctx)
	case Render_Image_Source:
		render_image_source_update(&ts, style_source, needs_rendering, parameters)
	}
}

// Makes the source's render tiles of the frame.
@(private)
render_source_update_render_tiles :: proc(
	self: ^Render_Source,
	store: ^Tile_Store,
	parameters: ^Render_Tile_Parameters,
) {
	switch &ts in self {
	case Tile_Source:
		clear_render_tiles(&ts.render_tiles)
		if source := &store.sources[ts.key]; source != nil {
			// A render tile, by its index, and how it fades.
			Fade :: struct {
				index: int,
				fade:  Source_Tiles_Tile_Fade,
			}
			reserve(&ts.render_tiles, source_tiles_rendered_count(source))
			fades := make([dynamic]Fade, context.temp_allocator)
			it := source_tiles_rendered(source)
			for rendered in source_tiles_rendered_next(&it) {
				render_tile := render_tile_with_mask(
					render_tile_make(rendered.id, rendered.tile, rendered.slot, rendered.hold_for_fade),
					tile_mask_clone(rendered.mask, ts.render_tiles.allocator),
				)
				render_tile.shadow_only = rendered.shadow_only
				render_tile_set_projection(&render_tile, parameters.transform)
				if fade, ok := rendered.fade.?; ok {
					append(&fades, Fade{len(ts.render_tiles), fade})
				}
				append(&ts.render_tiles, render_tile)
			}
			if len(fades) != 0 {
				tile_index := make(map[Overscaled_Tile_ID]int, context.temp_allocator)
				reserve(&tile_index, len(ts.render_tiles))
				for &tile, i in ts.render_tiles {
					id := render_tile_overscaled_tile_id(&tile)
					if id not_in tile_index {
						tile_index[id] = i
					}
				}
				for entry in fades {
					index, fade := entry.index, entry.fade
					wrap := ts.render_tiles[index].id.wrap
					parent: Maybe(int)
					if above, ok := fade.parent.?; ok {
						parent = tile_source_fade_parent(
							&ts,
							source,
							data_tile_id_unwrap_to(above, wrap),
							parameters,
							&tile_index,
						)
					}
					ts.render_tiles[index].fade = Render_Fade {
						parent  = parent,
						elapsed = fade.elapsed,
						fade_in = fade.fade_in,
					}
				}
			}
		}
		clear(&ts.order_by_id)
		clear(&ts.with_casters)
		casters := false
		for &tile, i in ts.render_tiles {
			casters ||= tile.shadow_only
			if !tile.tile_hold_for_fade && !tile.fade_parent_only && !tile.shadow_only {
				append(&ts.order_by_id, i)
			}
		}
		if casters {
			for &tile, i in ts.render_tiles {
				if !tile.fade_parent_only && (!tile.tile_hold_for_fade || tile.shadow_only) {
					append(&ts.with_casters, i)
				}
			}
		}
		clear(&ts.order_by_y)
		if parameters.sort_by_y {
			tile_source_sort_by_y(&ts, -view_bearing_rad(&parameters.transform.view))
		}
	case Render_Image_Source:
		render_image_source_update_render_tiles(&ts, parameters)
	}
}

// Readies the buckets or image mesh the frame draws, before its layers
// make their draws, uploading their buffers through `context_`. A failure's
// text is memory from `allocator`; free the status with
// `upload_status_destroy`.
@(private)
render_source_upload :: proc(
	self: ^Render_Source,
	gpu: ^mln_gfx.Gpu,
	store: ^Tile_Store,
	context_: ^Draw_Context,
	allocator := context.allocator,
) -> Upload_Status {
	switch &source in self {
	case Tile_Source:
		tile_store_upload(store, source.key, source.render_tiles[:], context_)
		return Upload_Status_Unchanged{}
	case Render_Image_Source:
		return render_image_source_upload(&source, gpu, context_, allocator)
	}
	return {}
}

// Updates a dynamic frame bound to an image source; returns whether the frame
// changed. Borrows `frame`, nil for none: the source takes a reference of its
// own.
@(private)
render_source_set_image_frame :: proc(self: ^Render_Source, frame: ^Shared_Image_Frame) -> bool {
	source, ok := &self.(Render_Image_Source)
	return ok && render_image_source_set_frame(source, frame)
}

// Releases GPU-backed dynamic frames held by an image source.
@(private)
render_source_clear_gpu_frames :: proc(self: ^Render_Source) {
	if source, ok := &self.(Render_Image_Source); ok {
		render_image_source_clear_gpu_frames(source)
	}
}

// Releases the render data from the last `render_source_update_render_tiles`
// while the source is disabled.
@(private)
render_source_release_render_data :: proc(self: ^Render_Source) {
	switch &source in self {
	case Tile_Source:
		clear_render_tiles(&source.render_tiles)
		clear(&source.order_by_id)
		clear(&source.with_casters)
		clear(&source.order_by_y)
	case Render_Image_Source:
		render_image_source_release_render_data(&source)
	}
}

// The source's tiles in the tile store, for a source with tiles.
@(private)
render_source_tiles :: proc(self: ^Render_Source) -> (key: Source_Key, ok: bool) {
	source := (&self.(Tile_Source)) or_return
	return source.key, true
}

// The source's current tile cover descriptor (prepared for this update if
// `render_source_update_origin` ran, otherwise the last stored cover).
@(private)
render_source_cover :: proc(self: ^Render_Source, store: ^Tile_Store) -> (cover: Cover, ok: bool) {
	source := (&self.(Tile_Source)) or_return
	if prepared, was_prepared := &source.prepared_origin.?; was_prepared {
		if cover, ok = prepared.cover.?; ok {
			return
		}
	}
	if tiles := &store.sources[source.key]; tiles != nil {
		return tiles.info.cover.?
	}
	return
}

// The source's render tiles, as of the last
// `render_source_update_render_tiles`. Borrowed: valid until the next one.
@(private)
render_source_render_tiles :: proc(self: ^Render_Source) -> []Render_Tile {
	switch &source in self {
	case Tile_Source:
		return source.render_tiles[:]
	case Render_Image_Source:
		return source.render_tiles[:]
	}
	return nil
}

// Uncovered ideal regions that overlap a rendered ancestor of a geometry
// source, sorted by id, so clipped layers stencil them out. Borrowed from
// `sources`: valid until the source's next update.
@(private)
render_source_clip_occluders :: proc(
	self: ^Render_Source,
	sources: ^map[Source_Key]Source_Tiles,
) -> []Unwrapped_Tile_ID {
	source, ok := &self.(Tile_Source)
	if !ok || !source.base.enabled {
		return nil
	}
	tiles := &sources[source.key]
	return tiles.clip_occluders[:] if tiles != nil else nil
}

// The source's tiles in `order`, as indexes into
// `render_source_render_tiles`, as of the last
// `render_source_update_render_tiles`. `casters` adds to those by id the tiles
// that only the sun sees, for a layer that casts shadows. Borrowed: valid until
// the next one.
@(private)
render_source_tile_order :: proc(self: ^Render_Source, order: Tile_Order, casters: bool) -> []int {
	switch &source in self {
	case Tile_Source:
		switch order {
		case .By_Id:
			return source.with_casters[:] if casters && len(source.with_casters) != 0 else source.order_by_id[:]
		case .By_Y:
			return source.order_by_y[:]
		}
	case Render_Image_Source:
		return source.order[:]
	}
	return nil
}

// Adds to `contents` what each of the source's render tiles shows, at
// its index, from `sources`. What it adds borrows the source and `sources`:
// valid until their next update.
@(private)
render_source_tile_contents :: proc(
	self: ^Render_Source,
	sources: ^map[Source_Key]Source_Tiles,
	contents: ^[dynamic]Maybe(Tile_Content),
) {
	switch &source in self {
	case Tile_Source:
		tiles, found := &sources[source.key]
		reserve(contents, len(contents) + len(source.render_tiles))
		for &tile in source.render_tiles {
			content: Maybe(Tile_Content)
			if found {
				if shown := source_tiles_contents_at(tiles, render_tile_data_id(&tile), tile.slot); shown != nil {
					content = Tile_Content(shown)
				}
			}
			append(contents, content)
		}
	case Render_Image_Source:
		render_image_source_tile_contents(&source, contents)
	}
}

// Has the source's origin take in `style_source`, as
// `render_source_update_with_transforms` does first, so that its tiles' cover
// is of that version: for a source another part of the update reads before the
// sources update. Borrows `style_source`: the source keeps a clone.
@(private)
render_source_update_origin :: proc(
	self: ^Render_Source,
	store: ^Tile_Store,
	style_source: ^mln_style.Source,
	parameters: ^Update_Parameters,
) {
	ts, is_tiles := &self.(Tile_Source)
	if !is_tiles {
		return
	}
	source := &store.sources[ts.key]
	if source == nil {
		return
	}
	map_ := map_settings(
		parameters.mode,
		parameters.pixel_ratio,
		&parameters.view,
		parameters.max_zoom,
		parameters.file_source,
	)
	defer source_map_settings_destroy(&map_)
	given := source_tiles_update_origin(source, style_source, &store.ctx, &map_, false)
	if cover, ok := given.?; ok {
		ts.max_zoom = cover.zoom_range.max
	}
	replaced := ts.prepared_origin
	ts.prepared_origin = Tile_Source_Prepared_Origin{mln_style.source_clone(style_source), given}
	if prepared, ok := &replaced.?; ok {
		mln_style.source_destroy(&prepared.source)
	}
}

@(private)
render_source_dump_debug_logs :: proc(self: ^Render_Source) {
	if source, ok := &self.(Render_Image_Source); ok {
		render_image_source_dump_debug_logs(source)
	}
}

@(private)
render_source_max_zoom :: proc(self: ^Render_Source) -> Maybe(u8) {
	source, ok := &self.(Tile_Source)
	return source.max_zoom if ok else nil
}

// Creates the render source of a style source through its type in `registry`,
// whose tiles, if it has any, `store` keeps. `ok` is false for a type that the
// registry lacks, which breaks the contract that a map and its renderer
// register the same types. Borrows `source`: the render source keeps a clone.
// Returns memory from `allocator`; free it with `render_source_destroy`.
@(private, require_results)
create :: proc(
	registry: ^Registry,
	source: ^mln_style.Source,
	store: ^Tile_Store,
	allocator := context.allocator,
) -> (
	render_source: Render_Source,
	ok: bool,
) {
	name := mln_style.source_info(source).name
	source_type := registry_source_type(registry, name)
	fmt.assertf(source_type != nil, "the renderer's registry has no source type '%s'", name)
	if source_type == nil {
		return {}, false
	}
	switch given in erased_source_type_supply(source_type, source, allocator) {
	case ^Erased_Origin:
		key := tile_store_add_source(store, strings.clone(mln_style.source_id(source), store.ctx.allocator), given)
		render_source = Tile_Source {
			base = {style_source = mln_style.source_clone(source)},
			key = key,
			render_tiles = make([dynamic]Render_Tile, allocator),
			order_by_id = make([dynamic]int, allocator),
			with_casters = make([dynamic]int, allocator),
			order_by_y = make([dynamic]int, allocator),
		}
	case Image_Of:
		render_source = render_image_source_make(mln_style.source_clone(source), given, allocator)
	}
	return render_source, true
}
