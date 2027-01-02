package mln_engine

import "base:intrinsics"
import "core:strings"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// GPU uploads, draw-list construction, shared targets, and render passes.

// How the map's passes draw a frame's draw groups, as far as their
// pipelines tell.
@(private)
Map_Passes :: struct {
	// The formats of the passes' attachments.
	targets:           mln_gfx.Target_Formats,
	draw_groups_count: int,
	// The 2D draws of the groups at or above this test depth
	// (`Pass_Cutoffs.depth_test`)...
	depth_test_cutoff: u32,
	// ...where 2D layers test depth at all: not on the globe nor over
	// terrain.
	layers_test_depth: bool,
}

// How many draw groups `layer` takes places for in the layers' order.
@(private = "file", require_results)
count_draw_groups :: proc(layer: ^Render_Layer) -> u32 {
	return u32(len(render_layer_draw_groups(layer)))
}

// The accounting of a pass's draw groups in its state.
@(private = "file")
Group_Accounting :: struct {
	state:           ^Pass_State,
	layer_composite: ^Layer_Composite, // May be nil.
	stencil_budget:  int,
	new_pass_clears: bool,
}

@(private = "file")
group_accounting_add :: proc(self: ^Group_Accounting, group: ^Group) {
	pass_state_account_group(self.state, group, self.layer_composite, &self.stencil_budget, self.new_pass_clears)
}

// Makes the GPU textures of the tiles' atlas, and uploads what it
// queued.
@(private)
render_orchestrator_upload_atlas :: proc(self: ^Render_Orchestrator, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	context.allocator = self.allocator
	dynamic_texture_atlas_upload(&self.tile_store.ctx.atlas, gpu, context_)
	if draw_context_refresh_style_textures(context_, gpu, &self.tile_store.ctx.images) {
		render_terrain_redraw_drapes(&self.terrain)
	}
}

// Starts compiling the pipelines that the draws of the frame's groups
// draw with in the map's passes (`group_prepare_pipelines`), of the
// layers that draw there, as `passes` says the passes draw, with those
// of the masks of the tiles they clip to. The caller owns the jobs that
// this appends to `jobs`.
@(private)
render_orchestrator_prepare_pipelines :: proc(
	self: ^Render_Orchestrator,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	layer_composite: ^Layer_Composite,
	clip_masks: ^Clip_Masks,
	passes: Map_Passes,
	jobs: ^[dynamic]mln_gfx.Compile_Job,
) {
	context.allocator = self.allocator
	current_layer := u32(passes.draw_groups_count) - 1
	for layer in self.layers {
		routed := render_layer_is_routed(layer)
		for &group in render_layer_draw_groups(layer) {
			if !routed {
				targets := group_prepare_pipelines(
					&group,
					gpu,
					context_,
					layer_composite,
					passes.targets,
					passes.layers_test_depth && current_layer >= passes.depth_test_cutoff,
					jobs,
				)
				// The masks draw before the draws of each pass: into the
				// frame in the opaque one, and where a composited group
				// draws in the translucent one.
				if group_stencil_tiles(&group) != nil {
					clip_masks_prepare_pipeline(clip_masks, gpu, context_, passes.targets, jobs)
					if targets != passes.targets {
						clip_masks_prepare_pipeline(clip_masks, gpu, context_, targets, jobs)
					}
				}
			}
			current_layer -= 1
		}
	}
	if shadow_targets, ok := shadow_pass_targets(&self.shadow_pass); ok {
		if group := terrain_draws_shadow_group(&self.terrain.draws); group != nil {
			group_prepare_pipelines(group, gpu, context_, layer_composite, shadow_targets, false, jobs)
		}
		for layer in self.layers {
			if group := render_layer_shadow_group(layer); group != nil {
				group_prepare_pipelines(group, gpu, context_, layer_composite, shadow_targets, false, jobs)
			}
		}
	}
	if ground_shadow_pass_is_active(&self.ground_shadow_pass) {
		ground_shadow_pass_prepare_pipelines(
			&self.ground_shadow_pass,
			gpu,
			context_,
			layer_composite,
			passes.targets,
			jobs,
		)
	}
}

// Cutoffs for the main map's draw groups: `Pass_Cutoffs.depth_test`
// counts groups above the lowest unrouted 3D volume layer, and
// `Pass_Cutoffs.opaque_pass` counts groups above the lowest unrouted
// layer that draws 3D volume geometry or bypasses depth testing. Routed
// layers still count their group slots in the main pass without
// triggering its cutoffs.
@(private, require_results)
render_orchestrator_pass_cutoffs :: proc(self: ^Render_Orchestrator) -> Pass_Cutoffs {
	count: Pass_Cutoffs_Count
	for layer in self.layers {
		pass_cutoffs_count(&count, layer, !render_layer_is_routed(layer))
	}
	return pass_cutoffs_of(count)
}

