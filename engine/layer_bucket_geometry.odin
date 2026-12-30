package mln_engine

import "base:intrinsics"
import "core:slice"
import mln_wire "mln:wire"

// Where a bucket's vertices and indices live once the render thread draws
// them.
//
// Buckets cross from the worker threads, so they hold plain vectors
// (`Geometry_List`). A bucket's upload moves each vector into the context's
// stores, which the draws of the bucket's tile share, so the bucket and the
// draws don't each keep a copy; the tile keeps their handles, by the key of
// the vector they were made of, in a `Bucket_Geometry`. The stores free the
// data once it is in a GPU buffer, and the draws a layer builds again for
// the same bucket reuse that buffer. Vertices that a layer makes of a
// bucket's vector are kept there too, made before the vector moves.
//
// In the browser, the arrays that a bucket gets from a tile worker in another
// module stay the JavaScript arrays they arrived in (`mln_wire.Host_Bytes`), and move
// to the store as they are, which uploads them from there. What reads or changes
// them first copies them into the module's memory.

// A bucket's vertices or indices. The worker fills it through
// `geometry_list_values`; the render thread can move the data out
// (`Bucket_Geometry`), after which `geometry_list_len` still counts it.
//
// `T` is plain data, which owns nothing. Start from `geometry_list_default`,
// not from the zero value, which has no identity. Free it with
// `geometry_list_destroy`.
Geometry_List :: struct($T: typeid) {
	data: Data(T), // Owned.
	// What `Bucket_Geometry` keeps the vector's stored geometry under. A
	// copy keeps it, so the stored geometry of either serves both.
	key:  Simple_Identity,
}

// Where a `Geometry_List`'s data is.
@(private = "file")
Data :: union($T: typeid) #no_nil {
	// In memory.
	[dynamic]T, // Owned.
	// In the JavaScript array it arrived in.
	mln_wire.Host_Bytes, // Owned.
	Data_Moved,
}

// Moved out, `len_` elements of it.
@(private = "file")
Data_Moved :: struct {
	len: int `debug:"len"`,
}

// A copy that keeps the identity. Returns memory from `allocator`; free it with
// `geometry_list_destroy`.
@(require_results)
geometry_list_clone :: proc(self: ^Geometry_List($T), allocator := context.allocator) -> Geometry_List(T) {
	return {data = data_clone(&self.data, allocator), key = self.key}
}

geometry_list_destroy :: proc(self: ^Geometry_List($T)) {
	data_destroy(&self.data)
	self^ = {}
}

// A copy. Returns memory from `allocator`; free it with `data_destroy`.
@(private = "file", require_results)
data_clone :: proc(self: ^Data($T), allocator := context.allocator) -> Data(T) {
	switch &data in self {
	case [dynamic]T:
		return slice.clone_to_dynamic(data[:], allocator)
	case mln_wire.Host_Bytes:
		return mln_wire.host_bytes_clone(&data)
	case Data_Moved:
		return data
	}
	return {}
}

@(private = "file")
data_destroy :: proc(self: ^Data($T)) {
	switch &data in self {
	case [dynamic]T:
		delete(data)
	case mln_wire.Host_Bytes:
		mln_wire.host_bytes_destroy(&data)
	case Data_Moved:
	}
	self^ = {}
}

// An empty vector with an identity of its own, which grows in memory from
// `allocator`. Free it with `geometry_list_destroy`.
@(require_results)
geometry_list_default :: proc($T: typeid, allocator := context.allocator) -> Geometry_List(T) {
	return geometry_list_make(make([dynamic]T, allocator))
}

// Takes ownership of `v`; free the result with `geometry_list_destroy`.
@(require_results)
geometry_list_make :: proc(v: [dynamic]$T) -> Geometry_List(T) {
	return geometry_list_of(Data(T)(v))
}

// Takes ownership of `data`.
@(private = "file", require_results)
geometry_list_of :: proc(data: Data($T)) -> Geometry_List(T) {
	return {data = data, key = simple_identity_make()}
}

