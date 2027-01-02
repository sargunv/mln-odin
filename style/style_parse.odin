package mln_style

// The style's text is read into a `serde_json.Document` tree, whose strings
// borrow from the text and whose objects keep their members in document order
// (conversion_borrowed.odin). The message of a JSON syntax error is
// serde_json's.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// What `parser_parse` returns: a style that isn't one fails with
// `Error_Kind.Invalid_Argument`; nil is success.
@(private)
Style_Parse_Result :: Error

// Reads a style's JSON, against the expression functions and layer types of
// a `Style_Registry`.
//
// Free it with `parser_destroy`.
Parser :: struct {
	registry:              ^Style_Registry, // Strong.
	sprites:               [dynamic]Sprite, // Owned.
	glyph_url:             string, // Owned.
	font_faces:            ^Shared_Font_Faces, // Strong; may be nil.
	sources:               [dynamic]Source, // Owned.
	layers:                [dynamic]Layer, // Owned.
	transition:            Property_Transition,
	light:                 Light, // Owned.
	sky:                   Maybe(Sky), // Owned.
	terrain:               Maybe(Terrain), // Owned.
	projection:            Projection, // Owned.
	// The root's extension members.
	members:               Members, // Owned.
	// Default values of the root "state" property, keyed by state property
	// name, used by the "global-state" expression.
	global_state_defaults: Global_State_Map, // Owned.
	name:                  string, // Owned.
	lat_lng:               Lat_Lng,
	zoom:                  f64,
	bearing:               f64,
	pitch:                 f64,
	roll:                  f64,
	center_altitude:       f64,
	allocator:             runtime.Allocator,
}

// A parser of styles whose layers and expressions are `registry`'s (it
// keeps a strong reference). Returns memory from `allocator`; free it with
// `parser_destroy`.
@(require_results)
parser_make :: proc(registry: ^Style_Registry, allocator := context.allocator) -> Parser {
	return Parser {
		registry = support.arc_clone(registry),
		sprites = make([dynamic]Sprite, allocator),
		sources = make([dynamic]Source, allocator),
		layers = make([dynamic]Layer, allocator),
		transition = Property_Transition{duration = DEFAULT_TRANSITION_DURATION},
		global_state_defaults = value_object_make(allocator),
		allocator = allocator,
	}
}

parser_destroy :: proc(self: ^Parser) {
	if self.allocator.procedure == nil {
		return
	}
	support.arc_release(self.registry)
	support.destroy_list(&self.sprites, sprite_destroy, self.allocator)
	delete(self.glyph_url, self.allocator)
	support.arc_release(self.font_faces)
	support.destroy_list(&self.sources, source_destroy)
	support.destroy_list(&self.layers, layer_destroy)
	light_properties_destroy(&self.light.properties, self.allocator)
	if sky, ok := &self.sky.?; ok {
		sky_properties_destroy(&sky.properties, self.allocator)
	}
	if terrain, ok := &self.terrain.?; ok {
		terrain_destroy(terrain)
	}
	projection_destroy(&self.projection)
	members_destroy(&self.members)
	sorted_map_destroy(&self.global_state_defaults, self.allocator)
	delete(self.name, self.allocator)
	self^ = {}
}

// The `destroy` of `Parser.font_faces`: destroys each face.
@(private = "file")
parser_font_faces_destroy :: proc(self: ^Shared_Font_Faces) {
	font_faces_destroy(&self.font_faces, self.allocator)
}

// Destroys each face, whose memory came from `allocator`, and frees the array.
@(private = "file")
font_faces_destroy :: proc(font_faces: ^Font_Faces, allocator: runtime.Allocator) {
	support.destroy_all(font_faces[:], font_face_destroy, allocator)
	delete(font_faces^)
	font_faces^ = nil
}

@(private = "file")
is_number :: proc(value: ^Json) -> bool {
	return serde_json.value_is_number((^serde_json.Value)(value)^)
}

@(private = "file")
number_or_zero :: proc(value: ^Json) -> f64 {
	number, _ := serde_json.value_as_f64((^serde_json.Value)(value)^)
	return number
}

// The text of a string value. Borrowed: valid while the document and its text
// live.
@(private = "file")
json_as_str :: proc(value: ^Json) -> (text: string, ok: bool) {
	return serde_json.value_as_str((^serde_json.Value)(value)^)
}

// The invalid argument error of a JSON error; its text lives in temp memory.
@(private = "file")
serde_json_error :: proc(error: serde_json.Error) -> Error {
	message := strings.builder_make(context.temp_allocator)
	serde_json.error_format(&message, error)
	return error_invalid_argument(strings.to_string(message))
}

