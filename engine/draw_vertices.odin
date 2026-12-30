package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:slice"

import mln_gfx "mln:gfx"
import "mln:support"
import mln_wire "mln:wire"

// The vertices that draws bind from the context's store: a bucket's, which
// a tile's draws share, and those a layer makes for its draws. Draws hold
// them as `Vertex_Buffer`s. Dynamic vertices keep their bytes' storage
// across uploads for the updates that replace them. Only the store makes
// a handle, of the entries it adds, so its count is its entry's. An update
// of dynamic vertices compares them with what their buffer holds, and the
// upload after it writes only the bounding span that changed.
//
// The vertex types `V` are plain data, which owns nothing.

// Where the vertices' bytes are: in a list of elements of their type's
// alignment, which a list of vertices moves into without a copy, or, for
// dynamic vertices, in bytes.
@(private = "file")
Vertex_Data :: union #no_nil {
	Vertex_Data_Bytes, // Owned.
	[dynamic]u16, // Halves. Owned.
	[dynamic]u32, // Words. Owned.
	[dynamic]u64, // Doubles. Owned.
	// Dynamic vertices' bytes, which the next upload writes: all of them
	// to make their buffer, or once it is made, their `dirty` span.
	Vertex_Data_Dynamic, // Owned.
	// Dynamic vertices' bytes that the last upload wrote, whose storage the
	// next update fills.
	Vertex_Data_Written, // Owned.
	// The bytes in the JavaScript array they arrived in, which the upload writes
	// from there.
	mln_wire.Host_Bytes, // Owned.
	// Freed once in a buffer.
	Vertex_Data_Freed,
}

@(private = "file")
Vertex_Data_Bytes :: distinct [dynamic]u8

@(private = "file")
Vertex_Data_Dynamic :: distinct [dynamic]u8

@(private = "file")
Vertex_Data_Written :: distinct [dynamic]u8

@(private = "file")
Vertex_Data_Freed :: struct {}

@(private = "file")
vertex_data_destroy :: proc(self: ^Vertex_Data) {
	switch &data in self {
	case Vertex_Data_Bytes:
		delete(data)
	case [dynamic]u16:
		delete(data)
	case [dynamic]u32:
		delete(data)
	case [dynamic]u64:
		delete(data)
	case Vertex_Data_Dynamic:
		delete(data)
	case Vertex_Data_Written:
		delete(data)
	case mln_wire.Host_Bytes:
		mln_wire.host_bytes_destroy(&data)
	case Vertex_Data_Freed:
	}
	self^ = {}
}

// Vertices of the context's store: their bytes until an upload writes them
// to a buffer, which frees them, and that buffer. Dynamic vertices take
// updates, each new bytes of as many vertices, which the next upload
// writes over the buffer's; their uploads keep their bytes' storage for
// the next update to fill. Free them with `vertices_destroy`.
@(private)
Vertices :: struct {
	// The bytes the next upload writes; once it wrote them, `Freed`, or
	// `Written` for dynamic vertices.
	data:        Vertex_Data, // Owned.
	count:       int,
	vertex_size: int,
	buffer:      Maybe(Buffer), // Owned.
	// The bounding byte span where dynamic vertices' bytes differ from their
	// buffer's, which the next upload writes in one buffer write.
	dirty:       Maybe(support.Range(int)),
	// What an update allocates the bytes from, once an upload freed them.
	allocator:   runtime.Allocator,
}

// Round the changed span out to this many bytes, a multiple of the buffer write alignment.
@(private = "file")
DIRTY_RUN :: 64

