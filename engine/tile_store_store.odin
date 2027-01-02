package mln_engine

import "base:runtime"
import "core:container/queue"
import "core:strings"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// The tile store owns every tiled source's tiles, the workers their jobs
// run on, the glyph and image stores and atlas their dependencies resolve
// through, and the inbox where what arrives for them waits.
//
// A tile's job lays out its data, or decodes its image, for one generation of
// its inputs. Each change of an input takes a new generation from the source's
// counter, and a reply applies only if it names the current one. A job that
// answers `Dependencies` waits until the stores have its glyphs and images,
// packed into the atlas, and runs again with their positions.

// Free it with `aux_resolution_destroy`.
@(private = "file")
Aux_Resolution :: union #no_nil {
	Aux_Resolution_Pending,
	[dynamic]Resolved_Aux_Tile, // Owned, with the tiles.
}

@(private = "file")
Aux_Resolution_Pending :: struct {}

@(private = "file")
aux_resolution_destroy :: proc(self: ^Aux_Resolution) {
	if tiles, ready := &self.([dynamic]Resolved_Aux_Tile); ready {
		resolved_aux_tiles_destroy(tiles)
	}
	self^ = {}
}

@(private = "file")
resolved_aux_tiles_destroy :: proc(tiles: ^[dynamic]Resolved_Aux_Tile) {
	support.destroy_all(tiles[:], resolved_aux_tile_destroy)
	delete(tiles^)
	tiles^ = nil
}

// What the replies that a frame takes in while the map moves may cost, of which it
// takes one at least: the time to decode them and show their tiles, and their upload
// units (`Tile_Update.upload_units`).
@(private = "file")
INGEST_TIME :: 2 * time.Millisecond
@(private = "file")
INGEST_UPLOAD_UNITS :: 32

// What of a frame's budget for replies is spent.
@(private)
Ingest_Budget :: struct {
	// Whether there is one. Otherwise every reply is taken as it arrives.
	enabled:          bool,
	replies:          int,
	upload_units:     int,
	elapsed:          time.Duration,
	// Whether an update took replies with it. The next one has a new budget, as no
	// frame may come of an update.
	used_in_update:   bool,
	// Whether the store reported the replies that are left as a change.
	notified_backlog: bool,
}

// Makes the budget whole again: a frame ended, or an update that no frame came of.
@(private)
ingest_budget_reset :: proc(self: ^Ingest_Budget) {
	self^ = {
		enabled = self.enabled,
	}
}

@(private = "file", require_results)
ingest_budget_is_exhausted :: proc(self: ^Ingest_Budget) -> bool {
	return(
		self.enabled &&
		self.replies > 0 &&
		(self.elapsed >= INGEST_TIME || self.upload_units >= INGEST_UPLOAD_UNITS) \
	)
}

// What the store reports to the renderer. An event owns what it holds, from the
// allocator of the store that reports it: free it with `store_event_destroy`.
@(private)
Store_Event :: union #no_nil {
	// A tile changed: the renderer needs a frame to show it.
	Store_Event_Changed,
	Store_Event_Error,
	Store_Event_Action,
}

@(private)
Store_Event_Changed :: struct {}

@(private)
Store_Event_Error :: struct {
	source: string, // Owned.
	tile:   Data_Tile_ID,
	error:  mln_style.Error, // Owned.
}

@(private)
Store_Event_Action :: struct {
	op:     Tile_Operation,
	tile:   Data_Tile_ID,
	source: string, // Owned.
}

// What the event holds came from `allocator`.
@(private)
store_event_destroy :: proc(self: ^Store_Event, allocator := context.allocator) {
	switch &event in self {
	case Store_Event_Changed:
	case Store_Event_Error:
		delete(event.source, allocator)
		mln_style.error_destroy(&event.error, allocator)
	case Store_Event_Action:
		delete(event.source, allocator)
	}
	self^ = {}
}

// The parts of the store a source's tiles work with. Free it with
// `store_context_destroy`.
@(private)
Store_Context :: struct {
	inbox:           Inbox_Sender, // Owned.
	jobs:            Jobs, // Owned.
	glyphs:          Glyph_Store, // Owned.
	images:          Image_Store, // Owned.
	atlas:           Dynamic_Texture_Atlas, // Owned.
	layer_resources: Layer_Resource_Store, // Owned.
	// The layer types that layout resource names resolve against.
	registry:        ^Registry, // Strong.
	// The renderer's workers, which free what tiles let go of.
	pool:            Task_Group, // Owned.
	// Where glyphs and layer resources load from.
	file_source:     ^File_Source, // Strong. Nil for none.
	events:          [dynamic]Store_Event, // Owned.
	// What the glyph, image and layer resource stores reported, in the
	// order they did.
	resource_events: [dynamic]Renderer_Event, // Owned.
	// The allocator of `events`, what they hold and `resource_events`, and of
	// what the store makes for its tiles.
	allocator:       runtime.Allocator,
}

@(private)
store_context_destroy :: proc(self: ^Store_Context) {
	inbox_sender_destroy(&self.inbox)
	jobs_destroy(&self.jobs)
	glyph_store_destroy(&self.glyphs)
	image_store_destroy(&self.images)
	dynamic_texture_atlas_destroy(&self.atlas)
	layer_resource_store_destroy(&self.layer_resources)
	support.arc_release(self.registry)
	task_group_destroy(&self.pool)
	file_source_release(self.file_source)
	support.destroy_list(&self.events, store_event_destroy, self.allocator)
	support.destroy_list(&self.resource_events, renderer_event_destroy)
	self^ = {}
}

@(private)
store_context_changed :: proc(self: ^Store_Context) {
	append(&self.events, Store_Event_Changed{})
}

// Copies `source` and `error`, which may live in temp memory.
@(private)
store_context_error :: proc(self: ^Store_Context, source: string, tile: Data_Tile_ID, error: mln_style.Error) {
	event := Store_Event_Error {
		source = strings.clone(source, self.allocator),
		tile   = tile,
		error  = mln_style.error_clone(error, self.allocator),
	}
	append(&self.events, event)
}

// Copies `source`.
@(private)
store_context_action :: proc(self: ^Store_Context, source: string, tile: Data_Tile_ID, op: Tile_Operation) {
	append(&self.events, Store_Event_Action{op = op, tile = tile, source = strings.clone(source, self.allocator)})
}

// Takes what the glyph, image and layer resource stores reported,
// after a call to one of them, so that their events keep the order they
// happened in.
@(private = "file")
store_context_collect_resource_events :: proc(self: ^Store_Context) {
	take :: proc(resource_events: ^[dynamic]Renderer_Event, events: [dynamic]Renderer_Event) {
		append(resource_events, ..events[:])
		delete(events)
	}
	take(&self.resource_events, take_all(&self.glyphs.events))
	take(&self.resource_events, take_all(&self.images.events))
	take(&self.resource_events, take_all(&self.layer_resources.events))
}

