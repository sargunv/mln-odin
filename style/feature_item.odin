package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"
import geo_types "mln:third_party/geo_types"
@(require) import mln_wire "mln:wire"

// A feature's id: none, a number or a string.
//
// Owns its string: free it with `identifier_destroy`.
// derive(Wire)
Identifier :: union #no_nil {
	Identifier_Null,
	u64,
	i64,
	f64,
	string,
}

Identifier_Null :: struct {}

// The id a feature takes from the value of its property that a source's
// `promoteId` names: a string or a number as it is, a boolean as 1 or 0, and
// none for anything else. `value` is nil for a feature without the property.
// Returns memory from `allocator`; free it with `identifier_destroy`.
@(require_results)
identifier_promoted :: proc(value: ^Feature_Value, allocator := context.allocator) -> Identifier {
	if value == nil {
		return Identifier_Null{}
	}
	switch v in value {
	case string:
		return strings.clone(v, allocator)
	case u64:
		return v
	case i64:
		return v
	case f64:
		return v
	case bool:
		return u64(v)
	case Feature_Value_Null, [dynamic]Feature_Value, ^Value_Object:
		return Identifier_Null{}
	}
	return {}
}

// Returns memory from `allocator`; free it with `identifier_destroy`.
@(require_results)
identifier_clone :: proc(id: ^Identifier, allocator := context.allocator) -> Identifier {
	if s, ok := id.(string); ok {
		return strings.clone(s, allocator)
	}
	return id^
}

// Frees the string, which came from `allocator`.
identifier_destroy :: proc(id: ^Identifier, allocator := context.allocator) {
	if s, ok := id.(string); ok {
		delete(s, allocator)
	}
	id^ = Identifier_Null{}
}

// Whether both are the same variant with an equal value. NaN is unequal to
// itself.
@(require_results)
identifier_equal :: proc(a, b: ^Identifier) -> bool {
	switch x in a {
	case Identifier_Null:
		_, ok := b.(Identifier_Null)
		return ok
	case u64:
		y, ok := b.(u64)
		return ok && x == y
	case i64:
		y, ok := b.(i64)
		return ok && x == y
	case f64:
		y, ok := b.(f64)
		return ok && x == y
	case string:
		y, ok := b.(string)
		return ok && x == y
	}
	return false
}

// The one property map that the features cut from one source feature share.
// Make one with `shared_property_map_create`; the last `support.arc_release`
// destroys the map. Crosses threads.
Shared_Property_Map :: struct {
	using arc:    support.Arc,
	property_map: Property_Map, // Owned.
}

// One strong reference to `property_map`, which it takes ownership of. Returns
// memory from `allocator`; release it with `support.arc_release`.
@(require_results)
shared_property_map_create :: proc(
	property_map: Property_Map,
	allocator := context.allocator,
) -> ^Shared_Property_Map {
	return support.arc_create(Shared_Property_Map{property_map = property_map}, proc(self: ^Shared_Property_Map) {
			sorted_map_destroy(&self.property_map)
		}, allocator)
}

// The `destroy_p` of a `Feature(T, ^Shared_Property_Map)`: releases the
// feature's reference to its properties.
shared_property_map_release :: proc(properties: ^^Shared_Property_Map) {
	support.arc_release(properties^)
	properties^ = nil
}

// The `clone_p` of a `Feature(T, ^Shared_Property_Map)` for `feature_clone`:
// another strong reference to the same map, whatever `allocator` is.
@(require_results)
shared_property_map_retain :: proc(
	properties: ^^Shared_Property_Map,
	allocator: runtime.Allocator,
) -> ^Shared_Property_Map {
	return support.arc_clone(properties^)
}

// The `equal_p` of a `Feature(T, ^Shared_Property_Map)` for `feature_equal`:
// whether the maps are equal. Nil is an empty one.
@(require_results)
shared_property_map_equal :: proc(a, b: ^^Shared_Property_Map) -> bool {
	empty: Property_Map
	x := &a^.property_map if a^ != nil else &empty
	y := &b^.property_map if b^ != nil else &empty
	return sorted_map_equal(x, y, feature_value_equal)
}