// Uploads the GPU objects of the frame's draws: the layers' draw
// groups and what draws into their targets, in drawing order, the
// globe's depth, the terrain, the sky and the atmosphere.
@(private)
render_orchestrator_upload_draws :: proc(
	self: ^Render_Orchestrator,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	draw_groups_count: int,
	cutoffs: Pass_Cutoffs,
	clip_layer_depth: bool,
) {
	context.allocator = self.allocator
	main_depth_range_size := depth_range_size(draw_groups_count)
	current_layer := u32(draw_groups_count) - 1
	for layer in self.layers {
		groups := count_draw_groups(layer)
		if !render_layer_is_routed(layer) {
			depth: Maybe(Clip_Layer_Depth)
			if clip_layer_depth && groups > 0 && current_layer >= cutoffs.depth_test {
				depth = Clip_Layer_Depth {
					depth_range_size = main_depth_range_size,
					current_layer    = current_layer,
				}
			}
			render_layer_upload(layer, gpu, context_, depth)
		}
		for _ in 0 ..< groups {
			current_layer = intrinsics.saturating_sub(current_layer, 1)
		}
	}
	for run in self.shared.order {
		shared_target := run.(Shared_Targets_Run_Shared) or_continue
		target := int(shared_target)
		groups, target_cutoffs := shared_target_plan(&self.shared, self.layers[:], target)
		target_depth_range_size := depth_range_size(int(groups))
		target_layer := groups - 1
		writers := shared_targets_writers(&self.shared, target)
		for index in shared_targets_writers_next(&writers) {
			layer := self.layers[index]
			layer_groups := count_draw_groups(layer)
			depth: Maybe(Clip_Layer_Depth)
			if clip_layer_depth && layer_groups > 0 && target_layer >= target_cutoffs.depth_test {
				depth = Clip_Layer_Depth {
					depth_range_size = target_depth_range_size,
					current_layer    = target_layer,
				}
			}
			render_layer_upload(layer, gpu, context_, depth)
			for _ in 0 ..< layer_groups {
				target_layer = intrinsics.saturating_sub(target_layer, 1)
			}
		}
	}
	globe_depth_pass_upload(&self.globe_depth_pass, gpu, context_)
	ground_shadow_pass_upload(&self.ground_shadow_pass, gpu, context_)
	render_terrain_upload(&self.terrain, gpu, context_)
	if sky := sky_pass_sky(&self.sky_pass); sky != nil {
		single_draw_upload(sky, gpu, context_)
	}
	if atmosphere := sky_pass_atmosphere(&self.sky_pass); atmosphere != nil {
		single_draw_upload(atmosphere, gpu, context_)
	}
}

// Whether the frame's pass can suspend or restart, which stores its
// attachments between, and whether that of a group which composites with the
// frame's depth can restart, for a stencil clear.
@(private, require_results)
render_orchestrator_main_pass_restarts :: proc(
	self: ^Render_Orchestrator,
	has_depth_stencil: bool,
	stencil_clear: mln_gfx.Stencil_Clear_Method,
) -> (
	main, frame_depth_composite: bool,
) {
	suspends: bool
	composites_with_frame_depth: bool
	stencil_budget: int
	for layer in self.layers {
		if render_layer_is_routed(layer) {
			continue
		}
		for &group in render_layer_draw_groups(layer) {
			if _, composite, composited := group_composited(&group); composited {
				suspends = true
				composites_with_frame_depth ||= composite.frame_depth
			}
			stencil_budget = intrinsics.saturating_add(stencil_budget, group_stencil_budget(&group))
		}
	}
	restarts := has_depth_stencil && stencil_clear == .New_Pass && stencil_budget > PAINT_PARAMETERS_MAX_STENCIL_VALUE
	// A group that composites with the frame's depth goes on with the frame's
	// stencil values too, so the whole frame's budget restarts its pass.
	return suspends || restarts, composites_with_frame_depth && restarts
}

// Accounts for the main map pass's unrouted draw groups in `state`.
@(private)
render_orchestrator_account_main_pass_groups :: proc(
	self: ^Render_Orchestrator,
	parameters: ^Paint_Parameters,
	has_depth_stencil: bool,
	state: ^Pass_State,
) {
	account := Group_Accounting {
		state           = state,
		layer_composite = parameters.layer_composite,
		new_pass_clears = has_depth_stencil && parameters.context_.caps.stencil_clear == .New_Pass,
	}
	for layer in self.layers {
		if !render_layer_is_routed(layer) {
			for &group in render_layer_draw_groups(layer) {
				group_accounting_add(&account, &group)
			}
		}
	}
}

