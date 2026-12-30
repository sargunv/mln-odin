package mln_style

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:time"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// The style's JSON-text entry points: they take and return style-spec JSON
// as text, so a caller on another thread hands over text and the style's
// own thread parses it.

// Adds the [layer](https://maplibre.org/maplibre-style-spec/layers/)
// that `json` describes, below the layer named `before_layer_id`, or
// above every layer when it is nil.
//
// Fails with `Error_Kind.Not_Found` if the style has no layer named
// `before_layer_id` or no source with the ID that the layer uses, with
// `.Already_Exists` if the style has a layer with the new layer's ID, and
// with `.Invalid_Argument` if `json` isn't a valid layer or its source
// can't feed a layer of its type.
style_add_layer_json :: proc(self: ^Style, json_: string, before_layer_id: Maybe(string)) -> (err: Error) {
	if before, ok := before_layer_id.?; ok && style_layer(self, before) == nil {
		return before_layer_not_found(before)
	}

	doc: serde_json.Document
	defer serde_json.document_destroy(&doc)
	value := parse(&doc, json_, "style layer") or_return
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	convertible := convertible_from_t(value)
	layer, ok := convert_layer(self.registry, &convertible, &error, self.allocator)
	if !ok {
		return conversion_error("style layer", &error)
	}

	return style_add_layer(self, layer, before_layer_id)
}

// Adds `layer` below the layer named `before_layer_id`, or above every
// layer when it is nil.
//
// Fails as `style_add_layer_json` does for a valid layer. Takes ownership of
// `layer`: the style frees it when it fails.
style_add_layer :: proc(self: ^Style, layer: Layer, before_layer_id: Maybe(string)) -> (err: Error) {
	layer := layer
	// Zero once the edit has taken it.
	defer layer_destroy(&layer)
	if before, ok := before_layer_id.?; ok && style_layer(self, before) == nil {
		return before_layer_not_found(before)
	}
	id := layer_id(&layer)
	if style_layer(self, id) != nil {
		return error_already_existsf("layer %s already exists", quote(id, context.temp_allocator))
	}
	type_info := layer_info(&layer)
	if type_info.source != .None {
		source_id := layer_source_id(&layer)
		source := style_source(self, source_id)
		if source == nil {
			return error_not_foundf(
				"layer %s uses source %s, which does not exist",
				quote(id, context.temp_allocator),
				quote(source_id, context.temp_allocator),
			)
		}
		if type_info.source != .Any && source_info(source).layer_kind != type_info.source {
			return error_invalid_argumentf(
				"source %s does not support %s layer %s",
				quote(source_id, context.temp_allocator),
				type_info.name,
				quote(id, context.temp_allocator),
			)
		}
	}
	edit := Edit_Add_Layer {
		layer  = layer,
		before = clone_id(before_layer_id, self.allocator),
	}
	layer = {}
	return style_apply(self, edit)
}

// Moves the layer named `id` below the layer named `before_layer_id`, or
// above every layer when it is nil. A move below itself changes nothing.
//
// Fails with `Error_Kind.Not_Found` if the style has no layer named `id` or
// `before_layer_id`.
style_move_layer :: proc(self: ^Style, id: string, before_layer_id: Maybe(string)) -> (err: Error) {
	if style_layer(self, id) == nil {
		return layer_not_found(id)
	}
	if before, ok := before_layer_id.?; ok {
		if before == id {
			return nil
		}
		if style_layer(self, before) == nil {
			return before_layer_not_found(before)
		}
	}
	return style_apply(
		self,
		Edit_Move_Layer{id = strings.clone(id, self.allocator), before = clone_id(before_layer_id, self.allocator)},
	)
}

// The layer named `id` as a
// [layer](https://maplibre.org/maplibre-style-spec/layers/) object;
// false if the style has no such layer. Adding the JSON back gives the same
// layer. Returns memory from `allocator`.
@(require_results)
style_layer_json :: proc(self: ^Style, id: string, allocator := context.allocator) -> (text: string, ok: bool) {
	layer := style_layer(self, id)
	if layer == nil {
		return {}, false
	}
	value := layer_serialize(layer, context.temp_allocator)
	return json_text(&value, allocator), true
}