// The resources of `refs`, files of `layer_type`, at the same indexes. Returns
// memory from the store's allocator; free it with `held_resources_destroy`.
@(private, require_results)
store_context_hold_resources :: proc(
	self: ^Store_Context,
	layer_type: ^Dynamic_Layer_Type,
	refs: []Draw_Resource_Ref,
) -> Held_Resources {
	cx := Load_Cx {
		file_source = self.file_source,
		inbox       = &self.inbox,
	}
	held := layer_resource_store_hold(&self.layer_resources, layer_type, refs, &cx, self.allocator)
	store_context_collect_resource_events(self)
	return held
}

// The resources of the draw resources of the dynamic buckets in
// `contents`, which a tile is about to show.
@(private)
store_context_hold_contents_resources :: proc(self: ^Store_Context, contents: ^Contents) {
	geometry := contents_geometry(contents)
	if geometry == nil {
		return
	}
	layout_buckets_hold_resources(
		&geometry.result.layer_render_data,
		proc(layer_type: ^Dynamic_Layer_Type, urls: []Draw_Resource_Ref, self: ^Store_Context) -> Held_Resources {
			cx := Load_Cx {
				file_source = self.file_source,
				inbox       = &self.inbox,
			}
			return layer_resource_store_hold(&self.layer_resources, layer_type, urls, &cx, self.allocator)
		},
		self,
	)
	store_context_collect_resource_events(self)
}

// Restarts transiently failed draw resources held by `geometry`'s dynamic
// buckets, and re-reports cached permanent failures for the active still
// request.
@(private)
store_context_retry_contents_resources :: proc(self: ^Store_Context, geometry: ^Geometry_Contents) {
	layout_buckets_retry_resources(
		&geometry.result.layer_render_data,
		proc(held: ^Held_Resources, self: ^Store_Context) {
			cx := Load_Cx {
				file_source = self.file_source,
				inbox       = &self.inbox,
			}
			layer_resource_store_retry_held(&self.layer_resources, held, &cx)
		},
		self,
	)
	store_context_collect_resource_events(self)
}

// Re-reports cached permanent layout-resource failures for the active still
// request. Borrows `resources`.
@(private)
store_context_report_permanent_layer_resource_failures :: proc(self: ^Store_Context, resources: []^Layer_Resource) {
	layer_resource_store_report_permanent_failures(&self.layer_resources, resources)
	store_context_collect_resource_events(self)
}

// The stores' revisions, as `Dependency_Wait.revisions` keeps them.
@(private = "file")
store_context_revisions :: proc(self: ^Store_Context) -> [3]u64 {
	return {self.glyphs.revision, self.images.revision, self.layer_resources.revision}
}

// The resume of `waiting`'s job, once the stores have all it needs or know them
// missing: packed into the atlas. Until then `ok` is false. The resume takes
// over `waiting.needs` and the layer resources `waiting.wait` held, and shares
// `waiting.images`; the caller owns it (`resume_destroy`), and `waiting` stays
// valid to destroy.
@(private, require_results)
store_context_resolve :: proc(self: ^Store_Context, waiting: ^Waiting) -> (resume: Resume, ok: bool) {
	needs, wait := &waiting.needs, &waiting.wait
	if wait.revisions == store_context_revisions(self) {
		return {}, false
	}
	glyphs, has_glyphs := glyph_store_resolve(
		&self.glyphs,
		&needs.glyphs,
		&wait.glyphs,
		self.file_source,
		&self.inbox,
		.Text,
		self.allocator,
	)
	defer resolved_glyphs_destroy(&glyphs)
	store_context_collect_resource_events(self)
	cx := Load_Cx {
		file_source = self.file_source,
		inbox       = &self.inbox,
	}
	images: Resolved_Images
	failed_ranges, has_images := image_store_request_sprites(
		&self.images,
		&needs.images,
		&wait.images,
		&self.layer_resources,
		&cx,
		&self.glyphs,
		&wait.glyphs,
	)
	defer mln_style.sorted_set_destroy(&failed_ranges)
	if has_images {
		images, has_images = image_store_resolve(&self.images, &needs.images, &wait.images, self.allocator)
	}
	defer resolved_images_destroy(&images)
	store_context_collect_resource_events(self)
	layer_resources, has_layer_resources := layer_resource_store_resolve(
		&self.layer_resources,
		&needs.layer_resources,
		&wait.layer_resources,
		self.registry,
		&cx,
		self.allocator,
	)
	defer resolved_layer_resources_destroy(&layer_resources)
	store_context_collect_resource_events(self)
	if !has_glyphs || !has_images || !has_layer_resources {
		wait.revisions = store_context_revisions(self)
		return {}, false
	}

	// An image that lacks a face lays out again with the labels that do.
	for &range in mln_style.sorted_set_iter(&failed_ranges) {
		mln_style.sorted_set_insert(&glyphs.failed, glyph_ranges_range_clone(&range, self.allocator))
	}
	// The resume takes over all of both pages, and of `glyphs` and
	// `layer_resources` what is zeroed below.
	glyph_page, image_page := dynamic_texture_atlas_pack_tile(
		&self.atlas,
		&glyphs.glyphs,
		&glyphs.color_glyphs,
		&images.icons,
		&images.patterns,
		self.allocator,
	)
	failed_sprite := image_store_record_scales(&self.images, &needs.images, &image_page)
	missing_images := image_page_missing(&image_page, &needs.images, self.allocator)
	pattern_positions := make(Image_Positions, len(image_page.patterns), self.allocator)
	for id, &position in image_page.patterns {
		pattern_positions[strings.clone(id, self.allocator)] = image_position_clone(&position, self.allocator)
	}
	atlases := Tile_Atlases {
		glyphs             = glyph_page.lease,
		images             = image_page.lease,
		pattern_positions  = pattern_positions,
		contents_allocator = self.allocator,
	}
	resolved := Resolved {
		glyphs          = glyph_page.positions,
		shaping         = glyphs.shaping,
		icons           = image_page.icons,
		patterns        = image_page.patterns,
		missing_images  = missing_images,
		layer_resources = layer_resources.resources,
	}
	answer := Answer {
		resolved               = support.arc_create(resolved, resolved_destroy, self.allocator),
		atlases                = support.arc_create(atlases, tile_atlases_destroy, self.allocator),
		failed_glyphs          = glyphs.failed,
		failed_layer_resources = layer_resources.failed,
		held_layer_resources   = wait.layer_resources.held,
		atlas_overflowed       = glyph_page.overflowed,
		failed_sprite          = failed_sprite,
	}
	glyphs.shaping = {}
	glyphs.failed = {}
	layer_resources = {}
	wait.layer_resources.held = {}
	resume = Resume {
		known  = needs^,
		answer = answer,
		images = support.arc_clone(waiting.images),
	}
	needs^ = {}
	return resume, true
}

