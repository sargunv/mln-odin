package mln_engine

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Style diffing, layer/source evaluation, tile updates, and placement.

// The keys whose values differ between two global state snapshots. Values
// of unchanged keys are copied verbatim between snapshots, so exact
// equality is sufficient here. Returns memory from `allocator`, copies of the
// keys included; free it with `mln_style.sorted_set_destroy`.
@(private = "file", require_results)
diff_global_state_keys :: proc(
	previous, current: ^mln_style.Global_State_Map,
	allocator := context.allocator,
) -> mln_style.Sorted_Set(string) {
	keys := mln_style.sorted_set_make(string, mln_style.value_object_destroy_key, allocator = allocator)
	it := mln_style.sorted_map_iter(current)
	for key, value in mln_style.sorted_map_iter_next(&it) {
		prev, held := mln_style.sorted_map_get(previous, key)
		if !held || !mln_style.feature_value_equal(prev, value) {
			mln_style.sorted_set_insert(&keys, strings.clone(key, allocator))
		}
	}
	for key in mln_style.sorted_map_keys(previous) {
		if !mln_style.sorted_map_contains_key(current, key) {
			mln_style.sorted_set_insert(&keys, strings.clone(key, allocator))
		}
	}
	return keys
}

// Takes ownership of `names`. Returns a strong reference, from `allocator`.
@(private = "file", require_results)
shared_names_create :: proc(
	names: mln_style.Sorted_Set(string),
	allocator := context.allocator,
) -> ^mln_style.Shared_Sorted_Set(string) {
	return support.arc_create(
		mln_style.Shared_Sorted_Set(string){sorted_set = names},
		mln_style.shared_sorted_set_destroy,
		allocator,
	)
}

// The names in `shared`, nil where it is nil.
@(private = "file", require_results)
names_of :: proc(shared: ^mln_style.Shared_Sorted_Set(string)) -> ^mln_style.Sorted_Set(string) {
	return &shared.sorted_set if shared != nil else nil
}

// Whether `layer` is visible and within its zoom range at `zoom`.
@(private = "file", require_results)
is_visible_at :: proc(layer: ^Render_Layer, zoom: f64) -> bool {
	style := mln_style.erased_layer_style_base(render_layer_base(layer).style)
	return style.visibility != .None && render_layer_supports_zoom(layer, zoom)
}

// The render layer of the layer `style`, from its type in `registry`. A type
// that the registry lacks breaks the contract that a map and its renderer
// register alike; the layer isn't drawn, and this returns nil.
//
// Borrows `style`: the layer takes a reference of its own. Returns memory from
// `allocator`; free it with `render_layer_destroy`.
@(private = "file", require_results)
create_render_layer :: proc(
	registry: ^Registry,
	style: ^mln_style.Erased_Layer_Style,
	allocator := context.allocator,
) -> ^Render_Layer {
	name := mln_style.erased_layer_style_type_name(style)
	render_layer: ^Render_Layer
	if layer_type := registry_layer_type(registry, name); layer_type != nil {
		defer erased_layer_type_release(layer_type)
		render_layer = erased_layer_type_create_render_layer(layer_type, style, allocator)
	}
	fmt.assertf(render_layer != nil, "the renderer's registry has no layer type '%s'", name)
	if render_layer == nil {
		support.log_event(.Error, LOG_TARGET_RENDER, "No render layer for the layer type", {"name", support.Str(name)})
	}
	return render_layer
}

// How an update evaluates and transitions the layers, the light and the
// sky. Free it with `style_frame_clock_destroy`.
@(private)
Style_Frame_Clock :: struct {
	// Whether the map is continuous; a still image doesn't transition.
	continuous:                 bool,
	zoom_changed:               bool,
	camera_changed:             bool,
	host_changed:               bool,
	// Host-dependent function names invalidated in this update, or nil for all.
	invalidated_host_functions: ^mln_style.Shared_Sorted_Set(string), // Strong.
	global_state_changed:       bool,
	// The global state keys whose values changed, if the update knows them; nil
	// otherwise.
	changed_global_state_keys:  ^mln_style.Shared_Sorted_Set(string), // Strong.
	// How a layer added in this update transitions: from nothing.
	added_layer_transition:     mln_style.Transition_Parameters, // Owned.
	// How a changed layer, light or sky transitions.
	transition:                 mln_style.Transition_Parameters, // Owned.
	// How the values that read a changed global state key transition,
	// where nothing else changed.
	global_state_transition:    Maybe(mln_style.Transition_Parameters), // Owned.
	evaluation:                 mln_style.Property_Evaluation_Parameters, // Owned.
}

@(private)
style_frame_clock_destroy :: proc(self: ^Style_Frame_Clock) {
	support.arc_release(self.invalidated_host_functions)
	support.arc_release(self.changed_global_state_keys)
	mln_style.transition_parameters_destroy(&self.added_layer_transition)
	mln_style.transition_parameters_destroy(&self.transition)
	if parameters, ok := &self.global_state_transition.?; ok {
		mln_style.transition_parameters_destroy(parameters)
	}
	mln_style.property_evaluation_parameters_destroy(&self.evaluation)
	self^ = {}
}

// Diffs two `Host_Expression_Epochs` snapshots. Returns whether they differ,
// and the invalidated names, where nil means all host functions: a new strong
// reference from `allocator`.
@(private = "file", require_results)
diff_host_expression_epochs :: proc(
	previous, current: ^Host_Expression_Epochs,
	allocator := context.allocator,
) -> (
	changed: bool,
	invalidated: ^mln_style.Shared_Sorted_Set(string),
) {
	if previous.all != current.all {
		return true, nil
	}
	names := mln_style.sorted_set_make(string, mln_style.value_object_destroy_key, allocator = allocator)
	it := mln_style.sorted_map_iter(&current.by_name)
	for name, epoch in mln_style.sorted_map_iter_next(&it) {
		if before, held := mln_style.sorted_map_get(&previous.by_name, name); !held || before^ != epoch^ {
			mln_style.sorted_set_insert(&names, strings.clone(name, allocator))
		}
	}
	if mln_style.sorted_set_is_empty(&names) {
		mln_style.sorted_set_destroy(&names)
		return false, nil
	}
	return true, shared_names_create(names, allocator)
}

