package mln_examples_common

// Serializable UI schema shared between the showcase state machine and its web
// and desktop hosts.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

// Live camera state mirrored from the host so camera sliders and scale stats
// stay synchronized with user drags, tilts, and zooms.
//
// The default is `LIVE_CAMERA_DEFAULT`, not the zero value.
// derive(Json)
Live_Camera :: struct {
	latitude:  f64,
	longitude: f64,
	zoom:      f64,
	pitch:     f64,
	bearing:   f64,
	roll:      f64,
	fov:       f64,
}

// Mirrors a map camera snapshot into a `Live_Camera` payload.
@(require_results)
live_camera_from_camera :: proc(camera: ^mln_engine.Camera_Options) -> Live_Camera {
	center := camera.center.? or_else {}
	return Live_Camera {
		latitude = center.lat,
		longitude = center.lon,
		zoom = camera.zoom.? or_else 0,
		pitch = camera.pitch.? or_else 0,
		bearing = camera.bearing.? or_else 0,
		roll = camera.roll.? or_else 0,
		fov = camera.fov.? or_else 36.87,
	}
}

LIVE_CAMERA_DEFAULT :: Live_Camera {
	latitude  = 0.0,
	longitude = 0.0,
	zoom      = 2.0,
	pitch     = 0.0,
	bearing   = 0.0,
	roll      = 0.0,
	fov       = 36.87,
}

// Static metadata describing one showcase. Its strings are constants.
Demo_Info :: struct {
	id:          string,
	title:       string,
	// Lucide icon name (e.g. `"clock"`, `"sparkles"`, `"compass"`).
	icon:        string,
	// Plain-English one-line description (<= 70 characters, zero jargon).
	description: string,
	base:        Base,
}

// One option inside a segmented pill bar.
// derive(Json)
Segment_Option :: struct {
	value: string,
	label: string,
}

// Camera field tracked live on the host so camera sliders move smoothly with
// user drags without re-serializing the full snapshot on every animation frame.
// derive(Json)
Camera_Field :: enum {
	Pitch,
	Bearing,
	Roll,
	Fov,
}

// One destination row in a `Control_Kind_Places` list.
// derive(Json)
Place_Item :: struct {
	id:       string,
	name:     string,
	subtitle: Maybe(string) `json:",omitempty"`,
}

// Control primitives rendered identically by the web and desktop shells.
//
// In JSON, an object with the variant's name as its member `type` (kebab-case).
// derive(Json(tag = type))
Control_Kind :: union #no_nil {
	Control_Kind_Segmented,
	Control_Kind_Slider,
	Control_Kind_Switch,
	Control_Kind_Search,
	Control_Kind_Places,
	Control_Kind_Play,
	Control_Kind_Stat,
}

Control_Kind_Segmented :: struct {
	value:   string,
	options: []Segment_Option,
}

Control_Kind_Slider :: struct {
	value:   f64,
	min:     f64,
	max:     f64,
	step:    f64,
	unit:    string,
	display: Maybe(string) `json:",omitempty"`,
	live:    Maybe(Camera_Field) `json:",omitempty"`,
}

Control_Kind_Switch :: struct {
	value: bool,
}

Control_Kind_Search :: struct {
	value:       string,
	placeholder: string,
}

Control_Kind_Places :: struct {
	items:  []Place_Item,
	active: Maybe(string) `json:",omitempty"`,
}

Control_Kind_Play :: struct {
	playing:     bool,
	play_label:  string,
	pause_label: string,
}

Control_Kind_Stat :: struct {
	text: string,
}

// One control row in a showcase's sheet.
//
// It is part of an `App_Snapshot`, and is freed with that.
// derive(Json)
Control :: struct {
	id:    string,
	label: string,
	kind:  Control_Kind,
}

// The panel that rendered a control. Each new visit has a distinct identity.
//
// The zero value is the panel of a visit that never is the active one.
// derive(Json)
Panel :: union #no_nil {
	Panel_Demo,
	Panel_Tools,
	Panel_Camera,
	Panel_Lod,
}

