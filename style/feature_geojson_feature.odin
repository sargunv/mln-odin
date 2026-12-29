package mln_style

import "base:runtime"

// A `Geometry_Tile_Feature` view of a GeoJSON feature, with its geometry in
// the coordinates of a tile, or none. Borrows the feature, which must
// outlive it; owns its geometry: free it with `geo_json_feature_destroy`.
// Pass `&view.geometry_tile_feature` where a `^Geometry_Tile_Feature` is
// expected.
Geo_JSON_Feature :: struct {
	geometry_tile_feature: Geometry_Tile_Feature,
	feature:               ^Feature(f64, Property_Map), // Borrowed: valid until the view is destroyed.
	geometry:              Tile_Feature_Geometry_Collection, // Owned.
}

@(private = "file", rodata)
geo_json_feature_vtable := Geometry_Tile_Feature_VTable {
	feature_type = geo_json_feature_feature_type,
	value_ref    = geo_json_feature_value_ref,
	properties   = geo_json_feature_properties,
	id           = geo_json_feature_id,
	geometries   = geo_json_feature_geometries,
}

// The view without a geometry; its empty geometry is made with
// `allocator`.
@(private)
@(require_results)
geo_json_feature_make :: proc(
	feature: ^Feature(f64, Property_Map),
	allocator := context.allocator,
) -> Geo_JSON_Feature {
	return {
		geometry_tile_feature = {vtable = &geo_json_feature_vtable},
		feature = feature,
		geometry = tile_feature_geometry_collection_make(allocator),
	}
}

// The view with its geometry in `canonical`'s coordinates, made with
// `allocator`.
@(private)
@(require_results)
geo_json_feature_with_canonical :: proc(
	feature: ^Feature(f64, Property_Map),
	canonical: Canonical_Tile_ID,
	allocator := context.allocator,
) -> Geo_JSON_Feature {
	geometry: Tile_Feature_Geometry_Collection
	if g, ok := &feature.geometry.?; ok {
		geometry = convert_geometry_to_tile(g, canonical, allocator)
	} else {
		geometry = tile_feature_geometry_collection_make(allocator)
	}
	return {geometry_tile_feature = {vtable = &geo_json_feature_vtable}, feature = feature, geometry = geometry}
}

// The view with its geometry in `params`' canonical tile of Web Mercator's
// world square when it names one, whatever world `params` names; without a
// geometry otherwise. Its geometry is made with `allocator`.
@(require_results)
geo_json_feature_placed :: proc(
	feature: ^Feature(f64, Property_Map),
	params: Evaluation_Context,
	allocator := context.allocator,
) -> Geo_JSON_Feature {
	if params.canonical != nil {
		return geo_json_feature_with_canonical(feature, params.canonical^, allocator)
	}
	return geo_json_feature_make(feature, allocator)
}

// Frees the geometry.
geo_json_feature_destroy :: proc(f: ^Geo_JSON_Feature) {
	tile_feature_geometry_collection_destroy(&f.geometry)
	f^ = {}
}

@(private = "file")
geo_json_feature_feature_type :: proc(f: ^Geometry_Tile_Feature) -> Feature_Type {
	self := container_of(f, Geo_JSON_Feature, "geometry_tile_feature")
	geometry, _ := &self.feature.geometry.?
	return to_feature_type(geometry)
}

@(private = "file")
geo_json_feature_properties :: proc(f: ^Geometry_Tile_Feature) -> ^Property_Map {
	self := container_of(f, Geo_JSON_Feature, "geometry_tile_feature")
	return &self.feature.properties
}

@(private = "file")
geo_json_feature_id :: proc(f: ^Geometry_Tile_Feature, allocator: runtime.Allocator) -> Identifier {
	self := container_of(f, Geo_JSON_Feature, "geometry_tile_feature")
	return identifier_clone(&self.feature.id, allocator)
}

@(private = "file")
geo_json_feature_value_ref :: proc(f: ^Geometry_Tile_Feature, key: string) -> (value: Value_Ref, ok: bool) {
	self := container_of(f, Geo_JSON_Feature, "geometry_tile_feature")
	property := sorted_map_get(&self.feature.properties, key) or_return
	return value_ref_from_value(property), true
}

@(private = "file")
geo_json_feature_geometries :: proc(
	f: ^Geometry_Tile_Feature,
) -> (
	geometries: ^Tile_Feature_Geometry_Collection,
	err: Error,
) {
	self := container_of(f, Geo_JSON_Feature, "geometry_tile_feature")
	return &self.geometry, nil
}
