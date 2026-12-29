package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"

import "mln:support"

// The context's stores of what draws share on the GPU: textures, indexes,
// vertices, meshes and render targets. Each entry is held through
// `Store_Shared` handles, which the entry's owner and every draw, bindings or
// geometry that reads it clone: the entry stays while a handle to it does, so
// nothing names one that is gone. When the last handle drops, its key goes to
// the renderer's release queue, and the context removes the entry the next
// time it destroys what the renderer released.

// The id of the next handle.
@(private = "file")
next_handle_id: u64 = 1 // atomic

// Where an entry is in its store: its slot, and which of the entries the
// slot held in turn it is.
@(private)
Entry_Key :: struct {
	slot:    int,
	version: u32,
}

// A texture of the context's store.
@(private)
Texture_Key :: distinct Entry_Key

// Indexes of the context's store.
@(private)
Indexes_Key :: distinct Entry_Key

// Vertices of the context's store.
@(private)
Vertices_Key :: distinct Entry_Key

// A mesh of the context's store.
@(private)
Store_Mesh_Key :: distinct Entry_Key

// A layer's render target of the context's store.
@(private)
Target_Key :: distinct Entry_Key

// A key of one of the context's stores.
@(private)
Store_Key :: union #no_nil {
	Texture_Key,
	Indexes_Key,
	Vertices_Key,
	Store_Mesh_Key,
	Target_Key,
}

// A handle of the store entry its key names, which stays in its store while a
// clone of the handle does.
//
// Clone it with `store_shared_clone` and free each clone with
// `store_shared_destroy`. The zero value holds no entry.
Store_Shared :: struct($K: typeid) {
	holder: ^Holder(K), // Strong.
}

// What the clones of a `Store_Shared` share: the key, a unique non-zero handle
// ID, and the queue the key goes to once the last of them drops.
@(private = "file")
Holder :: struct($K: typeid) {
	using arc: support.Arc,
	id:        u64,
	key:       K,
	queue:     ^Release_Queue, // Strong.
}

// Runs once the last handle is gone: pushes the entry's key to the queue, then
// gives up the queue.
@(private = "file")
holder_destroy :: proc(self: ^Holder($K)) {
	release_queue_push(self.queue, Store_Key(self.key))
	support.arc_release(self.queue)
}

// Gives up the handle; the last one sends its entry's key to the release queue. Nil is allowed.
store_shared_destroy :: proc(self: ^Store_Shared($K)) {
	if self == nil {
		return
	}
	support.arc_release(self.holder)
	self^ = {}
}

// A handle that finds the entry while a clone of this one lasts, without
// keeping it. Free it with `weak_shared_destroy`.
@(private, require_results)
store_shared_downgrade :: proc(self: ^Store_Shared($K)) -> Weak_Shared(K) {
	return {support.arc_downgrade(self.holder)}
}

// A handle of a store entry that doesn't keep it in its store.
@(private)
Weak_Shared :: struct($K: typeid) {
	holder: support.Weak(Holder(K)), // Weak.
}

@(private)
weak_shared_destroy :: proc(self: ^Weak_Shared($K)) {
	support.weak_release(&self.holder)
}

// A handle of the entry, while a `Store_Shared` of it lasts. The caller owns
// it.
@(private, require_results)
weak_shared_upgrade :: proc(self: ^Weak_Shared($K)) -> (shared: Store_Shared(K), ok: bool) {
	holder := support.weak_upgrade(self.holder)
	return {holder}, holder != nil
}

// Whether a `Store_Shared` of the entry lasts.
@(private, require_results)
weak_shared_is_held :: proc(self: ^Weak_Shared($K)) -> bool {
	return self.holder.header != nil && support.arc_strong_count(self.holder.header) > 0
}

// Another handle of the entry; free it with `weak_shared_destroy`.
@(private, require_results)
weak_shared_clone :: proc(self: ^Weak_Shared($K)) -> Weak_Shared(K) {
	return {support.weak_clone(self.holder)}
}

// Handles are equal where they hold the same entry.
@(require_results)
store_shared_equal :: proc(self, other: ^Store_Shared($K)) -> bool {
	return self.holder == other.holder
}

// Another handle of the same entry; free it with `store_shared_destroy`.
@(require_results)
store_shared_clone :: proc(self: ^Store_Shared($K)) -> Store_Shared(K) {
	return {support.arc_clone(self.holder)}
}

