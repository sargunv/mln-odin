package mln_engine

import "base:runtime"
import "core:fmt"
import "core:slice"

import mln_gfx "mln:gfx"
import "mln:support"

// Meshes, the GPU objects of what a draw draws, which the renderer keeps
// between frames and makes again only when what they are made of changes,
// and the buffers a frame's draws bind with the bindings made of them.
//
// A mesh owns what is its own, its own indexes and attribute data, and
// holds what it shares with other meshes, its textures and the indexes and
// vertices of buckets and static geometry, through handles of the context's
// stores (draw_store.odin), which keep them while the mesh lasts. It binds no
// uniform buffers: the frame that draws it does (`Draw_Buffers`), so that
// frames with buffers of their own can draw one mesh.
//
// A shader reads vertices as attributes, or, where the device binds vertex
// buffers (`mln_gfx.Caps.binds_vertex_buffers`), as a storage buffer that it
// indexes itself (`objects_mesh_read_as_storage`).

// The textures a draw binds, by the slots of its program's textures. It owns
// its handles.
Textures :: [mln_gfx.MAX_TEXTURES]Maybe(Texture)

// The most vertex buffers a draw binds, WebGPU's default limit.
@(private = "file")
MAX_VERTEX_BUFFERS :: 8

// What a mesh draws: its vertices, and the primitives its draw calls draw
// of them. A mesh made with it owns its buffers.
@(private)
Draw_Geometry :: struct {
	// The vertex attributes, by the names of the program's attributes.
	vertices:     Vertex_Attribute_Array, // Owned.
	// How many vertices the attributes hold, which an attribute the
	// shader reads and the draw lacks gets default values for.
	vertex_count: int,
	// The primitive the draw calls draw.
	mode:         mln_gfx.Draw_Mode,
	indexes:      Draw_Indexes, // Owned.
	// What each draw call draws.
	ranges:       [dynamic]Draw_Range, // Owned.
	// The attributes of each instance, for a draw of instances.
	instances:    Maybe(Vertex_Attribute_Array), // Owned.
}

// `count` vertices of `data_type` in `data` as the vertex attribute `name`,
// none where there are no vertices.
//
// Takes ownership of `data`; `name` is static. Returns memory from
// `allocator`; free with `vertex_attribute_array_destroy`.
@(private, require_results)
raw_vertices :: proc(
	name: string,
	data: [dynamic]u8,
	count: int,
	data_type: mln_gfx.Attribute_Data_Type,
	allocator := context.allocator,
) -> Vertex_Attribute_Array {
	attributes := vertex_attribute_array_make(allocator)
	if count == 0 || len(data) == 0 {
		delete(data)
		return attributes
	}
	vertex_attribute_array_set_own(&attributes, name, data_type, data)
	return attributes
}

// The most vertices a draw's shader reads as storage buffers.
@(private = "file")
MAX_STORAGE_VERTICES :: 3

// The most entries bindings have.
@(private = "file")
MAX_ENTRIES :: mln_gfx.BUFFER_IDS + MAX_STORAGE_VERTICES + mln_gfx.MAX_TEXTURES

// The entries of bindings, on the stack: at most a buffer at each uniform
// buffer id, one of each of the vertices read as storage buffers, and a
// texture at each texture slot. Make it with `entries_make`; it owns nothing.
@(private)
Entries :: struct {
	entries: [MAX_ENTRIES]mln_gfx.Bind_Group_Entry,
	len:     int,
}

// No entries.
@(private, require_results)
entries_make :: proc() -> Entries {
	none := mln_gfx.Bind_Group_Entry(mln_gfx.Bind_Group_Entry_Texture{})
	return {entries = none}
}

@(private)
entries_push :: proc(self: ^Entries, entry: mln_gfx.Bind_Group_Entry) {
	// `MAX_ENTRIES` has room for all the ids and slots there are.
	self.entries[self.len] = entry
	self.len += 1
}

// The entries pushed. Borrowed: valid while `self` is and until the next push.
@(private, require_results)
entries_as_slice :: proc(self: ^Entries) -> []mln_gfx.Bind_Group_Entry {
	return self.entries[:self.len]
}

// The vertex that a geometry's per-vertex buffers start at
// (`segment_geometry`), and the geometry. Ranges that start at a vertex
// a `mln_gfx.Draw.base_vertex` holds draw the geometry from vertex 0 at their
// base vertex; one that starts past it draws a geometry from its first
// vertex at base vertex 0 (`segment_start`).
@(private = "file")
Segment_Geometry :: struct {
	start:    int,
	geometry: Owned(mln_gfx.Geometry_Id), // Owned.
}

// The vertex that the geometry of a range from `base_vertex` starts its
// per-vertex buffers at, and the base vertex the range draws it at. The error
// lives in temp memory.
@(private)
segment_start :: proc(base_vertex: i32) -> (start: int, geometry_base_vertex: u16, err: mln_gfx.Gpu_Error) {
	if base_vertex < 0 {
		return 0, 0, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("a base vertex of %d", base_vertex))
	}
	start = int(base_vertex)
	if within, fits := support.try_int_cast(u16, start); fits {
		return 0, within, nil
	}
	return start, 0, nil
}

// The shader, vertex slots, and index buffer that `segment_geometry`
// binds into a GPU geometry.
@(private = "file")
Geometry_Parts :: struct {
	shader:       mln_gfx.Shader_Id,
	slots:        []Vertex_Slot, // Borrowed: valid until the call it is passed to returns.
	index_buffer: mln_gfx.Buffer_Id,
	index_held:   Maybe(Held), // Owned.
}

@(private = "file")
geometry_parts_destroy :: proc(self: ^Geometry_Parts) {
	if held, ok := &self.index_held.?; ok {
		held_destroy(held)
	}
	self^ = {}
}

// The geometry of `parts.slots`, with `parts.index_buffer`, whose per-vertex
// buffers start `start` vertices into theirs, holding what it is made of.
//
// Takes ownership of `parts`, on every path; free the geometry with
// `owned_destroy`.
@(private = "file")
segment_geometry :: proc(
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	parts: Geometry_Parts,
	start: int,
) -> (
	geometry: Owned(mln_gfx.Geometry_Id),
	err: mln_gfx.Gpu_Error,
) {
	parts := parts
	defer geometry_parts_destroy(&parts)
	slots := parts.slots
	// On the stack: the geometry's handles take the allocation. `vertex_slots`
	// makes no more slots than this holds.
	buffers: [MAX_VERTEX_BUFFERS]mln_gfx.Vertex_Buffer_Binding
	for &slot, i in slots {
		skipped := u64(start) * u64(slot.layout.stride) if slot.layout.step == .Vertex else 0
		buffers[i] = {
			layout = &slot.layout,
			slice = {buffer = slot.buffer, offset = slot.offset + skipped},
		}
	}
	id := mln_gfx.gpu_create_geometry(
		gpu,
		&{shader = parts.shader, vertex_buffers = buffers[:len(slots)], index_buffer = parts.index_buffer},
	) or_return
	// Of the exact length: geometry is made as tiles come.
	count := 0
	for slot in slots {
		if slot.held != nil {
			count += 1
		}
	}
	if parts.index_held != nil {
		count += 1
	}
	held := make([dynamic]Held, 0, count, context_.allocator)
	for &slot in slots {
		if slot_held, ok := &slot.held.?; ok {
			append(&held, held_clone(slot_held))
		}
	}
	if index_held, ok := parts.index_held.?; ok {
		append(&held, index_held)
		parts.index_held = nil
	}
	return draw_context_own(context_, id, held), nil
}

// A vertex buffer a draw binds, what keeps it where others share it, and
// how its pipeline reads it. Free it with `vertex_slot_destroy`.
@(private = "file")
Vertex_Slot :: struct {
	buffer: mln_gfx.Buffer_Id,
	held:   Maybe(Held), // Owned.
	offset: u64,
	layout: mln_gfx.Vertex_Buffer_Layout, // Owned.
}

@(private = "file")
vertex_slot_destroy :: proc(self: ^Vertex_Slot) {
	if held, ok := &self.held.?; ok {
		held_destroy(held)
	}
	mln_gfx.vertex_buffer_layout_destroy(&self.layout)
	self^ = {}
}

// The texture and sampler that a mesh's bindings bind at each texture slot.
@(private = "file")
Bound_Textures :: [mln_gfx.MAX_TEXTURES]Maybe(Bound_Texture)

@(private = "file")
Bound_Texture :: struct {
	texture: mln_gfx.Texture_Id,
	sampler: mln_gfx.Sampler_Id,
}