// Ground-relative bounds in meters across `frame`'s visible layers and their
// active tiles' buckets: those of what stands on the ground, and those of source
// vertex heights, which may be far outside the scene that needs detailed shadows.
@(private, require_results)
render_orchestrator_content_elevation :: proc(
	self: ^Render_Orchestrator,
	frame: ^Render_Frame,
) -> (
	content, raised: mln_style.Range(f32),
) {
	for index in frame.layers {
		layer := self.layers[index]
		base := render_layer_base(layer)
		evaluation := base.evaluation
		content.min = support.min_num(content.min, evaluation.min_elevation)
		content.max = support.max_num(content.max, evaluation.max_elevation)
		bounds := &raised if render_layer_geometry(layer) == .Raised else &content
		bounds.min = support.min_num(bounds.min, base.elevation_bounds[0])
		bounds.max = support.max_num(bounds.max, base.elevation_bounds[1])
		if !evaluation.min_elevation_from_buckets {
			continue
		}
		if source := render_orchestrator_layer_source_tiles(self, int(index)); source != nil {
			lower_to_buckets(&content.min, source, base.style)
		}
	}
	return
}

// Lowers `min_` to the least elevation of the buckets that the tiles of
// `source`'s cover have for the layer of `style`.
@(private = "file")
lower_to_buckets :: proc(min_: ^f32, source: ^Source_Tiles, style: ^mln_style.Erased_Layer_Style) {
	layer_id := mln_style.erased_layer_style_base(style).id
	cover := source_tiles_cover(source)
	for tile in source_tiles_cover_next(&cover) {
		contents := tile_contents(tile)
		if contents == nil {
			continue
		}
		if bucket := contents_bucket(contents, style); bucket != nil {
			min_^ = support.min_num(min_^, erased_bucket_min_elevation(bucket, layer_id))
		}
	}
}

// Brings the feature state of the enabled sources' tiles to the
// sources', recording the buckets it changes in `changed_buckets`, and
// computes their tiles' matrices for the frame. A source that a layer
// of the frame draws in `Tile_Order.By_Y` sorts its tiles so.
@(private)
render_orchestrator_update_render_tiles :: proc(
	self: ^Render_Orchestrator,
	frame: ^Render_Frame,
	changed_buckets: ^Changed_Buckets,
) {
	// The indexes in `render_sources`.
	sorted_by_y := make([dynamic]int, context.temp_allocator)
	for index in frame.layers {
		source, source_idx := render_orchestrator_layer_render_source(self, int(index))
		if source != nil &&
		   render_layer_tile_order(self.layers[index]) == .By_Y &&
		   !slice.contains(sorted_by_y[:], source_idx) {
			append(&sorted_by_y, source_idx)
		}
	}

	for &slot in self.render_sources {
		render_source := (&slot.?) or_continue
		if !render_source_is_enabled(render_source) {
			continue
		}
		if key, has_tiles := render_source_tiles(render_source); has_tiles {
			if tiles, found := &self.tile_store.sources[key]; found {
				source_tiles_coalesce_feature_state(tiles, changed_buckets)
			}
		}
	}

	content, raised := render_orchestrator_content_elevation(self, frame)
	min_elevation := support.min_num(content.min, raised.min)
	if min_elevation < 0.0 {
		tile_projections := frame.transform.tile_projections
		frame.transform.tile_projections = {}
		view := view_with_min_content_elevation(&frame.transform.view, f64(min_elevation), self.allocator)
		transform_parameters_destroy(&frame.transform)
		frame.transform = transform_parameters_make(&view, self.allocator)
		tile_projections_destroy(&frame.transform.tile_projections)
		frame.transform.tile_projections = tile_projections
		view_destroy(&self.view)
		self.view = view
	}

	for &slot, source_idx in self.render_sources {
		render_source := (&slot.?) or_continue
		if render_source_is_enabled(render_source) {
			parameters := Render_Tile_Parameters {
				transform = &frame.transform,
				sort_by_y = slice.contains(sorted_by_y[:], source_idx),
			}
			render_source_update_render_tiles(render_source, &self.tile_store, &parameters)
		} else {
			render_source_release_render_data(render_source)
		}
	}
}

// Gives each layer of the frame its tiles, in the order it draws them,
// and the layers of the types that place to their participants.
@(private)
render_orchestrator_update_layer_tiles :: proc(
	self: ^Render_Orchestrator,
	update_parameters: ^Update_Parameters,
	frame: ^Render_Frame,
) {
	contents := source_contents_default(self.allocator)
	defer source_contents_destroy(&contents)
	clear(&self.found_tiles)
	placements_begin_frame(&self.placements)
	retain_offscreen := update_parameters.mode == .Continuous && self.tile_cache_enabled
	for index in frame.layers {
		index := int(index)
		render_layer := self.layers[index]
		// nil for a layer without one.
		source, source_idx := render_orchestrator_layer_render_source(self, index)
		source_contents := source_contents_of(&contents, source, source_idx, &self.tile_store.sources)
		occluders := render_source_clip_occluders(source, &self.tile_store.sources) if source != nil else nil
		parameters := Layer_Update_Parameters {
			view              = &frame.transform.view,
			update_parameters = update_parameters,
			source            = source,
			stored            = source_tiles_stored(contents.tiles if source != nil else nil),
			retain_offscreen  = retain_offscreen,
			contents          = source_contents,
			occluders         = occluders,
			images            = &self.tile_store.ctx.images,
			atlas             = &self.tile_store.ctx.atlas,
			placements        = &self.placements,
			found             = &self.found_tiles,
		}
		render_layer_update(render_layer, &parameters)
		if index >= len(self.layer_placement) {
			continue
		}
		participant := self.layer_placement[index].? or_continue
		if found, finds := render_layer_found(render_layer).?; finds && found.start == found.end {
			continue
		}
		tiles: Maybe(Frame_Source_Tiles)
		key: Maybe(Source_Key)
		if source != nil {
			tiles = Frame_Source_Tiles {
				tiles     = render_source_render_tiles(source),
				contents  = source_contents,
				found     = self.found_tiles[:],
				occluders = occluders,
			}
			if tiles_key, has_tiles := render_source_tiles(source); has_tiles {
				key = tiles_key
			}
		}
		placements_collect_for(&self.placements, participant, index, render_layer, tiles, key)
	}
}

