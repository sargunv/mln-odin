package mln_style

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "mln:support"

// Layers of any type: a style's `Layer`s and their list (`Layer_List`),
// their conversion from style JSON (`convert_layer`), and the contract a
// layer type implements (`Style_Layer_Type_Type`).

// A layer cannot point back at the style that owns it, so a style edits a
// copy of its layer (`style_layer_copy`) and keeps the copy if the layer's
// style data changed (`style_put_layer`). A change copies the style data when
// it is shared, as it is while the style still holds the original, and leaves
// it alone when the value doesn't change.

// A font stack: the font names in fallback order, each owned by the stack's
// allocator.
@(private)
Layer_Font_Stack :: [dynamic]string

// Orders by the names, then by the length.
@(private, require_results)
layer_font_stack_cmp :: proc(a, b: Layer_Font_Stack) -> slice.Ordering {
	for i in 0 ..< min(len(a), len(b)) {
		if order := slice.cmp(a[i], b[i]); order != .Equal {
			return order
		}
	}
	return slice.cmp(len(a), len(b))
}

// Frees the names and the array.
@(private)
layer_font_stack_destroy :: proc(stack: ^Layer_Font_Stack) {
	for name in stack {
		delete(name, stack.allocator)
	}
	delete(stack^)
	stack^ = nil
}

// The font stacks `layers` use, found by statically evaluating their
// `text-font` values. Returns memory from `allocator`; free it with
// `sorted_set_destroy`.
@(require_results)
font_stacks :: proc(layers: []^Erased_Layer_Style, allocator := context.allocator) -> Sorted_Set(Layer_Font_Stack) {
	result := sorted_set_make(Layer_Font_Stack, layer_font_stack_destroy, layer_font_stack_cmp, allocator)
	for layer in layers {
		erased_layer_style_populate_font_stack(layer, &result)
	}
	return result
}

// The URLs of the files that the resource properties of `layers` name in
// the style alone (`erased_layer_style_populate_resource_urls`). Returns
// memory from `allocator`; free it with `sorted_set_destroy`.
@(require_results)
resource_urls :: proc(layers: []^Erased_Layer_Style, allocator := context.allocator) -> Sorted_Set(string) {
	result := sorted_set_make(string, proc(url: ^string) {delete(url^)}, allocator = allocator)
	for layer in layers {
		erased_layer_style_populate_resource_urls(layer, &result)
	}
	return result
}

Property_Scope :: enum {
	Paint,
	Layout,
}

// A layer from the MapLibre Style Spec, of any layer type: its style data,
// and the expression functions its property values parse against. A clone
// shares them until either changes.
//
// Free it with `layer_destroy`. Crosses threads.
Layer :: struct {
	style:      ^Erased_Layer_Style, // Strong.
	layer_type: ^Erased_Style_Layer_Type, // Strong.
	parser:     ^Layer_Parser, // Strong.
}

// Another reference to each of the layer's style data, type and parser. Free it
// with `layer_destroy`.
@(require_results)
layer_clone :: proc(self: ^Layer) -> Layer {
	return Layer {
		style = erased_layer_style_retain(self.style),
		layer_type = erased_style_layer_type_retain(self.layer_type),
		parser = support.arc_clone(self.parser),
	}
}

layer_destroy :: proc(self: ^Layer) {
	erased_layer_style_release(self.style)
	erased_style_layer_type_release(self.layer_type)
	support.arc_release(self.parser)
	self^ = {}
}