// The bindings a frame made of a mesh, while the mesh lasts, and what they were
// made of besides its frame's buffers. Free it with `mesh_bindings_destroy`.
@(private = "file")
Mesh_Bindings :: struct {
	id:       Simple_Identity, // the mesh's
	// The epoch of the global uniform buffers, and the mesh's
	// (`Draw_Objects.bindings_epoch`).
	global:   u64,
	own:      u64,
	// The context's `epochs.textures` when `bound` was last what the mesh binds,
	// or 0 for a mesh without textures.
	textures: u64,
	bindings: Owned(mln_gfx.Bindings_Id), // Owned.
	mesh:     Weak_Shared(Store_Mesh_Key), // Weak.
	bound:    Bound_Textures,
}

@(private = "file")
mesh_bindings_destroy :: proc(self: ^Mesh_Bindings) {
	weak_shared_destroy(&self.mesh)
	owned_destroy(&self.bindings)
	self^ = {}
}

// How many bindings are searched one by one, before an index of them is worth
// its upkeep.
@(private = "file")
UNINDEXED_BINDINGS :: 16

// The uniform and storage buffers that a frame's draws bind, by id, and
// the bindings of each mesh the draws drew, made of them, of the context's
// global buffers and of the mesh's textures and vertices read as storage
// buffers. The bindings of a mesh go when the mesh drops, by the next
// `draw_buffers_sweep`, and all of them when a buffer is made or
// replaced, before the buffer they were made of goes.
//
// Make it with `draw_buffers_default`; free it with `draw_buffers_destroy`.
@(private)
Draw_Buffers :: struct {
	buffers:  Uniform_Buffer_Array, // Owned.
	// In the order that the draws first came in, so that those of the next frame
	// find theirs one after the other.
	bindings: [dynamic]Mesh_Bindings, // Owned.
	// Where in `bindings` each mesh's are, while there are more than
	// `UNINDEXED_BINDINGS`, and empty until then.
	index:    map[Simple_Identity]int, // Owned.
}

// No buffers and no bindings. Returns memory from `allocator`; free with
// `draw_buffers_destroy`.
@(private, require_results)
draw_buffers_default :: proc(allocator := context.allocator) -> Draw_Buffers {
	return {
		buffers = uniform_buffer_array_make(allocator),
		bindings = make([dynamic]Mesh_Bindings, allocator),
		index = make(map[Simple_Identity]int, allocator),
	}
}

@(private)
draw_buffers_destroy :: proc(self: ^Draw_Buffers) {
	uniform_buffer_array_destroy(&self.buffers)
	support.destroy_list(&self.bindings, mesh_bindings_destroy)
	delete(self.index)
	self^ = {}
}

// Writes `value`, plain data, to the uniform buffer `id`, as
// `uniform_buffer_array_write_pod` does.
@(private)
draw_buffers_write_pod :: proc(
	self: ^Draw_Buffers,
	gpu: ^mln_gfx.Gpu,
	id: mln_gfx.Block_Binding,
	value: ^$T,
	device: ^Resources_Device,
) {
	epoch := self.buffers.epoch
	_ = uniform_buffer_array_write_pod(&self.buffers, gpu, id, value, device)
	draw_buffers_made(self, epoch)
}

// Writes `data`, the bytes of a block, to the uniform buffer `id`, as
// `uniform_buffer_array_write_uniform` does.
@(private)
draw_buffers_write_uniform :: proc(
	self: ^Draw_Buffers,
	gpu: ^mln_gfx.Gpu,
	id: mln_gfx.Block_Binding,
	data: []u8,
	device: ^Resources_Device,
) {
	epoch := self.buffers.epoch
	_ = uniform_buffer_array_write_uniform(&self.buffers, gpu, id, data, device)
	draw_buffers_made(self, epoch)
}

// Writes `data` to the storage buffer `id`, as
// `uniform_buffer_array_write_storage` does.
@(private)
draw_buffers_write_storage :: proc(
	self: ^Draw_Buffers,
	gpu: ^mln_gfx.Gpu,
	id: mln_gfx.Block_Binding,
	data: []u8,
	device: ^Resources_Device,
) {
	epoch := self.buffers.epoch
	_ = uniform_buffer_array_write_storage(&self.buffers, gpu, id, data, device)
	draw_buffers_made(self, epoch)
}

// Drops the bindings where a write since the buffers were at `epoch`
// made or replaced a buffer, which they don't bind.
@(private = "file")
draw_buffers_made :: proc(self: ^Draw_Buffers, epoch: u64) {
	if self.buffers.epoch != epoch {
		support.destroy_all(self.bindings[:], mesh_bindings_destroy)
		clear(&self.bindings)
		clear(&self.index)
	}
}

// Drops the bindings of the meshes that dropped.
@(private)
draw_buffers_sweep :: proc(self: ^Draw_Buffers) {
	kept := 0
	for &made, i in self.bindings {
		if !weak_shared_is_held(&made.mesh) {
			mesh_bindings_destroy(&made)
			continue
		}
		if kept != i {
			self.bindings[kept] = made
		}
		kept += 1
	}
	if kept == len(self.bindings) {
		return
	}
	resize(&self.bindings, kept)
	clear(&self.index)
	draw_buffers_index(self)
}

// Fills the empty index where there are enough bindings for one.
@(private = "file")
draw_buffers_index :: proc(self: ^Draw_Buffers) {
	if len(self.bindings) > UNINDEXED_BINDINGS {
		for made, i in self.bindings {
			self.index[made.id] = i
		}
	}
}

// Where the bindings of the mesh `id` are, or -1.
@(private = "file", require_results)
draw_buffers_find :: proc(self: ^Draw_Buffers, id: Simple_Identity) -> int {
	if len(self.index) != 0 {
		return self.index[id] or_else -1
	}
	for made, i in self.bindings {
		if made.id == id {
			return i
		}
	}
	return -1
}

// Drops the bindings at `at`, whose place the last take.
@(private = "file")
draw_buffers_remove :: proc(self: ^Draw_Buffers, at: int) {
	removed := self.bindings[at]
	unordered_remove(&self.bindings, at)
	if len(self.index) != 0 {
		delete_key(&self.index, removed.id)
		if at < len(self.bindings) {
			self.index[self.bindings[at].id] = at
		}
	}
	mesh_bindings_destroy(&removed)
}

// The bindings of what `mesh`'s shader, `shader_id` on `gpu`, reads of
// the context's global buffers, the frame's buffers, and the mesh's
// textures and vertices read as storage buffers, made again where one
// of them changed since the frame last drew the mesh.
//
// `cursor` is where the mesh's bindings likely are, and then after them: 0 for
// the first of several draws, which come in the order of an earlier frame's.
@(private = "file")
draw_buffers_bindings :: proc(
	self: ^Draw_Buffers,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	mesh: ^Draw_Objects,
	shader_id: mln_gfx.Shader_Id,
	cursor: ^int,
) -> (
	bindings: mln_gfx.Bindings_Id,
	err: mln_gfx.Gpu_Error,
) {
	at := cursor^
	if at >= len(self.bindings) || self.bindings[at].id != mesh.id {
		at = draw_buffers_find(self, mesh.id)
	}
	global_epoch := context_.global_uniform_buffers.epoch
	if at >= 0 {
		made := &self.bindings[at]
		textures_epoch := context_.epochs.textures if mesh.has_textures else 0
		if made.global == global_epoch && made.own == mesh.bindings_epoch && made.textures == textures_epoch {
			cursor^ = at + 1
			return made.bindings.id, nil
		}
	}
	return draw_buffers_make_bindings(self, gpu, context_, mesh, shader_id, at, cursor)
}

