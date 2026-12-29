package mln_style

import "base:runtime"
import "core:slice"

// Normalized vector tile coordinates. Each geometry coordinate represents a
// point in a bidimensional space, varying from -V...0...+V, where V is the
// maximum extent applicable.
Geometry_Coordinate :: [2]i16

Geometry_Coordinates :: [dynamic]Geometry_Coordinate

// The rings or lines of a feature's geometry, with the triangles of a
// pre-tessellated polygon.
//
// Free it with `tile_feature_geometry_collection_destroy`.
Tile_Feature_Geometry_Collection :: struct {
	rings:     [dynamic]Geometry_Coordinates, // Owned.
	// The pre-tessellated triangles of an MLT polygon feature.
	triangles: [dynamic]u32, // Owned.
}

// An empty collection whose rings are made with `allocator`.
@(require_results)
tile_feature_geometry_collection_make :: proc(allocator := context.allocator) -> Tile_Feature_Geometry_Collection {
	return {rings = make([dynamic]Geometry_Coordinates, allocator)}
}

// The triangles of a pre-tessellated polygon: three indices per
// triangle into the vertices of the rings, numbered from 0 across the
// rings in order. Empty unless the tile carried triangles. Nothing
// checks that the indices are in range. Borrows the collection.
@(require_results)
tile_feature_geometry_collection_triangles :: proc(c_: ^Tile_Feature_Geometry_Collection) -> []u32 {
	return c_.triangles[:]
}

// Sets the triangles, and frees the ones it had. Takes ownership of
// `triangles`.
tile_feature_geometry_collection_set_triangles :: proc(
	c_: ^Tile_Feature_Geometry_Collection,
	triangles: [dynamic]u32,
) {
	delete(c_.triangles)
	c_.triangles = triangles
}

// Whether the rings are equal. The triangles, a tessellation of them, don't
// count.
@(require_results)
tile_feature_geometry_collection_equal :: proc(a, b: ^Tile_Feature_Geometry_Collection) -> bool {
	if len(a.rings) != len(b.rings) {
		return false
	}
	for ring, i in a.rings {
		if !slice.equal(ring[:], b.rings[i][:]) {
			return false
		}
	}
	return true
}

// Copies the rings and the triangles. Returns memory from `allocator`; free it
// with `tile_feature_geometry_collection_destroy`.
@(require_results)
tile_feature_geometry_collection_clone :: proc(
	c_: ^Tile_Feature_Geometry_Collection,
	allocator := context.allocator,
) -> Tile_Feature_Geometry_Collection {
	rings := make([dynamic]Geometry_Coordinates, 0, len(c_.rings), allocator)
	for ring in c_.rings {
		append(&rings, slice.clone_to_dynamic(ring[:], allocator))
	}
	triangles: [dynamic]u32
	if len(c_.triangles) != 0 {
		triangles = slice.clone_to_dynamic(c_.triangles[:], allocator)
	}
	return {rings = rings, triangles = triangles}
}

// Frees the rings and the triangles.
tile_feature_geometry_collection_destroy :: proc(c_: ^Tile_Feature_Geometry_Collection) {
	for ring in c_.rings {
		delete(ring)
	}
	delete(c_.rings)
	delete(c_.triangles)
	c_^ = {}
}

// The empty map that the default `properties` borrows.
@(private = "file", rodata)
empty_properties := Property_Map{}

// The empty collection that the default `geometries` borrows.
@(private = "file", rodata)
empty_geometries := Tile_Feature_Geometry_Collection{}

// A feature as expressions and buckets read it: a view of a tile's
// feature (`mln_engine`'s tile `Feature`), or a feature made for evaluating
// an expression. Reading a value never fails: a reader whose data can be
// malformed checks it when it makes the view.
//
// An implementation embeds this interface (`geometry_tile_feature:
// Geometry_Tile_Feature`) and finds itself with `container_of`. Callers use the
// `geometry_tile_feature_*` procs, which supply the defaults of nil slots.
Geometry_Tile_Feature :: struct {
	vtable: ^Geometry_Tile_Feature_VTable,
}

