package mln_tools_bench

import "base:runtime"

import "core:fmt"
import "core:strings"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// Expressions: Liberty's filters and property expressions parsed, each into
// the type its property takes, and evaluated over a tile's features.

@(private, rodata)
expression_scenarios := [?]Scenario {
	{
		name = "micro/expression/parse/liberty",
		kind = .Micro,
		question = "What does parsing a style's filters and property expressions cost?",
		run = parse,
	},
	{
		name = "micro/expression/evaluate/liberty",
		kind = .Micro,
		question = "What does evaluating a style's filters and property expressions over a tile's features cost?",
		run = evaluate,
	},
}

// One of Liberty's expressions: a layer's filter, or the value of one of
// its properties. Free it with `source_destroy`.
@(private = "file")
Source :: struct {
	// The layer's source layer, empty for one that has none.
	source_layer: string, // Owned.
	json:         serde_json.Value, // Owned.
	// The type its property takes.
	expected:     mln_style.Type, // Owned.
	// A filter, which parses as a filter rather than a property value.
	filter:       bool,
	allocator:    runtime.Allocator,
}

@(private = "file")
source_destroy :: proc(self: ^Source) {
	delete(self.source_layer, self.allocator)
	serde_json.value_destroy(&self.json, self.allocator)
	mln_style.type_destroy(&self.expected, self.allocator)
	self^ = {}
}

// Destroys each source and the array, and leaves nil.
@(private = "file")
sources_destroy :: proc(list: ^[dynamic]Source) {
	support.destroy_all(list[:], source_destroy)
	delete(list^)
	list^ = nil
}

// Every filter and every expression-valued paint and layout property of
// Liberty's layers.
//
// Returns memory from `allocator`; free each with `source_destroy`, then the
// array.
@(private = "file", require_results)
sources :: proc(
	fixtures: ^Fixtures,
	functions: ^mln_style.Functions,
	allocator := context.allocator,
) -> [dynamic]Source {
	style := micro_style_value(fixtures, .Street, allocator)
	defer serde_json.value_destroy(&style, allocator)
	found := make([dynamic]Source, allocator)
	for layer in micro_layers(&style) {
		source_layer, _ := serde_json.value_index(layer, "source-layer").(string)
		if filter, ok := serde_json.value_get(layer, "filter"); ok {
			append(
				&found,
				Source {
					source_layer = strings.clone(source_layer, allocator),
					json = serde_json.value_clone(filter, allocator),
					expected = mln_style.Type_Boolean{},
					filter = true,
					allocator = allocator,
				},
			)
		}
		for scope in ([2]string{"layout", "paint"}) {
			properties := serde_json.value_index(layer, scope).(serde_json.Object) or_continue
			for &property in properties {
				value := mln_style.convertible_from_t(&property.value)
				if mln_style.is_expression(&value, functions) {
					append(
						&found,
						Source {
							source_layer = strings.clone(source_layer, allocator),
							json = serde_json.value_clone(property.value, allocator),
							expected = property_type(property.key, allocator),
							filter = false,
							allocator = allocator,
						},
					)
				}
			}
		}
	}
	return found
}

// The type that a property of Liberty whose value is an expression takes,
// as the style spec gives it.
//
// Returns memory from `allocator`; free it with `mln_style.type_destroy`.
@(private = "file", require_results)
property_type :: proc(name: string, allocator := context.allocator) -> mln_style.Type {
	switch name {
	case "text-field":
		return mln_style.Type_Formatted{}
	case "icon-image":
		return mln_style.Type_Image{}
	case "text-font":
		return mln_style.type_array(mln_style.Type_String{}, allocator)
	case "text-offset":
		return mln_style.type_array_n(mln_style.Type_Number{}, 2, allocator)
	case "line-dasharray":
		return mln_style.type_array(mln_style.Type_Number{}, allocator)
	case "symbol-placement", "text-anchor", "text-transform", "line-cap", "line-join", "visibility":
		return mln_style.Type_String{}
	}
	if strings.has_suffix(name, "-color") {
		return mln_style.Type_Color{}
	}
	return mln_style.Type_Number{}
}

// Parses `source` as the style parses its filter or property value.
//
// Returns a strong reference from `allocator`.
@(private = "file", require_results)
parse_one :: proc(
	source: ^Source,
	functions: ^mln_style.Functions,
	allocator := context.allocator,
) -> (
	expression: ^mln_style.Shared_Expr,
	ok: bool,
) {
	context_ := mln_style.parsing_context_with_expected(
		functions,
		mln_style.type_clone(&source.expected, allocator),
		allocator,
	)
	defer mln_style.parsing_context_destroy(&context_)
	value := mln_style.convertible_from_t(&source.json)
	if source.filter {
		return mln_style.parsing_context_parse_expression(&context_, &value, nil)
	}
	return mln_style.parsing_context_parse_layer_property_expression(&context_, &value)
}

