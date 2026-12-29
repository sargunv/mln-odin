package mln_gfx

import "core:container/handle_map"
import "core:strings"
import "core:sync"

// Resource ids that only the map that made them takes. Each kind of resource has
// its own `distinct Id_Data`, so that the id of one kind is no id of another.

// What an id is made of: its slot and the slot's version, and a tag of the
// `Slot_Map` that made it.
Id_Data :: struct {
	// The slot's index and version. The zero value names no slot.
	slot: handle_map.Handle64,
	map_: u32 `debug:"map"`,
}

// A buffer a `Gpu` owns.
Buffer_Id :: distinct Id_Data

// A texture a `Gpu` owns.
Texture_Id :: distinct Id_Data

// A sampler a `Gpu` owns.
Sampler_Id :: distinct Id_Data

// A compiled program a `Gpu` owns.
Shader_Id :: distinct Id_Data

// A render pipeline a `Gpu` owns.
Pipeline_Id :: distinct Id_Data

// The buffers and textures a shader's draws bind, which a `Gpu` owns.
Bindings_Id :: distinct Id_Data

// The vertex and index buffers draws read, which a `Gpu` owns.
Geometry_Id :: distinct Id_Data

// A copy of a texture's texels out of a `Gpu`, which `gpu_take_readback`
// reads.
Readback_Id :: distinct Id_Data

// Any id, which `gpu_destroy` takes.
Resource_Id :: union #no_nil {
	Buffer_Id,
	Texture_Id,
	Sampler_Id,
	Shader_Id,
	Pipeline_Id,
	Bindings_Id,
	Geometry_Id,
	Readback_Id,
}

// The resource kind name used in `Gpu_Error_Unknown_Id` and
// `Gpu_Error_In_Use`.
@(require_results)
resource_id_kind :: proc(self: Resource_Id) -> string {
	switch _ in self {
	case Buffer_Id:
		return "buffer"
	case Texture_Id:
		return "texture"
	case Sampler_Id:
		return "sampler"
	case Shader_Id:
		return "shader"
	case Pipeline_Id:
		return "pipeline"
	case Bindings_Id:
		return "bindings"
	case Geometry_Id:
		return "geometry"
	case Readback_Id:
		return "readback"
	}
	return ""
}

// Writes the id as a log field shows it:
// `Texture(TextureId(IdData { slot: 1v1, map: 2 }))`.
resource_id_debug_format :: proc(b: ^strings.Builder, id: Resource_Id) {
	variant, name: string
	data: Id_Data
	switch r in id {
	case Buffer_Id:
		variant, name, data = "Buffer", "BufferId", Id_Data(r)
	case Texture_Id:
		variant, name, data = "Texture", "TextureId", Id_Data(r)
	case Sampler_Id:
		variant, name, data = "Sampler", "SamplerId", Id_Data(r)
	case Shader_Id:
		variant, name, data = "Shader", "ShaderId", Id_Data(r)
	case Pipeline_Id:
		variant, name, data = "Pipeline", "PipelineId", Id_Data(r)
	case Bindings_Id:
		variant, name, data = "Bindings", "BindingsId", Id_Data(r)
	case Geometry_Id:
		variant, name, data = "Geometry", "GeometryId", Id_Data(r)
	case Readback_Id:
		variant, name, data = "Readback", "ReadbackId", Id_Data(r)
	}
	strings.write_string(b, variant)
	strings.write_byte(b, '(')
	id_debug_format(b, name, data)
	strings.write_byte(b, ')')
}

// Writes the id of the type `name`: `TextureId(IdData { slot: 1v1, map: 2 })`.
// A slot is its index and its version, or `null` for the zero value.
@(private)
id_debug_format :: proc(b: ^strings.Builder, name: string, data: Id_Data) {
	strings.write_string(b, name)
	strings.write_string(b, "(IdData { slot: ")
	// The version is odd while the slot is occupied: 1 for a slot's first
	// value, then 3, 5, ... as the handle map's generation counts 1, 2, 3, ...
	if data.slot.idx == 0 {
		strings.write_string(b, "null")
	} else {
		strings.write_u64(b, u64(data.slot.idx))
		strings.write_byte(b, 'v')
		strings.write_u64(b, 2 * u64(data.slot.gen) - 1)
	}
	strings.write_string(b, ", map: ")
	strings.write_u64(b, u64(data.map_))
	strings.write_string(b, " })")
}