// What a source's tiles share. Free it with `source_info_destroy`.
@(private)
Source_Info :: struct {
	key:           Source_Key,
	id:            string, // Owned.
	// The kind of data the origin delivers.
	kind:          Tile_Kind,
	// Where the tiles get their data; nil only while one of its hooks has it.
	origin:        ^Erased_Origin, // Owned.
	// What the tiles covered as the origin last said, or nil while it
	// has nothing to make tiles from.
	cover:         Maybe(Cover),
	// Source layers with vertex heights. The origin can supply a range
	// before any tile loads. Otherwise layouts widen it as tiles arrive.
	height_ranges: map[string]mln_style.Range(f32), // Owned, with its keys.
	// How a raster-dem source's pixels encode elevations, as its origin
	// last set it.
	dem_encoding:  mln_style.Raster_Encoding,
	// Grows each time the tiles are all let go of: those after are of
	// another version of the source's data.
	data_version:  u64,
	// Loads and generations share it, so no two share a value:
	// `source_info_next` gives them.
	counter:       u64,
	// The tiles' jobs run on the render thread as soon as they're ready.
	synchronous:   bool,
	// Whether a plugin layer reads the source's raster tiles' texels, so that
	// their images decode to texels in memory, not to a bitmap that only the
	// GPU reads.
	raster_pixels: bool,
	// Whether an absent tile can need a permanent ancestor fallback.
	sparse:        bool,
	feature_state: Source_Feature_State, // Owned.
	// The allocator of `id`, and of the tiles `source_info_make_tile` makes.
	allocator:     runtime.Allocator,
}

// Takes ownership of `id`, which must come from `allocator`, and of `origin`.
// Free it with `source_info_destroy`.
@(private, require_results)
source_info_make :: proc(
	key: Source_Key,
	id: string,
	origin: ^Erased_Origin,
	allocator := context.allocator,
) -> Source_Info {
	return {
		key = key,
		id = id,
		kind = erased_origin_kind(origin),
		origin = origin,
		height_ranges = make(map[string]mln_style.Range(f32), allocator),
		dem_encoding = mln_style.Raster_Encoding_Mapbox{},
		sparse = true,
		feature_state = source_feature_state_make(allocator),
		allocator = allocator,
	}
}

@(private)
source_info_destroy :: proc(self: ^Source_Info) {
	delete(self.id, self.allocator)
	erased_origin_destroy(self.origin)
	source_info_clear_height_ranges(self)
	delete(self.height_ranges)
	source_feature_state_destroy(&self.feature_state)
	self^ = {}
}

// The bounds of the vertex heights of the source layer `layer`, which are zero
// if it had none. Borrowed: valid until the source's bounds change.
@(private, require_results)
source_info_height_range :: proc(self: ^Source_Info, layer: string) -> ^mln_style.Range(f32) {
	if layer not_in self.height_ranges {
		self.height_ranges[strings.clone(layer, self.allocator)] = {}
	}
	return &self.height_ranges[layer]
}

// Forgets the bounds of every source layer.
@(private)
source_info_clear_height_ranges :: proc(self: ^Source_Info) {
	for name in self.height_ranges {
		delete(name, self.allocator)
	}
	clear(&self.height_ranges)
}

@(private)
source_info_next :: proc(self: ^Source_Info) -> u64 {
	self.counter += 1
	return self.counter
}

// A new tile `id`, which its origin has yet to start; `ok` is false while the
// source has nothing to make tiles from. The caller owns the tile, whose memory
// comes from the source's allocator.
@(private, require_results)
source_info_make_tile :: proc(self: ^Source_Info, id: Data_Tile_ID, params: Layout_Params) -> (tile: Tile, ok: bool) {
	if self.cover == nil {
		return {}, false
	}
	generation := source_info_next(self)
	pipeline := pipeline_make(self.kind, self.dem_encoding, generation, params, self.allocator)
	return Tile{id = id, load = tile_store_loading_load_make(self.allocator), pipeline = pipeline}, true
}

@(private, require_results)
source_info_tile_key :: proc(self: ^Source_Info, tile: ^Tile) -> Job_Tile_Key {
	return {source = self.key, id = tile.id}
}

// The source of `key` and its tile `key.id`; `tile` is nil without one.
// Borrowed: valid until the map changes.
@(private = "file", require_results)
find :: proc(sources: ^map[Source_Key]Source_Tiles, key: Job_Tile_Key) -> (source: ^Source_Tiles, tile: ^Tile) {
	source = &sources[key.source]
	if source == nil {
		return nil, nil
	}
	return source, source_tiles_tile(source, key.id)
}

// The sprite plugins' images that layers ask for outside their tiles' layouts.
// Free it with `layer_images_destroy`.
@(private = "file")
Layer_Images :: struct {
	// What the layers of the last frame asked for.
	used:       Image_Names, // Owned.
	// Those of them that are yet to come.
	pending:    Image_Dependencies, // Owned.
	// Those that failed, and that the next still image asks for again, as it does
	// for the tiles'.
	failed:     Image_Dependencies, // Owned.
	wait:       Image_Wait, // Owned.
	// The wait for the glyphs of the images that are text.
	glyph_wait: Glyph_Wait, // Owned.
}

@(private = "file", require_results)
layer_images_make :: proc(allocator: runtime.Allocator) -> Layer_Images {
	return {
		used = make(Image_Names, allocator),
		pending = make(Image_Dependencies, allocator),
		failed = make(Image_Dependencies, allocator),
		glyph_wait = glyph_wait_default(allocator),
	}
}

@(private = "file")
layer_images_destroy :: proc(self: ^Layer_Images) {
	image_names_destroy(&self.used)
	image_dependencies_destroy(&self.pending)
	image_dependencies_destroy(&self.failed)
	image_wait_destroy(&self.wait)
	glyph_wait_destroy(&self.glyph_wait)
	self^ = {}
}

// Lets go of what the wait holds, as nothing is `pending` any more.
@(private = "file")
layer_images_end_wait :: proc(self: ^Layer_Images) {
	image_wait_destroy(&self.wait)
	self.glyph_wait.since = nil
	mln_style.sorted_set_clear(&self.glyph_wait.no_local)
}

@(private = "file")
layer_images_clear :: proc(self: ^Layer_Images) {
	image_names_clear(&self.used)
	image_dependencies_clear(&self.pending)
	image_dependencies_clear(&self.failed)
	layer_images_end_wait(self)
}

// Removes the images of `wants` that `used` lacks. Whether there were any.
@(private = "file")
remove_unused :: proc(wants: ^Image_Dependencies, used: ^Image_Names) -> bool {
	unused := make([dynamic]string, context.temp_allocator)
	for id in wants {
		if id not_in used {
			append(&unused, id)
		}
	}
	for id in unused {
		key, _ := delete_key(wants, id)
		delete(key, map_allocator(wants^))
	}
	return len(unused) > 0
}

