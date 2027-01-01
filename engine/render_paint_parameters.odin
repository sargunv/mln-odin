package mln_engine

import "base:intrinsics"
import "core:fmt"
import "core:slice"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// A draw group drawing into the layer composite's texture, from
// `paint_parameters_begin_composited` to
// `paint_parameters_end_composited`, which every group that begins must
// reach, on every path. A plain value that owns nothing.
@(private)
Composited :: struct {
	group:                        Simple_Identity,
	// The frame's pass, which resumes after the group's draws.
	frame:                        Open_Pass,
	// Whether the texture's pass began.
	began:                        bool,
	// Whether the group drew with its own depth/stencil rather than the
	// frame's (so the resumed frame pass clears stencil instead of loading it).
	own_stencil:                  bool,
	// Saved suspension/restart counts of the suspended outer pass.
	outer_composites:             int,
	outer_frame_depth_composites: int,
	outer_backdrop_composites:    int,
	outer_restarts_stencil:       bool,
}

// The camera of an encode, or of a drape, with the matrices its draws project
// with. Free it with `transform_parameters_destroy`. It is a movable value.
@(private)
Transform_Parameters :: struct {
	proj_matrix:              matrix[4, 4]f64,
	aligned_proj_matrix:      matrix[4, 4]f64,
	near_clipped_proj_matrix: matrix[4, 4]f64,
	// Largest visible clip w for this projection. Orthographic drapes
	// have w = 1 regardless of the map camera's pitch.
	max_clip_w:               f32,
	view:                     View, // Owned.
	// The pixel scale that the draws size what they size in pixels at
	// (`projection_pixel_scale`): `view`'s, or in a drape over the globe
	// the globe's.
	pixel_scale:              f64,
	// The projections of tiles in `view` that layers asked for.
	tile_projections:         Tile_Projections, // Owned.
}

// The transform of an encode of the map at `view`, of which it takes a
// reference of its own. Returns memory from `allocator`; free it with
// `transform_parameters_destroy`.
@(private, require_results)
transform_parameters_make :: proc(view: ^View, allocator := context.allocator) -> Transform_Parameters {
	state := view_clone(view)
	// Update the default matrices to the current viewport dimensions.
	near_z := view_horizon_near_z(&state)
	proj_matrix := view_projection_matrix_with(&state, near_z, false)

	// Also compute a projection matrix that aligns with the current pixel
	// grid, taking into account odd viewport sizes.
	aligned_proj_matrix := view_projection_matrix_with(&state, near_z, true)

	near_clipped_proj_matrix := view_projection_matrix_with(&state, view_volume_near_z(&state), false)

	return {
		proj_matrix = proj_matrix,
		aligned_proj_matrix = aligned_proj_matrix,
		near_clipped_proj_matrix = near_clipped_proj_matrix,
		max_clip_w = f32(view_far_z(&state)),
		pixel_scale = projection_pixel_scale(view_projection(&state), &state),
		view = state,
		tile_projections = tile_projections_default(allocator),
	}
}

// The transform of a drape of the tile `tile` in `view`'s map, which
// draws the map's layers into the tile's texture: an orthographic
// projection of the tile's square of the world, in pixels at the
// view's scale, onto the whole target, the tile's north edge at clip
// y = 1, every depth at clip z = 0. The view stays `view`, so zoom and
// bearing are its own; `pixel_scale` is that of the map the drape
// shows on, the globe's where `view` is its Mercator camera. Returns memory
// from `allocator`; free it with `transform_parameters_destroy`.
@(private, require_results)
transform_parameters_for_drape :: proc(
	view: ^View,
	pixel_scale: f64,
	tile: Unwrapped_Tile_ID,
	allocator := context.allocator,
) -> Transform_Parameters {
	// The tile's square of the world: its corner, and its side.
	tile_matrix := view_tile_matrix(view, tile)
	x, y := tile_matrix[0, 3], tile_matrix[1, 3]
	side := tile_matrix[0, 0] * f64(mln_style.EXTENT)
	proj_matrix := glam.d_mat4_from_cols(
		{2.0 / side, 0.0, 0.0, 0.0},
		{0.0, -2.0 / side, 0.0, 0.0},
		{0.0, 0.0, 0.0, 0.0},
		{-1.0 - 2.0 * x / side, 1.0 + 2.0 * y / side, 0.0, 1.0},
	)
	return {
		proj_matrix = proj_matrix,
		aligned_proj_matrix = proj_matrix,
		near_clipped_proj_matrix = proj_matrix,
		max_clip_w = 1.0,
		view = view_clone(view),
		pixel_scale = pixel_scale,
		tile_projections = tile_projections_default(allocator),
	}
}

@(private)
transform_parameters_destroy :: proc(self: ^Transform_Parameters) {
	view_destroy(&self.view)
	tile_projections_destroy(&self.tile_projections)
	self^ = {}
}

// The projection of the tile `tile_id`, with the projection matrix
// aligned to the pixel grid or not.
@(private, require_results)
transform_parameters_projection_data_for_tile :: proc(
	self: ^Transform_Parameters,
	tile_id: Unwrapped_Tile_ID,
	aligned: bool,
) -> Projection_Data {
	return view_projection_data_with(&self.view, tile_id, &self.aligned_proj_matrix if aligned else &self.proj_matrix)
}

// Where a draw draws in the open pass: the pass's attachments' formats, and
// the scissor rect within them, which covers some of them.
@(private)
Draw_Target :: struct {
	targets: mln_gfx.Target_Formats,
	scissor: mln_gfx.Scissor,
}

// Per-pass mutable state scoped to one open GPU render pass. Free it with
// `pass_state_destroy`. It is a movable value.
@(private)
Pass_State :: struct {
	open_pass:                        Maybe(Open_Pass),
	// Remaining composited draw groups that will suspend and resume this pass.
	remaining_composites:             int,
	// Remaining composited draw groups that load the frame's own depth and
	// stencil attachments (`layer_composite_draws_with_frame_depth`).
	remaining_frame_depth_composites: int,
	// Remaining composited draw groups that read a backdrop copy of the frame
	// (`layer_composite_reads_backdrop`).
	remaining_backdrop_composites:    int,
	// Whether a `Stencil_Clear_Method.New_Pass` restart can occur inside this
	// pass.
	restarts_for_stencil:             bool,
	pass:                             Pass,
	current_layer:                    u32,
	depth_layout:                     Layer_Depth_Layout,
	// The number of draw groups above the lowest active 3D volume layer,
	// which draw without sublayer depth testing
	// (`render_orchestrator_pass_cutoffs`).
	depth_test_cutoff:                u32,
	// The number of draw groups above the lowest active layer that draws 3D
	// volume geometry or bypasses depth testing (`Depth_Off`), which draw in
	// the translucent pass rather than ahead of it in the opaque pass
	// (`render_orchestrator_pass_cutoffs`).
	opaque_pass_cutoff:               u32,
	scissor_rect:                     mln_gfx.Scissor,
	// The stencil value of each tile whose mask the stencil buffer holds,
	// never 0.
	tile_clipping_mask_ids:           mln_style.Sorted_Map(Unwrapped_Tile_ID, u8), // Owned.
	// Next free stencil value (`1..=255`), or 0 once `255` has been used.
	next_stencil_id:                  u8,
}