// The sheet of the showcase opened as this visit.
Panel_Demo :: distinct u32

Panel_Tools :: struct {}

Panel_Camera :: struct {}

Panel_Lod :: struct {}

// An edit sent from a host to `app_edit`.
//
// It holds no allocator: `control_edit_destroy` takes that of its texts.
// derive(Json)
Control_Edit :: struct {
	panel: Panel,
	id:    string, // Owned, by whoever cloned or read the edit.
	value: Control_Value, // Owned.
}

// Returns memory from `allocator`; free it with `control_edit_destroy`.
@(require_results)
control_edit_clone :: proc(self: ^Control_Edit, allocator := context.allocator) -> Control_Edit {
	edit := self^
	edit.id = strings.clone(self.id, allocator)
	if text, ok := self.value.(string); ok {
		edit.value = strings.clone(text, allocator)
	}
	return edit
}

// Frees the texts, which came from `allocator`.
control_edit_destroy :: proc(self: ^Control_Edit, allocator := context.allocator) {
	delete(self.id, allocator)
	control_value_destroy(&self.value, allocator)
	self^ = {}
}

// User interaction value sent from a host back to `app_edit`.
//
// In JSON, an object with the variant's name as its member `type` (kebab-case)
// and the payload as its member `value`.
//
// It holds no allocator: `control_value_destroy` takes that of its text. The
// procs that take one borrow its text.
Control_Value :: union #no_nil {
	bool,
	f64,
	string, // Owned, by whoever cloned or read the value.
	Control_Value_Trigger,
}

Control_Value_Trigger :: struct {}

// Frees the text, which came from `allocator`.
control_value_destroy :: proc(self: ^Control_Value, allocator := context.allocator) {
	if text, ok := self.(string); ok {
		delete(text, allocator)
	}
	self^ = {}
}

// `Control_Value`'s variants in JSON, in their order.
@(private = "file", rodata)
control_value_names := [?]string{"bool", "number", "string", "trigger"}

@(private)
control_value_to_json :: proc(self: ^Control_Value, s: ^serde_json.Serializer) {
	serde_json.serializer_begin_object(s)
	serde_json.serializer_key(s, "type")
	switch &v in self {
	case bool:
		serde_json.serializer_str(s, "bool")
		serde_json.serializer_key(s, "value")
		serde_json.serializer_bool(s, v)
	case f64:
		serde_json.serializer_str(s, "number")
		serde_json.serializer_key(s, "value")
		serde_json.serializer_f64(s, v)
	case string:
		serde_json.serializer_str(s, "string")
		serde_json.serializer_key(s, "value")
		serde_json.serializer_str(s, v)
	case Control_Value_Trigger:
		serde_json.serializer_str(s, "trigger")
	}
	serde_json.serializer_end_object(s)
}

// Returns memory from `allocator`; free it with `control_value_destroy`. The
// error lives in temp memory.
@(private)
control_value_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: Control_Value,
	err: serde_json.Error,
) {
	if err = control_value_read(&result, source, allocator); err != nil {
		control_value_destroy(&result, allocator)
		return {}, err
	}
	return result, nil
}

// Reads an object of the tag and the payload in either order, or an array of
// the two. `result` can own memory from `allocator` also with an error.
@(private = "file")
control_value_read :: proc(
	result: ^Control_Value,
	source: serde_json.Source,
	allocator: runtime.Allocator,
) -> serde_json.Error {
	EXPECTING :: "adjacently tagged enum ControlValue"
	r := serde_json.struct_reader_begin(source, EXPECTING, {{"type", .Optional}, {"value", .Optional}}) or_return
	variant := -1
	has_value := false
	// A payload that came before the tag.
	content: serde_json.Content
	for field, value in serde_json.struct_reader_next(&r) {
		switch field {
		case "type":
			if r.seq == nil {
				variant, r.err = serde_json.read_unit_variant(value, control_value_names[:])
			} else {
				variant, r.err = serde_json.read_tag(value, control_value_names[:])
			}
			if r.err == nil && has_value {
				result^, r.err = control_value_payload_from_json(variant, content, allocator)
			}
		case "value":
			has_value = true
			if variant >= 0 {
				result^, r.err = control_value_payload_from_json(variant, value, allocator)
				continue
			}
			content, r.err = serde_json.read_content(value)
		}
	}
	if r.err == nil {
		is_trigger := variant >= 0 && control_value_names[variant] == "trigger"
		seq, is_seq := r.seq.?
		switch {
		case is_seq:
			if seq.count < 2 {
				r.err = serde_json.error_invalid_length(seq.count, EXPECTING)
			}
		case variant < 0:
			r.err = serde_json.error_missing_field("type")
		case !has_value && is_trigger:
			result^ = Control_Value_Trigger{}
		case !has_value:
			r.err = serde_json.error_missing_field("value")
		}
	}
	return serde_json.struct_reader_end(&r)
}

