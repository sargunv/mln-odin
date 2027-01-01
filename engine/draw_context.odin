package mln_engine

import "base:runtime"
import "core:fmt"
import "core:strings"

import mln_gfx "mln:gfx"
import "mln:support"
import mln_wire "mln:wire"

// What the renderer keeps over its backend's `Gpu`: its caps, the caches
// its draws share, among them the keys of the programs' variants, the
// stores of the textures, indexes and vertices they share, the buffers
// every draw binds, and the device that makes its
// buffers and textures, with the rendering stats and the queue of what it
// dropped. The renderer owns it, and lends it
// to a frame's encode, which changes it through a pointer. The context holds
// no `Gpu`: each call that makes, writes or destroys a resource takes the
// one the renderer was made for.

// How often what draws share changed, so that a mesh whose upload is done
// (`draw_objects_is_upload_clean`) looks for no more to write until it does.
@(private)
Upload_Epochs :: struct {
	// Raised when dynamic vertices or indexes get new data, when a submission that
	// failed makes them write all of it again, and with `static_`.
	dynamic_: u64,
	// Raised when vertices that aren't dynamic get new data, and when a texture
	// gets an image or texels to upload.
	static_:  u64,
	// Raised when what a draw binds of a texture that is there changes, the
	// backend's texture or the sampler, and when it gets an image: until then a
	// mesh's bindings (`Draw_Buffers`) have the textures that it samples.
	textures: u64,
}

@(private)
upload_epochs_raise_dynamic :: proc(self: ^Upload_Epochs) {
	self.dynamic_ += 1
}

@(private)
upload_epochs_raise_static :: proc(self: ^Upload_Epochs) {
	self.static_ += 1
	self.dynamic_ += 1
}

@(private)
upload_epochs_raise_textures :: proc(self: ^Upload_Epochs) {
	self.textures += 1
}

// What the renderer draws with: its device, and the stores of the
// textures, vertices, indexes, meshes and targets that draws share, which
// the GPU objects of each are made from and released with.
//
// Make it with `draw_context_make`; tear it down with
// `draw_context_tear_down`, then free it with `draw_context_destroy`.
@(private)
Draw_Context :: struct {
	style_textures:         map[string]Sample, // Owned, with its keys.
	device:                 Resources_Device, // Owned.
	caps:                   mln_gfx.Caps,
	epochs:                 Upload_Epochs,
	global_uniform_buffers: Uniform_Buffer_Array, // Owned.
	// The sampler of each state a texture is sampled with.
	samplers:               map[mln_gfx.Sampler_State]mln_gfx.Sampler_Id, // Owned.
	// The shader of each key a draw used.
	shaders:                Keyed(mln_gfx.Shader_Key, mln_gfx.Shader_Id), // Owned.
	// The keys whose compiles `draw_context_prepare_shaders`
	// started, until `draw_context_release_shaders`.
	prepared:               Keyed(mln_gfx.Shader_Key, struct {}), // Owned.
	// Why the shader of each key that the backend refused to build failed,
	// until `draw_context_forget_failed_builds`.
	failed_shaders:         Keyed(mln_gfx.Shader_Key, mln_gfx.Gpu_Error), // Owned.
	// The pipeline of each key a draw used.
	pipelines:              Keyed(mln_gfx.Pipeline_Key, mln_gfx.Pipeline_Id), // Owned.
	// The keys whose compiles `draw_context_prepare_pipeline`
	// started, until `draw_context_release_shaders`.
	prepared_pipelines:     Keyed(mln_gfx.Pipeline_Key, struct {}), // Owned.
	// Why the pipeline of each key that the backend refused to build
	// failed, until `draw_context_forget_failed_builds`.
	failed_pipelines:       Keyed(mln_gfx.Pipeline_Key, mln_gfx.Gpu_Error), // Owned.
	// The buffers of default attribute values, one per format, with the
	// vertex count each covers.
	default_vertex_buffers: map[mln_gfx.Attribute_Data_Type]Draw_Context_Default_Vertex_Buffer, // Owned.
	// The renderer's textures, which their owners and the draws that bind
	// them hold as `Texture`s.
	textures:               Store(Texture_Key, Texture2_D), // Owned.
	// The indexes that draws share, which they hold as `Index_Buffer`.
	indexes:                Store(Indexes_Key, Indexes), // Owned.
	// `draw_context_quad_indexes`, while a draw holds them.
	quad_indexes:           Weak_Shared(Indexes_Key), // Weak.
	// The meshes, which their layers and the draws of them hold as
	// `Objects_Mesh`es; nil while one draws or uploads.
	meshes:                 Store(Store_Mesh_Key, ^Draw_Objects), // Owned.
	// The layers' render targets, which they hold as `Target`s.
	targets:                Store(Target_Key, Target_Objects), // Owned.
	// The targets whose draws the frame wrote, until it ends
	// (`draw_context_end_targets`).
	frame_targets:          [dynamic]Target, // Owned.
	// The vertices that draws share, which they hold as `Vertex_Buffer`.
	vertices:               Vertex_Store, // Owned.
	// What a `draw_context_destroy_released` takes from the
	// queue, and what it destroys, kept for their storage.
	releases:               [dynamic]Draw_Release, // Owned.
	doomed:                 [dynamic]mln_gfx.Resource_Id, // Owned.
	// Whether `draw_context_tear_down` destroyed what the context
	// made.
	torn_down:              bool,
	// The work that waits for the GPU, which `Lent` gives layers a handle to.
	after_gpu:              After_Gpu_Queue, // Owned.
	allocator:              runtime.Allocator,
}

// How many vertices the buffer covers, and the buffer.
@(private = "file")
Draw_Context_Default_Vertex_Buffer :: struct {
	vertex_count: int,
	buffer:       ^Buffer, // Strong.
}