// The bindings of `mesh` that something changed for since they were made, where
// they are at `at`, or that there are none of yet, where it is -1.
@(private = "file")
draw_buffers_make_bindings :: #force_no_inline proc(
	self: ^Draw_Buffers,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	mesh: ^Draw_Objects,
	shader_id: mln_gfx.Shader_Id,
	at: int,
	cursor: ^int,
) -> (
	bindings: mln_gfx.Bindings_Id,
	err: mln_gfx.Gpu_Error,
) {
	at := at
	program := mesh.shader.program
	textures: Bound_Textures
	slots := sampled_slots(program)
	for slot in sampled_slots_next(&slots) {
		texture := draw_objects_texture(mesh, slot)
		if texture == nil {
			continue
		}
		state := mesh.samplers[slot]
		bound, sampler := draw_context_texture_binding(context_, gpu, texture, state) or_return
		textures[slot] = Bound_Texture{bound, sampler}
	}
	// Binding the textures may have made one.
	textures_epoch := context_.epochs.textures if mesh.has_textures else 0
	global := &context_.global_uniform_buffers
	if at >= 0 {
		made := &self.bindings[at]
		if made.global == global.epoch && made.own == mesh.bindings_epoch && made.bound == textures {
			// Another mesh's textures changed.
			made.textures = textures_epoch
			cursor^ = at + 1
			return made.bindings.id, nil
		}
	}
	entries := entries_make()
	for id in mln_gfx.Block_Binding(0) ..< mln_gfx.Block_Binding(mln_gfx.BUFFER_IDS) {
		// The frame's buffer wins over the global one.
		buffer := uniform_buffer_array_get(&self.buffers, id)
		if buffer == nil {
			buffer = uniform_buffer_array_get(global, id)
		}
		if buffer != nil {
			entries_push(
				&entries,
				mln_gfx.Bind_Group_Entry_Buffer{id = id, buffer = buffer.id, offset = 0, size = u64(buffer.size)},
			)
		}
	}
	held := make([dynamic]Held, context_.allocator)
	for &storage in mesh.storage_vertices {
		size := 0
		if stored := draw_context_vertices(context_, &storage.vertices); stored != nil {
			size = stored.count * stored.vertex_size
		}
		if buffer, ok := storage.uploaded_buffer.?; ok && size > 0 {
			entries_push(
				&entries,
				mln_gfx.Bind_Group_Entry_Buffer{id = storage.binding, buffer = buffer, offset = 0, size = u64(size)},
			)
			append(&held, vertex_buffer_held(&storage.vertices))
		}
	}
	for binding_, slot in textures {
		if bound, ok := binding_.?; ok {
			entries_push(
				&entries,
				mln_gfx.Bind_Group_Entry_Texture {
					slot = mln_gfx.Texture_Slot(slot),
					texture = bound.texture,
					sampler = bound.sampler,
				},
			)
		}
	}
	slots = sampled_slots(program)
	for slot in sampled_slots_next(&slots) {
		texture := draw_objects_texture(mesh, slot)
		if texture == nil {
			continue
		}
		if shared := draw_context_gpu_texture(context_, texture); shared != nil {
			append(&held, Held(support.arc_clone(shared)))
		}
	}
	bindings, err = mln_gfx.gpu_create_bindings(
		gpu,
		&{label = program.name, shader = shader_id, entries = entries_as_slice(&entries)},
	)
	if err != nil {
		support.destroy_list(&held, held_destroy)
		if at >= 0 {
			draw_buffers_remove(self, at)
		}
		return {}, err
	}
	made := Mesh_Bindings {
		id       = mesh.id,
		global   = global.epoch,
		own      = mesh.bindings_epoch,
		textures = textures_epoch,
		bindings = draw_context_own(context_, bindings, held),
		mesh     = weak_shared_clone(&mesh.handle),
		bound    = textures,
	}
	if at >= 0 {
		mesh_bindings_destroy(&self.bindings[at])
		self.bindings[at] = made
	} else {
		at = len(self.bindings)
		append(&self.bindings, made)
		if len(self.index) != 0 {
			self.index[mesh.id] = at
		} else {
			draw_buffers_index(self)
		}
	}
	cursor^ = at + 1
	return bindings, nil
}

when ODIN_TEST {
	// The frame's bindings of `mesh`, as a draw of it binds them.
	@(private)
	draw_buffers_bind :: proc(
		self: ^Draw_Buffers,
		gpu: ^mln_gfx.Gpu,
		context_: ^Draw_Context,
		mesh: ^Objects_Mesh,
	) -> (
		bindings: mln_gfx.Bindings_Id,
		err: mln_gfx.Gpu_Error,
	) {
		objects := draw_context_take_mesh(context_, mesh)
		if objects == nil {
			return {}, mln_gfx.Gpu_Error_Unknown_Id("mesh")
		}
		shader: mln_gfx.Shader_Id
		shader, err = draw_context_shader(context_, gpu, &objects.shader)
		if err == nil {
			cursor := 0
			bindings, err = draw_buffers_bindings(self, gpu, context_, objects, shader, &cursor)
		}
		draw_context_put_mesh(context_, mesh, objects)
		return bindings, err
	}

	// How many meshes the frame keeps bindings of.
	@(private)
	draw_buffers_bound_meshes :: proc(self: ^Draw_Buffers) -> int {
		return len(self.bindings)
	}
}

// What, besides the draw's own state, a draw's pipeline depends on.
@(private = "file")
Pipeline_Variant :: struct {
	depth:   mln_gfx.Depth_State,
	stencil: mln_gfx.Stencil_State,
	targets: mln_gfx.Target_Formats,
}

// One draw of a mesh among its group's: its index there, at which shaders
// read its entries in the group's storage buffers, and the mesh's ranges
// it draws, nil for all of them.
@(private)
Draw_At :: struct {
	global_index: u32,
	ranges:       Maybe(support.Range(int)),
}

// Geometry drawn with one program, and the GPU objects that draw it: its
// vertices, indexes and the ranges it draws of them, the textures it binds, the color and cull
// modes it draws with, and the shader, pipelines and geometry it made of
// them on the context's `Gpu`, which it makes again when what they are made
// of changes. The frames that draw it bind it with their buffers
// (`Draw_Buffers`).
//
// Make it with `draw_objects_make`; free it with `draw_objects_destroy`.
@(private)
Draw_Objects :: struct {
	// Tells the mesh apart from the others, and orders it after those made
	// before it.
	id:                          Simple_Identity,
	// The mesh's handles, which the frames' bindings of it last while one
	// does.
	handle:                      Weak_Shared(Store_Mesh_Key), // Weak.
	shader:                      mln_gfx.Shader_Key, // Owned.
	vertex_attributes:           Vertex_Attribute_Array, // Owned.
	// The attributes of each instance, for a draw of instances.
	instance_attributes:         Maybe(Vertex_Attribute_Array), // Owned.
	// Whether the vertex attributes changed since the last upload, which
	// then binds them all again; true until the first.
	vertex_attributes_changed:   bool,
	// Whether the instance attributes changed since the last upload, as
	// `vertex_attributes_changed` says of the vertex attributes.
	instance_attributes_changed: bool,
	// Where the program's vertex and instance attributes are in the
	// attribute arrays.
	vertex_slots_of:             Attribute_Slots,
	instance_slots_of:           Attribute_Slots,
	// The textures it binds, by slot.
	textures:                    Textures, // Owned.
	// The states it samples them with, by slot, in place of the textures'
	// own.
	samplers:                    [mln_gfx.MAX_TEXTURES]Maybe(mln_gfx.Sampler_State),
	// The vertices the shader reads as storage buffers, each with the
	// buffer id it binds at and its buffer as of the last upload.
	storage_vertices:            [dynamic]Draw_Objects_Storage_Vertex, // Owned.
	// Raised when what its bindings are made of changes: a buffer of
	// `storage_vertices`, a texture or sampler that it binds, or its shader.
	bindings_epoch:              u64,
	// Whether the mesh changed since its last upload, or that one didn't write
	// all.
	upload_dirty:                bool,
	// Whether a texture is in `textures`.
	has_textures:                bool,
	// Whether its indexes, and whether anything it reads, are dynamic, as of its
	// last upload.
	has_dynamic_indexes:         bool,
	has_dynamic_buffers:         bool,
	// The buffer of its indexes, as of its last upload.
	index_buffer:                Maybe(mln_gfx.Buffer_Id),
	// The context's epoch, `dynamic_` with `has_dynamic_buffers` and `static_`
	// without, as of its last upload.
	uploaded_epoch:              u64,
	color_mode:                  mln_gfx.Color_Mode,
	cull_face_mode:              mln_gfx.Cull_Face_Mode,
	mode:                        mln_gfx.Draw_Mode,
	ranges:                      [dynamic]Draw_Range, // Owned.
	indexes:                     Draw_Indexes, // Owned.
	vertex_count:                int,
	attribute_bindings:          Attribute_Binding_Array, // Owned.
	instance_bindings:           Attribute_Binding_Array, // Owned.
	// The vertex buffers of the bindings, nil until a draw after either
	// changes computes them.
	vertex_slots:                Maybe([dynamic]Vertex_Slot), // Owned.
	// The context's shader of the draw's, once it drew.
	shader_id:                   Maybe(mln_gfx.Shader_Id),
	// The pipelines it drew with, for its shader, `pipeline_layouts`, color
	// and cull modes as they are.
	pipelines:                   [dynamic]Draw_Objects_Pipeline, // Owned.
	// The vertex buffer layouts of the vertex slots the pipelines were made
	// for.
	pipeline_layouts:            [dynamic]mln_gfx.Vertex_Buffer_Layout, // Owned.
	// The index buffer its geometry was made with, and the geometry of its
	// vertex slots from vertex 0 and from each vertex past `max(u16)` that
	// a range starts at.
	geometry:                    Maybe(Draw_Objects_Geometry), // Owned.
	allocator:                   runtime.Allocator, // that of the containers it makes itself
}

