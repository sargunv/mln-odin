package mln_engine

import "base:runtime"
import "core:strings"
import mln_style "mln:style"

// Queries of the features a map shows and its sources hold: their options,
// the screen geometry of a rendered-feature query (query_geometry.odin) and
// the index of a tile's features that it searches
// (query_feature_index.odin).

// The options of a query of the rendered features.
//
// The zero value asks for every layer, unfiltered. Free it with
// `rendered_query_options_destroy`.
Rendered_Query_Options :: struct {
	// The ids of the layers to include in the query.
	layer_ids: Maybe([dynamic]string), // Owned, with the strings.
	filter:    Maybe(mln_style.Filter), // Owned.
	// What `layer_ids` and its strings are from.
	allocator: runtime.Allocator,
}

// Takes ownership of `layer_ids`, whose array and strings must come from
// `allocator`, and of `filter`.
@(require_results)
rendered_query_options_make :: proc(
	layer_ids: Maybe([dynamic]string),
	filter: Maybe(mln_style.Filter),
	allocator := context.allocator,
) -> Rendered_Query_Options {
	return {layer_ids = layer_ids, filter = filter, allocator = allocator}
}

// Returns memory from `allocator`; free it with
// `rendered_query_options_destroy`.
@(require_results)
rendered_query_options_clone :: proc(
	self: ^Rendered_Query_Options,
	allocator := context.allocator,
) -> Rendered_Query_Options {
	copied: Rendered_Query_Options
	copied.allocator = allocator
	if layer_ids, ok := &self.layer_ids.?; ok {
		copied.layer_ids = strings_clone(layer_ids[:], allocator)
	}
	if filter, ok := &self.filter.?; ok {
		copied.filter = mln_style.filter_clone(filter, allocator)
	}
	return copied
}

rendered_query_options_destroy :: proc(self: ^Rendered_Query_Options) {
	if layer_ids, ok := &self.layer_ids.?; ok {
		strings_destroy(layer_ids)
	}
	if filter, ok := &self.filter.?; ok {
		mln_style.filter_destroy(filter)
	}
	self^ = {}
}

// The options of a query of a source's features.
//
// The zero value asks for every source layer, unfiltered. Free it with
// `source_query_options_destroy`.
Source_Query_Options :: struct {
	// Required for a vector source, ignored for a GeoJSON source.
	source_layers: Maybe([dynamic]string), // Owned, with the strings.
	filter:        Maybe(mln_style.Filter), // Owned.
	// What `source_layers` and its strings are from.
	allocator:     runtime.Allocator,
}

// Takes ownership of `source_layers`, whose array and strings must come from
// `allocator`, and of `filter`.
@(require_results)
source_query_options_make :: proc(
	source_layers: Maybe([dynamic]string),
	filter: Maybe(mln_style.Filter),
	allocator := context.allocator,
) -> Source_Query_Options {
	return {source_layers = source_layers, filter = filter, allocator = allocator}
}

source_query_options_destroy :: proc(self: ^Source_Query_Options) {
	if source_layers, ok := &self.source_layers.?; ok {
		strings_destroy(source_layers)
	}
	if filter, ok := &self.filter.?; ok {
		mln_style.filter_destroy(filter)
	}
	self^ = {}
}

// The result of `renderer_query_feature_extensions`: a value or a feature
// collection. The zero value is a null value.
//
// Owns what it holds, all from one allocator: free it with
// `feature_extension_value_destroy`, copy it with
// `feature_extension_value_clone`, compare two with
// `feature_extension_value_equal`.
Feature_Extension_Value :: union #no_nil {
	Feature_Extension_Value_Value,
	// The features of a collection.
	[dynamic]mln_style.Feature(f64, mln_style.Property_Map), // Owned.
}

// A struct, as the value is itself a union, whose variants would be
// `Feature_Extension_Value`'s.
Feature_Extension_Value_Value :: struct {
	feature_value: mln_style.Feature_Value, // Owned.
}

// Returns memory from `allocator`; free it with
// `feature_extension_value_destroy`.
@(require_results)
feature_extension_value_clone :: proc(
	self: ^Feature_Extension_Value,
	allocator := context.allocator,
) -> Feature_Extension_Value {
	switch &value in self {
	case Feature_Extension_Value_Value:
		return Feature_Extension_Value_Value{mln_style.feature_value_clone(&value.feature_value, allocator)}
	case [dynamic]mln_style.Feature(f64, mln_style.Property_Map):
		features := make([dynamic]mln_style.Feature(f64, mln_style.Property_Map), 0, len(value), allocator)
		for &feature_ in value {
			append(&features, mln_style.feature_clone(&feature_, mln_style.value_object_clone, allocator))
		}
		return features
	}
	return {}
}

// Frees what `self` owns, which came from `allocator`.
feature_extension_value_destroy :: proc(self: ^Feature_Extension_Value, allocator := context.allocator) {
	switch &value in self {
	case Feature_Extension_Value_Value:
		mln_style.feature_value_destroy(&value.feature_value, allocator)
	case [dynamic]mln_style.Feature(f64, mln_style.Property_Map):
		for &feature_ in value {
			mln_style.feature_destroy(&feature_, allocator)
		}
		delete(value)
	}
	self^ = {}
}

// Whether both are the same variant with equal contents.
@(require_results)
feature_extension_value_equal :: proc(a, b: ^Feature_Extension_Value) -> bool {
	switch &x in a {
	case Feature_Extension_Value_Value:
		y, ok := &b.(Feature_Extension_Value_Value)
		return ok && mln_style.feature_value_equal(&x.feature_value, &y.feature_value)
	case [dynamic]mln_style.Feature(f64, mln_style.Property_Map):
		y, ok := &b.([dynamic]mln_style.Feature(f64, mln_style.Property_Map))
		if !ok || len(x) != len(y) {
			return false
		}
		for &feature_, i in x {
			if !mln_style.feature_equal(&feature_, &y[i], properties_equal) {
				return false
			}
		}
		return true
	}
	return false
}

// The `equal_p` of `mln_style.feature_equal`.
@(private = "file")
properties_equal :: proc(a, b: ^mln_style.Property_Map) -> bool {
	return mln_style.sorted_map_equal(a, b, mln_style.feature_value_equal)
}

// A copy of `self` and its strings. Returns memory from `allocator`; free it
// with `strings_destroy`.
@(private = "file")
strings_clone :: proc(list: []string, allocator: runtime.Allocator) -> [dynamic]string {
	copied := make([dynamic]string, 0, len(list), allocator)
	for text in list {
		append(&copied, strings.clone(text, allocator))
	}
	return copied
}

// Frees each string, which came from the array's allocator, and the array.
@(private = "file")
strings_destroy :: proc(list: ^[dynamic]string) {
	for text in list {
		delete(text, list.allocator)
	}
	delete(list^)
	list^ = nil
}