Property_Map :: Value_Object

// A feature: its geometry, properties and id.
//
// `geometry` is nil for a feature without one, as for a GeoJSON feature
// whose geometry is `null`.
//
// `P` holds the properties. Features that share one property map, as the
// features a GeoJSON source's tiles cut from one source feature do, hold a
// `^Shared_Property_Map` (a strong reference). Most others are a
// `Feature(f64, Property_Map)`.
//
// A feature owns its geometry, properties and id, the geometry and id from one
// allocator: free it with `feature_destroy`.
// derive(Wire)
Feature :: struct($T: typeid, $P: typeid) {
	geometry:   Maybe(geo_types.Geometry(T)) `wire:"with=mln_wire.maybe"`, // Owned.
	properties: P, // Owned.
	id:         Identifier, // Owned.
	// Destroys a coordinate; nil when `T` owns nothing. Nothing calls it.
	destroy_t:  proc(coord: ^T) `wire:"skip"`,
	// Destroys the properties; nil when `P` owns nothing.
	destroy_p:  proc(properties: ^P) `wire:"skip"`,
}

// A feature without a geometry or an id. Its properties are `default_p()`, or
// the zero value when `default_p` is nil.
@(require_results)
feature_default :: proc(
	$T, $P: typeid,
	destroy_t: proc(coord: ^T),
	destroy_p: proc(properties: ^P),
	default_p: proc() -> P = nil,
) -> Feature(T, P) {
	return Feature(T, P) {
		properties = default_p() if default_p != nil else P{},
		id = Identifier_Null{},
		destroy_t = destroy_t,
		destroy_p = destroy_p,
	}
}

// A feature of `geometry` without properties or an id. Takes ownership of
// `geometry`. Returns memory from `allocator`; free it with `feature_destroy`.
@(require_results)
feature_make :: proc(
	geometry: geo_types.Geometry($T),
	destroy_t: proc(coord: ^T),
	destroy_p: proc(properties: ^Property_Map),
	allocator := context.allocator,
) -> Feature(T, Property_Map) {
	return Feature(T, Property_Map) {
		geometry = geometry,
		properties = value_object_make(allocator),
		id = Identifier_Null{},
		destroy_t = destroy_t,
		destroy_p = destroy_p,
	}
}

// A copy of `f`, whose properties `clone_p` copies (nil: a plain copy, which
// shares what they hold). Returns memory from `allocator`; free it with
// `feature_destroy`.
@(require_results)
feature_clone :: proc(
	f: ^Feature($T, $P),
	clone_p: proc(properties: ^P, allocator: runtime.Allocator) -> P = nil,
	allocator := context.allocator,
) -> Feature(T, P) {
	copied := Feature(T, P) {
		destroy_t = f.destroy_t,
		destroy_p = f.destroy_p,
	}
	if geometry, ok := &f.geometry.?; ok {
		copied.geometry = geo_types.geometry_clone(geometry, allocator)
	}
	copied.properties = clone_p(&f.properties, allocator) if clone_p != nil else f.properties
	copied.id = identifier_clone(&f.id, allocator)
	return copied
}

// Frees the geometry, the properties (through `destroy_p`) and the id, which
// came from `allocator`.
feature_destroy :: proc(f: ^Feature($T, $P), allocator := context.allocator) {
	if geometry, ok := &f.geometry.?; ok {
		geo_types.geometry_destroy(geometry)
	}
	if f.destroy_p != nil {
		f.destroy_p(&f.properties)
	}
	identifier_destroy(&f.id, allocator)
	f^ = {}
}

// Whether the geometries, the properties (by `equal_p`) and the ids are equal.
@(require_results)
feature_equal :: proc(a, b: ^Feature($T, $P), equal_p: proc(a, b: ^P) -> bool) -> bool {
	x, x_ok := &a.geometry.?
	y, y_ok := &b.geometry.?
	if x_ok != y_ok || (x_ok && !geo_types.geometry_equal(x, y)) {
		return false
	}
	return equal_p(&a.properties, &b.properties) && identifier_equal(&a.id, &b.id)
}
