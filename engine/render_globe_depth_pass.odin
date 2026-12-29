package mln_engine

import "core:math"
import "core:math/linalg"
import "core:slice"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// The globe's depth, which hides 3D geometry behind the horizon: a draw of
// each covering tile's mesh into depth only, before the layers' 3D draws.
// Tiles of one zoom share a mesh, unless they touch a pole; the draws'
// projections are entries of one storage buffer of the pass's.
//
// The planet draws a little farther from the camera than its surface
// (`ground_setback`, `DEPTH_SETBACK`). A layer's geometry on the
// ground, such as an extrusion's roof at height 0, bends onto the sphere
// through a coarser mesh than the planet's, whose chords sag deeper below the
// surface, or through a mesh as fine but split along other diagonals. Drawn
// at the surface, the planet would hide that geometry, in patches that depend
// on the GPU's rounding.

// Writes the planet into the depth buffer ahead of the translucent pass, so
// that 3D geometry behind the horizon is hidden by the globe the way the 2D
// layers are by their clip Z.
//
// Made by `globe_depth_pass_default`; free it with `globe_depth_pass_destroy`.
@(private)
Globe_Depth_Pass :: struct {
	// The planet's meshes by `Depth_Pass_Mesh_Key`, each drawn for every tile
	// of the cover that has its key, with the frame it was last drawn in.
	meshes: mln_style.Sorted_Map(Depth_Pass_Mesh_Key, Globe_Depth_Pass_Mesh), // Owned.
	// The frames the pass has drawn.
	frames: u64,
	// The frame's draws of them, which draw into depth in the translucent
	// pass.
	frame:  Group, // Owned.
}

// A mesh, and the frame it was last drawn in.
@(private)
Globe_Depth_Pass_Mesh :: Evict_Meshes_Mesh(Objects_Mesh)

// No meshes and no draws. Returns memory from `allocator`; free it with
// `globe_depth_pass_destroy`.
@(private, require_results)
globe_depth_pass_default :: proc(allocator := context.allocator) -> Globe_Depth_Pass {
	return {
		meshes = mln_style.sorted_map_make(
			Depth_Pass_Mesh_Key,
			Globe_Depth_Pass_Mesh,
			nil,
			proc(mesh: ^Globe_Depth_Pass_Mesh) {objects_mesh_destroy(&mesh.mesh)},
			depth_pass_mesh_key_cmp,
			allocator,
		),
		frame = group_default(allocator),
	}
}

// Destroys the meshes, then the frame's draws.
@(private)
globe_depth_pass_destroy :: proc(self: ^Globe_Depth_Pass) {
	mln_style.sorted_map_destroy(&self.meshes)
	group_destroy(&self.frame)
	self^ = {}
}

// What a tile's grid depends on: its zoom, and whether it is in the row at the
// north pole and in that at the south pole.
@(private)
Depth_Pass_Mesh_Key :: struct {
	zoom:          u8,
	at_north_pole: bool,
	at_south_pole: bool,
}

// By zoom, then by the poles.
@(private, require_results)
depth_pass_mesh_key_cmp :: proc(a, b: Depth_Pass_Mesh_Key) -> slice.Ordering {
	if order := slice.cmp(a.zoom, b.zoom); order != .Equal {
		return order
	}
	if order := slice.cmp(u8(a.at_north_pole), u8(b.at_north_pole)); order != .Equal {
		return order
	}
	return slice.cmp(u8(a.at_south_pole), u8(b.at_south_pole))
}

// How many meshes the pass keeps: those the frame draws, and as many of the
// others, those drawn most recently first, as fit.
@(private)
MAX_MESHES :: 16