// The buffer id vertices bind at, the vertices, and their buffer as of the
// last upload.
@(private = "file")
Draw_Objects_Storage_Vertex :: struct {
	binding:         mln_gfx.Vertices_Binding,
	vertices:        Vertex_Buffer, // Owned.
	uploaded_buffer: Maybe(mln_gfx.Buffer_Id),
}

@(private = "file")
Draw_Objects_Pipeline :: struct {
	variant:  Pipeline_Variant,
	pipeline: mln_gfx.Pipeline_Id,
}

// The index buffer, and the geometries made with it.
@(private = "file")
Draw_Objects_Geometry :: struct {
	index_buffer: mln_gfx.Buffer_Id,
	segments:     [dynamic]Segment_Geometry, // Owned.
}

// The pass state a draw's pipeline depends on besides its mesh's own.
@(private)
Pipeline_Pass :: struct {
	depth:   mln_gfx.Depth_State,
	stencil: mln_gfx.Stencil_State,
	targets: mln_gfx.Target_Formats,
}

// The objects of `geometry`, drawn with `shader` in `color_mode` and
// `cull_face_mode`, binding `textures`.
//
// Takes ownership of `shader`, `geometry` and `textures`; what the objects make
// later is memory from `allocator`. Free with `draw_objects_destroy`.
@(private, require_results)
draw_objects_make :: proc(
	shader: mln_gfx.Shader_Key,
	color_mode: mln_gfx.Color_Mode,
	cull_face_mode: mln_gfx.Cull_Face_Mode,
	geometry: Draw_Geometry,
	textures: Textures,
	allocator := context.allocator,
) -> Draw_Objects {
	textures := textures
	return {
		id = simple_identity_make(),
		shader = shader,
		upload_dirty = true,
		has_textures = textures_any(&textures),
		vertex_attributes = geometry.vertices,
		instance_attributes = geometry.instances,
		vertex_attributes_changed = true,
		instance_attributes_changed = true,
		textures = textures,
		storage_vertices = make([dynamic]Draw_Objects_Storage_Vertex, allocator),
		color_mode = color_mode,
		cull_face_mode = cull_face_mode,
		mode = geometry.mode,
		ranges = geometry.ranges,
		indexes = geometry.indexes,
		vertex_count = geometry.vertex_count,
		attribute_bindings = make(Attribute_Binding_Array, allocator),
		instance_bindings = make(Attribute_Binding_Array, allocator),
		pipelines = make([dynamic]Draw_Objects_Pipeline, allocator),
		pipeline_layouts = make([dynamic]mln_gfx.Vertex_Buffer_Layout, allocator),
		allocator = allocator,
	}
}

// Frees what the objects own; a box around them is the context's to free.
@(private)
draw_objects_destroy :: proc(self: ^Draw_Objects) {
	weak_shared_destroy(&self.handle)
	mln_gfx.shader_key_destroy(&self.shader)
	vertex_attribute_array_destroy(&self.vertex_attributes)
	if instances, ok := &self.instance_attributes.?; ok {
		vertex_attribute_array_destroy(instances)
	}
	textures_destroy(&self.textures)
	for &storage in self.storage_vertices {
		vertex_buffer_destroy(&storage.vertices)
	}
	delete(self.storage_vertices)
	delete(self.ranges)
	draw_indexes_destroy(&self.indexes)
	attribute_binding_array_destroy(&self.attribute_bindings)
	attribute_binding_array_destroy(&self.instance_bindings)
	draw_objects_destroy_vertex_slots(self)
	delete(self.pipelines)
	support.destroy_list(&self.pipeline_layouts, mln_gfx.vertex_buffer_layout_destroy)
	draw_objects_destroy_geometry(self)
	self^ = {}
}

// Gives up the texture's handle, if any.
@(private = "file")
maybe_texture_destroy :: proc(self: ^Maybe(Texture)) {
	if texture, ok := &self.?; ok {
		store_shared_destroy(texture)
	}
	self^ = nil
}

@(private = "file", require_results)
textures_any :: proc(self: ^Textures) -> bool {
	for texture in self {
		if texture != nil {
			return true
		}
	}
	return false
}

@(private = "file")
textures_destroy :: proc(self: ^Textures) {
	support.destroy_all(self[:], maybe_texture_destroy)
}

@(private = "file")
attribute_binding_array_destroy :: proc(self: ^Attribute_Binding_Array) {
	for &bound in self {
		if binding_, ok := &bound.?; ok {
			attribute_binding_destroy(binding_)
		}
	}
	delete(self^)
	self^ = {}
}

// Frees the vertex slots, which the next draw computes again.
@(private = "file")
draw_objects_destroy_vertex_slots :: proc(self: ^Draw_Objects) {
	if slots, ok := &self.vertex_slots.?; ok {
		support.destroy_all(slots[:], vertex_slot_destroy)
		delete(slots^)
	}
	self.vertex_slots = nil
}

// Drops the geometry: the segments' geometries go to the release queue, in the
// order they were made.
@(private = "file")
draw_objects_destroy_geometry :: proc(self: ^Draw_Objects) {
	if made, ok := &self.geometry.?; ok {
		for &segment in made.segments {
			owned_destroy(&segment.geometry)
		}
		delete(made.segments)
	}
	self.geometry = nil
}

// Whether an upload has nothing to write: neither the mesh nor what it shares
// changed since the last one, as the context's `epochs` say.
@(private, require_results)
draw_objects_is_upload_clean :: proc(self: ^Draw_Objects, epochs: Upload_Epochs) -> bool {
	return !self.upload_dirty && self.uploaded_epoch == draw_objects_upload_epoch(self, epochs)
}

// The epoch that tells whether what the mesh reads changed.
@(private = "file", require_results)
draw_objects_upload_epoch :: proc(self: ^Draw_Objects, epochs: Upload_Epochs) -> u64 {
	return epochs.dynamic_ if self.has_dynamic_buffers else epochs.static_
}

// Uploads the indexes, vertex attributes, vertices read as storage
// buffers and textures, where they changed since the last upload.
@(private)
draw_objects_upload :: proc(self: ^Draw_Objects, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	if draw_objects_is_upload_clean(self, context_.epochs) {
		return
	}
	if err := draw_objects_upload_in(self, gpu, context_); err != nil {
		message := fmt.tprintf("Uploading %s failed", self.shader.program.name)
		draw_context_fail(context_, draw_error_message(message, err))
	}
}

@(private = "file")
draw_objects_upload_in :: proc(self: ^Draw_Objects, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) -> mln_gfx.Gpu_Error {
	program := self.shader.program
	was_dirty := self.upload_dirty
	if was_dirty || self.has_dynamic_indexes || self.index_buffer == nil {
		if _, made := draw_indexes_buffer(&self.indexes, context_);
		   !made && draw_indexes_len(&self.indexes, context_) == 0 {
			// Not an assert: a host's layer type may make a mesh of no indexes.
			return nil
		}
		draw_indexes_upload(&self.indexes, gpu, context_) or_return
		buffer, made := draw_indexes_buffer(&self.indexes, context_)
		self.index_buffer = buffer if made else nil
	}
	uploaded := self.index_buffer != nil

	// An attribute binds again where its array changed, or where the
	// upload writes what it reads, which may be new. A failed upload
	// leaves the attributes changed, so the next binds them again.
	if self.vertex_attributes_changed || needs_upload(context_, &self.vertex_attributes, &self.vertex_slots_of) {
		updated, err := update_attribute_bindings(
			gpu,
			context_,
			&self.shader,
			program.attributes,
			self.vertex_count,
			{overrides = &self.vertex_attributes, slots = &self.vertex_slots_of, bindings = &self.attribute_bindings},
		)
		if updated || err != nil {
			draw_objects_destroy_vertex_slots(self)
			draw_objects_destroy_geometry(self)
		}
		if err != nil {
			return err
		}
	}

	changed := self.instance_attributes_changed
	if attrs, ok := &self.instance_attributes.?;
	   ok && (changed || needs_upload(context_, attrs, &self.instance_slots_of)) {
		instance_count := vertex_attribute_array_min_count(attrs)
		updated, err := update_attribute_bindings(
			gpu,
			context_,
			&self.shader,
			program.instance_attributes,
			instance_count,
			{overrides = attrs, slots = &self.instance_slots_of, bindings = &self.instance_bindings},
		)
		if updated || err != nil {
			draw_objects_destroy_vertex_slots(self)
			draw_objects_destroy_geometry(self)
		}
		if err != nil {
			return err
		}
	}

	self.vertex_attributes_changed = false
	self.instance_attributes_changed = false

	for &storage in self.storage_vertices {
		id, ok := draw_context_upload_vertices(context_, gpu, &storage.vertices) or_return
		bound, had := storage.uploaded_buffer.?
		if had != ok || ok && bound != id {
			storage.uploaded_buffer = id if ok else nil
			self.bindings_epoch += 1
		}
	}

	if self.has_textures {
		for &slot in self.textures {
			texture := (&slot.?) or_continue
			if err := draw_context_upload_texture(context_, gpu, texture); err != nil {
				uploaded = false
				draw_context_fail(context_, draw_error_message("Uploading a texture failed", err))
			}
		}
	}

	if was_dirty {
		self.has_dynamic_indexes = draw_indexes_is_dynamic(&self.indexes, context_)
		self.has_dynamic_buffers = self.has_dynamic_indexes || draw_objects_reads_dynamic_vertices(self, context_)
	}
	if uploaded {
		self.upload_dirty = false
		self.uploaded_epoch = draw_objects_upload_epoch(self, context_.epochs)
	}
	return nil
}