// The data, to fill. Not after it is moved out. Borrowed: valid until the
// data moves or is freed.
geometry_list_values :: proc(self: ^Geometry_List($T)) -> ^[dynamic]T {
	assert(!geometry_list_is_moved(self), "geometry modified after it moved to the render thread")
	return data_values(&self.data)
}

// The element count, which stays when the data is moved out.
@(require_results)
geometry_list_len :: proc(self: ^Geometry_List($T)) -> int {
	switch data in self.data {
	case [dynamic]T:
		return len(data)
	case mln_wire.Host_Bytes:
		return data.len / size_of(T)
	case Data_Moved:
		return data.len
	}
	return 0
}

// Whether the vector holds no element.
@(require_results)
geometry_list_is_empty :: proc(self: ^Geometry_List($T)) -> bool {
	return geometry_list_len(self) == 0
}

// True once the data has moved to the context's store.
@(require_results)
geometry_list_is_moved :: proc(self: ^Geometry_List($T)) -> bool {
	_, moved := self.data.(Data_Moved)
	return moved
}

// The data, empty once it is moved out; one in a JavaScript array moves into memory
// from `context.allocator`. Borrowed: valid until the data changes, moves or is freed.
@(require_results)
geometry_list_data :: proc(self: ^Geometry_List($T)) -> []T {
	return data_data(&self.data)
}

// The data, moved out, leaving its count. The caller owns it.
@(private = "file")
geometry_list_take :: proc(self: ^Geometry_List($T)) -> Data(T) {
	data := self.data
	self.data = Data_Moved{geometry_list_len(self)}
	return data
}

// The data, empty once it is moved out; one in a JavaScript array moves into memory
// from `context.allocator`. Borrowed: valid until the data changes or is freed.
@(private = "file")
data_data :: proc(self: ^Data($T)) -> []T {
	if _, moved := self.(Data_Moved); moved {
		return nil
	}
	return data_values(self)[:]
}

// The data's vector, which replaces the data where it isn't in memory: a copy of
// a JavaScript array's, or an empty one where it moved out. Borrowed: valid until the
// data moves or is freed.
@(private = "file")
data_values :: proc(self: ^Data($T)) -> ^[dynamic]T {
	if _, moved := self.(Data_Moved); moved {
		self^ = make([dynamic]T)
	} else if host, is_host := self.(mln_wire.Host_Bytes); is_host {
		self^ = mln_wire.host_bytes_to_list(&host, T)
		mln_wire.host_bytes_destroy(&host)
	}
	values, _ := &self.([dynamic]T)
	return values
}

// The data as a vector: a copy of a JavaScript array's, or an empty one where it
// moved out. Takes ownership of `self`; the caller owns the vector.
@(private = "file", require_results)
data_into_list :: proc(self: Data($T)) -> [dynamic]T {
	data := self
	return data_values(&data)^
}

// Frees the data, which nothing will draw. `geometry_list_len` still counts
// it.
geometry_list_discard :: proc(self: ^Geometry_List($T)) {
	data := geometry_list_take(self)
	data_destroy(&data)
}

// The data, moved out into `context_`'s store.
@(private = "file")
geometry_list_store_vertices :: proc(self: ^Geometry_List($T), context_: ^Draw_Context) -> Vertex_Buffer {
	switch data in geometry_list_take(self) {
	case [dynamic]T:
		return draw_context_add_vertices(context_, data)
	case mln_wire.Host_Bytes:
		return draw_context_add_host_vertices(context_, data, size_of(T))
	case Data_Moved:
		return draw_context_add_vertices(context_, make([dynamic]T))
	}
	return {}
}

// Indexes of the data, moved out.
@(private = "file")
geometry_list_indexes :: proc(self: ^Geometry_List(u16)) -> Indexes {
	switch data in geometry_list_take(self) {
	case [dynamic]u16:
		return indexes_make(data)
	case mln_wire.Host_Bytes:
		return indexes_from_host(data)
	case Data_Moved:
		return indexes_make(make([dynamic]u16))
	}
	return {}
}

