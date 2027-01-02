package mln_engine

import "core:math/linalg"
import "core:slice"
import mln_gfx "mln:gfx"
import "mln:support"

// Per-frame shadow map state (`Frame_Shadow`) and GPU target lifecycle
// (`Shadow_Pass`).

// Depth format for the shadow map: 16-bit normalized depth halves mobile TBDR
// store bandwidth while giving ~1.5 cm altitude precision per kilometer of slab.
@(private = "file")
SHADOW_FORMAT :: mln_gfx.Texture_Format.Depth16_Unorm

// Default shadow map resolution on full-sized hardware-accelerated frames.
@(private)
DEFAULT_MAP_SIZE :: u32(2048)

// Limits depth storage to 6.75 MiB on narrow, high-density screens.
@(private)
COMPACT_MAP_SIZE :: u32(1536)

// Reduced shadow map resolution for small viewports or CPU rasterizers.
@(private)
SMALL_MAP_SIZE :: u32(1024)

// The two views of the light that the shadow map holds side by side, where the
// frame needs more than the near one: a sharp one around the camera's center, and
// one `FAR_SCALE` times as wide at half the resolution.
Shadow_Cascade :: enum u8 {
	Near,
	Far,
}

Shadow_Cascades :: bit_set[Shadow_Cascade;u8]

SHADOW_CASCADES_ALL :: Shadow_Cascades{.Near, .Far}

// A frame's active shadow map, fitted light frustum, and tile-matrix helpers.
//
// Exposed to layers through `Layer_Frame.shadow` whenever shadows are active
// for the frame.
//
// `shadow_pass_update` makes one: release it with `support.arc_release`.
Frame_Shadow :: struct {
	using arc: support.Arc,
	map_:      Texture `debug:"map"`, // Owned.
	fit:       Shadow_Fit,
	view:      View, // Owned.
	epoch:     u64,
}

// Destroys what it holds, but not the block.
frame_shadow_destroy :: proc(self: ^Frame_Shadow) {
	store_shared_destroy(&self.map_)
	view_destroy(&self.view)
}

// Builds a `mln_gfx.Projection_UBO` that projects `tile_id` (with
// `transform`'s layer translation) into the shadow map's clip space for shadow
// casting.
@(require_results)
frame_shadow_caster_projection :: proc(
	self: ^Frame_Shadow,
	tile_id: Unwrapped_Tile_ID,
	transform: Tile_Transform,
) -> mln_gfx.Projection_UBO {
	return shadow_fit_caster_projection(&self.fit, tile_id, &self.view, transform)
}

// `frame_shadow_caster_projection`, and the cascades that the geometry of the
// tile can cast into at any height, whose corners are `min_` and `max_`, for
// `group_cast_into`: none where it can't be seen. Only a flat map has affine tile
// coordinates to tell by.
@(require_results)
frame_shadow_bounded_caster :: proc(
	self: ^Frame_Shadow,
	tile_id: Unwrapped_Tile_ID,
	transform: Tile_Transform,
	min_, max_: [2]i16,
) -> (
	projection: mln_gfx.Projection_UBO,
	cascades: Shadow_Cascades,
) {
	projection = frame_shadow_caster_projection(self, tile_id, transform)
	if view_is_globe(&self.view) {
		return projection, SHADOW_CASCADES_ALL
	}
	m := &projection.matrix_
	low, high := ([2]f32)(min_), ([2]f32)(max_)
	x, y, z := [2]f32{m[0], m[1]}, [2]f32{m[4], m[5]}, [2]f32{m[8], m[9]}
	slope, intercept := self.fit.frame_receiver.flat_z[2], self.fit.frame_receiver.flat_z[3]
	center_z := (0.5 - intercept) / slope
	center :=
		[2]f32{m[12], m[13]} + x * support.midpoint(low.x, high.x) + y * support.midpoint(low.y, high.y) + z * center_z
	radius :=
		linalg.abs(x) * ((high.x - low.x) * 0.5) +
		linalg.abs(y) * ((high.y - low.y) * 0.5) +
		linalg.abs(z) * (0.5 / abs(slope))
	inner := linalg.abs(center) - radius
	outer := linalg.abs(center) + radius
	nearest, farthest := max(inner.x, inner.y), max(outer.x, outer.y)
	if nearest <= 1.0 {
		cascades += {.Near}
	}
	// The far sampler blends in at 0.86 in clip coordinates; leave margin
	// for its linear filter footprint on either side of the overlap.
	if self.fit.cascades && nearest <= FAR_SCALE && farthest >= 0.84 {
		cascades += {.Far}
	}
	return projection, cascades
}