Geometry_Tile_Feature_VTable :: struct {
	feature_type:   proc(f: ^Geometry_Tile_Feature) -> Feature_Type,
	// The value of the property `key`, borrowed from the feature; not ok
	// for none or a null value.
	value_ref:      proc(f: ^Geometry_Tile_Feature, key: string) -> (value: Value_Ref, ok: bool),
	// nil: a copy of what `value_ref` returns.
	value:          proc(
		f: ^Geometry_Tile_Feature,
		key: string,
		allocator: runtime.Allocator,
	) -> (
		value: Feature_Value,
		ok: bool,
	),
	// nil: an empty map.
	properties:     proc(f: ^Geometry_Tile_Feature) -> ^Property_Map,
	// nil: a copy of what `properties` returns.
	own_properties: proc(f: ^Geometry_Tile_Feature, allocator: runtime.Allocator) -> Property_Map,
	// nil: `Identifier_Null`.
	id:             proc(f: ^Geometry_Tile_Feature, allocator: runtime.Allocator) -> Identifier,
	// nil: an empty collection.
	geometries:     proc(f: ^Geometry_Tile_Feature) -> (geometries: ^Tile_Feature_Geometry_Collection, err: Error),
	// nil: none.
	whole_polygons: proc(f: ^Geometry_Tile_Feature) -> ^Tile_Feature_Geometry_Collection,
}

@(require_results)
geometry_tile_feature_feature_type :: proc(f: ^Geometry_Tile_Feature) -> Feature_Type {
	return f.vtable.feature_type(f)
}

// The value of the property `key`, borrowed from the feature; not ok for
// none or a null value.
@(require_results)
geometry_tile_feature_value_ref :: proc(f: ^Geometry_Tile_Feature, key: string) -> (value: Value_Ref, ok: bool) {
	return f.vtable.value_ref(f, key)
}

// `geometry_tile_feature_value_ref`, owned. Returns memory from `allocator`;
// free it with `feature_value_destroy`.
@(require_results)
geometry_tile_feature_value :: proc(
	f: ^Geometry_Tile_Feature,
	key: string,
	allocator := context.allocator,
) -> (
	value: Feature_Value,
	ok: bool,
) {
	if f.vtable.value != nil {
		return f.vtable.value(f, key, allocator)
	}
	borrowed := geometry_tile_feature_value_ref(f, key) or_return
	return feature_value_from_value_ref(borrowed, allocator), true
}

// The feature's properties; empty by default. A view that decodes its
// properties on demand returns them in temp memory; else they are borrowed from
// the feature.
@(require_results)
geometry_tile_feature_properties :: proc(f: ^Geometry_Tile_Feature) -> ^Property_Map {
	if f.vtable.properties != nil {
		return f.vtable.properties(f)
	}
	return &empty_properties
}

// `geometry_tile_feature_properties`, owned. Returns memory from `allocator`;
// free it with `sorted_map_destroy`.
@(require_results)
geometry_tile_feature_own_properties :: proc(
	f: ^Geometry_Tile_Feature,
	allocator := context.allocator,
) -> Property_Map {
	if f.vtable.own_properties != nil {
		return f.vtable.own_properties(f, allocator)
	}
	return value_object_clone(geometry_tile_feature_properties(f), allocator)
}

// The feature's id; `Identifier_Null` by default. Returns memory from
// `allocator`; free it with `identifier_destroy`.
@(require_results)
geometry_tile_feature_id :: proc(f: ^Geometry_Tile_Feature, allocator := context.allocator) -> Identifier {
	if f.vtable.id != nil {
		return f.vtable.id(f, allocator)
	}
	return Identifier_Null{}
}

// The feature's geometries; empty by default. A view that decodes its geometry
// on demand returns it in temp memory, and fails for a geometry it can't
// decode; else it is borrowed from the
// feature. The error lives in temp memory.
geometry_tile_feature_geometries :: proc(
	f: ^Geometry_Tile_Feature,
) -> (
	geometries: ^Tile_Feature_Geometry_Collection,
	err: Error,
) {
	if f.vtable.geometries != nil {
		return f.vtable.geometries(f)
	}
	return &empty_geometries, nil
}

// A polygon feature's geometries with each polygon whole, in the
// tile's units and past the tile's buffer, where the tile was cut
// through it from a larger area: what a layout lays out over a whole
// polygon, such as a roof, then comes out the same in each tile that
// holds a part of it. A polygon too large for a tile's coordinates is
// the tile's part of it, as in `geometry_tile_feature_geometries`.
// nil by default: for a feature of another type, and for a tile
// that holds its features as its source gave them. Borrowed from the
// feature, or in temp memory where the view makes them.
@(require_results)
geometry_tile_feature_whole_polygons :: proc(f: ^Geometry_Tile_Feature) -> ^Tile_Feature_Geometry_Collection {
	if f.vtable.whole_polygons != nil {
		return f.vtable.whole_polygons(f)
	}
	return nil
}