// Whether both or neither are moved out, of the same length and with equal
// data. The identities may differ.
@(require_results)
geometry_list_equal :: proc(self, other: ^Geometry_List($T)) -> bool where intrinsics.type_is_comparable(T) {
	return(
		geometry_list_is_moved(self) == geometry_list_is_moved(other) &&
		geometry_list_len(self) == geometry_list_len(other) &&
		slice.equal(geometry_list_data(self), geometry_list_data(other)) \
	)
}

// Writes the vector as the plain values' bytes (`mln_wire.pod_write`).
// Workers send buckets before the render thread moves anything out.
// impl(Wire)
geometry_list_write :: proc(self: ^Geometry_List($T), w: ^mln_wire.Writer) {
	assert(!geometry_list_is_moved(self))
	mln_wire.pod_write(data_values(&self.data), w)
}

// Reads what `geometry_list_write` wrote, into memory from
// `context.allocator`, with an identity of its own. A payload that arrived in a
// JavaScript array stays there.
// impl(Wire)
geometry_list_read :: proc($G: typeid/Geometry_List($T), r: ^mln_wire.Reader) -> (value: G, ok: bool) {
	return geometry_list_of(data_read(T, r) or_return), true
}

@(private = "file")
data_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (data: Data(T), ok: bool) {
	switch values in mln_wire.pod_read_values(T, r) or_return {
	case [dynamic]T:
		return values, true
	case mln_wire.Host_Bytes:
		return values, true
	}
	return
}

// The geometry of a tile's buckets in the context's stores, by the key of
// the bucket's vector it was made of. The tile keeps one per layout result,
// so it lives as long as the buckets it was made from.
//
// Make it with `bucket_geometry_default` and free it with
// `bucket_geometry_destroy`.
Bucket_Geometry :: struct {
	sparse:       bool,
	vertices:     Kept(Vertex_Buffer), // Owned.
	indexes:      Kept(Index_Buffer), // Owned.
	// The vertices a layer made of a bucket's vector.
	derived:      Kept(Vertex_Buffer), // Owned.
	// The textures of layers' feature rows, on a device that reads them
	// from one.
	row_textures: Kept(Texture), // Owned.
}

// A copy that shares the stored geometry. Returns memory from `allocator`; free
// it with `bucket_geometry_destroy`.
@(require_results)
bucket_geometry_clone :: proc(self: ^Bucket_Geometry, allocator := context.allocator) -> Bucket_Geometry {
	return {
		sparse = self.sparse,
		vertices = kept_clone(&self.vertices, vertex_buffer_clone, allocator),
		indexes = kept_clone(
			&self.indexes,
			proc(value: ^Index_Buffer) -> Index_Buffer {return store_shared_clone(value)},
			allocator,
		),
		derived = kept_clone(&self.derived, vertex_buffer_clone, allocator),
		row_textures = kept_clone(
			&self.row_textures,
			proc(value: ^Texture) -> Texture {return store_shared_clone(value)},
			allocator,
		),
	}
}

// A tile's geometry with nothing stored, not sparse, which keeps its lists in
// memory from `allocator`. Free it with `bucket_geometry_destroy`.
@(require_results)
bucket_geometry_default :: proc(allocator := context.allocator) -> Bucket_Geometry {
	return {
		sparse = false,
		vertices = kept_default(Vertex_Buffer, vertex_buffer_destroy, allocator),
		indexes = kept_default(Index_Buffer, proc(value: ^Index_Buffer) {store_shared_destroy(value)}, allocator),
		derived = kept_default(Vertex_Buffer, vertex_buffer_destroy, allocator),
		row_textures = kept_default(Texture, proc(value: ^Texture) {store_shared_destroy(value)}, allocator),
	}
}

bucket_geometry_destroy :: proc(self: ^Bucket_Geometry) {
	kept_destroy(&self.vertices)
	kept_destroy(&self.indexes)
	kept_destroy(&self.derived)
	kept_destroy(&self.row_textures)
	self^ = {}
}

