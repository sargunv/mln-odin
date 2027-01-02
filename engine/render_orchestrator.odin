package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// The orchestrator owns the render sources and the tile store their tiles
// are in, and turns what the store reports into the renderer's events.

// The jobs in flight per thread of the pool.
@(private = "file")
JOBS_PER_THREAD :: 2

// The jobs in flight on a pool without threads, whose host runs them
// between its own work.
@(private = "file")
JOBS_WITHOUT_THREADS :: 8

// Snapshot of the previous frame's draw-wide inputs, used to advance
// `Draw_Frame_Epochs` once per frame rather than per layer. Free it with
// `draw_frame_state_destroy`.
@(private)
Draw_Frame_State :: struct {
	view:                        View, // Owned.
	pixel_ratio_bits:            u32,
	renderable_size:             mln_gfx.Size,
	camera_moving:               bool,
	terrain:                     bool,
	composites_with_frame_depth: bool,
	ground:                      Maybe(Draw_Frame_State_Ground), // Owned.
	shadow_epoch:                u64,
}

// The ground the frame stood on, and the texture of its depth.
@(private)
Draw_Frame_State_Ground :: struct {
	elevation:     support.Weak(Terrain_Elevation), // Weak.
	depth_texture: Maybe(Texture_Key),
}

@(private)
draw_frame_state_destroy :: proc(self: ^Draw_Frame_State) {
	view_destroy(&self.view)
	if ground, ok := &self.ground.?; ok {
		support.weak_release(&ground.elevation)
	}
	self^ = {}
}

// The renderer's state between frames but what it draws with: the style's
// sources, tiles, layers and placements. A movable value, made by
// `render_orchestrator_make` and freed with `render_orchestrator_destroy`.
//
// What it owns comes from `allocator`, but for what its workers free and its
// events, which own memory from `support.process_allocator()`.
@(private)
Render_Orchestrator :: struct {
	registry:                  ^Registry, // Strong.
	// What the orchestrator and its stores reported since the renderer
	// last took them, oldest first.
	events:                    [dynamic]Renderer_Event, // Owned.
	zoom_history:              mln_style.Zoom_History,
	// How long the last update cross-fades for.
	cross_fade_duration:       time.Duration,
	// The still image request the last update was for, or 0.
	still_image:               Still_Image_Id,
	view:                      View, // Owned.

	// The sources' tiles, with the glyph and image stores their layouts
	// resolve through and the atlas they pack them into.
	tile_store:                Tile_Store, // Owned.
	// What the renderer has of the sprites that plugins draw.
	sprites:                   Sprite_Producers, // Owned.
	// The tiles the frame's layers draw, as their updates found them, each
	// layer's in a range of its own.
	found_tiles:               [dynamic]Found_Tile, // Owned.

	// The version of the style the last update drew, or nil before the first
	// and after `render_orchestrator_clear_data`: no layers, sources or images.
	style:                     ^mln_style.Shared_Style, // Strong.
	// The style's sources in id order, the order of the per-source pass.
	sources_by_id:             []mln_style.Source, // Owned: from `allocator`.
	// The render source of each of `sources_by_id`, at its index; nil for a
	// source whose type the registry lacks.
	render_sources:            [dynamic]Maybe(Render_Source), // Owned.
	// The render layers, in the style's order: a layer's index is its
	// place in the drawing order. A layer whose type has no render layer
	// has none.
	layers:                    [dynamic]^Render_Layer, // Owned; each an owned box.
	// Index mapping between `layers` and the style's layer list. Both stay
	// empty while `layers` is 1-to-1 with the layer list (the normal
	// case where every style layer has a render layer).
	render_to_style:           [dynamic]int, // Owned.
	style_to_render:           [dynamic]Maybe(int), // Owned.
	render_light:              Render_Light, // Owned.
	render_sky:                Maybe(Render_Sky), // Owned.

	// The placements of the layers that place, such as symbols.
	placements:                Placements, // Owned.
	background_layer_as_color: bool,
	// The center's longitude at the last update, which tells a wrap jump.
	longitude:                 f32,
	tile_cache_enabled:        bool,
	// Whether a frame of the current style was complete, after which the tiles'
	// replies have a budget in each frame.
	initial_load_complete:     bool,
	// The values of each source's visible layers, by the source's index in
	// `sources_by_id`.
	filtered_layers_by_source: [dynamic][dynamic]^Erased_Evaluated_Layer, // Owned; each Strong.
	// Whether a source's `filtered_layers_by_source` must be made again
	// before the source updates.
	source_filtered_dirty:     [dynamic]bool, // Owned.
	// The indexes in `layers` of each source's layers, by the source's
	// index in `sources_by_id`, in the style's order.
	layers_by_source:          [dynamic][dynamic]int, // Owned.
	// The indexes in `layers` of the layers whose type has no source, in the
	// style's order.
	no_source_layers:          [dynamic]int, // Owned.
	// The index in `sources_by_id` of each layer's source, by the layer's index
	// in `layers`; nil for a layer without a source, or whose source isn't in
	// the style.
	layer_source_index:        [dynamic]Maybe(int), // Owned.
	// The index of the placement participant of each layer's type, by the
	// layer's index in `layers`; nil for a type that doesn't place.
	layer_placement:           [dynamic]Maybe(int), // Owned.
	// Whether the tables from `filtered_layers_by_source` on must be made again.
	layer_maps_dirty:          bool,
	thread_pool:               Task_Group, // Owned.
	// Deferred drops (`render_orchestrator_destroy_on_workers`), kept in a lane of
	// their own so still images can drain them without waiting on unrelated tile
	// or glyph work.
	drops:                     Task_Group, // Owned.
	global_state:              ^mln_style.Shared_Global_State_Map, // Strong. May be nil.
	last_camera:               Maybe(mln_style.Camera_Context),
	host_expression_epochs:    ^Host_Expression_Epochs, // Strong.
	globe_depth_pass:          Globe_Depth_Pass, // Owned.
	sky_pass:                  Sky_Pass, // Owned.
	shadow_pass:               Shadow_Pass, // Owned.
	ground_shadow_pass:        Ground_Shadow_Pass, // Owned.
	terrain:                   Render_Terrain, // Owned.
	// The frame's stacks of draped layers, whose surfaces the translucent
	// pass draws among the layers; none without terrain.
	stacks:                    Drape_Stacks, // Owned.
	// The registry's routes of the version of the style the last update
	// drew.
	routing:                   Routing, // Owned.
	// The registry's feature transform attachments for the current style.
	transform_plan:            Transform_Planning, // Owned.
	// The shared targets, and the frame's routes and reads of them.
	shared:                    Shared_Targets, // Owned.
	// The storage of the last drawn frame's tile projections, which the
	// next frame's transform takes.
	tile_projections:          Tile_Projections, // Owned.
	// Frame-wide epochs and previous frame snapshot for retaining unchanged
	// layer draws across frames.
	draw_epochs:               Draw_Frame_Epochs,
	draw_frame_state:          Maybe(Draw_Frame_State), // Owned.

	// Last, so that they are destroyed after the fields above: the render
	// sources' tiles free their data on the thread pool (`destroy_on_workers`).
	_wait_for_thread_pool:     Task_Group, // Owned.
	_wait_for_destroys:        Task_Group, // Owned.
	allocator:                 runtime.Allocator, // Of the containers and their keys.
}

