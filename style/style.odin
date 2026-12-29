package mln_style

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// The camera that a style's root properties set: `center`, `centerAltitude`,
// `zoom`, `bearing`, `pitch` and `roll`. A parsed style sets every member,
// to the style spec's default where the document leaves it out; an empty
// style sets none.
Style_Camera :: struct {
	center:          Maybe(Lat_Lng),
	// In meters above sea level.
	center_altitude: Maybe(f64),
	zoom:            Maybe(f64),
	// In degrees.
	bearing:         Maybe(f64),
	// In degrees.
	pitch:           Maybe(f64),
	// In degrees.
	roll:            Maybe(f64),
}

// Why a style failed to load; nil is no error.
//
// The text of a new error lives in temp memory: a keeper clones the error with
// `style_load_error_clone`, and frees the clone with
// `style_load_error_destroy`.
Style_Load_Error :: union {
	Style_Load_Error_Parse,
	Style_Load_Error_Load,
}

// The style document isn't a valid style.
Style_Load_Error_Parse :: distinct string

// The style's request failed, such as with a 404 or a missing file.
Style_Load_Error_Load :: distinct string

// What failed, for people. Borrowed: valid while `self` lives.
@(require_results)
style_load_error_message :: proc(self: Style_Load_Error) -> string {
	switch text in self {
	case Style_Load_Error_Parse:
		return string(text)
	case Style_Load_Error_Load:
		return string(text)
	}
	return ""
}

style_load_error_format :: proc(b: ^strings.Builder, err: Style_Load_Error) {
	strings.write_string(b, style_load_error_message(err))
}

// A copy of `err` whose message is in `allocator` (nil stays nil). Returns
// memory from `allocator`; free it with `style_load_error_destroy`.
@(require_results)
style_load_error_clone :: proc(err: Style_Load_Error, allocator := context.allocator) -> Style_Load_Error {
	switch text in err {
	case Style_Load_Error_Parse:
		return Style_Load_Error_Parse(strings.clone(string(text), allocator))
	case Style_Load_Error_Load:
		return Style_Load_Error_Load(strings.clone(string(text), allocator))
	}
	return {}
}

// Frees the message of an error `style_load_error_clone` made in `allocator`.
style_load_error_destroy :: proc(err: ^Style_Load_Error, allocator := context.allocator) {
	delete(style_load_error_message(err^), allocator)
	err^ = nil
}

@(require_results)
style_load_error_equal :: proc(a, b: Style_Load_Error) -> bool {
	return a == b
}

// The images of a style, sorted by id. Each element is Strong.
@(private)
Image_List :: [dynamic]^Style_Image

// A style version's images. The last `support.arc_release` releases each image.
Shared_Image_List :: struct {
	using arc:  support.Arc,
	image_list: Image_List, // Owned.
}

// A version of a map's style: what a style document describes, after the
// edits made since.
//
// A style is a value. `style_apply` makes an `Edit`; nothing else changes
// it. Its parts (layers, sources, images, light, sky, terrain, projection,
// global state, extension members and the document's own members) sit
// behind their own refcounts, so a clone (`style_clone`) is cheap and an
// edit copies only the part it changes. Two versions whose part pointers are
// the same have the same part, which `style_is_same_version` and
// `style_diff_between` read.
//
// Crosses threads: the map and a renderer on another thread share versions.
// Free one with `style_destroy`, which releases each part.
Style :: struct {
	registry:                 ^Style_Registry, // Strong.
	// The document, for the root properties that edits don't change.
	json:                     ^support.Shared_String, // Strong.
	name:                     ^support.Shared_String, // Strong.
	default_camera:           Style_Camera,
	layers:                   ^Layer_List, // Strong.
	// The sources, in the order they were added.
	sources:                  ^Source_List, // Strong.
	images:                   ^Shared_Image_List, // Strong.
	light:                    ^Light, // Strong.
	sky:                      ^Sky, // Strong; may be nil.
	terrain:                  ^Terrain, // Strong; may be nil.
	projection:               ^Projection, // Strong.
	// The root's extension members.
	members:                  ^Members, // Strong.
	transition:               Property_Transition,
	host_transition_settings: Host_Transition_Settings,
	// What the `global-state` expressions read.
	global_state:             ^Shared_Global_State_Map, // Strong.
	// The defaults that the document's root `state` gives.
	global_state_defaults:    ^Shared_Global_State_Map, // Strong.
	sprites:                  ^support.Shared_Slice(Sprite), // Strong.
	glyph_url:                ^support.Shared_String, // Strong.
	// The document's `font-faces`, if it has them.
	font_faces:               ^Shared_Font_Faces, // Strong; may be nil.
	// The allocator of the parts an edit makes.
	allocator:                runtime.Allocator,
}