// Advances the zoom history and the global state to the update's, and
// says how the update evaluates and transitions the layers. The caller owns the
// result (`style_frame_clock_destroy`).
@(private, require_results)
render_orchestrator_advance_clock :: proc(
	self: ^Render_Orchestrator,
	update_parameters: ^Update_Parameters,
) -> Style_Frame_Clock {
	context.allocator = self.allocator
	continuous := update_parameters.mode == .Continuous
	if !continuous {
		// Reset zoom history state.
		self.zoom_history.first = true
	}

	// A zoom crossing while nothing fades shows as ended.
	crossed_at := update_parameters.time_point if update_parameters.fades else nil
	zoom_changed := mln_style.zoom_history_update(&self.zoom_history, view_zoom(&update_parameters.view), crossed_at)

	style := &update_parameters.style.style
	style_transition: mln_style.Property_Transition
	host_transition := mln_style.HOST_TRANSITION_SETTINGS_DEFAULT
	if continuous {
		style_transition = style.transition
		host_transition = style.host_transition_settings
	}

	transition_duration :=
		style_transition.duration.? or_else (mln_style.DEFAULT_TRANSITION_DURATION if continuous else 0)

	new_global_state := support.arc_clone(style.global_state)
	global_state_changed := self.global_state != new_global_state
	changed_global_state_keys: ^mln_style.Shared_Sorted_Set(string)
	global_state_change: Maybe(mln_style.Global_State_Change)
	if global_state_changed && self.global_state != nil && new_global_state != nil {
		changed_keys := shared_names_create(
			diff_global_state_keys(
				&self.global_state.global_state_map,
				&new_global_state.global_state_map,
				self.allocator,
			),
			self.allocator,
		)
		changed_global_state_keys = support.arc_clone(changed_keys)
		global_state_change = mln_style.Global_State_Change {
			prior_state  = support.arc_clone(self.global_state),
			changed_keys = changed_keys,
		}
	}
	support.arc_release(self.global_state)
	self.global_state = new_global_state

	// A layer added this frame has shown nothing yet, so a global-state
	// change leaves it nothing to transition from.
	added_layer_transition := mln_style.Transition_Parameters {
		now        = update_parameters.time_point,
		transition = style_transition,
		easing     = host_transition.easing,
	}
	transition := added_layer_transition
	transition.global_state_change = global_state_change

	// Transitions the values that read a changed global-state key, where
	// nothing else changed.
	global_state_transition: Maybe(mln_style.Transition_Parameters)
	if transition.global_state_change != nil {
		parameters := mln_style.transition_parameters_clone(&transition)
		if change, ok := &parameters.global_state_change.?; ok {
			change.state_only = true
		}
		global_state_transition = parameters
	}

	// Patterns cross-fade once the map fades, for its fade duration or
	// else the style's transitions'.
	fade_duration := time.Duration(0)
	if continuous && update_parameters.fades {
		fade_duration = update_parameters.fade_duration.? or_else transition_duration
	}
	self.cross_fade_duration = fade_duration
	camera := view_camera_context(&update_parameters.view)
	last_camera, had_camera := self.last_camera.?
	camera_changed := !had_camera || last_camera != camera
	self.last_camera = camera

	host_changed := false
	invalidated_host_functions: ^mln_style.Shared_Sorted_Set(string)
	if self.host_expression_epochs != update_parameters.host_expression_epochs {
		host_changed, invalidated_host_functions = diff_host_expression_epochs(
			self.host_expression_epochs,
			update_parameters.host_expression_epochs,
			self.allocator,
		)
		support.arc_release(self.host_expression_epochs)
		self.host_expression_epochs = support.arc_clone(update_parameters.host_expression_epochs)
	}

	evaluation := mln_style.property_evaluation_parameters_with_zoom_history(
		self.zoom_history,
		update_parameters.time_point,
		fade_duration,
	)
	evaluation.zoom_changed = zoom_changed
	evaluation.camera = camera
	evaluation.camera_changed = camera_changed
	evaluation.host_changed = host_changed
	evaluation.invalidated_host_functions = support.arc_clone(invalidated_host_functions)
	evaluation.global_state = support.arc_clone(self.global_state)
	evaluation.global_state_changed = global_state_changed
	evaluation.changed_global_state_keys = support.arc_clone(changed_global_state_keys)

	return {
		continuous = continuous,
		zoom_changed = zoom_changed,
		camera_changed = camera_changed,
		host_changed = host_changed,
		invalidated_host_functions = invalidated_host_functions,
		global_state_changed = global_state_changed,
		changed_global_state_keys = changed_global_state_keys,
		added_layer_transition = added_layer_transition,
		transition = transition,
		global_state_transition = global_state_transition,
		evaluation = evaluation,
	}
}

// Transitions and evaluates the light and the sky, keeping the running
// transitions of a sky that changes.
@(private)
render_orchestrator_update_light_and_sky :: proc(
	self: ^Render_Orchestrator,
	style: ^mln_style.Style,
	clock: ^Style_Frame_Clock,
) {
	context.allocator = self.allocator
	light_changed := self.render_light.light != style.light

	if light_changed {
		previous := self.render_light.light
		self.render_light.light = support.arc_clone(style.light)
		support.arc_release(previous)
		render_light_transition(&self.render_light, &clock.transition)
	} else if parameters, ok := &clock.global_state_transition.?; ok {
		render_light_transition(&self.render_light, parameters)
	}

	light_deps := render_light_dependencies(&self.render_light)
	if light_changed ||
	   (clock.zoom_changed && .Zoom in light_deps) ||
	   (clock.camera_changed && .Camera in light_deps) ||
	   (clock.host_changed && .Host in light_deps) ||
	   (clock.global_state_changed && .Global_State in light_deps) ||
	   render_light_has_transition(&self.render_light) {
		clock.evaluation.layer_changed = light_changed
		clock.evaluation.has_crossfade = false
		render_light_evaluate(&self.render_light, &clock.evaluation)
		self.draw_epochs.light += 1
	}

	sky_changed := false
	sky := style.sky
	if sky != nil {
		render_sky, ok := &self.render_sky.?
		if !ok {
			self.render_sky = render_sky_make(support.arc_clone(sky))
			sky_changed = true
		} else if render_sky.sky != sky {
			previous := render_sky.sky
			render_sky.sky = support.arc_clone(sky)
			support.arc_release(previous)
			render_sky_transition(render_sky, &clock.transition)
			sky_changed = true
		} else if parameters, state_changed := &clock.global_state_transition.?; state_changed {
			render_sky_transition(render_sky, parameters)
		}
	} else if render_sky, ok := &self.render_sky.?; ok {
		render_sky_destroy(render_sky)
		self.render_sky = nil
		sky_changed = true
	}

	if render_sky, ok := &self.render_sky.?; ok {
		sky_deps := render_sky_dependencies(render_sky)
		if sky_changed ||
		   (clock.zoom_changed && .Zoom in sky_deps) ||
		   (clock.camera_changed && .Camera in sky_deps) ||
		   (clock.host_changed && .Host in sky_deps) ||
		   (clock.global_state_changed && .Global_State in sky_deps) ||
		   render_sky_has_transition(render_sky) {
			clock.evaluation.layer_changed = sky_changed
			clock.evaluation.has_crossfade = false
			render_sky_evaluate(render_sky, &clock.evaluation)
		}
	}
}

