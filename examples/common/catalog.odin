package mln_examples_common

// The shared style catalog (`examples/styles.json`) and projection overrides
// used by the desktop and web Lab apps.

import "base:runtime"
import "core:strings"
import "core:sync"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
STYLES_JSON :: #load("../../upstream/examples/styles.json", string)

// Where a style loads from: a URL or an inline style document's JSON text.
//
// It holds no allocator: `style_source_clone` and `style_source_destroy` take
// that of its text.
Style_Source :: union #no_nil {
	Style_Source_Url,
	Style_Source_Json,
}

Style_Source_Url :: distinct string // Owned.
Style_Source_Json :: distinct string // Owned.

// Returns memory from `allocator`; free it with `style_source_destroy`.
@(require_results)
style_source_clone :: proc(self: ^Style_Source, allocator := context.allocator) -> Style_Source {
	switch source in self {
	case Style_Source_Url:
		return Style_Source_Url(strings.clone(string(source), allocator))
	case Style_Source_Json:
		return Style_Source_Json(strings.clone(string(source), allocator))
	}
	return {}
}

// Frees the text, which came from `allocator`.
style_source_destroy :: proc(self: ^Style_Source, allocator := context.allocator) {
	switch source in self {
	case Style_Source_Url:
		delete(string(source), allocator)
	case Style_Source_Json:
		delete(string(source), allocator)
	}
	self^ = {}
}

@(require_results)
style_source_equal :: proc(a, b: ^Style_Source) -> bool {
	return a^ == b^
}

// A style from the shared catalog or a custom URL / path.
//
// What it owns comes from its `allocator`. Free it with `style_entry_destroy`.
Style_Entry :: struct {
	// Catalog key (used with `--style <key>` or `?style=<key>`), or nil for
	// a custom URL or local path.
	key:       Maybe(string), // Owned.
	name:      string, // Owned.
	provider:  string, // Owned.
	source:    Style_Source, // Owned.
	// Dark styles switch the host chrome into its dark theme.
	dark:      bool,
	// Optional 3D terrain added once the style loads.
	terrain:   Maybe(Terrain), // Owned.
	// Optional initial camera for styles with a dedicated region (e.g. Arctic).
	camera:    Maybe(Style_Camera),
	allocator: runtime.Allocator,
}

// Returns memory from `allocator`; free it with `style_entry_destroy`.
@(require_results)
style_entry_clone :: proc(self: ^Style_Entry, allocator := context.allocator) -> Style_Entry {
	result := Style_Entry {
		name      = strings.clone(self.name, allocator),
		provider  = strings.clone(self.provider, allocator),
		source    = style_source_clone(&self.source, allocator),
		dark      = self.dark,
		camera    = self.camera,
		allocator = allocator,
	}
	if key, ok := self.key.?; ok {
		result.key = strings.clone(key, allocator)
	}
	if terrain, ok := &self.terrain.?; ok {
		result.terrain = terrain_clone(terrain, allocator)
	}
	return result
}

style_entry_destroy :: proc(self: ^Style_Entry) {
	if key, ok := self.key.?; ok {
		delete(key, self.allocator)
	}
	delete(self.name, self.allocator)
	delete(self.provider, self.allocator)
	style_source_destroy(&self.source, self.allocator)
	if terrain, ok := &self.terrain.?; ok {
		terrain_destroy(terrain)
	}
	self^ = {}
}

@(require_results)
style_entry_equal :: proc(a, b: ^Style_Entry) -> bool {
	if a.key != b.key ||
	   a.name != b.name ||
	   a.provider != b.provider ||
	   !style_source_equal(&a.source, &b.source) ||
	   a.dark != b.dark {
		return false
	}
	terrain_a, has_a := &a.terrain.?
	terrain_b, has_b := &b.terrain.?
	if has_a != has_b || has_a && !terrain_equal(terrain_a, terrain_b) {
		return false
	}
	// Copies: compared in place, a NaN of one entry equals itself.
	camera_a, camera_b := a.camera, b.camera
	return camera_a == camera_b
}