// A layer of the type named `kind` in `registry`, named `id`, of the source
// `source`, with every property undefined. Copies `id` and `source`. Returns
// memory from `allocator`; free it with `layer_destroy`.
//
// Errors: when `registry` has no layer type named `kind`, or one whose layers
// can't be made by name, such as a type whose style data needs an object from
// the caller.
layer_make :: proc(
	registry: ^Style_Registry,
	kind, id, source: string,
	allocator := context.allocator,
) -> (
	layer: Layer,
	err: Error,
) {
	layer_type := style_registry_layer_type(registry, kind)
	if layer_type == nil {
		return {}, error_invalid_argumentf("unknown layer type '%s'", kind)
	}
	if !erased_style_layer_type_info(layer_type).from_json {
		erased_style_layer_type_release(layer_type)
		return {}, error_invalid_argumentf("layer type '%s' can't be created by name", kind)
	}
	style := erased_style_layer_type_create(layer_type, id, source, allocator)
	return Layer{style = style, layer_type = layer_type, parser = support.arc_clone(registry.parser)}, nil
}

// An experimental layer can carry values that a default registry would
// refuse to parse. Keep the parsing policy of subsequent edits consistent
// with that of the receiving style.
@(private)
layer_bind_registry :: proc(self: ^Layer, registry: ^Style_Registry) -> Error {
	if self.parser.experimental_style && !registry.parser.experimental_style {
		return error_invalid_argumentf("layer '%s' was built with experimental style features enabled", layer_id(self))
	}
	parser := support.arc_clone(registry.parser)
	support.arc_release(self.parser)
	self.parser = parser
	return nil
}

// The layer of `style`, whose property values parse against `registry`.
// Takes ownership of `style` (a strong reference); the layer's type comes
// from `allocator`. Free the result with `layer_destroy`.
@(require_results)
layer_from_style :: proc(
	style: ^Erased_Layer_Style,
	registry: ^Style_Registry,
	allocator := context.allocator,
) -> Layer {
	layer_type := erased_layer_style_layer_type(style, allocator)
	return Layer{style = style, layer_type = layer_type, parser = support.arc_clone(registry.parser)}
}

// The base members, to change, copying the style data first if it is shared.
// What they hold comes from the style data's allocator, `self.style.owner.allocator`.
// Borrowed: valid while the layer's style data lives.
@(private = "file", require_results)
layer_make_base_unique :: proc(self: ^Layer) -> ^Layer_Base {
	return erased_style_layer_type_make_base_unique(self.layer_type, &self.style)
}

// Returns memory from `allocator`; free it with `style_property_destroy`.
@(require_results)
layer_property :: proc(self: ^Layer, name: string, allocator := context.allocator) -> Style_Property {
	return erased_layer_style_property(self.style, name, allocator)
}

// The layer's style JSON: the members it sets, and no defaults. Returns
// memory from `allocator`; free it with `feature_value_destroy`.
@(require_results)
layer_serialize :: proc(self: ^Layer, allocator := context.allocator) -> Feature_Value {
	result := value_object_make(allocator)
	insert :: proc(object: ^Value_Object, key: string, value: Feature_Value) {
		old, replaced := sorted_map_insert(object, strings.clone(key, object.allocator), value)
		if replaced {
			feature_value_destroy(&old, object.allocator)
		}
	}
	insert(&result, "id", feature_value_from_string(layer_id(self), allocator))
	insert(&result, "type", feature_value_from_string(layer_info(self).name, allocator))

	if source := layer_source_id(self); source != "" {
		insert(&result, "source", feature_value_from_string(source, allocator))
	}

	if source_layer := layer_source_layer(self); source_layer != "" {
		insert(&result, "source-layer", feature_value_from_string(source_layer, allocator))
	}

	if filter := &erased_layer_style_base(self.style).filter; filter_is_set(filter) {
		insert(&result, "filter", filter_serialize(filter, allocator))
	}

	if layer_min_zoom(self) != math.NEG_INF_F64 {
		insert(&result, "minzoom", layer_min_zoom(self))
	}

	if layer_max_zoom(self) != math.INF_F64 {
		insert(&result, "maxzoom", layer_max_zoom(self))
	}

	if visibility, ok := layer_visibility_value(self, allocator).?; ok {
		layout := value_object_make(allocator)
		insert(&layout, "visibility", visibility)
		insert(&result, "layout", feature_value_from_object(layout, allocator))
	}

	erased_layer_style_serialize_properties(self.style, &result)
	members_serialize(&erased_layer_style_base(self.style).members, &result)
	return feature_value_from_object(result, allocator)
}

