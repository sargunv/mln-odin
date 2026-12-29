package mln_examples_common

// Runtime style edits shared by the desktop and web examples: adding 3D terrain
// from `examples/styles.json` and overriding the style's projection.

import "base:runtime"
import "core:fmt"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// The ID of the source that `add_terrain` adds.
TERRAIN_SOURCE :: "terrain"

// The ID of the hillshade layer that `add_terrain` adds.
@(private = "file")
TERRAIN_HILLSHADE :: "terrain-hillshade"

// 3D terrain that the example apps add to a style that has none, from a
// catalog entry's `terrain`: a `raster-dem` source, the style's `terrain` on
// it, and optionally a hillshade of it and a sky for a style that has none.
//
// Its strings and its hillshade's come from its `allocator`. Free it with
// `terrain_destroy`.
Terrain :: struct {
	// The `raster-dem` source's JSON.
	source:       string, // Owned.
	exaggeration: f64,
	hillshade:    Maybe(Hillshade), // Owned.
	// The style's `sky` where it has none, as JSON.
	sky:          Maybe(string), // Owned.
	allocator:    runtime.Allocator,
}

// Returns memory from `allocator`; free it with `terrain_destroy`.
@(require_results)
terrain_clone :: proc(self: ^Terrain, allocator := context.allocator) -> Terrain {
	result := Terrain {
		source       = strings.clone(self.source, allocator),
		exaggeration = self.exaggeration,
		allocator    = allocator,
	}
	if hillshade, ok := &self.hillshade.?; ok {
		result.hillshade = hillshade_clone(hillshade, allocator)
	}
	if sky, ok := self.sky.?; ok {
		result.sky = strings.clone(sky, allocator)
	}
	return result
}

terrain_destroy :: proc(self: ^Terrain) {
	delete(self.source, self.allocator)
	if hillshade, ok := &self.hillshade.?; ok {
		hillshade_destroy(hillshade, self.allocator)
	}
	if sky, ok := self.sky.?; ok {
		delete(sky, self.allocator)
	}
	self^ = {}
}

@(require_results)
terrain_equal :: proc(a, b: ^Terrain) -> bool {
	if a.source != b.source || a.exaggeration != b.exaggeration {
		return false
	}
	hillshade_a, has_a := &a.hillshade.?
	hillshade_b, has_b := &b.hillshade.?
	if has_a != has_b || has_a && !hillshade_equal(hillshade_a, hillshade_b) {
		return false
	}
	return a.sky == b.sky
}

// A hillshade layer of a `Terrain`'s source.
//
// It holds no allocator: `hillshade_clone` and `hillshade_destroy` take that of
// its strings.
Hillshade :: struct {
	// The layer's paint, as JSON.
	paint:  string, // Owned.
	// The layer that the hillshade goes under, if the style has it, such as
	// the first that stands on the ground; else it goes on top.
	before: Maybe(string), // Owned.
}

// Returns memory from `allocator`; free it with `hillshade_destroy`.
@(require_results)
hillshade_clone :: proc(self: ^Hillshade, allocator := context.allocator) -> Hillshade {
	result := Hillshade {
		paint = strings.clone(self.paint, allocator),
	}
	if before, ok := self.before.?; ok {
		result.before = strings.clone(before, allocator)
	}
	return result
}

// Frees the strings, which came from `allocator`.
hillshade_destroy :: proc(self: ^Hillshade, allocator := context.allocator) {
	delete(self.paint, allocator)
	if before, ok := self.before.?; ok {
		delete(before, allocator)
	}
	self^ = {}
}

@(require_results)
hillshade_equal :: proc(a, b: ^Hillshade) -> bool {
	return a.paint == b.paint && a.before == b.before
}

// The member `key` of an object, or null. Of members named twice it gives the
// first, where `serde_json.object_get` gives the last. Borrows `value`.
@(private = "file", require_results)
first_member :: proc(value: serde_json.Value, key: string) -> serde_json.Value {
	object, _ := value.(serde_json.Object)
	for member in object {
		if member.key == key {
			return member.value
		}
	}
	return nil
}