// Reads the style `json` into the parser's fields, warning about each part
// it skips. Fails with `Error_Kind.Invalid_Argument` for text that isn't
// JSON (serde_json's message) or a document that isn't an object; the
// error's text lives in temp memory.
parser_parse :: proc(self: ^Parser, json_: string) -> (err: Style_Parse_Result) {
	context.allocator = self.allocator
	document: serde_json.Document
	defer serde_json.document_destroy(&document)
	if error := serde_json.document_parse(&document, json_); error != nil {
		return serde_json_error(error)
	}

	object, is_object := &document.root.(serde_json.Object)
	if !is_object {
		return error_invalid_argument("style must be an object")
	}

	if version_value := borrowed_member(object, "version"); version_value != nil {
		// A number's integer part; anything else is no version.
		version: i64
		if is_number(version_value) {
			integer := (^serde_json.Value)(version_value)^
			version =
				serde_json.value_as_i64(integer) or_else support.saturating_cast(i64, number_or_zero(version_value))
		}
		if version != 8 {
			support.log_event(
				.Warn,
				LOG_TARGET_PARSE_STYLE,
				"current renderer implementation only supports style spec version 8; using an outdated style will cause rendering errors",
			)
		}
	}

	if value := borrowed_member(object, "name"); value != nil {
		if name, ok := json_as_str(value); ok {
			delete(self.name)
			self.name = strings.clone(name)
		}
	}

	if value := borrowed_member(object, "center"); value != nil {
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		convertible := convertible_from_t(value)
		if lat_lng, converted := conversion_convert(Lat_Lng, &convertible, &error); converted {
			self.lat_lng = lat_lng
		} else {
			support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "center coordinate must be a longitude, latitude pair")
		}
	}

	if value := borrowed_member(object, "centerAltitude"); value != nil && is_number(value) {
		self.center_altitude = number_or_zero(value)
	}

	if value := borrowed_member(object, "zoom"); value != nil && is_number(value) {
		self.zoom = number_or_zero(value)
	}

	if value := borrowed_member(object, "bearing"); value != nil && is_number(value) {
		self.bearing = number_or_zero(value)
	}

	if value := borrowed_member(object, "pitch"); value != nil && is_number(value) {
		self.pitch = number_or_zero(value)
	}

	if value := borrowed_member(object, "roll"); value != nil && is_number(value) {
		self.roll = number_or_zero(value)
	}

	if value := borrowed_member(object, "transition"); value != nil {
		parser_parse_transition(self, value)
	}

	if value := borrowed_member(object, "light"); value != nil {
		parser_parse_light(self, value)
	}

	if value := borrowed_member(object, "terrain"); value != nil {
		parser_parse_terrain(self, value)
	}

	if value := borrowed_member(object, "sky"); value != nil {
		parser_parse_sky(self, value)
	}

	if value := borrowed_member(object, "projection"); value != nil {
		parser_parse_projection(self, value)
	}

	if value := borrowed_member(object, "state"); value != nil {
		parser_parse_state(self, value)
	}

	if value := borrowed_member(object, "sources"); value != nil {
		parser_parse_sources(self, value)
	}

	if value := borrowed_member(object, "layers"); value != nil {
		parser_parse_layers(self, value)
	}

	if value := borrowed_member(object, "sprite"); value != nil {
		parser_parse_sprites(self, value)
	}

	if value := borrowed_member(object, "glyphs"); value != nil {
		if glyphs, ok := json_as_str(value); ok {
			delete(self.glyph_url)
			self.glyph_url = strings.clone(glyphs)
		}
	}

	if value := borrowed_member(object, "font-faces"); value != nil {
		if faces, ok := &value.(serde_json.Object); ok {
			support.arc_release(self.font_faces)
			self.font_faces = support.arc_create(
				Shared_Font_Faces{font_faces = parse_font_faces(faces, self.registry.parser.experimental_style)},
				parser_font_faces_destroy,
			)
		}
	}

	it := members(object)
	for name, value in members_next(&it) {
		if is_extension_member(name) {
			parser_parse_member(self, name, value)
		}
	}

	// Call for side effect of logging warnings for invalid values.
	stacks := parser_font_stacks(self)
	sorted_set_destroy(&stacks)

	return nil
}

@(private = "file")
parser_parse_transition :: proc(self: ^Parser, value: ^Json) {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	convertible := convertible_from_t(value)
	converted, ok := conversion_convert(Property_Transition, &convertible, &error)
	if !ok {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Style transition is invalid", {"error", error.message})
		return
	}

	self.transition = converted
}

@(private = "file")
parser_parse_light :: proc(self: ^Parser, value: ^Json) {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	convertible := convertible_from_t(value)
	parser := self.registry.parser
	converted, ok := convert_light_with(&convertible, parser.functions, parser.experimental_style, true, &error)
	if !ok {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Style light is invalid", {"error", error.message})
		return
	}

	light_properties_destroy(&self.light.properties)
	self.light = converted
}

@(private = "file")
parser_parse_sky :: proc(self: ^Parser, value: ^Json) {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	convertible := convertible_from_t(value)
	parser := self.registry.parser
	converted, ok := convert_sky_with(&convertible, parser.functions, parser.experimental_style, true, &error)
	if !ok {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Style sky is invalid", {"error", error.message})
		return
	}

	if sky, has_sky := &self.sky.?; has_sky {
		sky_properties_destroy(&sky.properties)
	}
	self.sky = converted
}