// A map by `mln_gfx.Shader_Key` or `mln_gfx.Pipeline_Key`, which the built-in
// map can't compare: the entries by the hash of their keys, those of one hash
// linked. A set of keys has values of type `struct{}`.
@(private = "file")
Keyed :: struct($K, $V: typeid) {
	entries:   map[u64]^Keyed_Entry(K, V), // Owned.
	// Frees a value the map drops, which is from `allocator`; nil when `V` owns
	// nothing.
	destroy_v: proc(value: ^V, allocator: runtime.Allocator),
	allocator: runtime.Allocator,
}

// An entry of a `Keyed`.
@(private = "file")
Keyed_Entry :: struct($K, $V: typeid) {
	key:   K, // Owned.
	value: V, // Owned.
	next:  ^Keyed_Entry(K, V), // Owned. The next entry of the same hash.
}

// An empty map. `destroy_v` (nil when `V` owns nothing) frees a value the map
// drops. Returns memory from `allocator`; free with `keyed_destroy`.
@(private = "file", require_results)
keyed_make :: proc(
	$K, $V: typeid,
	destroy_v: proc(value: ^V, allocator: runtime.Allocator),
	allocator := context.allocator,
) -> Keyed(K, V) {
	return {entries = make(map[u64]^Keyed_Entry(K, V), allocator), destroy_v = destroy_v, allocator = allocator}
}

// The hash that `Keyed` files `key` by.
@(private = "file", require_results)
keyed_hash :: proc(key: ^$K) -> u64 {
	h := support.hasher_make()
	when K == mln_gfx.Shader_Key {
		mln_gfx.shader_key_hash(key, &h)
	} else {
		#assert(K == mln_gfx.Pipeline_Key)
		mln_gfx.pipeline_key_hash(key, &h)
	}
	return support.hasher_finish(&h)
}

@(private = "file", require_results)
keyed_equal :: proc(a, b: ^$K) -> bool {
	when K == mln_gfx.Shader_Key {
		return mln_gfx.shader_key_equal(a, b)
	} else {
		#assert(K == mln_gfx.Pipeline_Key)
		return mln_gfx.pipeline_key_equal(a, b)
	}
}

// The value of `key`, or nil. Borrowed: valid until the map drops it.
@(private = "file", require_results)
keyed_get :: proc(self: ^Keyed($K, $V), key: ^K) -> ^V {
	for entry := self.entries[keyed_hash(key)]; entry != nil; entry = entry.next {
		if keyed_equal(&entry.key, key) {
			return &entry.value
		}
	}
	return nil
}

// Keeps `value` for `key`, in place of the value it had. Takes ownership of
// both.
@(private = "file")
keyed_insert :: proc(self: ^Keyed($K, $V), key: K, value: V) {
	key := key
	if held := keyed_get(self, &key); held != nil {
		if self.destroy_v != nil {
			self.destroy_v(held, self.allocator)
		}
		held^ = value
		keyed_key_destroy(&key)
		return
	}
	hash := keyed_hash(&key)
	self.entries[hash] = new_clone(
		Keyed_Entry(K, V){key = key, value = value, next = self.entries[hash]},
		self.allocator,
	)
}

// Drops the entry of `key`. Whether the map had one.
@(private = "file")
keyed_remove :: proc(self: ^Keyed($K, $V), key: ^K) -> bool {
	hash := keyed_hash(key)
	previous: ^Keyed_Entry(K, V)
	for entry := self.entries[hash]; entry != nil; entry = entry.next {
		if !keyed_equal(&entry.key, key) {
			previous = entry
			continue
		}
		if previous != nil {
			previous.next = entry.next
		} else if entry.next != nil {
			self.entries[hash] = entry.next
		} else {
			delete_key(&self.entries, hash)
		}
		keyed_entry_destroy(self, entry)
		return true
	}
	return false
}

// Drops every entry.
@(private = "file")
keyed_clear :: proc(self: ^Keyed($K, $V)) {
	for _, first in self.entries {
		for entry := first; entry != nil; {
			next := entry.next
			keyed_entry_destroy(self, entry)
			entry = next
		}
	}
	clear(&self.entries)
}

@(private = "file")
keyed_destroy :: proc(self: ^Keyed($K, $V)) {
	keyed_clear(self)
	delete(self.entries)
	self^ = {}
}

@(private = "file")
keyed_key_destroy :: proc(key: ^$K) {
	when K == mln_gfx.Shader_Key {
		mln_gfx.shader_key_destroy(key)
	} else {
		#assert(K == mln_gfx.Pipeline_Key)
		mln_gfx.pipeline_key_destroy(key)
	}
}

// Drops the key and the value of `entry`, which no entry links to, and frees
// it.
@(private = "file")
keyed_entry_destroy :: proc(self: ^Keyed($K, $V), entry: ^Keyed_Entry(K, V)) {
	keyed_key_destroy(&entry.key)
	if self.destroy_v != nil {
		self.destroy_v(&entry.value, self.allocator)
	}
	free(entry, self.allocator)
}

// Destroys the objects and frees their box, which is from `allocator`. Nil is
// allowed.
@(private = "file")
objects_box_destroy :: proc(objects: ^Draw_Objects, allocator: runtime.Allocator) {
	if objects == nil {
		return
	}
	draw_objects_destroy(objects)
	free(objects, allocator)
}

// Gives up each buffer, and empties the map.
@(private = "file")
default_vertex_buffers_clear :: proc(self: ^Draw_Context) {
	for _, cached in self.default_vertex_buffers {
		support.arc_release(cached.buffer)
	}
	clear(&self.default_vertex_buffers)
}