// The payload of the variant `variant`, whose text is from `allocator`.
@(private = "file")
control_value_payload_from_json :: proc(
	variant: int,
	source: serde_json.Source,
	allocator: runtime.Allocator,
) -> (
	result: Control_Value,
	err: serde_json.Error,
) {
	switch control_value_names[variant] {
	case "bool":
		result = serde_json.read_bool(source) or_return
	case "number":
		result = serde_json.read_f64(source) or_return
	case "string":
		result = serde_json.read_string(source, allocator) or_return
	case "trigger":
		serde_json.read_null(source, "unit variant ControlValue::Trigger") or_return
		result = Control_Value_Trigger{}
	}
	return result, nil
}

// Developer overlay toggles in the top-right Tools and Level of detail
// popovers.
// derive(Json)
Tool_State :: struct {
	// Draws the borders of each source's tiles (`org.maplibre.mlnrs.plugin.tile-boundaries`).
	tile_borders: bool,
	// Tints the map with a color for each tile (`org.maplibre.mlnrs.plugin.tile-debug-color`).
	tile_colors:  bool,
	// Draws symbol placement collision boxes (`org.maplibre.mlnrs.plugin.collision-boxes`).
	label_boxes:  bool,
	// Inspect rendered features at the pointer or a tap.
	inspect:      bool,
}

// Map popup for inspection or a showcase feature tap.
//
// What it owns comes from its `allocator`. Free it with `map_popup_destroy`.
// derive(Json)
Map_Popup :: struct {
	screen_x:  f64,
	screen_y:  f64,
	title:     string, // Owned.
	subtitle:  string, // Owned.
	rows:      [dynamic]Map_Popup_Row, // Owned, as each row's strings are.
	allocator: runtime.Allocator, // Not in the JSON.
}

// A name and its value; in JSON, an array of the two.
Map_Popup_Row :: struct {
	name:  string, // Owned.
	value: string, // Owned.
}

// Returns memory from `allocator`; free it with `map_popup_destroy`.
@(require_results)
map_popup_clone :: proc(self: ^Map_Popup, allocator := context.allocator) -> Map_Popup {
	return Map_Popup {
		screen_x = self.screen_x,
		screen_y = self.screen_y,
		title = strings.clone(self.title, allocator),
		subtitle = strings.clone(self.subtitle, allocator),
		rows = list_clone(&self.rows, map_popup_row_clone, allocator),
		allocator = allocator,
	}
}

map_popup_destroy :: proc(self: ^Map_Popup) {
	delete(self.title, self.allocator)
	delete(self.subtitle, self.allocator)
	list_destroy(&self.rows, map_popup_row_destroy, self.allocator)
	self^ = {}
}

@(private = "file")
map_popup_row_clone :: proc(self: ^Map_Popup_Row, allocator := context.allocator) -> Map_Popup_Row {
	return Map_Popup_Row{strings.clone(self.name, allocator), strings.clone(self.value, allocator)}
}

@(private)
map_popup_row_destroy :: proc(self: ^Map_Popup_Row, allocator := context.allocator) {
	delete(self.name, allocator)
	delete(self.value, allocator)
	self^ = {}
}