// Copies the changed bounding span of `from` into `to`, which is as long, and
// widens `dirty` to cover it. Unchanged updates touch neither `to` nor `dirty`.
@(private = "file")
copy_changes :: proc(to: []u8, from: []u8, dirty: ^Maybe(support.Range(int))) {
	// Compared 128 bits at a time, also for unaligned bytes.
	WORD :: size_of(u128)
	words := len(to) / WORD
	changed :: proc(to: []u8, from: []u8, word: int) -> bool {
		old := intrinsics.unaligned_load((^u128)(raw_data(to[word * WORD:][:WORD])))
		new_ := intrinsics.unaligned_load((^u128)(raw_data(from[word * WORD:][:WORD])))
		return old != new_
	}
	tail_changed := !slice.equal(to[words * WORD:], from[words * WORD:])
	first := 0
	for first < words && !changed(to, from, first) {
		first += 1
	}
	if first == words && !tail_changed {
		return
	}
	last := words
	if !tail_changed {
		last -= 1
		for last > first && !changed(to, from, last) {
			last -= 1
		}
	}
	start := first * WORD / DIRTY_RUN * DIRTY_RUN
	end := min(support.next_multiple_of(last * WORD + 1, DIRTY_RUN), len(from))
	copy(to[start:end], from[start:end])
	if existing, ok := dirty.?; ok {
		dirty^ = support.Range(int){min(existing.start, start), max(existing.end, end)}
	} else {
		dirty^ = support.Range(int){start, end}
	}
}

// The data of `vertices`, moved: into the list of their alignment, or, for a
// type of no such list, copied to bytes from `allocator`. Takes ownership of
// `vertices`; free the result with `vertex_data_destroy`.
@(private = "file", require_results)
vertex_data_of :: proc(vertices: [dynamic]$V, allocator := context.allocator) -> Vertex_Data {
	// The same allocation in elements of `W`, which it is a whole number of: a
	// type's size is a multiple of its alignment.
	cast_list :: proc($W: typeid, vertices: [dynamic]$T) -> [dynamic]W {
		raw := transmute(runtime.Raw_Dynamic_Array)vertices
		raw.len = raw.len * size_of(T) / size_of(W)
		raw.cap = raw.cap * size_of(T) / size_of(W)
		return transmute([dynamic]W)raw
	}
	when align_of(V) == 1 {
		return Vertex_Data_Bytes(cast_list(u8, vertices))
	} else when align_of(V) == 2 {
		return cast_list(u16, vertices)
	} else when align_of(V) == 4 {
		return cast_list(u32, vertices)
	} else when align_of(V) == 8 {
		return cast_list(u64, vertices)
	} else {
		copied_ := slice.clone_to_dynamic(slice.reinterpret([]u8, vertices[:]), allocator)
		delete(vertices)
		return Vertex_Data_Bytes(copied_)
	}
}

// The bytes, while they are in memory for an upload. Borrowed: valid until the
// data changes.
@(private = "file", require_results)
vertex_data_bytes :: proc(self: ^Vertex_Data) -> (bytes_: []u8, ok: bool) {
	switch data in self {
	case Vertex_Data_Bytes:
		return data[:], true
	case [dynamic]u16:
		return slice.reinterpret([]u8, data[:]), true
	case [dynamic]u32:
		return slice.reinterpret([]u8, data[:]), true
	case [dynamic]u64:
		return slice.reinterpret([]u8, data[:]), true
	case Vertex_Data_Dynamic:
		return data[:], true
	case Vertex_Data_Written, mln_wire.Host_Bytes, Vertex_Data_Freed:
	}
	return nil, false
}

// `vertices`, moved, which later updates allocate from `allocator`. Takes
// ownership of `vertices`; free the result with `vertices_destroy`.
@(private = "file", require_results)
vertices_make :: proc(vertices: [dynamic]$V, allocator := context.allocator) -> Vertices {
	return {
		data = vertex_data_of(vertices, allocator),
		count = len(vertices),
		vertex_size = size_of(V),
		allocator = allocator,
	}
}

// Dynamic vertices of a copy of `vertices`. Returns memory from `allocator`;
// free with `vertices_destroy`.
@(private = "file", require_results)
vertices_dynamic :: proc(vertices: []$V, allocator := context.allocator) -> Vertices {
	return {
		data = Vertex_Data_Dynamic(slice.clone_to_dynamic(slice.reinterpret([]u8, vertices), allocator)),
		count = len(vertices),
		vertex_size = size_of(V),
		allocator = allocator,
	}
}