// The layer's extension members. Borrowed: valid while the layer's style
// data lives.
@(require_results)
layer_members :: proc(self: ^Layer) -> ^Members {
	return &erased_layer_style_base(self.style).members
}

// Sets the extension member `name` to `value`, or with nil unsets it,
// copying the style data only when the member changes. Takes ownership of
// `value`, whose JSON must come from the allocator of the style data's block
// (`self.style.owner.allocator`).
@(private)
layer_set_member :: proc(self: ^Layer, name: string, value: Maybe(Member_Value)) {
	value := value
	allocator := self.style.owner.allocator
	// Frees a value that isn't taken.
	destroy :: proc(value: ^Maybe(Member_Value), allocator: runtime.Allocator) {
		v, ok := &value.?
		if !ok {
			return
		}
		feature_value_destroy(&v.json, allocator)
		if parsed, has_parsed := v.parsed.?; has_parsed {
			support.arc_release(parsed.erased)
		}
		value^ = nil
	}
	defer destroy(&value, allocator)
	held := members_json(layer_members(self), name)
	if json, ok := &value.?; ok {
		if held != nil && feature_value_equal(held, &json.json) {
			return
		}
	} else if held == nil {
		return
	}
	base := layer_make_base_unique(self)
	taken := value
	value = nil
	members_set(&base.members, name, taken, allocator)
}

// A layer named `id` with this layer's members and properties but its paint
// properties. Its style data comes from `allocator`; free the result with
// `layer_destroy`.
@(require_results)
layer_clone_ref :: proc(self: ^Layer, id: string, allocator := context.allocator) -> Layer {
	return Layer {
		style = erased_layer_style_copy_without_paint(self.style, id, allocator),
		layer_type = erased_style_layer_type_retain(self.layer_type),
		parser = support.arc_clone(self.parser),
	}
}

// Whether `name` is the lighting mix of the layer type `type_name`, or its
// transition, and is experimental: all but the fill extrusion's are.
@(private = "file")
is_experimental_lighting_mix :: proc(name, type_name: string) -> bool {
	if type_name == "fill-extrusion" {
		return false
	}
	rest := strings.trim_suffix(name, "-transition")
	rest = support.strip_prefix(rest, "org.maplibre.mlnrs:") or_return
	rest = support.strip_suffix(rest, "-lighting-mix") or_return
	return rest == type_name
}

// Sets the property `name` of the layer's type, or its `<name>-transition`,
// from a style JSON value: `known` is false if the type has no such property,
// else `err` says why it fails (nil for success; its message is in temp
// memory).
@(private)
layer_set_type_property :: proc(
	self: ^Layer,
	name: string,
	value: ^Convertible,
	scope: Maybe(Property_Scope),
) -> (
	err: Maybe(Convertible_Error),
	known: bool,
) {
	if self.parser.experimental_style && name == "fill-extrusion-roof-shape" {
		if err, known = set_experimental_roof_shape(&self.style, name, scope, value, self.parser.functions); known {
			return
		}
	}
	if !self.parser.experimental_style {
		type_name := erased_style_layer_type_name(self.layer_type)
		blocked_layout :=
			scope != Property_Scope.Paint &&
			(((name == "org.maplibre.mlnrs:symbol-collision-groups" || name == "org.maplibre.mlnrs:text-language") &&
						type_name == "symbol") ||
					(name == "org.maplibre.mlnrs:line-pitch-alignment" && type_name == "line") ||
					(name == "org.maplibre.mlnrs:fill-extrusion-roof-orientation" && type_name == "fill-extrusion"))
		is_palette := type_name == "symbol" && strings.trim_suffix(name, "-transition") == TEXT_OVERRIDE_COLORS
		blocked_paint :=
			scope != Property_Scope.Layout && (is_palette || is_experimental_lighting_mix(name, type_name))
		if blocked_layout || blocked_paint {
			return convertible_error_makef(
					"layer '%s': enable experimental style features to use '%s'",
					layer_id(self),
					name,
				),
				true
		}
	}
	if self.parser.experimental_style && (name == TEXT_OVERRIDE_COLORS || name == "text-field") {
		if err, known = set_palette_property(&self.style, name, scope, value, self.parser.functions); known {
			return
		}
	}
	set_err := erased_style_layer_type_set_property(
		self.layer_type,
		&self.style,
		name,
		scope,
		value,
		self.parser.functions,
	)
	defer set_property_error_destroy(&set_err)
	switch error in set_err {
	case Set_Property_Error_Invalid:
		return convertible_error_make(error.message, context.temp_allocator), true
	case Set_Property_Error_Unknown:
		return nil, false
	}
	return nil, true
}

