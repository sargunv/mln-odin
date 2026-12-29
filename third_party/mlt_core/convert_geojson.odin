package mln_third_party_mlt_core

import "core:mem"
import "core:slice"

import "mln:support"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

// `GeoJSON` -like data to represent decoded MLT data with i32 coordinates.

// `GeoJSON` `Feature_Collection`
//
// Owns its type name and its features, all from `allocator`; free it with
// `feature_collection_destroy`.
Feature_Collection :: struct {
	ty:        string, // Owned. Serialized as `type`.
	features:  [dynamic]Feature, // Owned.
	allocator: mem.Allocator,
}

// `GeoJSON` `Feature`
//
// Owned by its `Feature_Collection`, whose allocator holds everything it
// points at; free a lone one with `feature_destroy`.
Feature :: struct {
	geometry:   geo_types.Geometry(i32), // Owned.
	// The z of each stored vertex in vertex order, written as the third value
	// of each position. Owned; nil without z values.
	z:          Maybe([dynamic]i32),
	id:         Maybe(u64),
	// The members sorted by key (byte order), each key once; keep it so with
	// `feature_properties_insert`. Owned: keys and values from the collection's
	// allocator.
	properties: serde_json.Object,
	ty:         string, // Owned. Serialized as `type`.
}

// Frees the type name and the features.
feature_collection_destroy :: proc(self: ^Feature_Collection) {
	delete(self.ty, self.allocator)
	support.destroy_list(&self.features, feature_destroy, self.allocator)
	self^ = {}
}

// Frees everything `self` owns, which came from `allocator`.
feature_destroy :: proc(self: ^Feature, allocator := context.allocator) {
	geo_types.geometry_destroy(&self.geometry)
	if z, ok := self.z.?; ok {
		delete(z)
	}
	serde_json.object_destroy(&self.properties, allocator)
	delete(self.ty, allocator)
	self^ = {}
}

// Sets member `key` to `value`, keeping the members sorted by key. A new key
// goes in its place; a key the map has keeps its member (and its key, so `key`
// is freed) and takes the new value. Takes ownership of `key` and `value`,
// which come from the object's allocator. Returns the value it replaced, which
// the caller now owns (free it with `serde_json.value_destroy`).
feature_properties_insert :: proc(
	properties: ^serde_json.Object,
	key: string,
	value: serde_json.Value,
) -> (
	old: serde_json.Value,
	replaced: bool,
) {
	i, found := slice.binary_search_by(properties[:], key, proc(m: serde_json.Member, key: string) -> slice.Ordering {
		if m.key < key {
			return .Less
		}
		if m.key > key {
			return .Greater
		}
		return .Equal
	})
	if found {
		old = properties[i].value
		properties[i].value = value
		delete(key, properties.allocator)
		return old, true
	}
	inject_at(properties, i, serde_json.Member{key, value})
	return nil, false
}