// The vertices of `vertex_size` bytes each in a JavaScript array, which later updates
// allocate from `allocator`. Takes ownership of `bytes_`; free the result with
// `vertices_destroy`.
@(private = "file", require_results)
vertices_from_host :: proc(bytes_: mln_wire.Host_Bytes, vertex_size: int, allocator := context.allocator) -> Vertices {
	return {data = bytes_, count = bytes_.len / max(vertex_size, 1), vertex_size = vertex_size, allocator = allocator}
}

@(private)
vertices_destroy :: proc(self: ^Vertices) {
	vertex_data_destroy(&self.data)
	if buffer, ok := &self.buffer.?; ok {
		buffer_destroy(buffer)
	}
	self^ = {}
}

// The bytes the vertices take.
@(private = "file", require_results)
vertices_size :: proc(self: ^Vertices) -> int {
	return self.count * self.vertex_size
}

// Whether the next upload writes the vertices: they are new, or
// updated since the last upload, which wrote their bytes. A draw bound
// before then binds them again, and its other attributes with them.
@(private, require_results)
vertices_needs_upload :: proc(self: ^Vertices) -> bool {
	#partial switch _ in self.data {
	case Vertex_Data_Written, Vertex_Data_Freed:
		return false
	}
	return true
}

// Whether they were made as dynamic vertices.
@(private, require_results)
vertices_is_dynamic :: proc(self: ^Vertices) -> bool {
	#partial switch _ in self.data {
	case Vertex_Data_Dynamic, Vertex_Data_Written:
		return true
	}
	return false
}

when ODIN_TEST {
	// The bytes of the vertices while they are in memory for an upload, else
	// empty. Borrowed: valid until the vertices change.
	@(private, require_results)
	vertices_bytes :: proc(self: ^Vertices) -> []u8 {
		bytes_, _ := vertex_data_bytes(&self.data)
		return bytes_
	}
}

// Replaces the bytes of dynamic vertices with `bytes_`, of as many
// vertices, which the next upload writes where they changed: vertices
// that the update leaves as their buffer holds them need no upload.
// Returns false, leaving the vertices be, for another number of bytes.
@(private = "file")
vertices_update :: proc(self: ^Vertices, bytes_: []u8) -> bool {
	if len(bytes_) != vertices_size(self) {
		return false
	}
	if written, was_written := self.data.(Vertex_Data_Written); was_written {
		// What the buffer holds.
		copy_changes(written[:], bytes_, &self.dirty)
		if self.dirty != nil {
			self.data = Vertex_Data_Dynamic(written)
		}
	} else if pending, ok := self.data.(Vertex_Data_Dynamic); ok && self.buffer != nil {
		// What the buffer holds but in the dirty span.
		copy_changes(pending[:], bytes_, &self.dirty)
	} else if data, in_memory := vertex_data_bytes(&self.data); in_memory {
		copy(data, bytes_)
	} else {
		vertex_data_destroy(&self.data)
		self.data = Vertex_Data_Bytes(slice.clone_to_dynamic(bytes_, self.allocator))
	}
	return true
}

// Makes the next upload write all of dynamic vertices' bytes over their
// buffer, whose writes so far the GPU may not have taken.
@(private = "file")
vertices_write_all_again :: proc(self: ^Vertices) {
	if self.buffer == nil {
		return
	}
	length: int
	if written, was_written := self.data.(Vertex_Data_Written); was_written {
		length = len(written)
		self.data = Vertex_Data_Dynamic(written)
	} else if pending, ok := self.data.(Vertex_Data_Dynamic); ok {
		length = len(pending)
	} else {
		return
	}
	self.dirty = support.Range(int){0, length} if length > 0 else nil
}

// Frees the bytes, which the upload wrote, or keeps those of dynamic
// vertices for the next update.
@(private = "file")
vertices_written :: proc(self: ^Vertices) {
	self.dirty = nil
	if pending, ok := self.data.(Vertex_Data_Dynamic); ok {
		self.data = Vertex_Data_Written(pending)
	} else if _, was_written := self.data.(Vertex_Data_Written); !was_written {
		vertex_data_destroy(&self.data)
		self.data = Vertex_Data_Freed{}
	}
}