// Whether an attribute or a storage buffer that it reads is of dynamic vertices.
@(private = "file", require_results)
draw_objects_reads_dynamic_vertices :: proc(self: ^Draw_Objects, context_: ^Draw_Context) -> bool {
	if reads_dynamic_vertices(context_, &self.vertex_attributes, &self.vertex_slots_of) {
		return true
	}
	if attrs, ok := &self.instance_attributes.?;
	   ok && reads_dynamic_vertices(context_, attrs, &self.instance_slots_of) {
		return true
	}
	for &storage in self.storage_vertices {
		vertices := draw_context_vertices(context_, &storage.vertices)
		if vertices != nil && vertices_is_dynamic(vertices) {
			return true
		}
	}
	return false
}

// The program the mesh draws with. Borrowed: static.
@(private, require_results)
draw_objects_program :: proc(self: ^Draw_Objects) -> ^mln_gfx.Program {
	return self.shader.program
}

// Draws the ranges `at` selects into the open pass of `target` on `gpu`,
// the context's, with `depth_mode` and `stencil_mode`, binding the
// buffers of the draws in `frame`, where `cursor` finds the mesh's bindings
// (`draw_buffers_bindings`). Returns whether it didn't fail; a
// draw that fails fails the frame (`draw_context_fail`).
@(private)
draw_objects_draw :: proc(
	self: ^Draw_Objects,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	target: Draw_Target,
	frame: ^Draw_Buffers,
	cursor: ^int,
	depth_mode: mln_gfx.Depth_Mode,
	stencil_mode: mln_gfx.Stencil_Mode,
	at: Draw_At,
) -> bool {
	err := draw_objects_draw_in(self, gpu, context_, target, frame, cursor, depth_mode, stencil_mode, at)
	if err != nil {
		message := fmt.tprintf("Drawing %s failed", self.shader.program.name)
		draw_context_fail(context_, draw_error_message(message, err))
	}
	return err == nil
}

// The shader the objects draw with, made through `gpu` on first use.
@(private = "file")
draw_objects_shader_id :: proc(
	self: ^Draw_Objects,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
) -> (
	shader: mln_gfx.Shader_Id,
	err: mln_gfx.Gpu_Error,
) {
	if id, ok := self.shader_id.?; ok {
		return id, nil
	}
	id := draw_context_shader(context_, gpu, &self.shader) or_return
	self.shader_id = id
	return id, nil
}

// The pipeline the objects drew with in `variant` (`ok`), or the key of the
// one they draw with there, of the shader `shader_id`. Makes the vertex
// slots of their bindings on first use; new buffers in the layouts of
// the old ones keep the pipelines.
//
// Where `ok` is false, the caller owns `key`, to free with
// `mln_gfx.pipeline_key_destroy`; else it is zero.
@(private = "file")
draw_objects_pipeline_key :: proc(
	self: ^Draw_Objects,
	shader_id: mln_gfx.Shader_Id,
	variant: Pipeline_Variant,
) -> (
	pipeline: mln_gfx.Pipeline_Id,
	key: mln_gfx.Pipeline_Key,
	ok: bool,
) {
	if self.vertex_slots == nil {
		program := self.shader.program
		slots := vertex_slots(program, &self.attribute_bindings, &self.instance_bindings, self.allocator)
		same := len(slots) == len(self.pipeline_layouts)
		for i := 0; same && i < len(slots); i += 1 {
			same = mln_gfx.vertex_buffer_layout_equal(&slots[i].layout, &self.pipeline_layouts[i])
		}
		if !same {
			support.destroy_all(self.pipeline_layouts[:], mln_gfx.vertex_buffer_layout_destroy)
			clear(&self.pipeline_layouts)
			for &slot in slots {
				append(&self.pipeline_layouts, mln_gfx.vertex_buffer_layout_clone(&slot.layout, self.allocator))
			}
			clear(&self.pipelines)
		}
		self.vertex_slots = slots
	}
	for cached in self.pipelines {
		if cached.variant == variant {
			return cached.pipeline, {}, true
		}
	}
	vertex_buffers := make([dynamic]mln_gfx.Vertex_Buffer_Layout, 0, len(self.pipeline_layouts), self.allocator)
	for &layout in self.pipeline_layouts {
		append(&vertex_buffers, mln_gfx.vertex_buffer_layout_clone(&layout, self.allocator))
	}
	key = {
		shader         = shader_id,
		vertex_buffers = vertex_buffers,
		state          = fixed_state(self.mode.kind, variant, &self.color_mode, self.cull_face_mode),
		targets        = variant.targets,
	}
	return {}, key, false
}

// Only triangles have faces. Some backends can cull just one side,
// so discard fully culled triangles before making a pipeline.
@(private = "file")
draw_objects_draws_nothing :: proc(self: ^Draw_Objects, ranges: Maybe(support.Range(int))) -> bool {
	if self.cull_face_mode.enabled &&
	   self.cull_face_mode.side == .Front_And_Back &&
	   mln_gfx.draw_mode_primitive_type(self.mode) == .Triangle {
		return true
	}
	for range in selected(self.ranges[:], ranges) {
		if range.index_count != 0 {
			return false
		}
	}
	return true
}

// Starts compiling, through `gpu`, the pipeline the objects would draw
// with in `pass` for `ranges` (nil for all of them), unless they have it
// (`draw_context_prepare_pipeline`), as a draw of them makes it; a draw of
// them takes what the compile made. Makes their shader. The caller owns the
// job that this may append to `jobs`.
@(private)
draw_objects_prepare_pipeline :: proc(
	self: ^Draw_Objects,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	pass: Pipeline_Pass,
	ranges: Maybe(support.Range(int)),
	jobs: ^[dynamic]mln_gfx.Compile_Job,
) -> mln_gfx.Gpu_Error {
	if draw_objects_draws_nothing(self, ranges) {
		return nil
	}
	shader_id := draw_objects_shader_id(self, gpu, context_) or_return
	variant := Pipeline_Variant {
		depth   = pass.depth,
		stencil = pass.stencil,
		targets = pass.targets,
	}
	_, key, made := draw_objects_pipeline_key(self, shader_id, variant)
	if made {
		return nil
	}
	if id, ok := draw_context_prepare_pipeline(context_, gpu, key, jobs); ok {
		append(&self.pipelines, Draw_Objects_Pipeline{variant, id})
	}
	return nil
}

