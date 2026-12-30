package mln_engine

import "core:math/linalg"
import "core:sync"

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import glam "mln:third_party/glam"

// Where a layer's draws of a tile put its geometry, worked out on the CPU as
// the shaders work it out: the tile's `Projection_Data` in a frame
// (`tile_projection`), the block that programs read it from
// (`projection_data_ubo`), the scale of extrusions on the globe
// (`globe_extrude_scale`), and the clip depth of 3D layers on OpenGL
// (`zero_to_one_clip_z`).

// Separation for coincident surfaces in the scene's 0..1 depth range.
// Sixteen steps of a 24-bit buffer cover small differences in projection
// and rasterization between meshes. Within this distance draw order can
// decide visibility. Positive setbacks move depth away from the camera.
SCENE_DEPTH_SETBACK :: f64(1.0) / f64(1 << 20)

// Which of the frame's projection matrices projects a tile's geometry.
Tile_Matrix :: enum u8 {
	// The frame's standard projection matrix.
	Main,
	// The matrix whose near plane is further out, for the depth precision of
	// 3D layers.
	Near_Clipped,
	// The matrix that aligns the tile to whole pixels, for crisp images while
	// the camera stands still.
	Pixel_Aligned,
}

// How a draw places a tile's geometry: moved by a layer's translate
// property, and projected with one of the frame's projection matrices.
//
// `TILE_TRANSFORM_NONE` leaves the tile as it is; the zero value's anchor is
// the map.
Tile_Transform :: struct {
	// The pixels the geometry moves by (a `*-translate` property), along
	// the axes that `anchor` says (its `*-translate-anchor`).
	translate: [2]f32,
	anchor:    mln_style.Translate_Anchor_Type,
	matrix_:   Tile_Matrix `debug:"matrix"`,
}

// The tile as it is, projected with the frame's matrix.
TILE_TRANSFORM_NONE :: Tile_Transform {
	translate = {0.0, 0.0},
	anchor    = .Viewport,
	matrix_   = .Main,
}

// The projection of the tile `tile_id` in `frame`, with its geometry placed
// as `transform` says. The frame works out each tile's projection for each
// transform once, for all of its layers.
@(require_results)
tile_projection :: proc(
	tile_id: Unwrapped_Tile_ID,
	frame: ^Layer_Frame,
	transform: Tile_Transform,
) -> Projection_Data {
	return cached_tile_projection(
		tile_id,
		frame.view,
		frame.transform_params,
		transform,
		proc(entry: ^Cached_Projection) -> Projection_Data {return entry.data},
	)
}

// The shader block of `tile_projection` for `tile_id` in `frame`, with its
// geometry placed as `transform` says. Cached alongside `Projection_Data` so
// layers sharing a tile do not repeat the `f64` matrix multiply and casts.
@(require_results)
tile_projection_ubo :: proc(
	tile_id: Unwrapped_Tile_ID,
	frame: ^Layer_Frame,
	transform: Tile_Transform,
) -> mln_gfx.Projection_UBO {
	return cached_tile_projection(
		tile_id,
		frame.view,
		frame.transform_params,
		transform,
		proc(entry: ^Cached_Projection) -> mln_gfx.Projection_UBO {return entry.ubo},
	)
}

// The tile's projection with a clip-space setback and, for a volume,
// the same depth as the frame's 3D layers. A positive setback moves the
// geometry farther from the camera without changing the pixels it covers.
@(require_results)
tile_projection_ubo_with_depth :: proc(
	tile_id: Unwrapped_Tile_ID,
	frame: ^Layer_Frame,
	transform: Tile_Transform,
	volume_depth: bool,
	setback: f64,
) -> mln_gfx.Projection_UBO {
	remap := volume_depth && needs_depth_remap(frame.view, frame.clip_depth)
	if setback == 0.0 && !remap {
		return tile_projection_ubo(tile_id, frame, transform)
	}
	return projection_data_ubo_with_depth(tile_projection(tile_id, frame, transform), setback, remap)
}

// The shader block of `tile_id` for `transform_params` with no translation,
// using the same per-frame cache as `tile_projection_ubo`.
@(private, require_results)
tile_projection_ubo_for_transform :: proc(
	tile_id: Unwrapped_Tile_ID,
	transform_params: ^Transform_Parameters,
	transform: Tile_Transform,
) -> mln_gfx.Projection_UBO {
	return cached_tile_projection(
		tile_id,
		&transform_params.view,
		transform_params,
		transform,
		proc(entry: ^Cached_Projection) -> mln_gfx.Projection_UBO {return entry.ubo},
	)
}