// The tile store (file docs). A value that may move, but not while a placement
// or a tile's transition borrows it. Make it with `tile_store_make`, and free it
// with `tile_store_destroy`.
@(private)
Tile_Store :: struct {
	// The interface through which a placement reads the buckets of the tiles'
	// layouts.
	laid_buckets:    Laid_Buckets,
	sources:         map[Source_Key]Source_Tiles, // Owned.
	// The sources in the style's order, which orders the tiles' jobs within
	// a load order.
	order:           [dynamic]Source_Key, // Owned.
	next_source:     u64,
	cache_enabled:   bool,
	inbox:           Inbox, // Owned.
	// The replies to tiles' jobs that no frame had the budget for yet, in the
	// order they came.
	pending_replies: queue.Queue(Tile_Event_Reply), // Owned, with the bodies.
	ingest_budget:   Ingest_Budget,
	layer_images:    Layer_Images, // Owned.
	ctx:             Store_Context, // Owned.
}

// A store whose jobs run on `workers`, which frees on `pool` and calls `wake`
// when something arrives for its tiles. Takes ownership of `workers`, `glyphs`,
// `images`, `pool` and strong references to `registry` and `wake`. Returns
// memory from `allocator`; free it with `tile_store_destroy`.
@(private, require_results)
tile_store_make :: proc(
	workers: ^Tile_Workers,
	glyphs: Glyph_Store,
	images: Image_Store,
	max_texture_size: u32,
	registry: ^Registry,
	pool: Task_Group,
	wake: ^Inbox_Waker,
	allocator := context.allocator,
) -> Tile_Store {
	inbox := inbox_make(wake, allocator)
	ctx := Store_Context {
		inbox           = inbox_sender_clone(&inbox.sender),
		jobs            = jobs_make(workers, &inbox.sender, allocator),
		glyphs          = glyphs,
		images          = images,
		atlas           = dynamic_texture_atlas_make(max_texture_size, allocator),
		layer_resources = layer_resource_store_default(allocator),
		registry        = registry,
		pool            = pool,
		events          = make([dynamic]Store_Event, allocator),
		resource_events = make([dynamic]Renderer_Event, allocator),
		allocator       = allocator,
	}
	pending_replies: queue.Queue(Tile_Event_Reply)
	queue.init(&pending_replies, 0, allocator)
	return {
		laid_buckets = {vtable = &tile_store_laid_buckets_vtable},
		sources = make(map[Source_Key]Source_Tiles, allocator),
		order = make([dynamic]Source_Key, allocator),
		cache_enabled = true,
		inbox = inbox,
		pending_replies = pending_replies,
		layer_images = layer_images_make(allocator),
		ctx = ctx,
	}
}

// The tiles report nothing and their contents free on this thread, unlike
// `tile_store_remove_source`'s.
@(private)
tile_store_destroy :: proc(self: ^Tile_Store) {
	for _, &source in self.sources {
		source_tiles_destroy(&source)
	}
	delete(self.sources)
	delete(self.order)
	inbox_destroy(&self.inbox)
	for reply in queue.pop_front_safe(&self.pending_replies) {
		reply := reply
		reply_body_destroy(&reply.body)
	}
	queue.destroy(&self.pending_replies)
	layer_images_destroy(&self.layer_images)
	store_context_destroy(&self.ctx)
	self^ = {}
}

// The resources of `refs`, files held by a layer of `layer_type`, at the
// same indexes. Returns memory from the store's allocator; free it with
// `held_resources_destroy`.
@(private, require_results)
tile_store_hold_resources :: proc(
	self: ^Tile_Store,
	layer_type: ^Dynamic_Layer_Type,
	refs: []Draw_Resource_Ref,
) -> Held_Resources {
	return store_context_hold_resources(&self.ctx, layer_type, refs)
}

// Takes ownership of `file_source`, a strong reference, or nil for none.
@(private)
tile_store_set_file_source :: proc(self: ^Tile_Store, file_source: ^File_Source) {
	previous := self.ctx.file_source
	self.ctx.file_source = file_source
	file_source_release(previous)
}

// Runs the tiles' jobs in `workers`, where those in flight run again. Takes
// ownership of `workers`.
@(private)
tile_store_set_workers :: proc(self: ^Tile_Store, workers: ^Tile_Workers) {
	tile_store_drop_pending_replies(self)
	jobs_set_workers(&self.ctx.jobs, workers, &self.ctx.inbox)
	layer_resource_store_workers_replaced(&self.ctx.layer_resources)
	for _, &source in self.sources {
		it := source_tiles_updates(&source, &self.ctx)
		for tile in source_tiles_updates_next(&it) {
			if job := pipeline_in_flight(&tile.tile.pipeline); job != nil {
				tile_update_lane_lost(tile, job.lane)
			}
		}
	}
}

// Adds a source after the others in the style's order, whose tiles get
// their data from `origin`. Takes ownership of `id`, which must come from the
// store's allocator, and of `origin`.
@(private)
tile_store_add_source :: proc(self: ^Tile_Store, id: string, origin: ^Erased_Origin) -> Source_Key {
	self.next_source += 1
	key := Source_Key(self.next_source)
	source := source_tiles_make(source_info_make(key, id, origin, self.ctx.allocator), self.ctx.allocator)
	source_tiles_set_cache_enabled(&source, self.cache_enabled)
	self.sources[key] = source
	append(&self.order, key)
	return key
}

@(private)
tile_store_remove_source :: proc(self: ^Tile_Store, key: Source_Key) {
	if key in self.sources {
		_, source := delete_key(&self.sources, key)
		defer source_tiles_destroy(&source)
		source_tiles_clear_all(&source, &self.ctx)
	}
	for index := len(self.order) - 1; index >= 0; index -= 1 {
		if self.order[index] == key {
			ordered_remove(&self.order, index)
		}
	}
}

@(private)
tile_store_clear :: proc(self: ^Tile_Store) {
	layer_images_clear(&self.layer_images)
	tile_store_drop_pending_replies(self)
	order := take_all(&self.order)
	defer delete(order)
	for key in order {
		tile_store_remove_source(self, key)
	}
}

// Readies the buckets of the tiles of `render_tiles`, render tiles of
// the source `key`, for the frame's draws (`source_tiles_upload_at`).
@(private)
tile_store_upload :: proc(self: ^Tile_Store, key: Source_Key, render_tiles: []Render_Tile, context_: ^Draw_Context) {
	tiles := &self.sources[key]
	if tiles == nil {
		return
	}
	for &render_tile in render_tiles {
		source_tiles_upload_at(tiles, render_tile_data_id(&render_tile), render_tile.slot, &self.ctx.atlas, context_)
	}
}

// Shifts the world-copy wraps of every source's rendered entries and
// occluders when the camera's longitude wraps across the antimeridian.
@(private)
tile_store_shift_rendered_wraps :: proc(self: ^Tile_Store, wrap_delta: i16) {
	for _, &source in self.sources {
		source_tiles_shift_rendered_wraps(&source, wrap_delta)
	}
}