// Maps a projection into the light's clip space, whose unit square is the near
// cascade, into the part of a shadow map of two that holds `cascade`: the near
// one is the left square, and the far one the centered square of half its side at
// the right.
@(private)
frame_shadow_atlas_projection :: proc(projection: ^mln_gfx.Projection_UBO, cascade: Shadow_Cascade) {
	x, y, translate: f32
	switch cascade {
	case .Near:
		x, y, translate = 2.0 / 3.0, 1.0, -1.0 / 3.0
	case .Far:
		SCALE :: f32(1.0 / FAR_SCALE)
		x, y, translate = SCALE / 3.0, SCALE / 2.0, 2.0 / 3.0
	}
	for matrix_ in ([2]^[16]f32{&projection.matrix_, &projection.fallback_matrix}) {
		for column := 0; column < 16; column += 4 {
			matrix_[column] = x * matrix_[column] + translate * matrix_[column + 3]
			matrix_[column + 1] *= y
		}
	}
}

// Compact per-tile affine shadow coordinates (`32` bytes) paired with
// `Frame_Shadow.fit.frame_receiver`.
@(require_results)
frame_shadow_tile_receiver :: proc(
	self: ^Frame_Shadow,
	tile_id: Unwrapped_Tile_ID,
	transform: Tile_Transform,
) -> Shadow_Tile_Receiver {
	return shadow_fit_tile_receiver(&self.fit, tile_id, &self.view, transform)
}

// The shadow map, and its size.
@(private)
Shadow_Pass_Texture :: struct {
	texture: Texture, // Owned.
	size:    mln_gfx.Size,
}

// The last frame's fit, the shadow map it was for, and what else of the view
// changes the depth of a caster.
@(private)
Shadow_Pass_Last_Fit :: struct {
	fit:                   Shadow_Fit,
	texture_key:           Texture_Key,
	scale:                 f64,
	projection_transition: f64,
}

// What casts shadows in a frame, maybe nothing.
@(private)
Shadow_Casters :: struct {
	// Whether it is that of a frame, and not left from an earlier one.
	known:   bool,
	// The id of the ground (`Terrain_Elevation.id`), 0 without terrain.
	terrain: u64,
	// The ids of the layers' groups of shadow casters.
	groups:  [dynamic]Simple_Identity, // Owned.
}

@(private = "file", require_results)
shadow_casters_is_empty :: proc(self: ^Shadow_Casters) -> bool {
	return self.terrain == 0 && len(self.groups) == 0
}

// Owns the renderer's shadow map texture across frames and builds the
// depth-only shadow pass when shadows are active.
//
// The zero value has no shadow map; free it with `shadow_pass_destroy`.
@(private)
Shadow_Pass :: struct {
	texture:   Maybe(Shadow_Pass_Texture), // Owned.
	last_fit:  Maybe(Shadow_Pass_Last_Fit),
	epoch:     u64,
	// The frame's casters, and those whose depth `texture` holds.
	requested: Shadow_Casters, // Owned.
	rendered:  Shadow_Casters, // Owned.
}

@(private)
shadow_pass_destroy :: proc(self: ^Shadow_Pass) {
	destroy_texture(self)
	delete(self.requested.groups)
	delete(self.rendered.groups)
	self^ = {}
}

