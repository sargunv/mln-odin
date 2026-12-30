package mln_examples_common

// Showcase: "Highway shields" on OpenStreetMap Americana.
//
// Fetches Americana's live style and replaces its `styleimagemissing` route
// shields (`highway-shield`) and POI/airport icons (`poi`, `airport_label`,
// `airport_ref_label`) with one OpenType COLR/GSUB/GPOS color font
// (`americana-shields.woff2`).

import "base:runtime"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import serde_json "mln:third_party/serde_json"

@(private)
FONT_NAME :: "Americana-Shields"
@(private = "file")
FONT_ASSET :: "highway-shields/americana-shields.woff2"
@(private = "file")
SHIELD_LAYER :: "highway-shield"
@(private = "file")
FIELD_SEP :: "\ue001"
@(private = "file")
ROUTE_SEP :: "\ue000"

@(private = "file")
Region :: enum {
	Washington_Dc,
	Los_Angeles,
	Toronto,
	Brussels,
	Tokyo,
}

@(private = "file", rodata)
region_items := [Region]Place_Item {
	.Washington_Dc = {"dc", "Washington, D.C.", "Interstates, US Highways & MD/VA routes"},
	.Los_Angeles   = {"la", "Los Angeles", "California spades, 3-digit Interstates & US-101"},
	.Toronto       = {"toronto", "Toronto", "Ontario King's Highways, QEW & ETR 407"},
	.Brussels      = {"brussels", "Brussels", "European E-roads & Benelux motorways"},
	.Tokyo         = {"tokyo", "Tokyo", "Japanese Expressways, National & Shuto routes"},
}

@(private = "file", require_results)
region_camera :: proc(region: Region) -> mln_engine.Camera_Options {
	lat, lon, zoom: f64
	switch region {
	case .Washington_Dc:
		lat, lon, zoom = 38.905, -77.04, 10.6
	case .Los_Angeles:
		lat, lon, zoom = 34.04, -118.24, 10.5
	case .Toronto:
		lat, lon, zoom = 43.69, -79.42, 10.2
	case .Brussels:
		lat, lon, zoom = 50.85, 4.36, 9.2
	case .Tokyo:
		lat, lon, zoom = 35.68, 139.75, 10.5
	}
	camera := mln_engine.Camera_Options {
		zoom    = zoom,
		bearing = 0.0,
		pitch   = 0.0,
		roll    = 0.0,
	}
	if center, err := mln_style.lat_lng_make(lat, lon); err == nil {
		camera.center = center
	}
	return camera
}

@(private = "file")
SHIELD_SIZE :: f64(22.0)

// Free it with `highway_shields_destroy`.
@(private)
Highway_Shields :: struct {
	demo:       Demo,
	region:     Region,
	shields:    bool,
	zoom_scale: bool,
	request:    Maybe(u64),
	// Americana's style; nil while there is none.
	americana:  serde_json.Value, // Owned.
	allocator:  runtime.Allocator,
}

@(private)
highway_shields_destroy :: proc(self: ^Highway_Shields) {
	serde_json.value_destroy(&self.americana, self.allocator)
	self^ = {}
}

@(private)
HIGHWAY_SHIELDS_INFO :: Demo_Info {
	id          = "highway-shields",
	title       = "Highway shields",
	icon        = "shield",
	description = "Worldwide route shields and POI icons from one color font.",
	base        = Base_Standalone{},
}

@(private, require_results)
highway_shields_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(
		Highway_Shields{region = .Washington_Dc, shields = true, allocator = allocator},
		&highway_shields_vtable,
		allocator,
	)
}

@(private = "file", rodata)
highway_shields_vtable := Demo_VTable {
	ui = highway_shields_ui,
	open = highway_shields_open,
	on_fetch_result = highway_shields_on_fetch_result,
	destroy = proc(self: ^Demo) {highway_shields_destroy(container_of(self, Highway_Shields, "demo"))},
}

// The procs below edit a style whose JSON is in temp memory, and make its new
// values from `context.allocator`, which is that.

@(private = "file", require_results)
shield_text_size :: proc(zoom_scale: bool) -> serde_json.Value {
	array :: serde_json.json_array
	if zoom_scale {
		return array(
			"interpolate",
			array("linear"),
			array("zoom"),
			u64(6),
			u64(16),
			u64(10),
			u64(22),
			u64(14),
			u64(34),
		)
	}
	return SHIELD_SIZE
}