@(private = "file")
draw_objects_draw_in :: proc(
	self: ^Draw_Objects,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	target: Draw_Target,
	frame: ^Draw_Buffers,
	cursor: ^int,
	depth_mode: mln_gfx.Depth_Mode,
	stencil_mode: mln_gfx.Stencil_Mode,
	at: Draw_At,
) -> mln_gfx.Gpu_Error {
	index_buffer, uploaded := self.index_buffer.?
	if !uploaded {
		// Not an assert that an upload failed: a mesh of no indexes, which a
		// host's layer type may make, uploads nothing without a failure.
		return mln_gfx.Gpu_Error_Invalid("its indexes aren't uploaded")
	}

	if draw_objects_draws_nothing(self, at.ranges) {
		return nil
	}
	shader_id := draw_objects_shader_id(self, gpu, context_) or_return
	mode := self.mode
	depth_mode, stencil_mode := depth_mode, stencil_mode
	variant := Pipeline_Variant {
		depth   = mln_gfx.depth_state_from_depth_mode(&depth_mode),
		stencil = mln_gfx.stencil_state_from_stencil_mode(&stencil_mode),
		targets = target.targets,
	}
	pipeline, key, cached := draw_objects_pipeline_key(self, shader_id, variant)
	if !cached {
		defer mln_gfx.pipeline_key_destroy(&key)
		pipeline = draw_context_pipeline(context_, gpu, &key) or_return
		append(&self.pipelines, Draw_Objects_Pipeline{variant, pipeline})
	}
	ranges := selected(self.ranges[:], at.ranges)
	// After the pipeline, as bindings can cost less after one
	// (`mln_gfx.gpu_create_bindings`).
	bindings := draw_buffers_bindings(frame, gpu, context_, self, shader_id, cursor) or_return
	slots, have_slots := &self.vertex_slots.?
	if !have_slots {
		return mln_gfx.Gpu_Error_Invalid("its vertex slots aren't made")
	}
	drawn, had := &self.geometry.?
	if !had || drawn.index_buffer != index_buffer {
		draw_objects_destroy_geometry(self)
		self.geometry = Draw_Objects_Geometry{index_buffer, make([dynamic]Segment_Geometry, self.allocator)}
		drawn, _ = &self.geometry.?
	}
	geometries := &drawn.segments
	dynamic_ := mln_gfx.Dynamic_State {
		depth_range       = depth_mode.range,
		scissor           = target.scissor,
		stencil_reference = stencil_mode.ref,
		blend_constant    = self.color_mode.blend_color,
		line_width        = mode.size if mln_gfx.draw_mode_primitive_type(mode) == .Line else 1.0,
	}
	draws: u32
	for range in ranges {
		if range.index_count == 0 {
			continue
		}
		start, base_vertex := segment_start(range.base_vertex) or_return
		geometry: mln_gfx.Geometry_Id
		found := false
		for &segment in geometries {
			if segment.start == start {
				geometry = segment.geometry.id
				found = true
				break
			}
		}
		if !found {
			made := segment_geometry(
				gpu,
				context_,
				{
					shader = shader_id,
					slots = slots[:],
					index_buffer = index_buffer,
					index_held = draw_indexes_held(&self.indexes),
				},
				start,
			) or_return
			geometry = made.id
			append(geometries, Segment_Geometry{start, made})
		}
		mln_gfx.gpu_draw(
			gpu,
			&{
				pipeline = pipeline,
				bindings = bindings,
				geometry = geometry,
				first_index = range.first_index,
				index_count = range.index_count,
				base_vertex = base_vertex,
				first_instance = range.first_instance,
				instance_count = range.instance_count,
				global_index = at.global_index,
				dynamic_ = dynamic_,
			},
		) or_return
		draws += 1
	}
	mln_gfx.rendering_stats_count_draws(&context_.device.stats, draws)
	return nil
}

// The vertex attributes, to change, which the next upload binds again.
// The draw drops its geometry where they have values of their own,
// whose buffers a change may drop. Borrowed: valid while the objects are.
@(private)
draw_objects_change_vertex_attributes :: proc(self: ^Draw_Objects) -> ^Vertex_Attribute_Array {
	self.vertex_attributes_changed = true
	self.upload_dirty = true
	if vertex_attribute_array_has_own(&self.vertex_attributes) {
		draw_objects_destroy_geometry(self)
	}
	return &self.vertex_attributes
}

// The attributes the paint values are read into, to change, which the
// next upload binds again: the instance attributes of a draw of
// instances, else the vertex attributes. Borrowed: valid while the objects are.
@(private)
draw_objects_change_paint_attributes :: proc(self: ^Draw_Objects) -> ^Vertex_Attribute_Array {
	attributes, changed := &self.vertex_attributes, &self.vertex_attributes_changed
	if instances, ok := &self.instance_attributes.?; ok {
		attributes, changed = instances, &self.instance_attributes_changed
	}
	changed^ = true
	self.upload_dirty = true
	if vertex_attribute_array_has_own(attributes) {
		draw_objects_destroy_geometry(self)
	}
	return attributes
}

// Makes `vertices` what the shader reads as the storage buffer `id`,
// on a device that binds vertex buffers; nothing with nil. The next
// upload writes them, and the draws after it bind their buffer. Takes
// ownership of `vertices`.
@(private)
draw_objects_read_as_storage :: proc(
	self: ^Draw_Objects,
	id: mln_gfx.Vertices_Binding,
	vertices: Maybe(Vertex_Buffer),
) {
	for i := 0; i < len(self.storage_vertices); {
		if self.storage_vertices[i].binding == id {
			vertex_buffer_destroy(&self.storage_vertices[i].vertices)
			ordered_remove(&self.storage_vertices, i)
		} else {
			i += 1
		}
	}
	// No more than the ids `mln_gfx.vertices_binding_slot` makes.
	assert(vertices == nil || len(self.storage_vertices) < MAX_STORAGE_VERTICES)
	if buffer, ok := vertices.?; ok {
		append(&self.storage_vertices, Draw_Objects_Storage_Vertex{id, buffer, nil})
	}
	self.upload_dirty = true
	self.bindings_epoch += 1
}

when ODIN_TEST {
	// The buffer the draws bind as the storage buffer `id`, of the
	// vertices read there as of the last upload.
	@(private)
	draw_objects_storage_buffer :: proc(
		self: ^Draw_Objects,
		id: mln_gfx.Vertices_Binding,
	) -> (
		buffer: mln_gfx.Buffer_Id,
		ok: bool,
	) {
		for storage in self.storage_vertices {
			if storage.binding == id {
				return storage.uploaded_buffer.?
			}
		}
		return
	}
}

// Whether the draw draws instances.
@(private, require_results)
draw_objects_has_instances :: proc(self: ^Draw_Objects) -> bool {
	return self.instance_attributes != nil
}

// The texture it binds at its program's texture slot `slot`, or nil. Borrowed:
// valid until the slot binds another.
@(private, require_results)
draw_objects_texture :: proc(self: ^Draw_Objects, slot: mln_gfx.Texture_Slot) -> ^Texture {
	texture, ok := &self.textures[slot].?
	return texture if ok else nil
}

// Whether it binds `texture`.
@(private, require_results)
draw_objects_use_texture :: proc(self: ^Draw_Objects, texture: ^Texture) -> bool {
	for &slot in self.textures {
		if bound, ok := &slot.?; ok && store_shared_equal(bound, texture) {
			return true
		}
	}
	return false
}

// Makes `texture`, nil for none, the one it binds at its program's texture slot
// `slot`. The objects keep a handle of their own to it.
@(private)
draw_objects_set_texture :: proc(self: ^Draw_Objects, slot: mln_gfx.Texture_Slot, texture: ^Texture) {
	bound := draw_objects_texture(self, slot)
	same := texture == nil if bound == nil else texture != nil && store_shared_equal(bound, texture)
	if !same {
		replaced := self.textures[slot]
		self.textures[slot] = store_shared_clone(texture) if texture != nil else nil
		maybe_texture_destroy(&replaced)
		self.has_textures = textures_any(&self.textures)
		self.upload_dirty = true
		self.bindings_epoch += 1
	}
}

// Samples the texture at its program's texture slot `slot` with
// `state`, or with the texture's own state with nil.
@(private)
draw_objects_set_sampler :: proc(
	self: ^Draw_Objects,
	slot: mln_gfx.Texture_Slot,
	state: Maybe(mln_gfx.Sampler_State),
) {
	if self.samplers[slot] != state {
		self.samplers[slot] = state
		self.bindings_epoch += 1
	}
}

// Replaces the indexes and the ranges drawn of them. Takes ownership of both.
@(private)
draw_objects_replace_indexes :: proc(self: ^Draw_Objects, indexes: Draw_Indexes, ranges: [dynamic]Draw_Range) {
	if _, own := self.indexes.(Indexes); own {
		draw_objects_destroy_geometry(self)
	}
	draw_indexes_destroy(&self.indexes)
	self.indexes = indexes
	delete(self.ranges)
	self.ranges = ranges
	self.index_buffer = nil
	self.upload_dirty = true
}

// Culls faces as `cull_face_mode` says from the next draw on.
@(private)
draw_objects_set_cull_face_mode :: proc(self: ^Draw_Objects, cull_face_mode: mln_gfx.Cull_Face_Mode) {
	if self.cull_face_mode != cull_face_mode {
		self.cull_face_mode = cull_face_mode
		// The pipelines bake the culling in.
		clear(&self.pipelines)
	}
}

@(private)
draw_objects_reads_destination_alpha :: proc(self: ^Draw_Objects) -> bool {
	blend := self.color_mode.blend_function
	#partial switch mln_gfx.blend_function_src_factor(blend) {
	case .Dst_Alpha, .One_Minus_Dst_Alpha, .Src_Alpha_Saturate:
		return true
	}
	#partial switch mln_gfx.blend_function_dst_factor(blend) {
	case .Dst_Alpha, .One_Minus_Dst_Alpha:
		return true
	}
	return false
}

// Blends as `color_mode` says from the next draw on.
@(private)
draw_objects_set_color_mode :: proc(self: ^Draw_Objects, color_mode: mln_gfx.Color_Mode) {
	if self.color_mode != color_mode {
		self.color_mode = color_mode
		// The pipelines bake the blending in.
		clear(&self.pipelines)
	}
}