// The renderer's state over a `Gpu` of `caps`. Returns memory from
// `allocator`; free with `draw_context_destroy`.
@(private, require_results)
draw_context_make :: proc(caps: mln_gfx.Caps, allocator := context.allocator) -> Draw_Context {
	return {
		style_textures = make(map[string]Sample, allocator),
		device = resources_device_default(allocator),
		caps = caps,
		global_uniform_buffers = uniform_buffer_array_make(allocator),
		samplers = make(map[mln_gfx.Sampler_State]mln_gfx.Sampler_Id, allocator),
		shaders = keyed_make(mln_gfx.Shader_Key, mln_gfx.Shader_Id, nil, allocator),
		prepared = keyed_make(mln_gfx.Shader_Key, struct {}, nil, allocator),
		failed_shaders = keyed_make(mln_gfx.Shader_Key, mln_gfx.Gpu_Error, mln_gfx.gpu_error_destroy, allocator),
		pipelines = keyed_make(mln_gfx.Pipeline_Key, mln_gfx.Pipeline_Id, nil, allocator),
		prepared_pipelines = keyed_make(mln_gfx.Pipeline_Key, struct {}, nil, allocator),
		failed_pipelines = keyed_make(mln_gfx.Pipeline_Key, mln_gfx.Gpu_Error, mln_gfx.gpu_error_destroy, allocator),
		default_vertex_buffers = make(map[mln_gfx.Attribute_Data_Type]Draw_Context_Default_Vertex_Buffer, allocator),
		textures = store_default(Texture_Key, Texture2_D, texture2_d_destroy, allocator),
		indexes = store_default(Indexes_Key, Indexes, indexes_destroy, allocator),
		meshes = store_default(Store_Mesh_Key, ^Draw_Objects, proc(objects: ^^Draw_Objects) {
				objects_box_destroy(objects^, context.allocator)
			}, allocator),
		targets = store_default(Target_Key, Target_Objects, nil, allocator),
		frame_targets = make([dynamic]Target, allocator),
		vertices = vertex_store_default(allocator),
		releases = make([dynamic]Draw_Release, allocator),
		doomed = make([dynamic]mln_gfx.Resource_Id, allocator),
		after_gpu = after_gpu_queue_make(allocator),
		allocator = allocator,
	}
}

// The channel type of a render target's color texture, which draws
// draw into and then sample, for one asked for of `kind`: unsigned
// bytes for half floats where the `Gpu` can't draw into them.
@(private)
draw_context_render_target_type :: proc(
	self: ^Draw_Context,
	kind: mln_gfx.Texture_Channel_Data_Type,
) -> mln_gfx.Texture_Channel_Data_Type {
	if kind == .Half_Float && !self.caps.half_float_render_targets {
		return .Unsigned_Byte
	}
	return kind
}

// Bindings or geometry `id` of the context's `Gpu`, made of `held`, whose
// ownership it takes, which the context destroys once the returned value
// drops, before what they were made of.
@(private)
draw_context_own :: proc(self: ^Draw_Context, id: $T, held: [dynamic]Held) -> Owned(T) {
	return owned_make(id, held, self.device.queue)
}

// Logs `message`, why something of the frame being encoded failed on
// the GPU, and keeps a copy as the frame's failure unless one came first
// (`resources_device_fail`).
@(private)
draw_context_fail :: proc(self: ^Draw_Context, message: string) {
	resources_device_fail(&self.device, message)
}

// Destroys the resources the renderer dropped, first taking the store
// entries whose last handles dropped out of their stores, and the
// buffers and textures out of the rendering stats. Bindings and
// geometry go before the buffers and textures they were made of. What
// dropped keeps its GPU memory until then. Not while a pass is open on
// `gpu`.
@(private)
draw_context_destroy_released :: proc(self: ^Draw_Context, gpu: ^mln_gfx.Gpu) {
	device := &self.device
	for {
		release_queue_take_into(device.queue, &self.releases)
		if len(self.releases) == 0 {
			break
		}
		for release in self.releases {
			switch released in release {
			case mln_gfx.Resource_Id:
				append(&self.doomed, released)
			case Store_Key:
				switch key in released {
				case Texture_Key:
					texture, _ := store_remove(&self.textures, key)
					texture2_d_destroy(&texture)
				case Indexes_Key:
					indexes, _ := store_remove(&self.indexes, key)
					indexes_destroy(&indexes)
				case Vertices_Key:
					vertices, _ := vertex_store_remove(&self.vertices, key)
					vertices_destroy(&vertices)
				case Store_Mesh_Key:
					objects, _ := store_remove(&self.meshes, key)
					objects_box_destroy(objects, self.allocator)
				case Target_Key:
					_, _ = store_remove(&self.targets, key)
				}
			case Draw_Release_Buffer:
				count(&device.stats, released.usage, released.size, -1)
				append(&self.doomed, released.buffer)
			case Draw_Release_Texture:
				device.stats.num_active_textures -= 1
				device.stats.mem_textures = max(device.stats.mem_textures - released.size, 0)
				append(&self.doomed, released.texture)
			}
		}
		clear(&self.releases)
	}
	if len(self.doomed) == 0 {
		return
	}
	support.sort_unstable_by_key(self.doomed[:], destroy_order)
	for resource in self.doomed {
		if err := mln_gfx.gpu_destroy(gpu, resource); err != nil {
			resource_text := strings.builder_make(context.temp_allocator)
			mln_gfx.resource_id_debug_format(&resource_text, resource)
			error_text := gpu_error_text(err)
			support.log_event(
				.Error,
				LOG_TARGET_RENDER,
				"Destroying a GPU resource failed",
				{"resource", strings.to_string(resource_text)},
				{"error", error_text},
			)
			fmt.assertf(false, "destroying %s failed: %s", strings.to_string(resource_text), error_text)
		}
	}
	clear(&self.doomed)
}

// Keeps `indexes`, whose ownership it takes, for the draws that share them,
// while a clone of the returned handle lasts.
@(private)
draw_context_add_indexes :: proc(self: ^Draw_Context, indexes: Indexes) -> Index_Buffer {
	return store_add(&self.indexes, indexes, self.device.queue)
}

// Keeps `objects`, whose ownership it takes and whose `handle` it sets to their
// entry's, while a clone of the returned handle lasts.
@(private)
draw_context_add_mesh :: proc(self: ^Draw_Context, objects: Draw_Objects) -> Store_Shared(Store_Mesh_Key) {
	key := store_add(&self.meshes, nil, self.device.queue)
	objects := objects
	objects.handle = store_shared_downgrade(&key)
	if slot := store_get(&self.meshes, &key); slot != nil {
		slot^ = new_clone(objects, self.allocator)
	} else {
		draw_objects_destroy(&objects)
	}
	return key
}