// What `project` reads of the tile's cached projection, which this makes the
// first time it is asked for.
@(private = "file")
cached_tile_projection :: proc(
	tile_id: Unwrapped_Tile_ID,
	view: ^View,
	transform_params: ^Transform_Parameters,
	transform: Tile_Transform,
	$project: proc(entry: ^Cached_Projection) -> $R,
) -> R {
	env := Cached_Tile_Projection_Env{tile_id, view, transform_params, transform}
	return tile_projections_get_or_make(
		&transform_params.tile_projections,
		tile_id,
		transform,
		cached_tile_projection_make,
		&env,
		project,
	)
}

// What `cached_tile_projection_make` makes a projection of.
@(private = "file")
Cached_Tile_Projection_Env :: struct {
	tile_id:          Unwrapped_Tile_ID,
	view:             ^View, // Borrowed: valid for the call.
	transform_params: ^Transform_Parameters, // Borrowed: valid for the call.
	transform:        Tile_Transform,
}

// The projection that `cached_tile_projection` caches.
@(private = "file")
cached_tile_projection_make :: proc(env: ^Cached_Tile_Projection_Env) -> Cached_Projection {
	matrix_ := tile_matrix(env.tile_id, env.view, env.transform_params, env.transform)
	data := view_projection_data_for_matrix(env.view, env.tile_id, &matrix_)
	translate := render_tile_tile_unit_translation(
		env.tile_id,
		env.transform.translate,
		env.transform.anchor,
		env.view,
	)
	data.translate = ([2]f64)(translate)
	// A draw's depth range keeps the layers apart, so the shader's depth
	// offset stays 0.
	ubo := projection_data_ubo(&data)
	return {data = data, ubo = ubo}
}

@(private = "file")
Cached_Projection :: struct {
	data: Projection_Data,
	ubo:  mln_gfx.Projection_UBO,
}

// The tile projections that the layers of a frame's transform asked for,
// by tile and `Tile_Transform`. A transform's projection matrices and view
// don't change, so neither do they.
//
// Make it with `tile_projections_default`; free it with
// `tile_projections_destroy`. It moves with the transform it belongs to while
// nothing holds the mutex.
@(private)
Tile_Projections :: struct {
	mutex:       sync.Mutex,
	projections: map[Tile_Projections_Key]Cached_Projection, // guarded by mutex. Owned.
}

// The key of `Tile_Projections`' map. Odin hashes and compares its padding, so
// build one only as a whole literal.
@(private)
Tile_Projections_Key :: struct {
	tile_id:       Unwrapped_Tile_ID,
	transform_key: Transform_Key,
}

// No projections. Returns memory from `allocator`; free with
// `tile_projections_destroy`.
@(private, require_results)
tile_projections_default :: proc(allocator := context.allocator) -> Tile_Projections {
	return {projections = make(map[Tile_Projections_Key]Cached_Projection, allocator)}
}

@(private)
tile_projections_destroy :: proc(self: ^Tile_Projections) {
	delete(self.projections)
	self^ = {}
}

// No projections, in the storage of `self`'s, for the transform of
// another frame. Takes ownership of `self`, which the result replaces.
@(private, require_results)
tile_projections_recycle :: proc(self: Tile_Projections) -> Tile_Projections {
	projections := self.projections
	clear(&projections)
	return {projections = projections}
}

// Projects the cached entry for `tile_id` placed as `transform` says,
// computing it with `make_` the first time it is asked
// for. Both run under the mutex.
@(private = "file")
tile_projections_get_or_make :: proc(
	self: ^Tile_Projections,
	tile_id: Unwrapped_Tile_ID,
	transform: Tile_Transform,
	make_: proc(data: $D) -> Cached_Projection,
	data: D,
	$project: proc(entry: ^Cached_Projection) -> $R,
) -> R {
	sync.guard(&self.mutex)
	key := Tile_Projections_Key {
		tile_id       = tile_id,
		transform_key = transform_key_of(transform),
	}
	entry, made := &self.projections[key]
	if !made {
		self.projections[key] = make_(data)
		entry = &self.projections[key]
	}
	return project(entry)
}

// A `Tile_Transform` as a key: its translate by its bits.
@(private)
Transform_Key :: struct {
	translate: [2]u32,
	anchor:    mln_style.Translate_Anchor_Type,
	matrix_:   Tile_Matrix `debug:"matrix"`,
}

