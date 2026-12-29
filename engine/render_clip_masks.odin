package mln_engine

import "base:runtime"
import "core:mem"
import "core:slice"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// The location of the clipping mask program's attribute `pos`. A test looks it
// up again.
@(private = "file")
POS_LOCATION :: u32(0)

when ODIN_TEST {
	// `POS_LOCATION` for the test, as other files have that name too.
	@(private)
	CLIP_MASKS_POS_LOCATION :: POS_LOCATION
}

// The vertex layout of the masks' meshes: a tile position of two shorts.
// Returns memory from `allocator`; free it with
// `mln_gfx.vertex_buffer_layout_destroy`.
@(private = "file", require_results)
layout :: proc(allocator := context.allocator) -> mln_gfx.Vertex_Buffer_Layout {
	return {
		stride = 4,
		step = .Vertex,
		attributes = slice.clone_to_dynamic(
			[]mln_gfx.Vertex_Attribute{{location = POS_LOCATION, format = .Short2, offset = 0}},
			allocator,
		),
	}
}

// What a mask's mesh is of: on the globe the zoom, whether the tile is in the
// row at the north pole and in that at the south pole (with a pole cap), and
// whether it has a border; elsewhere `SQUARE`.
//
// Compared with `==`.
@(private = "file")
Mesh_Key :: struct {
	zoom:          u8,
	at_north_pole: bool,
	at_south_pole: bool,
	border:        bool,
}

// The order of the fields, false before true.
@(private = "file", require_results)
mesh_key_cmp :: proc(a, b: Mesh_Key) -> slice.Ordering {
	if order := slice.cmp(a.zoom, b.zoom); order != .Equal {
		return order
	}
	if order := slice.cmp(int(a.at_north_pole), int(b.at_north_pole)); order != .Equal {
		return order
	}
	if order := slice.cmp(int(a.at_south_pole), int(b.at_south_pole)); order != .Equal {
		return order
	}
	return slice.cmp(int(a.border), int(b.border))
}

// The key of the square, which every mask off the globe draws.
@(private = "file")
SQUARE :: Mesh_Key{0, false, false, false}

// A mesh that masks draw, and its geometry, made at its first draw. Free it
// with `clip_masks_mesh_destroy`.
@(private = "file")
Clip_Masks_Mesh :: struct {
	vertices:    Buffer, // Owned.
	indices:     Buffer, // Owned.
	index_count: u32,
	geometry:    Maybe(Owned(mln_gfx.Geometry_Id)), // Owned.
}

// The mesh of `vertices` and `indices`, in buffers made through `gpu`, the
// context's. False where making one failed, which fails the frame.
@(private = "file", require_results)
clip_masks_mesh_make :: proc(
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	vertices: [][2]i16,
	indices: []u16,
) -> (
	mesh: Clip_Masks_Mesh,
	ok: bool,
) {
	device := &context_.device
	index_count := u32(len(indices))
	made_vertices, err := resources_device_buffer(device, gpu, .Vertex, slice.reinterpret([]u8, vertices))
	made_indices: Buffer
	if err == nil {
		made_indices, err = resources_device_buffer(device, gpu, .Index, slice.reinterpret([]u8, indices))
	}
	if err != nil {
		buffer_destroy(&made_vertices)
		draw_context_fail(context_, draw_error_message("Making a clipping mask's mesh failed", err))
		return {}, false
	}
	return {vertices = made_vertices, indices = made_indices, index_count = index_count}, true
}

// Gives up the vertices, the indices and the geometry, in that order.
@(private = "file")
clip_masks_mesh_destroy :: proc(self: ^Clip_Masks_Mesh) {
	buffer_destroy(&self.vertices)
	buffer_destroy(&self.indices)
	if made, ok := &self.geometry.?; ok {
		owned_destroy(made)
	}
	self^ = {}
}