// A catalog entry's initial center and zoom.
Style_Camera :: struct {
	center: mln_style.Lat_Lng,
	zoom:   f64,
}

// The camera that `entry` describes; not ok where it lacks a valid center or
// zoom.
@(private, require_results)
style_camera_parse :: proc(entry: serde_json.Value) -> (camera: Style_Camera, ok: bool) {
	center, has_center := serde_json.value_index(entry, "center").(serde_json.Array)
	if !has_center || len(center) != 2 {
		return {}, false
	}
	latitude := serde_json.value_as_f64(center[1]) or_return
	longitude := serde_json.value_as_f64(center[0]) or_return
	lat_lng, err := mln_style.lat_lng_make(latitude, longitude)
	if err != nil {
		return {}, false
	}
	zoom := serde_json.value_as_f64(serde_json.value_index(entry, "zoom")) or_return
	return Style_Camera{center = lat_lng, zoom = zoom}, true
}

// Converts this entry into `Camera_Options`, leaving bearing and pitch untouched.
@(require_results)
style_camera_options :: proc(self: Style_Camera) -> mln_engine.Camera_Options {
	return mln_engine.Camera_Options{center = self.center, zoom = self.zoom}
}

// The style that a catalog entry describes. Not ok for an entry that lacks a
// member or has one that isn't valid. Returns memory from `allocator`.
@(private = "file", require_results)
style_entry_parse :: proc(entry: serde_json.Value, allocator: runtime.Allocator) -> (style: Style_Entry, ok: bool) {
	key := serde_json.value_as_str(serde_json.value_index(entry, "key")) or_return
	name := serde_json.value_as_str(serde_json.value_index(entry, "name")) or_return
	provider := serde_json.value_as_str(serde_json.value_index(entry, "provider")) or_return
	url, has_url := serde_json.value_as_str(serde_json.value_index(entry, "url"))
	json_: serde_json.Value
	if !has_url {
		json_ = serde_json.value_get(entry, "json") or_return
	}
	dark, _ := serde_json.value_as_bool(serde_json.value_index(entry, "dark"))
	// Before the parts that own memory: nothing depends on their order.
	camera: Maybe(Style_Camera)
	if member, has_camera := serde_json.value_get(entry, "camera"); has_camera {
		camera = style_camera_parse(member) or_return
	}
	terrain: Maybe(Terrain)
	if member, has_terrain := serde_json.value_get(entry, "terrain"); has_terrain {
		parsed, err := terrain_parse(serde_json.to_string(member, context.temp_allocator), allocator)
		if err != nil {
			return {}, false
		}
		terrain = parsed
	}
	source: Style_Source
	if has_url {
		source = Style_Source_Url(strings.clone(url, allocator))
	} else {
		source = Style_Source_Json(serde_json.to_string(json_, allocator))
	}
	style = Style_Entry {
		key       = strings.clone(key, allocator),
		name      = strings.clone(name, allocator),
		provider  = strings.clone(provider, allocator),
		source    = source,
		dark      = dark,
		terrain   = terrain,
		camera    = camera,
		allocator = allocator,
	}
	return style, true
}

// The styles of `STYLES_JSON` without the entries that lack a member.
@(private = "file")
Catalog :: struct {
	styles:        []Style_Entry,
	// Of `styles`, or a style without content where there is none.
	default_style: ^Style_Entry,
}

@(private = "file")
shared_catalog: struct {
	once:    sync.Once,
	catalog: Catalog,
}