// The times the expressions are parsed, so that a run parses enough to
// count closely.
@(private = "file")
PARSES :: u64(50)

// Liberty's 108 filters and 126 expression-valued properties, parsed each
// into the type its property takes, as the style parses them. One size: an
// expression parses on its own, whatever else the style holds.
@(private = "file")
parse :: proc(bench: ^Bench) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	Env :: struct {
		functions: ^mln_style.Functions,
		sources:   [dynamic]Source,
	}
	env: Env
	env.functions = mln_style.functions_with_builtins()
	defer support.arc_release(env.functions)
	env.sources = sources(&fixtures, env.functions)
	defer sources_destroy(&env.sources)
	for &source in env.sources {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		parsed, ok := parse_one(&source, env.functions)
		if !ok {
			fmt.panicf(
				"%s parses as %s",
				serde_json.to_string(source.json, context.temp_allocator),
				mln_style.type_to_string(&source.expected, context.temp_allocator),
			)
		}
		support.arc_release(parsed)
	}
	for _ in 0 ..< PARSES {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		parsed := bench_measure(bench, proc(captures: ^Env) -> []^mln_style.Shared_Expr {
				parsed := make([]^mln_style.Shared_Expr, len(captures.sources))
				for &source, i in captures.sources {
					ok: bool
					parsed[i], ok = parse_one(black_box(&source), captures.functions)
					ensure(ok, "an expression that parsed before")
				}
				return parsed
			}, &env)
		black_box(&parsed)
		for expression in parsed {
			support.arc_release(expression)
		}
		delete(parsed)
	}
	bench_per(bench, "expression", PARSES * u64(len(env.sources)))
}

// The times the expressions are evaluated over the tile's features.
@(private = "file")
EVALUATIONS :: u64(4)

// Each of Liberty's filters and property expressions evaluated at zoom 14
// over every feature of its layer's source layer in the street tiles'
// densest tile (`DENSE`), whose features are decoded beforehand, so that
// only the expressions' work counts. One size: each evaluation reads one
// feature, whatever the tile holds.
@(private = "file")
evaluate :: proc(bench: ^Bench) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	bytes_ := tile_bytes(&fixtures, .Street, DENSE.id.z, DENSE.id.x, DENSE.id.y)
	data := tile_data(.Street, bytes_)
	support.arc_release(bytes_)
	defer mln_engine.tile_tile_data_destroy(&data)
	features := make(map[string][]Decoded_Feature) // by source layer; keys owned
	defer {
		for source_layer, list in features {
			decoded_features_destroy(list)
			delete(source_layer)
		}
		delete(features)
	}
	Evaluated :: struct {
		expression: ^mln_style.Shared_Expr, // Strong.
		features:   []Decoded_Feature, // Borrowed: valid while `features` lives.
	}
	expressions := make([dynamic]Evaluated)
	defer {
		for evaluated in expressions {
			support.arc_release(evaluated.expression)
		}
		delete(expressions)
	}
	{
		sources_ := sources(&fixtures, functions)
		defer sources_destroy(&sources_)
		for &source in sources_ {
			if source.source_layer == "" {
				continue
			}
			expression, ok := parse_one(&source, functions)
			ensure(ok, "Liberty's expressions parse")
			if source.source_layer not_in features {
				features[strings.clone(source.source_layer)] = decoded_features(&data, source.source_layer)
			}
			append(&expressions, Evaluated{expression, features[source.source_layer]})
		}
	}
	for _ in 0 ..< EVALUATIONS {
		bench_measure(
			bench,
			proc(env: ^[dynamic]Evaluated) {
				zoom := f64(DENSE.id.z)
				for &evaluated in env {
					// What the evaluations of one expression leave in temp memory.
					runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
					for &feature in evaluated.features {
						context_ := mln_style.Evaluation_Context {
							zoom    = zoom,
							feature = &feature.geometry_tile_feature,
						}
						value, err := mln_style.expr_evaluate_typed(&evaluated.expression.expr, &context_)
						black_box(&value)
						black_box(&err)
						mln_style.expression_value_destroy(&value)
					}
				}
			},
			&expressions,
		)
	}
	evaluations := 0
	for evaluated in expressions {
		evaluations += len(evaluated.features)
	}
	bench_per(bench, "evaluation", EVALUATIONS * u64(evaluations))
}