// Draws the pass's draws of the layers' draw groups into the open pass
// of `gpu`, the context's, in `order`, each at the depth of
// `parameters.pass_state.current_layer`, which `order` steps after each
// group. The translucent pass draws each stack's surface under the
// stack's first layer, where it draws in the frame.
@(private)
render_orchestrator_render_draw_groups :: proc(
	self: ^Render_Orchestrator,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	order: Draw_Order,
) {
	context.allocator = self.allocator
	switch order {
	case .Bottom_Up:
		if parameters.pass_state.pass == .Translucent {
			stack := 0
			shadow := drape_stacks_is_empty(&self.stacks) && ground_shadow_pass_is_active(&self.ground_shadow_pass)
			// The layers' groups, borrowed: valid until the pass ends.
			pending := make([dynamic]^Group, 0, 4, context.temp_allocator)
			for layer, index in self.layers {
				if stack < drape_stacks_len(&self.stacks) && int(drape_stacks_start(&self.stacks, stack)) == index {
					render_terrain_render(&self.terrain, stack, gpu, parameters)
					stack += 1
				}
				if shadow && index == self.ground_shadow_pass.before_layer {
					ground_shadow_pass_render(&self.ground_shadow_pass, gpu, parameters)
				}

				// A casing and the stroke over it must test the same
				// depth. Commit their depths together when a later
				// volume needs to know which fragments they hide.
				if len(pending) != 0 &&
				   render_layer_geometry(layer) == .Volume &&
				   render_layer_is_renderable(layer) &&
				   !render_layer_is_routed(layer) {
					for depth in pending {
						group_render(depth, gpu, parameters)
					}
					clear(&pending)
				}
				render_layer_render(layer, gpu, parameters, order, false)
				if render_layer_base(layer).writes_late_depth && render_layer_is_renderable(layer) {
					if depth := render_layer_main_group(layer).late_depth; depth != nil {
						append(&pending, depth)
					}
				}
			}
		} else {
			for layer in self.layers {
				render_layer_render(layer, gpu, parameters, order, false)
			}
		}
	case .Top_Down:
		#reverse for layer in self.layers {
			render_layer_render(layer, gpu, parameters, order, false)
		}
	}
}

// Renders all shadow-casting layers into the frame's depth-only shadow map
// pass, if shadows are active.
@(private)
render_orchestrator_render_shadows :: proc(
	self: ^Render_Orchestrator,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
) {
	context.allocator = self.allocator
	pass, active := shadow_pass_pass(&self.shadow_pass, gpu, parameters.context_)
	if !active {
		return
	}
	near_scissor, far_scissor := shadow_pass_atlas_scissors(pass.size)
	// Full [0, 1] depth range and translucent-only selection so both opaque
	// and translucent casters render in a single depth-only pass.
	state := pass_state_make(.Translucent, LAYER_DEPTH_LAYOUT_DEFAULT, near_scissor, self.allocator)
	state.opaque_pass_cutoff = max(u32)
	outer, err := paint_parameters_enter_pass(parameters, gpu, pass, state)
	if err == nil {
		for cascade in Shadow_Cascade {
			if cascade == .Far {
				parameters.pass_state.scissor_rect = far_scissor.? or_break
			}
			if group := terrain_draws_shadow_group(&self.terrain.draws); group != nil {
				group_render_cascade(group, gpu, parameters, cascade)
			}
			for layer in self.layers {
				render_layer_render_shadows(layer, gpu, parameters, cascade)
			}
		}
		err = paint_parameters_leave_pass(parameters, gpu, outer)
	}
	if err != nil {
		shadow_pass_invalidate(&self.shadow_pass)
		draw_context_fail(parameters.context_, draw_error_message("Rendering the shadow map pass failed", err))
	} else {
		shadow_pass_finish_pass(&self.shadow_pass)
	}
}

// Draws what the frame draws before its passes, outside any pass of
// `gpu`, the context's: the layers' draws into their own targets and
// what they do with the frame's commands before the passes, bottom to
// top, and the passes of the shared targets that layers draw into or
// read, each where the frame's routes order it.
@(private)
render_orchestrator_before_passes :: proc(
	self: ^Render_Orchestrator,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
) {
	context.allocator = self.allocator
	if len(self.shared.order) == 0 {
		for layer in self.layers {
			render_layer_before_passes(layer, gpu, parameters)
		}
		return
	}
	for index in 0 ..< len(self.shared.order) {
		switch run in self.shared.order[index] {
		case Shared_Targets_Run_Own:
			render_layer_before_passes(self.layers[int(run)], gpu, parameters)
		case Shared_Targets_Run_Shared:
			render_orchestrator_render_shared_target(self, gpu, parameters, int(run))
		}
	}
}

