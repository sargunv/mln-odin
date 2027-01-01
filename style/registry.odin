package mln_style

import "core:fmt"
import "core:strings"
import "mln:support"

// The registrations that a style parses against: its expression functions,
// its layer types, its source types and its extension members, and the
// projections that its `projection.type` can name.

// The part of the registry a layer keeps for subsequent edits. Shared so
// that adding a parsing option doesn't grow every entry in the layer list.
//
// Lives only behind a refcount: `support.arc_create` with
// `layer_parser_destroy`. Crosses threads.
@(private)
Layer_Parser :: struct {
	using arc:          support.Arc,
	functions:          ^Functions, // Strong.
	experimental_style: bool,
}

// The clone that `support.arc_make_unique` takes: a new block with one strong
// reference, from `src`'s allocator, that shares `src`'s functions.
@(private, require_results)
layer_parser_clone :: proc(src: ^Layer_Parser) -> ^Layer_Parser {
	return support.arc_create(
		Layer_Parser{functions = support.arc_clone(src.functions), experimental_style = src.experimental_style},
		layer_parser_destroy,
		src.arc.allocator,
	)
}

// Releases the functions.
@(private)
layer_parser_destroy :: proc(p: ^Layer_Parser) {
	support.arc_release(p.functions)
}

// The expression functions, layer types, source types and extension members
// that a style's JSON, its layers' property values and its filters parse
// against, and the registered projections that its `projection.type` can
// name.
//
// Lives behind a refcount: `support.arc_create(style_registry_make(..),
// style_registry_destroy, allocator)`. In a reader's context
// (`style_registry_parts`), layers resolve their type's name against it, and
// compound expressions their function's against its functions. Crosses threads.
Style_Registry :: struct {
	using arc:     support.Arc,
	parser:        ^Layer_Parser, // Strong.
	// Owned keys; Strong values.
	layer_types:   Sorted_Map(string, ^Erased_Style_Layer_Type),
	// Owned keys; Strong values.
	source_types:  Sorted_Map(string, ^Erased_Style_Source_Type),
	// Owned keys; Strong values.
	root_members:  Sorted_Map(string, ^Erased_Member),
	// Owned keys; Strong values.
	layer_members: Sorted_Map(string, ^Erased_Member),
	// Owned keys and values.
	projections:   Sorted_Map(string, Map_Projection),
	sprite_types:  Sorted_Set(string), // Owned.
}

// A member's JSON value, and its parsed value + expression dependencies where
// the registry has the member (`parsed` nil where it lacks it). Owns the JSON
// value and a strong reference to the parsed value.
@(private)
Member_Value :: struct {
	json:   Feature_Value, // Owned.
	parsed: Maybe(Member_Value_Parsed),
}

// The parsed half of a `Member_Value`.
@(private)
Member_Value_Parsed :: struct {
	erased:       ^support.Arc_Erased, // Strong.
	dependencies: Dependencies,
}

// The registry of `functions`, `layer_types`, `source_types`, `members` and
// `projections`, each projection with the one entry that every map drawn in
// it shares. A type or a projection is known by its name, and a member by
// its place and name: of two of one name, the first counts.
//
// Takes ownership of `functions` and of every element of the slices (a
// strong reference each; the projections by value); the registry releases
// or destroys the ones it doesn't keep. Returns memory from `allocator`; free
// it with `style_registry_destroy`.
@(require_results)
style_registry_make :: proc(
	functions: ^Functions,
	layer_types: []^Erased_Style_Layer_Type,
	source_types: []^Erased_Style_Source_Type,
	members: []^Erased_Member,
	projections: []Map_Projection,
	allocator := context.allocator,
) -> Style_Registry {
	// The maps' destroy procs, which run with `context.allocator` set to the
	// maps' allocator.
	destroy_name :: proc(name: ^string) {delete(name^)}
	destroy_layer_type :: proc(layer_type: ^^Erased_Style_Layer_Type) {erased_style_layer_type_release(layer_type^)}
	destroy_source_type :: proc(source_type: ^^Erased_Style_Source_Type) {
		erased_style_source_type_release(source_type^)
	}
	destroy_member :: proc(member: ^^Erased_Member) {erased_member_release(member^)}

	layers_by_name := sorted_map_make(
		string,
		^Erased_Style_Layer_Type,
		destroy_name,
		destroy_layer_type,
		allocator = allocator,
	)
	for layer_type in layer_types {
		name := strings.clone(erased_style_layer_type_name(layer_type), allocator)
		entry_or_insert(sorted_map_entry(&layers_by_name, name), layer_type)
	}
	sources_by_name := sorted_map_make(
		string,
		^Erased_Style_Source_Type,
		destroy_name,
		destroy_source_type,
		allocator = allocator,
	)
	for source_type in source_types {
		info := erased_style_source_type_info(source_type)
		name := strings.clone(info.name, allocator)
		entry_or_insert(sorted_map_entry(&sources_by_name, name), source_type)
	}
	root_members := sorted_map_make(string, ^Erased_Member, destroy_name, destroy_member, allocator = allocator)
	layer_members := sorted_map_make(string, ^Erased_Member, destroy_name, destroy_member, allocator = allocator)
	for member in members {
		by_name := &root_members if erased_member_place(member) == .Root else &layer_members
		entry_or_insert(sorted_map_entry(by_name, strings.clone(erased_member_name(member), allocator)), member)
	}
	projections_by_name := sorted_map_make(
		string,
		Map_Projection,
		destroy_name,
		map_projection_destroy,
		allocator = allocator,
	)
	for &projection in projections {
		name := strings.clone(map_projection_name(&projection), allocator)
		entry_or_insert(sorted_map_entry(&projections_by_name, name), projection)
	}
	return Style_Registry {
		parser = support.arc_create(Layer_Parser{functions = functions}, layer_parser_destroy, allocator),
		layer_types = layers_by_name,
		source_types = sources_by_name,
		root_members = root_members,
		layer_members = layer_members,
		projections = projections_by_name,
		sprite_types = sorted_set_make(string, destroy_name, allocator = allocator),
	}
}