// A fresh pass state with no mid-pass compositing or stencil-clear
// restarts. Returns memory from `allocator`; free it with
// `pass_state_destroy`.
@(private, require_results)
pass_state_make :: proc(
	pass: Pass,
	depth_layout: Layer_Depth_Layout,
	scissor_rect: mln_gfx.Scissor,
	allocator := context.allocator,
) -> Pass_State {
	return {
		pass = pass,
		depth_layout = depth_layout,
		opaque_pass_cutoff = 0,
		scissor_rect = scissor_rect,
		tile_clipping_mask_ids = mln_style.sorted_map_make(
			Unwrapped_Tile_ID,
			u8,
			nil,
			nil,
			unwrapped_tile_id_cmp,
			allocator,
		),
		next_stencil_id = 1,
	}
}

@(private)
pass_state_destroy :: proc(self: ^Pass_State) {
	mln_style.sorted_map_destroy(&self.tile_clipping_mask_ids)
	self^ = {}
}

@(private = "file")
pass_state_reset_stencil :: proc(self: ^Pass_State) {
	mln_style.sorted_map_clear(&self.tile_clipping_mask_ids)
	self.next_stencil_id = 1
}

@(private = "file", require_results)
pass_state_remaining_stencil_ids :: proc(self: ^Pass_State) -> int {
	if self.next_stencil_id == 0 {
		return 0
	}
	return int(max(u8) - self.next_stencil_id) + 1
}

// Takes the next free stencil value; returns 0 where every value is used.
@(private = "file", require_results)
pass_state_take_stencil_id :: proc(self: ^Pass_State) -> u8 {
	id := self.next_stencil_id
	if id == 0 {
		return 0
	}
	self.next_stencil_id = id + 1 // Wraps to 0 after 255.
	return id
}

// Accounts for `group` in this pass's remaining compositing counts and
// worst-case `Stencil_Clear_Method.New_Pass` stencil budget. `layer_composite`
// may be nil.
@(private)
pass_state_account_group :: proc(
	self: ^Pass_State,
	group: ^Group,
	layer_composite: ^Layer_Composite,
	stencil_budget: ^int,
	new_pass_clears: bool,
) {
	if id, _, composited := group_composited(group);
	   composited && layer_composite != nil && layer_composite_composites(layer_composite, id) {
		self.remaining_composites += 1
		if layer_composite_draws_with_frame_depth(layer_composite, id) {
			self.remaining_frame_depth_composites += 1
		}
		if layer_composite_reads_backdrop(layer_composite, id) {
			self.remaining_backdrop_composites += 1
		}
	}
	if new_pass_clears {
		stencil_budget^ = intrinsics.saturating_add(stencil_budget^, group_stencil_budget(group))
		if stencil_budget^ > PAINT_PARAMETERS_MAX_STENCIL_VALUE {
			self.restarts_for_stencil = true
		}
	}
}

// A pass of the backend's `Gpu` that draws draw into, and its
// attachments' size and formats. Its depth and stencil's store ops say what
// reads them once the pass is done; `paint_parameters_enter_pass` upgrades
// them only where the pass actually suspends or restarts for stencil clears.
@(private)
Open_Pass :: struct {
	label:         string, // Borrowed: static.
	color:         Maybe(mln_gfx.Color_Attachment),
	depth_stencil: Maybe(mln_gfx.Depth_Stencil_Attachment),
	size:          mln_gfx.Size,
	targets:       mln_gfx.Target_Formats,
}

// The pass over the same attachments that loads them, with the
// stencil as `stencil` says.
@(private = "file", require_results)
open_pass_loading :: proc(self: ^Open_Pass, stencil: mln_gfx.Load_Op(u32)) -> Open_Pass {
	loading := self^
	if color, ok := &loading.color.?; ok {
		color.load = mln_gfx.Load_Op_Load{}
	}
	if depth_stencil, ok := &loading.depth_stencil.?; ok {
		depth_stencil.depth = mln_gfx.Load_Op_Load{}
		depth_stencil.stencil = stencil
	}
	return loading
}

@(private = "file", require_results)
open_pass_desc :: proc(self: ^Open_Pass) -> mln_gfx.Pass_Desc {
	return {label = self.label, color = self.color, depth_stencil = self.depth_stencil}
}

// The state of a frame's encode: the renderer's GPU state, which the
// encode changes, the frame's camera and values, and the active pass's state.
//
// Its borrowed pointers and slices are valid until the encode, or the drape's,
// ends: don't store one. It owns its references to the ground and the shadow,
// and its pass state: free it with `paint_parameters_destroy`.
@(private)
Paint_Parameters :: struct {
	context_:                    ^Draw_Context `debug:"context"`, // Borrowed: valid until the encode ends.
	transform_params:            ^Transform_Parameters, // Borrowed: valid until the encode ends.
	// Whether a gesture or an animation moves the camera: draws favor speed
	// over crispness then.
	camera_moving:               bool,
	// The frame's time, from the host's clock; nil in still modes.
	time_point:                  Maybe(time.Tick),
	// The shapes the frame's placement tested, while a layer the frame
	// draws reads them.
	collision_shapes:            []Tested_Shape, // Borrowed: valid until the encode ends.
	// The light of the frame.
	light:                       ^Evaluated_Light, // Borrowed: valid until the encode ends.
	pixel_ratio:                 f32,
	renderable_size:             mln_gfx.Size,
	pixels_to_gl_units:          [2]f32,
	// The main frame's scissor rect (before any per-pass override).
	frame_scissor:               mln_gfx.Scissor,
	// The masks of the tiles that the frame's draw groups can clip to.
	clip_masks:                  ^Clip_Masks, // Borrowed: valid until the encode ends.
	// What the frame's layers drawn as a whole draw into and composite with;
	// nil while preparing drape draws that don't render passes.
	layer_composite:             ^Layer_Composite, // Borrowed: valid until the encode ends.
	// Whether a layer drawn as a whole can draw with the frame's depth and
	// stencil: the frame has them, and a pass can draw into them together
	// with the layer composite's texture.
	composites_with_frame_depth: bool,
	// Whether the draws target the main map frame or a terrain drape (and if
	// so, whether the terrain surface shades it).
	into:                        Draws_Into,
	// Pixel size of the scaled shared target while preparing a layer routed
	// into one whose dimensions differ from `renderable_size`.
	shared_target_size:          Maybe(mln_gfx.Size),
	// Whether the frame draws terrain, under which 2D layers draw without
	// depth.
	terrain:                     bool,
	// The ground that the layers that stand on terrain stand on, where the
	// frame has terrain and such layers; nil elsewhere.
	ground:                      ^Frame_Ground, // Strong.
	// The sky's fog. Disabled in drapes, which the surface fogs.
	fog:                         Fog,
	// The frame's directional shadow map and fitted frustum when shadows are
	// active (nil in drapes, tile mode, or when shadows are disabled).
	shadow:                      ^Frame_Shadow, // Strong.
	symbol_fade_change:          f32,
	// Per-pass mutable state for the currently open GPU render pass.
	pass_state:                  Pass_State, // Owned.
	// Epochs of the frame-wide inputs for retaining unchanged layer draws.
	draw_epochs:                 Draw_Frame_Epochs,
	// Where the frame draws the map as it lends layers the backend's
	// commands (`Lent.projection`),
	// set before the first lend.
	lent_transform:              Maybe(Frame_Transform),
}

