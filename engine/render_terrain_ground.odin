package mln_engine

import "core:math/linalg"
import mln_gfx "mln:gfx"
import "mln:support"

// Terrain heights for placing features and a depth texture for occlusion
// and screen-space fog.

// RGBA8 preserves the bits of a 32-bit depth on every backend.
@(private = "file")
DEPTH_FORMAT :: mln_gfx.Texture_Format.Rgba8_Unorm

// The format of the depth attachment the ground's pass tests, so that the
// nearest ground stays in its texture whatever order the tiles draw in:
// one every backend draws into, as the layer composite's.
@(private = "file")
DEPTH_STENCIL :: mln_gfx.Texture_Format.Depth24_Plus_Stencil8

// The ground of a frame: the ground its surface drew, and, where a layer
// reads it, the texture of its depth.
//
// `render_terrain_update_ground` makes one that is counted: release it with
// `support.arc_release`. Free one held by value, whose header `arc` is zero,
// with `frame_ground_destroy`.
Frame_Ground :: struct {
	using arc: support.Arc,
	elevation: ^Terrain_Elevation, // Strong.
	depth:     Maybe(Texture), // Owned.
}

// Destroys what it holds, but not the block. Leaves the zero value but for
// `arc`.
frame_ground_destroy :: proc(self: ^Frame_Ground) {
	support.arc_release(self.elevation)
	if depth, ok := &self.depth.?; ok {
		store_shared_destroy(depth)
	}
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Number of grid cells along one edge of a terrain tile.
FRAME_GROUND_MESH_SIZE :: u32(MESH_SIZE)

// An upper bound in meters on the absolute height of standing features, including
// exaggeration and samples outside the drawn ground.
@(require_results)
frame_ground_height_limit :: proc(self: ^Frame_Ground) -> f32 {
	return self.elevation.height_limit
}

// The ground under the points of `tile`. Borrows the ground: valid while
// `self` lives.
@(require_results)
frame_ground_tile :: proc(self: ^Frame_Ground, tile: Unwrapped_Tile_ID) -> Tile_Ground {
	return {ground = self.elevation, tile = tile}
}

// The texture of the ground's depth, where a layer reads it, else nil:
// each pixel's eye distance, an `f32`'s bits, least significant byte
// first, 0 where no ground drew. Borrowed: valid while `self` lives.
@(require_results)
frame_ground_depth :: proc(self: ^Frame_Ground) -> ^Texture {
	depth, _ := &self.depth.?
	return depth
}

// The center of the point of a vertex of a point's quad at `a1`, the
// point's position, doubled, plus the quad's corner (`add_point_quads`).
@(require_results)
point_center :: proc(a1: [2]i16) -> [2]i16 {
	return {a1.x >> 1, a1.y >> 1}
}

// Inclusive tile-unit bounds of a set of sampled points: the least x and y,
// then the greatest; zeros for no points.
@(require_results)
point_bounds :: proc(points: [][2]i16) -> [2][2]i16 {
	if len(points) == 0 {
		return {}
	}
	low, high := points[0], points[0]
	for point in points[1:] {
		low = linalg.min(low, point)
		high = linalg.max(high, point)
	}
	return {low, high}
}

@(private = "file")
Cached_Tile_Ground :: struct {
	tile:   Unwrapped_Tile_ID,
	bounds: [2][2]i16,
	stamp:  Tile_Ground_Stamp, // Owned.
}

@(private = "file")
cached_tile_ground_destroy :: proc(self: ^Cached_Tile_Ground) {
	tile_ground_stamp_destroy(&self.stamp)
	self^ = {}
}

@(private = "file")
Cached_Ground_Heights :: struct {
	of:       support.Weak(Terrain_Elevation), // Weak.
	// Per-tile terrain coverage stamp; avoids re-sampling unaffected tiles
	// when distant terrain tiles enter or leave the cover.
	tile:     Cached_Tile_Ground, // Owned.
	vertices: Vertex_Buffer, // Owned.
}

@(private = "file")
cached_ground_heights_destroy :: proc(self: ^Cached_Ground_Heights) {
	support.weak_release(&self.of)
	cached_tile_ground_destroy(&self.tile)
	vertex_buffer_destroy(&self.vertices)
	self^ = {}
}

// The heights of the ground under a draw's vertices, which an attribute or
// storage buffer of its reads, and the ground they are of.
//
// The zero value has no heights. Free it with `ground_heights_destroy`.
Ground_Heights :: struct {
	cached: Maybe(Cached_Ground_Heights), // Owned.
}

ground_heights_destroy :: proc(self: ^Ground_Heights) {
	if cached, ok := &self.cached.?; ok {
		cached_ground_heights_destroy(cached)
	}
	self^ = {}
}

// Whether they are valid for `tile` under `ground`: O(1) when the global
// `Terrain_Elevation` pointer is unchanged, otherwise compares only the
// terrain tiles overlapping `tile`'s sampled point bounds.
@(require_results)
ground_heights_is_valid_for :: proc(self: ^Ground_Heights, ground: ^Frame_Ground, tile: Unwrapped_Tile_ID) -> bool {
	cached := (&self.cached.?) or_return
	if cached.tile.tile != tile {
		return false
	}
	current := support.arc_downgrade(ground.elevation)
	defer support.weak_release(&current)
	// The weak reference keeps the ground's address from being reused.
	if cached.of == current {
		return true
	}
	stamp := terrain_elevation_tile_stamp(ground.elevation, tile, cached.tile.bounds, context.temp_allocator)
	if !tile_ground_stamp_equal(&stamp, &cached.tile.stamp) {
		return false
	}
	cached.of, current = current, cached.of
	return true
}

// Makes them `heights`, of `ground`, through `res`: written over those
// they were where they fit, which their readers read still, else in a
// new buffer, a handle to which it returns for the readers to read (`ok`
// says whether). Records the per-tile terrain coverage stamp for `tile` and the
// inclusive point `bounds` so future frames can skip re-sampling when only
// unrelated terrain tiles change. The stamp it keeps is memory from
// `allocator`.
@(require_results)
ground_heights_write_for :: proc(
	self: ^Ground_Heights,
	res: ^Resources,
	ground: ^Frame_Ground,
	tile: Unwrapped_Tile_ID,
	bounds: [2][2]i16,
	heights: []f32,
	allocator := context.allocator,
) -> (
	vertices: Vertex_Buffer,
	ok: bool,
) {
	cached_tile := Cached_Tile_Ground {
		tile   = tile,
		bounds = bounds,
		stamp  = terrain_elevation_tile_stamp(ground.elevation, tile, bounds, allocator),
	}
	of := support.arc_downgrade(ground.elevation)
	if cached, has_cached := &self.cached.?; has_cached && resources_update_vertices(res, &cached.vertices, heights) {
		support.weak_release(&cached.of)
		cached.of = of
		cached_tile_ground_destroy(&cached.tile)
		cached.tile = cached_tile
		return
	}
	vertices = resources_dynamic_vertices(res, heights)
	written := Cached_Ground_Heights {
		of       = of,
		tile     = cached_tile,
		vertices = vertex_buffer_clone(&vertices),
	}
	ground_heights_destroy(self)
	self.cached = written
	return vertices, true
}

// Over `ground`, makes them the heights of the ground under `centers`,
// points of `tile`, through `res`, unless they are valid for the tile
// still (`ground_heights_is_valid_for`). Returns a handle to the buffer for
// the readers to read where it is a new one, as `ok` says
// (`ground_heights_write_for`). The stamp it keeps is memory from `allocator`.
//
// A caller that has to make `centers` asks `ground_heights_is_valid_for` first.
@(require_results)
ground_heights_stand :: proc(
	self: ^Ground_Heights,
	res: ^Resources,
	ground: ^Frame_Ground,
	tile: Unwrapped_Tile_ID,
	centers: [][2]i16,
	allocator := context.allocator,
) -> (
	vertices: Vertex_Buffer,
	ok: bool,
) {
	if ground_heights_is_valid_for(self, ground, tile) {
		return
	}
	return ground_heights_write_with_offsets(self, res, ground, tile, centers, nil, allocator)
}

// Resamples the ground and writes the height of each of `points` with its
// fixed offset in meters, of `offsets`, as many as the points, or none for 0.
// Check `ground_heights_is_valid_for` before reading points from a worker.
// Only the ground includes terrain exaggeration. Returns as
// `ground_heights_stand` does.
@(require_results)
ground_heights_write_with_offsets :: proc(
	self: ^Ground_Heights,
	res: ^Resources,
	ground: ^Frame_Ground,
	tile: Unwrapped_Tile_ID,
	points: [][2]i16,
	offsets: []f32,
	allocator := context.allocator,
) -> (
	vertices: Vertex_Buffer,
	ok: bool,
) {
	bounds := point_bounds(points)
	tile_ground := frame_ground_tile(ground, tile)
	sampler := tile_ground_sampler(&tile_ground, bounds, context.temp_allocator)
	defer tile_ground_sampler_destroy(&sampler)
	heights := make([]f32, len(points), context.temp_allocator)
	// Joins, caps and vertical runs share a center even when their offsets differ.
	elevation: f32
	for point, i in points {
		if i == 0 || point != points[i - 1] {
			elevation = tile_ground_sampler_height(&sampler, point)
		}
		heights[i] = elevation + (offsets[i] if offsets != nil else 0.0)
	}
	return ground_heights_write_for(self, res, ground, tile, bounds, heights, allocator)
}

// The attribute `name`, a static string, of each vertex, which reads its height
// from `heights`, an `f32` a vertex. Returns memory from `allocator`; free it
// with `vertex_binding_destroy`.
@(require_results)
height_binding :: proc(heights: ^Vertex_Buffer, name: string, allocator := context.allocator) -> Vertex_Binding {
	attributes := make([dynamic]Vertex_Attribute, 0, 1, allocator)
	append(&attributes, Vertex_Attribute{name = name, format = .Float, offset = 0})
	return vertex_binding_make(heights, u32(size_of(f32)), attributes)
}

// A tile's draw whose points stand on the ground: its mesh, and the
// heights of the ground under its vertices, which an attribute of theirs
// reads.
//
// Free it with `standing_draw_destroy`.
Standing_Draw :: struct {
	mesh:    Objects_Mesh, // Owned.
	heights: Ground_Heights, // Owned.
}

standing_draw_destroy :: proc(self: ^Standing_Draw) {
	objects_mesh_destroy(&self.mesh)
	ground_heights_destroy(&self.heights)
}

// Over `ground`, unless it is nil, has the attribute `name`, a static string,
// of the draw's vertices read the heights of the ground under `centers`, the
// center of each vertex's point in `tile`: those of the ground they were of
// while it stays the frame's, else written again, through `res`. What it keeps
// is memory from `allocator`.
standing_draw_stand :: proc(
	self: ^Standing_Draw,
	res: ^Resources,
	ground: ^Frame_Ground,
	tile: Unwrapped_Tile_ID,
	name: string,
	centers: [][2]i16,
	allocator := context.allocator,
) {
	if ground == nil {
		return
	}
	vertices, ok := ground_heights_stand(&self.heights, res, ground, tile, centers, allocator)
	if !ok {
		return
	}
	defer vertex_buffer_destroy(&vertices)
	if attrs := objects_mesh_change_vertex_attributes(&self.mesh, res.context_); attrs != nil {
		binding := height_binding(&vertices, name, allocator)
		defer vertex_binding_destroy(&binding)
		vertex_binding_bind(&binding, attrs)
	}
}

// The texture of the ground's depth, of the frame's size, the depth
// attachment it draws with, and the pass that draws it. The pass draws
// into neither of the frame's attachments, which a window's framebuffer
// can't share with other textures.
//
// The zero value has no texture. Free it with `ground_ground_depth_destroy`.
@(private)
Ground_Ground_Depth :: struct {
	texture:  Maybe(Ground_Ground_Depth_Texture), // Owned.
	// The depth the pass tests, made with it, of the texture's size.
	depth:    Maybe(Gpu_Texture), // Owned.
	// Inputs whose ground depth already sits in `texture`, cleared on texture
	// recreation/drop or a failed render/submission.
	rendered: Maybe(Ground_Depth_Key), // Owned.
}

// The inputs that produced the current contents of `Ground_Ground_Depth`'s
// texture. Free it with `ground_depth_key_destroy`.
@(private)
Ground_Depth_Key :: struct {
	view:      View, // Owned.
	size:      mln_gfx.Size,
	scissor:   mln_gfx.Scissor,
	elevation: support.Weak(Terrain_Elevation), // Owned.
	surface:   Terrain_Surface,
}

@(private)
ground_depth_key_destroy :: proc(self: ^Ground_Depth_Key) {
	view_destroy(&self.view)
	support.weak_release(&self.elevation)
	self^ = {}
}

// The texture and its size.
@(private)
Ground_Ground_Depth_Texture :: struct {
	texture: Texture, // Owned.
	size:    mln_gfx.Size,
}

@(private)
ground_ground_depth_destroy :: proc(self: ^Ground_Ground_Depth) {
	if texture, ok := &self.texture.?; ok {
		store_shared_destroy(&texture.texture)
	}
	if depth, ok := &self.depth.?; ok {
		gpu_texture_destroy(depth)
	}
	ground_ground_depth_invalidate(self)
	self^ = {}
}

// The texture of a frame of `size` device pixels, rendered at half
// resolution per axis (4× fewer pixels and 4× less attachment VRAM; all
// shaders map NDC using the texture's actual dimensions). A handle of the
// caller's.
@(private, require_results)
ground_ground_depth_texture :: proc(
	self: ^Ground_Ground_Depth,
	context_: ^Draw_Context,
	size: mln_gfx.Size,
) -> Texture {
	half := mln_gfx.Size{max(support.div_ceil(size.width, 2), 1), max(support.div_ceil(size.height, 2), 1)}
	if made, ok := &self.texture.?; ok && made.size == half {
		return store_shared_clone(&made.texture)
	}
	ground_depth := TEXTURE2_D_DEFAULT
	ground_depth.size = half
	ground_depth.format = DEPTH_FORMAT
	ground_depth.render_target = true
	texture := draw_context_add_texture(context_, ground_depth)
	// The depth goes, then the texture that this one replaces.
	if depth, ok := &self.depth.?; ok {
		gpu_texture_destroy(depth)
	}
	self.depth = nil
	ground_ground_depth_invalidate(self)
	if replaced, ok := &self.texture.?; ok {
		store_shared_destroy(&replaced.texture)
	}
	self.texture = Ground_Ground_Depth_Texture{texture, half}
	return store_shared_clone(&texture)
}

// The size of the allocated ground-depth texture; `ok` is false without one.
@(private, require_results)
ground_ground_depth_size :: proc(self: ^Ground_Ground_Depth) -> (size: mln_gfx.Size, ok: bool) {
	made := self.texture.? or_return
	return made.size, true
}

// Whether the texture already holds valid ground depth for these inputs.
@(private, require_results)
ground_ground_depth_is_current :: proc(
	self: ^Ground_Ground_Depth,
	view: ^View,
	size: mln_gfx.Size,
	scissor: mln_gfx.Scissor,
	elevation: ^Terrain_Elevation,
	surface: Terrain_Surface,
) -> bool {
	key, rendered := &self.rendered.?
	if self.texture == nil ||
	   !rendered ||
	   key.size != size ||
	   key.scissor != scissor ||
	   key.surface != surface ||
	   !view_equal(&key.view, view) {
		return false
	}
	held := support.weak_upgrade(key.elevation)
	defer support.arc_release(held)
	return held != nil && held == elevation
}

// Records that the texture now holds valid ground depth for these inputs.
// Copies `view`, and holds `elevation` weakly.
@(private)
ground_ground_depth_mark_rendered :: proc(
	self: ^Ground_Ground_Depth,
	view: ^View,
	size: mln_gfx.Size,
	scissor: mln_gfx.Scissor,
	elevation: ^Terrain_Elevation,
	surface: Terrain_Surface,
) {
	ground_ground_depth_invalidate(self)
	self.rendered = Ground_Depth_Key {
		view      = view_clone(view),
		size      = size,
		scissor   = scissor,
		elevation = support.arc_downgrade(elevation),
		surface   = surface,
	}
}

// Forces the next ground-depth pass to re-render (e.g. after a failed
// render or submission).
@(private)
ground_ground_depth_invalidate :: proc(self: ^Ground_Ground_Depth) {
	if key, ok := &self.rendered.?; ok {
		ground_depth_key_destroy(key)
	}
	self.rendered = nil
}

// The pass that draws the ground into the texture, cleared to no
// ground, testing a depth attachment of its own, cleared too. `ok` is
// false without a texture, or where making it through `gpu` failed, which
// fails the frame.
@(private, require_results)
ground_ground_depth_pass :: proc(
	self: ^Ground_Ground_Depth,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
) -> (
	pass: Open_Pass,
	ok: bool,
) {
	made := (&self.texture.?) or_return
	color, err := draw_context_create_texture(context_, gpu, &made.texture)
	if err == nil && self.depth == nil {
		depth, depth_err := resources_device_attachment(
			&context_.device,
			gpu,
			"ground depth",
			made.size,
			DEPTH_STENCIL,
		)
		if depth_err == nil {
			self.depth = depth
		}
		err = depth_err
	}
	if err != nil {
		draw_context_fail(context_, draw_error_message("Making the ground's depth failed", err))
		return
	}
	// The depth test's alone: the texture holds the ground's depth
	// that later passes read.
	depth_stencil: Maybe(mln_gfx.Depth_Stencil_Attachment)
	if depth, found := &self.depth.?; found {
		depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth.id, .Discard)
	}
	pass = {
		label = "ground depth",
		color = mln_gfx.Color_Attachment{texture = color, load = {0.0, 0.0, 0.0, 0.0}},
		depth_stencil = depth_stencil,
		size = made.size,
		targets = {color = DEPTH_FORMAT, depth_stencil = DEPTH_STENCIL, sample_count = 1},
	}
	return pass, true
}