// What the store reported since the last call, oldest first. The caller owns the
// list and its events, which are from the store's allocator
// (`store_event_destroy`).
@(private, require_results)
tile_store_take_events :: proc(self: ^Tile_Store) -> [dynamic]Store_Event {
	return take_all(&self.ctx.events)
}

// What the glyph and image stores reported since the last call, oldest
// first. The caller owns the list, which is from the store's allocator, and each
// event (`renderer_event_destroy`).
@(private, require_results)
tile_store_take_resource_events :: proc(self: ^Tile_Store) -> [dynamic]Renderer_Event {
	store_context_collect_resource_events(&self.ctx)
	return take_all(&self.ctx.resource_events)
}

// Begins to take in the replies of an update: with the budget of a frame if
// `budgeted`, of which `tile_store_receive` calls since the last frame spent some, and
// else all of them.
@(private)
tile_store_begin_update_ingest :: proc(self: ^Tile_Store, budgeted: bool) {
	self.ingest_budget.enabled = budgeted
	if !budgeted || self.ingest_budget.used_in_update {
		ingest_budget_reset(&self.ingest_budget)
	}
}

// Whether there are replies that wait for a frame's budget.
@(private, require_results)
tile_store_has_pending_replies :: proc(self: ^Tile_Store) -> bool {
	return queue.len(self.pending_replies) > 0
}

@(private = "file")
tile_store_drop_pending_replies :: proc(self: ^Tile_Store) {
	for reply in queue.pop_front_safe(&self.pending_replies) {
		reply := reply
		jobs_replied(&self.ctx.jobs, &reply.id, reply.times)
		destroy_on_workers(&self.ctx.pool, reply.body, reply_body_destroy)
	}
}

// Takes in what arrived for the tiles, as far as the budget for their replies goes.
@(private)
tile_store_receive :: proc(self: ^Tile_Store) {
	glyph_store_update(&self.ctx.glyphs)
	store_context_collect_resource_events(&self.ctx)
	for event in inbox_next(&self.inbox) {
		tile_store_take(self, event)
	}
	sprites := self.ctx.layer_resources.sprites
	self.ctx.layer_resources.sprites = make([dynamic]Sprite_Reply, self.ctx.allocator)
	defer delete(sprites)
	for reply in sprites {
		image_store_receive_sprite(&self.ctx.images, reply)
	}
	tile_store_sprites_changed(self)
	for !ingest_budget_is_exhausted(&self.ingest_budget) {
		reply := queue.pop_front_safe(&self.pending_replies) or_break
		tile_store_take_tile_reply(self, reply, self.ingest_budget.enabled)
	}
	if tile_store_has_pending_replies(self) && !self.ingest_budget.notified_backlog {
		self.ingest_budget.notified_backlog = true
		changed := false
		for event in self.ctx.events {
			_, is_change := event.(Store_Event_Changed)
			changed ||= is_change
		}
		if !changed {
			store_context_changed(&self.ctx)
		}
	}
	layer_resource_store_sweep(&self.ctx.layer_resources)
	tile_store_glyphs_recovered(self)
	tile_store_layer_resources_recovered(self)
	tile_store_reconcile_aux_dependents(self)
}

// Lays out again the tiles that use the sprites that changed.
@(private = "file")
tile_store_sprites_changed :: proc(self: ^Tile_Store) {
	if len(self.ctx.images.changes) == 0 {
		return
	}
	changed := image_store_take_changes(&self.ctx.images)
	defer image_names_destroy(&changed)
	tile_store_images_changed(self, &changed)
}

// Takes the sprite plugins' collections of `sprites`, a new version of the
// style's. Borrows `sprites`.
@(private)
tile_store_set_sprites :: proc(self: ^Tile_Store, sprites: []mln_style.Sprite) {
	layer_images_clear(&self.layer_images)
	changed := image_store_set_sprites(&self.ctx.images, sprites, self.ctx.registry)
	defer image_names_destroy(&changed)
	if len(changed) != 0 {
		tile_store_images_changed(self, &changed)
	}
}

// Asks for the sprite plugins' images of `wants`, which a frame's layers use
// outside their tiles, such as standalone textures and the background's patterns,
// at `scale`. The next update starts on them. Lets go of those that only earlier
// frames asked for. Empties `wants`. Whether one is asked for first.
@(private, require_results)
tile_store_request_layer_images :: proc(self: ^Tile_Store, wants: ^Image_Dependencies, scale: u8) -> bool {
	images, layer := &self.ctx.images, &self.layer_images
	if images.sprites == nil {
		image_dependencies_clear(wants)
		layer_images_clear(layer)
		return false
	}
	discovered := false
	for id, want in wants {
		// A new use tries one that was missing again, even for a tile. One that goes on
		// must not.
		if !image_store_needs_sprite(images, id, scale, id not_in layer.used) {
			continue
		}
		asked, asks := layer.pending[id]
		discovered ||= !asks || asked.scale < scale
		if asks {
			layer.pending[id] = {want.icon, want.pattern, want.placement_only, scale}
		} else {
			image_dependencies_need(&layer.pending, id, {want.icon, want.pattern, want.placement_only, scale})
		}
	}
	image_names_clear(&layer.used)
	for id in wants {
		image_names_add(&layer.used, id)
	}
	image_dependencies_clear(wants)
	remove_unused(&layer.failed, &layer.used)
	if remove_unused(&layer.pending, &layer.used) {
		if len(layer.pending) == 0 {
			layer_images_end_wait(layer)
		} else {
			sprites_wait_retain(&layer.wait.sprites, &layer.pending)
		}
		layer_resource_store_sweep(&self.ctx.layer_resources)
	}
	return discovered
}

// Whether an image that a layer asked for outside its tiles is yet to come.
@(private, require_results)
tile_store_waits_for_layer_images :: proc(self: ^Tile_Store) -> bool {
	return len(self.layer_images.pending) != 0
}

// Starts on the images that the layers asked for, and ends the wait for them once
// each came or failed.
@(private = "file")
tile_store_resolve_layer_images :: proc(self: ^Tile_Store) {
	ctx, layer := &self.ctx, &self.layer_images
	if len(layer.pending) == 0 {
		return
	}
	cx := Load_Cx {
		file_source = ctx.file_source,
		inbox       = &ctx.inbox,
	}
	failed_ranges, settled := image_store_request_sprites(
		&ctx.images,
		&layer.pending,
		&layer.wait,
		&ctx.layer_resources,
		&cx,
		&ctx.glyphs,
		&layer.glyph_wait,
	)
	defer mln_style.sorted_set_destroy(&failed_ranges)
	if !settled {
		return
	}
	resolved, ok := image_store_resolve(&ctx.images, &layer.pending, &layer.wait, ctx.allocator)
	if !ok {
		return
	}
	resolved_images_destroy(&resolved)
	for id, want in layer.pending {
		lacks_face := !mln_style.sorted_set_is_empty(&failed_ranges) && image_store_image(&ctx.images, id) == nil
		if lacks_face || image_store_retryable_sprite(&ctx.images, id) {
			image_dependencies_need(&layer.failed, id, want)
		}
	}
	image_dependencies_clear(&layer.pending)
	layer_images_end_wait(layer)
	store_context_changed(ctx)
}