// The objects of `mesh`, or nil. Borrowed: valid until the mesh goes or its
// objects are taken out.
@(private, require_results)
draw_context_mesh :: proc(self: ^Draw_Context, mesh: ^Objects_Mesh) -> ^Draw_Objects {
	slot := store_get(&self.meshes, &mesh.key)
	return slot^ if slot != nil else nil
}

// Takes out the objects of `mesh`, to draw or upload them with the
// context, until `draw_context_put_mesh` puts them back; nil without them.
// The caller owns them.
@(private)
draw_context_take_mesh :: proc(self: ^Draw_Context, mesh: ^Objects_Mesh) -> ^Draw_Objects {
	slot := store_get(&self.meshes, &mesh.key)
	if slot == nil {
		return nil
	}
	objects := slot^
	slot^ = nil
	return objects
}

// Puts back the objects of `mesh` that `draw_context_take_mesh`
// took out. Takes ownership of `objects`.
@(private)
draw_context_put_mesh :: proc(self: ^Draw_Context, mesh: ^Objects_Mesh, objects: ^Draw_Objects) {
	slot := store_get(&self.meshes, &mesh.key)
	if slot == nil {
		objects_box_destroy(objects, self.allocator)
		return
	}
	replaced := slot^
	slot^ = objects
	objects_box_destroy(replaced, self.allocator)
}

// Keeps `objects` of a render target, while a clone of the returned
// handle lasts.
@(private)
draw_context_add_target :: proc(self: ^Draw_Context, objects: Target_Objects) -> Store_Shared(Target_Key) {
	return store_add(&self.targets, objects, self.device.queue)
}

// What the context keeps of `target`, or nil. Borrowed: valid until the
// target goes.
@(private)
draw_context_target :: proc(self: ^Draw_Context, target: ^Target) -> ^Target_Objects {
	return store_get(&self.targets, &target.key)
}

// Records that the frame wrote the draws into `target`, which holds
// what they draw from now on, unless the frame doesn't draw them
// (`draw_context_end_targets`).
@(private)
draw_context_declare_target :: proc(self: ^Draw_Context, target: ^Target) {
	if objects := store_get(&self.targets, &target.key); objects != nil {
		target_objects_declare(objects)
		append(&self.frame_targets, target_clone(target))
	}
}

// Ends the frame's draws into the targets it wrote them for: a target
// that the frame drew holds what it drew if `submitted`, the frame's
// work reached the GPU, and one that it didn't draw holds nothing.
@(private)
draw_context_end_targets :: proc(self: ^Draw_Context, submitted: bool) {
	for &target in self.frame_targets {
		if objects := store_get(&self.targets, &target.key); objects != nil {
			target_objects_end(objects, submitted)
		}
		target_destroy(&target)
	}
	clear(&self.frame_targets)
}

// The indexes of as many quads as 16-bit indexes reach, four vertices
// apart, two triangles each, which the draws that draw such quads
// share: they stay in the store while a draw holds them.
@(private)
draw_context_quad_indexes :: proc(self: ^Draw_Context) -> Index_Buffer {
	indexes, held := weak_shared_upgrade(&self.quad_indexes)
	if !held {
		indexes = draw_context_add_indexes(self, indexes_make(render_static_data_quads_indices(self.allocator)))
	}
	replaced := self.quad_indexes
	self.quad_indexes = store_shared_downgrade(&indexes)
	weak_shared_destroy(&replaced)
	return indexes
}

// The indexes of `handle`, or nil. Borrowed: valid until they go.
@(private)
draw_context_indexes :: proc(self: ^Draw_Context, handle: ^Index_Buffer) -> ^Indexes {
	return store_get(&self.indexes, handle)
}

// Replaces the dynamic indexes of `handle` with a copy of `data`, which the
// next upload writes over their buffer. Returns false, leaving them be, where
// they are static or the buffer has no room for as many.
@(private, require_results)
draw_context_update_indexes :: proc(self: ^Draw_Context, handle: ^Index_Buffer, data: []u16) -> bool {
	indexes := store_get(&self.indexes, handle)
	if indexes == nil || !indexes_update(indexes, data) {
		return false
	}
	if indexes_needs_upload(indexes) {
		upload_epochs_raise_dynamic(&self.epochs)
	}
	return true
}

// Writes the indexes of `handle` to a buffer, unless they have one that holds
// them.
@(private)
draw_context_upload_indexes :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	handle: ^Index_Buffer,
) -> mln_gfx.Gpu_Error {
	indexes := store_get(&self.indexes, handle)
	if indexes == nil {
		return mln_gfx.Gpu_Error_Unknown_Id("indexes")
	}
	return indexes_upload(indexes, gpu, &self.device)
}

// Keeps `vertices`, whose ownership it takes, for the draws that share them,
// while a clone of the returned handle lasts. `V` is plain data without
// padding.
@(private)
draw_context_add_vertices :: proc(self: ^Draw_Context, vertices: [dynamic]$V) -> Vertex_Buffer {
	return vertex_store_add(&self.vertices, vertices, self.device.queue)
}

// Keeps the vertices of `vertex_size` bytes each in the JavaScript array `bytes_`,
// whose ownership it takes, as `draw_context_add_vertices` does.
@(private)
draw_context_add_host_vertices :: proc(
	self: ^Draw_Context,
	bytes_: mln_wire.Host_Bytes,
	vertex_size: int,
) -> Vertex_Buffer {
	return vertex_store_add_host(&self.vertices, bytes_, vertex_size, self.device.queue)
}

// Keeps a copy of `vertices`, as `draw_context_add_vertices`
// does, as dynamic vertices, which the holder of the returned handle
// updates (`draw_context_update_vertices`), and whose
// storage stays across uploads for the next update to fill.
@(private)
draw_context_add_dynamic_vertices :: proc(self: ^Draw_Context, vertices: []$V) -> Vertex_Buffer {
	return vertex_store_add_dynamic(&self.vertices, vertices, self.device.queue)
}