// Draws the pass of the shared target at `target`: the draws of the
// layers routed into it, as the frame draws its layers, in the opaque
// pass and then the translucent one, with a depth and stencil of the
// targets' own. A target of another size than the frame's composites its
// draws with a layer composite of its size.
@(private = "file")
render_orchestrator_render_shared_target :: proc(
	self: ^Render_Orchestrator,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	target: int,
) {
	pass, pass_err := shared_targets_pass(&self.shared, gpu, parameters.context_, target)
	if pass_err != nil {
		draw_context_fail(parameters.context_, draw_error_message("Beginning a shared target's pass failed", pass_err))
		return
	}
	target_size := pass.size
	groups, cutoffs := shared_target_plan(&self.shared, self.layers[:], target)
	scissor_rect := paint_parameters_frame_scissor_in(parameters, target_size)
	state := pass_state_make(
		.Opaque,
		layer_depth_layout_for_groups(int(groups), paint_parameters_needs_horizon_depth_span(parameters)),
		scissor_rect,
		self.allocator,
	)
	state.depth_test_cutoff = cutoffs.depth_test
	state.opaque_pass_cutoff = cutoffs.opaque_pass
	frame_composite := parameters.layer_composite
	defer parameters.layer_composite = frame_composite
	if target_size != parameters.renderable_size {
		composited := make([dynamic]Draw_Groups_Composited, context.temp_allocator)
		writers := shared_targets_writers(&self.shared, target)
		for index in shared_targets_writers_next(&writers) {
			for &group in render_layer_draw_groups(self.layers[index]) {
				if id, composite, ok := group_composited(&group); ok {
					append(&composited, Draw_Groups_Composited{id, composite})
				}
			}
		}
		if len(composited) > 0 {
			parameters.layer_composite = shared_targets_layer_composite(&self.shared, target)
			frame := Composite_Frame {
				size         = target_size,
				sample_count = 1,
			}
			layer_composite_update(parameters.layer_composite, gpu, parameters.context_, frame, composited[:])
		}
	}
	stencil_clear := parameters.context_.caps.stencil_clear
	account := Group_Accounting {
		state           = &state,
		layer_composite = parameters.layer_composite,
		new_pass_clears = pass.targets.depth_stencil != nil && stencil_clear == .New_Pass,
	}
	writers := shared_targets_writers(&self.shared, target)
	for index in shared_targets_writers_next(&writers) {
		for &group in render_layer_draw_groups(self.layers[index]) {
			group_accounting_add(&account, &group)
		}
	}
	outer, err := paint_parameters_enter_pass(parameters, gpu, pass, state)
	if err == nil {
		shared_target_draw_pass(&self.shared, self.layers[:], target, groups, gpu, parameters)
		err = paint_parameters_leave_pass(parameters, gpu, outer)
	}
	if err != nil {
		draw_context_fail(parameters.context_, draw_error_message("Rendering a shared target's pass failed", err))
	}
}

// Draws the draws of the shared target `target`'s writers among `layers`,
// whose draw groups number `groups`, in its open pass: in the opaque pass and
// then the translucent one.
@(private = "file")
shared_target_draw_pass :: proc(
	shared: ^Shared_Targets,
	layers: []^Render_Layer,
	target: int,
	groups: u32,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
) {
	parameters.pass_state.pass = .Opaque
	if view_is_globe(&parameters.transform_params.view) {
		parameters.pass_state.current_layer = groups - 1
		writers := shared_targets_writers(shared, target)
		for index in shared_targets_writers_next(&writers) {
			render_layer_render(layers[index], gpu, parameters, .Bottom_Up, true)
		}
	} else {
		parameters.pass_state.current_layer = 0
		writers := shared_targets_writers(shared, target)
		for index in shared_targets_writers_next_back(&writers) {
			render_layer_render(layers[index], gpu, parameters, .Top_Down, true)
		}
	}
	parameters.pass_state.pass = .Translucent
	parameters.pass_state.current_layer = groups - 1
	writers := shared_targets_writers(shared, target)
	for index in shared_targets_writers_next(&writers) {
		render_layer_render(layers[index], gpu, parameters, .Bottom_Up, true)
	}
}

// Readies the buckets of the frame's sources for the frame's draws. Returns
// whether every source's were ready.
@(private)
render_orchestrator_upload_sources :: proc(
	self: ^Render_Orchestrator,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	still: bool,
) -> bool {
	context.allocator = self.allocator
	ready := true
	terrain_dirty := false
	for &slot, i in self.render_sources {
		source := (&slot.?) or_continue
		if !render_source_is_enabled(source) {
			continue
		}
		status := render_source_upload(source, gpu, &self.tile_store, context_, self.allocator)
		defer upload_status_destroy(&status, self.allocator)
		switch reason in status {
		case Upload_Status_Pending:
			ready = false
		case Upload_Status_Updated:
			terrain_dirty = true
		case string:
			if still {
				message := strings.builder_make(context.temp_allocator)
				strings.write_string(&message, "Source ")
				support.write_rust_debug_str(&message, mln_style.source_id(&self.sources_by_id[i]))
				strings.write_string(&message, " failed: ")
				strings.write_string(&message, reason)
				draw_context_fail(context_, strings.to_string(message))
			}
		case Upload_Status_Unchanged:
		}
	}
	if terrain_dirty {
		render_terrain_redraw_drapes(&self.terrain)
	}
	return ready
}