// Writes an array of the two.
@(private)
map_popup_row_to_json :: proc(self: ^Map_Popup_Row, s: ^serde_json.Serializer) {
	serde_json.serializer_begin_array(s)
	serde_json.serializer_element(s)
	serde_json.serializer_str(s, self.name)
	serde_json.serializer_element(s)
	serde_json.serializer_str(s, self.value)
	serde_json.serializer_end_array(s)
}

// Returns memory from `allocator`.
@(private)
map_popup_row_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: Map_Popup_Row,
	err: serde_json.Error,
) {
	expected :: "a tuple of size 2"
	r := serde_json.seq_reader_begin(source, expected) or_return
	for text, i in ([2]^string{&result.name, &result.value}) {
		element, ok := serde_json.seq_reader_next(&r)
		if !ok {
			if r.err == nil {
				r.err = serde_json.error_invalid_length(i, expected)
			}
			break
		}
		text^, r.err = serde_json.read_string(element, allocator)
	}
	if err = serde_json.seq_reader_end(&r); err != nil {
		map_popup_row_destroy(&result, allocator)
		return {}, err
	}
	return result, nil
}

// A popover in the map's instrument column.
Instrument :: enum {
	Tools,
	Camera,
	Lod,
}

// The gallery and toolbar layout, read once per host.
//
// Its lists come from the allocator of the `app_gallery` that made it, an arena
// or temp memory. The strings are borrowed: valid for the process.
Gallery :: struct {
	showcases:    []Demo_Info,
	style_groups: []Style_Group,
	instruments:  []Instrument_Item,
}

// Styles from a single provider, or the group of one-off providers.
Style_Group :: struct {
	heading: string,
	keys:    [dynamic]string,
}

// An instrument and its label.
Instrument_Item :: struct {
	instrument: Instrument,
	label:      string,
}

// Full UI state for the currently active showcase.
// derive(Json)
Active_Demo_Snapshot :: struct {
	id:         string,
	controls:   []Control,
	visit:      u32,
	owns_style: bool,
}

// Mutable UI state. Titles and descriptions live in the gallery.
//
// All of it is in one arena, or in temp memory, and is freed with that: no part
// of it is freed on its own.
// derive(Json)
App_Snapshot :: struct {
	active:        Maybe(Active_Demo_Snapshot),
	// The Camera popover's controls, independent of the active showcase.
	camera:        []Control,
	// The Level of detail popover's controls, independent of the active
	// showcase.
	lod:           []Control,
	lod_settings:  Lod_State,
	tool_controls: []Control,
	tools:         Tool_State,
	popup:         Maybe(Map_Popup) `json:",omitempty"`,
}

// A single tap on the map canvas, in logical pixels and (when projectable)
// geographic coordinates.
Tap_Event :: struct {
	screen:  mln_engine.Screen_Coordinate,
	lng_lat: Maybe(mln_style.Lat_Lng),
}

// Summarized feature returned by the runtime's
// `render_session_query_rendered_features`.
//
// What it owns comes from its `allocator`. Free it with `query_hit_destroy`.
Query_Hit :: struct {
	layer:      string, // Owned.
	id:         Maybe(string), // Owned.
	geometry:   string, // A constant.
	properties: [dynamic]Map_Popup_Row, // Owned, as each row's strings are.
	allocator:  runtime.Allocator,
}