// The vertices of `shared`, or nil. Borrowed: valid until they go.
@(private, require_results)
draw_context_vertices :: proc(self: ^Draw_Context, shared: ^Vertex_Buffer) -> ^Vertices {
	return vertex_store_get(&self.vertices, shared)
}

when ODIN_TEST {
	// Whether the store has the vertices `key`.
	@(private)
	draw_context_has_vertices :: proc(self: ^Draw_Context, key: Vertices_Key) -> bool {
		return vertex_store_contains(&self.vertices, key)
	}
}

// Replaces the vertices of `buffer` with a copy of `data`, as many,
// which the next upload writes over their buffer's. Returns false,
// leaving them be, for another number of vertices.
@(private)
draw_context_update_vertices :: proc(self: ^Draw_Context, buffer: ^Vertex_Buffer, data: []$V) -> bool {
	vertices := vertex_store_get(&self.vertices, buffer)
	if vertices == nil {
		return false
	}
	// Those that take new bytes may no longer be dynamic.
	was_dynamic := vertices_is_dynamic(vertices)
	if !vertex_store_update(&self.vertices, buffer, data) {
		return false
	}
	if !vertices_needs_upload(vertices) {
		return true
	}
	if was_dynamic {
		upload_epochs_raise_dynamic(&self.epochs)
	} else {
		upload_epochs_raise_static(&self.epochs)
	}
	return true
}

// Makes the next uploads of dynamic vertices and indexes write all of them, after
// a submission that failed, as `vertex_store_write_dynamic_again` says.
@(private)
draw_context_write_dynamic_vertices_again :: proc(self: ^Draw_Context) {
	vertex_store_write_dynamic_again(&self.vertices)
	it := store_values(&self.indexes)
	for indexes in store_values_next(&it) {
		indexes_write_all_again(indexes)
	}
	resources_device_invalidate_uniform_writes(&self.device)
	upload_epochs_raise_dynamic(&self.epochs)
}

// The buffer of the vertices of `shared`, made of them by their first upload
// and written over after an update, as `vertices_upload` says; `ok` is false
// where there are none.
@(private)
draw_context_upload_vertices :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	shared: ^Vertex_Buffer,
) -> (
	buffer: mln_gfx.Buffer_Id,
	ok: bool,
	err: mln_gfx.Gpu_Error,
) {
	return vertex_store_upload(&self.vertices, gpu, &self.device, shared)
}

// Keeps `texture` while a clone of the returned handle lasts. Its first upload
// or `draw_context_create_texture` makes the backend's texture. Takes ownership
// of `texture`.
@(private, require_results)
draw_context_add_texture :: proc(self: ^Draw_Context, texture: Texture2_D) -> Texture {
	return store_add(&self.textures, texture, self.device.queue)
}

// The texture of `handle`, or nil. Borrowed: valid until it goes.
@(private, require_results)
draw_context_texture :: proc(self: ^Draw_Context, handle: ^Texture) -> ^Texture2_D {
	return store_get(&self.textures, handle)
}

// Makes `image` what the texture of `handle` holds, which the next draw that binds
// it uploads. Takes ownership of `image`.
@(private)
draw_context_set_texture_image :: proc(self: ^Draw_Context, handle: ^Texture, image: Texture_Image) {
	image := image
	texture := draw_context_texture(self, handle)
	if texture == nil {
		texture_image_destroy(&image)
		return
	}
	texture2_d_set_image(texture, image)
	upload_epochs_raise_static(&self.epochs)
	upload_epochs_raise_textures(&self.epochs)
}

// Sets the size that the texture of `handle` is made with. One made with
// another size goes.
@(private)
draw_context_set_texture_size :: proc(self: ^Draw_Context, handle: ^Texture, size: mln_gfx.Size) {
	if texture := draw_context_texture(self, handle); texture != nil && texture.size != size {
		texture2_d_set_size(texture, size)
		upload_epochs_raise_textures(&self.epochs)
	}
}

// Sets the format that the texture of `handle` is made with. One made with
// another format goes.
@(private)
draw_context_set_texture_format :: proc(self: ^Draw_Context, handle: ^Texture, format: mln_gfx.Texture_Format) {
	if texture := draw_context_texture(self, handle); texture != nil && texture.format != format {
		texture2_d_set_format(texture, format)
		upload_epochs_raise_textures(&self.epochs)
	}
}

// Sets how shaders sample the texture of `handle`, with an anisotropy of at
// least 1.
@(private)
draw_context_set_texture_sampler :: proc(self: ^Draw_Context, handle: ^Texture, sampler: mln_gfx.Sampler_State) {
	texture := draw_context_texture(self, handle)
	if texture == nil {
		return
	}
	before := texture.sampler
	texture2_d_set_sampler(texture, sampler)
	if texture.sampler != before {
		upload_epochs_raise_textures(&self.epochs)
	}
}

// The texture of `handle` to make or write, or the error of a handle without one,
// with the id of the backend's texture that it has, which the caller gives
// `draw_context_raise_if_remade` afterwards. Borrowed: valid until the texture goes.
@(private = "file")
draw_context_texture_entry :: proc(
	self: ^Draw_Context,
	handle: ^Texture,
) -> (
	texture: ^Texture2_D,
	before: Maybe(mln_gfx.Texture_Id),
	err: mln_gfx.Gpu_Error,
) {
	texture = store_get(&self.textures, handle)
	if texture == nil {
		return nil, nil, mln_gfx.Gpu_Error_Unknown_Id("texture")
	}
	return texture, texture2_d_id(texture), nil
}

// Has draws bind `texture` again where its backend's texture is no longer `before`.
@(private = "file")
draw_context_raise_if_remade :: proc(self: ^Draw_Context, texture: ^Texture2_D, before: Maybe(mln_gfx.Texture_Id)) {
	if texture2_d_id(texture) != before {
		upload_epochs_raise_textures(&self.epochs)
	}
}

// Makes the backend's texture of `handle`'s size and format, unless it
// is made. Fails for an empty size.
@(private)
draw_context_create_texture :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	handle: ^Texture,
) -> (
	texture: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	entry, before := draw_context_texture_entry(self, handle) or_return
	defer draw_context_raise_if_remade(self, entry, before)
	return texture2_d_create(entry, gpu, &self.device)
}