// Lays out again the tiles that lacked glyphs of a range that has
// loaded since it failed.
@(private = "file")
tile_store_glyphs_recovered :: proc(self: ^Tile_Store) {
	recovered := glyph_store_take_recovered(&self.ctx.glyphs)
	defer mln_style.sorted_set_destroy(&recovered)
	if mln_style.sorted_set_is_empty(&recovered) {
		return
	}
	for key in self.order {
		source := (&self.sources[key]) or_continue
		it := source_tiles_updates(source, &self.ctx)
		for tile in source_tiles_updates_next(&it) {
			tile_update_glyphs_recovered(tile, &recovered)
		}
	}
}

// Lays out again the tiles that laid out without a file that has loaded
// since it failed.
@(private = "file")
tile_store_layer_resources_recovered :: proc(self: ^Tile_Store) {
	recovered := layer_resource_store_take_recovered(&self.ctx.layer_resources)
	defer mln_style.sorted_set_destroy(&recovered)
	if mln_style.sorted_set_is_empty(&recovered) {
		return
	}
	for key in self.order {
		source := (&self.sources[key]) or_continue
		it := source_tiles_updates(source, &self.ctx)
		for tile in source_tiles_updates_next(&it) {
			tile_update_layer_resources_recovered(tile, &recovered)
		}
	}
}

// Takes in one event for the tiles. Takes ownership of `event`.
@(private = "file")
tile_store_take :: proc(self: ^Tile_Store, event: Tile_Event) {
	event := event
	// What a case hands on it leaves zero.
	defer tile_event_destroy(&event)
	switch &event in event {
	case Tile_Event_Load:
		source, asked := find(&self.sources, event.tile)
		if asked != nil && tile_store_loading_load_awaits(&asked.load, event.load) {
			if tile, ok := source_tiles_begin_update(source, event.tile.id, &self.ctx); ok {
				reply := event.reply
				event.reply = {}
				tile_update_receive(&tile, reply)
				source_tiles_end_update(source, &tile)
			}
		}
	case Tile_Event_Reply:
		reply := event
		event.body = {}
		switch id in reply.id {
		case Job_Id_Tile:
			if reply_body_is_failure(reply.body) {
				tile_store_take_tile_reply(self, reply, false)
			} else {
				queue.push_back(&self.pending_replies, reply)
			}
		case u64:
			tile_store_take_resource_reply(self, id, reply)
		}
	case Tile_Workers_Lane:
		jobs_lost(&self.ctx.jobs, event)
		layer_resource_store_lane_lost(&self.ctx.layer_resources, event)
		for _, &source in self.sources {
			it := source_tiles_updates(&source, &self.ctx)
			for tile in source_tiles_updates_next(&it) {
				if job := pipeline_in_flight(&tile.tile.pipeline); job != nil && job.lane == event {
					tile_update_lane_lost(tile, event)
				}
			}
		}
	case Remote_Event:
		remote := event
		event = {}
		if made, ok := jobs_receive(&self.ctx.jobs, remote); ok {
			tile_store_take(self, made)
		}
	case Tile_Event_Glyphs:
		result := event.result
		event.result = {}
		glyph_store_take_response(&self.ctx.glyphs, &event.font_stack, event.range, event.id, result)
		store_context_collect_resource_events(&self.ctx)
	case Tile_Event_Device_Fonts:
		faces := event.faces
		event.faces = {}
		glyph_store_take_device_fonts(&self.ctx.glyphs, &event.font_stack, faces)
		store_context_collect_resource_events(&self.ctx)
	case Tile_Event_Layer_Resource:
		result := event.result
		event.result = {}
		settled := layer_resource_store_take_response(&self.ctx.layer_resources, event.url, event.id, result)
		store_context_collect_resource_events(&self.ctx)
		if settled {
			store_context_changed(&self.ctx)
		}
	}
}

@(private = "file", require_results)
reply_body_is_failure :: proc(body: Reply_Body) -> bool {
	result, decoded := body.(^Job_Result)
	if !decoded || result == nil {
		return false
	}
	_, failed := result.(Job_Result_Failed)
	return failed
}

// Applies the reply to a tile's job, whose cost the budget counts if `budgeted`. Takes
// ownership of `reply`.
@(private = "file")
tile_store_take_tile_reply :: proc(self: ^Tile_Store, reply: Tile_Event_Reply, budgeted: bool) {
	reply := reply
	id, is_tile := job_id_tile(reply.id)
	if !jobs_replied(&self.ctx.jobs, &reply.id, reply.times) || !is_tile {
		destroy_on_workers(&self.ctx.pool, reply.body, reply_body_destroy)
		return
	}
	source, asked := find(&self.sources, id)
	job := pipeline_in_flight(&asked.pipeline) if asked != nil else nil
	if job == nil || job.id != reply.id {
		destroy_on_workers(&self.ctx.pool, reply.body, reply_body_destroy)
		return
	}
	in_cover := source_tiles_is_in_cover(source, id.id)
	started := mln_style.clock_now(nil) if budgeted else time.Tick{}
	tile, updates := source_tiles_begin_update(source, id.id, &self.ctx)
	if !updates {
		reply_body_destroy(&reply.body)
		return
	}
	tile_update_apply_reply(&tile, reply.lane, reply.id, reply.body)
	if in_cover && !pipeline_is_active(&tile.tile.pipeline) {
		tile_update_refresh_if_stale(&tile)
	}
	source_tiles_end_update(source, &tile)
	if budgeted {
		budget := &self.ingest_budget
		budget.replies += 1
		budget.elapsed += time.tick_diff(started, mln_style.clock_now(nil))
		budget.upload_units += tile.upload_units
	}
}

// Applies the reply to the layer resource store's job `id`. Takes ownership of `reply`.
@(private = "file")
tile_store_take_resource_reply :: proc(self: ^Tile_Store, id: u64, reply: Tile_Event_Reply) {
	reply := reply
	if !jobs_replied(&self.ctx.jobs, &reply.id, reply.times) {
		destroy_on_workers(&self.ctx.pool, reply.body, reply_body_destroy)
		return
	}
	result, decoded := jobs_decode(&self.ctx.jobs, reply.lane, reply.body, self.ctx.allocator)
	if !decoded {
		return
	}
	settled := layer_resource_store_take_decoded(&self.ctx.layer_resources, id, result)
	store_context_collect_resource_events(&self.ctx)
	if settled {
		store_context_changed(&self.ctx)
	}
}