// The vertices that `list`, a bucket's, moved into, or nil. Borrowed: valid
// until the geometry changes.
@(private = "file")
bucket_geometry_vertices :: proc(self: ^Bucket_Geometry, list: ^Geometry_List($V)) -> ^Vertex_Buffer {
	return kept_get(&self.vertices, list.key)
}

// Lets go of the vertices or the texture that the values of `buffer`, a layer's
// paint, moved into.
@(private)
bucket_geometry_release_paint :: proc(self: ^Bucket_Geometry, buffer: ^Interleaved_Vertex_Buffer) {
	kept_remove(&self.vertices, buffer.shared_vertex_vector.key)
	kept_remove(&self.row_textures, buffer.shared_vertex_vector.key)
}

// Frees the room that the entries' lists keep for more, where it is
// over a quarter of what they keep, once a tile's buckets uploaded.
@(private)
bucket_geometry_shrink :: proc(self: ^Bucket_Geometry) {
	kept_shrink(&self.vertices)
	kept_shrink(&self.indexes)
	kept_shrink(&self.derived)
	kept_shrink(&self.row_textures)
}

// Entries by the key of the vector they were made of, in key order: a
// tile's are few, and a list takes less memory than a map.
//
// Free it with `kept_destroy`.
@(private = "file")
Kept :: struct($T: typeid) {
	entries:   [dynamic]Kept_Entry(T), // Owned.
	// Frees a value that leaves the list; nil when `T` owns nothing.
	destroy_t: proc(value: ^T),
}

@(private = "file")
Kept_Entry :: struct($T: typeid) {
	key:  Simple_Identity,
	item: T, // Owned.
}

// A copy whose values are `clone_t` of `self`'s (nil: a plain copy). Returns
// memory from `allocator`; free it with `kept_destroy`.
@(private = "file", require_results)
kept_clone :: proc(self: ^Kept($T), clone_t: proc(value: ^T) -> T, allocator := context.allocator) -> Kept(T) {
	clone := kept_default(T, self.destroy_t, allocator)
	reserve(&clone.entries, len(self.entries))
	for &entry in self.entries {
		append(&clone.entries, Kept_Entry(T){entry.key, clone_t(&entry.item) if clone_t != nil else entry.item})
	}
	return clone
}

@(private = "file")
kept_destroy :: proc(self: ^Kept($T)) {
	if self.destroy_t != nil {
		for &entry in self.entries {
			self.destroy_t(&entry.item)
		}
	}
	delete(self.entries)
	self^ = {}
}

// No entry. It frees its values with `destroy_t` (nil when `T` owns nothing)
// and keeps its list in memory from `allocator`. Free it with `kept_destroy`.
@(private = "file", require_results)
kept_default :: proc($T: typeid, destroy_t: proc(value: ^T), allocator := context.allocator) -> Kept(T) {
	return {entries = make([dynamic]Kept_Entry(T), allocator), destroy_t = destroy_t}
}

// Where the entry of `key` is, or where it goes in key order.
@(private = "file")
kept_search :: proc(self: ^Kept($T), key: Simple_Identity) -> (at: int, found: bool) {
	return slice.binary_search_by(
		self.entries[:],
		key,
		proc(entry: Kept_Entry(T), key: Simple_Identity) -> slice.Ordering {return slice.cmp(entry.key, key)},
	)
}

// The value of `key`, or nil. Borrowed: valid until the list changes.
@(private = "file")
kept_get :: proc(self: ^Kept($T), key: Simple_Identity) -> ^T {
	at, found := kept_search(self, key)
	return &self.entries[at].item if found else nil
}

// Takes ownership of `value`; frees the value it replaces.
@(private = "file")
kept_insert :: proc(self: ^Kept($T), key: Simple_Identity, value: T) {
	at, found := kept_search(self, key)
	if found {
		entry := &self.entries[at]
		if self.destroy_t != nil {
			self.destroy_t(&entry.item)
		}
		entry.item = value
	} else {
		inject_at(&self.entries, at, Kept_Entry(T){key, value})
	}
}