// Monotonic epochs for the frame-wide inputs that layers read during
// `Layer_Type.prepare`. A layer whose own state,
// tiles, and relevant epochs haven't changed since it last prepared can keep
// its previous frame's draws.
@(private)
Draw_Frame_Epochs :: struct {
	// Camera view, target size, pixel ratio, moving flag, terrain flag,
	// frame depth compositing, or a failed previous submission.
	base:   u64,
	// Evaluated light changed.
	light:  u64,
	// Terrain ground elevation or depth texture changed.
	ground: u64,
	// Directional shadow map frustum or texture changed.
	shadow: u64,
	// Style images changed.
	images: u64,
}

// How 2D layers and 3D volumes partition the `[0, 1]` depth range.
//
// The default is `LAYER_DEPTH_LAYOUT_DEFAULT`, not the zero value.
@(private)
Layer_Depth_Layout :: struct {
	// Upper bound of the 3D volume depth range `[0.0, range_size]`.
	range_size: f32,
	// Depth spacing between consecutive 2D sub-layers.
	step:       f32,
	// Non-zero viewport depth span `(d - span, d)` when a flat view shows
	// the horizon, so GPUs that clip against quantized window depth (Mali)
	// still cut 2D layers at the far plane. Zero otherwise.
	span:       f32,
}

@(private)
LAYER_DEPTH_LAYOUT_DEFAULT :: Layer_Depth_Layout {
	range_size = 1.0,
	step       = PAINT_PARAMETERS_DEPTH_EPSILON,
}

// Maximum share of `[0, 1]` reserved for 2D layers on horizon frames,
// leaving at least `[0.0, 0.75]` for 3D volumes.
@(private = "file")
LAYER_DEPTH_LAYOUT_HORIZON_MAX_2D_SHARE :: f32(0.25)
// Target per-sublayer spacing on horizon frames (`span = 0.75 / 512 ≈ 0.00146`).
@(private = "file")
LAYER_DEPTH_LAYOUT_HORIZON_TARGET_STEP :: f32(1.0) / f32(512.0)

// Depth layout for `groups` draw groups. When `horizon` is true (flat
// Mercator with the horizon in view and no terrain), each 2D sub-layer
// gets a non-zero viewport depth span disjoint from its neighbors.
@(private, require_results)
layer_depth_layout_for_groups :: proc(groups: int, horizon: bool) -> Layer_Depth_Layout {
	slots := f32((groups + 2) * int(PAINT_PARAMETERS_NUM_SUBLAYERS))
	if !horizon {
		step := PAINT_PARAMETERS_DEPTH_EPSILON
		return {range_size = 1.0 - slots * step, step = step}
	}
	step := support.clamp_nan(
		LAYER_DEPTH_LAYOUT_HORIZON_MAX_2D_SHARE / slots,
		PAINT_PARAMETERS_DEPTH_EPSILON,
		LAYER_DEPTH_LAYOUT_HORIZON_TARGET_STEP,
	)
	return {range_size = 1.0 - slots * step, step = step, span = 0.75 * step}
}

@(private, require_results)
layer_depth_layout_sublayer_depth :: proc(self: Layer_Depth_Layout, current_layer: u32, sub_layer: Sub_Layer) -> f32 {
	// Wraps: `current_layer` is `max(u32)` in a pass without draw groups.
	steps := (1 + current_layer) * u32(PAINT_PARAMETERS_NUM_SUBLAYERS) + u32(sub_layer)
	return self.range_size + f32(steps) * self.step
}

// The render target's dimensions, pixel ratio, scissor, and depth-compositing capability.
@(private)
Paint_Target :: struct {
	pixel_ratio:                 f32,
	renderable_size:             mln_gfx.Size,
	scissor_rect:                mln_gfx.Scissor,
	composites_with_frame_depth: bool,
}

@(private)
PAINT_PARAMETERS_NUM_SUBLAYERS :: i32(SUB_LAYER_COUNT)
@(private)
PAINT_PARAMETERS_DEPTH_EPSILON :: f32(1.0) / f32(1 << 16)
@(private)
PAINT_PARAMETERS_MAX_STENCIL_VALUE :: int(max(u8))

// The parameters of the encode of `frame` into `target`, which clips with
// `clip_masks` and composites with `layer_composite`. Borrows all but `target`
// for the encode. Returns memory from `allocator`; free it with
// `paint_parameters_destroy`.
@(private, require_results)
paint_parameters_make :: proc(
	context_: ^Draw_Context,
	clip_masks: ^Clip_Masks,
	layer_composite: ^Layer_Composite,
	frame: ^Render_Frame,
	target: Paint_Target,
	allocator := context.allocator,
) -> Paint_Parameters {
	transform_params := &frame.transform
	state := &transform_params.view
	size := view_size(state)
	pixels_to_gl_units := [2]f32{2.0 / f32(size.width), -2.0 / f32(size.height)}
	sky, _ := &frame.sky.? // nil without a sky

	return {
		context_ = context_,
		transform_params = transform_params,
		camera_moving = frame.camera_moving,
		time_point = frame.time_point,
		collision_shapes = frame.collision_shapes.tested_shapes[:] if frame.collision_shapes != nil else nil,
		light = &frame.light,
		pixel_ratio = target.pixel_ratio,
		renderable_size = target.renderable_size,
		pixels_to_gl_units = pixels_to_gl_units,
		frame_scissor = target.scissor_rect,
		clip_masks = clip_masks,
		layer_composite = layer_composite,
		composites_with_frame_depth = target.composites_with_frame_depth,
		into = Draws_Into_Map{},
		terrain = frame.terrain,
		fog = fog_evaluate(sky, state),
		symbol_fade_change = frame.symbol_fade_change,
		pass_state = pass_state_make(.Opaque, LAYER_DEPTH_LAYOUT_DEFAULT, target.scissor_rect, allocator),
	}
}