// The mesh's geometry for `shader`, which the first call makes.
@(private = "file")
clip_masks_mesh_geometry :: proc(
	self: ^Clip_Masks_Mesh,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	shader: mln_gfx.Shader_Id,
) -> (
	geometry: mln_gfx.Geometry_Id,
	err: mln_gfx.Gpu_Error,
) {
	if made, ok := &self.geometry.?; ok {
		return made.id, nil
	}
	layout_ := layout(context.temp_allocator)
	geometry = mln_gfx.gpu_create_geometry(
		gpu,
		&{
			shader = shader,
			vertex_buffers = {{layout = &layout_, slice = {buffer = self.vertices.id, offset = 0}}},
			index_buffer = self.indices.id,
		},
	) or_return
	self.geometry = draw_context_own(context_, geometry, nil)
	return geometry, nil
}

// What clears the stencil by drawing (`mln_gfx.Stencil_Clear_Method.Draw`): the
// square of a Mercator mask, which its projection stretches over the whole
// of clip space, so that it covers the target whatever the frame's
// projection, and every mask drawn into it. Free it with `clear_destroy`.
@(private = "file")
Clear :: struct {
	// The Mercator clipping mask shader.
	shader:     mln_gfx.Shader_Key, // Owned.
	mesh:       Clip_Masks_Mesh, // Owned.
	// The projection that takes the square to clip space's.
	projection: Buffer, // Owned.
	// The bindings of `projection`, and the epoch of the global buffers
	// they were made at.
	bindings:   Maybe(Clear_Bindings), // Owned.
}

// Bindings that hold the global buffers, after the epoch of the global buffers
// they were made at.
@(private = "file")
Clear_Bindings :: struct {
	epoch:    u64,
	bindings: Owned(mln_gfx.Bindings_Id), // Owned.
}

// Gives up the bindings, if there are any.
@(private = "file")
clear_bindings_destroy :: proc(self: ^Maybe(Clear_Bindings)) {
	if made, ok := &self.?; ok {
		owned_destroy(&made.bindings)
	}
	self^ = nil
}

// The bindings of `self`, made anew (`bindings`) where the context's global
// buffers changed since they were made.
@(private = "file")
clear_bindings_current :: proc(
	self: ^Maybe(Clear_Bindings),
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	shader: mln_gfx.Shader_Id,
	projections: ^Buffer,
) -> (
	id: mln_gfx.Bindings_Id,
	err: mln_gfx.Gpu_Error,
) {
	epoch := context_.global_uniform_buffers.epoch
	if made, ok := &self.?; ok && made.epoch == epoch {
		return made.bindings.id, nil
	}
	made := bindings(gpu, context_, shader, projections) or_return
	id = made.id
	clear_bindings_destroy(self)
	self^ = Clear_Bindings{epoch, made}
	return id, nil
}

// False where making the mesh or the projection failed, which fails the frame.
@(private = "file", require_results)
clear_make :: proc(gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) -> (clear_: Clear, ok: bool) {
	shader := draw_context_shader_key(context_, &programs_clipping_mask, {}, .Mercator)
	vertices := render_static_data_tile_vertices(context.temp_allocator)
	indices := render_static_data_quad_triangle_indices(context.temp_allocator)
	mesh, made := clip_masks_mesh_make(gpu, context_, vertices, indices[:])
	if !made {
		mln_gfx.shader_key_destroy(&shader)
		return {}, false
	}
	// From the square's corners, 0 and `mln_style.EXTENT`, to clip space's, -1 and 1.
	scale := 2.0 / f32(mln_style.EXTENT)
	matrix_ := glam.mat4_mul_mat4(
		glam.mat4_from_translation({-1.0, -1.0, 0.0}),
		glam.mat4_from_scale({scale, scale, 1.0}),
	)
	ubo := mln_gfx.Projection_UBO {
		matrix_ = glam.mat4_to_cols_array(matrix_),
	}
	projection: Maybe(Buffer)
	resources_device_write_uniforms(&context_.device, gpu, &projection, mem.ptr_to_bytes(&ubo), true)
	buffer, written := projection.?
	if !written {
		clip_masks_mesh_destroy(&mesh)
		mln_gfx.shader_key_destroy(&shader)
		return {}, false
	}
	return {shader = shader, mesh = mesh, projection = buffer}, true
}