// Adding or removing an image changes the layout of the tiles whose
// dependencies name it, and updating one does when more than its pixels
// change. An update of the same size patches its atlas bins.
@(private)
render_orchestrator_apply_image_diff :: proc(
	self: ^Render_Orchestrator,
	image_diff: ^mln_style.Item_Changes(^mln_style.Style_Image),
	sprite_loaded: bool,
) {
	images := &self.tile_store.ctx.images
	image_store_begin_update(images)
	// The ids are borrowed from `image_diff`.
	relayout_images := make(map[string]struct{}, self.allocator)
	defer delete(relayout_images)
	for id in mln_style.sorted_map_keys(&image_diff.removed) {
		image_store_remove_image(images, id)
		relayout_images[id] = {}
	}
	for image in mln_style.sorted_map_values(&image_diff.added) {
		image_store_add_image(images, support.arc_clone(image))
		relayout_images[image.id] = {}
	}
	patched := mln_style.sorted_map_values(&image_diff.changed)
	for image in patched {
		if image_store_update_image(images, support.arc_clone(image)) {
			relayout_images[image.id] = {}
		}
	}
	image_store_set_loaded(images, sprite_loaded)
	for image in patched {
		dynamic_texture_atlas_patch_image(&self.tile_store.ctx.atlas, image)
	}
	if len(relayout_images) != 0 {
		tile_store_images_changed(&self.tile_store, &relayout_images)
	}
}

// Makes, removes and restyles the render layers for the layers that
// changed, and puts them in the style's order.
@(private)
render_orchestrator_apply_layer_changes :: proc(
	self: ^Render_Orchestrator,
	layer_changes: ^mln_style.Layer_Changes,
	layers: ^mln_style.Layer_List,
	clock: ^Style_Frame_Clock,
) {
	context.allocator = self.allocator
	new_layers := layers.layers[:]
	if layer_changes.order_changed {
		// nil where a layer was taken.
		old_layers := take_all(&self.layers)
		old_style_to_render := take_all(&self.style_to_render)
		defer delete(old_style_to_render)
		clear(&self.render_to_style)

		old_indices := mln_style.layer_changes_old_indices(layer_changes)
		assert(len(old_indices) == len(new_layers))

		// Extract retained layers first, then drop removed/replaced render
		// layers before constructing replacements with the same layer id.
		retained := make([dynamic]^Render_Layer, 0, len(old_indices), self.allocator)
		defer delete(retained)
		for old_index in old_indices {
			taken: ^Render_Layer
			if old_style_idx, ok := old_index.?; ok {
				idx: Maybe(int) = old_style_idx
				if len(old_style_to_render) != 0 {
					idx = old_style_to_render[old_style_idx] if old_style_idx < len(old_style_to_render) else nil
				}
				if at, has_layer := idx.?; has_layer && at < len(old_layers) {
					taken = old_layers[at]
					old_layers[at] = nil
				}
			}
			append(&retained, taken)
		}
		for layer in old_layers {
			render_layer_destroy(layer)
		}
		delete(old_layers)

		next_layers := make([dynamic]^Render_Layer, 0, len(new_layers), self.allocator)
		render_to_style := make([dynamic]int, self.allocator)
		style_to_render := make([dynamic]Maybe(int), self.allocator)

		for &layer, new_idx in new_layers {
			render_layer: ^Render_Layer
			if new_idx < len(retained) {
				render_layer = retained[new_idx]
				retained[new_idx] = nil
			}
			// Otherwise a retained style layer whose type had no render layer.
			if render_layer == nil && (new_idx >= len(old_indices) || old_indices[new_idx] == nil) {
				render_layer = create_render_layer(self.registry, layer.style, self.allocator)
				if render_layer != nil {
					render_layer_transition(render_layer, &clock.added_layer_transition)
				}
			}
			if render_layer != nil {
				render_idx := len(next_layers)
				append(&next_layers, render_layer)
				if len(style_to_render) != 0 {
					append(&render_to_style, new_idx)
					append(&style_to_render, render_idx)
				}
			} else {
				// A layer type without a render layer is skipped.
				if len(style_to_render) == 0 {
					clear(&render_to_style)
					reserve(&style_to_render, len(new_layers))
					for index in 0 ..< len(next_layers) {
						append(&render_to_style, index)
						append(&style_to_render, index)
					}
				}
				append(&style_to_render, nil)
			}
		}

		delete(self.layers)
		self.layers = next_layers
		delete(self.render_to_style)
		self.render_to_style = render_to_style
		delete(self.style_to_render)
		self.style_to_render = style_to_render
	}

	// Update render layers for changed layers.
	for changed in mln_style.layer_changes_changed(layer_changes) {
		new_idx, change := changed.index, changed.change
		if !mln_style.layer_change_restyles(change) {
			continue
		}
		render_idx, has_layer := render_orchestrator_render_index_of(self, new_idx)
		if has_layer && new_idx < len(new_layers) {
			render_layer_restyle(self.layers[render_idx], &clock.transition, new_layers[new_idx].style)
		}
	}

	if layer_changes.order_changed || !mln_style.layer_changes_is_empty(layer_changes) {
		styles := make([dynamic]^mln_style.Erased_Layer_Style, 0, len(new_layers), context.temp_allocator)
		for &layer in new_layers {
			append(&styles, layer.style)
		}
		font_stacks := mln_style.font_stacks(styles[:], self.allocator)
		defer mln_style.sorted_set_destroy(&font_stacks)
		for font in sprites_fonts(self.tile_store.ctx.images.sprites) {
			mln_style.sorted_set_insert(&font_stacks, font_stack_make(font, self.allocator))
		}
		glyph_store_evict(&self.tile_store.ctx.glyphs, &font_stacks)
	}
}

// Makes the tables of the layers' sources and placement participants again.
@(private)
render_orchestrator_rebuild_layer_maps :: proc(self: ^Render_Orchestrator) {
	source_count := len(self.sources_by_id)
	render_orchestrator_truncate_source_maps(self, source_count)
	for &indexes in self.layers_by_source {
		clear(&indexes)
	}
	for len(self.layers_by_source) < source_count {
		append(&self.layers_by_source, make([dynamic]int, self.allocator))
	}
	for len(self.filtered_layers_by_source) < source_count {
		append(&self.filtered_layers_by_source, make([dynamic]^Erased_Evaluated_Layer, self.allocator))
	}
	resize(&self.source_filtered_dirty, source_count)
	slice.fill(self.source_filtered_dirty[:], true)

	clear(&self.no_source_layers)
	clear(&self.layer_source_index)
	reserve(&self.layer_source_index, len(self.layers))
	clear(&self.layer_placement)
	reserve(&self.layer_placement, len(self.layers))

	for layer, index in self.layers {
		style := render_layer_base(layer).style
		source_index: Maybe(int)
		if mln_style.erased_layer_style_info(style).source == .None {
			append(&self.no_source_layers, index)
		} else {
			source := mln_style.erased_layer_style_base(style).source
			if at, found := render_orchestrator_source_index_of(self, source); found {
				append(&self.layers_by_source[at], index)
				source_index = at
			}
		}
		append(&self.layer_source_index, source_index)
		placement: Maybe(int)
		name := mln_style.erased_layer_style_type_name(style)
		if participant, places := placements_participant_of(&self.placements, name); places {
			placement = participant
		}
		append(&self.layer_placement, placement)
	}
	self.layer_maps_dirty = false
}