// Keeps the storage of `frame`'s tile projections, which drew, for the
// next frame. Takes ownership of `frame`.
@(private)
render_orchestrator_recycle_tile_projections :: proc(self: ^Render_Orchestrator, frame: Render_Frame) {
	frame := frame
	recycled := tile_projections_recycle(frame.transform.tile_projections)
	frame.transform.tile_projections = {}
	tile_projections_destroy(&self.tile_projections)
	self.tile_projections = recycled
	render_frame_destroy(&frame)
}

// Forces every layer to rebuild its draws on the next frame, e.g. after a
// failed frame submission.
@(private)
render_orchestrator_invalidate_layer_draws :: proc(self: ^Render_Orchestrator) {
	self.draw_epochs.base += 1
	if state, ok := &self.draw_frame_state.?; ok {
		draw_frame_state_destroy(state)
	}
	self.draw_frame_state = nil
}

// Invalidates cached offscreen passes (shadow depth and static ground depth)
// after a failed render or submission.
@(private)
render_orchestrator_invalidate_cached_passes :: proc(self: ^Render_Orchestrator) {
	shadow_pass_invalidate(&self.shadow_pass)
	render_terrain_invalidate_ground_depth(&self.terrain)
}

// An orchestrator whose background work runs in a group of its own on `pool`,
// which `render_orchestrator_destroy` waits for, and whose tiles and glyphs
// call `waker` for an update (see `renderer_with_glyph_cache`).
//
// Takes ownership of `local_glyphs` and of a strong reference to `glyph_cache`,
// `font_face_engine`, `registry` and `waker` each; `pool` is borrowed. Returns
// memory from `allocator`; free it with `render_orchestrator_destroy`.
@(private, require_results)
render_orchestrator_make :: proc(
	background_layer_as_color: bool,
	max_texture_size: u32,
	local_glyphs: Local_Glyphs,
	glyph_cache: ^Glyph_Cache,
	font_face_engine: ^Font_Face_Engine,
	registry: ^Registry,
	waker: ^Inbox_Waker,
	pool: ^Pool,
	allocator := context.allocator,
) -> Render_Orchestrator {
	context.allocator = allocator
	thread_pool := task_group_make(pool, allocator)
	drops := task_group_make(pool, allocator)
	glyph_store := glyph_store_make(
		local_glyphs,
		glyph_cache,
		task_group_clone(&thread_pool),
		font_face_engine,
		support.arc_clone(waker),
		allocator,
	)
	threads := pool_threads(pool)
	jobs := JOBS_WITHOUT_THREADS if threads == 0 else support.saturating_mul(JOBS_PER_THREAD, threads)
	pool_workers := pool_workers_make(task_group_clone(&thread_pool), jobs, allocator)
	tile_store := tile_store_make(
		pool_workers_create(pool_workers),
		glyph_store,
		image_store_default(allocator),
		max_texture_size,
		support.arc_clone(registry),
		task_group_clone(&drops),
		waker,
		allocator,
	)
	placements := placements_make(registry, allocator)
	light := support.arc_create(mln_style.Light{}, mln_style.light_destroy, allocator)
	return {
		registry = registry,
		events = make([dynamic]Renderer_Event, allocator),
		zoom_history = mln_style.ZOOM_HISTORY_DEFAULT,
		view = view_default(allocator),
		tile_store = tile_store,
		sprites = sprite_producers_make(allocator),
		placements = placements,
		found_tiles = make([dynamic]Found_Tile, allocator),
		render_sources = make([dynamic]Maybe(Render_Source), allocator),
		layers = make([dynamic]^Render_Layer, allocator),
		render_to_style = make([dynamic]int, allocator),
		style_to_render = make([dynamic]Maybe(int), allocator),
		render_light = render_light_make(light),
		background_layer_as_color = background_layer_as_color,
		tile_cache_enabled = true,
		filtered_layers_by_source = make([dynamic][dynamic]^Erased_Evaluated_Layer, allocator),
		source_filtered_dirty = make([dynamic]bool, allocator),
		layers_by_source = make([dynamic][dynamic]int, allocator),
		no_source_layers = make([dynamic]int, allocator),
		layer_source_index = make([dynamic]Maybe(int), allocator),
		layer_placement = make([dynamic]Maybe(int), allocator),
		layer_maps_dirty = true,
		tile_projections = tile_projections_default(allocator),
		_wait_for_thread_pool = task_group_clone(&thread_pool),
		_wait_for_destroys = task_group_clone(&drops),
		thread_pool = thread_pool,
		drops = drops,
		host_expression_epochs = support.arc_create(
			host_expression_epochs_default(allocator),
			host_expression_epochs_destroy,
			allocator,
		),
		globe_depth_pass = globe_depth_pass_default(allocator),
		ground_shadow_pass = ground_shadow_pass_default(allocator),
		terrain = render_terrain_default(allocator),
		transform_plan = transform_planning_default(allocator),
		shared = shared_targets_default(allocator),
		allocator = allocator,
	}
}

// Runs the tiles' jobs in `workers` (by default on the thread
// pool). The jobs in flight elsewhere run again there. Takes ownership of
// `workers`.
@(private)
render_orchestrator_set_tile_workers :: proc(self: ^Render_Orchestrator, workers: Remote_Workers) {
	tile_store_set_workers(&self.tile_store, remote_workers_create(workers))
}