// A slot of a `Slot_Map`: `Dynamic_Handle_Map` wants the value beside its
// handle.
@(private)
Slot_Map_Entry :: struct($V: typeid) {
	handle: handle_map.Handle64,
	value:  V,
}

// A slot map that tags keys with a per-map identifier.
//
// Lookups using a key from a different `Slot_Map` return none, behaving the
// same as removed keys. `Gpu` stores each resource type in its own
// `Slot_Map` so that passing an ID from another backend fails with
// `Gpu_Error_Unknown_Id`.
//
// It owns its values: `destroy_v` (nil when `V` owns nothing) destroys each one
// that it doesn't hand out.
Slot_Map :: struct($K, $V: typeid) {
	map_:      handle_map.Dynamic_Handle_Map(Slot_Map_Entry(V), handle_map.Handle64) `debug:"map"`,
	tag:       u32,
	destroy_v: proc(value: ^V),
}

// The tag of the next map, of any key and value.
@(private = "file")
next_map: u32 // atomic

// An empty map, with a tag of its own. `destroy_v` (nil when `V` owns nothing)
// destroys the values the map doesn't hand out. Returns memory from
// `allocator`; free with `slot_map_destroy`.
@(require_results)
slot_map_make :: proc($K, $V: typeid, destroy_v: proc(value: ^V), allocator := context.allocator) -> Slot_Map(K, V) {
	m: Slot_Map(K, V)
	handle_map.dynamic_init(&m.map_, allocator)
	m.tag = sync.atomic_add_explicit(&next_map, 1, .Relaxed)
	m.destroy_v = destroy_v
	return m
}

slot_map_destroy :: proc(self: ^Slot_Map($K, $V)) {
	if self.destroy_v != nil {
		it := handle_map.dynamic_iterator_make(&self.map_)
		for entry, _ in handle_map.dynamic_iterate(&it) {
			self.destroy_v(&entry.value)
		}
	}
	handle_map.dynamic_destroy(&self.map_)
	self^ = {}
}

// The slot of `key`, if this map made it.
@(private = "file")
slot_map_slot :: proc(self: ^Slot_Map($K, $V), key: K) -> (slot: handle_map.Handle64, ok: bool) {
	data := Id_Data(key)
	if data.map_ != self.tag {
		return {}, false
	}
	return data.slot, true
}

// Takes ownership of `value`.
slot_map_insert :: proc(self: ^Slot_Map($K, $V), value: V) -> K {
	slot := handle_map.dynamic_add(&self.map_, Slot_Map_Entry(V){value = value})
	return K(Id_Data{slot = slot, map_ = self.tag})
}

// The entry for `key`; nil if the map has none. Borrowed: valid until the
// map changes.
slot_map_get :: proc(self: ^Slot_Map($K, $V), key: K) -> ^V {
	slot, mine := slot_map_slot(self, key)
	if !mine {
		return nil
	}
	entry, found := handle_map.dynamic_get(&self.map_, slot)
	if !found {
		return nil
	}
	return &entry.value
}

// The entry for `key`, or `Gpu_Error_Unknown_Id` naming its kind.
slot_map_require :: proc(self: ^Slot_Map($K, $V), key: K) -> (value: ^V, err: Gpu_Error) {
	value = slot_map_get(self, key)
	if value == nil {
		return nil, Gpu_Error_Unknown_Id(resource_id_kind(key))
	}
	return value, nil
}

// Fails with `Gpu_Error_Unknown_Id` if `key` isn't in this map.
slot_map_check :: proc(self: ^Slot_Map($K, $V), key: K) -> Gpu_Error {
	_, err := slot_map_require(self, key)
	return err
}