// The key of the texture of `ground`'s depth, nil where no layer reads it.
@(private = "file", require_results)
frame_ground_depth_key :: proc(ground: ^Frame_Ground) -> Maybe(Texture_Key) {
	depth := frame_ground_depth(ground)
	return depth.holder.key if depth != nil else nil
}

// Whether the last frame stood on the same ground as this one, on `ground` (nil
// for none), with the same texture of its depth.
@(private = "file", require_results)
same_ground :: proc(prev: ^Maybe(Draw_Frame_State_Ground), ground: ^Frame_Ground) -> bool {
	prev_ground, ok := &prev.?
	if !ok || ground == nil {
		return !ok && ground == nil
	}
	if prev_ground.depth_texture != frame_ground_depth_key(ground) {
		return false
	}
	elevation := support.weak_upgrade(prev_ground.elevation)
	defer support.arc_release(elevation)
	return elevation != nil && elevation == ground.elevation
}

// Compares this frame's draw-wide inputs against the previous frame and
// advances the corresponding epochs in `self.draw_epochs`.
@(private = "file")
render_orchestrator_advance_draw_epochs :: proc(self: ^Render_Orchestrator, paint_parameters: ^Paint_Parameters) {
	pixel_ratio_bits := transmute(u32)paint_parameters.pixel_ratio
	ground := paint_parameters.ground
	current_ground: Maybe(Draw_Frame_State_Ground)
	if ground != nil {
		current_ground = Draw_Frame_State_Ground {
			support.arc_downgrade(ground.elevation),
			frame_ground_depth_key(ground),
		}
	}
	current_shadow_epoch := paint_parameters.shadow.epoch if paint_parameters.shadow != nil else 0
	if prev, ok := &self.draw_frame_state.?; ok {
		if !view_equal(&prev.view, &paint_parameters.transform_params.view) ||
		   prev.pixel_ratio_bits != pixel_ratio_bits ||
		   prev.renderable_size != paint_parameters.renderable_size ||
		   prev.camera_moving != paint_parameters.camera_moving ||
		   prev.terrain != paint_parameters.terrain ||
		   prev.composites_with_frame_depth != paint_parameters.composites_with_frame_depth {
			self.draw_epochs.base += 1
			previous := prev.view
			prev.view = view_clone(&paint_parameters.transform_params.view)
			view_destroy(&previous)
			prev.pixel_ratio_bits = pixel_ratio_bits
			prev.renderable_size = paint_parameters.renderable_size
			prev.camera_moving = paint_parameters.camera_moving
			prev.terrain = paint_parameters.terrain
			prev.composites_with_frame_depth = paint_parameters.composites_with_frame_depth
		}
		if !same_ground(&prev.ground, ground) {
			self.draw_epochs.ground += 1
			prev.ground, current_ground = current_ground, prev.ground
		}
		if unused, has_ground := &current_ground.?; has_ground {
			support.weak_release(&unused.elevation)
		}
		if prev.shadow_epoch != current_shadow_epoch {
			self.draw_epochs.shadow += 1
			prev.shadow_epoch = current_shadow_epoch
		}
	} else {
		self.draw_epochs.base += 1
		self.draw_epochs.ground += 1
		self.draw_epochs.shadow += 1
		self.draw_frame_state = Draw_Frame_State {
			view                        = view_clone(&paint_parameters.transform_params.view),
			pixel_ratio_bits            = pixel_ratio_bits,
			renderable_size             = paint_parameters.renderable_size,
			camera_moving               = paint_parameters.camera_moving,
			terrain                     = paint_parameters.terrain,
			composites_with_frame_depth = paint_parameters.composites_with_frame_depth,
			ground                      = current_ground,
			shadow_epoch                = current_shadow_epoch,
		}
	}
}