// Sets the property `name` of the layer named `layer_id` to the JSON
// value `json`.
//
// `name` is one of the layer's layout or paint
// [properties](https://maplibre.org/maplibre-style-spec/layers/),
// `filter`, `minzoom`, `maxzoom`, `source` or `source-layer`, or an
// extension member (`<namespace>:<name>`). A `null` resets any of these
// but `source` and `source-layer` to its default, and unsets an extension
// member. The value of an extension member that the registry lacks is kept
// as it is, with a warning.
//
// Fails with `Error_Kind.Not_Found` if the style has no layer named
// `layer_id`, and with `.Invalid_Argument` if `json` isn't valid JSON, the
// layer has no property `name` or the value doesn't fit it.
style_set_layer_property_json :: proc(self: ^Style, layer_id: string, name: string, json_: string) -> (err: Error) {
	context_ := fmt.tprintf(
		"property %s of layer %s",
		quote(name, context.temp_allocator),
		quote(layer_id, context.temp_allocator),
	)
	value := parse_value(json_, context_, self.allocator) or_return
	return style_apply(
		self,
		Edit_Set_Layer_Property {
			layer = strings.clone(layer_id, self.allocator),
			name = strings.clone(name, self.allocator),
			value = value,
		},
	)
}

// The JSON value of the property `name` of the layer named `layer_id`, or
// nil if the layer doesn't set it. `name` is one of the names
// `style_set_layer_property_json` takes. The value can differ in form from
// the value that was set: a color set as `"#ff0000"` reads back as
// `"rgba(255,0,0,1)"`. Returns memory from `allocator`.
//
// Fails with `Error_Kind.Not_Found` if the style has no layer named
// `layer_id`.
style_layer_property_json :: proc(
	self: ^Style,
	layer_id: string,
	name: string,
	allocator := context.allocator,
) -> (
	json_: Maybe(string),
	err: Error,
) {
	layer := style_layer(self, layer_id)
	if layer == nil {
		return nil, layer_not_found(layer_id)
	}
	// Its memory is temporary or the layer's, so nothing here frees it.
	value: Maybe(Feature_Value)
	switch name {
	case "filter":
		filter := layer_filter(layer)
		defer filter_destroy(&filter)
		if filter_is_set(&filter) {
			value = filter_serialize(&filter, context.temp_allocator)
		}
	case "source", "source-layer":
		source := layer_source_id(layer) if name == "source" else layer_source_layer(layer)
		if source != "" {
			value = Feature_Value(source)
		}
	case "minzoom":
		zoom := layer_min_zoom(layer)
		if zoom != math.inf_f64(-1) {
			value = Feature_Value(zoom)
		}
	case "maxzoom":
		zoom := layer_max_zoom(layer)
		if zoom != math.inf_f64(1) {
			value = Feature_Value(zoom)
		}
	case "visibility":
		value = layer_visibility_value(layer, context.temp_allocator)
	case:
		// A name of an extension's is the layer type's property if it has one
		// of the name, and else a member.
		property := layer_property(layer, name, context.temp_allocator)
		if property.kind != .Undefined {
			value = property.value
		} else if is_extension_member(name) {
			if member := members_json(layer_members(layer), name); member != nil {
				value = member^
			}
		}
	}
	if v, ok := &value.?; ok {
		json_ = json_text(v, allocator)
	}
	return json_, nil
}