@(private = "file", require_results)
is_text :: proc(value: serde_json.Value, text: string) -> bool {
	s, ok := value.(string)
	return ok && s == text
}

// Mechanically unwraps Americana's `["image", ["concat", "shield", "\n", net, "\n", ref, ...]]`
// entries into plain text tokens separated by PUA delimiters so the color font's
// OpenType ligature and contextual lookups turn them into multi-color shields.
@(private = "file")
unwrap_shield_images :: proc(expr: ^serde_json.Value) {
	array, is_array := expr.(serde_json.Array)
	if !is_array {
		return
	}
	if len(array) == 2 && is_text(array[0], "image") {
		concat, is_concat := array[1].(serde_json.Array)
		if is_concat && len(concat) >= 6 && is_text(concat[0], "concat") && is_text(concat[1], "shield") {
			network, route_ref := concat[3], concat[5]
			expr^ = serde_json.json_array(
				"concat",
				"shield" + FIELD_SEP,
				network,
				FIELD_SEP,
				route_ref,
				FIELD_SEP + ROUTE_SEP,
			)
			return
		}
	}
	for &item in array {
		unwrap_shield_images(&item)
	}
}

// Replaces `\n` with `FIELD_SEP` inside every string literal of a POI `icon-image`
// expression so the shaper sees `poi\ue001sprite=...\ue001color=...` on one line.
@(private = "file")
rewrite_poi_newlines :: proc(expr: ^serde_json.Value) {
	#partial switch &value in expr {
	case string:
		value, _ = strings.replace_all(value, "\n", FIELD_SEP)
	case serde_json.Array:
		for &item in value {
			rewrite_poi_newlines(&item)
		}
	}
}

// Wraps a POI `text-field` expression with a leading color-font icon span,
// preserving top-level `["step", ["zoom"], ...]` branches as required by the
// style spec.
@(private = "file", require_results)
wrap_poi_text :: proc(icon_expr, orig_text: serde_json.Value, icon_scale: f64) -> serde_json.Value {
	array :: serde_json.json_array
	object :: serde_json.json_object
	step, is_array := orig_text.(serde_json.Array)
	if is_array && len(step) >= 3 && is_text(step[0], "step") {
		zoom, _ := step[1].(serde_json.Array)
		if len(zoom) == 1 && is_text(zoom[0], "zoom") {
			out := make(serde_json.Array, 0, len(step))
			append(&out, step[0], step[1], wrap_poi_text(icon_expr, step[2], icon_scale))
			for i := 3; i + 1 < len(step); i += 2 {
				append(&out, step[i], wrap_poi_text(icon_expr, step[i + 1], icon_scale))
			}
			return out
		}
	}
	token_expr := array("concat", icon_expr, FIELD_SEP)
	icon_format := object({"text-font", array("literal", array(FONT_NAME))}, {"font-scale", icon_scale})
	empty_icon :: "poi" + FIELD_SEP + "poi" + FIELD_SEP
	return array(
		"let",
		"poi_icon",
		token_expr,
		"poi_text",
		array("coalesce", orig_text, ""),
		array(
			"case",
			array("any", array("==", array("var", "poi_icon"), ""), array("==", array("var", "poi_icon"), empty_icon)),
			"",
			array("==", array("var", "poi_text"), ""),
			array("format", array("var", "poi_icon"), icon_format),
			array("format", array("var", "poi_icon"), icon_format, "\n", object(), array("var", "poi_text"), object()),
		),
	)
}

// Moves a POI or airport layer's dynamic `icon-image` into `text-field` as a
// formatted color-font span tinted by the layer's `text-color` (`0xFFFF`).
@(private = "file")
patch_poi_layer :: proc(layout: ^serde_json.Object, icon_scale: f64) {
	icon_expr, has_icon := serde_json.object_remove(layout, "icon-image")
	if !has_icon {
		return
	}
	serde_json.object_remove(layout, "icon-optional")
	serde_json.object_remove(layout, "text-variable-anchor")
	serde_json.object_remove(layout, "text-radial-offset")
	object_set(layout, "text-anchor", "center")
	object_set(layout, "text-justify", "center")
	rewrite_poi_newlines(&icon_expr)
	// The old one is freed when the new one replaces it.
	orig_text := serde_json.value_clone(serde_json.object_get(layout^, "text-field") or_else "")
	object_set(layout, "text-field", wrap_poi_text(icon_expr, orig_text, icon_scale))
}