// Updates the shadow map for the current frame.
//
// Returns nil and releases the shadow map texture when `enabled` is
// false (e.g. `Map_Mode.Tile` or no layer casts shadows) or when the light
// produces no visible shadows (`shadow-intensity == 0`,
// `light.intensity == 0`, or sun at/below the horizon).
//
// `ground` is nil without terrain, and `content_elevation_m` as
// `shadow_fit_compute` takes it. Without `has_layer_casters`, only the terrain
// casts shadows. The result is a new strong reference from
// `allocator`: release it with `support.arc_release`.
@(private)
shadow_pass_update :: proc(
	self: ^Shadow_Pass,
	context_: ^Draw_Context,
	view: ^View,
	light: ^Evaluated_Light,
	proj_matrix: ^matrix[4, 4]f64,
	renderable_size: mln_gfx.Size,
	ground: ^Terrain_Elevation,
	content_elevation_m: [2]f64,
	has_layer_casters: bool,
	enabled: bool,
	allocator := context.allocator,
) -> ^Frame_Shadow {
	if !enabled {
		shadow_pass_clear(self)
		return nil
	}
	caps := context_.caps
	target_size := DEFAULT_MAP_SIZE
	// When only terrain casts shadows, the coarser terrain grid sets the
	// useful resolution; save bandwidth by using the smaller atlas.
	if ground != nil && !has_layer_casters ||
	   caps.cpu_rasterizer ||
	   caps.max_texture_size < DEFAULT_MAP_SIZE * 3 / 2 ||
	   max(renderable_size.width, renderable_size.height) <= 512 {
		target_size = SMALL_MAP_SIZE
	} else if size := view_size(view); min(size.width, size.height) <= 512 {
		target_size = COMPACT_MAP_SIZE
	}
	target_size = min(target_size, caps.max_texture_size)

	fit, fitted := shadow_fit_compute(
		view,
		light,
		proj_matrix,
		ground,
		content_elevation_m,
		target_size,
		caps.clip_depth,
		caps.framebuffer_origin,
	)
	if !fitted {
		shadow_pass_clear(self)
		return nil
	}

	// The far cascade widens the map by half.
	wide := target_size + target_size / 2
	fit.cascades &&= target_size % 4 == 0 && wide <= caps.max_texture_size
	map_ := shadow_pass_texture(self, context_, {wide if fit.cascades else target_size, target_size})
	key := map_.holder.key
	scale, transition := view_scale(view), camera_view_projection_transition(view)
	changed := true
	if last, ok := &self.last_fit.?; ok {
		changed =
			!shadow_fit_equal(&last.fit, &fit) ||
			last.texture_key != key ||
			last.scale != scale ||
			last.projection_transition != transition
	}
	if changed {
		self.epoch += 1
		self.last_fit = Shadow_Pass_Last_Fit{fit, key, scale, transition}
		shadow_pass_invalidate(self)
	}
	self.requested.known = false

	return support.arc_create(
		Frame_Shadow{map_ = map_, fit = fit, view = view_clone(view), epoch = self.epoch},
		frame_shadow_destroy,
		allocator,
	)
}

// Records what casts shadows in this frame, and returns whether anything does:
// the ground's id (0 without terrain), which changes with the ground, and the ids
// of the layers' groups, which change when a layer makes its draws again. Copies
// `groups`; the first copies' lists come from `allocator`.
@(private)
shadow_pass_set_casters :: proc(
	self: ^Shadow_Pass,
	terrain: u64,
	groups: []Simple_Identity,
	allocator := context.allocator,
) -> bool {
	if self.requested.groups.allocator.procedure == nil {
		self.requested.groups.allocator = allocator
	}
	clear(&self.requested.groups)
	append(&self.requested.groups, ..groups)
	self.requested.terrain = terrain
	self.requested.known = true
	return !shadow_casters_is_empty(&self.requested)
}

