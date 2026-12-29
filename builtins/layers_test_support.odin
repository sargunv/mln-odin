#+test
package mln_builtins

// What the layers' tests share: resources over a GPU to upload to, and
// features and geometries to lay out.

import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"

// Runs `f` with `t`, resources over a fake GPU, which it then tears down, and
// `data`, if there is one.
@(private)
with_resources :: proc {
	with_resources_plain,
	with_resources_data,
}

@(private)
with_resources_plain :: proc(t: ^testing.T, f: proc(t: ^testing.T, res: ^mln_engine.Resources)) {
	with_resources_data(
		t,
		proc(t: ^testing.T, res: ^mln_engine.Resources, f: proc(t: ^testing.T, res: ^mln_engine.Resources)) {f(
				t,
				res,
			)},
		f,
	)
}

@(private)
with_resources_data :: proc(t: ^testing.T, f: proc(t: ^testing.T, res: ^mln_engine.Resources, data: $D), data: D) {
	Captures :: struct {
		t:    ^testing.T,
		f:    proc(t: ^testing.T, res: ^mln_engine.Resources, data: D),
		data: D,
	}
	captures := Captures{t, f, data}
	mln_engine.resources_with_test_resources(proc(res: ^mln_engine.Resources, captures: ^Captures) {
			captures.f(captures.t, res, captures.data)
		}, &captures)
}

// The geometry of these rings or lines, each point an `{x, y}`. Borrows
// `rings`. Returns memory from `allocator`; free it with
// `mln_style.tile_feature_geometry_collection_destroy`.
@(private)
@(require_results)
collection :: proc(rings: [][][2]i16, allocator := context.allocator) -> mln_style.Tile_Feature_Geometry_Collection {
	result := make([dynamic]mln_style.Geometry_Coordinates, 0, len(rings), allocator)
	for ring in rings {
		coordinates := make(mln_style.Geometry_Coordinates, 0, len(ring), allocator)
		append(&coordinates, ..ring)
		append(&result, coordinates)
	}
	return mln_style.Tile_Feature_Geometry_Collection{rings = result}
}

// The closed ring of the rectangle from `(x0, y0)` to `(x1, y1)`. Returns
// memory from `allocator`; free it with
// `mln_style.tile_feature_geometry_collection_destroy`.
@(private)
@(require_results)
square :: proc(x0, y0, x1, y1: i16, allocator := context.allocator) -> mln_style.Tile_Feature_Geometry_Collection {
	return collection({{{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}, {x0, y0}}}, allocator)
}

// A feature of a type, properties and geometry.
//
// Make it with `test_feature_make`, which sets the vtable of
// `geometry_tile_feature`, and free it with `test_feature_destroy`.
@(private)
Test_Feature :: struct {
	geometry_tile_feature: mln_style.Geometry_Tile_Feature,
	kind:                  mln_style.Feature_Type,
	// Owned. Its keys and values come from its own allocator: a test inserts
	// `strings.clone(key, feature.properties.allocator)`.
	properties:            mln_style.Property_Map,
	geometry:              mln_style.Tile_Feature_Geometry_Collection, // Owned.
}

// A feature of `kind` without properties. Copies `geometry`. Returns memory
// from `allocator`; free it with `test_feature_destroy`.
@(private)
@(require_results)
test_feature_make :: proc(
	kind: mln_style.Feature_Type,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	allocator := context.allocator,
) -> Test_Feature {
	return {
		geometry_tile_feature = {vtable = &test_feature_vtable},
		kind = kind,
		properties = mln_style.value_object_make(allocator),
		geometry = mln_style.tile_feature_geometry_collection_clone(geometry, allocator),
	}
}

@(private)
test_feature_destroy :: proc(self: ^Test_Feature) {
	mln_style.sorted_map_destroy(&self.properties)
	mln_style.tile_feature_geometry_collection_destroy(&self.geometry)
	self^ = {}
}

@(private = "file", rodata)
test_feature_vtable := mln_style.Geometry_Tile_Feature_VTable {
	feature_type = test_feature_feature_type,
	value_ref    = test_feature_value_ref,
	geometries   = test_feature_geometries,
}

@(private = "file")
test_feature_feature_type :: proc(f: ^mln_style.Geometry_Tile_Feature) -> mln_style.Feature_Type {
	return container_of(f, Test_Feature, "geometry_tile_feature").kind
}

@(private = "file")
test_feature_value_ref :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	key: string,
) -> (
	value: mln_style.Value_Ref,
	ok: bool,
) {
	self := container_of(f, Test_Feature, "geometry_tile_feature")
	property := mln_style.sorted_map_get(&self.properties, key) or_return
	return mln_style.value_ref_from_value(property), true
}

// The feature's geometry, borrowed.
@(private = "file")
test_feature_geometries :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
) -> (
	geometries: ^mln_style.Tile_Feature_Geometry_Collection,
	err: mln_style.Error,
) {
	return &container_of(f, Test_Feature, "geometry_tile_feature").geometry, nil
}