// Americana as the demo shows it, in temp memory. Not ok when it isn't a style
// that the demo can edit.
@(private = "file", require_results)
highway_shields_patch_style :: proc(self: ^Highway_Shields, font_url: string) -> (style: serde_json.Value, ok: bool) {
	context.allocator = context.temp_allocator
	style = serde_json.value_clone(self.americana)
	if style == nil {
		return nil, false
	}
	if !self.shields {
		return style, true
	}
	root := (&style.(serde_json.Object)) or_return
	font_faces := serde_json.object_entry_or_insert(root, strings.clone("font-faces"), serde_json.object_make())
	object_set((&font_faces.(serde_json.Object)) or_return, FONT_NAME, font_url)

	layers_member := serde_json.object_member(root, "layers")
	if layers_member == nil {
		return nil, false
	}
	layers := (&layers_member.(serde_json.Array)) or_return
	for &layer in layers {
		id := serde_json.value_as_str(serde_json.value_index(layer, "id")) or_continue
		layout_member := serde_json.value_member(&layer, "layout")
		if layout_member == nil {
			continue
		}
		layout := (&layout_member.(serde_json.Object)) or_continue
		switch id {
		case SHIELD_LAYER:
			if text_field := serde_json.object_member(layout, "text-field"); text_field != nil {
				unwrap_shield_images(text_field)
			}
			object_set(layout, "text-font", serde_json.json_array(FONT_NAME))
			object_set(layout, "text-size", shield_text_size(self.zoom_scale))
			object_set(layout, "text-letter-spacing", u64(0))
		case "airport_ref_label":
			patch_poi_layer(layout, 1.8)
		case "airport_label":
			patch_poi_layer(layout, 1.7)
		case "poi":
			patch_poi_layer(layout, 1.6)
		}
	}
	return style, true
}

@(private = "file")
highway_shields_load :: proc(self: ^Highway_Shields, cx: ^Scene, move_camera: bool) {
	style, ok := highway_shields_patch_style(self, scene_asset_url(cx, FONT_ASSET))
	if !ok {
		serde_json.value_destroy(&self.americana, self.allocator)
		return
	}
	scene_load_json(cx, serde_json.to_string(style, context.temp_allocator), false)
	if move_camera {
		scene_camera(cx, {mode = .Jump, camera = region_camera(self.region)})
	}
}

@(private = "file")
highway_shields_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, Highway_Shields, "demo")
	if self.request != nil {
		ui_stat(ui, "status", "Loading Americana…")
		return
	}
	if self.americana == nil {
		ui_stat(ui, "status", "Could not load Americana. Reopen this scene to try again.")
		return
	}

	if cx := ui_switch(ui, "shields", "Color font symbols", &self.shields); cx != nil {
		highway_shields_load(self, cx, false)
	}
	if self.shields {
		if cx := ui_switch(ui, "zoom-scale", "Zoom-scaled shields", &self.zoom_scale); cx != nil {
			context.allocator = context.temp_allocator
			size := serde_json.to_string(shield_text_size(self.zoom_scale))
			scene_set_layer_property(cx, SHIELD_LAYER, "text-size", size)
		}
	}
	items: [len(Region)]Place_Item
	for item, region in region_items {
		items[region] = item
	}
	if key, cx := ui_places(ui, "region", "Regions", items[:], region_items[self.region].id); cx != nil {
		for item, region in region_items {
			if item.id == key {
				self.region = region
			}
		}
		scene_camera(cx, {mode = .Jump, camera = region_camera(self.region)})
	}
}

@(private = "file")
highway_shields_open :: proc(self: ^Demo, cx: ^Scene) {
	self := container_of(self, Highway_Shields, "demo")
	entry := style_for("americana", context.temp_allocator)
	if url, ok := entry.source.(Style_Source_Url); ok {
		self.request = scene_fetch_json(cx, string(url))
	}
}

@(private = "file")
highway_shields_on_fetch_result :: proc(
	self: ^Demo,
	request_id: u64,
	body: string,
	err: Maybe(string),
	cx: ^Scene,
) -> bool {
	self := container_of(self, Highway_Shields, "demo")
	if self.request != request_id {
		return false
	}
	self.request = nil
	serde_json.value_destroy(&self.americana, self.allocator)
	if err == nil {
		americana, parse_err := serde_json.from_str(body, self.allocator)
		if parse_err == nil {
			self.americana = americana
		}
	}
	highway_shields_load(self, cx, true)
	return true
}