// Sets the [root property](https://maplibre.org/maplibre-style-spec/root/)
// `name` to the JSON value `json`, without reloading the style. A `null`
// resets it to its default, as if the style didn't set it.
//
// `light`, `sky`, `terrain`, `projection`, `state`, `transition` and the
// extension members (`<namespace>:<name>`) change. A `state` sets every
// global state property to its new default. A `transition` keeps whether
// placements fade, which the style spec's transition doesn't hold. The
// value of an extension member that the registry lacks is kept as it is,
// with a warning.
//
// Fails with `Error_Kind.Invalid_Argument` if `name` isn't a root property,
// or is `sources` or `layers`, or if `json` isn't a valid value for it; and
// with `.Unsupported` for the root properties that only take effect as a
// style loads (the default camera, the sprite, the glyphs and font faces,
// and the metadata).
style_set_root_property_json :: proc(self: ^Style, name: string, json_: string) -> (err: Error) {
	require_root_property(name) or_return
	context_ := fmt.tprintf("style root property %s", quote(name, context.temp_allocator))
	if is_extension_member(name) {
		value := parse_value(json_, context_, self.allocator) or_return
		return style_apply(self, Edit_Set_Member{name = strings.clone(name, self.allocator), value = value})
	}
	doc: serde_json.Document
	defer serde_json.document_destroy(&doc)
	value := parse(&doc, json_, context_) or_return
	is_null := serde_json.value_is_null(serde_json.Value(value^))
	convertible := convertible_from_t(value)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	functions := self.registry.parser.functions
	switch name {
	case "light":
		light: Light
		if !is_null {
			ok: bool
			light, ok = convert_light_with(
				&convertible,
				functions,
				self.registry.parser.experimental_style,
				false,
				&error,
				self.allocator,
			)
			if !ok {
				return conversion_error(context_, &error)
			}
		}
		style_apply(self, light) or_return
	case "sky":
		sky: Maybe(Sky)
		if !is_null {
			converted, ok := convert_sky_with(
				&convertible,
				functions,
				self.registry.parser.experimental_style,
				false,
				&error,
				self.allocator,
			)
			if !ok {
				return conversion_error(context_, &error)
			}
			sky = converted
		}
		style_apply(self, Edit_Set_Sky{sky}) or_return
	case "terrain":
		terrain: Maybe(Terrain)
		if !is_null {
			converted, ok := convert_terrain(&convertible, &error, self.allocator)
			if !ok {
				return conversion_error(context_, &error)
			}
			terrain = converted
		}
		style_apply(self, Edit_Set_Terrain{terrain}) or_return
	case "projection":
		projection: Projection
		if !is_null {
			ok: bool
			if projection, ok = convert_projection(&convertible, functions, &error, self.allocator); !ok {
				return conversion_error(context_, &error)
			}
		}
		style_apply(self, projection) or_return
	case "state":
		defaults: Global_State_Map
		if is_null {
			defaults = value_object_make(self.allocator)
		} else {
			defaults = state_defaults(value, context_, self.allocator) or_return
		}
		style_apply(self, defaults) or_return
	case "transition":
		transition: Property_Transition
		if is_null {
			transition = Property_Transition {
				duration = DEFAULT_TRANSITION_DURATION,
			}
		} else {
			ok: bool
			if transition, ok = property_transition_convert(Property_Transition, &convertible, &error); !ok {
				return conversion_error(context_, &error)
			}
		}
		style_apply(self, transition) or_return
	case:
		return error_unsupportedf("%s can't change while the style is loaded", context_)
	}
	return nil
}

// The JSON value of the [root property](https://maplibre.org/maplibre-style-spec/root/)
// `name`, or nil if neither the style nor the map sets it: the map gives a
// style without a `transition` a default duration. The value can differ in
// form from the value that was set, as with `style_layer_property_json`.
// The root properties that `style_set_root_property_json` can't change read
// as the style loaded them. `terrain` reads as the style holds it: with its
// default exaggeration filled in, and absent if the style dropped it as it
// loaded. A `sky` that sets none of its properties reads as `{}`: it turns
// on the default sky, which no `sky` doesn't. Returns memory from
// `allocator`.
//
// Fails with `Error_Kind.Invalid_Argument` if `name` isn't a root property,
// or is `sources` or `layers`.
style_root_property_json :: proc(
	self: ^Style,
	name: string,
	allocator := context.allocator,
) -> (
	json_: Maybe(string),
	err: Error,
) {
	require_root_property(name) or_return
	if is_extension_member(name) {
		if member := members_json(self.members, name); member != nil {
			json_ = json_text(member, allocator)
		}
		return json_, nil
	}
	// In temp memory.
	value: serde_json.Value
	ok: bool
	switch name {
	case "light":
		value, ok = defined_properties_json(self.light, context.temp_allocator)
	case "sky":
		if sky := self.sky; sky != nil {
			if value, ok = defined_properties_json(sky, context.temp_allocator); !ok {
				value, ok = serde_json.json_object(allocator = context.temp_allocator), true
			}
		}
	case "terrain":
		if terrain := self.terrain; terrain != nil {
			value = serde_json.json_object(
				{"source", terrain.source},
				{"exaggeration", serde_json.value_from_f64(shortest_f64(terrain.exaggeration))},
				allocator = context.temp_allocator,
			)
			ok = true
		}
	case "projection":
		value, ok = projection_json(self.projection, context.temp_allocator)
	case "state":
		defaults := &self.global_state_defaults.global_state_map
		if !sorted_map_is_empty(defaults) {
			definitions := serde_json.object_make(context.temp_allocator)
			it := sorted_map_iter(defaults)
			for key, default in sorted_map_iter_next(&it) {
				definition := serde_json.json_object(
					{"default", value_to_json(default, context.temp_allocator)},
					allocator = context.temp_allocator,
				)
				serde_json.object_insert(&definitions, strings.clone(key, context.temp_allocator), definition)
			}
			value, ok = definitions, true
		}
	case "transition":
		transition := self.transition
		members := serde_json.object_make(context.temp_allocator)
		if duration, set := transition.duration.?; set {
			serde_json.object_insert(
				&members,
				strings.clone("duration", context.temp_allocator),
				milliseconds_json(duration),
			)
		}
		if delay, set := transition.delay.?; set {
			serde_json.object_insert(
				&members,
				strings.clone("delay", context.temp_allocator),
				milliseconds_json(delay),
			)
		}
		if len(members) != 0 {
			value, ok = members, true
		}
	case:
		document, parse_err := serde_json.from_str(style_json(self), context.temp_allocator)
		if parse_err == nil {
			if member := serde_json.value_member(&document, name); member != nil {
				value, ok = serde_json.value_take(member), true
			}
		}
	}
	if ok {
		json_ = serde_json.to_string(value, allocator)
	}
	return json_, nil
}