// The features of `source_layer` in `data`, decoded into features that
// hold their values, as a GeoJSON source's features do.
//
// Returns memory from `allocator`; free it with `decoded_features_destroy`.
@(private, require_results)
decoded_features :: proc(
	data: ^mln_engine.Tile_Tile_Data,
	source_layer: string,
	allocator := context.allocator,
) -> []Decoded_Feature {
	layer, ok, err := mln_engine.tile_tile_data_layer(data, source_layer, allocator)
	fmt.ensuref(err == nil, "a tile that decodes: %v", err)
	if !ok {
		return nil
	}
	defer mln_engine.tile_layer_destroy(&layer)
	count := mln_engine.tile_layer_len(&layer)
	features := make([dynamic]Decoded_Feature, 0, count, allocator)
	for index_ in 0 ..< count {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
		feature, feature_err := mln_engine.tile_layer_feature(&layer, index_, allocator)
		fmt.ensuref(feature_err == nil, "a feature that decodes: %v", feature_err)
		defer mln_engine.tile_data_feature_destroy(&feature)
		view_ := &feature.geometry_tile_feature
		one := Decoded_Feature {
			geometry_tile_feature = {vtable = &decoded_vtable},
			kind = mln_style.geometry_tile_feature_feature_type(view_),
			properties = mln_style.value_object_clone(mln_style.geometry_tile_feature_properties(view_), allocator),
			id = mln_style.geometry_tile_feature_id(view_, allocator),
			allocator = allocator,
		}
		geometry, geometry_err := mln_engine.tile_data_feature_geometry(&feature)
		fmt.ensuref(geometry_err == nil, "a geometry that decodes: %v", geometry_err)
		one.geometry = mln_style.tile_feature_geometry_collection_clone(geometry, allocator)
		append(&features, one)
	}
	return features[:]
}

// A tile's feature, decoded. `decoded_features` makes it; free it with
// `decoded_feature_destroy`.
@(private)
Decoded_Feature :: struct {
	geometry_tile_feature: mln_style.Geometry_Tile_Feature,
	kind:                  mln_style.Feature_Type,
	properties:            mln_style.Property_Map, // Owned.
	id:                    mln_style.Identifier, // Owned.
	geometry:              mln_style.Tile_Feature_Geometry_Collection, // Owned.
	allocator:             runtime.Allocator,
}

@(private)
decoded_feature_destroy :: proc(self: ^Decoded_Feature) {
	mln_style.sorted_map_destroy(&self.properties)
	mln_style.identifier_destroy(&self.id, self.allocator)
	mln_style.tile_feature_geometry_collection_destroy(&self.geometry)
	self^ = {}
}

// Destroys `features` and frees the array, which is from `allocator`.
@(private)
decoded_features_destroy :: proc(features: []Decoded_Feature, allocator := context.allocator) {
	support.destroy_all(features[:], decoded_feature_destroy)
	delete(features, allocator)
}

@(private = "file", rodata)
decoded_vtable := mln_style.Geometry_Tile_Feature_VTable {
	feature_type = decoded_feature_type,
	value_ref    = decoded_value_ref,
	properties   = decoded_properties,
	id           = decoded_id,
	geometries   = decoded_geometries,
}

@(private = "file")
decoded_feature_type :: proc(f: ^mln_style.Geometry_Tile_Feature) -> mln_style.Feature_Type {
	return container_of(f, Decoded_Feature, "geometry_tile_feature").kind
}

@(private = "file")
decoded_value_ref :: proc(f: ^mln_style.Geometry_Tile_Feature, key: string) -> (value: mln_style.Value_Ref, ok: bool) {
	found := mln_style.sorted_map_get(
		&container_of(f, Decoded_Feature, "geometry_tile_feature").properties,
		key,
	) or_return
	return mln_style.value_ref_from_value(found), true
}

// Borrowed: valid while the feature lives.
@(private = "file")
decoded_properties :: proc(f: ^mln_style.Geometry_Tile_Feature) -> ^mln_style.Property_Map {
	return &container_of(f, Decoded_Feature, "geometry_tile_feature").properties
}

// Returns memory from `allocator`; free it with
// `mln_style.identifier_destroy`.
@(private = "file")
decoded_id :: proc(f: ^mln_style.Geometry_Tile_Feature, allocator: runtime.Allocator) -> mln_style.Identifier {
	return mln_style.identifier_clone(&container_of(f, Decoded_Feature, "geometry_tile_feature").id, allocator)
}

// Borrowed: valid while the feature lives. Never fails.
@(private = "file")
decoded_geometries :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
) -> (
	geometries: ^mln_style.Tile_Feature_Geometry_Collection,
	err: mln_style.Error,
) {
	return &container_of(f, Decoded_Feature, "geometry_tile_feature").geometry, nil
}