@(private = "file", require_results)
transform_key_of :: proc(transform: Tile_Transform) -> Transform_Key {
	has_translate := transform.translate != {}
	return {
		translate = transmute([2]u32)transform.translate if has_translate else {0, 0},
		anchor = transform.anchor if has_translate else .Viewport,
		matrix_ = transform.matrix_,
	}
}

// Apply the same depth adjustment to both sides of a projection transition.
@(private, require_results)
projection_data_ubo_with_depth :: proc(self: Projection_Data, setback: f64, remap: bool) -> mln_gfx.Projection_UBO {
	data := self
	adjust_clip_depth(&data.main_matrix, setback, remap)
	adjust_clip_depth(&data.fallback_matrix, setback, remap)
	return projection_data_ubo(&data)
}

// The block that a program reads the projection from.
@(require_results)
projection_data_ubo :: proc(self: ^Projection_Data) -> mln_gfx.Projection_UBO {
	// The anchor's offset goes into the matrix in f64, where the camera's
	// large translation cancels it exactly; the anchor is zero on
	// Mercator.
	anchor := self.sphere_anchor
	plane := self.clipping_plane
	matrix_: [16]f32
	anchor_vec: [4]f32
	if anchor == {} {
		matrix_ = cast_matrix(&self.main_matrix)
		anchor_vec = {0.0, 0.0, 0.0, f32(plane.w)}
	} else {
		anchored := glam.d_mat4_mul_mat4(self.main_matrix, glam.d_mat4_from_translation(anchor))
		matrix_ = cast_matrix(&anchored)
		w := linalg.dot(anchor, plane.xyz) + plane.w
		anchor_vec = {f32(anchor.x), f32(anchor.y), f32(anchor.z), f32(w)}
	}
	return {
		matrix_               = matrix_,
		fallback_matrix       = cast_matrix(&self.fallback_matrix),
		tile_mercator_coords  = ([4]f32)(self.tile_mercator_coords),
		clipping_plane        = ([4]f32)(plane),
		projection_transition = f32(self.projection_transition),
		depth_offset          = f32(self.depth_offset),
		// The sphere shader subtracts the tile midpoint. Translate into that
		// frame so the result is relative to the anchor.
		translate             = ([2]f32)(self.translate + self.anchor_shift),
		anchor                = anchor_vec,
		anchor_angles         = ([4]f32)(self.sphere_anchor_angles),
	}
}

// The radians of the sphere that a pixel of what is aligned with the map
// spans on the globe in `view`, for the draws of `tile_id`, which extrude
// it there from its center: the same everywhere on the globe, at the
// center's scale (`projection_map_aligned_scale`).
@(require_results)
globe_extrude_scale :: proc(view: ^View, tile_id: Unwrapped_Tile_ID) -> f32 {
	return f32(
		f64(unwrapped_tile_id_pixels_to_tile_units(tile_id, 1.0, f32(view_zoom(view)))) /
		(f64(mln_style.EXTENT) * f64(u64(1) << uint(tile_id.canonical.z))) *
		M2PI *
		projection_map_aligned_scale(view_projection(view), view),
	)
}

// Makes a 3D layer's OpenGL matrix clip and write depth as Metal, Vulkan,
// D3D12 and WebGPU do with it: clip z from -w to w becomes `2z - w`, so that
// OpenGL clips what was below 0 and writes the depth range times the old z
// over w.
zero_to_one_clip_z :: proc(matrix_: ^matrix[4, 4]f64) {
	glam.d_mat4_set_row(matrix_, 2, 2.0 * glam.d_mat4_row(matrix_^, 2) - glam.d_mat4_row(matrix_^, 3))
}

// The globe projects in the shader. Only planar volumes need the
// OpenGL depth conversion in their camera matrices.
@(private)
needs_depth_remap :: proc(view: ^View, clip_depth: mln_gfx.Clip_Depth_Range) -> bool {
	return clip_depth == .Negative_One_To_One && !view_is_globe(view)
}

// The setback is in units of the frame's 3D depth, before conversion to
// OpenGL clip coordinates.
@(private)
adjust_clip_depth :: proc(matrix_: ^matrix[4, 4]f64, setback: f64, remap: bool) {
	if setback != 0.0 {
		glam.d_mat4_set_row(matrix_, 2, glam.d_mat4_row(matrix_^, 2) + setback * glam.d_mat4_row(matrix_^, 3))
	}
	if remap {
		zero_to_one_clip_z(matrix_)
	}
}