// Makes the draws of the layers the frame draws, of the terrain, and of
// the sky and globe depth passes. Over terrain, the layers that drape
// over it make theirs in the terrain's drapes rather than in the frame,
// and those that stand on it stand on the frame's ground, whose depth
// draws first where a layer reads it.
//
// Returns the repaint request raised by layers during draw preparation
// in continuous mode.
@(private)
render_orchestrator_update_layer_draws :: proc(
	self: ^Render_Orchestrator,
	gpu: ^mln_gfx.Gpu,
	update_parameters: ^Update_Parameters,
	paint_parameters: ^Paint_Parameters,
	frame: ^Render_Frame,
) -> Repaint {
	context.allocator = self.allocator
	continuous := update_parameters.mode == .Continuous
	prepared: Repaint = Repaint_Idle{}
	size := paint_parameters.renderable_size
	pixel_ratio := paint_parameters.pixel_ratio
	resources := Resources {
		gpu      = gpu,
		context_ = paint_parameters.context_,
	}
	shared_targets_begin_frame(&self.shared, &resources, &self.routing, size, pixel_ratio)
	routes := self.shared.active
	if routes {
		for index in frame.layers {
			layer := self.layers[index]
			route := shared_targets_route(&self.shared, &self.routing, int(index), layer)
			render_layer_set_route(layer, route)
		}
	}
	// A layer stands on the ground in its shared target as on the map,
	// since a target is of the frame's size and projection.
	stands := false
	if frame.terrain {
		for index in frame.layers {
			if on_terrain_stands(render_layer_terrain(self.layers[index])) {
				stands = true
				break
			}
		}
	}
	fogs := fog_covers(&paint_parameters.fog)
	reads_depth := false
	for index in frame.layers {
		if on_terrain_reads_ground_depth(render_layer_terrain(self.layers[index]), fogs) {
			reads_depth = true
			break
		}
	}
	ground := render_terrain_update_ground(&self.terrain, paint_parameters, stands, reads_depth)
	support.arc_release(paint_parameters.ground)
	paint_parameters.ground = ground

	has_layer_casters := false
	for index in frame.layers {
		if render_layer_casts_shadow(self.layers[index]) {
			has_layer_casters = true
			break
		}
	}
	shadow_wanted :=
		(frame.terrain || has_layer_casters) &&
		update_parameters.mode != .Tile &&
		mln_style.evaluated_uniform(&paint_parameters.light.shadow_intensity) > 0.0 &&
		mln_style.evaluated_uniform(&paint_parameters.light.intensity) > 0.0
	content_elevation_m: [2]f64
	if shadow_wanted {
		content, raised := render_orchestrator_content_elevation(self, frame)
		for index in frame.layers {
			if tiles := render_orchestrator_layer_source_tiles(self, int(index)); tiles != nil {
				content.max = support.max_num(content.max, tiles.max_content_elevation)
			}
		}
		content_elevation_m = shadow_fit_receiver_bounds(&paint_parameters.transform_params.view, content, raised)
	}
	shadow := shadow_pass_update(
		&self.shadow_pass,
		paint_parameters.context_,
		&paint_parameters.transform_params.view,
		paint_parameters.light,
		&paint_parameters.transform_params.proj_matrix,
		paint_parameters.renderable_size,
		self.terrain.elevation,
		content_elevation_m,
		has_layer_casters,
		shadow_wanted,
		self.allocator,
	)
	support.arc_release(paint_parameters.shadow)
	paint_parameters.shadow = shadow

	render_orchestrator_advance_draw_epochs(self, paint_parameters)
	paint_parameters.draw_epochs = self.draw_epochs
	// Whether a 3D layer draws before the terrain's first surface, which
	// writes the depth of the ground and of the planet.
	needs_depth := false
	surface := false
	contents := source_contents_default(self.allocator)
	defer source_contents_destroy(&contents)
	for index in frame.layers {
		render_layer := self.layers[index]
		// Over terrain, a layer that drapes draws nothing onto the frame,
		// and its tile values draw in the drapes.
		drapes_layer := frame.terrain && on_terrain_drapes(render_layer_terrain(render_layer))
		route := render_layer_base(render_layer).route if routes else nil
		if drapes_layer && route == nil {
			render_layer_remove_frame_draws(render_layer)
			surface = true
			continue
		}
		source: Maybe(Frame_Source_Tiles)
		if found, finds := render_layer_found(render_layer).?; !finds || found.start != found.end {
			source = render_orchestrator_layer_source(self, int(index), &contents)
		}
		scaled_target: Maybe(mln_gfx.Size)
		if target, routed := route.?; routed {
			if target_size := shared_targets_size(&self.shared, target);
			   target_size != paint_parameters.renderable_size {
				scaled_target = target_size
			}
		}
		if routes {
			shared_targets_begin_layer(&self.shared, int(index), route)
		}
		stores := Frame_Stores {
			images     = &self.tile_store.ctx.images,
			atlas      = &self.tile_store.ctx.atlas,
			placements = &self.placements,
		}
		paint_parameters.shared_target_size = scaled_target
		render_layer_update_draws(render_layer, gpu, paint_parameters, source, &self.shared, stores)
		paint_parameters.shared_target_size = nil
		if continuous {
			prepared = repaint_merge(prepared, render_layer_repaint(render_layer))
		}
		if routes && !shared_targets_end_layer(&self.shared, render_layer_id(render_layer)) {
			// The layer draws on the map as it would unrouted: over
			// terrain, one that drapes draws in the drapes.
			render_layer_set_route(render_layer, nil)
			if drapes_layer {
				render_layer_remove_frame_draws(render_layer)
				surface = true
				continue
			}
			if scaled_target != nil {
				render_layer_update_draws(render_layer, gpu, paint_parameters, source, &self.shared, stores)
			}
		}
		// The surface that shows what a layer draws onto the ground
		// draws under it, where no stack started before.
		surface ||=
			frame.terrain && !render_layer_is_routed(render_layer) && render_layer_draws_on_ground(render_layer)
		needs_depth ||= scene_geometry_uses_scene_depth(render_layer_geometry(render_layer)) && !surface
	}
	if routes {
		shared_targets_finish_frame(&self.shared)
	}
	if paint_parameters.shadow != nil {
		casters := make([dynamic]Simple_Identity, context.temp_allocator)
		for layer in self.layers {
			group := render_layer_shadow_group(layer)
			if group != nil && group_draws(group) {
				append(&casters, group.id)
			}
		}
		terrain := self.terrain.elevation.id if self.terrain.elevation != nil else 0
		if !shadow_pass_set_casters(&self.shadow_pass, terrain, casters[:], self.allocator) {
			support.arc_release(paint_parameters.shadow)
			paint_parameters.shadow = nil
		}
	}
	stacks: Drape_Stacks
	if frame.terrain {
		draped_layers := make([dynamic]Drape_Stacks_Of_Layer, 0, len(frame.layers), self.allocator)
		defer delete(draped_layers)
		for index in frame.layers {
			layer := self.layers[index]
			// A routed layer draws in its shared target's pass, in no
			// stack.
			if render_layer_base(layer).route != nil {
				continue
			}
			if render_layer_draws_on_ground(layer) {
				append(&draped_layers, Drape_Stacks_Of_Layer{index, Draped{how = .On_Ground}})
				continue
			}
			draped: Maybe(Draped)
			mix := render_layer_resolved_lighting_mix(layer, paint_parameters.light)
			if on_terrain_drapes(render_layer_terrain(layer)) {
				layer_frame := paint_parameters_frame(paint_parameters)
				defer layer_frame_destroy(&layer_frame)
				if render_layer_surface_shading(layer, &layer_frame) != nil {
					draped = Draped{.Lit, mix}
				} else if render_layer_blends(layer) {
					draped = Draped{.Blends, mix}
				} else {
					draped = Draped{.Plain, mix}
				}
			}
			append(&draped_layers, Drape_Stacks_Of_Layer{index, draped})
		}
		stacks = drape_stacks_of(draped_layers[:], self.allocator)
	}
	drape_stacks_destroy(&self.stacks)
	self.stacks = stacks
	render_terrain_update_dems(
		&self.terrain,
		paint_parameters,
		proc(source_id: string, self: ^Render_Orchestrator) -> ^Source_Tiles {
			return render_orchestrator_source_tiles(self, source_id)
		},
		self,
	)
	if drapes := render_terrain_begin_drapes(&self.terrain, paint_parameters, drape_stacks_len(&self.stacks));
	   drapes != nil {
		drape_contents := source_contents_default(self.allocator)
		defer source_contents_destroy(&drape_contents)
		for stack in 0 ..< drape_stacks_len(&self.stacks) {
			lit := drape_stacks_lit_layer(&self.stacks, stack) != nil
			blend_light: Maybe([4]f32)
			if drape_stacks_lights_before_blending(&self.stacks, stack) {
				light := paint_parameters.light
				ground_light := ground_light_of(light, &paint_parameters.transform_params.view)
				factor := ground_light_flat_factor(&ground_light, 1.0)
				blend_light = [4]f32 {
					factor.r,
					factor.g,
					factor.b,
					mln_style.evaluated_uniform(&light.ground_lighting_mix),
				}
			}
			for index in drape_stacks_layers(&self.stacks, stack) {
				source := render_orchestrator_layer_source(self, int(index), &drape_contents)
				drapes_key_layer(drapes, stack, self.layers[index], source, lit, blend_light)
			}
		}
		allow_defer := update_parameters.mode == .Continuous && update_parameters.still_image == 0
		drapes_choose(
			drapes,
			paint_parameters,
			update_parameters.style.style.global_state,
			update_parameters.time_point,
			allow_defer,
		)
		for stack in 0 ..< drape_stacks_len(&self.stacks) {
			for index in drape_stacks_layers(&self.stacks, stack) {
				render_layer := self.layers[index]
				source := render_orchestrator_layer_source(self, int(index), &drape_contents)
				stores := Frame_Stores {
					images     = &self.tile_store.ctx.images,
					atlas      = &self.tile_store.ctx.atlas,
					placements = &self.placements,
				}
				drapes_update_layer(drapes, stack, gpu, paint_parameters, render_layer, source, stores)
				if continuous {
					prepared = repaint_merge(prepared, render_layer_repaint(render_layer))
				}
			}
		}
		drapes_finish_update(drapes, paint_parameters.context_)
	}
	sky, _ := &frame.sky.? // nil without a sky
	sky_pass_update(&self.sky_pass, gpu, paint_parameters, sky, self.allocator)
	// Where the terrain's surface draws, its depth is the planet's: a
	// sea-level planet would hide the ground below sea level and the
	// drawn ground's limb. The 3D layers before the first surface stand
	// behind the surface's depth, drawn first.
	needs_globe_depth := (needs_depth || sky_pass_has_atmosphere(&self.sky_pass)) && !surface
	globe_cover := globe_depth_pass_update(
		&self.globe_depth_pass,
		gpu,
		paint_parameters.context_,
		&paint_parameters.transform_params.view,
		update_parameters,
		needs_globe_depth,
		self.allocator,
	)
	defer delete(globe_cover, self.allocator)
	ground_shadow_pass_update(
		&self.ground_shadow_pass,
		gpu,
		paint_parameters,
		update_parameters,
		frame.background_lighting_mix,
		self.layers[:],
		globe_cover,
	)
	ground_depth := paint_parameters.ground != nil && frame_ground_depth(paint_parameters.ground) != nil
	render_terrain_update_draws(
		&self.terrain,
		gpu,
		paint_parameters,
		&self.stacks,
		self.layers[:],
		needs_depth && surface,
		ground_depth,
	)
	return prepared
}