@(private)
paint_parameters_destroy :: proc(self: ^Paint_Parameters) {
	support.arc_release(self.ground)
	support.arc_release(self.shadow)
	pass_state_destroy(&self.pass_state)
	self^ = {}
}

// The parameters of the encode of a drape, which draws the frame's layers into
// a texture of `size` with `transform` (`transform_parameters_for_drape`): with
// the transform's view, the frame's GPU state and values, its own clip masks
// and stencil values, optional `layer_composite` (only needed when rendering
// passes, nil otherwise), and the whole target as the scissor. Borrows `self`,
// which nothing else uses until the drape's parameters are freed with
// `paint_parameters_destroy`, and the others. Returns memory from `allocator`.
@(private, require_results)
paint_parameters_drape :: proc(
	self: ^Paint_Parameters,
	transform: ^Transform_Parameters,
	clip_masks: ^Clip_Masks,
	layer_composite: ^Layer_Composite,
	size: mln_gfx.Size,
	into: Draws_Into,
	allocator := context.allocator,
) -> Paint_Parameters {
	proj_matrix := &transform.proj_matrix
	pixels_to_gl_units := [2]f32 {
		f32(proj_matrix[0, 0] / transform.pixel_scale),
		f32(proj_matrix[1, 1] / transform.pixel_scale),
	}
	scissor := mln_gfx.scissor_whole(size)
	return {
		context_           = self.context_,
		transform_params   = transform,
		camera_moving      = self.camera_moving,
		time_point         = self.time_point,
		collision_shapes   = self.collision_shapes,
		light              = self.light,
		pixel_ratio        = drape_pixel_ratio(pixels_to_gl_units, size),
		renderable_size    = size,
		pixels_to_gl_units = pixels_to_gl_units,
		frame_scissor      = scissor,
		clip_masks         = clip_masks,
		layer_composite    = layer_composite,
		into               = into,
		terrain            = false,
		fog                = FOG_NONE,
		// A drape draws no symbols, and keeps no fade of theirs.
		symbol_fade_change = 1.0,
		pass_state         = pass_state_make(.Opaque, LAYER_DEPTH_LAYOUT_DEFAULT, scissor, allocator),
		draw_epochs        = self.draw_epochs,
	}
}

// Texels of a drape of `size` per logical pixel of the view, of which one spans
// `pixels_to_gl_units[0]` of the two units that the drape is wide in clip space.
@(private = "file", require_results)
drape_pixel_ratio :: proc(pixels_to_gl_units: [2]f32, size: mln_gfx.Size) -> f32 {
	return support.max_num(f32(size.width) * 0.5 * abs(pixels_to_gl_units[0]), 1e-6)
}

// What a drape's draws read of its frame but for what follows from its side, the
// world size and the pixel ratio, which are zero: the key of a drape says with it
// whether the drape can stay before its side is settled. A drape uses its own
// projection and leaves fog and ground lighting to the terrain surface.
@(private, require_results)
drape_paint_params :: proc(transform: ^Transform_Parameters) -> mln_gfx.Global_Paint_Params_UBO {
	proj := &transform.proj_matrix
	pixels_to_gl_units := [2]f32{f32(proj[0, 0] / transform.pixel_scale), f32(proj[1, 1] / transform.pixel_scale)}
	fog := FOG_NONE
	return global_paint_params_ubo(transform, {}, pixels_to_gl_units, 0.0, 1.0, &fog, nil)
}

// The frame as a layer reads it, to make its draws. It holds references of its
// own to the ground and the shadow: free it with `layer_frame_destroy`.
@(private, require_results)
paint_parameters_frame :: proc(self: ^Paint_Parameters) -> Layer_Frame {
	return {
		view = &self.transform_params.view,
		transform_params = self.transform_params,
		camera_moving = self.camera_moving,
		light = self.light,
		pixel_ratio = self.pixel_ratio,
		renderable_size = self.renderable_size,
		pixels_to_gl_units = self.pixels_to_gl_units,
		terrain = self.terrain,
		fog = fog_covers(&self.fog),
		composites_with_frame_depth = self.composites_with_frame_depth,
		ground = support.arc_clone(self.ground),
		shadow = support.arc_clone(self.shadow),
		time_point = self.time_point,
		placement_fade = self.symbol_fade_change,
		collision_shapes = self.collision_shapes,
		clip_depth = self.context_.caps.clip_depth,
		into = self.into,
	}
}

// What every draw of the encode reads of its frame: the target's size
// and the pixels' scale, the camera, the frame's values, its light and its fog.
@(private, require_results)
paint_parameters_global_paint_params :: proc(self: ^Paint_Parameters) -> mln_gfx.Global_Paint_Params_UBO {
	ground_light: Maybe(Ground_Light)
	if _, drape := self.into.(Draws_Into_Drape); !drape {
		ground_light = ground_light_of(self.light, &self.transform_params.view)
	}
	return global_paint_params_ubo(
		self.transform_params,
		self.renderable_size,
		self.pixels_to_gl_units,
		self.pixel_ratio,
		self.symbol_fade_change,
		&self.fog,
		ground_light,
	)
}

// The paint parameters that the frame's draws read instead of the
// context's global ones, which the renderer writes for the map's: a
// drape's own, or a scaled shared target's.
@(private, require_results)
paint_parameters_own_paint_params :: proc(
	self: ^Paint_Parameters,
) -> (
	params: mln_gfx.Global_Paint_Params_UBO,
	ok: bool,
) {
	if _, map_ := self.into.(Draws_Into_Map); !map_ {
		return paint_parameters_global_paint_params(self), true
	}
	size := self.shared_target_size.? or_return
	rel := f32(size.height) / f32(max(self.renderable_size.height, 1))
	params = paint_parameters_global_paint_params(self)
	params.world_size = {f32(size.width), f32(size.height)}
	params.pixel_ratio = support.max_num(self.pixel_ratio * rel, 1e-6)
	return params, true
}