// `needed` is whether any layer draws 3D geometry this frame; without
// one the planet's depth is never read. Returns the covering globe tiles
// so other globe ground passes (such as ground shadows) can reuse them, in
// memory from `allocator`.
@(private)
globe_depth_pass_update :: proc(
	self: ^Globe_Depth_Pass,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	state: ^View,
	update_parameters: ^Update_Parameters,
	needed: bool,
	allocator := context.allocator,
) -> []Overscaled_Tile_ID {
	if !view_is_globe(state) || !needed {
		group_clear(&self.frame)
		mln_style.sorted_map_clear(&self.meshes)
		return nil
	}

	shader := draw_context_shader_key(context_, &programs_globe_depth, {}, .Globe)
	defer mln_gfx.shader_key_destroy(&shader)
	self.frames += 1
	frame := self.frames

	cover := globe_ground_cover(state, update_parameters, allocator)

	for tile_id in cover {
		canonical := tile_id.canonical
		last_row := (u32(1) << (canonical.z & 31)) - 1
		key := Depth_Pass_Mesh_Key{canonical.z, canonical.y == 0, canonical.y == last_row}
		mesh, found := mln_style.sorted_map_get(&self.meshes, key)
		if !found {
			mln_style.sorted_map_insert(
				&self.meshes,
				key,
				Globe_Depth_Pass_Mesh{globe_depth_mesh(context_, &shader, canonical), frame},
			)
			mesh, _ = mln_style.sorted_map_get(&self.meshes, key)
		}
		mesh.last_drawn = frame
		projection := globe_ground_projection(state, nil, tile_id, DEPTH_SETBACK)
		// The draws draw in the order their meshes were made, and those of
		// one mesh in the cover's order.
		frame_draw := DRAW_DEFAULT
		frame_draw.order = objects_mesh_seq(&mesh.mesh)
		frame_draw.depth = Depth_Volume {
			mask = .Read_Write,
		}
		group_push_at(&self.frame, &mesh.mesh, tile_id, &projection, frame_draw)
	}
	group_finish(&self.frame, gpu, context_, nil, nil)
	evict_meshes(&self.meshes, frame)
	return cover
}

// Uploads the meshes of the frame's draws.
@(private)
globe_depth_pass_upload :: proc(self: ^Globe_Depth_Pass, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	group_upload(&self.frame, gpu, context_, nil)
}

// Draws the frame's draws of the pass into the open pass of `gpu`, the
// context's.
@(private)
globe_depth_pass_render :: proc(self: ^Globe_Depth_Pass, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	group_render(&self.frame, gpu, parameters)
}

// The globe ground tiles covering `view`. Returns memory from `allocator`.
@(private)
globe_ground_cover :: proc(
	view: ^View,
	update_parameters: ^Update_Parameters,
	allocator := context.allocator,
) -> []Overscaled_Tile_ID {
	zoom := view_integer_zoom(view)
	return tile_store_tile_cover(
		&Tile_Cover_Parameters{view = view, zoom_tolerance = update_parameters.tile_lod_zoom_tolerance},
		zoom,
		mln_style.Range(u8){min = 0, max = zoom},
		nil,
		allocator,
	)
}

// Subdivided globe surface geometry for `canonical`. Returns memory from
// `allocator`, which the mesh made with it owns.
@(private)
globe_ground_geometry :: proc(
	canonical: mln_style.Canonical_Tile_ID,
	allocator := context.allocator,
) -> Draw_Geometry {
	mesh := tile_mesh(canonical, true, mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE.tile, allocator)
	defer tile_mesh_destroy(&mesh)
	vertex_count := len(mesh.vertices)
	bytes_ := slice.clone_to_dynamic(slice.reinterpret([]u8, mesh.vertices[:]), allocator)
	indices := slice.clone_to_dynamic(slice.reinterpret([]u16, mesh.triangles[:]), allocator)
	return {
		vertices = raw_vertices("pos", bytes_, vertex_count, .Short2, allocator),
		vertex_count = vertex_count,
		mode = mln_gfx.DRAW_MODE_TRIANGLES,
		ranges = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(len(indices))}, allocator),
		indexes = indexes_make(indices),
	}
}