// Writes the entry's key, as in `Shared(TextureKey(EntryKey { slot: 1, version:
// 2 }))`.
store_shared_debug_format :: proc(b: ^strings.Builder, self: ^Store_Shared($K)) {
	when K == Texture_Key {
		NAME :: "TextureKey"
	} else when K == Indexes_Key {
		NAME :: "IndexesKey"
	} else when K == Vertices_Key {
		NAME :: "VerticesKey"
	} else when K == Store_Mesh_Key {
		NAME :: "MeshKey"
	} else {
		#assert(K == Target_Key)
		NAME :: "TargetKey"
	}
	key := self.holder.key
	fmt.sbprintf(b, "Shared(%s(EntryKey {{ slot: %d, version: %d }}))", NAME, key.slot, key.version)
}

// A texture of the context's store.
Texture :: Store_Shared(Texture_Key)

// Indexes of the context's store.
Index_Buffer :: Store_Shared(Indexes_Key)

// The slots of a store's chunk.
@(private = "file")
CHUNK :: 32

// A store of the context: its entries by key, in chunks of slots. An entry
// takes the lowest vacant slot, so the entries gather in the first chunks,
// and the store frees its last chunks once they are empty: it keeps the
// chunks up to its last entry's, rather than as many as it ever filled.
//
// `K` is the key's type, which its handles and lookups take. Make it with
// `store_default`; free it with `store_destroy`.
@(private)
Store :: struct($K, $V: typeid) {
	chunks:       [dynamic]^Chunk(V), // Owned.
	// The lowest chunk with a vacant slot, or past the last chunk.
	first_vacant: int,
	// The version of the next entry. Each entry has its own, so a key of an
	// entry the store removed names none of those it adds after.
	next_version: u32,
	// Drops an entry the store drops, with `context.allocator` set to
	// `allocator`; nil when `V` owns nothing.
	destroy_v:    proc(value: ^V),
	allocator:    runtime.Allocator,
}

// Slots of a store, with which of them are vacant.
@(private = "file")
Chunk :: struct($V: typeid) {
	slots:  [CHUNK]Slot(V),
	// A bit for each slot, set where it is vacant.
	vacant: u32,
}

#assert(CHUNK == 8 * size_of(u32))

// A slot of a store: its entry, if any, with the entry's version.
@(private = "file")
Slot :: struct($V: typeid) {
	version: u32,
	// Whether `value` holds an entry. A `Maybe(V)` would take a nil pointer,
	// which the store of meshes holds, for no entry.
	held:    bool,
	value:   V, // Owned.
}

// Drops the slot's entry, if any.
@(private = "file")
slot_destroy :: proc(self: ^Slot($V), destroy_v: proc(value: ^V), allocator: runtime.Allocator) {
	if self.held && destroy_v != nil {
		support.destroy_with(&self.value, destroy_v, allocator)
	}
	self^ = {}
}

// A chunk of vacant slots. Returns memory from `allocator`; free with
// `chunk_destroy`.
@(private = "file", require_results)
chunk_create :: proc($V: typeid, allocator := context.allocator) -> ^Chunk(V) {
	chunk := new(Chunk(V), allocator)
	chunk.vacant = max(u32)
	return chunk
}

// Drops the chunk's entries, in slot order, and frees it.
@(private = "file")
chunk_destroy :: proc(self: ^Chunk($V), destroy_v: proc(value: ^V), allocator: runtime.Allocator) {
	for &slot in self.slots {
		slot_destroy(&slot, destroy_v, allocator)
	}
	free(self, allocator)
}

// An empty store. `destroy_v` (nil when `V` owns nothing) drops the entries that
// `store_remove` doesn't hand out, with `context.allocator` set to `allocator`.
// Returns memory from `allocator`; free with `store_destroy`.
@(private, require_results)
store_default :: proc($K, $V: typeid, destroy_v: proc(value: ^V), allocator := context.allocator) -> Store(K, V) {
	return {chunks = make([dynamic]^Chunk(V), allocator), destroy_v = destroy_v, allocator = allocator}
}

// Drops every entry, in slot order.
@(private)
store_destroy :: proc(self: ^Store($K, $V)) {
	for chunk in self.chunks {
		chunk_destroy(chunk, self.destroy_v, self.allocator)
	}
	delete(self.chunks)
	self^ = {}
}