// Adds the name of a sprite provider's type, so that `parser_resource_urls`
// counts the files that its collections name. Copies `name`.
style_registry_add_sprite_type :: proc(self: ^Style_Registry, name: string) {
	sorted_set_insert(&self.sprite_types, strings.clone(name, self.sprite_types.allocator))
}

// Releases what the registry holds. Leaves the zero value but for `arc`.
style_registry_destroy :: proc(self: ^Style_Registry) {
	support.arc_release(self.parser)
	sorted_map_destroy(&self.layer_types)
	sorted_map_destroy(&self.source_types)
	sorted_map_destroy(&self.root_members)
	sorted_map_destroy(&self.layer_members)
	sorted_map_destroy(&self.projections)
	sorted_set_destroy(&self.sprite_types)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Allows experimental core style syntax when parsing styles and edits.
// Off by default. Experimental syntax can change or disappear.
style_registry_enable_experimental_style :: proc(self: ^Style_Registry) {
	support.arc_make_unique(&self.parser, layer_parser_clone).experimental_style = true
}

when ODIN_TEST {
	// The built-in expression functions, the style halves of the built-in
	// layer and source types, and the built-in projections (`mercator`,
	// `vertical-perspective`, `identity`), for this package's tests, which
	// can't reach `mln_builtins`' registry. A strong reference from
	// `allocator`; release it with `support.arc_release`.
	@(private, require_results)
	style_registry_with_builtins :: proc(allocator := context.allocator) -> ^Style_Registry {
		return support.arc_create(style_registry_builtins(allocator), style_registry_destroy, allocator)
	}

	// Returns memory from `allocator`; free it with `style_registry_destroy`.
	@(private, require_results)
	style_registry_builtins :: proc(allocator := context.allocator) -> Style_Registry {
		layer_types := [?]^Erased_Style_Layer_Type {
			style_entry(&fill_style_layer_type, allocator),
			style_entry(&line_style_layer_type, allocator),
			style_entry(&circle_style_layer_type, allocator),
			style_entry(&symbol_style_layer_type, allocator),
			style_entry(&raster_style_layer_type, allocator),
			style_entry(&background_style_layer_type, allocator),
			style_entry(&hillshade_style_layer_type, allocator),
			style_entry(&color_relief_style_layer_type, allocator),
			style_entry(&fill_extrusion_style_layer_type, allocator),
			style_entry(&heatmap_style_layer_type, allocator),
		}
		source_types := [?]^Erased_Style_Source_Type {
			style_source_entry(Vector_Source_Type, allocator),
			style_source_entry(Raster_Source_Type, allocator),
			style_source_entry(Raster_Dem_Source_Type, allocator),
			style_source_entry(Geo_Json_Source_Type, allocator),
			style_source_entry(Image_Source_Type, allocator),
			style_source_entry(Video_Source_Type, allocator),
		}
		projections := [?]Map_Projection {
			map_projection_mercator(),
			map_projection_vertical_perspective(),
			map_projection_identity(allocator),
		}
		return style_registry_make(
			functions_with_builtins(),
			layer_types[:],
			source_types[:],
			{},
			projections[:],
			allocator,
		)
	}

	// `style_registry_with_builtins`, with experimental style syntax
	// enabled. A strong reference from `allocator`; release it with
	// `support.arc_release`.
	@(private, require_results)
	style_registry_experimental_builtins :: proc(allocator := context.allocator) -> ^Style_Registry {
		registry := style_registry_builtins(allocator)
		style_registry_enable_experimental_style(&registry)
		return support.arc_create(registry, style_registry_destroy, allocator)
	}
}

// The layer type `name`: a strong reference (release it with
// `erased_style_layer_type_release`), or nil.
@(require_results)
style_registry_layer_type :: proc(self: ^Style_Registry, name: string) -> ^Erased_Style_Layer_Type {
	layer_type, ok := sorted_map_get(&self.layer_types, name)
	return erased_style_layer_type_retain(layer_type^) if ok else nil
}

// `style_registry_layer_types`'s iterator. Borrows the registry, which must
// not change while it is used.
Style_Registry_Layer_Types_Iter :: struct {
	registry: ^Style_Registry, // Borrowed: valid until the iteration ends.
	index:    int,
}

// The layer types, in name order.
@(require_results)
style_registry_layer_types :: proc(self: ^Style_Registry) -> Style_Registry_Layer_Types_Iter {
	return Style_Registry_Layer_Types_Iter{registry = self}
}

// The next layer type: a strong reference, which the caller releases with
// `erased_style_layer_type_release`.
style_registry_layer_types_next :: proc(
	it: ^Style_Registry_Layer_Types_Iter,
) -> (
	layer_type: ^Erased_Style_Layer_Type,
	ok: bool,
) {
	layer_types := sorted_map_values(&it.registry.layer_types)
	if it.index >= len(layer_types) {
		return nil, false
	}
	layer_type = erased_style_layer_type_retain(layer_types[it.index])
	it.index += 1
	return layer_type, true
}

// The source type `name`, or nil. Borrowed: valid while `self` lives.
@(require_results)
style_registry_source_type :: proc(self: ^Style_Registry, name: string) -> ^Erased_Style_Source_Type {
	source_type, ok := sorted_map_get(&self.source_types, name)
	return source_type^ if ok else nil
}

// `style_registry_source_types`'s iterator. Borrows the registry, which must
// not change while it is used.
Style_Registry_Source_Types_Iter :: struct {
	registry: ^Style_Registry, // Borrowed: valid until the iteration ends.
	index:    int,
}

// The source types, in name order.
@(require_results)
style_registry_source_types :: proc(self: ^Style_Registry) -> Style_Registry_Source_Types_Iter {
	return Style_Registry_Source_Types_Iter{registry = self}
}

// The next source type: a strong reference, which the caller releases with
// `erased_style_source_type_release`.
style_registry_source_types_next :: proc(
	it: ^Style_Registry_Source_Types_Iter,
) -> (
	source_type: ^Erased_Style_Source_Type,
	ok: bool,
) {
	source_types := sorted_map_values(&it.registry.source_types)
	if it.index >= len(source_types) {
		return nil, false
	}
	source_type = erased_style_source_type_retain(source_types[it.index])
	it.index += 1
	return source_type, true
}

// The registered projection `name`, which a style's `projection.type` can
// name, or nil. Borrowed: valid while `self` lives.
@(require_results)
style_registry_projection :: proc(self: ^Style_Registry, name: string) -> ^Map_Projection {
	projection, _ := sorted_map_get(&self.projections, name)
	return projection
}

// How lng/lat maps to the world square of a style drawn in `projection`:
// the planar mapping of the projection it names, if the registry has it,
// else Mercator's. Free it with `world_mapping_destroy`.
@(require_results)
style_registry_world :: proc(self: ^Style_Registry, projection: ^Projection) -> World_Mapping {
	name, has_name := projection_plain_name(projection)
	if !has_name {
		return {}
	}
	registered := style_registry_projection(self, name)
	if registered == nil {
		return {}
	}
	world := map_projection_world(registered)
	return world_mapping_clone(&world)
}

// The extension member `name` at `place`, if the registry has it (nil
// otherwise). Borrowed: valid while `self` lives.
@(require_results)
style_registry_member :: proc(self: ^Style_Registry, place: Place, name: string) -> ^Erased_Member {
	if member := targets_member(place, name); member != nil {
		return member if self.parser.experimental_style else nil
	}
	by_name := &self.root_members if place == .Root else &self.layer_members
	member, ok := sorted_map_get(by_name, name)
	return member^ if ok else nil
}

// The value of the extension member `name` at `place` from `value`, or nil
// for null or undefined, which unsets it. A member the registry lacks keeps
// `value` as it is, with a warning. The JSON value comes from `allocator`;
// free the result with `feature_value_destroy` on `json` and
// `support.arc_release` on the parsed value.
//
// Errors: when the registry has the member and `value` isn't one of it (the
// text in temp memory).
@(private)
style_registry_member_value :: proc(
	self: ^Style_Registry,
	place: Place,
	name: string,
	value: ^Convertible,
	allocator := context.allocator,
) -> (
	member_value: Maybe(Member_Value),
	err: Maybe(Convertible_Error),
) {
	if convertible_is_undefined(value) {
		return nil, nil
	}
	json := convertible_clone_value(value, allocator)
	defer if err != nil {
		feature_value_destroy(&json, allocator)
	}
	member := style_registry_member(self, place, name)
	if member == nil {
		if targets_member(place, name) != nil {
			return nil, convertible_error_makef("member \"%s\" requires experimental style features", name)
		}
		at := "the style's root" if place == .Root else "a layer"
		support.log_event(
			.Warn,
			LOG_TARGET_PARSE_STYLE,
			"no extension registered the style member",
			{"member", support.Str(name)},
			{"place", support.Str(at)},
		)
		return Member_Value{json = json}, nil
	}
	convertible := convertible_from_t(&json)
	parsed, dependencies, parse_err := erased_member_parse_with_dependencies(
		member,
		&convertible,
		self.parser.functions,
	)
	if error, failed := parse_err.?; failed {
		defer convertible_error_destroy(&error)
		return nil, convertible_error_makef("member \"%s\": %s", name, error.message)
	}
	return Member_Value{json = json, parsed = Member_Value_Parsed{parsed, dependencies}}, nil
}

// A layer of the type `kind` from its style JSON `value`, without its
// properties; `ok` false, with `error`'s message set (in temp memory), for a
// type the registry lacks or a layer without its source. Returns memory from
// `allocator`; free it with `layer_destroy`.
@(private)
style_registry_create_layer :: proc(
	self: ^Style_Registry,
	kind: string,
	id: string,
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	layer: Layer,
	ok: bool,
) {
	layer_type := style_registry_layer_type(self, kind)
	if layer_type == nil {
		convertible_error_setf(error, "Unsupported layer type! Null factory for type: %s", kind)
		return
	}
	defer erased_style_layer_type_release(layer_type)
	info := erased_style_layer_type_info(layer_type)
	if !info.from_json {
		convertible_error_setf(error, "layer type '%s' can't be created from style JSON", kind)
		return
	}
	source: string // In temp memory: the layer copies it.
	if info.source != .None {
		has_source: bool
		if member, has_member := convertible_object_member(value, "source"); has_member {
			source, has_source = convertible_to_string(&member, context.temp_allocator)
		}
		if !has_source {
			convertible_error_setf(error, "Error parsing layer %s of type: %s", id, kind)
			return
		}
	}
	style := erased_style_layer_type_create(layer_type, id, source, allocator)
	return layer_from_style(style, self, allocator), true
}

// `convertible_error_set` of a message formatted as `fmt.tprintf` does.
@(private)
convertible_error_setf :: proc(e: ^Convertible_Error, format: string, args: ..any) {
	convertible_error_set(e, fmt.tprintf(format, ..args))
}

// Writes `StyleRegistry { layer_types: [..], source_types: [..], root_members:
// [..], layer_members: [..], projections: [..], .. }`, each list the names.
style_registry_debug_format :: proc(b: ^strings.Builder, self: ^Style_Registry) {
	write_names :: proc(b: ^strings.Builder, field: string, names: []string) {
		strings.write_string(b, field)
		strings.write_string(b, ": [")
		for name, i in names {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			support.write_rust_debug_str(b, name)
		}
		strings.write_string(b, "], ")
	}
	strings.write_string(b, "StyleRegistry { ")
	write_names(b, "layer_types", sorted_map_keys(&self.layer_types))
	write_names(b, "source_types", sorted_map_keys(&self.source_types))
	write_names(b, "root_members", sorted_map_keys(&self.root_members))
	write_names(b, "layer_members", sorted_map_keys(&self.layer_members))
	write_names(b, "projections", sorted_map_keys(&self.projections))
	write_names(b, "sprite_types", sorted_set_iter(&self.sprite_types))
	strings.write_string(b, ".. }")
}

// The parts of a `mln_wire.Context` that a style's values resolve names
// against: the registry itself and its functions. Borrowed from `self`.
@(require_results)
style_registry_parts :: proc(self: ^Style_Registry) -> [2]any {
	return {self^, self.parser.functions^}
}