// Transitions and evaluates the layers whose values may have changed:
// the added and changed ones, the ones whose values depend on a zoom or
// global state that changed, the ones still transitioning or crossfading,
// and the visible ones that asked for another frame or reached their
// scheduled repaint time. Returns a per-layer mask (empty when none
// changed) of the layers whose evaluated constants changed, which lays
// their sources out again: memory from `allocator`, freed with `delete`.
@(private, require_results)
render_orchestrator_evaluate_layers :: proc(
	self: ^Render_Orchestrator,
	layer_changes: ^mln_style.Layer_Changes,
	clock: ^Style_Frame_Clock,
	allocator := context.allocator,
) -> []bool {
	zoom := self.zoom_history.last_zoom
	layer_count := len(self.layers)
	has_style_map := len(self.style_to_render) != 0
	constants_mask_changed := make([dynamic]bool, allocator)
	for layer, render_idx in self.layers {
		style_idx := self.render_to_style[render_idx] if has_style_map else render_idx
		_, layer_added_or_changed := mln_style.layer_changes_change_at(layer_changes, style_idx)
		clock.evaluation.layer_changed = layer_added_or_changed
		clock.evaluation.has_crossfade = render_layer_has_crossfade(layer)

		// Only re-evaluate on change of zoom, camera, host, or global state
		// if the layer actually references it.
		style_deps := render_layer_style_dependencies(layer)
		zoom_changed_and_matters := clock.zoom_changed && !layer_added_or_changed && .Zoom in style_deps
		camera_changed_and_matters := clock.camera_changed && !layer_added_or_changed && .Camera in style_deps
		host_changed_and_matters := clock.host_changed && !layer_added_or_changed && .Host in style_deps
		global_state_changed_and_matters :=
			clock.global_state_changed && !layer_added_or_changed && .Global_State in style_deps

		// A running transition may read the changed state too, from a
		// value the layer no longer has.
		if parameters, ok := &clock.global_state_transition.?;
		   ok && !layer_added_or_changed && (global_state_changed_and_matters || render_layer_has_transition(layer)) {
			render_layer_transition(layer, parameters)
		}

		repaint_due := false
		if is_visible_at(layer, zoom) {
			switch at in render_layer_repaint(layer) {
			case Repaint_Now:
				repaint_due = true
			case Repaint_At:
				now, has_now := clock.evaluation.now.?
				repaint_due = !has_now || !tick_before(now, time.Tick(at))
			case Repaint_Idle:
			}
		}

		if layer_added_or_changed ||
		   zoom_changed_and_matters ||
		   (clock.zoom_changed && render_layer_uses_crossfade(layer)) ||
		   camera_changed_and_matters ||
		   host_changed_and_matters ||
		   global_state_changed_and_matters ||
		   clock.evaluation.has_crossfade ||
		   render_layer_has_transition(layer) ||
		   repaint_due {
			previous_evaluated := erased_evaluated_layer_retain(render_layer_base(layer).evaluated_properties)
			defer erased_evaluated_layer_release(previous_evaluated)
			render_layer_evaluate(layer, &clock.evaluation)
			evaluated := render_layer_base(layer).evaluated_properties
			if !layer_added_or_changed && evaluated == previous_evaluated {
				continue
			}
			if render_idx < len(self.layer_source_index) {
				if source_idx, has_source := self.layer_source_index[render_idx].?; has_source {
					self.source_filtered_dirty[source_idx] = true
				}
			}
			repaints_rows := mln_style.erased_layer_style_repaints_rows(
				erased_evaluated_layer_style(previous_evaluated),
			)
			if !repaints_rows && !erased_evaluated_layer_has_same_constants(previous_evaluated, evaluated) {
				if len(constants_mask_changed) == 0 {
					resize(&constants_mask_changed, layer_count)
				}
				constants_mask_changed[render_idx] = true
			}
		}
	}
	return constants_mask_changed[:]
}

// Drops the render source of `slot`, if it has one, and its tiles.
@(private = "file")
render_orchestrator_remove_render_source :: proc(self: ^Render_Orchestrator, slot: Maybe(Render_Source)) {
	slot := slot
	source, ok := &slot.?
	if !ok {
		return
	}
	key, has_tiles := render_source_tiles(source)
	render_source_destroy(source)
	if has_tiles {
		tile_store_remove_source(&self.tile_store, key)
	}
}

// Makes and removes the render sources for the sources that changed, which
// keeps `self.render_sources` aligned with `self.sources_by_id`, and gives every
// source the update's feature state. `previous_sources_by_id` are the sources
// that `self.render_sources` is aligned with where the sources changed; nil
// where they didn't. Takes ownership of them.
@(private)
render_orchestrator_apply_source_diff :: proc(
	self: ^Render_Orchestrator,
	previous_sources_by_id: Maybe([]mln_style.Source),
	source_diff: ^mln_style.Item_Changes(mln_style.Source),
	update_parameters: ^Update_Parameters,
) {
	if old_sources, changed := previous_sources_by_id.?; changed {
		old := self.render_sources
		defer delete(old)
		self.render_sources = make([dynamic]Maybe(Render_Source), 0, len(self.sources_by_id), self.allocator)
		// Both are in the order of their sources' ids.
		at := 0
		for &style_source in self.sources_by_id {
			id := mln_style.source_id(&style_source)
			for at < len(old) && mln_style.source_id(&old_sources[at]) < id {
				render_orchestrator_remove_render_source(self, old[at])
				at += 1
			}
			slot: Maybe(Render_Source)
			if at < len(old) && mln_style.source_id(&old_sources[at]) == id {
				if mln_style.sorted_map_contains_key(&source_diff.removed, id) {
					render_orchestrator_remove_render_source(self, old[at])
				} else {
					slot = old[at]
				}
				at += 1
			}
			if slot == nil && mln_style.sorted_map_contains_key(&source_diff.added, id) {
				if made, ok := create(self.registry, &style_source, &self.tile_store, self.allocator); ok {
					slot = made
				}
			}
			append(&self.render_sources, slot)
		}
		for slot in old[at:] {
			render_orchestrator_remove_render_source(self, slot)
		}
		sources_by_id_destroy(old_sources, self.allocator)
	}

	// The update carries the map's whole feature state, so a render
	// source, whether new, kept or rebuilt after `render_orchestrator_clear_data`,
	// shows the state of the update it renders. A source whose state the update
	// didn't change does nothing.
	for &slot, i in self.render_sources {
		render_source := (&slot.?) or_continue
		key := render_source_tiles(render_source) or_continue
		id := mln_style.source_id(&self.sources_by_id[i])
		source := (&self.tile_store.sources[key]) or_continue
		states, _ := mln_style.sorted_map_get(&update_parameters.feature_states.feature_states_by_source, id)
		source_feature_state_set_states(&source.info.feature_state, states)
	}
}