// Frees the value of `key`, if there is one.
@(private = "file")
kept_remove :: proc(self: ^Kept($T), key: Simple_Identity) {
	at, found := kept_search(self, key)
	if !found {
		return
	}
	if self.destroy_t != nil {
		self.destroy_t(&self.entries[at].item)
	}
	ordered_remove(&self.entries, at)
}

@(private = "file")
kept_shrink :: proc(self: ^Kept($T)) {
	if cap(self.entries) - len(self.entries) > len(self.entries) / 4 {
		shrink(&self.entries)
	}
}

// A bucket's upload: what moves the bucket's geometry into the context's
// stores, and keeps its handles in its tile's `Bucket_Geometry`. Stack-built;
// never stored.
@(private)
Geometry_Upload :: struct {
	geometry: ^Bucket_Geometry, // Borrowed: valid until the upload returns.
	context_: ^Draw_Context `debug:"context"`, // Borrowed: valid until the upload returns.
}

// Moves the data of `list`, a bucket's, into the store, unless it moved
// before.
@(private)
geometry_upload_move_vertices :: proc(self: ^Geometry_Upload, list: ^Geometry_List($V)) {
	if geometry_list_is_moved(list) {
		return
	}
	if kept_get(&self.geometry.vertices, list.key) != nil {
		geometry_list_discard(list)
	} else {
		vertices := geometry_list_store_vertices(list, self.context_)
		kept_insert(&self.geometry.vertices, list.key, vertices)
	}
}

// Moves the data of `list`, a bucket's, into the store's indexes,
// unless it moved before, as `geometry_upload_move_vertices` does.
@(private)
geometry_upload_move_indexes :: proc(self: ^Geometry_Upload, list: ^Geometry_List(u16)) {
	if geometry_list_is_moved(list) {
		return
	}
	if kept_get(&self.geometry.indexes, list.key) != nil {
		geometry_list_discard(list)
	} else {
		indexes := draw_context_add_indexes(self.context_, geometry_list_indexes(list))
		kept_insert(&self.geometry.indexes, list.key, indexes)
	}
}

// Moves the values of `buffer`, a layer's data-driven paint values,
// into the store, unless they `depends_on_feature_state`: those stay in
// the bucket, where feature state rewrites them.
@(private)
geometry_upload_move_paint :: proc(
	self: ^Geometry_Upload,
	buffer: ^Interleaved_Vertex_Buffer,
	depends_on_feature_state: bool,
) {
	if !depends_on_feature_state {
		geometry_upload_move_vertices(self, &buffer.shared_vertex_vector)
	}
}

// Moves `rows`, a layer's feature rows, into a texture of the store
// (`row_texture`), unless they `depends_on_feature_state`: those stay in the
// bucket, where feature state rewrites them.
@(private)
geometry_upload_move_rows :: proc(
	self: ^Geometry_Upload,
	rows: ^Interleaved_Vertex_Buffer,
	depends_on_feature_state: bool,
) {
	list := &rows.shared_vertex_vector
	if depends_on_feature_state || geometry_list_is_moved(list) || geometry_list_is_empty(list) {
		return
	}
	if kept_get(&self.geometry.row_textures, list.key) != nil {
		geometry_list_discard(list)
		return
	}
	texels := data_into_list(geometry_list_take(list))
	size := row_texels(&texels)
	texture := TEXTURE2_D_DEFAULT
	texture.format = .Rgba32_Float
	texture2_d_set_sampler(&texture, ROW_SAMPLER)
	texture2_d_set_texels(&texture, texels, size)
	kept_insert(&self.geometry.row_textures, list.key, draw_context_add_texture(self.context_, texture))
}