// Gives up the fields in the order of their declaration.
@(private = "file")
clear_destroy :: proc(self: ^Clear) {
	mln_gfx.shader_key_destroy(&self.shader)
	clip_masks_mesh_destroy(&self.mesh)
	buffer_destroy(&self.projection)
	clear_bindings_destroy(&self.bindings)
	self^ = {}
}

// The tile clipping masks: for each tile that the frame's draw groups can
// clip to, a mesh of the clipping mask shader that writes a stencil value
// over the tile and nothing else.
//
// Make it with `clip_masks_default`; free it with `clip_masks_destroy`. It is a
// movable value.
@(private)
Clip_Masks :: struct {
	// Whether the masks are the globe's.
	globe:               bool,
	shader:              Maybe(mln_gfx.Shader_Key), // Owned.
	shader_id:           Maybe(mln_gfx.Shader_Id),
	// The meshes of the masks.
	meshes:              mln_style.Sorted_Map(Mesh_Key, Clip_Masks_Mesh), // Owned.
	// Each tile's slot of `projections` and the keys of its meshes: on the
	// globe with a border and then without, elsewhere the square twice.
	masks:               mln_style.Sorted_Map(Unwrapped_Tile_ID, Clip_Masks_Mask), // Owned.
	// The masks' projections, packed in tile order as a storage buffer.
	projections:         Maybe(Buffer), // Owned.
	// The bytes currently uploaded to `projections`.
	uploaded:            [dynamic]u8, // Owned.
	// Failure epoch that `uploaded` is valid for.
	write_failure_epoch: u64,
	// Scratch buffer assembled during `clip_masks_update` to skip writes
	// when projection bytes are unchanged.
	bytes:               [dynamic]u8, // Owned.
	// The bindings of `projections` and the global buffers, paired with the
	// global buffers' epoch when they were made.
	bindings:            Maybe(Clear_Bindings), // Owned.
	pipelines:           [dynamic]Clip_Masks_Pipeline, // Owned.
	// What clears the stencil, where the backend clears it by drawing.
	clear:               Maybe(Clear), // Owned.
	allocator:           runtime.Allocator, // the lists'
}

// A tile's slot of `Clip_Masks.projections`, and the keys of its meshes.
@(private = "file")
Clip_Masks_Mask :: struct {
	slot:      int,
	mesh_keys: [2]Mesh_Key,
}

// The masks' pipeline into attachments of these formats.
@(private = "file")
Clip_Masks_Pipeline :: struct {
	formats:  mln_gfx.Target_Formats,
	pipeline: mln_gfx.Pipeline_Id,
}

// A tile whose mask draws, and the stencil value it writes.
@(private)
Clip_Masks_Draw_Mask :: struct {
	tile_id:       Unwrapped_Tile_ID,
	stencil_value: u8,
}

// No masks, whose lists grow in memory from `allocator`. Free it with
// `clip_masks_destroy`.
@(private, require_results)
clip_masks_default :: proc(allocator := context.allocator) -> Clip_Masks {
	return {
		meshes = mln_style.sorted_map_make(
			Mesh_Key,
			Clip_Masks_Mesh,
			nil,
			clip_masks_mesh_destroy,
			mesh_key_cmp,
			allocator,
		),
		masks = mln_style.sorted_map_make(
			Unwrapped_Tile_ID,
			Clip_Masks_Mask,
			nil,
			nil,
			unwrapped_tile_id_cmp,
			allocator,
		),
		uploaded = make([dynamic]u8, allocator),
		bytes = make([dynamic]u8, allocator),
		pipelines = make([dynamic]Clip_Masks_Pipeline, allocator),
		allocator = allocator,
	}
}

