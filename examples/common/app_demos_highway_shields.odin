package mln_examples_common

// Showcase: "Highway shields" on OpenStreetMap Americana.
//
// Fetches Americana's live style and resolves its `styleimagemissing` route
// shields (`highway-shield`) and POI/airport icons (`poi`, `airport_label`,
// `airport_ref_label`) through a built-in `font` sprite collection, whose images
// come from one OpenType COLR/GSUB/GPOS color font (`americana-shields.woff2`).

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
// The id of the collection of `font` sprites, and what its images' names start with.
@(private)
SPRITE_COLLECTION :: "shields"
@(private = "file")
SPRITE_PREFIX :: SPRITE_COLLECTION + ":"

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

// Free it with `highway_shields_destroy`.
@(private)
Highway_Shields :: struct {
	demo:      Demo,
	region:    Region,
	shields:   bool,
	request:   Maybe(u64),
	// Americana's style; nil while there is none.
	americana: serde_json.Value, // Owned.
	allocator: runtime.Allocator,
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
is_text :: proc(value: serde_json.Value, text: string) -> bool {
	s, ok := value.(string)
	return ok && s == text
}

// Rewrites Americana's `["image", ["concat", "shield", "\n", net, "\n", ref, ...]]`
// entries in place, so that each image comes from the font's sprites, as
// `shields:shield|<net>|<ref>|`.
@(private = "file")
rewrite_shield_images :: proc(expr: ^serde_json.Value) {
	array, is_array := expr.(serde_json.Array)
	if !is_array {
		return
	}
	if len(array) == 2 && is_text(array[0], "image") {
		concat, is_concat := array[1].(serde_json.Array)
		if is_concat && len(concat) >= 6 && is_text(concat[0], "concat") && is_text(concat[1], "shield") {
			network, route_ref := concat[3], concat[5]
			array[1] = serde_json.json_array("concat", SPRITE_PREFIX + "shield|", network, "|", route_ref, "|")
			return
		}
	}
	for &item in array {
		rewrite_shield_images(&item)
	}
}

// Replaces `\n` with `|` inside every string literal of an expression, so that the
// names of the font's sprites are one line, as its ligatures have them.
@(private = "file")
replace_newlines :: proc(expr: ^serde_json.Value) {
	#partial switch &value in expr {
	case string:
		value, _ = strings.replace_all(value, "\n", "|")
	case serde_json.Array:
		for &item in value {
			replace_newlines(&item)
		}
	}
}

// Rewrites a POI or airport layer's `icon-image` in place to take the font's sprites.
@(private = "file")
rewrite_poi_icon_image :: proc(icon_image: ^serde_json.Value) {
	replace_newlines(icon_image)
	icon_image^ = serde_json.json_array("concat", SPRITE_PREFIX, icon_image^, "|")
}

// Adds the collection of the font's sprites to the style's `sprite`.
@(private = "file")
add_font_sprite :: proc(root: ^serde_json.Object) {
	font_sprite := serde_json.json_object(
		{"id", SPRITE_COLLECTION},
		{"org.maplibre.mlnrs:type", "font"},
		{"org.maplibre.mlnrs:font", FONT_NAME},
	)
	sprites := make(serde_json.Array)
	#partial switch sprite in serde_json.object_get(root^, "sprite") or_else nil {
	case string:
		append(&sprites, serde_json.json_object({"id", "default"}, {"url", sprite}))
	case serde_json.Array:
		for entry in sprite {
			if !is_text(serde_json.value_index(entry, "id"), SPRITE_COLLECTION) {
				append(&sprites, serde_json.value_clone(entry))
			}
		}
	}
	append(&sprites, font_sprite)
	object_set(root, "sprite", sprites)
}

// Americana as the demo shows it, with the font at `font_url` in place of its images,
// in temp memory. Not ok when it isn't a style that the demo can edit.
@(private, require_results)
highway_shields_patch_style :: proc(
	americana: serde_json.Value,
	font_url: string,
) -> (
	style: serde_json.Value,
	ok: bool,
) {
	context.allocator = context.temp_allocator
	style = serde_json.value_clone(americana)
	root := (&style.(serde_json.Object)) or_return
	font_faces := serde_json.object_entry_or_insert(root, strings.clone("font-faces"), serde_json.object_make())
	object_set((&font_faces.(serde_json.Object)) or_return, FONT_NAME, font_url)
	add_font_sprite(root)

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
				rewrite_shield_images(text_field)
			}
		case "airport_ref_label", "airport_label", "poi":
			if icon_image := serde_json.object_member(layout, "icon-image"); icon_image != nil {
				rewrite_poi_icon_image(icon_image)
			}
		}
	}
	return style, true
}

@(private = "file")
highway_shields_load :: proc(self: ^Highway_Shields, cx: ^Scene, move_camera: bool) {
	style, ok := self.americana, self.americana != nil
	if ok && self.shields {
		style, ok = highway_shields_patch_style(self.americana, scene_asset_url(cx, FONT_ASSET))
	}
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