// Resolves external auxiliary tile inputs for a target tile at `canonical`.
// Returns memory from `allocator`; free it with `aux_resolution_destroy`.
@(private = "file", require_results)
tile_store_resolve_aux_tiles :: proc(
	self: ^Tile_Store,
	style: ^Source_Style,
	canonical: mln_style.Canonical_Tile_ID,
	allocator := context.allocator,
) -> Aux_Resolution {
	external_aux := style.transforms.external_aux[:]
	if len(external_aux) == 0 {
		return make([dynamic]Resolved_Aux_Tile, allocator)
	}
	resolved := make([dynamic]Resolved_Aux_Tile, 0, len(external_aux), allocator)
	for aux_key in external_aux {
		known_empty := Resolved_Aux_Tile {
			source      = aux_key,
			known_empty = true,
		}
		aux_source, has_source := &self.sources[aux_key]
		if !has_source {
			append(&resolved, known_empty)
			continue
		}
		cover, has_cover := aux_source.info.cover.?
		if !has_cover || canonical.z < cover.zoom_range.min {
			append(&resolved, known_empty)
			continue
		}
		aux_z := min(canonical.z, cover.zoom_range.max)
		aux_canonical := canonical
		if aux_z != canonical.z {
			// Not `mln_style.canonical_tile_id_scaled_to`, which asserts a zoom
			// of at most 32: a source's can be past that.
			aux_canonical = data_tile_id_scaled_to(data_tile_id_from_canonical_tile_id(canonical), aux_z).canonical
		}
		if !source_tiles_contains_in_bounds(aux_source, aux_canonical) {
			append(&resolved, known_empty)
			continue
		}
		aux_tile := source_tiles_tile(aux_source, data_tile_id_make(aux_canonical.z, aux_canonical))
		if aux_tile == nil || !tile_is_settled(aux_tile) {
			resolved_aux_tiles_destroy(&resolved)
			return Aux_Resolution_Pending{}
		}
		loaded: ^Loaded_Geometry
		if layout := pipeline_layout(&aux_tile.pipeline); layout != nil {
			loaded, _ = &layout.data.?
		}
		if loaded == nil {
			append(&resolved, known_empty)
			continue
		}
		is_known_empty := tile_tile_data_is_known_empty(&loaded.data)
		data: Loaded_Geometry
		cut, is_cut := cut_of(canonical, aux_canonical.z)
		if canonical.z > aux_canonical.z && !is_known_empty && is_cut {
			ancestor := support.arc_create(
				ancestor_make(tile_tile_data_clone(&loaded.data), allocator),
				ancestor_destroy,
				allocator,
			)
			data = Loaded_Geometry {
				key = Data_Key{source = aux_key, tile = canonical, load = loaded.key.load},
				data = support.arc_create(cut_data_make(ancestor, cut, allocator), cut_data_destroy, allocator),
			}
		} else {
			data = loaded_geometry_clone(loaded)
		}
		append(&resolved, Resolved_Aux_Tile{source = aux_key, data = data, known_empty = is_known_empty})
	}
	return resolved
}

// Whether `new`, an auxiliary tile that a layout with `style` would read now,
// differs from the one it read last.
@(private = "file")
aux_changed :: proc(old: Aux_Snapshot, new_: ^Resolved_Aux_Tile, style: ^Source_Style) -> bool {
	new_key: Maybe(Data_Key)
	if loaded, ok := &new_.data.?; ok {
		new_key = loaded.key
	}
	if old.source != new_.source {
		return true
	}
	if old.data_key == new_key {
		return false
	}
	return(
		!(old.known_empty && new_.known_empty && !source_transforms_runs_on_empty_aux(style.transforms, new_.source)) \
	)
}

// Re-lays out cover tiles whose external auxiliary tile data has changed
// since their last layout attempt.
@(private = "file")
tile_store_reconcile_aux_dependents :: proc(self: ^Tile_Store) {
	To_Relayout :: struct {
		source:  Source_Key,
		tile_id: Data_Tile_ID,
	}
	to_relayout := make([dynamic]To_Relayout, context.temp_allocator)
	for target_key in self.order {
		source := (&self.sources[target_key]) or_continue
		source_style := source.style
		if source_style == nil || !source_transforms_has_external_aux(source_style.transforms) {
			continue
		}
		cover := source_tiles_cover(source)
		for tile in source_tiles_cover_next(&cover) {
			layout := pipeline_layout(&tile.pipeline)
			if layout == nil {
				continue
			}
			if _, queued := layout.work.(Layout_Work_Queued); queued || layout.data == nil {
				continue
			}
			style := layout.style
			if style == nil || !source_transforms_has_external_aux(style.transforms) {
				continue
			}
			resolution := tile_store_resolve_aux_tiles(self, style, tile.id.canonical, self.ctx.allocator)
			defer aux_resolution_destroy(&resolution)
			current := (&resolution.([dynamic]Resolved_Aux_Tile)) or_continue
			changed := len(layout.last_aux) != len(current)
			if !changed {
				for old, index in layout.last_aux {
					if aux_changed(old, &current[index], style) {
						changed = true
						break
					}
				}
			}
			if changed {
				append(&to_relayout, To_Relayout{target_key, tile.id})
			}
		}
	}
	for entry in to_relayout {
		source := (&self.sources[entry.source]) or_continue
		tile := source_tiles_begin_update(source, entry.tile_id, &self.ctx) or_continue
		tile_update_relayout(&tile)
		source_tiles_end_update(source, &tile)
	}
}

// Moves the tiles' work on, the view's first. Returns whether a tile of
// a synchronous source laid out.
@(private)
tile_store_drive :: proc(self: ^Tile_Store) -> bool {
	tile_store_reconcile_aux_dependents(self)
	image_store_sweep_sprites(&self.ctx.images)
	tile_store_resolve_layer_images(self)
	layer_resource_store_drive(&self.ctx.layer_resources, &self.ctx.jobs, &self.ctx.inbox)
	Work :: struct {
		order:        Tile_Load_Order,
		source_index: int,
		tile_id:      Data_Tile_ID,
	}
	tiles := make([dynamic]Work, context.temp_allocator)
	for key, index in self.order {
		source := (&self.sources[key]) or_continue
		for &slot in source_tiles_slots(source) {
			if tile_has_work(&slot.tile) {
				append(&tiles, Work{place_order(slot.place), index, slot.tile.id})
			}
		}
	}
	// By the load order, then the source's place in the style.
	mln_style.sort_by_key(tiles[:], proc(item: ^Work) -> u64 {
		return u64(u32(item.order)) << 32 | u64(item.source_index)
	})
	laid_out := false
	for work in tiles {
		id := work.tile_id
		source := (&self.sources[self.order[work.source_index]]) or_continue
		style: ^Source_Style
		if tile := source_tiles_tile(source, id); tile != nil {
			layout := pipeline_layout(&tile.pipeline)
			if layout != nil && layout.style != nil && source_transforms_has_external_aux(layout.style.transforms) {
				style = layout.style
			}
		}
		aux: Aux_Resolution
		defer aux_resolution_destroy(&aux)
		aux_tiles: []Resolved_Aux_Tile
		if style != nil {
			aux = tile_store_resolve_aux_tiles(self, style, id.canonical, self.ctx.allocator)
			ready := aux.([dynamic]Resolved_Aux_Tile) or_continue
			aux_tiles = ready[:]
		}
		if tile, ok := source_tiles_begin_update(source, id, &self.ctx); ok {
			tile_update_drive_with_aux(&tile, aux_tiles)
			laid_out |= tile.installed
			source_tiles_end_update(source, &tile)
		}
	}
	// The sprites and files that the tiles asked for.
	layer_resource_store_drive(&self.ctx.layer_resources, &self.ctx.jobs, &self.ctx.inbox)
	tile_store_sprites_changed(self)
	return laid_out
}