// Gives up the fields in the order of their declaration.
@(private)
clip_masks_destroy :: proc(self: ^Clip_Masks) {
	if shader, ok := &self.shader.?; ok {
		mln_gfx.shader_key_destroy(shader)
	}
	mln_style.sorted_map_destroy(&self.meshes)
	mln_style.sorted_map_destroy(&self.masks)
	clip_masks_destroy_projections(self)
	delete(self.uploaded)
	delete(self.bytes)
	clear_bindings_destroy(&self.bindings)
	delete(self.pipelines)
	if clear_, ok := &self.clear.?; ok {
		clear_destroy(clear_)
	}
	self^ = {}
}

// Gives up the buffer, if there is one.
@(private = "file")
clip_masks_destroy_projections :: proc(self: ^Clip_Masks) {
	if buffer, ok := &self.projections.?; ok {
		buffer_destroy(buffer)
	}
	self.projections = nil
}

// Whether a mask draws the mesh of `key`.
@(private = "file", require_results)
clip_masks_mesh_is_used :: proc(self: ^Clip_Masks, key: Mesh_Key) -> bool {
	for &mask in mln_style.sorted_map_values(&self.masks) {
		if slice.contains(mask.mesh_keys[:], key) {
			return true
		}
	}
	return false
}

// Makes and uploads the masks of `tiles`, sorted and without repeats, and gives
// up the others. Each mask is drawn over the area that the tile's element of
// `projections` gives it.
@(private)
clip_masks_update :: proc(
	self: ^Clip_Masks,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	globe: bool,
	tiles: []Unwrapped_Tile_ID,
	projections: []mln_gfx.Projection_UBO,
) {
	if globe != self.globe {
		// Start again, but for what clears the stencil.
		clear_, allocator := self.clear, self.allocator
		self.clear = nil
		clip_masks_destroy(self)
		self^ = clip_masks_default(allocator)
		self.globe = globe
		self.clear = clear_
	}
	if self.clear == nil && context_.caps.stencil_clear == .Draw {
		if clear_, ok := clear_make(gpu, context_); ok {
			self.clear = clear_
		}
	}
	if self.shader == nil {
		variant := mln_gfx.Projection_Variant.Globe if globe else .Mercator
		self.shader = draw_context_shader_key(context_, &programs_clipping_mask, {}, variant)
	}
	if len(tiles) == 0 {
		mln_style.sorted_map_clear(&self.masks)
		mln_style.sorted_map_clear(&self.meshes)
		clip_masks_destroy_projections(self)
		clear(&self.uploaded)
		clear_bindings_destroy(&self.bindings)
		return
	}
	clear(&self.bytes)
	append(&self.bytes, ..slice.to_bytes(projections))
	tiles_before := mln_style.sorted_map_len(&self.masks)
	tiles_ := tiles
	mln_style.sorted_map_retain(
		&self.masks,
		proc(tile: Unwrapped_Tile_ID, _: ^Clip_Masks_Mask, tiles_: ^[]Unwrapped_Tile_ID) -> bool {
			_, found := support.binary_search_by(tiles_^, tile, unwrapped_tile_id_cmp)
			return found
		},
		&tiles_,
	)
	tiles_gone := mln_style.sorted_map_len(&self.masks) < tiles_before
	for tile, slot in tiles {
		if mask, kept := mln_style.sorted_map_get(&self.masks, tile); kept {
			mask.slot = slot
			continue
		}
		keys := [2]Mesh_Key{SQUARE, SQUARE}
		if globe {
			canonical := tile.canonical
			bottom := (u32(1) << canonical.z) - 1
			keys = {
				{canonical.z, canonical.y == 0, canonical.y == bottom, true},
				{canonical.z, canonical.y == 0, canonical.y == bottom, false},
			}
		}
		for key in keys {
			if mln_style.sorted_map_contains_key(&self.meshes, key) {
				continue
			}
			mesh: Clip_Masks_Mesh
			made: bool
			if globe {
				borders := key.border
				of_tile := tile_mesh(
					tile.canonical,
					borders,
					mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE.stencil,
					self.allocator,
				)
				defer tile_mesh_destroy(&of_tile)
				mesh, made = clip_masks_mesh_make(
					gpu,
					context_,
					of_tile.vertices[:],
					slice.reinterpret([]u16, of_tile.triangles[:]),
				)
			} else {
				indices := render_static_data_quad_triangle_indices(context.temp_allocator)
				vertices := render_static_data_tile_vertices(context.temp_allocator)
				mesh, made = clip_masks_mesh_make(gpu, context_, vertices, indices[:])
			}
			if made {
				mln_style.sorted_map_insert(&self.meshes, key, mesh)
			}
		}
		mln_style.sorted_map_insert(&self.masks, tile, Clip_Masks_Mask{slot, keys})
	}
	// Those of the tiles gone go with them, in key order (`sorted_map_retain`
	// has no order).
	if tiles_gone {
		index := 0
		for {
			key, _ := mln_style.sorted_map_get_index(&self.meshes, index) or_break
			if clip_masks_mesh_is_used(self, key) {
				index += 1
				continue
			}
			gone, _ := mln_style.sorted_map_remove(&self.meshes, key)
			clip_masks_mesh_destroy(&gone)
		}
	}
	device := &context_.device
	failure_epoch := device.write_failure_epoch
	if self.write_failure_epoch != failure_epoch {
		clear(&self.uploaded)
		self.write_failure_epoch = failure_epoch
	}
	if self.projections == nil || !slice.equal(self.bytes[:], self.uploaded[:]) {
		if resources_device_write_uniforms(device, gpu, &self.projections, self.bytes[:], true) {
			clear_bindings_destroy(&self.bindings)
		}
		if !resources_device_failed(device) && self.projections != nil {
			self.uploaded, self.bytes = self.bytes, self.uploaded
		} else {
			clear(&self.uploaded)
		}
	}
}