// Counts draw groups and computes pass cutoffs for the writers routed into
// shared `target`.
@(private = "file")
shared_target_plan :: proc(
	shared: ^Shared_Targets,
	layers: []^Render_Layer,
	target: int,
) -> (
	groups: u32,
	cutoffs: Pass_Cutoffs,
) {
	counted := shared_targets_writers(shared, target)
	for index in shared_targets_writers_next(&counted) {
		groups += count_draw_groups(layers[index])
	}
	count: Pass_Cutoffs_Count
	writers := shared_targets_writers(shared, target)
	for index in shared_targets_writers_next(&writers) {
		pass_cutoffs_count(&count, layers[index], true)
	}
	return groups, pass_cutoffs_of(count)
}

// Layer-index cutoffs for a pass's draw groups.
@(private)
Pass_Cutoffs :: struct {
	// Draw groups above the lowest active 3D volume layer, which draw without
	// sublayer depth testing.
	depth_test:  u32,
	// Draw groups above the lowest active layer that draws 3D volume geometry,
	// bypasses depth testing (`Depth_Off`) or is lent the pass
	// (`Lend_At.Pass`), which draw in the translucent pass rather than ahead
	// of it in the opaque pass.
	opaque_pass: u32,
}

// Steps `cutoff`, the count of draw groups above the lowest that ends the
// opaque pass's reach (`Pass_Cutoffs.opaque_pass`), past a group, which
// starts the count where it `ends` the reach and none did below it.
@(private)
step_opaque_cutoff :: proc(cutoff: ^Maybe(u32), ends: bool) {
	if above, ok := &cutoff.?; ok {
		above^ += 1
	} else if ends {
		cutoff^ = 0
	}
}