slot_map_contains_key :: proc(self: ^Slot_Map($K, $V), key: K) -> bool {
	return slot_map_get(self, key) != nil
}

// Removes the entry for `key` and hands it to the caller, who owns it; false
// if the map has none.
slot_map_remove :: proc(self: ^Slot_Map($K, $V), key: K) -> (value: V, ok: bool) {
	slot := slot_map_slot(self, key) or_return
	entry := handle_map.dynamic_get(&self.map_, slot) or_return
	value = entry.value
	entry.value = {}
	_, _ = handle_map.dynamic_remove(&self.map_, slot)
	return value, true
}

// Removes and returns the entry for `key`, which the caller then owns, or
// `Gpu_Error_Unknown_Id` naming its kind.
slot_map_take :: proc(self: ^Slot_Map($K, $V), key: K) -> (value: V, err: Gpu_Error) {
	removed, ok := slot_map_remove(self, key)
	if !ok {
		return {}, Gpu_Error_Unknown_Id(resource_id_kind(key))
	}
	return removed, nil
}

@(require_results)
slot_map_len :: proc(self: ^Slot_Map($K, $V)) -> int {
	return int(handle_map.dynamic_len(self.map_))
}

@(require_results)
slot_map_is_empty :: proc(self: ^Slot_Map($K, $V)) -> bool {
	return slot_map_len(self) == 0
}

// Destroys every value. The ids of the cleared entries name nothing after it.
slot_map_clear :: proc(self: ^Slot_Map($K, $V)) {
	// `handle_map.dynamic_clear` would reset the slots' versions, and an old id
	// would name a new entry; removing each entry keeps them.
	it := handle_map.dynamic_iterator_make(&self.map_)
	for entry, slot in handle_map.dynamic_iterate(&it) {
		value := entry.value
		entry.value = {}
		_, _ = handle_map.dynamic_remove(&self.map_, slot)
		if self.destroy_v != nil {
			self.destroy_v(&value)
		}
	}
}

// Removes each entry as it yields it. Iterate it to its end: the map is then
// empty.
Slot_Map_Drain_Iter :: struct($K, $V: typeid) {
	map_:  ^Slot_Map(K, V) `debug:"map"`, // Borrowed: valid until the iteration ends.
	index: int,
}

// Removes every entry, and returns them, each with its id; the caller owns
// each value it yields.
slot_map_drain :: proc(self: ^Slot_Map($K, $V)) -> Slot_Map_Drain_Iter(K, V) {
	return Slot_Map_Drain_Iter(K, V){map_ = self, index = 1}
}

slot_map_drain_next :: proc(it: ^Slot_Map_Drain_Iter($K, $V)) -> (key: K, value: V, ok: bool) {
	if it.index <= 0 {
		return
	}
	slots := handle_map.Dynamic_Handle_Map_Iterator(type_of(it.map_.map_)) {
		m     = &it.map_.map_,
		index = it.index,
	}
	entry, slot, found := handle_map.dynamic_iterate(&slots)
	it.index = slots.index
	if !found {
		return
	}
	key = K(Id_Data{slot = slot, map_ = it.map_.tag})
	value = entry.value
	entry.value = {}
	_, _ = handle_map.dynamic_remove(&it.map_.map_, slot)
	return key, value, true
}

// Iterates the values in slot order.
Slot_Map_Values_Iter :: struct($K, $V: typeid) {
	it: handle_map.Dynamic_Handle_Map_Iterator(handle_map.Dynamic_Handle_Map(Slot_Map_Entry(V), handle_map.Handle64)),
}

slot_map_values :: proc(self: ^Slot_Map($K, $V)) -> Slot_Map_Values_Iter(K, V) {
	return Slot_Map_Values_Iter(K, V){it = handle_map.dynamic_iterator_make(&self.map_)}
}

// The next value. Borrowed: valid until the map changes.
slot_map_values_next :: proc(it: ^Slot_Map_Values_Iter($K, $V)) -> (value: ^V, ok: bool) {
	entry, _ := handle_map.dynamic_iterate(&it.it) or_return
	return &entry.value, true
}