// Sets the property `name` (a property of the layer's type, its
// `<name>-transition`, or a member every layer has) from a style JSON
// value. When `scope` is not nil, only properties of that scope match
// (`visibility` is in `.Layout`, and root members like `minzoom` match only
// when `scope` is nil). Returns why it fails, nil for success (its message in
// temp memory).
layer_set_property :: proc(
	self: ^Layer,
	name: string,
	value: ^Convertible,
	scope: Maybe(Property_Scope),
) -> Maybe(Convertible_Error) {
	if err, known := layer_set_type_property(self, name, value, scope); known {
		return err
	}
	if name == "visibility" && scope != Property_Scope.Paint {
		return layer_set_visibility_value(self, value)
	}
	error := convertible_error_makef("layer '%s' doesn't support property '%s'", layer_id(self), name)
	if scope != nil {
		return error
	}
	defer convertible_error_destroy(&error)
	switch name {
	case "minzoom":
		zoom := conversion_convert(f64, value, &error) or_break
		layer_set_min_zoom(self, zoom)
		return nil
	case "maxzoom":
		zoom := conversion_convert(f64, value, &error) or_break
		layer_set_max_zoom(self, zoom)
		return nil
	case "filter":
		reads_camera := erased_style_layer_type_filter_reads_camera(self.layer_type)
		allocator := self.style.owner.allocator
		functions := self.parser.functions
		filter := convert_filter_reading_camera(value, functions, reads_camera, &error, allocator) or_break
		defer filter_destroy(&filter)
		layer_set_filter(self, &filter)
		return nil
	case "source-layer":
		source_layer := conversion_convert(string, value, &error) or_break
		defer delete(source_layer)
		if layer_info(self).source != .None {
			layer_set_source_layer(self, source_layer)
			return nil
		}
		support.log_event(
			.Warn,
			LOG_TARGET_GENERAL,
			"'source-layer' property cannot be set on the layer",
			{"layer_id", layer_id(self)},
		)
		return nil
	case "source":
		source_id := conversion_convert(string, value, &error) or_break
		defer delete(source_id)
		if layer_info(self).source != .None {
			layer_set_source_id(self, source_id)
			return nil
		}
		support.log_event(
			.Warn,
			LOG_TARGET_GENERAL,
			"'source' property cannot be set on the layer",
			{"layer_id", layer_id(self)},
		)
		return nil
	}
	return convertible_error_clone(error, context.temp_allocator)
}