// The size and formats of the attachments that draws draw into
// now, `ok` false outside a pass.
@(private)
paint_parameters_pass_target :: proc(
	self: ^Paint_Parameters,
) -> (
	size: mln_gfx.Size,
	targets: mln_gfx.Target_Formats,
	ok: bool,
) {
	pass := self.pass_state.open_pass.? or_return
	return pass.size, pass.targets, true
}

// The frame's scissor rect in a target of `size`: scaled with the
// target, for one of another size than the frame's.
@(private, require_results)
paint_parameters_frame_scissor_in :: proc(self: ^Paint_Parameters, size: mln_gfx.Size) -> mln_gfx.Scissor {
	base := self.frame_scissor
	if size == self.renderable_size {
		return base
	}
	sx := f64(size.width) / f64(max(self.renderable_size.width, 1))
	sy := f64(size.height) / f64(max(self.renderable_size.height, 1))
	return {
		x = support.saturating_cast(u32, support.round(f64(base.x) * sx)),
		y = support.saturating_cast(u32, support.round(f64(base.y) * sy)),
		width = support.saturating_cast(u32, support.round(f64(base.width) * sx)),
		height = support.saturating_cast(u32, support.round(f64(base.height) * sy)),
	}
}

// Where draws draw now; `ok` is false outside a pass or where none of the
// pass's scissor rect is within its attachments.
@(private)
paint_parameters_draw_target :: proc(self: ^Paint_Parameters) -> (target: Draw_Target, ok: bool) {
	size, targets := paint_parameters_pass_target(self) or_return
	scissor := mln_gfx.scissor_clamp(self.pass_state.scissor_rect, size)
	if mln_gfx.scissor_is_empty(scissor) {
		return
	}
	return {targets = targets, scissor = scissor}, true
}

// Begins a GPU render pass configured by `state`, which it takes ownership
// of. The caller draws in it, and ends it with `paint_parameters_leave_pass`,
// which takes `outer`, the enclosing `Pass_State`. With an `err`, no pass began,
// and the enclosing state is back already.
//
// Depth and stencil `Store_Op`s are upgraded to `.Store` only when
// `state` indicates a remaining composite or `New_Pass` stencil restart
// will reload them.
@(private, require_results)
paint_parameters_enter_pass :: proc(
	self: ^Paint_Parameters,
	gpu: ^mln_gfx.Gpu,
	pass: Open_Pass,
	state: Pass_State,
) -> (
	outer: Pass_State,
	err: mln_gfx.Gpu_Error,
) {
	outer = self.pass_state
	self.pass_state = state
	if err = paint_parameters_begin_open(self, gpu, pass); err != nil {
		pass_state_destroy(&self.pass_state)
		self.pass_state = outer
		outer = {}
	}
	return outer, err
}

// Ends the pass that `paint_parameters_enter_pass` began and restores `outer`,
// the state it returned, also where the pass fails to end.
@(private, require_results)
paint_parameters_leave_pass :: proc(
	self: ^Paint_Parameters,
	gpu: ^mln_gfx.Gpu,
	outer: Pass_State,
) -> mln_gfx.Gpu_Error {
	err := paint_parameters_end_pass(self, gpu)
	pass_state_destroy(&self.pass_state)
	self.pass_state = outer
	return err
}

// Begins `pass` on `gpu`, upgrading its store ops according to
// `self.pass_state`.
@(private = "file")
paint_parameters_begin_open :: proc(self: ^Paint_Parameters, gpu: ^mln_gfx.Gpu, pass: Open_Pass) -> mln_gfx.Gpu_Error {
	pass := pass
	desc := paint_parameters_resumable(self, &pass)
	mln_gfx.gpu_begin_pass(gpu, &desc) or_return
	self.pass_state.open_pass = pass
	return nil
}

// Begins `pass` on `gpu` with its exact `open_pass_desc`, without upgrading store
// ops (used for backdrop copy and frame present passes).
@(private = "file")
paint_parameters_begin_raw_pass :: proc(
	self: ^Paint_Parameters,
	gpu: ^mln_gfx.Gpu,
	pass: Open_Pass,
) -> mln_gfx.Gpu_Error {
	pass := pass
	desc := open_pass_desc(&pass)
	mln_gfx.gpu_begin_pass(gpu, &desc) or_return
	self.pass_state.open_pass = pass
	return nil
}

// The desc of `pass`, upgrading store ops only where the pass will actually
// suspend and reload its attachments:
// - color is stored when the pass will resume or can restart, and a
//   multisampled one resolves before the last composited group only where one
//   that remains reads the backdrop;
// - depth is stored when a remaining composited group will resume the pass
//   or when `Stencil_Clear_Method.New_Pass` can restart it mid-pass;
// - stencil is stored only when a remaining composited group draws with
//   the frame's own depth and stencil attachments (`own_stencil`
//   composites resume with a clear to 0 instead of reloading
//   stencil from memory).
@(private = "file", require_results)
paint_parameters_resumable :: proc(self: ^Paint_Parameters, pass: ^Open_Pass) -> mln_gfx.Pass_Desc {
	desc := open_pass_desc(pass)
	if color, ok := &desc.color.?; ok {
		if self.pass_state.remaining_composites > 0 {
			color.store = .Store
			if self.pass_state.remaining_backdrop_composites == 0 {
				color.resolve_target = nil
			}
		} else if self.pass_state.restarts_for_stencil {
			color.store = .Store
		}
	}
	if attachment, ok := &desc.depth_stencil.?; ok {
		if self.pass_state.remaining_composites > 0 || self.pass_state.restarts_for_stencil {
			attachment.depth_store = .Store
		}
		if self.pass_state.remaining_frame_depth_composites > 0 {
			attachment.stencil_store = .Store
		}
	}
	return desc
}

// Ends the pass begun on `gpu`, the context's, if any.
@(private = "file")
paint_parameters_end_pass :: proc(self: ^Paint_Parameters, gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
	if self.pass_state.open_pass == nil {
		return nil
	}
	self.pass_state.open_pass = nil
	return mln_gfx.gpu_end_pass(gpu)
}

// Ends the pass begun on `gpu`, the context's, and begins one over its
// attachments that loads them, with the stencil as `stencil` says.
@(private = "file")
paint_parameters_restart_pass :: proc(self: ^Paint_Parameters, gpu: ^mln_gfx.Gpu, stencil: mln_gfx.Load_Op(u32)) {
	pass, open := self.pass_state.open_pass.?
	if !open {
		return
	}
	err := paint_parameters_end_pass(self, gpu)
	if err == nil {
		err = paint_parameters_begin_open(self, gpu, open_pass_loading(&pass, stencil))
	}
	if err != nil {
		message := fmt.tprintf("Restarting the %s pass failed", pass.label)
		draw_context_fail(self.context_, draw_error_message(message, err))
	}
}

