package mln_examples_common

// Global developer tool overlays (`Tile borders`, `Tile colors` and
// `Label boxes`) layered on top of whichever style is currently loaded.

import "core:fmt"
import "core:strings"
import mln_engine "mln:engine"
import mln_debug_overlays "mln:plugins/debug_overlays"
import mln_style "mln:style"
import serde_json "mln:third_party/serde_json"

@(private = "file")
TOOL_COLLISION_BOXES_ID :: "app-tool-collision-boxes"
@(private = "file")
TOOL_TILE_BOUNDARIES_PREFIX :: "app-tool-tile-boundaries-"
@(private = "file")
TOOL_TILE_TINT_SOURCE :: "app-tool-tile-tint-source"
@(private = "file")
TOOL_TILE_TINT_LAYER :: "app-tool-tile-tint-layer"

@(private)
tool_state_ui :: proc(self: ^Tool_State, ui: ^Ui) {
	if cx := ui_switch(ui, "label-boxes", "Label boxes", &self.label_boxes); cx != nil {
		apply_tool_overlays(cx.map_, self^)
	}
	if cx := ui_switch(ui, "inspect", "Inspect", &self.inspect); cx != nil && !self.inspect {
		scene_set_popup(cx, nil)
	}
}

// Returns whether `layer_id` belongs to a synthetic debug overlay added by
// `apply_tool_overlays`, so generic feature inspection skips it.
@(private, require_results)
is_tool_overlay_layer :: proc(layer_id: string) -> bool {
	return(
		layer_id == TOOL_COLLISION_BOXES_ID ||
		layer_id == TOOL_TILE_TINT_LAYER ||
		strings.has_prefix(layer_id, TOOL_TILE_BOUNDARIES_PREFIX) \
	)
}

// Applies the developer tool overlays (`org.maplibre.mlnrs.plugin.tile-boundaries`, a
// faint `org.maplibre.mlnrs.plugin.tile-debug-color` tint, and
// `org.maplibre.mlnrs.plugin.collision-boxes`) on top of the loaded style.
apply_tool_overlays :: proc(map_: ^mln_engine.Map, tools: Tool_State) {
	if !map_.loader.document_loaded {
		return
	}
	style := &map_.style.style
	// What the two edits below read, in temp memory: they change the style that
	// lent the ids.
	overlays := Overlays {
		tools = tools,
	}
	existing := make([dynamic]string, context.temp_allocator)
	layers := mln_style.style_layers(style)
	for layer in mln_style.style_layers_next(&layers) {
		if id := mln_style.layer_id(layer); is_tool_overlay_layer(id) {
			append(&existing, strings.clone(id, context.temp_allocator))
		}
	}
	overlays.existing_layers = existing[:]
	overlays.has_tint_source = mln_style.style_source(style, TOOL_TILE_TINT_SOURCE) != nil
	if tools.tile_borders {
		sources := make([dynamic]string, context.temp_allocator)
		it := mln_style.source_list_iter(style.sources)
		for source in mln_style.source_list_iter_next(&it) {
			id := mln_style.source_id(source)
			if mln_style.source_info(source).name != "raster-dem" &&
			   id != TERRAIN_SOURCE &&
			   id != TOOL_TILE_TINT_SOURCE {
				append(&sources, strings.clone(id, context.temp_allocator))
			}
		}
		overlays.sources = sources[:]
	}
	if edit, err := mln_engine.map_edit_loaded_style(map_); err == nil {
		remove_overlays(edit.style, &overlays)
	}
	if tools.tile_colors {
		_ = mln_engine.map_add_source_json(map_, TOOL_TILE_TINT_SOURCE, world_json())
	}
	if edit, err := mln_engine.map_edit_loaded_style(map_); err == nil {
		add_overlays(edit.style, &overlays)
	}
}

// The captures of `apply_tool_overlays`'s two edits.
@(private = "file")
Overlays :: struct {
	tools:           Tool_State,
	existing_layers: []string, // Borrowed.
	has_tint_source: bool,
	sources:         []string, // Borrowed.
}

// Removes what an earlier `apply_tool_overlays` added.
@(private = "file")
remove_overlays :: proc(style: ^mln_style.Style, overlays: ^Overlays) {
	for id in overlays.existing_layers {
		_ = mln_style.style_apply(style, mln_style.Edit_Remove_Layer(strings.clone(id, style.allocator)))
	}
	if overlays.has_tint_source {
		id := strings.clone(TOOL_TILE_TINT_SOURCE, style.allocator)
		_ = mln_style.style_apply(style, mln_style.Edit_Remove_Source(id))
	}
}

// Adds the layers of the overlays that are on.
@(private = "file")
add_overlays :: proc(style: ^mln_style.Style, overlays: ^Overlays) {
	if overlays.tools.tile_colors {
		_ = mln_style.style_add_layer_json(style, tint_json(), nil)
	}
	if overlays.tools.tile_borders {
		for source_id, index in overlays.sources {
			_ = mln_style.style_add_layer_json(style, tile_boundaries_json(source_id, index), nil)
		}
	}
	if overlays.tools.label_boxes {
		_ = mln_style.style_add_layer_json(style, collision_boxes_json(), nil)
	}
}

// The GeoJSON source of the tint: the whole world. In temp memory, as the
// layers below are.
@(private = "file")
world_json :: proc() -> string {
	context.allocator = context.temp_allocator
	ring := serde_json.json_array(
		serde_json.json_array(-179.9, -85.0),
		serde_json.json_array(179.9, -85.0),
		serde_json.json_array(179.9, 85.0),
		serde_json.json_array(-179.9, 85.0),
		serde_json.json_array(-179.9, -85.0),
	)
	geometry := serde_json.json_object({"type", "Polygon"}, {"coordinates", serde_json.json_array(ring)})
	feature := serde_json.json_object(
		{"type", "Feature"},
		{"geometry", geometry},
		{"properties", serde_json.json_object()},
	)
	return serde_json.to_string(serde_json.json_object({"type", "geojson"}, {"data", feature}))
}

@(private = "file")
tint_json :: proc() -> string {
	context.allocator = context.temp_allocator
	color := serde_json.json_array(mln_debug_overlays.TILE_DEBUG_COLOR_EXPRESSION, 0.14)
	return serde_json.to_string(
		serde_json.json_object(
			{"id", TOOL_TILE_TINT_LAYER},
			{"type", "fill"},
			{"source", TOOL_TILE_TINT_SOURCE},
			{"paint", serde_json.json_object({"fill-color", color})},
		),
	)
}

@(private = "file")
tile_boundaries_json :: proc(source_id: string, index: int) -> string {
	context.allocator = context.temp_allocator
	paint := serde_json.json_object({"tile-boundaries-color", "#0F5C99"}, {"tile-boundaries-width", 1.25})
	return serde_json.to_string(
		serde_json.json_object(
			{"id", fmt.tprintf("%s%d", TOOL_TILE_BOUNDARIES_PREFIX, index)},
			{"type", mln_debug_overlays.TILE_BOUNDARIES_LAYER_TYPE},
			{"source", source_id},
			{"paint", paint},
		),
	)
}

@(private = "file")
collision_boxes_json :: proc() -> string {
	context.allocator = context.temp_allocator
	return serde_json.to_string(
		serde_json.json_object(
			{"id", TOOL_COLLISION_BOXES_ID},
			{"type", mln_debug_overlays.COLLISION_BOXES_LAYER_TYPE},
		),
	)
}