// Draws the mask of each tile of `masks` with its stencil value, which
// it writes over the tile whatever the stencil buffer holds there.
// Every tile must be one `clip_masks_update` made a mask for.
@(private)
clip_masks_draw :: proc(
	self: ^Clip_Masks,
	gpu: ^mln_gfx.Gpu,
	masks: []Clip_Masks_Draw_Mask,
	target: Draw_Target,
	context_: ^Draw_Context,
) {
	if err := clip_masks_draw_in(self, gpu, masks, target, context_); err != nil {
		draw_context_fail(context_, draw_error_message("Drawing the clipping masks failed", err))
	}
}

// Starts compiling, through `gpu`, the pipeline of the masks of the
// frame's tiles in a pass into `targets`, where the frame has masks to
// draw, as `draw_context_prepare_pipeline` does: their draw takes what
// the compile made. Makes their shader. The caller owns the job that this may
// append to `jobs`.
@(private)
clip_masks_prepare_pipeline :: proc(
	self: ^Clip_Masks,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	targets: mln_gfx.Target_Formats,
	jobs: ^[dynamic]mln_gfx.Compile_Job,
) {
	shader, ok := &self.shader.?
	if !ok || mln_style.sorted_map_is_empty(&self.masks) {
		return
	}
	for cached in self.pipelines {
		if cached.formats == targets {
			return
		}
	}
	shader_id, known := self.shader_id.?
	if !known {
		err: mln_gfx.Gpu_Error
		shader_id, err = draw_context_shader(context_, gpu, shader)
		if err != nil {
			// A shader that fails here fails again in the draw.
			return
		}
		self.shader_id = shader_id
	}
	key := pipeline_key(shader_id, clip_masks_cull(self), targets, context_.allocator)
	if id, made := draw_context_prepare_pipeline(context_, gpu, key, jobs); made {
		append(&self.pipelines, Clip_Masks_Pipeline{targets, id})
	}
}

