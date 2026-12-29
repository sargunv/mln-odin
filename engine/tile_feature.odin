package mln_engine

import "base:runtime"
import "core:fmt"
import "core:strings"
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"

// The value of a number as an `f64`; not ok for any other value.
@(require_results)
numeric_value_f64 :: proc(value: ^mln_style.Feature_Value) -> (number: f64, ok: bool) {
	#partial switch v in value {
	case u64:
		return f64(v), true
	case i64:
		return f64(v), true
	case f64:
		return v, true
	}
	return
}

// The text that names the feature with this ID, or not ok for no ID. A
// number's text is its shortest decimal form, with no `+` in an exponent
// (`1e21`), as the C API's feature IDs are compared. Returns memory from
// `allocator`.
@(require_results)
feature_id_to_string :: proc(id: ^mln_style.Identifier, allocator := context.allocator) -> (text: string, ok: bool) {
	switch value in id {
	case mln_style.Identifier_Null:
		return "", false
	case string:
		return strings.clone(value, allocator), true
	case u64:
		return fmt.aprintf("%d", value, allocator = allocator), true
	case i64:
		return fmt.aprintf("%d", value, allocator = allocator), true
	case f64:
		digits := mln_style.to_string_double(value, context.temp_allocator)
		if before, after, found := support.split_once(digits, "e+"); found {
			return strings.concatenate({before, "e", after}, allocator), true
		}
		return strings.clone(digits, allocator), true
	}
	return
}

// A GeoJSON feature (`mln_style.Feature`) plus the source, source layer, style
// layer and feature state a query fills in. `geometry` is nil for a null
// geometry.
//
// A literal needs its `allocator`. Free it with `tile_feature_destroy`.
Tile_Feature :: struct {
	geometry:     Maybe(geo_types.Geometry(f64)), // Owned.
	properties:   mln_style.Property_Map, // Owned.
	id:           mln_style.Identifier, // Owned.
	source:       string, // Owned.
	// The source layer a vector tile feature came from. Empty for sources
	// without source layers, such as GeoJSON. Owned.
	source_layer: string,
	// The style layer a rendered-feature query matched. A feature that
	// several layers render is returned once per layer. Empty for features
	// from a source-feature query. Owned.
	layer:        string,
	state:        mln_style.Property_Map, // Owned.
	allocator:    runtime.Allocator,
}

// A deep copy. Returns memory from `allocator`; free it with
// `tile_feature_destroy`.
@(require_results)
tile_feature_clone :: proc(self: ^Tile_Feature, allocator := context.allocator) -> Tile_Feature {
	copied := Tile_Feature {
		allocator = allocator,
	}
	if geometry, ok := &self.geometry.?; ok {
		copied.geometry = geo_types.geometry_clone(geometry, allocator)
	}
	copied.properties = mln_style.value_object_clone(&self.properties, allocator)
	copied.id = mln_style.identifier_clone(&self.id, allocator)
	copied.source = strings.clone(self.source, allocator)
	copied.source_layer = strings.clone(self.source_layer, allocator)
	copied.layer = strings.clone(self.layer, allocator)
	copied.state = mln_style.value_object_clone(&self.state, allocator)
	return copied
}

// Frees its fields in declaration order.
tile_feature_destroy :: proc(self: ^Tile_Feature) {
	if geometry, ok := &self.geometry.?; ok {
		geo_types.geometry_destroy(geometry)
	}
	destroy_property_map(&self.properties, self.allocator)
	mln_style.identifier_destroy(&self.id, self.allocator)
	delete(self.source, self.allocator)
	delete(self.source_layer, self.allocator)
	delete(self.layer, self.allocator)
	destroy_property_map(&self.state, self.allocator)
	self^ = {}
}

// Frees `properties` with its keys and values, which came from `allocator`. A
// `Property_Map` read from the wire has no destroy procs of its own, so it goes
// as the value it is (`mln_style.feature_value_destroy`).
@(private = "file")
destroy_property_map :: proc(properties: ^mln_style.Property_Map, allocator: runtime.Allocator) {
	value := mln_style.Feature_Value(properties^)
	mln_style.feature_value_destroy(&value, allocator)
	properties^ = {}
}

// The `destroy_p` of a `mln_style.Feature` that holds its properties by value.
@(private)
feature_properties_destroy :: proc(properties: ^mln_style.Property_Map) {
	mln_style.sorted_map_destroy(properties)
}

// Whether every field is equal.
@(require_results)
tile_feature_equal :: proc(a, b: ^Tile_Feature) -> bool {
	x, x_ok := &a.geometry.?
	y, y_ok := &b.geometry.?
	if x_ok != y_ok || (x_ok && !geo_types.geometry_equal(x, y)) {
		return false
	}
	return(
		mln_style.sorted_map_equal(&a.properties, &b.properties, mln_style.feature_value_equal) &&
		mln_style.identifier_equal(&a.id, &b.id) &&
		a.source == b.source &&
		a.source_layer == b.source_layer &&
		a.layer == b.layer &&
		mln_style.sorted_map_equal(&a.state, &b.state, mln_style.feature_value_equal) \
	)
}

// `f` with no source, layers or state. Takes ownership of `f`, whose memory
// came from `allocator`; free the result with `tile_feature_destroy`.
@(require_results)
tile_feature_from_feature :: proc(
	f: mln_style.Feature(f64, mln_style.Property_Map),
	allocator := context.allocator,
) -> Tile_Feature {
	return {
		geometry = f.geometry,
		properties = f.properties,
		id = f.id,
		state = mln_style.value_object_make(allocator),
		allocator = allocator,
	}
}

// The GeoJSON feature base. Returns memory from `allocator`; free it with
// `mln_style.feature_destroy`.
@(require_results)
tile_feature_to_geojson_feature :: proc(
	self: ^Tile_Feature,
	allocator := context.allocator,
) -> mln_style.Feature(f64, mln_style.Property_Map) {
	feature_ := mln_style.Feature(f64, mln_style.Property_Map) {
		destroy_p = feature_properties_destroy,
	}
	if geometry, ok := &self.geometry.?; ok {
		feature_.geometry = geo_types.geometry_clone(geometry, allocator)
	}
	feature_.properties = mln_style.value_object_clone(&self.properties, allocator)
	feature_.id = mln_style.identifier_clone(&self.id, allocator)
	return feature_
}