// The buffer of the vertices of `gpu` through `device`: made of them
// by the first upload, and written over by the upload after an update,
// each of which frees their bytes, or keeps dynamic vertices' for the
// next update; `ok` is false where there are none.
@(private = "file")
vertices_upload :: proc(
	self: ^Vertices,
	gpu: ^mln_gfx.Gpu,
	device: ^Resources_Device,
) -> (
	id: mln_gfx.Buffer_Id,
	ok: bool,
	err: mln_gfx.Gpu_Error,
) {
	if buffer, made := &self.buffer.?; made {
		id = buffer.id
		if pending, is_dynamic := self.data.(Vertex_Data_Dynamic); is_dynamic {
			if range, is_dirty := self.dirty.?; is_dirty {
				if range.start > range.end || range.end > len(pending) {
					return {}, false, mln_gfx.Gpu_Error_Invalid("a dirty range out of bounds")
				}
				resources_device_write_at(device, gpu, buffer, range.start, pending[range.start:range.end]) or_return
			}
			vertices_written(self)
		} else if bytes_, in_memory := vertex_data_bytes(&self.data); in_memory {
			resources_device_write(device, gpu, buffer, bytes_) or_return
			vertices_written(self)
		}
		return id, true, nil
	}
	size := vertices_size(self)
	if size == 0 {
		vertices_written(self)
		return {}, false, nil
	}
	buffer: Buffer
	if host, is_host := &self.data.(mln_wire.Host_Bytes); is_host {
		buffer = resources_device_buffer_from_host(device, gpu, .Vertex, host) or_return
	} else {
		bytes_, in_memory := vertex_data_bytes(&self.data)
		assert(in_memory, "vertices without data or a buffer") // Only an upload that made a buffer frees them.
		if !in_memory {
			return {}, false, mln_gfx.Gpu_Error_Invalid("vertices without data or a buffer")
		}
		buffer = resources_device_buffer(device, gpu, .Vertex, bytes_[:size]) or_return
	}
	self.buffer = buffer
	vertices_written(self)
	return buffer.id, true, nil
}

// The context's store of the vertices that draws bind, which their
// handles keep while they last. Make it with `vertex_store_default`; free it
// with `vertex_store_destroy`.
@(private)
Vertex_Store :: Store(Vertices_Key, Vertices)

// An empty store. Returns memory from `allocator`; free with
// `vertex_store_destroy`.
@(private, require_results)
vertex_store_default :: proc(allocator := context.allocator) -> Vertex_Store {
	return store_default(Vertices_Key, Vertices, vertices_destroy, allocator)
}

@(private)
vertex_store_destroy :: proc(self: ^Vertex_Store) {
	store_destroy(self)
}

// Keeps `vertices` while a clone of the returned handle lasts, whose
// key goes to `queue_` once the last clone drops. Takes ownership of
// `vertices`.
@(private, require_results)
vertex_store_add :: proc(self: ^Vertex_Store, vertices: [dynamic]$V, queue_: ^Release_Queue) -> Vertex_Buffer {
	return vertex_store_insert(self, vertices_make(vertices, self.allocator), queue_)
}

// Keeps a copy of `vertices` as dynamic vertices, which the holder of
// the returned handle updates (`vertex_store_update`), as
// `vertex_store_add` does.
@(private, require_results)
vertex_store_add_dynamic :: proc(self: ^Vertex_Store, vertices: []$V, queue_: ^Release_Queue) -> Vertex_Buffer {
	return vertex_store_insert(self, vertices_dynamic(vertices, self.allocator), queue_)
}

// Keeps the vertices of `vertex_size` bytes each in the JavaScript array `bytes_`,
// whose ownership it takes, as `vertex_store_add` does.
@(private, require_results)
vertex_store_add_host :: proc(
	self: ^Vertex_Store,
	bytes_: mln_wire.Host_Bytes,
	vertex_size: int,
	queue_: ^Release_Queue,
) -> Vertex_Buffer {
	return vertex_store_insert(self, vertices_from_host(bytes_, vertex_size, self.allocator), queue_)
}