// A style version that a map shares with its renderer. Make one with
// `shared_style_create`; the last `support.arc_release` destroys the style.
// Crosses threads.
Shared_Style :: struct {
	using arc: support.Arc,
	style:     Style, // Owned.
}

// One strong reference, in memory from `allocator`. Takes ownership of `style`.
@(require_results)
shared_style_create :: proc(style: Style, allocator := context.allocator) -> ^Shared_Style {
	return support.arc_create(Shared_Style{style = style}, proc(self: ^Shared_Style) {
			style_destroy(&self.style)
		}, allocator)
}

// The copy that `support.arc_make_unique` makes: a new strong reference to a
// clone of `src`'s style, in memory from `src`'s allocator.
@(require_results)
shared_style_clone :: proc(src: ^Shared_Style) -> ^Shared_Style {
	return shared_style_create(style_clone(&src.style), src.arc.allocator)
}

// Releases the reference `part` holds, and puts `value` in its place, whose
// reference it takes over. Either may be nil.
@(private = "file")
set_part :: proc(part: ^^$T, value: ^T) {
	old := part^
	part^ = value
	support.arc_release(old)
}

// The destroys of a version's parts, which `support.arc_release` calls with the
// last reference, and the copies that `support.arc_make_unique` makes of the
// parts that an edit changes in place: new blocks, with what they own, from the
// allocator of the part's own block.

@(private = "file")
style_layers_copy :: proc(src: ^Layer_List) -> ^Layer_List {
	allocator := src.arc.allocator
	return support.arc_create(layer_list_clone(src, allocator), layer_list_destroy, allocator)
}

@(private = "file")
style_sources_copy :: proc(src: ^Source_List) -> ^Source_List {
	allocator := src.arc.allocator
	return support.arc_create(source_list_clone(src, allocator), source_list_destroy, allocator)
}

@(private = "file")
style_images_destroy :: proc(images: ^Shared_Image_List) {
	for image in images.image_list {
		support.arc_release(image)
	}
	delete(images.image_list)
}

@(private = "file")
style_images_copy :: proc(src: ^Shared_Image_List) -> ^Shared_Image_List {
	allocator := src.arc.allocator
	return support.arc_create(
		Shared_Image_List{image_list = image_list_clone(src.image_list[:], allocator)},
		style_images_destroy,
		allocator,
	)
}

@(private = "file")
style_projection_copy :: proc(src: ^Projection) -> ^Projection {
	allocator := src.arc.allocator
	return support.arc_create(projection_clone(src, allocator), projection_destroy, allocator)
}

@(private = "file")
style_members_copy :: proc(src: ^Members) -> ^Members {
	allocator := src.arc.allocator
	return support.arc_create(members_clone(src, allocator), members_destroy, allocator)
}

@(private = "file")
style_global_state_copy :: proc(src: ^Shared_Global_State_Map) -> ^Shared_Global_State_Map {
	allocator := src.arc.allocator
	copied := sorted_map_clone(&src.global_state_map, value_object_clone_key, value_object_clone_value, allocator)
	return support.arc_create(
		Shared_Global_State_Map{global_state_map = copied},
		shared_global_state_map_destroy,
		allocator,
	)
}

// The `destroy_item` of a style's sprites. A sprite's strings come from the
// allocator of the sprites' block, which `context.allocator` is when it runs.
@(private = "file")
style_sprite_destroy :: proc(sprite: ^Sprite) {
	sprite_destroy(sprite)
}

// A new array, from `allocator`, of new strong references to `images`.
@(private = "file", require_results)
image_list_clone :: proc(images: []^Style_Image, allocator := context.allocator) -> Image_List {
	copied := make(Image_List, 0, len(images), allocator)
	for image in images {
		append(&copied, support.arc_clone(image))
	}
	return copied
}

