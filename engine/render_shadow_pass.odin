package mln_engine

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

// Reduced shadow map resolution for small viewports or CPU rasterizers.
@(private)
SMALL_MAP_SIZE :: u32(1024)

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

// The shadow map, and its width and height.
@(private)
Shadow_Pass_Texture :: struct {
	texture: Texture, // Owned.
	size:    u32,
}

// The last frame's fit, and the shadow map it was for.
@(private)
Shadow_Pass_Last_Fit :: struct {
	fit:         Shadow_Fit,
	texture_key: Texture_Key,
}

// Owns the renderer's shadow map texture across frames and builds the
// depth-only shadow pass when shadows are active.
//
// The zero value has no shadow map; free it with `shadow_pass_destroy`.
@(private)
Shadow_Pass :: struct {
	texture:       Maybe(Shadow_Pass_Texture), // Owned.
	last_fit:      Maybe(Shadow_Pass_Last_Fit),
	epoch:         u64,
	active_size:   Maybe(u32),
	has_casters:   bool,
	// Whether `texture` already holds cleared (empty) depth from a previous
	// pass with no casters, so subsequent empty frames can skip the pass.
	cleared_empty: bool,
}

@(private)
shadow_pass_destroy :: proc(self: ^Shadow_Pass) {
	destroy_texture(self)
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
// `shadow_fit_compute` takes it. The result is a new strong reference from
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
	enabled: bool,
	allocator := context.allocator,
) -> ^Frame_Shadow {
	if !enabled {
		shadow_pass_clear(self)
		return nil
	}
	caps := context_.caps
	small := caps.cpu_rasterizer || max(renderable_size.width, renderable_size.height) <= 512
	target_size := min(SMALL_MAP_SIZE if small else DEFAULT_MAP_SIZE, caps.max_texture_size)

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

	map_ := shadow_pass_texture(self, context_, target_size)
	key := map_.holder.key
	changed := true
	if last, ok := &self.last_fit.?; ok {
		changed = !shadow_fit_equal(&last.fit, &fit) || last.texture_key != key
	}
	if changed {
		self.epoch += 1
		self.last_fit = Shadow_Pass_Last_Fit{fit, key}
	}
	self.active_size = target_size
	self.has_casters = true

	return support.arc_create(
		Frame_Shadow{map_ = map_, fit = fit, view = view_clone(view), epoch = self.epoch},
		frame_shadow_destroy,
		allocator,
	)
}

// Records whether any layer emitted shadow-caster draws for this frame.
@(private)
shadow_pass_set_has_casters :: proc(self: ^Shadow_Pass, has_casters: bool) {
	self.has_casters = has_casters
	if has_casters {
		self.cleared_empty = false
	}
}

// Records that the shadow pass encoded cleanly. When no casters drew,
// the shadow map now holds cleared depth so subsequent empty frames can
// skip the pass.
@(private)
shadow_pass_finish_pass :: proc(self: ^Shadow_Pass) {
	self.cleared_empty = !self.has_casters
}

// Marks the shadow map's contents unknown (e.g. after a failed render or
// submission) so the next empty frame clears it again.
@(private)
shadow_pass_invalidate :: proc(self: ^Shadow_Pass) {
	self.cleared_empty = false
}

// Target formats of the depth-only shadow pass when active and casting.
@(private, require_results)
shadow_pass_targets :: proc(self: ^Shadow_Pass) -> (targets: mln_gfx.Target_Formats, ok: bool) {
	if self.active_size == nil || !self.has_casters {
		return
	}
	return {depth_stencil = SHADOW_FORMAT}, true
}

// Begins the depth-only shadow pass descriptor, creating the GPU texture if
// needed. `ok` is false if shadows are inactive, texture creation fails,
// or there are no casters and the shadow map is already cleared empty.
@(private)
shadow_pass_pass :: proc(
	self: ^Shadow_Pass,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
) -> (
	pass: Open_Pass,
	ok: bool,
) {
	size := self.active_size.? or_return
	if !self.has_casters && self.cleared_empty {
		return
	}
	texture := (&self.texture.?) or_return
	depth_id, err := draw_context_create_texture(context_, gpu, &texture.texture)
	if err != nil {
		draw_context_fail(context_, draw_error_message("Making the shadow map failed", err))
		return
	}
	pass = {
		label = "shadow map",
		depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_id, .Store),
		size = {size, size},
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
	self.active_size = nil
	self.has_casters = false
	self.cleared_empty = false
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
shadow_pass_texture :: proc(self: ^Shadow_Pass, context_: ^Draw_Context, size: u32) -> Texture {
	if made, ok := &self.texture.?; ok && made.size == size {
		return store_shared_clone(&made.texture)
	}
	self.cleared_empty = false
	shadow_map := TEXTURE2_D_DEFAULT
	shadow_map.size = {size, size}
	shadow_map.format = SHADOW_FORMAT
	shadow_map.render_target = true
	shadow_map.sampler.filter = .Linear
	shadow_map.sampler.compare = .Less_Equal
	texture := draw_context_add_texture(context_, shadow_map)
	destroy_texture(self)
	self.texture = Shadow_Pass_Texture{texture, size}
	return store_shared_clone(&texture)
}