@(private = "file")
parser_parse_terrain :: proc(self: ^Parser, value: ^Json) {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	convertible := convertible_from_t(value)
	converted, ok := convert_terrain(&convertible, &error)
	if !ok {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Style terrain is invalid", {"error", error.message})
		return
	}

	if terrain, has_terrain := &self.terrain.?; has_terrain {
		terrain_destroy(terrain)
	}
	self.terrain = converted
}

@(private = "file")
parser_parse_projection :: proc(self: ^Parser, value: ^Json) {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	convertible := convertible_from_t(value)
	converted, ok := convert_projection(&convertible, self.registry.parser.functions, &error)
	if !ok {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Style projection is invalid", {"error", error.message})
		return
	}

	projection_destroy(&self.projection)
	self.projection = converted
}

@(private = "file")
parser_parse_member :: proc(self: ^Parser, name: string, value: ^Json) {
	convertible := convertible_from_t(value)
	member_value, err := style_registry_member_value(self.registry, .Root, name, &convertible)
	if error, failed := err.?; failed {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Style member is invalid", {"error", error.message})
		return
	}
	members_set(&self.members, name, member_value)
}

@(private = "file")
parser_parse_state :: proc(self: ^Parser, value: ^Json) {
	object, is_object := &value.(serde_json.Object)
	if !is_object {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "state must be an object")
		return
	}

	it := members(object)
	for property_name, definition in members_next(&it) {
		member_object, ok := &definition.(serde_json.Object)
		if !ok {
			support.log_event(
				.Warn,
				LOG_TARGET_PARSE_STYLE,
				"state property must be an object",
				{"property", support.Str(property_name)},
			)
			continue
		}
		default := borrowed_member(member_object, "default")
		if default == nil {
			continue
		}
		// emplace: the first definition wins.
		sorted_map_get_or_insert_with(
			&self.global_state_defaults,
			property_name,
			proc(default: ^Json) -> Feature_Value {
				return borrowed_json_to_value(default)
			},
			default,
		)
	}
}

@(private = "file")
parser_parse_sources :: proc(self: ^Parser, value: ^Json) {
	object, is_object := &value.(serde_json.Object)
	if !is_object {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "sources must be an object")
		return
	}

	it := members(object)
	for id, property_value in members_next(&it) {
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		convertible := convertible_from_t(property_value)
		source, ok := convert_source(&convertible, &error, id, self.registry)
		if !ok {
			support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Style source is invalid", {"error", error.message})
			continue
		}

		append(&self.sources, source)
	}
}

@(private = "file")
parser_parse_sprites :: proc(self: ^Parser, value: ^Json) {
	if url, is_string := json_as_str(value); is_string {
		append(&self.sprites, sprite_make("default", url))
	} else if array, is_array := &value.(serde_json.Array); is_array {
		// Its keys borrow the ids of `self.sprites`.
		sprite_ids := make(map[string]struct{}, context.temp_allocator)
		for &element in array {
			sprite_value := (^Json)(&element)
			object, is_object := &sprite_value.(serde_json.Object)
			if !is_object {
				support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "sprite child must be an object")
				continue
			}

			sprite: Sprite
			if kind := borrowed_member(object, "org.maplibre.mlnrs:type"); kind != nil {
				sprite = parser_parse_sprite_collection(self, object, kind) or_continue
			} else {
				error: Convertible_Error
				defer convertible_error_destroy(&error)
				convertible := convertible_from_t(sprite_value)
				ok: bool
				sprite, ok = conversion_convert(Sprite, &convertible, &error)
				if !ok {
					support.log_event(
						.Warn,
						LOG_TARGET_PARSE_STYLE,
						"Style sprite is invalid",
						{"error", error.message},
					)
					continue
				}
			}

			if sprite.id in sprite_ids {
				support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "sprite ids must be unique")
				sprite_destroy(&sprite)
				continue
			}

			sprite_ids[sprite.id] = {}
			append(&self.sprites, sprite)
		}
	} else {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "sprite must be an object or string")
	}
}

// The text of `value`, which is nil for a member that the object lacks; `ok` is
// false unless it is a string that isn't empty. Borrowed from the document.
@(private = "file")
non_empty_str :: proc(value: ^Json) -> (text: string, ok: bool) {
	if value == nil {
		return
	}
	text = json_as_str(value) or_return
	return text, text != ""
}