// Toggles `define` on the mesh's shader key, keeping the same program and
// attributes. Invalidates cached pipelines, geometry, and bindings only
// when the define's presence changes.
@(private)
draw_objects_set_shader_define :: proc(self: ^Draw_Objects, define: mln_gfx.Define, enabled: bool) {
	if !mln_gfx.shader_key_set_define(&self.shader, define, enabled) {
		return
	}
	self.shader_id = nil
	clear(&self.pipelines)
	draw_objects_destroy_geometry(self)
	self.upload_dirty = true
	self.bindings_epoch += 1
}

// What a mesh is made of (`resources_mesh`): `vertex_count` vertices
// that its `vertices` bindings read, the attributes of each instance that
// its `instances` bindings read, for a draw of instances, and the
// primitives of `mode` that its `ranges` draw of `indexes`, drawn with
// `shader` in `color_mode` and `cull_face_mode`, binding `textures`. An
// attribute the shader reads that no binding has reads its default value.
//
// Free one that no mesh is made of with `mesh_desc_destroy`.
Mesh_Desc :: struct {
	shader:         mln_gfx.Shader_Key, // Owned.
	color_mode:     mln_gfx.Color_Mode,
	cull_face_mode: mln_gfx.Cull_Face_Mode,
	mode:           mln_gfx.Draw_Mode,
	vertices:       [dynamic]Vertex_Binding, // Owned.
	vertex_count:   int,
	instances:      Maybe([dynamic]Vertex_Binding), // Owned.
	indexes:        Index_Buffer, // Owned.
	ranges:         [dynamic]Draw_Range, // Owned.
	textures:       Textures, // Owned.
}

// A description of another mesh of the same buffers and textures, whose lists
// come from `allocator`. Free it with `mesh_desc_destroy`.
@(require_results)
mesh_desc_clone :: proc(self: ^Mesh_Desc, allocator := context.allocator) -> Mesh_Desc {
	bindings :: proc(list: []Vertex_Binding, allocator: runtime.Allocator) -> [dynamic]Vertex_Binding {
		clones := make([dynamic]Vertex_Binding, 0, len(list), allocator)
		for &binding in list {
			append(&clones, vertex_binding_clone(&binding, allocator))
		}
		return clones
	}
	clone := self^
	clone.shader = mln_gfx.shader_key_clone(&self.shader)
	clone.vertices = bindings(self.vertices[:], allocator)
	if instances, ok := self.instances.?; ok {
		clone.instances = bindings(instances[:], allocator)
	}
	clone.indexes = store_shared_clone(&self.indexes)
	clone.ranges = make([dynamic]Draw_Range, len(self.ranges), allocator)
	copy(clone.ranges[:], self.ranges[:])
	for &slot, i in self.textures {
		if texture, ok := &slot.?; ok {
			clone.textures[i] = store_shared_clone(texture)
		}
	}
	return clone
}

mesh_desc_destroy :: proc(self: ^Mesh_Desc) {
	mln_gfx.shader_key_destroy(&self.shader)
	support.destroy_list(&self.vertices, vertex_binding_destroy)
	if instances, ok := &self.instances.?; ok {
		support.destroy_all(instances[:], vertex_binding_destroy)
		delete(instances^)
	}
	store_shared_destroy(&self.indexes)
	delete(self.ranges)
	textures_destroy(&self.textures)
	self^ = {}
}

// A handle of a mesh, the GPU objects of what a draw draws
// (`Draw_Objects`), which the context's store keeps while a clone of the
// handle lasts (`draw_context_mesh`). A layer keeps its meshes' handles, in
// its tile values or its own state, and the draws it pushes name them
// (`group_push`), so that the engine uploads and draws them after the
// layer made its draws. Clones of a handle are the same mesh. A mesh
// changes through the `Resources` that the procs here take.
//
// Clone it with `objects_mesh_clone` and free each clone with
// `objects_mesh_destroy`.
Objects_Mesh :: struct {
	key:     Store_Shared(Store_Mesh_Key), // Owned.
	id:      Simple_Identity,
	program: ^mln_gfx.Program, // Borrowed: static.
}

// Another handle of the same mesh; free it with `objects_mesh_destroy`.
@(require_results)
objects_mesh_clone :: proc(self: ^Objects_Mesh) -> Objects_Mesh {
	return {key = store_shared_clone(&self.key), id = self.id, program = self.program}
}

objects_mesh_destroy :: proc(self: ^Objects_Mesh) {
	store_shared_destroy(&self.key)
	self^ = {}
}

// The mesh that `desc` describes, in `context_`'s store. Takes ownership of
// `desc`; free the handle with `objects_mesh_destroy`.
@(private, require_results)
objects_mesh_of :: proc(context_: ^Draw_Context, desc: Mesh_Desc) -> Objects_Mesh {
	desc := desc
	geometry := Draw_Geometry {
		vertices     = attributes_of(desc.vertices[:], context_.allocator),
		vertex_count = desc.vertex_count,
		mode         = desc.mode,
		indexes      = desc.indexes,
		ranges       = desc.ranges,
	}
	if instances, ok := &desc.instances.?; ok {
		geometry.instances = attributes_of(instances[:], context_.allocator)
	}
	mesh := objects_mesh_make(context_, desc.shader, desc.color_mode, desc.cull_face_mode, geometry, desc.textures)
	// The mesh took over the rest of `desc`: the bindings are left to drop.
	desc.shader, desc.indexes, desc.ranges, desc.textures = {}, {}, {}, {}
	mesh_desc_destroy(&desc)
	return mesh
}

// The mesh of `geometry`, drawn with `shader` in `color_mode` and
// `cull_face_mode`, binding `textures`, in `context_`'s store, whose allocator
// the mesh's memory comes from.
//
// Takes ownership of `shader`, `geometry` and `textures`; free the handle with
// `objects_mesh_destroy`.
@(private, require_results)
objects_mesh_make :: proc(
	context_: ^Draw_Context,
	shader: mln_gfx.Shader_Key,
	color_mode: mln_gfx.Color_Mode,
	cull_face_mode: mln_gfx.Cull_Face_Mode,
	geometry: Draw_Geometry,
	textures: Textures,
) -> Objects_Mesh {
	objects := draw_objects_make(shader, color_mode, cull_face_mode, geometry, textures, context_.allocator)
	id, program := objects.id, draw_objects_program(&objects)
	return {key = draw_context_add_mesh(context_, objects), id = id, program = program}
}

// The place of the mesh among the meshes, by when they were made, as a
// draw's order (`Draw.order`).
@(require_results)
objects_mesh_seq :: proc(self: ^Objects_Mesh) -> i64 {
	return i64(self.id)
}

// See `draw_objects_upload`.
@(private)
objects_mesh_upload :: proc(self: ^Objects_Mesh, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	if objects := draw_context_mesh(context_, self);
	   objects != nil && draw_objects_is_upload_clean(objects, context_.epochs) {
		return
	}
	if objects := draw_context_take_mesh(context_, self); objects != nil {
		draw_objects_upload(objects, gpu, context_)
		draw_context_put_mesh(context_, self, objects)
	}
}

// See `draw_objects_change_vertex_attributes`; nil without the mesh's objects.
@(private)
objects_mesh_change_vertex_attributes :: proc(
	self: ^Objects_Mesh,
	context_: ^Draw_Context,
) -> ^Vertex_Attribute_Array {
	objects := draw_context_mesh(context_, self)
	return draw_objects_change_vertex_attributes(objects) if objects != nil else nil
}

// Makes `bindings` what the mesh reads its vertices from, in place of
// what it read; the next upload binds them.
objects_mesh_set_vertices :: proc(self: ^Objects_Mesh, res: ^Resources, bindings: []^Vertex_Binding) {
	if attrs := objects_mesh_change_vertex_attributes(self, res.context_); attrs != nil {
		replace_attributes(attrs, bindings)
	}
}

// Binds `binding`'s vertex attributes on the mesh without replacing
// unrelated attributes; the next upload binds them.
objects_mesh_bind_vertices :: proc(self: ^Objects_Mesh, res: ^Resources, binding: ^Vertex_Binding) {
	if attrs := objects_mesh_change_vertex_attributes(self, res.context_); attrs != nil {
		vertex_binding_bind(binding, attrs)
	}
}

// Makes `paint`, the vertices of a layer's data-driven paint values
// (`Paint_Attributes`), what
// the mesh reads the attributes of its layout from: of its instances,
// for a draw of instances, else of its vertices. The next upload binds
// them.
objects_mesh_set_paint :: proc(self: ^Objects_Mesh, res: ^Resources, paint: ^Vertex_Binding) {
	if objects := draw_context_mesh(res.context_, self); objects != nil {
		vertex_binding_bind(paint, draw_objects_change_paint_attributes(objects))
	}
}