// The first phase of a frame: brings the orchestrator to `update_parameters`
// and returns the frame for the encode, or `ok = false` for a still image that
// hasn't loaded yet, which isn't drawn.
//
// It applies what changed in the style since the version the last
// update drew, evaluates the layers, updates the sources' tiles and
// their feature state, chooses the layers the frame draws and gives
// them their tiles, places the symbols and brings the symbol buckets
// to the placement. The encode then changes none of this: it changes
// only what draws it on the GPU, uploading the tiles' atlas and
// buckets and making the layers' draws.
//
// Borrows `update_parameters`, and takes its own references to what it keeps.
// The caller owns `frame` (`render_frame_destroy`).
@(private, require_results)
render_orchestrator_update :: proc(
	self: ^Render_Orchestrator,
	update_parameters: ^Update_Parameters,
) -> (
	frame: Render_Frame,
	ok: bool,
) {
	context.allocator = self.allocator
	frame = render_frame_make(
		&update_parameters.view,
		update_parameters.camera_moving,
		update_parameters.time_point,
		self.allocator,
	)
	frame.background_color = update_parameters.clear_color
	tile_projections_destroy(&frame.transform.tile_projections)
	frame.transform.tile_projections = self.tile_projections
	self.tile_projections = tile_projections_default(self.allocator)
	last_camera, had_camera := self.last_camera.?
	camera_changed := had_camera && last_camera != view_camera_context(&update_parameters.view)
	clock := render_orchestrator_advance_clock(self, update_parameters)
	defer style_frame_clock_destroy(&clock)
	style := &update_parameters.style.style

	glyph_store_set_url(&self.tile_store.ctx.glyphs, mln_style.style_glyph_url(style))
	faces_changed := glyph_store_set_font_faces(
		&self.tile_store.ctx.glyphs,
		support.arc_clone(update_parameters.font_faces),
	)
	tile_store_set_file_source(&self.tile_store, file_source_retain(update_parameters.file_source))

	// What arrived for the tiles before the sources update, so that a
	// tile laid out since the last update renders in this one.
	budget_ingest :=
		clock.continuous &&
		update_parameters.still_image == 0 &&
		(self.initial_load_complete || update_parameters.camera_moving || camera_changed)
	tile_store_begin_update_ingest(&self.tile_store, budget_ingest)
	render_orchestrator_receive_tiles(self)
	self.tile_store.ingest_budget.used_in_update = true

	render_orchestrator_update_light_and_sky(self, style, &clock)
	frame.light = mln_style.light_properties_clone(&self.render_light.evaluated)
	if render_sky, has_sky := &self.render_sky.?; has_sky {
		frame.sky = mln_style.sky_properties_clone(&render_sky.evaluated)
	}

	// The previous sources may hold the last references to replaced
	// data, such as a GeoJSON source's index, which can take
	// milliseconds to free. The workers drop them once this update has
	// moved the render sources and their tiles to the new ones. Declared
	// before the diff, which holds previous sources too, so that it
	// drops after the diff. The previous version itself drops here, on
	// the render thread, with its layers and images.
	sources_changed := true
	previous_sources_drop: Destroy_On_Workers(^mln_style.Source_List)
	defer destroy_on_workers_destroy(&previous_sources_drop)
	if self.style != nil {
		previous_sources := self.style.style.sources
		sources_changed = previous_sources != style.sources
		if sources_changed {
			previous_sources_drop = {
				value       = support.arc_clone(previous_sources),
				thread_pool = task_group_clone(&self.drops),
				destroy_t   = source_list_release,
			}
		}
	}
	diff := mln_style.style_diff_between(&self.style.style if self.style != nil else nil, style, self.allocator)
	defer mln_style.style_diff_destroy(&diff)
	layer_changes, source_diff, image_diff := &diff.layers, &diff.sources, &diff.images
	previous_sources_by_id: Maybe([]mln_style.Source)
	if sources_changed {
		previous_sources_by_id = self.sources_by_id
		self.sources_by_id = mln_style.sources_by_id(style.sources, self.allocator)
	}
	style_changed := self.style != update_parameters.style
	previous := self.style
	if faces_changed || (style_changed && !(previous != nil && same_sprites(&previous.style, style))) {
		tile_store_set_sprites(&self.tile_store, mln_style.style_sprites(style))
	}
	self.style = support.arc_clone(update_parameters.style)
	support.arc_release(previous)
	layers := support.arc_clone(style.layers)
	defer support.arc_release(layers)

	render_orchestrator_apply_image_diff(self, image_diff, update_parameters.sprite_loaded)
	if dynamic_texture_atlas_set_frames(&self.tile_store.ctx.atlas, update_parameters.image_frames) {
		render_terrain_redraw_drapes(&self.terrain)
	}
	image_store_set_frames(&self.tile_store.ctx.images, update_parameters.image_frames)
	// The drapes' keys don't tell what the style's images draw.
	if images_version := self.tile_store.ctx.images.images_version; self.draw_epochs.images != images_version {
		render_terrain_redraw_drapes(&self.terrain)
		self.draw_epochs.images = images_version
	}

	render_orchestrator_apply_layer_changes(self, layer_changes, layers, &clock)
	if style_changed && (style.registry.parser.experimental_style || !routing_is_empty(&self.routing)) {
		routing := routing_of(style, proc(style_index: int, self: ^Render_Orchestrator) -> (index: int, ok: bool) {
				return render_orchestrator_render_index_of(self, style_index)
			}, self, self.allocator)
		routing_destroy(&self.routing)
		self.routing = routing
		// The frame's draws route only while the routing has routes.
		if routing_is_empty(&self.routing) {
			for layer in self.layers {
				render_layer_set_route(layer, nil)
			}
		}
	}
	feature_transforms := self.registry.feature_transforms[:]
	if len(feature_transforms) != 0 && style_changed {
		transform_plan := transform_planning_of(feature_transforms, style, self.allocator)
		transform_planning_destroy(&self.transform_plan)
		self.transform_plan = transform_plan
	}
	if self.layer_maps_dirty ||
	   sources_changed ||
	   layer_changes.order_changed ||
	   !mln_style.layer_changes_is_empty(layer_changes) {
		render_orchestrator_rebuild_layer_maps(self)
	}
	constants_mask_changed := render_orchestrator_evaluate_layers(self, layer_changes, &clock, self.allocator)
	defer delete(constants_mask_changed, self.allocator)
	render_orchestrator_apply_source_diff(self, previous_sources_by_id, source_diff, update_parameters)
	image_source_changed := false
	for &slot, i in self.render_sources {
		source := (&slot.?) or_continue
		id := mln_style.source_id(&self.sources_by_id[i])
		changed := render_source_set_image_frame(source, update_parameters.image_source_frames.image_frames[id])
		image_source_changed ||= changed
	}
	if image_source_changed {
		render_terrain_redraw_drapes(&self.terrain)
	}

	// A still image fails at the first resource error, and nothing
	// requests a failed resource again on its own: each new still image
	// retries them instead of waiting on them or rendering without them.
	new_still :=
		!clock.continuous && update_parameters.still_image != 0 && update_parameters.still_image != self.still_image
	tile_store_set_still_mode(&self.tile_store, !clock.continuous && update_parameters.still_image != 0, new_still)
	if new_still {
		self.still_image = update_parameters.still_image
		// A tile laid out without the glyphs of a failed range lays out
		// again, which requests the range again.
		tile_store_retry_failed(&self.tile_store)
	}
	view_destroy(&self.view)
	self.view = view_clone(&update_parameters.view)

	// When the view's center crosses the antimeridian, shift wrap-keyed
	// state across the tile store, terrain drapes, placements, and layers
	// before sources update their covers so fade timers and cached draws
	// carry across the jump.
	longitude := f32(view_world_copy_longitude(&update_parameters.view))
	wrap_delta := support.saturating_cast(i16, support.round((longitude - self.longitude) / 360.0))
	self.longitude = longitude
	if wrap_delta != 0 {
		tile_store_shift_rendered_wraps(&self.tile_store, wrap_delta)
		render_terrain_handle_wrap_jump(&self.terrain)
		placements_handle_wrap_jump(&self.placements, wrap_delta)
		for layer in self.layers {
			render_layer_handle_wrap_jump(layer, wrap_delta)
		}
	}

	// The terrain's cover is made of its DEM's, which the DEM's origin
	// makes of its source as the style has it now.
	if terrain := style.terrain; terrain != nil {
		if style_source := mln_style.style_source(style, terrain.source); style_source != nil {
			if source := render_orchestrator_render_source(self, terrain.source); source != nil {
				render_source_update_origin(source, &self.tile_store, style_source, update_parameters)
			}
		}
	}
	frame.terrain = render_terrain_update(&self.terrain, update_parameters, dem_tiles, self) != nil
	will_render := render_orchestrator_update_sources(
		self,
		update_parameters,
		layers,
		layer_changes,
		constants_mask_changed,
		&clock,
		&frame,
		self.allocator,
	)
	defer delete(will_render, self.allocator)
	if new_still {
		tile_store_retry_active_layer_resources(&self.tile_store)
	}
	grounded := render_terrain_bind(&self.terrain, dem_tiles, self, update_parameters, &self.events)

	when FEATURE_BENCH {
		observe_cover(&self.view, &self.tile_store)
	}

	// A synchronous source's tile laid out by its answer isn't in this
	// update's render tiles yet: the next update has it.
	answered := tile_store_drive(&self.tile_store)
	render_orchestrator_forward_store_events(self)
	if answered {
		append(&self.events, Renderer_Event_Invalidate{})
	}

	paint_resources_settled := true
	last_volume := -1
	#reverse for layer, index in self.layers {
		if will_render[index] && render_layer_geometry(layer) == .Volume && !render_layer_is_routed(layer) {
			last_volume = index
			break
		}
	}
	for layer, index in self.layers {
		renders := will_render[index]
		if evaluated := render_layer_base(layer).evaluated_properties;
		   renders && erased_layer_type_draws_heights(erased_evaluated_layer_entry(evaluated)) {
			range: Maybe(mln_style.Range(f32))
			if tiles := render_orchestrator_layer_source_tiles(self, index); tiles != nil {
				range = source_tiles_height_range(tiles, evaluated)
			}
			render_layer_set_height_range(layer, range, index < last_volume)
		}
		if render_layer_is_renderable(layer) != renders {
			render_layer_set_renderable(layer, renders)
		}
		settled := render_layer_update_paint_resources(layer, renders, new_still, {
			call = proc(env: rawptr, layer_type: ^Dynamic_Layer_Type, refs: []Draw_Resource_Ref) -> Held_Resources {
				return tile_store_hold_resources((^Tile_Store)(env), layer_type, refs)
			},
			env = &self.tile_store,
		})
		paint_resources_settled &&= settled
	}
	render_orchestrator_forward_store_events(self)

	// A frame whose camera would move on the terrain's current ground
	// isn't complete: the map answers the new ground with an update, and
	// a still image draws only the frame of an update that stands on it.
	frame.loaded =
		update_parameters.style_loaded &&
		!answered &&
		!tile_store_has_pending_replies(&self.tile_store) &&
		grounded &&
		paint_resources_settled &&
		render_orchestrator_is_loaded(self)
	if frame.loaded && !tile_store_waits_for_layer_images(&self.tile_store) {
		self.initial_load_complete = true
	}
	if !clock.continuous && !frame.loaded {
		render_frame_destroy(&frame)
		return {}, false
	}

	// The buckets whose vertex data the frame's feature state and symbol
	// placement change, which the draws that copied it copy again.
	changed_buckets := changed_buckets_default(self.allocator)
	defer changed_buckets_destroy(&changed_buckets)
	render_orchestrator_update_render_tiles(self, &frame, &changed_buckets)
	render_orchestrator_update_layer_tiles(self, update_parameters, &frame)

	frame.symbols_started = mln_style.clock_now(nil)
	placed := render_orchestrator_place(self, update_parameters, &frame)

	if _, now := frame.repaint.(Repaint_Now); !now && frame.loaded {
		// Ask the app to remove the unused images it added once the map
		// is fully loaded and there are no ongoing transitions.
		if image_store_exceeds_cache_size_limit(&self.tile_store.ctx.images) {
			used := tile_store_images_used(&self.tile_store, self.allocator)
			defer delete(used)
			image_store_reduce_memory_use(&self.tile_store.ctx.images, &used)
			extend_events(&self.events, tile_store_take_resource_events(&self.tile_store))
		}
	}

	// The buckets of the layers that place, and of those that draw
	// buckets other layers place, follow the placement.
	image_names_clear(&self.sprites.active)
	placements_update(
		&self.placements,
		&frame.transform.view,
		update_parameters.mode,
		placed,
		&self.tile_store.laid_buckets,
		&changed_buckets,
		&self.sprites.active,
	)
	if !changed_buckets_is_empty(&changed_buckets) {
		for layer in self.layers {
			render_layer_mark_changed(layer, &changed_buckets)
		}
		render_terrain_mark_changed(&self.terrain, &changed_buckets)
	}

	return frame, true
}