// Chooses the layers the frame draws, into `frame`, and updates each
// source's tiles for the layers it has: whether it needs tiles at all,
// and whether they lay out again. Returns whether each layer draws: memory from
// `allocator`, freed with `delete`.
@(private, require_results)
render_orchestrator_update_sources :: proc(
	self: ^Render_Orchestrator,
	update_parameters: ^Update_Parameters,
	layers: ^mln_style.Layer_List,
	layer_changes: ^mln_style.Layer_Changes,
	constants_mask_changed: []bool,
	clock: ^Style_Frame_Clock,
	frame: ^Render_Frame,
	allocator := context.allocator,
) -> []bool {
	will_render := make([dynamic]bool, len(self.layers), allocator)

	for index in self.no_source_layers {
		layer := self.layers[index]
		base := render_layer_base(layer)
		style := base.style
		if is_visible_at(layer, self.zoom_history.last_zoom) {
			// On the globe the background is a sphere mesh, not the
			// backdrop, over terrain it drapes, and routed it draws
			// into a shared target, so it stays a layer. Past the
			// horizon the frame stays clear, so it covers only the
			// ground there. A translucent background over a non-transparent
			// clear color also stays a layer so it blends over the clear.
			if self.background_layer_as_color &&
			   !routing_routes(&self.routing, index) &&
			   frame.sky == nil &&
			   !view_is_globe(&update_parameters.view) &&
			   !view_shows_horizon(&update_parameters.view) &&
			   !frame.terrain {
				first := mln_style.layer_list_first(layers)
				if first != nil && style == first.style {
					solid_background, solid := base.evaluation.solid.?
					if solid && (frame.background_color.a == 0.0 || solid_background.a >= 1.0) {
						light := &self.render_light.evaluated
						mix := render_layer_resolved_lighting_mix(layer, light)
						frame.background_lighting_mix = mix
						frame.background_color = solid_background
						if mix > 0.0 {
							ground_light := ground_light_of(light, &update_parameters.view)
							f := ground_light_flat_factor(&ground_light, mix)
							srgb := mln_style.color_to_srgb(solid_background)
							frame.background_color = mln_style.color_rgba(
								srgb.r * f.r,
								srgb.g * f.g,
								srgb.b * f.b,
								srgb.a,
							)
						}
						continue // This layer is shown with background color,
						// and it shall not be added to render items.
					}
				}
			}
			will_render[index] = true
		}
	}

	has_transforms := !transform_planning_is_empty(&self.transform_plan)

	// Prepare auxiliary sources and target sources that read external
	// auxiliary sources before Pass 1 so their zoom ranges are current for
	// compatibility checks and auxiliary tile reads.
	if has_transforms {
		for &style_source, i in self.sources_by_id {
			source := render_orchestrator_render_source_at(self, i)
			id := mln_style.source_id(&style_source)
			if source != nil &&
			   (transform_planning_is_aux_source(&self.transform_plan, id) ||
					   len(transform_planning_aux_sources_for(&self.transform_plan, id)) != 0) {
				render_source_update_origin(source, &self.tile_store, &style_source, update_parameters)
			}
		}
	}

	// Pass 1: update all sources that are not external auxiliary sources.
	for source_layers, source_idx in self.layers_by_source {
		if has_transforms &&
		   transform_planning_is_aux_source(
			   &self.transform_plan,
			   mln_style.source_id(&self.sources_by_id[source_idx]),
		   ) {
			continue
		}
		render_orchestrator_update_one_source(
			self,
			source_idx,
			source_layers[:],
			nil,
			update_parameters,
			layer_changes,
			constants_mask_changed,
			clock,
			will_render[:],
		)
	}

	// Pass 2: collect auxiliary tile reads from the updated target covers
	// for the external auxiliary sources that remain active at this zoom,
	// and update each auxiliary source.
	if has_transforms {
		// The lists are in temp memory.
		aux_reads_by_key := make(map[Source_Key][dynamic]Data_Tile_ID, context.temp_allocator)
		for &style_source in self.sources_by_id {
			id := mln_style.source_id(&style_source)
			if len(transform_planning_aux_sources_for(&self.transform_plan, id)) == 0 {
				continue
			}
			target_tiles := render_orchestrator_source_tiles(self, id)
			if target_tiles == nil {
				continue
			}
			target_style := target_tiles.style
			if target_style == nil {
				continue
			}
			for aux_key in target_style.transforms.external_aux {
				aux_tiles := &self.tile_store.sources[aux_key]
				if aux_tiles == nil {
					continue
				}
				aux_cover := aux_tiles.info.cover.? or_continue
				zoom_range := aux_cover.zoom_range
				if aux_key not_in aux_reads_by_key {
					aux_reads_by_key[aux_key] = make([dynamic]Data_Tile_ID, context.temp_allocator)
				}
				reads := &aux_reads_by_key[aux_key]
				cover := source_tiles_cover(target_tiles)
				for tile in source_tiles_cover_next(&cover) {
					if tile.id.canonical.z < zoom_range.min {
						continue
					}
					aux_z := min(tile.id.canonical.z, zoom_range.max)
					canonical := tile.id.canonical
					if aux_z != tile.id.canonical.z {
						// Past zoom 32 too, which a TileJSON can give.
						canonical =
							data_tile_id_scaled_to(data_tile_id_from_canonical_tile_id(tile.id.canonical), aux_z).canonical
					}
					append(reads, data_tile_id_make(canonical.z, canonical))
				}
			}
		}

		for source_layers, source_idx in self.layers_by_source {
			source_id := mln_style.source_id(&self.sources_by_id[source_idx])
			if !transform_planning_is_aux_source(&self.transform_plan, source_id) {
				continue
			}
			reads: []Data_Tile_ID
			if source := render_orchestrator_render_source_at(self, source_idx); source != nil {
				if key, has_tiles := render_source_tiles(source); has_tiles {
					reads = aux_reads_by_key[key][:]
				}
			}
			support.sort_unstable_by_cmp(reads, data_tile_id_cmp)
			reads = slice.unique(reads)
			render_orchestrator_update_one_source(
				self,
				source_idx,
				source_layers[:],
				reads,
				update_parameters,
				layer_changes,
				constants_mask_changed,
				clock,
				will_render[:],
			)
		}
	}

	clear(&frame.layers)
	reserve(&frame.layers, len(will_render))
	for draws, index in will_render {
		if draws {
			append(&frame.layers, u32(index))
		}
	}
	return will_render[:]
}