// Writes `data`, the texels of a texture of `size` in rows from the top,
// to the whole texture of `handle`, first making it of that size. Empty
// `data` leaves the texels unspecified, and an empty size makes no
// texture.
@(private)
draw_context_upload_texture_data :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	handle: ^Texture,
	data: []u8,
	size: mln_gfx.Size,
) -> mln_gfx.Gpu_Error {
	texture, before := draw_context_texture_entry(self, handle) or_return
	defer draw_context_raise_if_remade(self, texture, before)
	return texture2_d_upload_data(texture, gpu, &self.device, data, size)
}

// Writes `data`, the texels of a region of `size` in rows from the top,
// at `x`, `y` of the texture of `handle`, first making it.
@(private)
draw_context_upload_texture_region :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	handle: ^Texture,
	data: []u8,
	size: mln_gfx.Size,
	x, y: u32,
) -> mln_gfx.Gpu_Error {
	texture, before := draw_context_texture_entry(self, handle) or_return
	defer draw_context_raise_if_remade(self, texture, before)
	return texture2_d_upload_sub_region(texture, gpu, &self.device, data, size, x, y)
}

// Fills the mip levels below the first of the texture of `handle`,
// which is made mipmapped, from what the work recorded so far leaves in
// the first. Fails while a pass is open and for a texture not made.
@(private)
draw_context_generate_mipmaps :: proc(self: ^Draw_Context, gpu: ^mln_gfx.Gpu, handle: ^Texture) -> mln_gfx.Gpu_Error {
	texture := draw_context_gpu_texture(self, handle)
	if texture == nil {
		return mln_gfx.Gpu_Error_Unknown_Id("texture")
	}
	return mln_gfx.gpu_generate_mipmaps(gpu, texture.id)
}

// Writes the image the texture of `handle` was given, if any.
@(private)
draw_context_upload_texture :: proc(self: ^Draw_Context, gpu: ^mln_gfx.Gpu, handle: ^Texture) -> mln_gfx.Gpu_Error {
	texture, before := draw_context_texture_entry(self, handle) or_return
	if !texture2_d_has_image(texture) {
		return nil
	}
	defer draw_context_raise_if_remade(self, texture, before)
	return texture2_d_upload(texture, gpu, &self.device)
}

// What a draw binds of the texture of `handle`, through `gpu`: the
// texture, made and holding its image, and the sampler of `state`, or
// of the texture's state without one.
@(private)
draw_context_texture_binding :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	handle: ^Texture,
	state: Maybe(mln_gfx.Sampler_State),
) -> (
	texture: mln_gfx.Texture_Id,
	sampler: mln_gfx.Sampler_Id,
	err: mln_gfx.Gpu_Error,
) {
	entry, before := draw_context_texture_entry(self, handle) or_return
	defer draw_context_raise_if_remade(self, entry, before)
	return bind(entry, &self.samplers, &self.device, gpu, state)
}

// The backend's texture of the texture of `handle`, once made, which
// bindings made of it hold, or nil. Borrowed: valid until the texture
// replaces it; `support.arc_clone` it to hold it.
@(private)
draw_context_gpu_texture :: proc(self: ^Draw_Context, handle: ^Texture) -> Shared_Gpu_Texture {
	texture := store_get(&self.textures, handle)
	return texture.texture if texture != nil else nil
}

// The key of the variant of `program` that reads its properties of
// `uniforms` from their uniforms, for `projection`.
@(private)
draw_context_shader_key :: proc(
	self: ^Draw_Context,
	program: ^mln_gfx.Program,
	uniforms: Uniforms,
	projection: mln_gfx.Projection_Variant,
) -> mln_gfx.Shader_Key {
	uniforms := uniforms
	read := mln_gfx.property_set_of(program, proc(property: ^mln_gfx.Property, uniforms: ^Uniforms) -> bool {
			return uniforms_contains(uniforms, string(property^))
		}, &uniforms)
	return mln_gfx.Shader_Key{program = program, projection = projection, uniforms = read}
}

// Starts compiling the shaders of `keys` that no draw made or was
// refused yet and no earlier call started, through `gpu`: the draws that make
// them (`draw_context_shader`) take what the work made. The caller owns the
// jobs that this appends to `jobs`, the work to do off this thread
// (`mln_gfx.gpu_prepare_shader`). Takes ownership of each key, not of the
// slice.
@(private)
draw_context_prepare_shaders :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	keys: []mln_gfx.Shader_Key,
	jobs: ^[dynamic]mln_gfx.Compile_Job,
) {
	for key in keys {
		key := key
		known := keyed_get(&self.shaders, &key) != nil || keyed_get(&self.failed_shaders, &key) != nil
		if known || keyed_get(&self.prepared, &key) != nil {
			mln_gfx.shader_key_destroy(&key)
			continue
		}
		if job := mln_gfx.gpu_prepare_shader(gpu, &key); job.run != nil {
			append(jobs, job)
		}
		keyed_insert(&self.prepared, key, {})
	}
}