// Sets the value `name` that the style's `global-state` expressions read
// to the JSON value `json`. A `null` resets it to the default that the
// style's `state` gives it.
//
// Fails with `Error_Kind.Invalid_Argument` if `json` isn't valid JSON.
style_set_global_state_property_json :: proc(self: ^Style, name: string, json_: string) -> (err: Error) {
	doc: serde_json.Document
	defer serde_json.document_destroy(&doc)
	value := parse(&doc, json_, fmt.tprintf("global state property %s", quote(name, context.temp_allocator))) or_return
	return style_apply(
		self,
		Edit_Set_Global_State {
			name = strings.clone(name, self.allocator),
			value = borrowed_json_to_value(value, self.allocator),
		},
	)
}

// The values that the style's `global-state` expressions read, as a JSON
// object. Returns memory from `allocator`.
@(require_results)
style_global_state_json :: proc(self: ^Style, allocator := context.allocator) -> string {
	// A view of the style's map, which `value` doesn't own.
	value := Feature_Value(&self.global_state.global_state_map)
	return json_text(&value, allocator)
}

// The style spec's root properties, other than `sources` and `layers`,
// which the source and layer calls change.
@(private = "file")
ROOT_PROPERTIES :: [?]string {
	"version",
	"name",
	"metadata",
	"center",
	"centerAltitude",
	"zoom",
	"bearing",
	"pitch",
	"roll",
	"state",
	"light",
	"sky",
	"projection",
	"terrain",
	"sprite",
	"glyphs",
	"font-faces",
	"transition",
}

@(private = "file")
require_root_property :: proc(name: string) -> (err: Error) {
	root_properties := ROOT_PROPERTIES
	if slice.contains(root_properties[:], name) || is_extension_member(name) {
		return nil
	}
	return error_invalid_argumentf(
		"%s is not a style root property that this call takes",
		quote(name, context.temp_allocator),
	)
}

// An object of the properties of `owner` that are set, or `ok` false when none
// is. `owner` is a type that `defined_properties` takes. Returns memory from
// `allocator`; free with `serde_json.value_destroy`.
@(private = "file")
defined_properties_json :: proc(owner: ^$S, allocator := context.allocator) -> (value: serde_json.Value, ok: bool) {
	members := serde_json.object_make(allocator)
	defined := defined_properties(owner)
	defer delete(defined, context.allocator)
	for &property in defined {
		defer {
			delete(property.name)
			style_property_destroy(&property.property)
		}
		// The table has each name once, so no member replaces another.
		serde_json.object_insert(
			&members,
			strings.clone(property.name, allocator),
			value_to_json(&property.property.value, allocator),
		)
	}
	if len(members) == 0 {
		serde_json.object_destroy(&members, allocator)
		return nil, false
	}
	return members, true
}

// The projection as style JSON, or `ok` false when its type isn't set. Returns
// memory from `allocator`; free with `serde_json.value_destroy`.
@(private = "file")
projection_json :: proc(
	projection: ^Projection,
	allocator := context.allocator,
) -> (
	value: serde_json.Value,
	ok: bool,
) {
	type := projection_property(projection, "type")
	defer style_property_destroy(&type)
	if type.kind == .Undefined {
		return nil, false
	}
	members := serde_json.object_make(allocator)
	serde_json.object_insert(&members, strings.clone("type", allocator), value_to_json(&type.value, allocator))
	return members, true
}