// Sets the `visibility` layout value from style JSON: undefined, a
// visibility expression or a constant. Returns why it fails, nil for
// success (its message in temp memory).
@(private = "file")
layer_set_visibility_value :: proc(self: ^Layer, value: ^Convertible) -> Maybe(Convertible_Error) {
	if convertible_is_undefined(value) {
		layer_set_visibility(self, .Visible)
		return nil
	}

	if convertible_is_array(value) {
		// The style data shares the expression, so it comes from its allocator.
		allocator := self.style.owner.allocator
		// Per the style specification, visibility expressions may only use "global-state".
		ctx := parsing_context_with_expected(self.parser.functions, Type_String{}, allocator)
		defer parsing_context_destroy(&ctx)
		expression, ok := parsing_context_parse_expression(&ctx, value, nil)
		if !ok {
			return convertible_error_make(
				parsing_context_combined_errors(&ctx, context.temp_allocator),
				context.temp_allocator,
			)
		}
		defer support.arc_release(expression)
		allowed := Dependencies{.Global_State, .Bind, .Var}
		if expression.expr.deps | allowed != allowed {
			return convertible_error_make(
				`visibility expressions may only use the "global-state" expression`,
				context.temp_allocator,
			)
		}

		// The layer may not belong to a style yet, so its global state is not
		// available here. The style reevaluates the expression when the layer
		// is added or changed.
		base := layer_make_base_unique(self)
		support.arc_release(base.visibility_expression)
		base.visibility_expression = support.arc_clone(expression)
		return nil
	}

	error: Convertible_Error
	defer convertible_error_destroy(&error)
	if visibility, ok := conversion_convert(Visibility_Type, value, &error); ok {
		layer_set_visibility(self, visibility)
		return nil
	}
	return convertible_error_clone(error, context.temp_allocator)
}

// Borrowed: valid while the layer's style data lives.
@(require_results)
layer_id :: proc(self: ^Layer) -> string {
	return erased_layer_style_base(self.style).id
}

// Borrowed: valid while the layer's style data lives.
@(require_results)
layer_source_id :: proc(self: ^Layer) -> string {
	return erased_layer_style_base(self.style).source
}

// Borrowed: valid while the layer's style data lives.
@(require_results)
layer_source_layer :: proc(self: ^Layer) -> string {
	return erased_layer_style_base(self.style).source_layer
}

// Copies `source_layer`.
layer_set_source_layer :: proc(self: ^Layer, source_layer: string) {
	if erased_layer_style_base(self.style).source_layer == source_layer {
		return
	}
	allocator := self.style.owner.allocator
	base := layer_make_base_unique(self)
	// The copy comes first: the new text may be part of the old.
	copy_ := strings.clone(source_layer, allocator)
	delete(base.source_layer, allocator)
	base.source_layer = copy_
}

// Copies `source_id`.
layer_set_source_id :: proc(self: ^Layer, source_id: string) {
	if erased_layer_style_base(self.style).source == source_id {
		return
	}
	allocator := self.style.owner.allocator
	base := layer_make_base_unique(self)
	// The copy comes first: the new text may be part of the old.
	copy_ := strings.clone(source_id, allocator)
	delete(base.source, allocator)
	base.source = copy_
}

// A copy of the layer's filter. Returns memory from `allocator`; free it
// with `filter_destroy`.
@(require_results)
layer_filter :: proc(self: ^Layer, allocator := context.allocator) -> Filter {
	return filter_clone(&erased_layer_style_base(self.style).filter, allocator)
}

// Copies `filter` (sharing its expression).
layer_set_filter :: proc(self: ^Layer, filter: ^Filter) {
	if filter_equal(&erased_layer_style_base(self.style).filter, filter) {
		return
	}
	allocator := self.style.owner.allocator
	base := layer_make_base_unique(self)
	copy_ := filter_clone(filter, allocator)
	filter_destroy(&base.filter)
	base.filter = copy_
}

@(require_results)
layer_visibility :: proc(self: ^Layer) -> Visibility_Type {
	return erased_layer_style_base(self.style).visibility
}

layer_set_visibility :: proc(self: ^Layer, value: Visibility_Type) {
	if value == layer_visibility(self) && erased_layer_style_base(self.style).visibility_expression == nil {
		return
	}
	base := layer_make_base_unique(self)
	base.visibility = value
	// Setting a constant visibility replaces any visibility expression.
	support.arc_release(base.visibility_expression)
	base.visibility_expression = nil
}