// The shader of `key`, made through `gpu` on first use. A shader that
// the backend refuses to build fails the same way at each later use,
// without another build, until `draw_context_forget_failed_builds`; one that
// fails for lack of memory is built again at the next use.
@(private)
draw_context_shader :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	key: ^mln_gfx.Shader_Key,
) -> (
	shader: mln_gfx.Shader_Id,
	err: mln_gfx.Gpu_Error,
) {
	if made := keyed_get(&self.shaders, key); made != nil {
		return made^, nil
	}
	if failure := keyed_get(&self.failed_shaders, key); failure != nil {
		return {}, mln_gfx.gpu_error_clone(failure^, context.temp_allocator)
	}
	was_prepared := keyed_remove(&self.prepared, key)
	if mln_gfx.gpu_prepares_shaders(gpu) && !was_prepared && support.log_enabled(.Debug, LOG_TARGET_RENDER) {
		// The defines as `[("NAME", "value"), ..]`.
		defines := strings.builder_make(context.temp_allocator)
		strings.write_byte(&defines, '[')
		for define, i in mln_gfx.shader_key_define_values(key, context.temp_allocator) {
			strings.write_string(&defines, ", (" if i > 0 else "(")
			support.write_rust_debug_str(&defines, define.name)
			strings.write_string(&defines, ", ")
			support.write_rust_debug_str(&defines, define.value)
			strings.write_byte(&defines, ')')
		}
		strings.write_byte(&defines, ']')
		support.log_event(
			.Debug,
			LOG_TARGET_RENDER,
			"A draw compiles a shader that no layer prepared",
			{"program", support.Str(key.program.name)},
			{"defines", strings.to_string(defines)},
		)
	}
	shader, err = mln_gfx.gpu_create_shader(gpu, key)
	if err != nil {
		if refused(err) {
			keyed_insert(
				&self.failed_shaders,
				mln_gfx.shader_key_clone(key),
				mln_gfx.gpu_error_clone(err, self.allocator),
			)
		}
		return {}, err
	}
	keyed_insert(&self.shaders, mln_gfx.shader_key_clone(key), shader)
	return shader, nil
}

// Writes `value` to the global uniform buffer `id`. `T` is plain data
// without padding.
@(private)
draw_context_write_global_uniform_buffer :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	id: mln_gfx.Block_Binding,
	value: ^$T,
) {
	replaced := uniform_buffer_array_write_pod(&self.global_uniform_buffers, gpu, id, value, &self.device)
	fmt.assertf(!replaced, "the global uniform buffer %d written with another type", id)
}

// The sampler of `state`, made through `gpu` on first use.
@(private)
draw_context_sampler :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	state: mln_gfx.Sampler_State,
) -> (
	id: mln_gfx.Sampler_Id,
	err: mln_gfx.Gpu_Error,
) {
	return sampler(&self.samplers, gpu, state)
}

// Starts compiling the pipeline of `key`, unless a draw made it or was
// refused it, or an earlier call started it, through `gpu`: the draw that
// makes it (`draw_context_pipeline`) takes what the work made. The caller owns
// the job that this may append to `jobs`, the work to do off this thread
// (`mln_gfx.gpu_prepare_pipeline`).
// Returns the pipeline id when a draw already made it. Takes ownership of
// `key`.
@(private)
draw_context_prepare_pipeline :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	key: mln_gfx.Pipeline_Key,
	jobs: ^[dynamic]mln_gfx.Compile_Job,
) -> (
	pipeline: mln_gfx.Pipeline_Id,
	ok: bool,
) {
	key := key
	if made := keyed_get(&self.pipelines, &key); made != nil {
		mln_gfx.pipeline_key_destroy(&key)
		return made^, true
	}
	if keyed_get(&self.prepared_pipelines, &key) != nil || keyed_get(&self.failed_pipelines, &key) != nil {
		mln_gfx.pipeline_key_destroy(&key)
		return {}, false
	}
	desc := mln_gfx.pipeline_key_desc(&key)
	if job := mln_gfx.gpu_prepare_pipeline(gpu, &desc); job.run != nil {
		append(jobs, job)
	}
	keyed_insert(&self.prepared_pipelines, key, {})
	return {}, false
}

// The pipeline of `key`, made through `gpu` on first use. A pipeline
// that the backend refuses to build fails the same way at each later
// use, without another build, until `draw_context_forget_failed_builds`; one
// that fails for lack of memory is built again at the next use.
@(private)
draw_context_pipeline :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	key: ^mln_gfx.Pipeline_Key,
) -> (
	pipeline: mln_gfx.Pipeline_Id,
	err: mln_gfx.Gpu_Error,
) {
	if made := keyed_get(&self.pipelines, key); made != nil {
		return made^, nil
	}
	if failure := keyed_get(&self.failed_pipelines, key); failure != nil {
		return {}, mln_gfx.gpu_error_clone(failure^, context.temp_allocator)
	}
	keyed_remove(&self.prepared_pipelines, key)
	desc := mln_gfx.pipeline_key_desc(key)
	pipeline, err = mln_gfx.gpu_create_pipeline(gpu, &desc)
	if err != nil {
		if refused(err) {
			keyed_insert(
				&self.failed_pipelines,
				mln_gfx.pipeline_key_clone(key, self.allocator),
				mln_gfx.gpu_error_clone(err, self.allocator),
			)
		}
		return {}, err
	}
	keyed_insert(&self.pipelines, mln_gfx.pipeline_key_clone(key, self.allocator), pipeline)
	return pipeline, nil
}

// A vertex buffer of at least `vertex_count` default values of
// `format`, for an attribute a draw has no data for: zeros, or ones
// for `Float2` and `Float4`. The context keeps one per format, grown
// geometrically; geometry made of a replaced smaller one keeps it. A new
// strong reference: the caller releases it.
@(private)
draw_context_default_vertex_buffer :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	format: mln_gfx.Attribute_Data_Type,
	vertex_count: int,
) -> (
	buffer: ^Buffer,
	err: mln_gfx.Gpu_Error,
) {
	cached, has_cached := self.default_vertex_buffers[format]
	if has_cached && cached.vertex_count >= vertex_count {
		return support.arc_clone(cached.buffer), nil
	}
	count_ := max(vertex_count, 2 * cached.vertex_count, 1)
	data := make([]u8, mln_gfx.attribute_data_type_stride(format) * count_, self.allocator)
	defer delete(data, self.allocator)
	if format == .Float4 || format == .Float2 {
		one := transmute([4]u8)f32(1)
		for offset := 0; offset + 4 <= len(data); offset += 4 {
			copy(data[offset:], one[:])
		}
	}
	made := resources_device_buffer(&self.device, gpu, .Vertex, data) or_return
	buffer = support.arc_create(made, buffer_destroy, self.allocator)
	self.default_vertex_buffers[format] = {count_, support.arc_clone(buffer)}
	support.arc_release(cached.buffer)
	return buffer, nil
}

// The message of `err`, in temp memory.
@(private, require_results)
gpu_error_text :: proc(err: mln_gfx.Gpu_Error) -> string {
	text := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_format(&text, err)
	return strings.to_string(text)
}