// The vertices of `list`, a bucket's, to derive others from for
// `geometry_upload_keep_derived`; `derives` is false when it already has some.
// Before the data moves. Borrowed: valid until `list` moves.
@(private, require_results)
geometry_upload_derives :: proc(self: ^Geometry_Upload, list: ^Geometry_List($V)) -> (vertices: []V, derives: bool) {
	if kept_get(&self.geometry.derived, list.key) != nil {
		return nil, false
	}
	assert(!geometry_list_is_moved(list), "vertices derived from data that moved to the store")
	return geometry_list_data(list), true
}

// Keeps `derived`, the vertices made of `list`'s, for `derived_vertices`. Takes
// ownership of `derived`.
@(private)
geometry_upload_keep_derived :: proc(self: ^Geometry_Upload, list: ^Geometry_List($V), derived: [dynamic]$Derived) {
	kept_insert(&self.geometry.derived, list.key, draw_context_add_vertices(self.context_, derived))
}

// The vertices that a bucket's upload made of `list`, one of its vectors,
// with `upload_derive`, which its tile's `geometry`
// keeps. A new handle: free it with `vertex_buffer_destroy`.
@(require_results)
derived_vertices :: proc(geometry: ^Bucket_Geometry, list: ^Geometry_List($V)) -> (vertices: Vertex_Buffer, ok: bool) {
	derived := kept_get(&geometry.derived, list.key)
	assert(derived != nil, "vertices that the bucket's upload didn't derive")
	if derived == nil {
		return
	}
	return vertex_buffer_clone(derived), true
}

// The vertices that a bucket's upload moved `list`, one of its vectors,
// into, which its tile's `geometry` keeps. A new handle: free it with
// `vertex_buffer_destroy`.
@(require_results)
bucket_vertices :: proc(geometry: ^Bucket_Geometry, list: ^Geometry_List($V)) -> (vertices: Vertex_Buffer, ok: bool) {
	kept := bucket_geometry_vertices(geometry, list)
	assert(kept != nil, "vertices that the bucket's upload didn't move")
	if kept == nil {
		return
	}
	return vertex_buffer_clone(kept), true
}

// The indexes that a bucket's upload moved `list`, one of its vectors,
// into, which its tile's `geometry` keeps and its draws share. A new handle:
// free it with `store_shared_destroy`.
@(require_results)
bucket_indexes :: proc(geometry: ^Bucket_Geometry, list: ^Geometry_List(u16)) -> (indexes: Index_Buffer, ok: bool) {
	kept := kept_get(&geometry.indexes, list.key)
	assert(kept != nil, "indexes that the bucket's upload didn't move")
	if kept == nil {
		return
	}
	return store_shared_clone(kept), true
}

// The texture that a bucket's upload moved `rows`, a layer's feature rows, into
// (`geometry_upload_move_rows`), which its tile's `geometry` keeps and its draws
// share; not ok for rows that feature state rewrites. A new handle: free it with
// `store_shared_destroy`.
@(private, require_results)
row_texture :: proc(geometry: ^Bucket_Geometry, rows: ^Interleaved_Vertex_Buffer) -> (texture: Texture, ok: bool) {
	kept := kept_get(&geometry.row_textures, rows.shared_vertex_vector.key)
	if kept == nil {
		return
	}
	return store_shared_clone(kept), true
}

// The vertices of a layer's data-driven paint values: those that a
// bucket's upload moved, which its tile's `geometry` keeps, or a copy,
// made through `res`, of the values that feature state rewrites, which
// stay in the bucket, and which the draws copy again each time they
// change; not ok for values that the bucket still holds. A new handle: free it with
// `vertex_buffer_destroy`.
paint_vertices :: proc(
	res: ^Resources,
	geometry: ^Bucket_Geometry,
	buffer: ^Interleaved_Vertex_Buffer,
	depends_on_feature_state: bool,
) -> (
	vertices: Vertex_Buffer,
	ok: bool,
) {
	if depends_on_feature_state {
		return resources_vertices(res, geometry_list_data(&buffer.shared_vertex_vector)), true
	}
	return bucket_vertices(geometry, &buffer.shared_vertex_vector)
}