// Lays out again the tiles that the images in `changed`, added, removed
// or resized, touch.
@(private)
tile_store_images_changed :: proc(self: ^Tile_Store, changed: ^map[string]struct{}) {
	available := support.arc_clone(self.ctx.images.available_images)
	defer support.arc_release(available)
	for key in self.order {
		source := (&self.sources[key]) or_continue
		it := source_tiles_updates(source, &self.ctx)
		for tile in source_tiles_updates_next(&it) {
			tile_update_images_changed(tile, changed, &available.sorted_set)
		}
	}
}

// Retries the failed sprites, glyph ranges and tile loads.
@(private)
tile_store_retry_failed :: proc(self: ^Tile_Store) {
	for id, want in self.layer_images.failed {
		image_dependencies_need(&self.layer_images.pending, id, want)
	}
	image_dependencies_clear(&self.layer_images.failed)
	for key in self.order {
		source := (&self.sources[key]) or_continue
		glyphs := source_tiles_updates(source, &self.ctx)
		for tile in source_tiles_updates_next(&glyphs) {
			tile_update_retry_failed_images_and_glyphs(tile)
		}
		loads := source_tiles_updates(source, &self.ctx)
		for tile, slot in source_tiles_updates_next(&loads) {
			if !place_is_cached(slot.place) {
				tile_update_retry_failed_load(tile)
			}
		}
	}
}

// Updates whether the store is serving a still-image request so cached
// permanent layer-resource failures are re-reported on each new still
// request.
@(private)
tile_store_set_still_mode :: proc(self: ^Tile_Store, still: bool, new_request: bool) {
	layer_resource_store_set_still_mode(&self.ctx.layer_resources, still, new_request)
}

// Retries failed layout and draw resources of tiles in the active cover,
// after `update_sources` has reconciled which tiles are active vs cached.
@(private)
tile_store_retry_active_layer_resources :: proc(self: ^Tile_Store) {
	for key in self.order {
		source := (&self.sources[key]) or_continue
		it := source_tiles_updates(source, &self.ctx)
		for tile, slot in source_tiles_updates_next(&it) {
			if !place_is_cached(slot.place) {
				tile_update_retry_failed_layer_resources(tile)
				tile_update_retry_failed_draw_resources(tile)
			}
		}
	}
}

// The ids of the images that the tiles' layouts and the layers depend on. The
// caller frees the map, from `allocator`, with `delete`; its keys are borrowed from
// the tiles and the store: valid until one changes.
@(private, require_results)
tile_store_images_used :: proc(self: ^Tile_Store, allocator := context.allocator) -> map[string]struct{} {
	used := make(map[string]struct{}, allocator)
	for id in self.layer_images.used {
		used[id] = {}
	}
	for _, &source in self.sources {
		for &slot in source_tiles_slots(&source) {
			shown, under_way := tile_dependencies(&slot.tile)
			for deps in ([2]^Dependencies{shown, under_way}) {
				if deps == nil {
					continue
				}
				for id in deps.images {
					used[id] = {}
				}
			}
		}
	}
	return used
}

@(private, require_results)
tile_store_has_fading_tiles :: proc(self: ^Tile_Store) -> bool {
	for _, &source in self.sources {
		if source_tiles_has_fading_tiles(&source) {
			return true
		}
	}
	return false
}

// Whether a source's tile of the last update fades in or out.
@(private, require_results)
tile_store_has_tile_fades :: proc(self: ^Tile_Store) -> bool {
	for _, &source in self.sources {
		if source_tiles_has_tile_fades(&source) {
			return true
		}
	}
	return false
}

@(private)
tile_store_set_cache_enabled :: proc(self: ^Tile_Store, enable: bool) {
	self.cache_enabled = enable
	for _, &source in self.sources {
		source_tiles_set_cache_enabled(&source, enable)
	}
}

@(private)
tile_store_reduce_memory_use :: proc(self: ^Tile_Store) {
	// In the style's order, as the tiles let go of report it and an Odin map has
	// no stable one.
	for key in self.order {
		source := (&self.sources[key]) or_continue
		source.pitched_cache_high_water = 0
		source_tiles_cache_clear(source, &self.ctx)
	}
	glyph_store_reduce_memory_use(&self.ctx.glyphs)
}

@(private)
tile_store_dump_debug_logs :: proc(self: ^Tile_Store) {
	// In the style's order, as an Odin map has no stable one.
	for key in self.order {
		source := (&self.sources[key]) or_continue
		source_tiles_dump_debug_logs(source)
	}
	image_store_dump_debug_logs(&self.ctx.images)
	jobs_log_stats(&self.ctx.jobs)
}

when ODIN_TEST {
	@(private, require_results)
	tile_store_is_idle :: proc(self: ^Tile_Store) -> bool {
		return jobs_is_idle(&self.ctx.jobs) && !tile_store_has_pending_replies(self)
	}
}

@(private = "file", rodata)
tile_store_laid_buckets_vtable := Laid_Buckets_VTable {
	id     = tile_store_id,
	bucket = tile_store_bucket,
}

@(private = "file")
tile_store_id :: proc(self: ^Laid_Buckets, key: ^Bucket_Key) -> (id: Simple_Identity, ok: bool) {
	bucket := tile_store_bucket(self, key)
	if bucket == nil {
		return
	}
	return erased_bucket_id(bucket), true
}

@(private = "file")
tile_store_bucket :: proc(self: ^Laid_Buckets, key: ^Bucket_Key) -> ^Erased_Bucket {
	store := container_of(self, Tile_Store, "laid_buckets")
	source := &store.sources[key.source]
	if source == nil {
		return nil
	}
	contents := source_tiles_contents_at(source, key.tile, key.slot)
	if contents == nil {
		return nil
	}
	geometry := contents_geometry(contents)
	if geometry == nil {
		return nil
	}
	return layout_buckets_bucket(&geometry.result.layer_render_data, key.bucket)
}