// Whether a build that failed with `error` fails again on the same device:
// any failure but running out of memory, which a later build may not.
@(private = "file")
refused :: proc(error: mln_gfx.Gpu_Error) -> bool {
	_, out_of_memory := error.(mln_gfx.Gpu_Error_Out_Of_Memory)
	return !out_of_memory
}

// What a draw binds of the texture of `handle` in `textures`, through
// `gpu`: the texture, made through `device` and holding its image, and
// the sampler in `samplers` of `state`, or of the texture's state without
// one.
@(private = "file")
bind :: proc(
	found: ^Texture2_D,
	samplers: ^map[mln_gfx.Sampler_State]mln_gfx.Sampler_Id,
	device: ^Resources_Device,
	gpu: ^mln_gfx.Gpu,
	state: Maybe(mln_gfx.Sampler_State),
) -> (
	texture: mln_gfx.Texture_Id,
	sampler_id: mln_gfx.Sampler_Id,
	err: mln_gfx.Gpu_Error,
) {
	texture = texture2_d_bind(found, gpu, device) or_return
	if own_state, ok := state.?; ok {
		sampler_id = sampler(samplers, gpu, own_state) or_return
	} else if bound, has_bound := found.sampler_id.?; has_bound {
		sampler_id = bound
	} else {
		sampler_id = sampler(samplers, gpu, found.sampler) or_return
		texture2_d_set_sampler_id(found, sampler_id)
	}
	return texture, sampler_id, nil
}

// The sampler of `state` in `samplers`, made through `gpu` on first use.
@(private = "file")
sampler :: proc(
	samplers: ^map[mln_gfx.Sampler_State]mln_gfx.Sampler_Id,
	gpu: ^mln_gfx.Gpu,
	state: mln_gfx.Sampler_State,
) -> (
	id: mln_gfx.Sampler_Id,
	err: mln_gfx.Gpu_Error,
) {
	if made, ok := samplers[state]; ok {
		return made, nil
	}
	id = mln_gfx.gpu_create_sampler(gpu, state) or_return
	samplers[state] = id
	return id, nil
}

// Lets go of the shaders and pipelines the draws made, which the next
// `draw_context_destroy_released` destroys after the
// bindings and geometry released before it, and forgets those that
// the backend refused to build. Draws made later make new ones.
@(private)
draw_context_release_shaders :: proc(self: ^Draw_Context) {
	keyed_clear(&self.prepared)
	keyed_clear(&self.prepared_pipelines)
	draw_context_forget_failed_builds(self)
	queue_ := self.device.queue
	for _, first in self.pipelines.entries {
		for entry := first; entry != nil; entry = entry.next {
			release_queue_push(queue_, mln_gfx.Resource_Id(entry.value))
		}
	}
	keyed_clear(&self.pipelines)
	for _, first in self.shaders.entries {
		for entry := first; entry != nil; entry = entry.next {
			release_queue_push(queue_, mln_gfx.Resource_Id(entry.value))
		}
	}
	keyed_clear(&self.shaders)
}

// Forgets the shaders and pipelines that the backend refused to build,
// so that the draws that use them build them again: a backend that
// can't tell running out of memory from a refusal, such as Metal, may
// build them once memory is freed.
@(private)
draw_context_forget_failed_builds :: proc(self: ^Draw_Context) {
	keyed_clear(&self.failed_shaders)
	keyed_clear(&self.failed_pipelines)
}

// Destroys what the context made and what the renderer released. What
// drops later still goes to the queue, and goes with the `Gpu`.
@(private)
draw_context_tear_down :: proc(self: ^Draw_Context, gpu: ^mln_gfx.Gpu) {
	uniform_buffer_array_destroy(&self.global_uniform_buffers)
	self.global_uniform_buffers = uniform_buffer_array_make(self.allocator)
	default_vertex_buffers_clear(self)
	// The meshes first, which hold what the other stores keep.
	store_clear(&self.meshes)
	support.destroy_all(self.frame_targets[:], target_destroy)
	clear(&self.frame_targets)
	store_clear(&self.targets)
	store_clear(&self.textures)
	store_clear(&self.indexes)
	vertex_store_clear(&self.vertices)
	draw_context_release_shaders(self)
	queue_ := self.device.queue
	for _, id in self.samplers {
		release_queue_push(queue_, mln_gfx.Resource_Id(id))
	}
	clear(&self.samplers)
	draw_context_destroy_released(self, gpu)
	self.torn_down = true
}

// A context destroyed without `draw_context_tear_down` leaves what it made to
// the `Gpu`, which frees it when it goes, and logs that it did. Does nothing
// for the zero value.
@(private)
draw_context_destroy :: proc(self: ^Draw_Context) {
	if self.allocator.procedure == nil {
		return
	}
	if !self.torn_down {
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"A renderer was dropped without its tear-down; its GPU objects stay until the backend goes",
		)
	}
	for name, &sample in self.style_textures {
		sample_destroy(&sample)
		delete(name, self.allocator)
	}
	delete(self.style_textures)
	resources_device_destroy(&self.device)
	uniform_buffer_array_destroy(&self.global_uniform_buffers)
	delete(self.samplers)
	keyed_destroy(&self.shaders)
	keyed_destroy(&self.prepared)
	keyed_destroy(&self.failed_shaders)
	keyed_destroy(&self.pipelines)
	keyed_destroy(&self.prepared_pipelines)
	keyed_destroy(&self.failed_pipelines)
	default_vertex_buffers_clear(self)
	delete(self.default_vertex_buffers)
	store_destroy(&self.textures)
	store_destroy(&self.indexes)
	weak_shared_destroy(&self.quad_indexes)
	store_destroy(&self.meshes)
	store_destroy(&self.targets)
	support.destroy_list(&self.frame_targets, target_destroy)
	vertex_store_destroy(&self.vertices)
	delete(self.releases)
	delete(self.doomed)
	after_gpu_queue_destroy(&self.after_gpu)
	self^ = {}
}