// Whether two versions of a style have the same sprites.
@(private = "file", require_results)
same_sprites :: proc(a, b: ^mln_style.Style) -> bool {
	if a.sprites == b.sprites {
		return true
	}
	of_a, of_b := mln_style.style_sprites(a), mln_style.style_sprites(b)
	if len(of_a) != len(of_b) {
		return false
	}
	for &sprite, i in of_a {
		mln_style.sprite_equal(&sprite, &of_b[i]) or_return
	}
	return true
}

// The tiles of the source `id`, nil if it has none: the `dem` of the terrain.
@(private = "file")
dem_tiles :: proc(id: string, self: ^Render_Orchestrator) -> ^Source_Tiles {
	return render_orchestrator_source_tiles(self, id)
}

// Runs on a worker.
@(private = "file")
source_list_release :: proc(list: ^^mln_style.Source_List) {
	support.arc_release(list^)
}

// Adds `more` to `events`, and takes ownership of it.
@(private = "file")
extend_events :: proc(events: ^[dynamic]Renderer_Event, more: [dynamic]Renderer_Event) {
	append(events, ..more[:])
	delete(more)
}

// Frees the sources and leaves none.
@(private = "file")
clear_sources_by_id :: proc(self: ^Render_Orchestrator) {
	sources_by_id_destroy(self.sources_by_id, self.allocator)
	self.sources_by_id = nil
}