// Reads `object`, a sprite whose type `type` is "font" or names a plugin's. Not
// ok, with a warning, for an invalid one, and for a font's without experimental
// syntax. An asset that is invalid is left out. Returns memory from the parser's
// allocator; free it with `sprite_destroy`.
@(private = "file")
parser_parse_sprite_collection :: proc(
	self: ^Parser,
	object: ^serde_json.Object,
	type: ^Json,
) -> (
	sprite: Sprite,
	ok: bool,
) {
	allocator := self.allocator
	kind, kind_ok := non_empty_str(type)
	if !kind_ok {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Invalid sprite type")
		return
	}
	if kind == "font" && !self.registry.parser.experimental_style {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Experimental font sprites disabled")
		return
	}
	id, id_ok := non_empty_str(borrowed_member(object, "id"))
	if !id_ok || strings.contains_rune(id, ':') {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Invalid typed sprite id")
		return
	}

	defer if !ok {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Invalid sprite collection", {"id", id}, {"kind", kind})
	}
	if kind == "font" {
		font := parse_sprite_font(object, id, allocator) or_return
		return Sprite{id = strings.clone(id, allocator), source = font}, true
	}
	collection := support.arc_create(
		Sprite_Collection {
			kind = strings.clone(kind, allocator),
			assets = make(map[string]Sprite_Asset, allocator),
			contents_allocator = allocator,
		},
		sprite_collection_destroy,
		allocator,
	)
	defer if !ok {
		support.arc_release(collection)
	}
	if url := borrowed_member(object, "url"); url != nil {
		template := json_as_str(url) or_return
		if !strings.contains(template, "{name}") {
			return
		}
		collection.template = strings.clone(template, allocator)
	}
	defaults: serde_json.Object
	if options := borrowed_member(object, "org.maplibre.mlnrs:options"); options != nil {
		defaults = value_from_json(options, context.temp_allocator).(serde_json.Object) or_return
		// An asset's URL is its own.
		if _, has_url := serde_json.object_get(defaults, "url"); has_url {
			return
		}
	}
	if collection.template != nil {
		collection.template_options = serde_json.to_string(serde_json.Value(defaults), allocator)
	}
	if assets := borrowed_member(object, "org.maplibre.mlnrs:assets"); assets != nil {
		items := (&assets.(serde_json.Object)) or_return
		it := members(items)
		for name, item in members_next(&it) {
			if name == "" {
				support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Invalid sprite asset name", {"sprite", id})
				continue
			}
			asset, asset_ok := parse_sprite_asset(item, defaults, allocator)
			if !asset_ok {
				support.log_event(
					.Warn,
					LOG_TARGET_PARSE_STYLE,
					"Invalid sprite asset",
					{"sprite", id},
					{"asset", name},
				)
				continue
			}
			collection.assets[strings.clone(name, allocator)] = asset
		}
	}
	if len(collection.assets) == 0 && collection.template == nil {
		return
	}
	return Sprite{id = strings.clone(id, allocator), source = collection}, true
}

// Reads the members of the font's collection `id`. A text that can't be an icon is
// left out. The caller owns the strong reference, whose memory is from `allocator`.
@(private = "file")
parse_sprite_font :: proc(
	object: ^serde_json.Object,
	id: string,
	allocator: runtime.Allocator,
) -> (
	font: ^Sprite_Font,
	ok: bool,
) {
	if borrowed_member(object, "url") != nil || borrowed_member(object, "org.maplibre.mlnrs:options") != nil {
		return
	}
	family := non_empty_str(borrowed_member(object, "org.maplibre.mlnrs:font")) or_return
	items: ^serde_json.Object
	assets := borrowed_member(object, "org.maplibre.mlnrs:assets")
	if assets != nil {
		items = (&assets.(serde_json.Object)) or_return
	}
	font = support.arc_create(
		Sprite_Font {
			family = strings.clone(family, allocator),
			assets = make(map[string]string, allocator),
			contents_allocator = allocator,
		},
		sprite_font_destroy,
		allocator,
	)
	if items == nil {
		return font, true
	}
	it := members(items)
	for name, item in members_next(&it) {
		text, is_string := json_as_str(item)
		if name == "" || !is_string || !sprite_font_is_valid_text(text) {
			support.log_event(
				.Warn,
				LOG_TARGET_PARSE_STYLE,
				"Invalid font sprite asset",
				{"sprite", id},
				{"asset", name},
			)
			continue
		}
		font.assets[strings.clone(name, allocator)] = strings.clone(text, allocator)
	}
	if len(font.assets) == 0 {
		support.arc_release(font)
		return nil, false
	}
	return font, true
}

// Reads the asset `item`, whose members go over the collection's `defaults`.
// Returns memory from `allocator`; free it with `sprite_asset_destroy`.
@(private = "file")
parse_sprite_asset :: proc(
	item: ^Json,
	defaults: serde_json.Object,
	allocator: runtime.Allocator,
) -> (
	asset: Sprite_Asset,
	ok: bool,
) {
	if !serde_json.value_is_object((^serde_json.Value)(item)^) {
		return
	}
	options := value_from_json(item, context.temp_allocator)
	object := (&options.(serde_json.Object)) or_return
	if url, has_url := serde_json.object_remove(object, "url"); has_url {
		text := serde_json.value_as_str(url) or_return
		if text == "" {
			return
		}
		asset.url = strings.clone(text, allocator)
	}
	if len(defaults) != 0 {
		merged := serde_json.Object(slice.clone_to_dynamic(defaults[:], context.temp_allocator))
		for member in object {
			serde_json.object_insert(&merged, member.key, member.value)
		}
		object^ = merged
	}
	asset.options = serde_json.to_string(options, allocator)
	return asset, true
}