// See `draw_objects_read_as_storage`. Takes ownership of `vertices`.
objects_mesh_read_as_storage :: proc(
	self: ^Objects_Mesh,
	res: ^Resources,
	id: mln_gfx.Vertices_Binding,
	vertices: Maybe(Vertex_Buffer),
) {
	if objects := draw_context_mesh(res.context_, self); objects != nil {
		draw_objects_read_as_storage(objects, id, vertices)
	} else {
		dropped := vertices
		if buffer, ok := &dropped.?; ok {
			vertex_buffer_destroy(buffer)
		}
	}
}

when ODIN_TEST {
	// See `draw_objects_storage_buffer`.
	@(private, require_results)
	objects_mesh_storage_buffer :: proc(
		self: ^Objects_Mesh,
		context_: ^Draw_Context,
		id: mln_gfx.Vertices_Binding,
	) -> (
		buffer: mln_gfx.Buffer_Id,
		ok: bool,
	) {
		objects := draw_context_mesh(context_, self)
		if objects == nil {
			return
		}
		return draw_objects_storage_buffer(objects, id)
	}
}

// See `draw_objects_has_instances`.
@(require_results)
objects_mesh_has_instances :: proc(self: ^Objects_Mesh, res: ^Resources) -> bool {
	objects := draw_context_mesh(res.context_, self)
	return objects != nil && draw_objects_has_instances(objects)
}

// See `draw_objects_texture`.
@(require_results)
objects_mesh_texture :: proc(self: ^Objects_Mesh, res: ^Resources, slot: mln_gfx.Texture_Slot) -> ^Texture {
	objects := draw_context_mesh(res.context_, self)
	return draw_objects_texture(objects, slot) if objects != nil else nil
}

// See `draw_objects_set_texture`.
objects_mesh_set_texture :: proc(self: ^Objects_Mesh, res: ^Resources, slot: mln_gfx.Texture_Slot, texture: ^Texture) {
	if objects := draw_context_mesh(res.context_, self); objects != nil {
		draw_objects_set_texture(objects, slot, texture)
	}
}

// See `draw_objects_set_sampler`.
objects_mesh_set_sampler :: proc(
	self: ^Objects_Mesh,
	res: ^Resources,
	slot: mln_gfx.Texture_Slot,
	state: Maybe(mln_gfx.Sampler_State),
) {
	if objects := draw_context_mesh(res.context_, self); objects != nil {
		draw_objects_set_sampler(objects, slot, state)
	}
}

// Replaces the mesh's indexes and the ranges drawn of them. Takes ownership of
// both.
objects_mesh_replace_indexes :: proc(
	self: ^Objects_Mesh,
	res: ^Resources,
	indexes: Index_Buffer,
	ranges: [dynamic]Draw_Range,
) {
	if objects := draw_context_mesh(res.context_, self); objects != nil {
		draw_objects_replace_indexes(objects, indexes, ranges)
	} else {
		dropped := indexes
		store_shared_destroy(&dropped)
		delete(ranges)
	}
}

// See `draw_objects_set_cull_face_mode`.
objects_mesh_set_cull_face_mode :: proc(self: ^Objects_Mesh, res: ^Resources, cull_face_mode: mln_gfx.Cull_Face_Mode) {
	if objects := draw_context_mesh(res.context_, self); objects != nil {
		draw_objects_set_cull_face_mode(objects, cull_face_mode)
	}
}

// See `draw_objects_set_color_mode`.
objects_mesh_set_color_mode :: proc(self: ^Objects_Mesh, res: ^Resources, color_mode: mln_gfx.Color_Mode) {
	if objects := draw_context_mesh(res.context_, self); objects != nil {
		draw_objects_set_color_mode(objects, color_mode)
	}
}

// See `draw_objects_set_shader_define`.
objects_mesh_set_shader_define :: proc(self: ^Objects_Mesh, res: ^Resources, define: mln_gfx.Define, enabled: bool) {
	if objects := draw_context_mesh(res.context_, self); objects != nil {
		draw_objects_set_shader_define(objects, define, enabled)
	}
}

// Iterates over the texture slots a program samples.
@(private = "file")
Sampled_Slots_Iter :: struct {
	program: ^mln_gfx.Program, // Borrowed: static.
	// The next slot to look at.
	slot:    mln_gfx.Texture_Slot,
}

// The slots of the textures `program` samples.
@(private = "file", require_results)
sampled_slots :: proc(program: ^mln_gfx.Program) -> Sampled_Slots_Iter {
	return {program = program}
}

@(private = "file")
sampled_slots_next :: proc(it: ^Sampled_Slots_Iter) -> (slot: mln_gfx.Texture_Slot, ok: bool) {
	for int(it.slot) < min(mln_gfx.MAX_TEXTURES, len(it.program.textures)) {
		slot = it.slot
		it.slot += 1
		if !mln_gfx.program_texture_is_unused(&it.program.textures[slot]) {
			return slot, true
		}
	}
	return {}, false
}

// The ranges of `ranges` that `selection` selects, all of them for nil: a
// selection past the ranges selects none of them. Borrowed: valid while
// `ranges` is.
@(private = "file")
selected :: proc(ranges: []Draw_Range, selection: Maybe(support.Range(int))) -> []Draw_Range {
	selection_, ok := selection.?
	if !ok {
		return ranges
	}
	if selection_.start < 0 || selection_.start > selection_.end || selection_.end > len(ranges) {
		return nil
	}
	return ranges[selection_.start:selection_.end]
}

@(private = "file")
fixed_state :: proc(
	primitive: mln_gfx.Draw_Mode_Type,
	variant: Pipeline_Variant,
	color_mode: ^mln_gfx.Color_Mode,
	cull: mln_gfx.Cull_Face_Mode,
) -> mln_gfx.Fixed_State {
	return {
		primitive = primitive,
		cull = cull,
		blend = color_mode.blend_function,
		color_mask = color_mode.mask,
		depth = variant.depth,
		stencil = variant.stencil,
	}
}

// The vertex buffers of a draw's attribute and instance bindings, which
// hold an attribute for each of those the shader reads, in the program's
// order.
// Attributes that read one buffer with one stride from one offset share a
// slot; attributes of a buffer at different vertex offsets (a fill
// extrusion wall's outline vertex and the next one) read it through slots
// of their own, since an attribute's offset must stay within the stride.
//
// Returns memory from `allocator`; free each slot with `vertex_slot_destroy`,
// then the array.
@(private = "file")
vertex_slots :: proc(
	program: ^mln_gfx.Program,
	attributes: ^Attribute_Binding_Array,
	instances: ^Attribute_Binding_Array,
	allocator := context.allocator,
) -> [dynamic]Vertex_Slot {
	slots := make([dynamic]Vertex_Slot, allocator)
	for step in mln_gfx.Vertex_Step {
		bindings: []Maybe(Attribute_Binding)
		count, first: int
		switch step {
		case .Vertex:
			bindings, count, first = attributes[:], len(program.attributes), 0
		case .Instance:
			bindings, count, first = instances[:], len(program.instance_attributes), len(program.attributes)
		}
		attributes_: for &bound, index in bindings[:min(len(bindings), count)] {
			binding_ := (&bound.?) or_continue
			offset := u64(binding_.vertex_offset) * u64(binding_.vertex_stride)
			attribute := mln_gfx.Vertex_Attribute {
				location = u32(first + index),
				format   = binding_.attribute.data_type,
				offset   = binding_.attribute.offset,
			}
			for &slot in slots {
				if slot.buffer == binding_.buffer &&
				   slot.layout.stride == binding_.vertex_stride &&
				   slot.layout.step == step &&
				   slot.offset == offset {
					append(&slot.layout.attributes, attribute)
					continue attributes_
				}
			}
			held: Maybe(Held)
			if shared, ok := &binding_.held.?; ok {
				held = held_clone(shared)
			}
			append(
				&slots,
				Vertex_Slot {
					buffer = binding_.buffer,
					held = held,
					offset = offset,
					layout = {
						stride = binding_.vertex_stride,
						step = step,
						attributes = slice.clone_to_dynamic([]mln_gfx.Vertex_Attribute{attribute}, allocator),
					},
				},
			)
		}
	}
	if len(slots) > MAX_VERTEX_BUFFERS {
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"A program uses more vertex buffers than the limit",
			{"program", support.Str(program.name)},
			{"count", i64(len(slots))},
			{"expected", i64(MAX_VERTEX_BUFFERS)},
		)
		for &slot in slots[MAX_VERTEX_BUFFERS:] {
			vertex_slot_destroy(&slot)
		}
		resize(&slots, MAX_VERTEX_BUFFERS)
	}
	return slots
}