// Records that the shadow pass encoded cleanly, so that the next frames with
// the same casters can use the depth map again.
@(private)
shadow_pass_finish_pass :: proc(self: ^Shadow_Pass) {
	self.rendered, self.requested = self.requested, self.rendered
	self.requested.known = false
}

// Marks the shadow map's contents unknown (e.g. after a failed render or
// submission) so the next frame draws or clears it again.
@(private)
shadow_pass_invalidate :: proc(self: ^Shadow_Pass) {
	self.rendered.known = false
}

// Target formats of the depth-only shadow pass when active and casting.
@(private, require_results)
shadow_pass_targets :: proc(self: ^Shadow_Pass) -> (targets: mln_gfx.Target_Formats, ok: bool) {
	if self.texture == nil || self.requested.known && shadow_casters_is_empty(&self.requested) {
		return
	}
	return {depth_stencil = SHADOW_FORMAT, sample_count = 1}, true
}

// The parts of a shadow map of `size` that hold each cascade. A square map has
// the near one alone, and `far` is nil.
@(private, require_results)
shadow_pass_atlas_scissors :: proc(size: mln_gfx.Size) -> (near: mln_gfx.Scissor, far: Maybe(mln_gfx.Scissor)) {
	if size.width == size.height {
		return mln_gfx.scissor_whole(size), nil
	}
	side := size.height
	near = {0, 0, side, side}
	return near, mln_gfx.Scissor{side, side / 4, side / 2, side / 2}
}

// Begins the depth-only shadow pass descriptor, creating the GPU texture if
// needed. `ok` is false if shadows are inactive, texture creation fails,
// or an earlier frame drew the same draws already.
@(private)
shadow_pass_pass :: proc(
	self: ^Shadow_Pass,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
) -> (
	pass: Open_Pass,
	ok: bool,
) {
	texture := (&self.texture.?) or_return
	if self.requested.known &&
	   self.rendered.known &&
	   self.requested.terrain == self.rendered.terrain &&
	   slice.equal(self.requested.groups[:], self.rendered.groups[:]) {
		return
	}
	depth_id, err := draw_context_create_texture(context_, gpu, &texture.texture)
	if err != nil {
		draw_context_fail(context_, draw_error_message("Making the shadow map failed", err))
		return
	}
	pass = {
		label = "shadow map",
		depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_id, .Store),
		size = texture.size,
		targets = {depth_stencil = SHADOW_FORMAT, sample_count = 1},
	}
	return pass, true
}

// Releases the shadow map texture and marks shadows inactive.
@(private)
shadow_pass_clear :: proc(self: ^Shadow_Pass) {
	if self.last_fit != nil {
		self.epoch += 1
		self.last_fit = nil
	}
	destroy_texture(self)
	self.requested.known = false
	shadow_pass_invalidate(self)
}

@(private = "file")
destroy_texture :: proc(self: ^Shadow_Pass) {
	if texture, ok := &self.texture.?; ok {
		store_shared_destroy(&texture.texture)
	}
	self.texture = nil
}

// The shadow map of `size`, made again unless the last frame's has that size. A
// handle of the caller's: free it with `store_shared_destroy`.
@(private = "file")
shadow_pass_texture :: proc(self: ^Shadow_Pass, context_: ^Draw_Context, size: mln_gfx.Size) -> Texture {
	if made, ok := &self.texture.?; ok && made.size == size {
		return store_shared_clone(&made.texture)
	}
	shadow_pass_invalidate(self)
	shadow_map := TEXTURE2_D_DEFAULT
	shadow_map.size = size
	shadow_map.format = SHADOW_FORMAT
	shadow_map.render_target = true
	shadow_map.sampler.filter = .Linear
	shadow_map.sampler.compare = .Less_Equal
	texture := draw_context_add_texture(context_, shadow_map)
	destroy_texture(self)
	self.texture = Shadow_Pass_Texture{texture, size}
	return store_shared_clone(&texture)
}