@(private = "file")
parser_parse_layers :: proc(self: ^Parser, value: ^Json) {
	// The ids borrow from the document, here and in `layers_map` and `stack`.
	ids := make([dynamic]string)
	defer delete(ids)

	array, is_array := &value.(serde_json.Array)
	if !is_array {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "layers must be an array")
		return
	}

	layers_map := make(map[string]Layer_Entry)
	defer {
		for _, &entry in layers_map {
			layer_entry_destroy(&entry)
		}
		delete(layers_map)
	}

	for &element in array {
		layer_value := (^Json)(&element)
		layer_object, ok := &layer_value.(serde_json.Object)
		if !ok {
			support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "layer must be an object")
			continue
		}

		id := borrowed_member(layer_object, "id")
		if id == nil {
			support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "layer must have an id")
			continue
		}

		layer_id, is_string := json_as_str(id)
		if !is_string {
			support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "layer id must be a string")
			continue
		}

		if layer_id in layers_map {
			support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "duplicate layer id", {"layer_id", layer_id})
			continue
		}

		layers_map[layer_id] = Layer_Entry {
			value = layer_value,
		}
		append(&ids, layer_id)
	}

	// Store a stack of layer IDs we're parsing right now. This is to
	// prevent reference cycles.
	stack := make([dynamic]string)
	defer delete(stack)

	for id in ids {
		parse_layer(self.registry, id, &layers_map, &stack)
	}

	for id in ids {
		if entry, found := &layers_map[id]; found {
			if layer, ok := entry.layer.?; ok {
				entry.layer = nil
				append(&self.layers, layer)
			}
		}
	}
}

// Each layer's style data, borrowed from the layers. Temp memory.
@(private = "file")
parser_layer_styles :: proc(self: ^Parser) -> []^Erased_Layer_Style {
	styles := make([]^Erased_Layer_Style, len(self.layers), context.temp_allocator)
	for &layer, i in self.layers {
		styles[i] = layer.style
	}
	return styles
}

// Statically evaluate layer properties to determine what font stacks are
// used. Returns memory from `allocator`; free it with `sorted_set_destroy`.
@(require_results)
parser_font_stacks :: proc(self: ^Parser, allocator := context.allocator) -> Sorted_Set(Layer_Font_Stack) {
	return font_stacks(parser_layer_styles(self), allocator)
}

// The URLs of the files that the layers' resource properties and the assets of
// registered sprite plugins name in the style alone. A sprite's template isn't
// one, as it needs an image's name. Returns memory from `allocator`; free it
// with `sorted_set_destroy`.
@(require_results)
parser_resource_urls :: proc(self: ^Parser, allocator := context.allocator) -> Sorted_Set(string) {
	urls := resource_urls(parser_layer_styles(self), allocator)
	for sprite in self.sprites {
		collection := sprite.source.(^Sprite_Collection) or_continue
		if !sorted_set_contains(&self.registry.sprite_types, collection.kind) {
			continue
		}
		for _, asset in collection.assets {
			if url, ok := asset.url.?; ok {
				sorted_set_insert(&urls, strings.clone(url, allocator))
			}
		}
	}
	return urls
}

// A layer of the document while `parser_parse_layers` resolves `ref`s: its
// JSON, and the layer once it parsed. Free it with `layer_entry_destroy`.
@(private = "file")
Layer_Entry :: struct {
	value: ^Json, // Borrowed: valid until the document is destroyed.
	layer: Maybe(Layer), // Owned.
}

@(private = "file")
layer_entry_destroy :: proc(self: ^Layer_Entry) {
	if layer, ok := &self.layer.?; ok {
		layer_destroy(layer)
	}
	self^ = {}
}

// Parses the layer `id` of `layers_map` into its entry, first parsing the
// layer it refers to with `ref`; `stack` holds the ids being parsed, to
// refuse reference cycles. Each layer comes from `allocator`.
@(private = "file")
parse_layer :: proc(
	registry: ^Style_Registry,
	id: string,
	layers_map: ^map[string]Layer_Entry,
	stack: ^[dynamic]string,
	allocator := context.allocator,
) {
	entry, ok := &layers_map[id]
	if !ok {
		return
	}
	if entry.layer != nil {
		// Skip parsing this again. We already have a valid layer definition.
		return
	}
	value := entry.value

	// Make sure we have not previously attempted to parse this layer.
	if slice.contains(stack[:], id) {
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "layer reference is circular", {"layer_id", support.Str(id)})
		return
	}

	ref_val: ^Json
	if object, is_object := &value.(serde_json.Object); is_object {
		ref_val = borrowed_member(object, "ref")
	}
	if ref_val != nil {
		// This layer is referencing another layer. Recursively parse that layer.
		ref_, is_string := json_as_str(ref_val)
		if !is_string {
			support.log_event(
				.Warn,
				LOG_TARGET_PARSE_STYLE,
				"layer ref must be a string",
				{"layer_id", support.Str(id)},
			)
			return
		}

		if ref_ not_in layers_map {
			support.log_event(
				.Warn,
				LOG_TARGET_PARSE_STYLE,
				"layer references an unknown layer",
				{"layer_id", support.Str(id)},
				{"ref_layer_id", support.Str(ref_)},
			)
			return
		}

		// Recursively parse the referenced layer.
		inject_at(stack, 0, id)
		parse_layer(registry, ref_, layers_map, stack, allocator)
		ordered_remove(stack, 0)

		referenced, _ := &layers_map[ref_]
		reference, parsed := &referenced.layer.?
		if !parsed {
			return
		}

		layer := layer_clone_ref(reference, id, allocator)
		convertible := convertible_from_t(value)
		if error, failed := set_paint_properties(&layer, &convertible, .Skip).?; failed {
			support.log_event(
				.Warn,
				LOG_TARGET_PARSE_STYLE,
				"Layer paint properties are invalid",
				{"error", error.message},
			)
		}
		entry.layer = layer
	} else {
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		convertible := convertible_from_t(value)
		converted, layer_ok := convert_layer_with(registry, &convertible, &error, .Skip, allocator)
		if !layer_ok {
			support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Style layer is invalid", {"error", error.message})
			return
		}
		entry.layer = converted
	}
}