// Begins drawing the draw group `group` into the layer composite's
// texture, rather than into the pass begun on `gpu`, the context's,
// where the frame composites `group`; nil where it doesn't, and the
// group draws into the pass begun. The group draws only where
// `Composited.began` says, and
// `paint_parameters_end_composited` then composites the texture
// onto the pass begun. A group that draws with the texture's own
// stencil starts with it cleared and resumes the frame pass with a fresh
// cleared stencil; one that draws with the frame's depth and stencil goes
// on with them.
@(private, require_results)
paint_parameters_begin_composited :: proc(
	self: ^Paint_Parameters,
	gpu: ^mln_gfx.Gpu,
	group: Simple_Identity,
	group_restarts_stencil: bool,
) -> Maybe(Composited) {
	layer_composite := self.layer_composite
	if layer_composite == nil {
		return nil
	}
	frame, open := self.pass_state.open_pass.?
	if !open || !layer_composite_composites(layer_composite, group) {
		return nil
	}
	composite, has_pass := layer_composite_pass(layer_composite, group, &frame)
	if !has_pass {
		return nil
	}
	own_stencil := !layer_composite_draws_with_frame_depth(layer_composite, group)
	backdrop, has_backdrop := layer_composite_backdrop_pass(layer_composite, group)

	self.pass_state.remaining_composites = max(self.pass_state.remaining_composites - 1, 0)
	if !own_stencil {
		self.pass_state.remaining_frame_depth_composites = max(self.pass_state.remaining_frame_depth_composites - 1, 0)
	}
	if has_backdrop {
		self.pass_state.remaining_backdrop_composites = max(self.pass_state.remaining_backdrop_composites - 1, 0)
	}
	outer_composites := self.pass_state.remaining_composites
	outer_frame_depth_composites := self.pass_state.remaining_frame_depth_composites
	outer_backdrop_composites := self.pass_state.remaining_backdrop_composites
	outer_restarts_stencil := self.pass_state.restarts_for_stencil

	err := paint_parameters_end_pass(self, gpu)
	if err == nil && has_backdrop {
		err = paint_parameters_begin_raw_pass(self, gpu, backdrop)
		if err == nil {
			if target, ok := paint_parameters_draw_target(self); ok {
				if copy_err := paint_parameters_copy_frame(self, gpu, target); copy_err != nil {
					draw_context_fail(self.context_, draw_error_message("Copying the frame failed", copy_err))
				}
			}
			err = paint_parameters_end_pass(self, gpu)
		}
	}
	// The group's draws don't nest another composite inside this pass;
	// store its color and depth if this group, or one that goes on with the
	// frame's stencil values, can overflow stencil on New_Pass.
	self.pass_state.remaining_composites = 0
	self.pass_state.remaining_frame_depth_composites = 0
	self.pass_state.remaining_backdrop_composites = 0
	self.pass_state.restarts_for_stencil =
		(group_restarts_stencil || (!own_stencil && outer_restarts_stencil)) &&
		self.context_.caps.stencil_clear == .New_Pass
	if err == nil {
		err = paint_parameters_begin_open(self, gpu, composite)
	}
	began := err == nil
	if err != nil {
		draw_context_fail(self.context_, draw_error_message("Beginning the layer composite's pass failed", err))
	}
	if began && own_stencil {
		pass_state_reset_stencil(&self.pass_state)
	}
	return Composited {
		group = group,
		frame = frame,
		began = began,
		own_stencil = own_stencil,
		outer_composites = outer_composites,
		outer_frame_depth_composites = outer_frame_depth_composites,
		outer_backdrop_composites = outer_backdrop_composites,
		outer_restarts_stencil = outer_restarts_stencil,
	}
}

// Copies the layer composite's frame texture onto `target`, of the open
// pass.
@(private = "file")
paint_parameters_copy_frame :: proc(
	self: ^Paint_Parameters,
	gpu: ^mln_gfx.Gpu,
	target: Draw_Target,
) -> mln_gfx.Gpu_Error {
	if self.layer_composite == nil {
		return nil
	}
	return layer_composite_copy_frame(self.layer_composite, gpu, target, self.context_)
}

// Ends the draws `paint_parameters_begin_composited` began, and composites what
// they drew onto the frame's pass, which this begins again. Uses `composited`
// up.
@(private)
paint_parameters_end_composited :: proc(self: ^Paint_Parameters, gpu: ^mln_gfx.Gpu, composited: Composited) {
	composited := composited
	if composited.began {
		if err := paint_parameters_end_pass(self, gpu); err != nil {
			draw_context_fail(self.context_, draw_error_message("Ending the layer composite's pass failed", err))
		}
	}
	self.pass_state.remaining_composites = composited.outer_composites
	self.pass_state.remaining_frame_depth_composites = composited.outer_frame_depth_composites
	self.pass_state.remaining_backdrop_composites = composited.outer_backdrop_composites
	self.pass_state.restarts_for_stencil = composited.outer_restarts_stencil
	if composited.own_stencil {
		pass_state_reset_stencil(&self.pass_state)
	}
	stencil_load: mln_gfx.Load_Op(u32) = mln_gfx.Load_Op_Load{}
	if composited.own_stencil {
		stencil_load = u32(0)
	}
	resumed := open_pass_loading(&composited.frame, stencil_load)
	if err := paint_parameters_begin_open(self, gpu, resumed); err != nil {
		message := fmt.tprintf("Resuming the %s pass failed", composited.frame.label)
		draw_context_fail(self.context_, draw_error_message(message, err))
		return
	}
	if !composited.began {
		return
	}
	target, ok := paint_parameters_draw_target(self)
	if !ok {
		return
	}
	// What drew with the frame's depth tested it as it drew, and
	// left its own there, in front of the layer's. The others
	// composite at the depth of the current layer: layers above
	// that drew into the depth buffer hide them.
	depth := mln_gfx.DEPTH_MODE_DISABLED
	if composited.own_stencil {
		depth = paint_parameters_depth_mode_for_sublayer(self, .L0, .Read_Only)
	}
	if self.layer_composite != nil {
		layer_composite_draw(self.layer_composite, gpu, target, depth, self.context_, composited.group)
	}
}