// `allocator` is the one that `sources` came from.
@(private)
sources_by_id_destroy :: proc(sources: []mln_style.Source, allocator: runtime.Allocator) {
	support.destroy_all(sources, mln_style.source_destroy)
	delete(sources, allocator)
}

// Destroys the render sources and leaves none.
@(private = "file")
clear_render_sources :: proc(self: ^Render_Orchestrator) {
	for &slot in self.render_sources {
		if source, ok := &slot.?; ok {
			render_source_destroy(source)
		}
	}
	clear(&self.render_sources)
}

@(private)
render_orchestrator_clear_data :: proc(self: ^Render_Orchestrator) {
	context.allocator = self.allocator
	// The next update finds every layer, source and image added. The
	// global state, light and sky stay, so the next update doesn't
	// transition them again.
	style := self.style
	self.style = nil
	support.arc_release(style)
	self.initial_load_complete = false
	clear_sources_by_id(self)
	routing_destroy(&self.routing)
	transform_planning_destroy(&self.transform_plan)
	self.transform_plan = transform_planning_default(self.allocator)

	clear_render_sources(self)
	tile_store_clear(&self.tile_store)
	sprite_producers_clear(&self.sprites)
	render_orchestrator_leave_layers(self)

	placements_forget_buckets(&self.placements)

	image_store_clear(&self.tile_store.ctx.images)
	keep := mln_style.sorted_set_make(Font_Stack, font_stack_destroy, font_stack_cmp, self.allocator)
	defer mln_style.sorted_set_destroy(&keep)
	glyph_store_evict(&self.tile_store.ctx.glyphs, &keep)
	shadow_pass_clear(&self.shadow_pass)
	ground_shadow_pass_clear(&self.ground_shadow_pass)
	render_terrain_clear_data(&self.terrain, &self.events)
}

// Adds to `keys` the keys of the shaders the render layers that the
// last update draws are likely to draw with in frames on the globe if
// `globe`, over terrain if `terrain`, with shadows if `allow_shadows` and
// the style casts any, of those that haven't added them
// (`render_layer_add_shaders`), and those of the passes that the frames
// draw besides the layers. If `deferred`, those of the other visible layers
// follow, outside their zoom range or faded out at this zoom, so that a zoom
// to them doesn't wait for their shaders. A hidden layer, or one that the
// frame clears to rather than draws, adds them once an update draws it. The
// caller owns each key added.
@(private)
render_orchestrator_add_shaders :: proc(
	self: ^Render_Orchestrator,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	globe: bool,
	terrain: bool,
	allow_shadows: bool,
	deferred: bool,
	keys: ^[dynamic]mln_gfx.Shader_Key,
) {
	light := &self.render_light.evaluated
	light_casts :=
		allow_shadows &&
		mln_style.evaluated_uniform(&light.shadow_intensity) > 0.0 &&
		mln_style.evaluated_uniform(&light.intensity) > 0.0
	shadows := false
	if light_casts {
		shadows = terrain
		for layer in self.layers {
			shadows ||= render_layer_is_renderable(layer) && render_layer_casts_shadow(layer)
		}
	}
	lighting := mln_style.evaluated_uniform(&light.ground_lighting_mix) > 0.0
	env := Shader_Env {
		globe           = globe,
		terrain         = terrain,
		shadows         = shadows,
		ground_lighting = lighting,
	}
	for layer in self.layers {
		if render_layer_is_renderable(layer) {
			render_layer_add_shaders(layer, Resources{gpu = gpu, context_ = context_}, env, false, keys)
		}
	}
	frame_variant: mln_gfx.Projection_Variant = .Globe if globe else .Mercator
	if globe {
		append(keys, draw_context_shader_key(context_, &programs_globe_depth, {}, .Globe))
	}
	if shadows && !terrain {
		append(keys, draw_context_shader_key(context_, &programs_ground_shadow, {}, frame_variant))
	}
	if self.render_sky != nil {
		append(keys, draw_context_shader_key(context_, &programs_sky, {}, .Mercator))
		if globe {
			append(keys, draw_context_shader_key(context_, &programs_atmosphere, {}, .Globe))
		}
	}
	if terrain && (shadows || lighting) {
		append(keys, terrain_shader_key(context_, frame_variant, shadows, lighting))
	}
	if !deferred {
		return
	}

	if light_casts && !shadows {
		for layer in self.layers {
			if render_layer_is_visible(layer) && render_layer_casts_shadow(layer) {
				env.shadows = true
				break
			}
		}
	}
	// The layer that the frame clears to rather than draws.
	backdrop := -1
	if self.background_layer_as_color && !globe && !terrain && self.render_sky == nil {
		if index, drawn := render_orchestrator_render_index_of(self, 0); drawn {
			layer := self.layers[index]
			base := render_layer_base(layer)
			if mln_style.erased_layer_style_info(base.style).source == .None &&
			   !render_layer_is_renderable(layer) &&
			   base.evaluation.solid != nil {
				backdrop = index
			}
		}
	}
	for layer, index in self.layers {
		if index != backdrop && render_layer_is_visible(layer) {
			render_layer_add_shaders(layer, Resources{gpu = gpu, context_ = context_}, env, true, keys)
		}
	}
	if env.shadows && !shadows {
		if terrain {
			append(keys, terrain_shader_key(context_, frame_variant, true, lighting))
		} else {
			append(keys, draw_context_shader_key(context_, &programs_ground_shadow, {}, frame_variant))
		}
	}
}

// The caller owns the key.
@(private = "file", require_results)
terrain_shader_key :: proc(
	context_: ^Draw_Context,
	variant: mln_gfx.Projection_Variant,
	shadows, lighting: bool,
) -> mln_gfx.Shader_Key {
	key := draw_context_shader_key(context_, &programs_terrain, {}, variant)
	if shadows {
		key = mln_gfx.shader_key_with_define(key, TERRAIN_SHADOWS)
	}
	if lighting {
		key = mln_gfx.shader_key_with_define(key, TERRAIN_LIGHTING)
	}
	return key
}

// Whether the layer's style shows it, at whatever zoom it draws.
@(private = "file")
render_layer_is_visible :: proc(self: ^Render_Layer) -> bool {
	return mln_style.erased_layer_style_base(render_layer_base(self).style).visibility != .None
}

// Drops every render layer, and the shared targets.
@(private)
render_orchestrator_leave_layers :: proc(self: ^Render_Orchestrator) {
	context.allocator = self.allocator
	for layer in self.layers {
		render_layer_destroy(layer)
	}
	clear(&self.layers)
	clear(&self.render_to_style)
	clear(&self.style_to_render)
	render_orchestrator_drop_layer_maps(self)
	shared_targets_lose(&self.shared)
}