// Computes a column-major world-to-clip matrix in `f64` relative to
// `origin_world` (`[world_x, world_y, altitude_m]`) before casting to `f32`.
//
// Accounts for the focal point (the viewport's padding and the camera's
// focus), center altitude, roll, FOV, and (when `volume_depth` is true)
// OpenGL `[0, 1]` clip-Z remapping.
@(require_results)
camera_relative_projection :: proc(frame: ^Layer_Frame, origin_world: [3]f64, volume_depth: bool) -> [16]f32 {
	state := frame.view
	world_size_ := world_size(view_scale(state))
	proj_matrix := &frame.transform_params.near_clipped_proj_matrix
	if frame.terrain {
		proj_matrix = &frame.transform_params.proj_matrix
	}
	matrix_ := glam.d_mat4_mul_mat4(
		glam.d_mat4_mul_mat4(proj_matrix^, glam.d_mat4_from_scale({world_size_, world_size_, 1.0})),
		glam.d_mat4_from_translation(origin_world),
	)
	if volume_depth && needs_depth_remap(state, frame.clip_depth) {
		zero_to_one_clip_z(&matrix_)
	}
	return cast_matrix(&matrix_)
}

// The matrix that draws geometry of the tile `tile_id` in `view`, placed
// as `transform` says, projected with the matrices of `transform_params`.
@(private = "file")
tile_matrix :: proc(
	tile_id: Unwrapped_Tile_ID,
	view: ^View,
	transform_params: ^Transform_Parameters,
	transform: Tile_Transform,
) -> matrix[4, 4]f64 {
	// The near-clipped matrix moves the near plane further out, for the
	// depth buffer's precision.
	projection: ^matrix[4, 4]f64
	switch transform.matrix_ {
	case .Main:
		projection = &transform_params.proj_matrix
	case .Near_Clipped:
		projection = &transform_params.near_clipped_proj_matrix
	case .Pixel_Aligned:
		projection = &transform_params.aligned_proj_matrix
	}
	matrix_ := glam.d_mat4_mul_mat4(projection^, view_tile_matrix(view, tile_id))
	if transform.translate == {} {
		return matrix_
	}
	angle := f32(view_bearing_rad(view)) if transform.anchor == .Viewport else 0.0
	translate := glam.vec2_rotate(glam.vec2_from_angle(angle), transform.translate)
	zoom := f32(view_zoom(view))
	offset := [3]f64 {
		f64(unwrapped_tile_id_pixels_to_tile_units(tile_id, translate.x, zoom)),
		f64(unwrapped_tile_id_pixels_to_tile_units(tile_id, translate.y, zoom)),
		0.0,
	}
	return glam.d_mat4_mul_mat4(matrix_, glam.d_mat4_from_translation(offset))
}

// `m` as the column-major `f32`s that a block's matrix holds.
@(private = "file")
cast_matrix :: proc(m: ^matrix[4, 4]f64) -> [16]f32 {
	return glam.mat4_to_cols_array(glam.d_mat4_as_mat4(m^))
}

// Maps clip coordinates to camera-relative unit-sphere space. A fullscreen
// pass can interpolate the resulting rays and intersect them with the globe.
@(require_results)
globe_ray_matrix :: proc(view: ^View) -> matrix[4, 4]f64 {
	// Subtract in f64 before a near-surface camera and a point one pixel
	// from it round to the same coordinates in the shader.
	return glam.d_mat4_mul_mat4(
		glam.d_mat4_from_translation(-view_globe_camera_position(view)),
		view_inverse_globe_view_projection_matrix(view),
	)
}

// Reciprocal clip w on the sea-level plane as a function of normalized
// screen coordinates (origin at the top left). A full-screen color pass
// can use `dot(uv, slope) + intercept` when it has no geometry of its own.
@(require_results)
ground_inv_w :: proc(frame: ^Layer_Frame) -> (slope: [2]f32, intercept: f32) {
	// Restrict the projection to z = 0. The last row of its inverse maps
	// (ndc.x, ndc.y, 1) to 1/w, even with roll and an off-center camera.
	m := frame.transform_params.proj_matrix
	plane := glam.d_mat3_from_cols(m[0].xyw, m[1].xyw, m[3].xyw)
	row := glam.d_mat3_row(glam.d_mat3_inverse_or_zero(plane), 2)
	return {f32(2.0 * row.x), f32(-2.0 * row.y)}, f32(row.z - row.x + row.y)
}
