package mln_examples_common

// Showcase: "Street names" (`mln:plugins/regex`).
//
// Real OpenFreeMap (OpenStreetMap) street labels rewritten live with
// `org.maplibre.mlnrs.plugin.regex-replace` and highlighted with `org.maplibre.mlnrs.plugin.regex-match`
// anywhere on Earth.

import "base:runtime"
import "core:fmt"
import "core:strings"
import mln_regex "mln:plugins/regex"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
HIGHLIGHT_LAYER :: "sn-match-lines"
@(private = "file")
LABEL_LAYER :: "sn-street-labels"

// Make it with `street_names_make`; free it with `street_names_destroy`.
@(private)
Street_Names :: struct {
	demo:      Demo,
	naming:    string, // A constant.
	query:     string, // Owned.
	allocator: runtime.Allocator,
}

@(private)
street_names_destroy :: proc(self: ^Street_Names) {
	delete(self.query, self.allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `street_names_destroy`.
@(private, require_results)
street_names_make :: proc(allocator := context.allocator) -> Street_Names {
	return {naming = "short", query = strings.clone("Avenue|Boulevard", allocator), allocator = allocator}
}

@(private)
STREET_NAMES_INFO :: Demo_Info {
	id          = "street-names",
	title       = "Street names",
	icon        = "search",
	description = "Abbreviate real street labels or highlight by search.",
	base        = Base_Standalone{},
}

@(private, require_results)
street_names_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(street_names_make(allocator), &street_names_vtable, allocator)
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
street_names_active_pattern :: proc(self: ^Street_Names, allocator := context.allocator) -> string {
	trimmed := support.trim(self.query)
	if trimmed == "" {
		return strings.clone("^$", allocator)
	}
	return strings.concatenate({"(?i)", trimmed}, allocator)
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
street_names_label_expr :: proc(self: ^Street_Names, allocator := context.allocator) -> serde_json.Value {
	array :: serde_json.json_array
	REPLACE :: mln_regex.REGEX_REPLACE_EXPRESSION
	context.allocator = allocator
	base := array("coalesce", array("get", "name"), "")
	if self.naming == "short" {
		return array(
			REPLACE,
			array(
				REPLACE,
				array(
					REPLACE,
					array(REPLACE, array(REPLACE, base, "\\bStreet$", "St"), "\\bAvenue$", "Ave"),
					"\\bBoulevard$",
					"Blvd",
				),
				"\\bRoad$",
				"Rd",
			),
			"\\bDrive$",
			"Dr",
		)
	}
	return base
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
street_names_match_expr :: proc(self: ^Street_Names, allocator := context.allocator) -> serde_json.Value {
	array :: serde_json.json_array
	context.allocator = allocator
	return array(
		mln_regex.REGEX_MATCH_EXPRESSION,
		array("coalesce", array("get", "name"), ""),
		street_names_active_pattern(self, context.temp_allocator),
	)
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
street_names_line_color_expr :: proc(self: ^Street_Names, allocator := context.allocator) -> serde_json.Value {
	context.allocator = allocator
	return serde_json.json_array("case", street_names_match_expr(self), "#0F5C99", "rgba(100, 116, 139, 0.0)")
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
street_names_line_width_expr :: proc(self: ^Street_Names, allocator := context.allocator) -> serde_json.Value {
	context.allocator = allocator
	return serde_json.json_array("case", street_names_match_expr(self), 5.5, 0.0)
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
street_names_text_color_expr :: proc(self: ^Street_Names, allocator := context.allocator) -> serde_json.Value {
	context.allocator = allocator
	return serde_json.json_array("case", street_names_match_expr(self), "#0F5C99", "#526071")
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
street_names_text_size_expr :: proc(self: ^Street_Names, allocator := context.allocator) -> serde_json.Value {
	context.allocator = allocator
	return serde_json.json_array("case", street_names_match_expr(self), 13.0, 11.0)
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
street_names_build_style_json :: proc(self: ^Street_Names, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes

	style := object(
		{"version", u64(8)},
		{"name", "OpenFreeMap · Streets"},
		{"glyphs", "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf"},
		{
			"sources",
			object({"openmaptiles", object({"type", "vector"}, {"url", "https://tiles.openfreemap.org/planet"})}),
		},
		{
			"layers",
			array(
				object({"id", "bg"}, {"type", "background"}, {"paint", object({"background-color", "#f4f5f7"})}),
				object(
					{"id", "parks"},
					{"type", "fill"},
					{"source", "openmaptiles"},
					{"source-layer", "park"},
					{"paint", object({"fill-color", "#e2efe0"})},
				),
				object(
					{"id", "water"},
					{"type", "fill"},
					{"source", "openmaptiles"},
					{"source-layer", "water"},
					{"paint", object({"fill-color", "#cfe2f3"})},
				),
				object(
					{"id", "buildings"},
					{"type", "fill"},
					{"source", "openmaptiles"},
					{"source-layer", "building"},
					{"paint", object({"fill-color", "#e7ebf0"})},
				),
				object(
					{"id", "roads-base"},
					{"type", "line"},
					{"source", "openmaptiles"},
					{"source-layer", "transportation"},
					{"layout", object({"line-cap", "round"}, {"line-join", "round"})},
					{
						"paint",
						object(
							{"line-color", "#ffffff"},
							{
								"line-width",
								array("interpolate", array("linear"), array("zoom"), u64(12), 1.5, u64(16), 7.5),
							},
						),
					},
				),
				object(
					{"id", HIGHLIGHT_LAYER},
					{"type", "line"},
					{"source", "openmaptiles"},
					{"source-layer", "transportation_name"},
					{"layout", object({"line-cap", "round"}, {"line-join", "round"})},
					{
						"paint",
						object(
							{"line-color", street_names_line_color_expr(self)},
							{"line-width", street_names_line_width_expr(self)},
							{"line-opacity", 0.72},
						),
					},
				),
				object(
					{"id", LABEL_LAYER},
					{"type", "symbol"},
					{"source", "openmaptiles"},
					{"source-layer", "transportation_name"},
					{
						"layout",
						object(
							{"symbol-placement", "line"},
							{"text-field", street_names_label_expr(self)},
							{"text-font", array("Noto Sans Bold")},
							{"text-size", street_names_text_size_expr(self)},
							{"text-max-angle", u64(30)},
						),
					},
					{
						"paint",
						object(
							{"text-color", street_names_text_color_expr(self)},
							{"text-halo-color", "#ffffff"},
							{"text-halo-width", 2.0},
						),
					},
				),
			),
		},
	)
	return serde_json.to_string(style, allocator)
}

@(private = "file")
street_names_update_styles :: proc(self: ^Street_Names, cx: ^Scene) {
	temp := context.temp_allocator
	text :: serde_json.to_string
	scene_set_layer_property(cx, HIGHLIGHT_LAYER, "line-color", text(street_names_line_color_expr(self, temp), temp))
	scene_set_layer_property(cx, HIGHLIGHT_LAYER, "line-width", text(street_names_line_width_expr(self, temp), temp))
	scene_set_layer_property(cx, LABEL_LAYER, "text-field", text(street_names_label_expr(self, temp), temp))
	scene_set_layer_property(cx, LABEL_LAYER, "text-color", text(street_names_text_color_expr(self, temp), temp))
	scene_set_layer_property(cx, LABEL_LAYER, "text-size", text(street_names_text_size_expr(self, temp), temp))
}

@(private = "file", rodata)
street_names_vtable := Demo_VTable {
	ui = street_names_ui,
	open = street_names_open,
	destroy = proc(self: ^Demo) {street_names_destroy(container_of(self, Street_Names, "demo"))},
}

@(private = "file")
street_names_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, Street_Names, "demo")
	stat := "Live OpenFreeMap street labels · Type to highlight"
	if query := support.trim(self.query); query != "" {
		stat = fmt.tprintf("Live OpenFreeMap streets · matching \"%s\"", query)
	}
	if cx := ui_choice(ui, "naming", "Label style", &self.naming, {{"full", "Market Street"}, {"short", "Market St"}});
	   cx != nil {
		street_names_update_styles(self, cx)
	}
	if query, cx := ui_search(ui, "query", "Find streets", self.query, "e.g. Avenue|Boulevard or ^M"); cx != nil {
		delete(self.query, self.allocator)
		self.query = strings.clone(query, self.allocator)
		street_names_update_styles(self, cx)
	}
	ui_stat(ui, "status", stat)
}

@(private = "file")
street_names_open :: proc(self: ^Demo, cx: ^Scene) {
	self := container_of(self, Street_Names, "demo")
	scene_load_json(cx, street_names_build_style_json(self, context.temp_allocator), false)
	scene_top_down(cx, 37.7885, -122.4085, 14.5)
}