// Keeps `value`, while a clone of the returned handle lasts, whose key
// goes to `queue_` once the last clone drops. Takes ownership of `value`; the
// handle takes a reference of its own to `queue_`.
@(private, require_results)
store_add :: proc(self: ^Store($K, $V), value: V, queue_: ^Release_Queue) -> Store_Shared(K) {
	version := self.next_version
	self.next_version = version + 1
	at := len(self.chunks)
	for i in self.first_vacant ..< len(self.chunks) {
		if self.chunks[i].vacant != 0 {
			at = i
			break
		}
	}
	self.first_vacant = at
	if at == len(self.chunks) {
		append(&self.chunks, chunk_create(V, self.allocator))
	}
	chunk := self.chunks[at]
	index := int(intrinsics.count_trailing_zeros(chunk.vacant))
	chunk.vacant &~= u32(1) << uint(index)
	chunk.slots[index] = Slot(V) {
		version = version,
		held    = true,
		value   = value,
	}
	id := sync.atomic_add_explicit(&next_handle_id, 1, .Relaxed)
	holder := Holder(K) {
		id = id,
		key = K{slot = at * CHUNK + index, version = version},
		queue = support.arc_clone(queue_),
	}
	return {support.arc_create(holder, holder_destroy, self.allocator)}
}

// The slot that `key` names, if the store has its entry, else nil. Borrowed:
// valid until the store changes.
@(private = "file", require_results)
store_slot :: proc(self: ^Store($K, $V), key: K) -> ^Slot(V) {
	at := key.slot / CHUNK
	if at >= len(self.chunks) {
		return nil
	}
	slot := &self.chunks[at].slots[key.slot % CHUNK]
	return slot if slot.version == key.version && slot.held else nil
}

// The entry of `handle`, which is there while the handle is; nil without one.
// Borrowed: valid until the entry goes, as an entry does not move while the
// store has it.
@(private, require_results)
store_get :: proc(self: ^Store($K, $V), handle: ^Store_Shared(K)) -> ^V {
	// Without an assert that the entry is there: a host's plugin that hands a
	// renderer the handle another renderer gave it makes it fail.
	slot := store_slot(self, handle.holder.key)
	return &slot.value if slot != nil else nil
}

when ODIN_TEST {
	// Whether the store has the entry `key`.
	@(private, require_results)
	store_contains :: proc(self: ^Store($K, $V), key: K) -> bool {
		return store_slot(self, key) != nil
	}
}

// Takes out the entry `key`, whose last handle dropped, and frees the
// chunks past the last entry. The caller owns the entry.
@(private)
store_remove :: proc(self: ^Store($K, $V), key: K) -> (value: V, ok: bool) {
	of := store_slot(self, key)
	if of == nil {
		return {}, false
	}
	value = of.value
	of.value = {}
	of.held = false
	slot := key.slot
	chunk := slot / CHUNK
	self.chunks[chunk].vacant |= u32(1) << uint(slot % CHUNK)
	self.first_vacant = min(self.first_vacant, chunk)
	for len(self.chunks) > 0 && self.chunks[len(self.chunks) - 1].vacant == max(u32) {
		chunk_destroy(pop(&self.chunks), self.destroy_v, self.allocator)
	}
	self.first_vacant = min(self.first_vacant, len(self.chunks))
	return value, true
}

// Iterates over the entries, in slot order. Borrows the store, which must not
// change while it is used.
@(private)
Store_Values_Iter :: struct($K, $V: typeid) {
	store: ^Store(K, V), // Borrowed: valid until the iteration ends.
	// The next slot it looks at, counted from the first chunk's.
	slot:  int,
}

// The entries, to change.
@(private, require_results)
store_values :: proc(self: ^Store($K, $V)) -> Store_Values_Iter(K, V) {
	return {store = self}
}

@(private)
store_values_next :: proc(it: ^Store_Values_Iter($K, $V)) -> (value: ^V, ok: bool) {
	for it.slot < len(it.store.chunks) * CHUNK {
		slot := &it.store.chunks[it.slot / CHUNK].slots[it.slot % CHUNK]
		it.slot += 1
		if slot.held {
			return &slot.value, true
		}
	}
	return nil, false
}

// Drops every entry.
@(private)
store_clear :: proc(self: ^Store($K, $V)) {
	for chunk in self.chunks {
		chunk_destroy(chunk, self.destroy_v, self.allocator)
	}
	clear(&self.chunks)
	self.first_vacant = 0
}