// Parses a catalog entry's `terrain` JSON object. Returns memory from
// `allocator`; free it with `terrain_destroy`. The error's text lives in temp
// memory; nil is success.
terrain_parse :: proc(json_: string, allocator := context.allocator) -> (terrain: Terrain, err: Maybe(string)) {
	document: serde_json.Document
	defer serde_json.document_destroy(&document)
	if parse_err := serde_json.document_parse(&document, json_, allocator); parse_err != nil {
		return {}, strings.concatenate({"terrain: ", serde_json.error_text(parse_err)}, context.temp_allocator)
	}
	value := document.root
	source := first_member(value, "source")
	if !serde_json.value_is_object(source) {
		return {}, "terrain: no source"
	}
	result := Terrain {
		allocator = allocator,
	}
	if hillshade := first_member(value, "hillshade"); !serde_json.value_is_null(hillshade) {
		paint := first_member(hillshade, "paint")
		if !serde_json.value_is_object(paint) {
			paint = serde_json.Object{}
		}
		before: Maybe(string)
		if member := first_member(hillshade, "before"); !serde_json.value_is_null(member) {
			id, ok := serde_json.value_as_str(member)
			if !ok {
				return {}, "terrain: hillshade.before must be a string"
			}
			before = strings.clone(id, allocator)
		}
		result.hillshade = Hillshade {
			paint  = serde_json.to_string(paint, allocator),
			before = before,
		}
	}
	sky := first_member(value, "sky")
	result.source = serde_json.to_string(source, allocator)
	exaggeration, ok := serde_json.value_as_f64(first_member(value, "exaggeration"))
	if !ok {
		terrain_destroy(&result)
		return {}, "terrain: no exaggeration"
	}
	result.exaggeration = exaggeration
	if serde_json.value_is_object(sky) {
		result.sky = serde_json.to_string(sky, allocator)
	}
	return result, nil
}

// Adds `terrain` to the style that `map_` loaded, unless it has the source
// already: the source, the style's `terrain` on it, the hillshade, if any,
// and the sky, if any and the style has none. Fails while no style is loaded.
add_terrain :: proc(map_: ^mln_engine.Map, terrain: ^Terrain) -> (err: mln_style.Error) {
	if mln_engine.map_source(map_, TERRAIN_SOURCE) != nil {
		return nil
	}
	mln_engine.map_add_source_json(map_, TERRAIN_SOURCE, terrain.source) or_return
	edit := mln_engine.map_edit_loaded_style(map_) or_return
	style := edit.style
	if hillshade, ok := &terrain.hillshade.?; ok {
		layer := fmt.tprintf(
			`{{"id":"%s","type":"hillshade","source":"%s","paint":%s}}`,
			TERRAIN_HILLSHADE,
			TERRAIN_SOURCE,
			hillshade.paint,
		)
		before := hillshade.before
		if id, named := before.?; named && mln_style.style_layer(style, id) == nil {
			before = nil
		}
		mln_style.style_add_layer_json(style, layer, before) or_return
	}
	root := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&root, `{{"source":"%s","exaggeration":`, TERRAIN_SOURCE)
	support.write_rust_display_f64(&root, terrain.exaggeration)
	strings.write_string(&root, "}")
	mln_style.style_set_root_property_json(style, "terrain", strings.to_string(root)) or_return
	if sky, ok := terrain.sky.?; ok && style.sky == nil {
		return mln_style.style_set_root_property_json(style, "sky", sky)
	}
	return nil
}

// Sets the style's `projection` to `projection`, or for nil back to the
// style document's own. A style whose own projection isn't geographic
// (`style_projection_is_geographic`) keeps it. Does nothing while no style
// is loaded. Fails for a type other than `mercator`, `vertical-perspective`,
// and `globe`.
set_projection :: proc(map_: ^mln_engine.Map, projection: Maybe(string)) -> (err: mln_style.Error) {
	if !map_.loader.document_loaded {
		return nil
	}
	json_: string // In temp memory.
	if kind, ok := projection.?; ok && style_projection_is_geographic(map_) {
		switch kind {
		case "mercator", "vertical-perspective", "globe":
			json_ = fmt.tprintf(`{{"type":"%s"}}`, kind)
		case:
			message := strings.builder_make(context.temp_allocator)
			strings.write_string(&message, "no projection type ")
			support.write_rust_debug_str(&message, kind)
			return mln_style.error_invalid_argument(strings.to_string(message))
		}
	} else {
		document: serde_json.Document
		defer serde_json.document_destroy(&document)
		text := mln_style.style_json(&map_.style.style)
		if serde_json.document_parse(&document, text) == nil {
			json_ = serde_json.to_string(first_member(document.root, "projection"), context.temp_allocator)
		} else {
			json_ = "null"
		}
	}
	edit := mln_engine.map_edit_loaded_style(map_) or_return
	return mln_style.style_set_root_property_json(edit.style, "projection", json_)
}

// Whether the style's projection puts its features at places on the Earth,
// which Mercator and the globe (`set_projection`) can draw too. A
// projection with a plane that isn't geographic, such as
// `org.maplibre.mlnrs.plugin.planar`, gives its features stand-in longitudes and
// latitudes that are no places on the Earth. `set_projection` keeps such a
// projection, so this answers for the style document's own projection too.
@(require_results)
style_projection_is_geographic :: proc(map_: ^mln_engine.Map) -> bool {
	style := &map_.style.style
	name, plain := mln_style.projection_plain_name(style.projection)
	if !plain {
		return true
	}
	projection := mln_style.style_registry_projection(style.registry, name)
	if projection == nil {
		return true
	}
	world := mln_style.map_projection_world(projection) // Borrowed: valid while `style` lives.
	return mln_style.world_mapping_is_geographic(&world)
}