// Drops retained dynamic image frames and queued GPU copies on context loss.
@(private)
render_orchestrator_clear_gpu_frames :: proc(self: ^Render_Orchestrator) {
	sprite_producers_clear(&self.sprites)
	dynamic_texture_atlas_clear_frames(&self.tile_store.ctx.atlas)
	image_store_clear_frames(&self.tile_store.ctx.images)
	for &slot in self.render_sources {
		if source, ok := &slot.?; ok {
			render_source_clear_gpu_frames(source)
		}
	}
}

// The index in the style's layer list of `self.layers[render_index]`.
@(private, require_results)
render_orchestrator_style_index_of :: #force_inline proc(self: ^Render_Orchestrator, render_index: int) -> int {
	return render_index if len(self.style_to_render) == 0 else self.render_to_style[render_index]
}

// The index in `self.layers` of the layer at `style_index` in the style's layer
// list, if it has a render layer.
@(private, require_results)
render_orchestrator_render_index_of :: #force_inline proc(
	self: ^Render_Orchestrator,
	style_index: int,
) -> (
	index: int,
	ok: bool,
) {
	if len(self.style_to_render) == 0 {
		if style_index < len(self.layers) {
			return style_index, true
		}
		return
	}
	if style_index < len(self.style_to_render) {
		return self.style_to_render[style_index].?
	}
	return
}

// Takes in what arrived for the tiles, and starts the jobs that it
// makes ready.
@(private)
render_orchestrator_receive_tiles :: proc(self: ^Render_Orchestrator) {
	tile_store_receive(&self.tile_store)
	tile_store_drive(&self.tile_store)
	render_orchestrator_forward_store_events(self)
}

// Turns what the tile store and its image and glyph stores reported
// into the renderer's events.
@(private = "file")
render_orchestrator_forward_store_events :: proc(self: ^Render_Orchestrator) {
	extend_events(&self.events, tile_store_take_resource_events(&self.tile_store))
	events := tile_store_take_events(&self.tile_store)
	defer delete(events)
	for &event in events {
		switch &reported in event {
		case Store_Event_Changed:
			append(&self.events, Renderer_Event_Invalidate{})
		case Store_Event_Error:
			tile := strings.builder_make(context.temp_allocator)
			data_tile_id_format(&tile, reported.tile)
			error := strings.builder_make(context.temp_allocator)
			mln_style.error_format(&error, reported.error)
			support.log_event(
				.Error,
				LOG_TARGET_STYLE,
				"Failed to load a tile",
				{"tile", strings.to_string(tile)},
				{"source_id", reported.source},
				{"error", strings.to_string(error)},
			)
			// The renderer's events cross threads, so what they own is from
			// the process's allocator, unlike the store's.
			append(
				&self.events,
				Renderer_Event_Resource_Error(mln_style.error_clone(reported.error, support.process_allocator())),
			)
			// A failed tile is done loading, and its parents or
			// children may stand in for it, as when it changes: a
			// continuous map needs a frame to see that, or it never
			// reports that it finished loading. The error goes
			// first, so the still image it fails isn't rendered
			// again.
			append(&self.events, Renderer_Event_Invalidate{})
		case Store_Event_Action:
			append(
				&self.events,
				Renderer_Event_Tile_Action {
					op = reported.op,
					id = reported.tile,
					source_id = strings.clone(reported.source, support.process_allocator()),
				},
			)
		}
		store_event_destroy(&event, self.tile_store.ctx.allocator)
	}
}

// The index of source `id` in `self.sources_by_id` and `self.render_sources`.
@(private, require_results)
render_orchestrator_source_index_of :: proc(self: ^Render_Orchestrator, id: string) -> (index: int, found: bool) {
	return slice.binary_search_by(
		self.sources_by_id,
		id,
		proc(style_source: mln_style.Source, id: string) -> slice.Ordering {
			style_source := style_source
			return slice.cmp(mln_style.source_id(&style_source), id)
		},
	)
}

// The render source at `index`, nil if there is none. Borrowed: valid until a
// source is added or removed.
@(private, require_results)
render_orchestrator_render_source_at :: proc(self: ^Render_Orchestrator, index: int) -> ^Render_Source {
	if index >= len(self.render_sources) {
		return nil
	}
	return &self.render_sources[index].? or_else nil
}

// The render source of source `id`, nil if it has none. Borrowed: valid until a
// source is added or removed.
@(private, require_results)
render_orchestrator_render_source :: proc(self: ^Render_Orchestrator, id: string) -> ^Render_Source {
	index, found := render_orchestrator_source_index_of(self, id)
	return render_orchestrator_render_source_at(self, index) if found else nil
}

// The render source of `self.layers[layer_index]`, and its index; nil for a
// layer without one. Borrowed: valid until a source is added or removed.
@(private, require_results)
render_orchestrator_layer_render_source :: proc(
	self: ^Render_Orchestrator,
	layer_index: int,
) -> (
	source: ^Render_Source,
	source_index: int,
) {
	if layer_index >= len(self.layer_source_index) {
		return nil, 0
	}
	index, has_source := self.layer_source_index[layer_index].?
	return render_orchestrator_render_source_at(self, index) if has_source else nil, index
}

// The tiles of the source of `self.layers[layer_index]`, nil if it has none.
// Borrowed: valid until a source is added or removed.
@(private, require_results)
render_orchestrator_layer_source_tiles :: proc(self: ^Render_Orchestrator, layer_index: int) -> ^Source_Tiles {
	source, _ := render_orchestrator_layer_render_source(self, layer_index)
	return tiles_of_render_source(self, source)
}

// The tiles of source `id`, nil if it has none. Borrowed: valid until a source
// is added or removed.
@(private, require_results)
render_orchestrator_source_tiles :: proc(self: ^Render_Orchestrator, id: string) -> ^Source_Tiles {
	return tiles_of_render_source(self, render_orchestrator_render_source(self, id))
}

// The tiles of `source`, nil for one without, or for nil.
@(private = "file", require_results)
tiles_of_render_source :: proc(self: ^Render_Orchestrator, source: ^Render_Source) -> ^Source_Tiles {
	if source == nil {
		return nil
	}
	key, has_tiles := render_source_tiles(source)
	return &self.tile_store.sources[key] if has_tiles else nil
}

when ODIN_TEST {
	// The evaluated values of the layer `id`, nil for a layer that isn't there.
	// Borrowed: valid until the next update.
	@(private, require_results)
	render_orchestrator_layer_evaluated :: proc(self: ^Render_Orchestrator, id: string) -> ^Erased_Evaluated_Layer {
		for layer in self.layers {
			if render_layer_id(layer) == id {
				return render_layer_base(layer).evaluated_properties
			}
		}
		return nil
	}
}