// Projects `tile_id` onto the globe surface pushed back by `ground_setback`
// and clip-depth `depth_setback`, through `proj_matrix`, or through the view's
// own projection matrix with nil.
@(private)
globe_ground_projection :: proc(
	view: ^View,
	proj_matrix: ^matrix[4, 4]f64,
	tile_id: Overscaled_Tile_ID,
	depth_setback: f64,
) -> mln_gfx.Projection_UBO {
	unwrapped := overscaled_tile_id_to_unwrapped(tile_id)
	projection: Projection_Data
	if proj_matrix != nil {
		projection = view_projection_data_with(view, unwrapped, proj_matrix)
	} else {
		projection = view_projection_data(view, unwrapped)
	}
	setback := ground_setback(tile_id.canonical.z)
	// Away from the camera, in proportion to the distance, so that the
	// planet's outline stays: every point of it at least `setback`
	// back, as the nearest is.
	camera := projection.camera_position
	nearest := support.max_num(linalg.length(camera) - 1.0, math.F64_EPSILON)
	away := 1.0 + setback / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS / nearest
	glam.d_mat4_mul_assign(
		&projection.main_matrix,
		glam.d_mat4_mul_mat4(
			glam.d_mat4_mul_mat4(glam.d_mat4_from_translation(camera), glam.d_mat4_from_scale({away, away, away})),
			glam.d_mat4_from_translation(-camera),
		),
	)
	glam.d_mat4_mul_assign(&projection.fallback_matrix, glam.d_mat4_from_translation({0.0, 0.0, -setback}))
	return projection_data_ubo_with_depth(projection, depth_setback, false)
}

// The planet's depth mesh of the tiles with the key of `canonical`. The caller
// owns the handle: free it with `objects_mesh_destroy`.
@(private = "file")
globe_depth_mesh :: proc(
	context_: ^Draw_Context,
	shader: ^mln_gfx.Shader_Key,
	canonical: mln_style.Canonical_Tile_ID,
) -> Objects_Mesh {
	// The far hemisphere is clockwise on screen on every backend, Vulkan
	// included, since its shaders flip Y.
	return objects_mesh_make(
		context_,
		mln_gfx.shader_key_clone(shader),
		{},
		mln_gfx.CULL_FACE_MODE_BACK_CCW,
		globe_ground_geometry(canonical, context_.allocator),
		{},
	)
}

// A mesh, and the frame it was last drawn in.
@(private)
Evict_Meshes_Mesh :: struct($T: typeid) {
	mesh:       T, // Owned.
	last_drawn: u64,
}

// Destroys the meshes drawn longest ago, never one drawn in `frame`, until at
// most `MAX_MESHES` remain.
@(private)
evict_meshes :: proc(meshes: ^mln_style.Sorted_Map(Depth_Pass_Mesh_Key, Evict_Meshes_Mesh($T)), frame: u64) {
	for mln_style.sorted_map_len(meshes) > MAX_MESHES {
		oldest: Depth_Pass_Mesh_Key
		oldest_drawn: u64
		found := false
		it := mln_style.sorted_map_iter(meshes)
		for key, mesh in mln_style.sorted_map_iter_next(&it) {
			if mesh.last_drawn < frame && (!found || mesh.last_drawn < oldest_drawn) {
				oldest, oldest_drawn, found = key, mesh.last_drawn, true
			}
		}
		if !found {
			break
		}
		mln_style.sorted_map_retain(
			meshes,
			proc(key: Depth_Pass_Mesh_Key, _: ^Evict_Meshes_Mesh(T), oldest: ^Depth_Pass_Mesh_Key) -> bool {
				return key != oldest^
			},
			&oldest,
		)
	}
}

// How much farther the planet's depth draws, in the clip space depth that
// runs from 0 to 1: 16 steps of a 24-bit depth buffer, which keep its
// rounding from mixing the planet's depth with that of geometry on the
// ground, which `ground_setback` leaves within rounding of it where it
// is small, as at high zooms, and where the globe hands over to the flat
// map, where both lie on one plane.
@(private = "file")
DEPTH_SETBACK :: f64(1.0) / f64(1 << 20)

// How far, in meters, the planet's depth draws behind its surface along the
// lines of sight, or below it on the flat map, for a tile at `zoom`: as far
// as the chords of a tile's geometry on the ground
// (`mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE.fill`) sag below the
// sphere, for tiles up to two zoom levels coarser, such as a source's tiles
// overscaled or a parent's that shows while a tile loads.
@(private)
ground_setback :: proc(zoom: u8) -> f64 {
	zoom_ := max(zoom, 2) - 2
	granularity := mln_style.subdivision_granularity_expression_granularity_for_zoom_level(
		mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE.fill,
		zoom_,
	)
	// The angle across a cell of the grid that splits the geometry; any
	// triangle inside it is within half its diagonal of a vertex.
	cell := f64(math.TAU) / (support.powi(f64(2.0), i32(zoom_)) * f64(granularity))
	return VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS * (1.0 - math.cos(cell / f64(math.SQRT_TWO)))
}