// The cutoffs of a pass over the layers that `pass_cutoffs_count` took. The zero
// value is a pass without layers.
@(private = "file")
Pass_Cutoffs_Count :: struct {
	depth_test:  Maybe(u32),
	opaque_pass: Maybe(u32),
}

// Takes `layer`, the next of a pass's layers, and whether it actually draws in
// the pass. An inactive (routed-away) layer still advances an already-triggered
// cutoff by its group count because `draws_skip` steps `current_layer` past its
// slots, but it does not trigger a cutoff for this pass.
@(private = "file")
pass_cutoffs_count :: proc(self: ^Pass_Cutoffs_Count, layer: ^Render_Layer, active: bool) {
	groups := render_layer_draw_groups(layer)
	for &group in groups {
		step_opaque_cutoff(&self.opaque_pass, active && group_bypasses_depth(&group))
	}
	volume := active && scene_geometry_uses_scene_depth(render_layer_geometry(layer))
	if above, ok := &self.depth_test.?; ok {
		above^ += u32(len(groups))
	} else if len(groups) > 0 && volume {
		self.depth_test = 0
	}
	// The lent pass draws after the layer's main group, which still draws
	// in the opaque pass.
	if (volume || active && render_layer_lends_in_pass(layer)) && len(groups) > 0 && self.opaque_pass == nil {
		self.opaque_pass = 0
	}
}

@(private = "file", require_results)
pass_cutoffs_of :: proc(count: Pass_Cutoffs_Count) -> Pass_Cutoffs {
	return {depth_test = count.depth_test.? or_else 0, opaque_pass = count.opaque_pass.? or_else 0}
}