// The catalog, parsed on the first call. Borrowed: valid for the process.
@(private = "file", require_results)
parse_catalog :: proc() -> ^Catalog {
	sync.once_do(&shared_catalog.once, proc() {
		allocator := support.process_allocator()
		@(static) no_style := Style_Entry {
			source = Style_Source_Json("{}"),
		}
		catalog := &shared_catalog.catalog
		catalog.default_style = &no_style
		root, err := serde_json.from_str(STYLES_JSON, allocator)
		if err != nil {
			return
		}
		defer serde_json.value_destroy(&root, allocator)
		entries, _ := serde_json.value_index(root, "styles").(serde_json.Array)
		list := make([dynamic]Style_Entry, 0, len(entries), allocator)
		for entry in entries {
			if style, ok := style_entry_parse(entry, allocator); ok {
				append(&list, style)
			}
		}
		catalog.styles = list[:]
		if len(list) == 0 {
			return
		}
		catalog.default_style = &list[0]
		default_key, _ := serde_json.value_as_str(serde_json.value_index(root, "default"))
		for &style in list {
			if style.key == default_key {
				catalog.default_style = &style
				break
			}
		}
	})
	return &shared_catalog.catalog
}

// All catalog styles in `examples/styles.json` order. Borrowed: valid for the
// process.
@(require_results)
styles :: proc() -> []Style_Entry {
	return parse_catalog().styles
}

// The default style from `examples/styles.json`. Borrowed: valid for the
// process.
@(require_results)
default_style :: proc() -> ^Style_Entry {
	return parse_catalog().default_style
}

// Resolves a style key from `examples/styles.json`, a matching catalog URL, or
// an arbitrary URL / local file path. Returns memory from `allocator`; free it
// with `style_entry_destroy`.
@(require_results)
style_for :: proc(spec: string, allocator := context.allocator) -> Style_Entry {
	for &style in styles() {
		url, ok := style.source.(Style_Source_Url)
		if style.key == spec || ok && string(url) == spec {
			return style_entry_clone(&style, allocator)
		}
	}
	url: string
	if strings.contains(spec, "://") {
		url = strings.clone(spec, allocator)
	} else {
		url = strings.concatenate({"file://", spec}, allocator)
	}
	_, after_scheme, _ := support.split_once(url, "://")
	rest, _, _ := support.split_once(after_scheme, "://")
	host, _, _ := support.split_once(rest, "/")
	provider := host if host != "" else "local file"
	return Style_Entry {
		provider = strings.clone(provider, allocator),
		source = Style_Source_Url(url),
		allocator = allocator,
	}
}

// Projection override applied on top of a loaded style.
Projection_Override :: enum {
	// Use the projection declared by the style document.
	Style,
	// Web Mercator (`mercator`).
	Flat,
	// Globe (`globe`, handing off to Web Mercator at high zoom).
	Globe,
}

PROJECTION_OVERRIDE_ALL :: [3]Projection_Override{.Style, .Flat, .Globe}

// Stable key used in controls and URL parameters.
@(require_results)
projection_override_key :: proc(self: Projection_Override) -> string {
	@(static, rodata)
	keys := [Projection_Override]string {
		.Style = "style",
		.Flat  = "flat",
		.Globe = "globe",
	}
	return keys[self]
}

// Parses a key or style-spec projection type.
@(require_results)
projection_override_from_key :: proc(key: string) -> Projection_Override {
	switch key {
	case "flat", "mercator":
		return .Flat
	case "globe":
		return .Globe
	}
	return .Style
}

// Maps to the style spec's `projection.type`, or nil for the style's own.
@(require_results)
projection_override_spec_type :: proc(self: Projection_Override) -> Maybe(string) {
	@(static, rodata)
	types := [Projection_Override]Maybe(string) {
		.Style = nil,
		.Flat  = "mercator",
		.Globe = "globe",
	}
	return types[self]
}

// Applies this override to a loaded engine `mln_engine.Map`.
projection_override_apply :: proc(self: Projection_Override, map_: ^mln_engine.Map) -> (err: mln_style.Error) {
	return set_projection(map_, projection_override_spec_type(self))
}