@(private = "file")
render_orchestrator_update_one_source :: proc(
	self: ^Render_Orchestrator,
	source_idx: int,
	indexes: []int,
	aux_reads: []Data_Tile_ID,
	update_parameters: ^Update_Parameters,
	layer_changes: ^mln_style.Layer_Changes,
	constants_mask_changed: []bool,
	clock: ^Style_Frame_Clock,
	will_render: []bool,
) {
	render_source := render_orchestrator_render_source_at(self, source_idx)
	if render_source == nil {
		return
	}
	tile_parameters := Tile_Parameters {
		pixel_ratio             = update_parameters.pixel_ratio,
		view                    = &update_parameters.view,
		min_zoom                = update_parameters.min_zoom,
		max_zoom                = update_parameters.max_zoom,
		file_source             = file_source_retain(update_parameters.file_source),
		mode                    = update_parameters.mode,
		time                    = update_parameters.time_point,
		prefetch_zoom_delta     = update_parameters.prefetch_zoom_delta,
		tile_lod_zoom_tolerance = update_parameters.tile_lod_zoom_tolerance,
		tile_lod_zoom_shift     = update_parameters.tile_lod_zoom_shift,
		subdivision_granularity = update_parameters.subdivision_granularity,
		global_state            = support.arc_clone(self.global_state),
		font_faces              = support.arc_clone(update_parameters.font_faces),
		glyph_url               = mln_style.style_glyph_url(&update_parameters.style.style),
		placement_commits       = self.placements.controller.commits,
		terrain                 = render_terrain_cover(&self.terrain),
	}
	defer tile_parameters_destroy(&tile_parameters)
	style_source := mln_style.source_clone(&self.sources_by_id[source_idx])
	defer mln_style.source_destroy(&style_source)
	filtered_layers := &self.filtered_layers_by_source[source_idx]
	rebuild_filtered := self.source_filtered_dirty[source_idx]
	if rebuild_filtered {
		filtered_layers_clear(filtered_layers)
		reserve(filtered_layers, len(indexes))
	}
	source_key, has_key := render_source_tiles(render_source)
	source_needs_rendering := false
	source_needs_relayout := false
	source_min_elevation := f32(0.0)
	// The layers that cast shadows only where their vertices have heights.
	height_shadow_layers := make([dynamic]^Erased_Evaluated_Layer, context.temp_allocator)
	source_tiles := &self.tile_store.sources[source_key] if has_key else nil
	for index in indexes {
		layer := self.layers[index]
		if !render_layer_renders_source(layer) {
			continue
		}
		base := render_layer_base(layer)
		style := base.style
		layer_is_visible := mln_style.erased_layer_style_base(style).visibility != .None
		zoom_fits_layer := render_layer_supports_zoom(layer, self.zoom_history.last_zoom)
		// A global state change requires a relayout of this layer's
		// source if one of the changed state properties is
		// referenced by anything that is baked into the tile's
		// buckets.
		global_state_requires_relayout := false
		if clock.global_state_changed && .Global_State in baked_dependencies(base) {
			if clock.changed_global_state_keys == nil {
				global_state_requires_relayout = true
			} else {
				refs := mln_style.sorted_set_make(
					string,
					mln_style.value_object_destroy_key,
					allocator = context.temp_allocator,
				)
				mln_style.erased_layer_style_collect_layout_global_state_refs(style, &refs)
				erased_evaluated_layer_collect_evaluated_global_state_refs(base.evaluated_properties, &refs)
				global_state_requires_relayout = mln_style.global_state_refs_intersect(
					&refs,
					names_of(clock.changed_global_state_keys),
				)
			}
		}
		host_requires_relayout := false
		if clock.host_changed && .Host in baked_dependencies(base) {
			if clock.invalidated_host_functions == nil {
				host_requires_relayout = true
			} else {
				refs := mln_style.sorted_set_make(
					string,
					mln_style.value_object_destroy_key,
					allocator = context.temp_allocator,
				)
				mln_style.erased_layer_style_collect_layout_host_function_refs(style, &refs)
				erased_evaluated_layer_collect_evaluated_host_function_refs(base.evaluated_properties, &refs)
				host_requires_relayout = mln_style.host_function_refs_intersect(
					&refs,
					names_of(clock.invalidated_host_functions),
				)
			}
		}
		style_idx := render_orchestrator_style_index_of(self, index)
		change, changed := mln_style.layer_changes_change_at(layer_changes, style_idx)
		source_needs_relayout =
			source_needs_relayout ||
			(index < len(constants_mask_changed) && constants_mask_changed[index]) ||
			(changed && mln_style.layer_change_relayouts(change)) ||
			global_state_requires_relayout ||
			host_requires_relayout
		if layer_is_visible {
			if rebuild_filtered {
				append(filtered_layers, erased_evaluated_layer_retain(base.evaluated_properties))
			}
			if zoom_fits_layer {
				source_needs_rendering = true
				if update_parameters.mode != .Tile && render_layer_tile_order(layer) == .By_Id {
					if render_layer_casts_shadow(layer) {
						tile_parameters.shadow_displacement = shadow_displacement(
							&self.render_light.evaluated,
							&update_parameters.view,
						)
					} else if base.evaluation.casts_shadow &&
					   erased_layer_type_draws_heights(erased_evaluated_layer_entry(base.evaluated_properties)) {
						append(&height_shadow_layers, base.evaluated_properties)
					}
				}
				will_render[index] = true
				evaluation := base.evaluation
				if evaluation.min_elevation < source_min_elevation {
					source_min_elevation = evaluation.min_elevation
				}
				if evaluation.min_elevation_from_buckets && source_tiles != nil {
					lower_to_buckets(&source_min_elevation, source_tiles, style)
				}
			}
		}
	}
	self.source_filtered_dirty[source_idx] = false
	if !transform_planning_is_empty(&self.transform_plan) &&
	   transform_planning_aux_filter_needs_relayout(
		   &self.transform_plan,
		   filtered_layers[:],
		   clock.global_state_changed,
		   names_of(clock.changed_global_state_keys),
		   clock.host_changed,
		   names_of(clock.invalidated_host_functions),
	   ) {
		source_needs_relayout = true
	}
	source_transforms: Source_Transforms
	defer source_transforms_destroy(&source_transforms)
	if transform_planning_is_empty(&self.transform_plan) || !has_key {
		source_transforms = source_transforms_default(self.allocator)
	} else {
		target_max_zoom: Maybe(u8)
		if cover, has_cover := render_source_cover(render_source, &self.tile_store); has_cover {
			target_max_zoom = cover.zoom_range.max
		}
		source_transforms = transform_planning_for_source(
			&self.transform_plan,
			mln_style.source_id(&style_source),
			source_key,
			target_max_zoom,
			self.zoom_history.last_zoom,
			filtered_layers[:],
			aux_source,
			self,
			self.allocator,
		)
	}
	if tile_parameters.shadow_displacement == {} && len(height_shadow_layers) != 0 {
		displacement := shadow_displacement(&self.render_light.evaluated, &update_parameters.view)
		if displacement != {} {
			// Gives the source's height ranges.
			render_source_update_origin(render_source, &self.tile_store, &style_source, update_parameters)
			tiles := &self.tile_store.sources[source_key] if has_key else nil
			if tiles != nil {
				for layer in height_shadow_layers {
					if source_tiles_height_range(tiles, layer) != nil {
						tile_parameters.shadow_displacement = displacement
						break
					}
				}
			}
		}
	}
	owned_source := style_source
	style_source = {}
	if source_min_elevation < 0.0 {
		extended := view_with_min_content_elevation(&update_parameters.view, f64(source_min_elevation), self.allocator)
		defer view_destroy(&extended)
		params := tile_parameters_with_view(&tile_parameters, &extended)
		defer tile_parameters_destroy(&params)
		render_source_update_with_transforms(
			render_source,
			&self.tile_store,
			owned_source,
			filtered_layers[:],
			&source_transforms,
			aux_reads,
			source_needs_rendering,
			source_needs_relayout,
			&params,
		)
	} else {
		render_source_update_with_transforms(
			render_source,
			&self.tile_store,
			owned_source,
			filtered_layers[:],
			&source_transforms,
			aux_reads,
			source_needs_rendering,
			source_needs_relayout,
			&tile_parameters,
		)
	}
}