// Ends the frame's pass, which drew into the layer composite's frame
// texture, and begins `present`, which the whole texture is copied
// into: outside the frame's scissor rect, it holds what the frame's
// pass cleared it to. Does nothing where the frame drew into its target.
@(private)
paint_parameters_present_frame :: proc(
	self: ^Paint_Parameters,
	gpu: ^mln_gfx.Gpu,
	present: Open_Pass,
) -> mln_gfx.Gpu_Error {
	if self.layer_composite == nil || layer_composite_frame_texture(self.layer_composite) == nil {
		return nil
	}
	paint_parameters_end_pass(self, gpu) or_return
	paint_parameters_begin_raw_pass(self, gpu, present) or_return
	return paint_parameters_copy_frame(
		self,
		gpu,
		{targets = present.targets, scissor = mln_gfx.scissor_whole(present.size)},
	)
}

// Whether the current layer draws in the opaque pass: front to back,
// with depth, which the open pass must have; into a color target alone,
// layers draw in their order. On the globe, 2D layers are ordered by
// draw order alone; their Z is the back-hemisphere clip. Over terrain
// they draw flat, on top of it.
@(private, require_results)
paint_parameters_opaque_pass_enabled_for_layer :: proc(self: ^Paint_Parameters) -> bool {
	pass, open := self.pass_state.open_pass.?
	return(
		self.pass_state.current_layer >= self.pass_state.opaque_pass_cutoff &&
		open &&
		pass.targets.depth_stencil != nil &&
		!view_is_globe(&self.transform_params.view) &&
		!self.terrain \
	)
}

// Whether the current 2D layer tests and writes the sublayer depth buffer.
// Layers above a `Depth_Off` layer (with no 3D volume below) are kept out
// of the opaque pass so they draw after it, while still keeping sublayer
// depth testing in the translucent pass.
@(private, require_results)
paint_parameters_depth_test_enabled_for_layer :: proc(self: ^Paint_Parameters) -> bool {
	return(
		self.pass_state.current_layer >= self.pass_state.depth_test_cutoff &&
		!view_is_globe(&self.transform_params.view) &&
		!self.terrain \
	)
}

// Whether flat 2D layers need a non-zero per-sublayer depth span to clip
// cleanly at the horizon.
@(private, require_results)
paint_parameters_needs_horizon_depth_span :: proc(self: ^Paint_Parameters) -> bool {
	view := &self.transform_params.view
	return view_shows_horizon(view) && !view_is_globe(view) && !self.terrain
}

@(private, require_results)
paint_parameters_sublayer_depth :: proc(depth_range_size: f32, current_layer: u32, sub_layer: Sub_Layer) -> f32 {
	return layer_depth_layout_sublayer_depth(
		{range_size = depth_range_size, step = PAINT_PARAMETERS_DEPTH_EPSILON},
		current_layer,
		sub_layer,
	)
}

@(private, require_results)
paint_parameters_depth_mode_for_sublayer :: proc(
	self: ^Paint_Parameters,
	sub_layer: Sub_Layer,
	mask: mln_gfx.Depth_Mask_Type,
) -> mln_gfx.Depth_Mode {
	if !paint_parameters_depth_test_enabled_for_layer(self) {
		return mln_gfx.DEPTH_MODE_DISABLED
	}

	depth_layout := self.pass_state.depth_layout
	depth := support.clamp_nan(
		layer_depth_layout_sublayer_depth(depth_layout, self.pass_state.current_layer, sub_layer),
		0.0,
		1.0,
	)
	lo := support.max_num(depth - depth_layout.span, 0.0)
	return {func = .Less_Equal, mask = mask, range = {lo, depth}}
}

// Depth state for a 2D sub-layer draw whose vertex shader writes its
// layer depth in clip-space Z (`applyLayerDepth`), keeping a fixed
// `[0, 1]` viewport depth range.
@(private, require_results)
paint_parameters_depth_mode_for_clip_sublayer :: proc(
	self: ^Paint_Parameters,
	mask: mln_gfx.Depth_Mask_Type,
) -> mln_gfx.Depth_Mode {
	if !paint_parameters_depth_test_enabled_for_layer(self) {
		return mln_gfx.DEPTH_MODE_DISABLED
	}

	return {func = .Less_Equal, mask = mask, range = {0.0, 1.0}}
}

// The depth of `paint_parameters_depth_mode_for_sublayer(.L0, ..)` where 2D
// layers write depth, whether or not the current layer does.
@(private, require_results)
paint_parameters_layer_depth :: proc(self: ^Paint_Parameters) -> f32 {
	return layer_depth_layout_sublayer_depth(self.pass_state.depth_layout, self.pass_state.current_layer, .L0)
}

@(private, require_results)
paint_parameters_depth_mode_for_3d :: proc(
	self: ^Paint_Parameters,
	mask: mln_gfx.Depth_Mask_Type,
) -> mln_gfx.Depth_Mode {
	return {func = .Less_Equal, mask = mask, range = {0.0, self.pass_state.depth_layout.range_size}}
}

@(private)
paint_parameters_clear_stencil :: proc(self: ^Paint_Parameters, gpu: ^mln_gfx.Gpu) {
	pass_state_reset_stencil(&self.pass_state)

	switch self.context_.caps.stencil_clear {
	case .New_Pass:
		paint_parameters_restart_pass(self, gpu, u32(0))
	case .Command:
		if self.pass_state.open_pass != nil {
			if err := mln_gfx.gpu_clear_stencil(gpu, 0); err != nil {
				draw_context_fail(self.context_, draw_error_message("Clearing the stencil failed", err))
			}
		}
	case .Draw:
		if target, ok := paint_parameters_draw_target(self); ok {
			clip_masks_clear(self.clip_masks, gpu, target, self.context_)
		}
	}
	self.context_.device.stats.stencil_clears += 1
}

@(private = "file")
paint_parameters_draw_clip_masks :: proc(self: ^Paint_Parameters, gpu: ^mln_gfx.Gpu, masks: []Clip_Masks_Draw_Mask) {
	if target, ok := paint_parameters_draw_target(self); ok {
		clip_masks_draw(self.clip_masks, gpu, masks, target, self.context_)
	}
}

