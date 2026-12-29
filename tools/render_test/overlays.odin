package mln_tools_render_test

// The debug overlays a test asks for, `debug`'s tile boundaries and
// `collisionDebug`'s collision boxes, as layers of
// `mln:plugins/debug_overlays` on top of its style.

import "core:strings"

import mln_debug_overlays "mln:plugins/debug_overlays"
import serde_json "mln:third_party/serde_json"

// Adds to `style`'s layers, on top of them, a layer that draws the boundaries of
// the tiles of one of its sources where `tile_boundaries` (`tile_source`), and
// one that draws the collision boxes of its labels and icons where
// `collision_boxes`. `style`'s tree came from `allocator`, as what this puts in
// it does.
@(private)
add :: proc(style: ^serde_json.Value, tile_boundaries, collision_boxes: bool, allocator := context.allocator) {
	source := tile_source(style, context.temp_allocator) if tile_boundaries else nil
	member := serde_json.value_member(style, "layers")
	if member == nil {
		return
	}
	layers, has_layers := &member.(serde_json.Array)
	if !has_layers {
		return
	}
	if id, ok := source.?; ok {
		append(
			layers,
			serde_json.json_object(
				{"id", "-mln-rs-tile-boundaries"},
				{"type", mln_debug_overlays.TILE_BOUNDARIES_LAYER_TYPE},
				{"source", id},
				allocator = allocator,
			),
		)
	}
	if collision_boxes {
		append(
			layers,
			serde_json.json_object(
				{"id", "-mln-rs-collision-boxes"},
				{"type", mln_debug_overlays.COLLISION_BOXES_LAYER_TYPE},
				allocator = allocator,
			),
		)
	}
}

// The source whose tiles show the most detail among those `style`'s shown layers
// draw: the vector source of the highest `maxzoom`, or without one, the source
// of any type of the highest. The first of the style's layers to draw it wins a
// tie. Returns a copy of its id from `allocator`; free it with `delete`.
@(private, require_results)
tile_source :: proc(style: ^serde_json.Value, allocator := context.allocator) -> Maybe(string) {
	Best :: struct {
		vector:   bool,
		max_zoom: f64,
		id:       string,
	}
	sources, has_sources := serde_json.value_index(style^, "sources").(serde_json.Object)
	if !has_sources {
		return nil
	}
	layers, has_layers := serde_json.value_index(style^, "layers").(serde_json.Array)
	if !has_layers {
		return nil
	}
	best: Maybe(Best)
	for layer in layers {
		visibility := serde_json.value_index(serde_json.value_index(layer, "layout"), "visibility")
		if text, ok := serde_json.value_as_str(visibility); ok && text == "none" {
			continue
		}
		id := serde_json.value_as_str(serde_json.value_index(layer, "source")) or_continue
		source := serde_json.object_get(sources, id) or_continue
		type, _ := serde_json.value_as_str(serde_json.value_index(source, "type"))
		vector := type == "vector"
		max_zoom := serde_json.value_as_f64(serde_json.value_index(source, "maxzoom")) or_else 22.0
		b, ok := best.?
		if !ok || (vector && !b.vector) || (vector == b.vector && max_zoom > b.max_zoom) {
			best = Best{vector, max_zoom, id}
		}
	}
	b, ok := best.?
	if !ok {
		return nil
	}
	return strings.clone(b.id, allocator)
}