@(private)
render_orchestrator_dump_debug_logs :: proc(self: ^Render_Orchestrator) {
	for &slot in self.render_sources {
		if source, ok := &slot.?; ok {
			render_source_dump_debug_logs(source)
		}
	}
	tile_store_dump_debug_logs(&self.tile_store)
}

// Merges `state` (borrowed) into the state of a feature of a source with tiles.
// `source_layer_id` is nil for a source without layers.
@(private)
render_orchestrator_set_feature_state :: proc(
	self: ^Render_Orchestrator,
	source_id: string,
	source_layer_id: Maybe(string),
	feature_id: string,
	state: ^mln_style.Feature_State,
) {
	if source := render_orchestrator_source_tiles(self, source_id); source != nil {
		source_feature_state_update_state(&source.info.feature_state, source_layer_id, feature_id, state)
	}
}

// The state of a feature, empty for a source without tiles. Returns memory from
// `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private, require_results)
render_orchestrator_feature_state :: proc(
	self: ^Render_Orchestrator,
	source_id: string,
	source_layer_id: Maybe(string),
	feature_id: string,
	allocator := context.allocator,
) -> mln_style.Feature_State {
	source := render_orchestrator_source_tiles(self, source_id)
	if source == nil {
		return feature_state_make(allocator)
	}
	return source_feature_state_state(&source.info.feature_state, source_layer_id, feature_id, allocator)
}

// Removes a key of a feature's state, a feature's whole state without
// `state_key`, or the state of a source layer's features without `feature_id`.
@(private)
render_orchestrator_remove_feature_state :: proc(
	self: ^Render_Orchestrator,
	source_id: string,
	source_layer_id: Maybe(string),
	feature_id: Maybe(string),
	state_key: Maybe(string),
) {
	if source := render_orchestrator_source_tiles(self, source_id); source != nil {
		source_feature_state_remove_state(&source.info.feature_state, source_layer_id, feature_id, state_key)
	}
}

@(private)
render_orchestrator_collect_placed_symbol_data :: proc(self: ^Render_Orchestrator, enable: bool) {
	placements_collect_placed_symbol_data(&self.placements, enable)
}

// Copies `language`; nil for the fonts' default forms.
@(private)
render_orchestrator_set_text_language :: proc(self: ^Render_Orchestrator, language: Maybe(string)) {
	changed := glyph_store_set_language(&self.tile_store.ctx.glyphs, language)
	if changed && self.style != nil && len(sprites_fonts(self.tile_store.ctx.images.sprites)) != 0 {
		tile_store_set_sprites(&self.tile_store, mln_style.style_sprites(&self.style.style))
	}
}

@(private)
render_orchestrator_set_tile_cache_enabled :: proc(self: ^Render_Orchestrator, enable: bool) {
	self.tile_cache_enabled = enable
	tile_store_set_cache_enabled(&self.tile_store, enable)
	if !enable {
		render_orchestrator_clear_offscreen(self)
	}
}

// Drops what the layers, their placement and the terrain keep for tiles that left
// the frame.
@(private = "file")
render_orchestrator_clear_offscreen :: proc(self: ^Render_Orchestrator) {
	context.allocator = self.allocator
	for layer in self.layers {
		render_layer_clear_offscreen(layer)
	}
	placements_clear_offscreen(&self.placements)
	render_terrain_clear_offscreen(&self.terrain)
}

@(private)
render_orchestrator_reduce_memory_use :: proc(self: ^Render_Orchestrator) {
	context.allocator = self.allocator
	render_orchestrator_drop_layer_maps(self)
	shrink(&self.filtered_layers_by_source)
	shrink(&self.source_filtered_dirty)
	shrink(&self.layers_by_source)
	shrink(&self.no_source_layers)
	shrink(&self.layer_source_index)
	shrink(&self.layer_placement)
	render_orchestrator_clear_offscreen(self)
	tile_store_reduce_memory_use(&self.tile_store)
	used := tile_store_images_used(&self.tile_store, self.allocator)
	defer delete(used)
	image_store_reduce_memory_use(&self.tile_store.ctx.images, &used)
	render_orchestrator_prune_sprites(self)
	extend_events(&self.events, tile_store_take_resource_events(&self.tile_store))
	append(&self.events, Renderer_Event_Invalidate{})
}

// Leaves the tables of the layers' sources and participants empty, which the
// next update makes again.
@(private = "file")
render_orchestrator_drop_layer_maps :: proc(self: ^Render_Orchestrator) {
	render_orchestrator_truncate_source_maps(self, 0)
	clear(&self.source_filtered_dirty)
	clear(&self.no_source_layers)
	clear(&self.layer_source_index)
	clear(&self.layer_placement)
	self.layer_maps_dirty = true
}

// Drops `layers_by_source` and `filtered_layers_by_source` past the first
// `count` sources.
@(private)
render_orchestrator_truncate_source_maps :: proc(self: ^Render_Orchestrator, count: int) {
	for len(self.layers_by_source) > count {
		delete(pop(&self.layers_by_source))
	}
	for len(self.filtered_layers_by_source) > count {
		layers := pop(&self.filtered_layers_by_source)
		filtered_layers_clear(&layers)
		delete(layers)
	}
}

// Releases the values, and leaves none.
@(private)
filtered_layers_clear :: proc(layers: ^[dynamic]^Erased_Evaluated_Layer) {
	for evaluated in layers {
		erased_evaluated_layer_release(evaluated)
	}
	clear(layers)
}

// Drops `value` on the renderer's workers instead of this thread.
// `render_orchestrator_destroy` waits for it.
//
// Takes ownership of `value`, which crosses threads; `destroy_t` destroys it,
// nil when `T` owns nothing.
@(private)
render_orchestrator_destroy_on_workers :: proc(self: ^Render_Orchestrator, value: $T, destroy_t: proc(value: ^T)) {
	destroy_on_workers(&self.drops, value, destroy_t)
}

// Waits for every deferred drop queued on the renderer's workers to
// finish.
@(private)
render_orchestrator_wait_for_destroys :: proc(self: ^Render_Orchestrator) {
	wait_for_group(&self.drops)
}

// What the render tiles of a source show, at their indexes, for the layers
// of a phase of the frame, which go through their sources in runs. Make it with
// `source_contents_default`; free it with `source_contents_destroy`.
@(private)
Source_Contents :: struct {
	source:   Maybe(int),
	// The store's tiles of the source, nil without any.
	tiles:    ^Source_Tiles, // Borrowed: valid until the phase ends.
	contents: [dynamic]Maybe(Tile_Content), // Owned; the contents are borrowed: valid until the phase ends.
}