// What a layer's tiles are laid out by depends on.
@(private = "file", require_results)
baked_dependencies :: proc(base: ^Render_Layer_Base) -> mln_style.Dependencies {
	return(
		mln_style.erased_layer_style_layout_dependencies(base.style) |
		erased_evaluated_layer_evaluated_dependencies(base.evaluated_properties) \
	)
}

// The key of the source `id` and its minimum tile zoom, for
// `transform_planning_for_source`; `ok` is false for a source without tiles.
@(private = "file", require_results)
aux_source :: proc(id: string, self: ^Render_Orchestrator) -> (key: Source_Key, min_zoom: Maybe(u8), ok: bool) {
	source := render_orchestrator_render_source(self, id)
	if source == nil {
		return
	}
	key = render_source_tiles(source) or_return
	if cover, has_cover := render_source_cover(source, &self.tile_store); has_cover {
		min_zoom = cover.zoom_range.min
	}
	return key, min_zoom, true
}

// The frame's placement step: places across tiles for a continuous
// map, when the last placement isn't recent, or all at once for a still
// image. Sets the frame's fade and repaint parameters, and returns
// whether the frame placed, or dropped the placement.
@(private)
render_orchestrator_place :: proc(
	self: ^Render_Orchestrator,
	update_parameters: ^Update_Parameters,
	frame: ^Render_Frame,
) -> bool {
	fading_tiles := tile_store_has_fading_tiles(&self.tile_store)
	reads_collision_shapes := false
	for index in frame.layers {
		if int(index) < len(self.layers) && render_layer_base(self.layers[index]).evaluation.reads_collision_shapes {
			reads_collision_shapes = true
			break
		}
	}
	placements_record_tested(&self.placements, reads_collision_shapes)
	placed := placements_place(
		&self.placements,
		update_parameters,
		self.terrain.elevation,
		&self.tile_store.laid_buckets,
		fading_tiles,
	)
	previous := frame.collision_shapes
	frame.collision_shapes = placements_tested(&self.placements)
	support.arc_release(previous)
	frame.placement_changed = placed.changed
	frame.symbol_fade_change = placed.fade
	if update_parameters.mode == .Continuous {
		if render_orchestrator_has_transitions(self, update_parameters.time_point) ||
		   tile_store_has_pending_replies(&self.tile_store) {
			frame.repaint = Repaint_Now{}
		} else {
			placement_repaint: Repaint = Repaint_Idle{}
			if at, ok := placed.repaint_at.?; ok {
				placement_repaint = Repaint_At(at)
			}
			frame.repaint = repaint_merge(placement_repaint, render_orchestrator_layer_repaint(self))
		}
	}
	return placed.changed
}

// The earliest scheduled repaint requested by a visible layer at the
// current zoom whose last evaluation didn't already ask for an immediate
// repaint.
@(private = "file", require_results)
render_orchestrator_layer_repaint :: proc(self: ^Render_Orchestrator) -> Repaint {
	zoom := self.zoom_history.last_zoom
	merged: Repaint = Repaint_Idle{}
	for layer in self.layers {
		if !is_visible_at(layer, zoom) {
			continue
		}
		repaint := render_layer_repaint(layer)
		if _, scheduled := repaint.(Repaint_At); scheduled {
			merged = repaint_merge(merged, repaint)
		}
	}
	return merged
}

@(private, require_results)
render_orchestrator_has_transitions :: proc(self: ^Render_Orchestrator, time_point: Maybe(time.Tick)) -> bool {
	if render_light_has_transition(&self.render_light) {
		return true
	}

	if render_sky, ok := &self.render_sky.?; ok && render_sky_has_transition(render_sky) {
		return true
	}

	zoom := self.zoom_history.last_zoom
	for layer in self.layers {
		if render_layer_has_transition(layer) {
			return true
		}
		if is_visible_at(layer, zoom) {
			if _, now := render_layer_repaint(layer).(Repaint_Now); now {
				return true
			}
		}
	}

	// What cross-fades follows the zoom history rather than a property's
	// transition: the map draws until the fade ends, only when a visible
	// layer actually uses cross-faded properties.
	if mln_style.zoom_history_cross_fading(&self.zoom_history, time_point, self.cross_fade_duration) {
		for layer in self.layers {
			if is_visible_at(layer, zoom) && render_layer_uses_crossfade(layer) {
				return true
			}
		}
	}

	if placements_has_transitions(&self.placements, time_point) {
		return true
	}

	return tile_store_has_fading_tiles(&self.tile_store) || tile_store_has_tile_fades(&self.tile_store)
}

@(private, require_results)
render_orchestrator_is_loaded :: proc(self: ^Render_Orchestrator) -> bool {
	// do the simple boolean check before iterating over all the tiles in
	// all the sources
	if !self.tile_store.ctx.images.loaded {
		return false
	}

	for &slot in self.render_sources {
		if source, ok := &slot.?; ok && !render_source_is_loaded(source, &self.tile_store) {
			return false
		}
	}

	return true
}