// Whole milliseconds as an integer, and finer durations with their
// fraction.
@(private = "file")
milliseconds_json :: proc(duration: time.Duration) -> serde_json.Value {
	if duration % time.Millisecond == 0 {
		// A `time.Duration` holds fewer milliseconds than a `u64`.
		return u64(duration / time.Millisecond)
	}
	return serde_json.value_from_f64(f64(duration) / 1e6)
}

// `value` as the `f64` with the same shortest decimal digits, so that an
// `f32` of 0.3 reads back as 0.3.
@(private = "file")
shortest_f64 :: proc(value: f32) -> f64 {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f32(&b, value)
	return support.parse_f64(strings.to_string(b)) or_else f64(value)
}

// The defaults of a root `state` object: each member is an object, whose
// `default` is the property's default. Returns memory from `allocator`; free
// with `sorted_map_destroy`.
@(private = "file")
state_defaults :: proc(
	value: ^Json,
	context_: string,
	allocator := context.allocator,
) -> (
	defaults: Global_State_Map,
	err: Error,
) {
	object, ok := &value.(serde_json.Object)
	if !ok {
		return {}, error_invalid_argumentf("%s: state must be an object", context_)
	}
	result := value_object_make(allocator)
	it := members(object)
	for name, definition in members_next(&it) {
		definition_object, definition_ok := &definition.(serde_json.Object)
		if !definition_ok {
			sorted_map_destroy(&result)
			return {}, error_invalid_argumentf("%s: state property %s must be an object", context_, quote(name, context.temp_allocator))
		}
		if default := borrowed_member(definition_object, "default"); default != nil {
			// `members` names each key once, so this replaces nothing.
			sorted_map_insert(&result, strings.clone(name, allocator), borrowed_json_to_value(default, allocator))
		}
	}
	return result, nil
}

// `id` in double quotes. Returns memory from `allocator`.
@(private = "file")
quote :: proc(id: string, allocator := context.allocator) -> string {
	return strings.concatenate({`"`, id, `"`}, allocator)
}

// `json` as an owned value, for an `Edit`. Returns memory from `allocator`;
// free with `serde_json.value_destroy`.
@(private = "file")
parse_value :: proc(
	json_: string,
	context_: string,
	allocator := context.allocator,
) -> (
	value: serde_json.Value,
	err: Error,
) {
	json_err: serde_json.Error
	value, json_err = serde_json.from_str(json_, allocator)
	if json_err != nil {
		return nil, invalid_json(context_, json_err)
	}
	return value, nil
}

// Reads `json` into `doc`, which borrows `json`, and returns its root, which
// borrows `doc`. Free `doc` with `serde_json.document_destroy`.
@(private = "file")
parse :: proc(doc: ^serde_json.Document, json_: string, context_: string) -> (value: ^Json, err: Error) {
	if json_err := serde_json.document_parse(doc, json_); json_err != nil {
		return nil, invalid_json(context_, json_err)
	}
	return (^Json)(&doc.root), nil
}

// The error of a text that isn't JSON.
@(private = "file")
invalid_json :: proc(context_: string, error: serde_json.Error) -> Error {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, context_)
	strings.write_string(&b, " is not valid JSON: ")
	serde_json.error_format(&b, error)
	return error_invalid_argument(strings.to_string(b))
}

@(private = "file")
conversion_error :: proc(context_: string, error: ^Convertible_Error) -> Error {
	return error_invalid_argumentf("%s: %s", context_, error.message)
}

@(private = "file")
layer_not_found :: proc(id: string) -> Error {
	return error_not_foundf("layer %s does not exist", quote(id, context.temp_allocator))
}

// The error of a `before_layer_id` that names no layer.
@(private = "file")
before_layer_not_found :: proc(before: string) -> Error {
	return error_not_foundf("before_layer_id %s does not exist", quote(before, context.temp_allocator))
}

// A copy of `id`, or nil for nil. Returns memory from `allocator`.
@(private = "file")
clone_id :: proc(id: Maybe(string), allocator := context.allocator) -> Maybe(string) {
	if text, ok := id.?; ok {
		return strings.clone(text, allocator)
	}
	return nil
}

// `value`'s JSON text. Returns memory from `allocator`.
@(private = "file")
json_text :: proc(value: ^Feature_Value, allocator := context.allocator) -> string {
	json_ := value_to_json(value, context.temp_allocator)
	return serde_json.to_string(json_, allocator)
}