// Of no source yet. Returns memory from `allocator`; free it with
// `source_contents_destroy`.
@(private, require_results)
source_contents_default :: proc(allocator := context.allocator) -> Source_Contents {
	return {contents = make([dynamic]Maybe(Tile_Content), allocator)}
}

@(private)
source_contents_destroy :: proc(self: ^Source_Contents) {
	delete(self.contents)
	self^ = {}
}

// What the render tiles of `source`, the render source at `index`, show, from
// `sources`; none for nil. Borrowed from `self`: valid until the next call.
// `self.tiles` is the source's.
@(private, require_results)
source_contents_of :: proc(
	self: ^Source_Contents,
	source: ^Render_Source,
	index: int,
	sources: ^map[Source_Key]Source_Tiles,
) -> []Maybe(Tile_Content) {
	if source == nil {
		return nil
	}
	if self.source != index {
		self.source = index
		clear(&self.contents)
		render_source_tile_contents(source, sources, &self.contents)
		key, has_tiles := render_source_tiles(source)
		self.tiles = &sources[key] if has_tiles else nil
	}
	return self.contents[:]
}

// What `self.layers[layer_index]`, a layer of the frame, draws from its source:
// the source's render tiles with what `contents` finds they show, among which it
// draws those of `self.found_tiles` that its update found; nil without a source.
// Borrowed: valid until the next call with `contents`, and until the found tiles
// or a source change.
@(private, require_results)
render_orchestrator_layer_source :: proc(
	self: ^Render_Orchestrator,
	layer_index: int,
	contents: ^Source_Contents,
) -> Maybe(Frame_Source_Tiles) {
	source, index := render_orchestrator_layer_render_source(self, layer_index)
	if source == nil {
		return nil
	}
	sources := &self.tile_store.sources
	return Frame_Source_Tiles {
		tiles = render_source_render_tiles(source),
		contents = source_contents_of(contents, source, index, sources),
		found = self.found_tiles[:],
		occluders = render_source_clip_occluders(source, sources),
	}
}

// Drops `value` on `thread_pool`, the orchestrator's workers, instead of this
// thread. `render_orchestrator_destroy` waits for it.
//
// Takes ownership of `value`, which crosses threads; `destroy_t` destroys it,
// nil when `T` owns nothing. The task that holds it is from
// `support.process_allocator()`, as a worker frees it.
@(private)
destroy_on_workers :: proc(thread_pool: ^Task_Group, value: $T, destroy_t: proc(value: ^T)) {
	task_group_spawn(
		thread_pool,
		support.job_make(
			Destroy_On_Workers_Task(T){value, destroy_t},
			proc(captured: ^Destroy_On_Workers_Task(T)) {},
			proc(captured: ^Destroy_On_Workers_Task(T)) {
				if captured.destroy_t != nil {
					captured.destroy_t(&captured.value)
				}
			},
			support.process_allocator(),
		),
	)
}

// The captures of the task that drops a value: its release drops the value,
// whether the task ran or not.
@(private = "file")
Destroy_On_Workers_Task :: struct($T: typeid) {
	value:     T, // Owned.
	destroy_t: proc(value: ^T),
}

// A value that `destroy_on_workers` drops once this drops
// (`destroy_on_workers_destroy`).
@(private = "file")
Destroy_On_Workers :: struct($T: typeid) {
	value:       Maybe(T), // Owned.
	thread_pool: Task_Group, // Owned.
	destroy_t:   proc(value: ^T), // Destroys a `T`; nil when it owns nothing.
}

// Hands the value to the workers, then gives up the group.
@(private = "file")
destroy_on_workers_destroy :: proc(self: ^Destroy_On_Workers($T)) {
	if value, ok := self.value.?; ok {
		destroy_on_workers(&self.thread_pool, value, self.destroy_t)
	}
	task_group_destroy(&self.thread_pool)
	self^ = {}
}

// Waits for the group's tasks, then gives up the group.
@(private = "file")
wait_and_destroy_group :: proc(self: ^Task_Group) {
	if self == nil || self.lane == nil {
		return
	}
	wait_for_group(self)
	task_group_destroy(self)
	self^ = {}
}

// Must not run on one of the pool's own workers.
@(private = "file")
wait_for_group :: proc(group: ^Task_Group) {
	waited := task_group_wait(group)
	assert(waited, "a task group was waited on from a task of its pool") // The renderer runs on no worker.
}

// Clears the render sources and the tile store, and waits for both groups,
// before it destroys the fields.
@(private)
render_orchestrator_destroy :: proc(self: ^Render_Orchestrator) {
	if self.allocator.procedure == nil {
		return
	}
	// The render sources and their tiles go before the wait, since
	// their data drops on the thread pool.
	clear_render_sources(self)
	tile_store_clear(&self.tile_store)
	sprite_producers_destroy(&self.sprites)
	wait_for_group(&self.thread_pool)
	wait_for_group(&self.drops)

	support.arc_release(self.registry)
	support.destroy_list(&self.events, renderer_event_destroy)
	view_destroy(&self.view)
	tile_store_destroy(&self.tile_store)
	delete(self.found_tiles)
	support.arc_release(self.style)
	clear_sources_by_id(self)
	delete(self.render_sources)
	for layer in self.layers {
		render_layer_destroy(layer)
	}
	delete(self.layers)
	delete(self.render_to_style)
	delete(self.style_to_render)
	render_light_destroy(&self.render_light)
	if render_sky, ok := &self.render_sky.?; ok {
		render_sky_destroy(render_sky)
	}
	placements_destroy(&self.placements)
	render_orchestrator_truncate_source_maps(self, 0)
	delete(self.filtered_layers_by_source)
	delete(self.source_filtered_dirty)
	delete(self.layers_by_source)
	delete(self.no_source_layers)
	delete(self.layer_source_index)
	delete(self.layer_placement)
	task_group_destroy(&self.thread_pool)
	task_group_destroy(&self.drops)
	support.arc_release(self.global_state)
	support.arc_release(self.host_expression_epochs)
	globe_depth_pass_destroy(&self.globe_depth_pass)
	sky_pass_destroy(&self.sky_pass)
	shadow_pass_destroy(&self.shadow_pass)
	ground_shadow_pass_destroy(&self.ground_shadow_pass)
	render_terrain_destroy(&self.terrain)
	drape_stacks_destroy(&self.stacks)
	routing_destroy(&self.routing)
	transform_planning_destroy(&self.transform_plan)
	shared_targets_destroy(&self.shared)
	tile_projections_destroy(&self.tile_projections)
	if state, ok := &self.draw_frame_state.?; ok {
		draw_frame_state_destroy(state)
	}
	wait_and_destroy_group(&self._wait_for_thread_pool)
	wait_and_destroy_group(&self._wait_for_destroys)
	self^ = {}
}