query_hit_destroy :: proc(self: ^Query_Hit) {
	delete(self.layer, self.allocator)
	if id, ok := self.id.?; ok {
		delete(id, self.allocator)
	}
	list_destroy(&self.properties, map_popup_row_destroy, self.allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `query_hit_destroy`.
@(require_results)
query_hit_from_feature :: proc(feature: ^mln_engine.Tile_Feature, allocator := context.allocator) -> Query_Hit {
	id: Maybe(string)
	switch v in feature.id {
	case mln_style.Identifier_Null:
	case u64:
		id = fmt.aprintf("%d", v, allocator = allocator)
	case i64:
		id = fmt.aprintf("%d", v, allocator = allocator)
	case f64:
		b := strings.builder_make(allocator)
		support.write_rust_display_f64(&b, v)
		id = strings.to_string(b)
	case string:
		id = strings.clone(v, allocator)
	}
	geometry := "Feature"
	if shape, ok := &feature.geometry.?; ok {
		switch _ in shape {
		case geo_types.Point(f64):
			geometry = "Point"
		case geo_types.Multi_Point(f64):
			geometry = "MultiPoint"
		case geo_types.Line_String(f64), geo_types.Line(f64):
			geometry = "Line"
		case geo_types.Multi_Line_String(f64):
			geometry = "MultiLine"
		case geo_types.Polygon(f64):
			geometry = "Polygon"
		case geo_types.Multi_Polygon(f64):
			geometry = "MultiPolygon"
		case geo_types.Geometry_Collection(f64):
			geometry = "Collection"
		case geo_types.Rect(f64):
			geometry = "Rect"
		case geo_types.Triangle(f64):
			geometry = "Triangle"
		}
	}
	properties := make([dynamic]Map_Popup_Row, allocator)
	it := mln_style.sorted_map_iter(&feature.properties)
	for k, v in mln_style.sorted_map_iter_next(&it) {
		if len(properties) == 10 {
			break
		}
		append(&properties, Map_Popup_Row{strings.clone(k, allocator), format_value(v, allocator)})
	}
	slice.stable_sort_by(properties[:], proc(a, b: Map_Popup_Row) -> bool {return a.name < b.name})
	return Query_Hit {
		layer = strings.clone(feature.layer, allocator),
		id = id,
		geometry = geometry,
		properties = properties,
		allocator = allocator,
	}
}

// The value of the property `key`. Borrowed: valid until the hit changes.
@(require_results)
query_hit_prop :: proc(self: ^Query_Hit, key: string) -> (value: string, ok: bool) {
	for row in self.properties {
		if row.name == key {
			return row.value, true
		}
	}
	return "", false
}

// Returns memory from `allocator`.
@(private = "file")
format_value :: proc(value: ^mln_style.Feature_Value, allocator := context.allocator) -> string {
	switch &v in value {
	case mln_style.Feature_Value_Null:
		return strings.clone("null", allocator)
	case bool:
		return strings.clone("true" if v else "false", allocator)
	case i64:
		return fmt.aprintf("%d", v, allocator = allocator)
	case u64:
		return fmt.aprintf("%d", v, allocator = allocator)
	case f64:
		digits := support.trim_end_matches(fixed_text(v, 4), "0")
		return strings.clone(support.trim_end_matches(digits, "."), allocator)
	case string:
		return strings.clone(v, allocator)
	case [dynamic]mln_style.Feature_Value:
		return fmt.aprintf("%d items", len(v), allocator = allocator)
	case ^mln_style.Value_Object:
		return fmt.aprintf("%d fields", mln_style.sorted_map_len(v), allocator = allocator)
	}
	return ""
}

// The top feature and the number underneath it, independent of the pointer's
// position. Only the top feature's properties need formatting on hover.
//
// Free it with `inspection_destroy`.
Inspection :: struct {
	first: Query_Hit, // Owned.
	more:  int,
}

// Frees the top feature.
inspection_destroy :: proc(self: ^Inspection) {
	query_hit_destroy(&self.first)
	self^ = {}
}

// Not ok when `features` has none but those of the tool overlays. Returns memory
// from `allocator`; free it with `inspection_destroy`.
@(require_results)
inspection_from_features :: proc(
	features: []mln_engine.Tile_Feature,
	allocator := context.allocator,
) -> (
	inspection: Inspection,
	ok: bool,
) {
	first: ^mln_engine.Tile_Feature
	more := 0
	for &feature in features {
		if is_tool_overlay_layer(feature.layer) {
			continue
		}
		if first == nil {
			first = &feature
		} else {
			more += 1
		}
	}
	if first == nil {
		return {}, false
	}
	return Inspection{first = query_hit_from_feature(first, allocator), more = more}, true
}

// Returns memory from `allocator`; free it with `map_popup_destroy`.
@(require_results)
inspection_popup :: proc(
	self: ^Inspection,
	screen: mln_engine.Screen_Coordinate,
	allocator := context.allocator,
) -> Map_Popup {
	return popup_from_hits(Tap_Event{screen = screen, lng_lat = nil}, &self.first, self.more, allocator)
}

// The popup of a tap whose top feature is `first` (nil when it has none), over
// `more` others. Returns memory from `allocator`; free it with
// `map_popup_destroy`.
@(private, require_results)
popup_from_hits :: proc(tap: Tap_Event, first: ^Query_Hit, more: int, allocator := context.allocator) -> Map_Popup {
	if first == nil {
		rows := make([dynamic]Map_Popup_Row, allocator)
		if pos, ok := tap.lng_lat.?; ok {
			append(&rows, location_row(pos, allocator))
		}
		return Map_Popup {
			screen_x = tap.screen.x,
			screen_y = tap.screen.y,
			title = strings.clone("No feature here", allocator),
			subtitle = strings.clone("Try tapping a label, road, or marker", allocator),
			rows = rows,
			allocator = allocator,
		}
	}
	title := first.geometry if first.layer == "" else first.layer
	for key in ([?]string{"name", "name:en", "title"}) {
		if value, ok := query_hit_prop(first, key); ok {
			title = value
			break
		}
	}
	subtitle := strings.builder_make(allocator)
	if first.layer == "" {
		strings.write_string(&subtitle, first.geometry)
	} else {
		fmt.sbprintf(&subtitle, "%s in %s", first.geometry, first.layer)
	}
	if more > 0 {
		fmt.sbprintf(&subtitle, " (+%d more)", more)
	}
	rows := make([dynamic]Map_Popup_Row, allocator)
	for &row in first.properties {
		if len(rows) == 6 {
			break
		}
		if row.name != "name" {
			append(&rows, map_popup_row_clone(&row, allocator))
		}
	}
	if pos, ok := tap.lng_lat.?; ok {
		append(&rows, location_row(pos, allocator))
	}
	return Map_Popup {
		screen_x = tap.screen.x,
		screen_y = tap.screen.y,
		title = strings.clone(title, allocator),
		subtitle = strings.to_string(subtitle),
		rows = rows,
		allocator = allocator,
	}
}

// `x` with `decimals` digits after the point, or `inf`, `-inf` or `NaN`, in
// temp memory. The showcases format their numbers with it: `%f` alone writes
// `+Inf`.
@(private)
fixed_text :: proc(x: f64, decimals: int) -> string {
	if support.is_finite(x) {
		return fmt.tprintf("%.*f", decimals, x)
	}
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f64(&b, x)
	return strings.to_string(b)
}

// The popup row of where a tap is, from `allocator`.
@(private = "file")
location_row :: proc(pos: mln_style.Lat_Lng, allocator: runtime.Allocator) -> Map_Popup_Row {
	latitude, longitude := pos.lat, pos.lon
	return Map_Popup_Row {
		strings.clone("Location", allocator),
		fmt.aprintf("%.5f, %.5f", latitude, longitude, allocator = allocator),
	}
}

@(private = "file")
list_clone :: proc(
	self: ^[dynamic]$T,
	clone_item: proc(item: ^T, allocator: runtime.Allocator) -> T,
	allocator: runtime.Allocator,
) -> [dynamic]T {
	clone := make([dynamic]T, 0, len(self), allocator)
	for &item in self {
		append(&clone, clone_item(&item, allocator))
	}
	return clone
}

// Frees the items, each with `destroy_item` (nil when an item owns nothing),
// from `allocator`, and the list.
@(private = "file")
list_destroy :: proc(
	self: ^[dynamic]$T,
	destroy_item: proc(item: ^T, allocator: runtime.Allocator),
	allocator: runtime.Allocator,
) {
	if destroy_item != nil {
		for &item in self {
			destroy_item(&item, allocator)
		}
	}
	delete(self^)
	self^ = {}
}