// How the masks cull: the far side of a limb tile projects inside the
// disc; culled, it doesn't overwrite the tile in front.
@(private = "file", require_results)
clip_masks_cull :: proc(self: ^Clip_Masks) -> mln_gfx.Cull_Face_Mode {
	return mln_gfx.CULL_FACE_MODE_BACK_CCW if self.globe else mln_gfx.CULL_FACE_MODE_DISABLED
}

@(private = "file")
clip_masks_draw_in :: proc(
	self: ^Clip_Masks,
	gpu: ^mln_gfx.Gpu,
	masks: []Clip_Masks_Draw_Mask,
	target: Draw_Target,
	context_: ^Draw_Context,
) -> mln_gfx.Gpu_Error {
	shader, has_shader := &self.shader.?
	projections, has_projections := &self.projections.?
	if !has_shader || !has_projections {
		return nil
	}
	target := target
	targets := target.targets
	shader_id, known := self.shader_id.?
	if !known {
		shader_id = draw_context_shader(context_, gpu, shader) or_return
		self.shader_id = shader_id
	}

	// The pipeline before the bindings, which can cost less after it
	// (`mln_gfx.gpu_create_bindings`).
	pipeline: mln_gfx.Pipeline_Id
	cached: bool
	for made in self.pipelines {
		if made.formats == targets {
			pipeline, cached = made.pipeline, true
			break
		}
	}
	if !cached {
		key := pipeline_key(shader_id, clip_masks_cull(self), targets, context.temp_allocator)
		pipeline = draw_context_pipeline(context_, gpu, &key) or_return
		append(&self.pipelines, Clip_Masks_Pipeline{targets, pipeline})
	}

	bindings_ := clear_bindings_current(&self.bindings, gpu, context_, shader_id, projections) or_return

	dynamic_ := dynamic_state(&target)
	// On the globe each mask is drawn with a border first, then exactly:
	// where a tile meets finer ones, its coarser edge leaves a sliver
	// between the masks that only a neighbor's border covers.
	passes := 2 if self.globe else 1
	draws := u32(0)
	for pass in 0 ..< passes {
		for mask in masks {
			drawn, found := mln_style.sorted_map_get(&self.masks, mask.tile_id)
			assert(found, "no clipping mask for a tile")
			if !found {
				continue
			}
			mesh := mln_style.sorted_map_get(&self.meshes, drawn.mesh_keys[pass]) or_continue
			geometry := clip_masks_mesh_geometry(mesh, gpu, context_, shader_id) or_return
			dynamic_.stencil_reference = mask.stencil_value
			mln_gfx.gpu_draw(
				gpu,
				&{
					pipeline = pipeline,
					bindings = bindings_,
					geometry = geometry,
					index_count = mesh.index_count,
					instance_count = 1,
					global_index = u32(drawn.slot),
					dynamic_ = dynamic_,
				},
			) or_return
			draws += 1
		}
	}
	mln_gfx.rendering_stats_count_draws(&context_.device.stats, draws)
	return nil
}

// Clears the stencil of `target` to zero, but for what its scissor
// leaves out, by drawing, where the backend clears it so
// (`mln_gfx.Stencil_Clear_Method.Draw`).
@(private)
clip_masks_clear :: proc(self: ^Clip_Masks, gpu: ^mln_gfx.Gpu, target: Draw_Target, context_: ^Draw_Context) {
	if err := clip_masks_clear_in(self, gpu, target, context_); err != nil {
		draw_context_fail(context_, draw_error_message("Clearing the stencil failed", err))
	}
}