// The place of the first of `images`, which are sorted by id, whose id is not
// less than `id`.
@(private = "file", require_results)
image_partition_point :: proc(images: []^Style_Image, id: string) -> int {
	low, high := 0, len(images)
	for low < high {
		middle := low + (high - low) / 2
		if images[middle].id < id {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low
}

// A version that shares every part with `self` (a new strong reference to
// each). Free it with `style_destroy`.
@(require_results)
style_clone :: proc(self: ^Style) -> Style {
	return Style {
		registry = support.arc_clone(self.registry),
		json = support.arc_clone(self.json),
		name = support.arc_clone(self.name),
		default_camera = self.default_camera,
		layers = support.arc_clone(self.layers),
		sources = support.arc_clone(self.sources),
		images = support.arc_clone(self.images),
		light = support.arc_clone(self.light),
		sky = support.arc_clone(self.sky),
		terrain = support.arc_clone(self.terrain),
		projection = support.arc_clone(self.projection),
		members = support.arc_clone(self.members),
		transition = self.transition,
		host_transition_settings = self.host_transition_settings,
		global_state = support.arc_clone(self.global_state),
		global_state_defaults = support.arc_clone(self.global_state_defaults),
		sprites = support.arc_clone(self.sprites),
		glyph_url = support.arc_clone(self.glyph_url),
		font_faces = support.arc_clone(self.font_faces),
		allocator = self.allocator,
	}
}

style_destroy :: proc(self: ^Style) {
	support.arc_release(self.registry)
	support.arc_release(self.json)
	support.arc_release(self.name)
	support.arc_release(self.layers)
	support.arc_release(self.sources)
	support.arc_release(self.images)
	support.arc_release(self.light)
	support.arc_release(self.sky)
	support.arc_release(self.terrain)
	support.arc_release(self.projection)
	support.arc_release(self.members)
	support.arc_release(self.global_state)
	support.arc_release(self.global_state_defaults)
	support.arc_release(self.sprites)
	support.arc_release(self.glyph_url)
	support.arc_release(self.font_faces)
	self^ = {}
}

// Writes `Style { name: .., layers: .., sources: .., .. }`.
style_debug_format :: proc(b: ^strings.Builder, self: ^Style) {
	strings.write_string(b, "Style { name: ")
	support.write_rust_debug_str(b, support.shared_string_text(self.name))
	strings.write_string(b, ", layers: ")
	layer_list_debug_format(b, self.layers)
	strings.write_string(b, ", sources: ")
	source_list_debug_format(b, self.sources)
	strings.write_string(b, ", .. }")
}

// An empty style whose JSON, layers and filters parse against `registry`.
// Takes ownership of `registry` (a strong reference). Returns memory from
// `allocator`; free it with `style_destroy`.
@(require_results)
style_make :: proc(registry: ^Style_Registry, allocator := context.allocator) -> Style {
	return Style {
		registry = registry,
		json = support.shared_string_create("", allocator),
		name = support.shared_string_create("", allocator),
		layers = support.arc_create(Layer_List{}, layer_list_destroy, allocator),
		sources = support.arc_create(Source_List{}, source_list_destroy, allocator),
		images = support.arc_create(
			Shared_Image_List{image_list = make(Image_List, allocator)},
			style_images_destroy,
			allocator,
		),
		light = support.arc_create(Light{}, light_destroy, allocator),
		projection = support.arc_create(Projection{}, projection_destroy, allocator),
		members = support.arc_create(Members{}, members_destroy, allocator),
		host_transition_settings = HOST_TRANSITION_SETTINGS_DEFAULT,
		global_state = support.arc_create(
			Shared_Global_State_Map{global_state_map = value_object_make(allocator)},
			shared_global_state_map_destroy,
			allocator,
		),
		global_state_defaults = support.arc_create(
			Shared_Global_State_Map{global_state_map = value_object_make(allocator)},
			shared_global_state_map_destroy,
			allocator,
		),
		sprites = support.shared_slice_create([]Sprite{}, style_sprite_destroy, allocator),
		glyph_url = support.shared_string_create("", allocator),
		allocator = allocator,
	}
}

// The style that the style document `json` describes, parsed against
// `registry`. Fails with why `json` isn't a style. Returns memory from
// `allocator`; free it with `style_destroy`.
style_from_json :: proc(
	registry: ^Style_Registry,
	json_: string,
	allocator := context.allocator,
) -> (
	style: Style,
	err: Error,
) {
	context.allocator = allocator
	parser := parser_make(registry)
	defer parser_destroy(&parser)
	parser_parse(&parser, json_) or_return

	style = style_make(support.arc_clone(registry))
	set_part(&style.json, support.shared_string_create(json_))
	style.transition = parser.transition
	set_part(
		&style.global_state_defaults,
		support.arc_create(
			Shared_Global_State_Map{global_state_map = parser.global_state_defaults},
			shared_global_state_map_destroy,
		),
	)
	parser.global_state_defaults = value_object_make()
	set_part(&style.global_state, support.arc_clone(style.global_state_defaults))

	sources: Source_List
	parsed_sources := parser.sources
	parser.sources = make([dynamic]Source)
	defer delete(parsed_sources)
	for &source in parsed_sources {
		// A parsed style cannot contain duplicate source ids (they are
		// object keys).
		if source_list_get(&sources, source_id(&source)) != nil {
			support.log_event(
				.Error,
				LOG_TARGET_PARSE_STYLE,
				"Source already exists",
				{"source_id", source_id(&source)},
			)
			source_destroy(&source)
			continue
		}
		source_list_set(&sources, source)
	}
	set_part(&style.sources, support.arc_create(sources, source_list_destroy))

	// The parser drops duplicate layer ids, so the layers go in at once
	// without `Edit_Add_Layer`'s lookup. A layer incompatible with its source
	// is logged and skipped.
	layers: Layer_List
	parsed_layers := parser.layers
	parser.layers = make([dynamic]Layer)
	defer delete(parsed_layers)
	kept := make([dynamic]Layer, 0, len(parsed_layers))
	defer delete(kept)
	for &layer in parsed_layers {
		if error := check_layer_source(style.sources, &layer); error != nil {
			support.log_event(.Error, LOG_TARGET_PARSE_STYLE, "Layer is invalid", {"error", error.message})
			layer_destroy(&layer)
			continue
		}
		layer_reevaluate_visibility(&layer, &style.global_state.global_state_map)
		append(&kept, layer)
	}
	layer_list_extend(&layers, kept[:])
	set_part(&style.layers, support.arc_create(layers, layer_list_destroy))

	set_part(&style.name, support.shared_string_create(parser.name))
	style.default_camera = Style_Camera {
		center          = parser.lat_lng,
		center_altitude = parser.center_altitude,
		zoom            = parser.zoom,
		bearing         = parser.bearing,
		pitch           = parser.pitch,
		roll            = parser.roll,
	}

	set_part(&style.light, support.arc_create(parser.light, light_destroy))
	parser.light = {}
	if sky, ok := parser.sky.?; ok {
		parser.sky = nil
		set_part(&style.sky, support.arc_create(sky, sky_destroy))
	}
	if terrain, ok := parser.terrain.?; ok {
		parser.terrain = nil
		if error := check_terrain(style.sources, &terrain); error != nil {
			support.log_event(.Error, LOG_TARGET_PARSE_STYLE, "Terrain is invalid", {"error", error.message})
			terrain_destroy(&terrain)
		} else {
			set_part(&style.terrain, support.arc_create(terrain, terrain_destroy))
		}
	}
	set_part(&style.projection, support.arc_create(parser.projection, projection_destroy))
	parser.projection = {}
	style_capture_projection_global_state(&style, nil)
	set_part(&style.members, support.arc_create(parser.members, members_destroy))
	parser.members = {}

	set_part(&style.sprites, support.shared_slice_from_dynamic(parser.sprites, style_sprite_destroy))
	parser.sprites = make([dynamic]Sprite)
	set_part(&style.glyph_url, support.shared_string_create(parser.glyph_url))
	style.font_faces = parser.font_faces
	parser.font_faces = nil
	return style, nil
}

// The style document, without the edits made since it parsed. Borrowed:
// valid while `self` lives.
@(require_results)
style_json :: proc(self: ^Style) -> string {
	return support.shared_string_text(self.json)
}

// The document's sprites. Borrowed: valid while `self` lives.
@(require_results)
style_sprites :: proc(self: ^Style) -> []Sprite {
	return support.shared_slice_items(self.sprites)
}

// Borrowed: valid while `self` lives.
@(require_results)
style_name :: proc(self: ^Style) -> string {
	return support.shared_string_text(self.name)
}

// Borrowed: valid while `self` lives.
@(require_results)
style_glyph_url :: proc(self: ^Style) -> string {
	return support.shared_string_text(self.glyph_url)
}

// How lng/lat maps to the world square that the style is drawn in: the
// mapping of the registered projection that its projection names, if
// the registry has it, else Mercator's.
@(require_results)
style_world :: proc(self: ^Style) -> World_Mapping {
	return style_registry_world(self.registry, self.projection)
}

// The image `id`, or nil. Borrowed: valid while `self` lives.
@(require_results)
style_image :: proc(self: ^Style, id: string) -> ^Style_Image {
	for image in self.images.image_list {
		if image.id == id {
			return image
		}
	}
	return nil
}

// The source `id`, or nil. Borrowed: valid while `self` lives.
@(require_results)
style_source :: proc(self: ^Style, id: string) -> ^Source {
	return source_list_get(self.sources, id)
}

// The layers, bottom first: iterate with `style_layers_next`. Borrows the
// style, which must not change meanwhile.
@(require_results)
style_layers :: proc(self: ^Style) -> Layer_List_Iter {
	return layer_list_iter(self.layers)
}

// The next layer, bottom first. Borrowed: valid while the style lives.
style_layers_next :: proc(it: ^Layer_List_Iter) -> (layer: ^Layer, ok: bool) {
	return layer_list_iter_next(it)
}

// The place of the layer `id` in drawing order, bottom first.
@(require_results)
style_layer_index :: proc(self: ^Style, layer_id: string) -> (index: int, ok: bool) {
	return layer_list_index_of(self.layers, layer_id)
}

// The layer `layer_id`, or nil. Borrowed: valid while `self` lives.
@(require_results)
style_layer :: proc(self: ^Style, layer_id: string) -> ^Layer {
	return layer_list_get(self.layers, layer_id)
}

// Makes `edit`. Fails with `Error_Kind.Not_Found` for a layer the style
// lacks, with `.Already_Exists` for a layer id it has, and with
// `.Invalid_Argument` for a value that doesn't fit, and leaves the style as
// it was when it fails. An edit that changes nothing leaves every part's
// pointer as it was.
//
// Takes ownership of `edit`, whose memory comes from the style's
// allocator: the style keeps what it takes and frees the rest, on every
// path.
style_apply :: proc(self: ^Style, edit: Edit) -> (err: Error) {
	context.allocator = self.allocator
	edit := edit
	defer edit_destroy(&edit)
	switch &e in edit {
	case Edit_Add_Layer:
		layer_bind_registry(&e.layer, self.registry) or_return
		check_layer_source(self.sources, &e.layer) or_return
		if layer_list_get(self.layers, layer_id(&e.layer)) != nil {
			return error_already_existsf("Layer %s already exists", layer_id(&e.layer))
		}
		// The global state is not available while the layer itself is parsed.
		layer_reevaluate_visibility(&e.layer, &self.global_state.global_state_map)
		layer := e.layer
		e.layer = {}
		_, inserted := layer_list_insert_before(
			support.arc_make_unique(&self.layers, style_layers_copy),
			layer,
			e.before,
		)
		assert(inserted)
	case Edit_Remove_Layer:
		id := string(e)
		if layer_list_get(self.layers, id) == nil {
			return layer_not_found(id)
		}
		removed, _ := layer_list_remove(support.arc_make_unique(&self.layers, style_layers_copy), id)
		layer_destroy(&removed)
	case Edit_Move_Layer:
		if layer_list_get(self.layers, e.id) == nil {
			return layer_not_found(e.id)
		}
		if before, ok := e.before.?; ok && before == e.id {
			return nil
		}
		layer_list_move_before(support.arc_make_unique(&self.layers, style_layers_copy), e.id, e.before)
	case Layer:
		layer_bind_registry(&e, self.registry) or_return
		check_layer_source(self.sources, &e) or_return
		index, exists := layer_list_index_of(self.layers, layer_id(&e))
		if !exists {
			return layer_not_found(layer_id(&e))
		}
		style_put_layer(self, index, &e)
	case Edit_Set_Layer_Property:
		index, layer := style_layer_copy(self, e.layer) or_return
		defer layer_destroy(&layer)
		style_set_layer_property(self.registry, &layer, e.name, &e.value) or_return
		check_layer_source(self.sources, &layer) or_return
		style_put_layer(self, index, &layer)
	case Edit_Set_Layer_Filter:
		index, layer := style_layer_copy(self, e.layer) or_return
		defer layer_destroy(&layer)
		layer_set_filter(&layer, &e.filter)
		style_put_layer(self, index, &layer)
	case Edit_Set_Layer_Zoom_Range:
		index, layer := style_layer_copy(self, e.layer) or_return
		defer layer_destroy(&layer)
		layer_set_min_zoom(&layer, e.min)
		layer_set_max_zoom(&layer, e.max)
		style_put_layer(self, index, &layer)
	case Edit_Set_Layer_Visibility:
		index, layer := style_layer_copy(self, e.layer) or_return
		defer layer_destroy(&layer)
		layer_set_visibility(&layer, e.visibility)
		style_put_layer(self, index, &layer)
	case Light:
		set_part(&self.light, support.arc_create(e, light_destroy))
		e = {}
	case Edit_Set_Sky:
		part: ^Sky
		if sky, ok := e.sky.?; ok {
			part = support.arc_create(sky, sky_destroy)
			e.sky = nil
		}
		set_part(&self.sky, part)
	case Edit_Set_Terrain:
		terrain, ok := &e.terrain.?
		if ok {
			check_terrain(self.sources, terrain) or_return
		}
		has_terrain := self.terrain != nil
		if has_terrain != ok || (ok && !terrain_equal(self.terrain, terrain)) {
			part: ^Terrain
			if ok {
				part = support.arc_create(terrain^, terrain_destroy)
				e.terrain = nil
			}
			set_part(&self.terrain, part)
		}
	case Projection:
		set_part(&self.projection, support.arc_create(e, projection_destroy))
		e = {}
		style_capture_projection_global_state(self, nil)
	case Edit_Set_Member:
		convertible := convertible_from_t(&e.value)
		value, value_err := style_registry_member_value(self.registry, .Root, e.name, &convertible)
		if error, failed := value_err.?; failed {
			return error_invalid_argument(error.message)
		}
		current := members_json(self.members, e.name)
		member, has_member := &value.?
		if (current != nil) != has_member || (has_member && !feature_value_equal(current, &member.json)) {
			members_set(support.arc_make_unique(&self.members, style_members_copy), e.name, value)
		} else if has_member {
			feature_value_destroy(&member.json)
			if parsed, ok := member.parsed.?; ok {
				support.arc_release(parsed.erased)
			}
		}
	case Property_Transition:
		self.transition = e
	case Host_Transition_Settings:
		self.host_transition_settings = e
	case Edit_Set_Global_State:
		style_set_global_state(self, e.name, &e.value)
	case Global_State_Map:
		set_part(
			&self.global_state_defaults,
			support.arc_create(Shared_Global_State_Map{global_state_map = e}, shared_global_state_map_destroy),
		)
		e = {}
		set_part(&self.global_state, support.arc_clone(self.global_state_defaults))
		style_reevaluate_layer_visibilities(self)
		style_capture_projection_global_state(self, nil)
	case ^Style_Image:
		image := e
		e = nil
		images := &support.arc_make_unique(&self.images, style_images_copy).image_list
		index := image_partition_point(images[:], image.id)
		if index < len(images) && images[index].id == image.id {
			set_part(&images[index], image)
		} else {
			inject_at(images, index, image)
		}
	case Edit_Remove_Image:
		index := -1
		for image, i in self.images.image_list {
			if image.id == string(e) {
				index = i
				break
			}
		}
		if index < 0 {
			support.log_event(
				.Warn,
				LOG_TARGET_GENERAL,
				"Image is not present in style, cannot remove",
				{"image_id", string(e)},
			)
			return nil
		}
		images := &support.arc_make_unique(&self.images, style_images_copy).image_list
		image := images[index]
		ordered_remove(images, index)
		support.arc_release(image)
	case [dynamic]^Style_Image:
		images := e
		e = nil
		style_add_images(self, images)
	case Edit_Add_Source:
		source := (^Source)(&e)
		if source_list_get(self.sources, source_id(source)) != nil {
			return error_already_existsf("source \"%s\" already exists", source_id(source))
		}
		it := layer_list_iter(self.layers)
		for layer in layer_list_iter_next(&it) {
			if layer_source_id(layer) == source_id(source) {
				check_source_feeds(source, layer) or_return
			}
		}
		added := source^
		source^ = {}
		source_list_set(support.arc_make_unique(&self.sources, style_sources_copy), added)
	case Edit_Remove_Source:
		id := string(e)
		if source_list_get(self.sources, id) == nil {
			return source_not_found(id)
		}
		if removed, ok := source_list_remove(support.arc_make_unique(&self.sources, style_sources_copy), id); ok {
			source_destroy(&removed)
		}
	case Edit_Set_Source_Description:
		source := source_list_get(self.sources, e.id)
		if source == nil {
			return nil
		}
		if source.instance != e.instance || erased_source_load(source.data) != e.load {
			return nil
		}
		described := source_with_description(source, e.description)
		e.description = nil
		source_list_set(support.arc_make_unique(&self.sources, style_sources_copy), described)
	case Edit_Set_Source_Common:
		source := source_list_get(self.sources, e.id)
		if source == nil {
			return source_not_found(e.id)
		}
		if !source_common_equal(source.common, e.common) {
			changed := source_with_common(source, e.common)
			source_list_set(support.arc_make_unique(&self.sources, style_sources_copy), changed)
		}
	case Edit_Update_Source:
		source := source_list_get(self.sources, e.id)
		if source == nil {
			return source_not_found(e.id)
		}
		instance := source.instance
		call := Source_Update_Call {
			source = source,
		}
		support.task_run(&e.update, &call)
		if call.err != nil {
			return call.err
		}
		if updated, ok := &call.updated.?; ok {
			assert(source_id(updated) == e.id && updated.instance == instance, "an update keeps its source")
			source_list_set(support.arc_make_unique(&self.sources, style_sources_copy), updated^)
		}
	}
	return nil
}

// Whether `other` is the same version as `self`: every part is the same
// pointer, and the transitions are equal. O(1): it walks nothing.
@(require_results)
style_is_same_version :: proc(self: ^Style, other: ^Style) -> bool {
	return(
		self.layers == other.layers &&
		self.sources == other.sources &&
		self.images == other.images &&
		self.light == other.light &&
		self.sky == other.sky &&
		self.terrain == other.terrain &&
		self.projection == other.projection &&
		self.members == other.members &&
		self.transition == other.transition &&
		self.host_transition_settings == other.host_transition_settings &&
		self.global_state == other.global_state &&
		self.registry == other.registry &&
		self.json == other.json &&
		self.name == other.name &&
		self.default_camera == other.default_camera &&
		self.sprites == other.sprites &&
		self.glyph_url == other.glyph_url &&
		self.font_faces == other.font_faces &&
		self.global_state_defaults == other.global_state_defaults \
	)
}

// A copy of the layer `id`, to change and give to `style_put_layer`, and its
// place in drawing order. The caller frees the copy with `layer_destroy`.
@(private = "file", require_results)
style_layer_copy :: proc(self: ^Style, id: string) -> (index: int, copy: Layer, err: Error) {
	place, layer, ok := layer_list_get_full(self.layers, id)
	if !ok {
		return 0, {}, layer_not_found(id)
	}
	return place, layer_clone(layer), nil
}

// Puts `changed` in the place of the layer at `index`, whose id it has, with
// its visibility re-evaluated, unless it has that layer's style data. Takes
// ownership of the layer that it puts, and leaves `changed` zero then.
@(private = "file")
style_put_layer :: proc(self: ^Style, index: int, changed: ^Layer) {
	if self.layers.layers[index].style == changed.style {
		return
	}
	layer_reevaluate_visibility(changed, &self.global_state.global_state_map)
	replacement := changed^
	changed^ = {}
	layer_list_replace(support.arc_make_unique(&self.layers, style_layers_copy), index, replacement)
}

// Sets a global state property. A null value resets the property to the
// default that the style's root `state` gives (or null).
@(private = "file")
style_set_global_state :: proc(self: ^Style, property: string, value: ^Feature_Value) {
	new_value := value
	if _, is_null := value.(Feature_Value_Null); is_null {
		if default, ok := sorted_map_get(&self.global_state_defaults.global_state_map, property); ok {
			new_value = default
		}
	}
	if current, ok := sorted_map_get(&self.global_state.global_state_map, property);
	   ok && state_values_equal(current, new_value) {
		return
	}
	state := &support.arc_make_unique(&self.global_state, style_global_state_copy).global_state_map
	old, replaced := sorted_map_insert(
		state,
		strings.clone(property, state.allocator),
		feature_value_clone(new_value, state.allocator),
	)
	if replaced {
		feature_value_destroy(&old, state.allocator)
	}
	style_reevaluate_layer_visibilities(self)
	style_capture_projection_global_state(self, property)
}

// Gives the projection the current global state if it reads the property
// `changed` (any property when nil), as a new part so the map shares it
// with the transform again.
@(private = "file")
style_capture_projection_global_state :: proc(self: ^Style, changed: Maybe(string)) {
	if projection_reads_global_state(self.projection, changed) {
		projection_capture_global_state(
			support.arc_make_unique(&self.projection, style_projection_copy),
			self.global_state,
		)
	}
}

// Re-evaluates the visibility expressions of all layers against the
// current global state.
@(private = "file")
style_reevaluate_layer_visibilities :: proc(self: ^Style) {
	// A layer's place, and its changed copy (Owned).
	Changed :: struct {
		index: int,
		layer: Layer,
	}
	changed := make([dynamic]Changed, context.temp_allocator)
	for &layer, index in self.layers.layers[:] {
		reevaluated := layer_clone(&layer)
		layer_reevaluate_visibility(&reevaluated, &self.global_state.global_state_map)
		if layer.style != reevaluated.style {
			append(&changed, Changed{index, reevaluated})
		} else {
			layer_destroy(&reevaluated)
		}
	}
	if len(changed) == 0 {
		return
	}
	layers := support.arc_make_unique(&self.layers, style_layers_copy)
	for change in changed {
		layer_list_replace(layers, change.index, change.layer)
	}
}

// Adds a sprite's images, each replacing the image with its id. Takes
// ownership of `images` and its strong references.
@(private = "file")
style_add_images :: proc(self: ^Style, images: [dynamic]^Style_Image) {
	new_images := image_list_clone(self.images.image_list[:], self.allocator)
	remaining := make([dynamic]^Style_Image, context.temp_allocator)
	for image in images {
		first := image_partition_point(new_images[:], image.id)
		if first < len(new_images) && image.id == new_images[first].id {
			set_part(&new_images[first], image)
		} else {
			append(&remaining, image)
		}
	}
	delete(images)
	append(&new_images, ..remaining[:])
	sort_by(new_images[:], proc(a, b: ^^Style_Image) -> slice.Ordering {
		return slice.cmp(a^.id, b^.id)
	})
	set_part(
		&self.images,
		support.arc_create(Shared_Image_List{image_list = new_images}, style_images_destroy, self.allocator),
	)
}

// The error of a source the style lacks; its text lives in temp memory.
@(private = "file")
source_not_found :: proc(id: string) -> Error {
	return error_not_foundf("source \"%s\" does not exist", id)
}

// Sets the property `name` of `layer` to the style JSON `value`: a layer
// type's property or transition, `filter`, `minzoom`, `maxzoom`, `source`
// or `source-layer`, where null resets the ones with a default, or an
// extension member, which null unsets. A name of an extension's
// (`<namespace>:<name>`) is the layer type's property if it has one of the
// name, and else a member.
@(private = "file")
style_set_layer_property :: proc(
	registry: ^Style_Registry,
	layer: ^Layer,
	name: string,
	value: ^serde_json.Value,
) -> (
	err: Error,
) {
	type_info := layer_info(layer)
	id := strings.clone(layer_id(layer), context.temp_allocator)
	convertible := convertible_from_t(value)
	if is_extension_member(name) {
		if error, known := layer_set_type_property(layer, name, &convertible, nil); known {
			if set_err, failed := error.?; failed {
				return error_invalid_argumentf("property \"%s\" of layer \"%s\": %s", name, id, set_err.message)
			}
			return nil
		}
		// The member's JSON comes from the allocator of the style data that
		// keeps it.
		member, member_err := style_registry_member_value(
			registry,
			.Layer,
			name,
			&convertible,
			layer.style.owner.allocator,
		)
		if error, failed := member_err.?; failed {
			return error_invalid_argumentf("layer \"%s\": %s", id, error.message)
		}
		layer_set_member(layer, name, member)
		return nil
	}
	if (name == "source" || name == "source-layer") && type_info.source == .None {
		// A layer that takes no source would ignore the value.
		return error_invalid_argumentf("%s layer \"%s\" does not take a %s", type_info.name, id, name)
	}
	switch {
	case name == "filter" && serde_json.value_is_null(value^):
		filter: Filter
		layer_set_filter(layer, &filter)
	case name == "minzoom" && serde_json.value_is_null(value^):
		layer_set_min_zoom(layer, math.inf_f64(-1))
	case name == "maxzoom" && serde_json.value_is_null(value^):
		layer_set_max_zoom(layer, math.inf_f64(1))
	case:
		if error, failed := layer_set_property(layer, name, &convertible, nil).?; failed {
			return error_invalid_argumentf("property \"%s\" of layer \"%s\": %s", name, id, error.message)
		}
	}
	return nil
}

// The error of a layer the style lacks; its text lives in temp memory.
@(private = "file")
layer_not_found :: proc(id: string) -> Error {
	return error_not_foundf("layer \"%s\" does not exist", id)
}

// Fails when `layer`'s source is in `sources` and doesn't feed layers of
// the layer's type.
@(private = "file")
check_layer_source :: proc(sources: ^Source_List, layer: ^Layer) -> (err: Error) {
	source := source_list_get(sources, layer_source_id(layer))
	if source == nil {
		return nil
	}
	return check_source_feeds(source, layer)
}

// Fails when `layer` takes a source and `source` doesn't feed layers of its
// type.
@(private = "file")
check_source_feeds :: proc(source: ^Source, layer: ^Layer) -> (err: Error) {
	kind := layer_info(layer).source
	if kind != .None && kind != .Any && source_info(source).layer_kind != kind {
		return error_invalid_argumentf(
			"Layer '%s' is not compatible with source '%s'",
			layer_id(layer),
			source_id(source),
		)
	}
	return nil
}

// Fails when `terrain`'s exaggeration isn't a finite number of at least 0, or
// its source is in `sources` and isn't a `raster-dem` source. A source the
// style lacks passes: the terrain waits for a source with that id.
@(private = "file")
check_terrain :: proc(sources: ^Source_List, terrain: ^Terrain) -> (err: Error) {
	if !support.is_finite(terrain.exaggeration) || terrain.exaggeration < 0.0 {
		return error_invalid_argument("Terrain exaggeration must be a finite number of at least 0")
	}
	if source := source_list_get(sources, terrain.source);
	   source != nil && source_info(source).layer_kind != .Raster_Dem {
		return error_invalid_argumentf("Terrain source '%s' is not a raster-dem source", terrain.source)
	}
	return nil
}

// Equality on state values that, unlike the exact-type variant equality,
// treats numerically equal numbers of different arithmetic types as equal
// (e.g. a style default parsed as an integer vs. a runtime-set double).
@(private = "file")
state_values_equal :: proc(a, b: ^Feature_Value) -> bool {
	to_double :: proc(v: ^Feature_Value) -> (double: f64, ok: bool) {
		#partial switch x in v {
		case u64:
			return f64(x), true
		case i64:
			return f64(x), true
		case f64:
			return x, true
		}
		return
	}
	if x, ok := to_double(a); ok {
		y := to_double(b) or_return
		return x == y
	}
	#partial switch &x in a {
	case [dynamic]Feature_Value:
		if y, ok := &b.([dynamic]Feature_Value); ok {
			if len(x) != len(y) {
				return false
			}
			for &element, i in x {
				state_values_equal(&element, &y[i]) or_return
			}
			return true
		}
	case Value_Object:
		if y, ok := &b.(Value_Object); ok {
			if sorted_map_len(&x) != sorted_map_len(y) {
				return false
			}
			it := sorted_map_iter(&x)
			for key, value in sorted_map_iter_next(&it) {
				other := sorted_map_get(y, key) or_return
				state_values_equal(value, other) or_return
			}
			return true
		}
	}
	return feature_value_equal(a, b)
}