// Re-evaluates the layer's visibility expression (a "visibility" layout
// value using "global-state"), if any, against the given global state.
layer_reevaluate_visibility :: proc(self: ^Layer, global_state: ^Global_State_Map) {
	expression := erased_layer_style_base(self.style).visibility_expression
	if expression == nil {
		return
	}
	value := evaluate_visibility_expression(&expression.expr, global_state)
	if value == erased_layer_style_base(self.style).visibility {
		return
	}
	layer_make_base_unique(self).visibility = value
}

// The `visibility` layout value as the layer's JSON has it: the visibility
// expression, `"none"`, or nil for the default `"visible"`. Returns memory from
// `allocator`; free it with `feature_value_destroy`.
@(require_results)
layer_visibility_value :: proc(self: ^Layer, allocator := context.allocator) -> Maybe(Feature_Value) {
	if expression := erased_layer_style_base(self.style).visibility_expression; expression != nil {
		return expr_serialize(&expression.expr, allocator)
	}
	if layer_visibility(self) == .None {
		return feature_value_from_string("none", allocator)
	}
	return nil
}

// The serialized visibility expression, or a null value when the visibility
// is a constant. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(require_results)
layer_visibility_expression :: proc(self: ^Layer, allocator := context.allocator) -> Feature_Value {
	if expression := erased_layer_style_base(self.style).visibility_expression; expression != nil {
		return expr_serialize(&expression.expr, allocator)
	}
	return Feature_Value_Null{}
}

@(require_results)
layer_min_zoom :: proc(self: ^Layer) -> f64 {
	return erased_layer_style_base(self.style).min_zoom
}

@(require_results)
layer_max_zoom :: proc(self: ^Layer) -> f64 {
	return erased_layer_style_base(self.style).max_zoom
}

layer_set_min_zoom :: proc(self: ^Layer, min_zoom: f64) {
	if layer_min_zoom(self) == min_zoom {
		return
	}
	layer_make_base_unique(self).min_zoom = min_zoom
}

layer_set_max_zoom :: proc(self: ^Layer, max_zoom: f64) {
	if layer_max_zoom(self) == max_zoom {
		return
	}
	layer_make_base_unique(self).max_zoom = max_zoom
}

// The layer type's info; its name is borrowed: valid while the layer's
// style data lives.
@(require_results)
layer_info :: proc(self: ^Layer) -> Layer_Type_Info {
	return erased_layer_style_info(self.style)
}

// `expression`'s value against `global_state`, as a visibility; `visible`,
// with a warning, when it isn't `"visible"` or `"none"`.
@(private = "file")
evaluate_visibility_expression :: proc(expression: ^Expr, global_state: ^Global_State_Map) -> Visibility_Type {
	cx := Evaluation_Context {
		global_state = global_state,
	}
	result, err := expr_evaluate(expression, &cx)
	defer expression_value_destroy(&result)
	if err == nil {
		if text, ok := from_expression_value(string, &result); ok {
			defer delete(text)
			if visibility, parse_err := style_enum_from_name(Visibility_Type, text); parse_err == .None {
				return visibility
			}
		}
	}
	support.log_event(
		.Warn,
		LOG_TARGET_PARSE_STYLE,
		`visibility expression did not evaluate to "visible" or "none"; defaulting to "visible"`,
	)
	return .Visible
}

// Writes `Layer { id: "<id>", type: "<name>", .. }`: what tells layers apart
// rather than every property.
layer_debug_format :: proc(b: ^strings.Builder, self: ^Layer) {
	strings.write_string(b, "Layer { id: ")
	support.write_rust_debug_str(b, layer_id(self))
	strings.write_string(b, ", type: ")
	support.write_rust_debug_str(b, layer_info(self).name)
	strings.write_string(b, ", .. }")
}