// Reads hex digits, after an optional `+`; not ok for anything else and past
// `max(u32)`.
@(private = "file")
u32_from_hex :: proc(s: string) -> (value: u32, ok: bool) {
	digits := strings.trim_prefix(s, "+")
	if digits == "" {
		return
	}
	for i in 0 ..< len(digits) {
		digit: u32
		switch c := digits[i]; c {
		case '0' ..= '9':
			digit = u32(c - '0')
		case 'a' ..= 'f':
			digit = u32(c - 'a') + 10
		case 'A' ..= 'F':
			digit = u32(c - 'A') + 10
		case:
			return 0, false
		}
		scaled, overflow := intrinsics.overflow_mul(value, 16)
		if overflow {
			return 0, false
		}
		// `scaled` is a multiple of 16, so the digit always fits.
		value = scaled + digit
	}
	return value, true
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

// The `CPAL` palette that a font file draws its color glyphs with: a palette's
// index, or `"light"` or `"dark"`.
@(private = "file")
PALETTE_OPTION :: "org.maplibre.mlnrs:base-palette"

// Colors in place of the palette's, by their index in it.
@(private = "file")
PALETTE_OVERRIDES_OPTION :: "org.maplibre.mlnrs:override-colors"

// The option `name` of a font file. An experimental option that isn't enabled
// adds a warning, from `allocator`, and is nil. Borrowed: valid while
// `font_file` doesn't change.
@(private = "file", require_results)
experimental_font_option :: proc(
	font_file: ^serde_json.Object,
	name: string,
	experimental: bool,
	warnings: ^[dynamic]string,
	allocator: runtime.Allocator,
) -> ^Json {
	value := borrowed_member(font_file, name)
	if value != nil && !experimental {
		append(warnings, fmt.aprintf("enable experimental style features to use '%s'", name, allocator = allocator))
		return nil
	}
	return value
}

// Reads `PALETTE_OPTION`; a value that is no palette adds a warning, from
// `allocator`, and is palette 0.
@(private = "file", require_results)
parse_font_palette :: proc(value: ^Json, warnings: ^[dynamic]string, allocator: runtime.Allocator) -> Font_Palette {
	if index, is_index := serde_json.value_as_u64((^serde_json.Value)(value)^); is_index && index <= u64(max(u16)) {
		return {kind = .Index, index = u16(index)}
	}
	name, is_name := json_as_str(value)
	switch {
	case !is_name:
		append(
			warnings,
			strings.clone(`Invalid base-palette in font-face: must be a palette index, "light", or "dark"`, allocator),
		)
	case name == "light":
		return {kind = .Light}
	case name == "dark":
		return {kind = .Dark}
	case:
		append(warnings, fmt.aprintf("Invalid base-palette in font-face: %s", name, allocator = allocator))
	}
	return {}
}

// Reads `PALETTE_OVERRIDES_OPTION`, an object of colors by index; adds a
// warning for each entry it can't read, and skips the entry. The result and the
// warnings come from `allocator`.
@(private = "file", require_results)
parse_font_palette_overrides :: proc(
	value: ^Json,
	warnings: ^[dynamic]string,
	allocator: runtime.Allocator,
) -> [dynamic]Palette_Override {
	object, is_object := &value.(serde_json.Object)
	if !is_object {
		append(warnings, strings.clone("Invalid override-colors in font-face: must be an object", allocator))
		return nil
	}
	colors := make([dynamic]Palette_Color, allocator)
	defer delete(colors)
	it := members(object)
	for key, entry in members_next(&it) {
		index, index_err := palette_index(key)
		if index_err != nil {
			append(warnings, fmt.aprintf("Invalid override-colors index in font-face: %s", key, allocator = allocator))
			continue
		}
		text, is_text := json_as_str(entry)
		color, color_ok := color_parse(text)
		if !is_text || !color_ok {
			append(
				warnings,
				fmt.aprintf("Invalid override-colors color in font-face for index %d", index, allocator = allocator),
			)
			continue
		}
		append(&colors, Palette_Color{index = index, color = color})
	}
	return palette_overrides(colors[:], allocator)
}

// The axes that a variable font draws at, by their tags.
@(private = "file")
VARIATION_SETTINGS_OPTION :: "org.maplibre.mlnrs:font-variation-settings"

// The features that all text of a font face shapes with, by their tags.
@(private = "file")
FEATURE_SETTINGS_OPTION :: "org.maplibre.mlnrs:font-feature-settings"

// Reads the option `name`, an object of settings by OpenType tag that `parse`
// reads; adds a warning for each entry it can't read, and skips the entry. The
// result, in the object's order, and the warnings come from `allocator`.
@(private = "file", require_results)
parse_font_settings :: proc(
	name: string,
	settings: ^Json,
	warnings: ^[dynamic]string,
	allocator: runtime.Allocator,
	parse: proc(tag: [4]u8, value: ^Json) -> (setting: $T, ok: bool),
) -> [dynamic]T {
	object, is_object := &settings.(serde_json.Object)
	if !is_object {
		append(warnings, fmt.aprintf("Invalid %s in font-face: must be an object", name, allocator = allocator))
		return nil
	}
	values := make([dynamic]T, allocator)
	it := members(object)
	for key, value in members_next(&it) {
		if len(key) == 4 {
			if setting, ok := parse({key[0], key[1], key[2], key[3]}, value); ok {
				append(&values, setting)
				continue
			}
		}
		append(warnings, fmt.aprintf("Invalid %s entry: %s", name, key, allocator = allocator))
	}
	return values
}

@(private = "file", require_results)
font_tag_less :: proc(a, b: [4]u8) -> bool {
	a, b := a, b
	return string(a[:]) < string(b[:])
}

// Parses a font file of a font face: an object with a `url`, with an optional
// `unicode-range` that limits the code points the font draws, and with
// `experimental`, with options for its features, its axes and the palette of
// its color glyphs. Adds a warning for each option and range that it can't
// read or that isn't enabled, and skips it. The face, and each warning, come
// from `allocator`.
@(private = "file")
parse_font_file :: proc(
	face_name: string,
	font_file: ^serde_json.Object,
	experimental: bool,
	warnings: ^[dynamic]string,
	allocator := context.allocator,
) -> Font_Face {
	font_face := Font_Face {
		name   = strings.clone(face_name, allocator),
		ranges = make([dynamic]Font_Face_Range, allocator),
	}
	append(&font_face.ranges, ALL_CODE_POINTS)

	if value := borrowed_member(font_file, "url"); value != nil {
		if url, ok := json_as_str(value); ok {
			font_face.url = strings.clone(url, allocator)
		}
	}

	palette := experimental_font_option(font_file, PALETTE_OPTION, experimental, warnings, allocator)
	overrides := experimental_font_option(font_file, PALETTE_OVERRIDES_OPTION, experimental, warnings, allocator)
	// The settings are sorted, as the object's order doesn't affect the font's
	// identity.
	variations := experimental_font_option(font_file, VARIATION_SETTINGS_OPTION, experimental, warnings, allocator)
	if variations != nil {
		font_face.variations = parse_font_settings(
			"font-variation-settings",
			variations,
			warnings,
			allocator,
			proc(tag: [4]u8, value: ^Json) -> (setting: Font_Variation, ok: bool) {
				number := serde_json.value_as_f64((^serde_json.Value)(value)^) or_return
				return font_variation_make(tag, f32(number))
			},
		)
		slice.sort_by(font_face.variations[:], proc(a, b: Font_Variation) -> bool {
			return font_tag_less(a.tag, b.tag)
		})
	}
	features := experimental_font_option(font_file, FEATURE_SETTINGS_OPTION, experimental, warnings, allocator)
	if features != nil {
		font_face.features = parse_font_settings(
			"font-feature-settings",
			features,
			warnings,
			allocator,
			proc(tag: [4]u8, value: ^Json) -> (setting: Font_Feature, ok: bool) {
				number := serde_json.value_as_u64((^serde_json.Value)(value)^) or_return
				if number > u64(max(u32)) || !valid_font_tag(tag) {
					return
				}
				return {tag = tag, value = u32(number)}, true
			},
		)
		slice.sort_by(font_face.features[:], proc(a, b: Font_Feature) -> bool {
			return font_tag_less(a.tag, b.tag)
		})
	}
	if palette != nil {
		font_face.palette = parse_font_palette(palette, warnings, allocator)
	}
	if overrides != nil {
		font_face.palette_overrides = parse_font_palette_overrides(overrides, warnings, allocator)
	}

	if unicode_range := borrowed_member(font_file, "unicode-range"); unicode_range != nil {
		clear(&font_face.ranges)
		if ranges, ok := unicode_range.(serde_json.Array); ok {
			for range in ranges {
				range_string := serde_json.value_as_str(range) or_continue
				if len(range_string) <= 2 {
					continue
				}
				// Skips the `U+` prefix's bytes; the range is ASCII if it's
				// valid.
				range_string = range_string[2:]
				pos := strings.index_byte(range_string, '-')
				if pos < 0 {
					continue
				}
				start, end := range_string[:pos], range_string[pos + 1:]
				if start == "" || end == "" {
					continue
				}
				// Each end is a whole hex number.
				first, first_ok := u32_from_hex(start)
				last, last_ok := u32_from_hex(end)
				if first_ok && last_ok {
					append(&font_face.ranges, Font_Face_Range{first, last})
				} else {
					append(
						warnings,
						fmt.aprintf(
							"Invalid unicode-range in font-face: %s",
							support.string_from_utf8_lossy(transmute([]u8)range_string),
							allocator = allocator,
						),
					)
				}
			}
		}
	}

	return font_face
}

// Reads one of the font files of `parse_fallback_font_faces` and appends its
// face, from `allocator`, to `font_faces`; the error's text lives in temp
// memory.
@(private = "file")
parse_fallback_font_face :: proc(
	file: ^serde_json.Value,
	font_faces: ^Font_Faces,
	allocator: runtime.Allocator,
) -> (
	err: Error,
) {
	font_file, ok := &file.(serde_json.Object)
	if !ok {
		return error_invalid_argument("each fallback font face must be an object")
	}
	warnings := make([dynamic]string, allocator)
	defer strings_destroy(&warnings)
	font_face := parse_font_file("", font_file, false, &warnings, allocator)
	switch {
	case len(warnings) != 0:
		err = error_invalid_argument(warnings[0])
	case font_face.url == "":
		err = error_invalid_argument("each fallback font face must have a url")
	case len(font_face.ranges) == 0:
		err = error_invalid_argument("each fallback font face must cover a unicode-range")
	}
	if err != nil {
		font_face_destroy(&font_face, allocator)
		return err
	}
	append(font_faces, font_face)
	return nil
}

// Parses fallback font faces from `json`, an array of font files in the format
// of a font face in a style's `font-faces`, without a font name. It fails with
// `Error_Kind.Invalid_Argument` if `json` isn't such an array; the error's
// text lives in temp memory. Returns memory from `allocator`; free each face
// with `font_face_destroy`, then the array.
parse_fallback_font_faces :: proc(
	json_: string,
	allocator := context.allocator,
) -> (
	font_faces: Font_Faces,
	err: Error,
) {
	document: serde_json.Document
	defer serde_json.document_destroy(&document)
	if error := serde_json.document_parse(&document, json_, allocator); error != nil {
		return nil, serde_json_error(error)
	}
	files, ok := &document.root.(serde_json.Array)
	if !ok {
		return nil, error_invalid_argument("fallback font faces must be an array")
	}

	faces := make(Font_Faces, allocator)
	for &file in files {
		if file_err := parse_fallback_font_face(&file, &faces, allocator); file_err != nil {
			font_faces_destroy(&faces, allocator)
			return nil, file_err
		}
	}
	return faces, nil
}

// Reads the style's `font-faces`: each member is a font's name with a URL or an
// array of font files, whose experimental options are read with `experimental`.
// Returns memory from `allocator`.
@(private = "file")
parse_font_faces :: proc(faces: ^serde_json.Object, experimental: bool, allocator := context.allocator) -> Font_Faces {
	font_faces := make(Font_Faces, allocator)
	it := members(faces)
	for face_name, face_value in members_next(&it) {
		if files, ok := &face_value.(serde_json.Array); ok {
			// If the face is an array, we assume it is a list of font file
			// objects.
			for &file in files {
				font_file := (&file.(serde_json.Object)) or_continue
				warnings := make([dynamic]string, allocator)
				defer strings_destroy(&warnings)
				font_face := parse_font_file(face_name, font_file, experimental, &warnings, allocator)
				for warning in warnings {
					support.log_event(
						.Warn,
						LOG_TARGET_PARSE_STYLE,
						"Font-face definition is invalid",
						{"warning", warning},
					)
				}

				if font_face.name != "" && font_face.url != "" && len(font_face.ranges) != 0 {
					append(&font_faces, font_face)
				} else {
					support.log_event(
						.Warn,
						LOG_TARGET_PARSE_STYLE,
						"Invalid font-face definition",
						{"font_face", support.Str(face_name)},
					)
					font_face_destroy(&font_face, allocator)
				}
			}
		} else if url, is_string := json_as_str(face_value); is_string {
			font_face := Font_Face {
				name   = strings.clone(face_name, allocator),
				url    = strings.clone(url, allocator),
				ranges = make([dynamic]Font_Face_Range, allocator),
			}
			append(&font_face.ranges, ALL_CODE_POINTS)
			append(&font_faces, font_face)
		} else {
			support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "font-face must be a URL or an array")
		}
	}
	return font_faces
}

// The range of a font face without a `unicode-range`: every code point.
@(private = "file")
ALL_CODE_POINTS :: Font_Face_Range{0, 0x0010_FFFF}