// Renders the clipping masks of `tile_ids`, unless the stencil buffer
// already holds exactly theirs.
@(private)
paint_parameters_render_tile_clipping_masks :: proc(
	self: ^Paint_Parameters,
	gpu: ^mln_gfx.Gpu,
	tile_ids: []Unwrapped_Tile_ID,
) {
	ids := &self.pass_state.tile_clipping_mask_ids
	covered := slice.equal(mln_style.sorted_map_keys(ids), tile_ids)
	if covered || self.pass_state.open_pass == nil {
		return
	}

	mln_style.sorted_map_clear(ids)

	// If the stencil doesn't have enough unused values left, clear it so
	// none of the new values remain set somewhere in it. Otherwise the
	// masks overwrite it incrementally.
	if len(tile_ids) > pass_state_remaining_stencil_ids(&self.pass_state) {
		paint_parameters_clear_stencil(self, gpu)
	}

	masks := make([dynamic]Clip_Masks_Draw_Mask, 0, len(tile_ids), context.temp_allocator)
	for tile_id in tile_ids {
		if mln_style.sorted_map_contains_key(ids, tile_id) {
			continue
		}
		id := pass_state_take_stencil_id(&self.pass_state)
		assert(id != 0, "tile set exceeded 255 stencil values")
		if id == 0 {
			break
		}
		mln_style.sorted_map_insert(ids, tile_id, id)
		append(&masks, Clip_Masks_Draw_Mask{tile_id, id})
	}

	if len(masks) != 0 {
		paint_parameters_draw_clip_masks(self, gpu, masks[:])
		self.context_.device.stats.stencil_updates += 1
	}
}

// Clears the stencil and renders the masks of `tile_ids`, which may be
// more than the stencil has values, as
// `paint_parameters_render_tile_clipping_masks`
// renders them, except that only the tiles of `run`, at most
// `PAINT_PARAMETERS_MAX_STENCIL_VALUE` of them, get values of
// their own. The others write 0, which no tile's mask holds, so a draw
// that clips to a tile of `run` still draws nowhere another tile's mask
// covers.
@(private)
paint_parameters_render_tile_clipping_mask_run :: proc(
	self: ^Paint_Parameters,
	gpu: ^mln_gfx.Gpu,
	tile_ids: []Unwrapped_Tile_ID,
	run: ^mln_style.Sorted_Set(Unwrapped_Tile_ID),
) {
	if self.pass_state.open_pass == nil {
		return
	}
	paint_parameters_clear_stencil(self, gpu)
	ids := &self.pass_state.tile_clipping_mask_ids
	masks := make([dynamic]Clip_Masks_Draw_Mask, 0, len(tile_ids), context.temp_allocator)
	for tile_id in tile_ids {
		if mln_style.sorted_map_contains_key(ids, tile_id) {
			continue
		}
		if !mln_style.sorted_set_contains(run, tile_id) {
			append(&masks, Clip_Masks_Draw_Mask{tile_id, 0})
		} else if id := pass_state_take_stencil_id(&self.pass_state); id != 0 {
			mln_style.sorted_map_insert(ids, tile_id, id)
			append(&masks, Clip_Masks_Draw_Mask{tile_id, id})
		}
	}
	if len(masks) != 0 {
		paint_parameters_draw_clip_masks(self, gpu, masks[:])
		self.context_.device.stats.stencil_updates += 1
	}
}

@(private, require_results)
paint_parameters_stencil_mode_for_clipping :: proc(
	self: ^Paint_Parameters,
	tile_id: Unwrapped_Tile_ID,
) -> mln_gfx.Stencil_Mode {
	// A GPU failure that ends the pass between two runs of a group's tiles
	// leaves the next run without masks: it goes on with 0, which clips
	// everything.
	id: u8
	if held, ok := mln_style.sorted_map_get(&self.pass_state.tile_clipping_mask_ids, tile_id); ok {
		id = held^
	}
	return paint_parameters_clipping_stencil(id)
}

// The stencil of a draw that clips to the tile mask `id`.
@(private, require_results)
paint_parameters_clipping_stencil :: proc(id: u8) -> mln_gfx.Stencil_Mode {
	return {
		test = mln_gfx.Test_Equal{mask = 0b1111_1111},
		ref = id,
		mask = 0b0000_0000,
		fail = .Keep,
		depth_fail = .Keep,
		pass = .Replace,
	}
}

// The stencil of a 3D draw that clips to where none of the 3D draws
// of the stencil value `id` drew before it.
@(private, require_results)
paint_parameters_volume_stencil :: proc(id: u8) -> mln_gfx.Stencil_Mode {
	return {
		test = mln_gfx.Test_Not_Equal{mask = 0b1111_1111},
		ref = id,
		mask = 0b1111_1111,
		fail = .Keep,
		depth_fail = .Keep,
		pass = .Replace,
	}
}

@(private)
paint_parameters_stencil_mode_for_3d :: proc(self: ^Paint_Parameters, gpu: ^mln_gfx.Gpu) -> mln_gfx.Stencil_Mode {
	id := pass_state_take_stencil_id(&self.pass_state)
	if id == 0 {
		// The clear resets `next_stencil_id` to 1, which this takes.
		paint_parameters_clear_stencil(self, gpu)
		id = pass_state_take_stencil_id(&self.pass_state)
	}

	// We're potentially destroying the stencil clipping mask in this
	// pass. That means we'll have to recreate it for the next source if
	// any.
	mln_style.sorted_map_clear(&self.pass_state.tile_clipping_mask_ids)

	return paint_parameters_volume_stencil(id)
}

@(private = "file", require_results)
global_paint_params_ubo :: proc(
	transform: ^Transform_Parameters,
	size: mln_gfx.Size,
	pixels_to_gl_units: [2]f32,
	pixel_ratio: f32,
	symbol_fade_change: f32,
	fog: ^Fog,
	ground_light: Maybe(Ground_Light),
) -> mln_gfx.Global_Paint_Params_UBO {
	view := &transform.view
	light_ambient, light_direct, light_globe_dir: [4]f32
	if light, ok := ground_light.?; ok {
		light_ambient = {light.ambient.r, light.ambient.g, light.ambient.b, light.flat_ndotl}
		light_direct = {light.direct.r, light.direct.g, light.direct.b, 0.0}
		light_globe_dir = {
			light.globe_dir.x,
			light.globe_dir.y,
			light.globe_dir.z,
			f32(camera_view_projection_transition(view)),
		}
	}
	return {
		units_to_pixels = 1.0 / pixels_to_gl_units,
		world_size = {f32(size.width), f32(size.height)},
		camera_to_center_distance = f32(view_camera_to_center_distance(view)),
		symbol_fade_change = symbol_fade_change,
		aspect_ratio = mln_style.size_aspect_ratio(view_size(view)),
		pixel_ratio = pixel_ratio,
		map_zoom = f32(view_zoom(view)),
		shows_horizon = i32(view_shows_horizon(view)),
		far_z = transform.max_clip_w,
		fog_color = fog.fog_color,
		fog_horizon_color = fog.horizon_color,
		fog_depth_range = fog.depth_range,
		fog_sky_color = fog.sky_color,
		fog_sky_gradient = fog.sky_gradient,
		fog_ground_blend = fog.ground_blend,
		fog_horizon_blend = fog.horizon_blend,
		light_ambient = light_ambient,
		light_direct = light_direct,
		light_globe_dir = light_globe_dir,
	}
}