// Takes ownership of `vertices`.
@(private = "file", require_results)
vertex_store_insert :: proc(self: ^Vertex_Store, vertices: Vertices, queue_: ^Release_Queue) -> Vertex_Buffer {
	return {handle = store_add(self, vertices, queue_), count = vertices.count}
}

// The vertices of `shared`, or nil. Borrowed: valid until the entry goes.
@(private, require_results)
vertex_store_get :: proc(self: ^Vertex_Store, shared: ^Vertex_Buffer) -> ^Vertices {
	return store_get(self, &shared.handle)
}

when ODIN_TEST {
	// Whether the store has the vertices `key`.
	@(private, require_results)
	vertex_store_contains :: proc(self: ^Vertex_Store, key: Vertices_Key) -> bool {
		return store_contains(self, key)
	}
}

// Replaces the vertices of `buffer` with a copy of `data`, as many,
// as `vertices_update` does.
@(private)
vertex_store_update :: proc(self: ^Vertex_Store, buffer: ^Vertex_Buffer, data: []$V) -> bool {
	entry := store_get(self, &buffer.handle)
	if entry == nil {
		return false
	}
	// Without an assert that `V` has the entry's vertex size: a host's plugin
	// that hands a renderer the handle another renderer gave it makes it fail.
	return vertices_update(entry, slice.reinterpret([]u8, data))
}

// The buffer of the vertices of `shared`, as `vertices_upload`
// makes it.
@(private)
vertex_store_upload :: proc(
	self: ^Vertex_Store,
	gpu: ^mln_gfx.Gpu,
	device: ^Resources_Device,
	shared: ^Vertex_Buffer,
) -> (
	id: mln_gfx.Buffer_Id,
	ok: bool,
	err: mln_gfx.Gpu_Error,
) {
	entry := store_get(self, &shared.handle)
	if entry == nil {
		return {}, false, mln_gfx.Gpu_Error_Unknown_Id("vertices")
	}
	return vertices_upload(entry, gpu, device)
}

// Makes the next uploads of the dynamic vertices write all their bytes
// over their buffers, after a submission that failed, which may have
// dropped the writes before it: an update compares with what the
// buffers held.
@(private)
vertex_store_write_dynamic_again :: proc(self: ^Vertex_Store) {
	it := store_values(self)
	for vertices in store_values_next(&it) {
		vertices_write_all_again(vertices)
	}
}

// Takes out the vertices `key`, whose last handle dropped. The caller owns
// them.
@(private)
vertex_store_remove :: proc(self: ^Vertex_Store, key: Vertices_Key) -> (vertices: Vertices, ok: bool) {
	return store_remove(self, key)
}

// Drops every entry.
@(private)
vertex_store_clear :: proc(self: ^Vertex_Store) {
	store_clear(self)
}

// A buffer of vertices that meshes read (`Vertex_Binding`), with their count.
// It stays while a clone does; clones (`vertex_buffer_clone`) are the same
// buffer, and handles are equal (`vertex_buffer_equal`) where they are. Free
// each with `vertex_buffer_destroy`.
Vertex_Buffer :: struct {
	handle: Store_Shared(Vertices_Key), // Strong.
	count:  int,
}

// Another handle of the same buffer.
@(require_results)
vertex_buffer_clone :: proc(self: ^Vertex_Buffer) -> Vertex_Buffer {
	return {handle = store_shared_clone(&self.handle), count = self.count}
}

vertex_buffer_destroy :: proc(self: ^Vertex_Buffer) {
	store_shared_destroy(&self.handle)
	self^ = {}
}

// Whether both are the same buffer, with the same count.
@(require_results)
vertex_buffer_equal :: proc(self, other: ^Vertex_Buffer) -> bool {
	return store_shared_equal(&self.handle, &other.handle) && self.count == other.count
}

// What geometry made of the vertices holds. The caller owns the handle.
@(private, require_results)
vertex_buffer_held :: proc(self: ^Vertex_Buffer) -> Held {
	return store_shared_clone(&self.handle)
}

when ODIN_TEST {
	// The entry's key in the store.
	@(private, require_results)
	vertex_buffer_key :: proc(self: ^Vertex_Buffer) -> Vertices_Key {
		return self.handle.holder.key
	}
}