@(private = "file")
clip_masks_clear_in :: proc(
	self: ^Clip_Masks,
	gpu: ^mln_gfx.Gpu,
	target: Draw_Target,
	context_: ^Draw_Context,
) -> mln_gfx.Gpu_Error {
	clear_, ok := &self.clear.?
	if !ok {
		return nil
	}
	target := target
	shader := draw_context_shader(context_, gpu, &clear_.shader) or_return
	// Before the bindings, as in `clip_masks_draw_in`.
	key := pipeline_key(shader, mln_gfx.CULL_FACE_MODE_DISABLED, target.targets, context.temp_allocator)
	pipeline := draw_context_pipeline(context_, gpu, &key) or_return
	bindings_ := clear_bindings_current(&clear_.bindings, gpu, context_, shader, &clear_.projection) or_return
	geometry := clip_masks_mesh_geometry(&clear_.mesh, gpu, context_, shader) or_return
	mln_gfx.gpu_draw(
		gpu,
		&{
			pipeline = pipeline,
			bindings = bindings_,
			geometry = geometry,
			index_count = clear_.mesh.index_count,
			instance_count = 1,
			global_index = 0,
			dynamic_ = dynamic_state(&target),
		},
	) or_return
	mln_gfx.rendering_stats_count_draws(&context_.device.stats, 1)
	return nil
}

// The bindings of the clipping mask `shader`: the `projections` storage buffer
// and the global buffers. Free them with `owned_destroy`.
@(private = "file")
bindings :: proc(
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	shader: mln_gfx.Shader_Id,
	projections: ^Buffer,
) -> (
	made: Owned(mln_gfx.Bindings_Id),
	err: mln_gfx.Gpu_Error,
) {
	global := &context_.global_uniform_buffers
	entries := entries_make()
	for id in mln_gfx.Block_Binding(0) ..< mln_gfx.Block_Binding(mln_gfx.BUFFER_IDS) {
		buffer := projections if id == mln_gfx.PROJECTION_ID else uniform_buffer_array_get(global, id)
		if buffer != nil {
			entries_push(
				&entries,
				mln_gfx.Bind_Group_Entry_Buffer{id = id, buffer = buffer.id, offset = 0, size = u64(buffer.size)},
			)
		}
	}
	id := mln_gfx.gpu_create_bindings(
		gpu,
		&{label = "clipping mask", shader = shader, entries = entries_as_slice(&entries)},
	) or_return
	return draw_context_own(context_, id, nil), nil
}

// The pipeline of the clipping mask `shader` into `targets`, which writes the
// draw's stencil reference over every pixel it covers, and nothing else.
// Returns memory from `allocator`; free it with `mln_gfx.pipeline_key_destroy`.
@(private = "file", require_results)
pipeline_key :: proc(
	shader: mln_gfx.Shader_Id,
	cull: mln_gfx.Cull_Face_Mode,
	targets: mln_gfx.Target_Formats,
	allocator := context.allocator,
) -> mln_gfx.Pipeline_Key {
	stencil := mln_gfx.Stencil_Mode {
		test       = mln_gfx.Test_Always{},
		mask       = 0xFF,
		fail       = .Keep,
		depth_fail = .Keep,
		pass       = .Replace,
	}
	disabled := mln_gfx.Color_Mode{}
	depth := mln_gfx.DEPTH_MODE_DISABLED
	return {
		shader = shader,
		vertex_buffers = slice.clone_to_dynamic([]mln_gfx.Vertex_Buffer_Layout{layout(allocator)}, allocator),
		state = {
			primitive = .Triangles,
			cull = cull,
			blend = disabled.blend_function,
			color_mask = disabled.mask,
			depth = mln_gfx.depth_state_from_depth_mode(&depth),
			stencil = mln_gfx.stencil_state_from_stencil_mode(&stencil),
		},
		targets = targets,
	}
}

// The dynamic state of a draw into `target`, with a stencil reference of
// zero.
@(private = "file", require_results)
dynamic_state :: proc(target: ^Draw_Target) -> mln_gfx.Dynamic_State {
	return {depth_range = mln_gfx.DEPTH_MODE_DISABLED.range, scissor = target.scissor, line_width = 1.0}
}
