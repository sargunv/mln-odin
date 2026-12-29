package mln_examples_common

// Serializable UI schema shared between the showcase state machine and the web
// (React/Radix) and desktop (`egui`) hosts.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:time"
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

// Builds a `mln_engine.Camera_Fit_Update` from a `Lab_Effect_Fit_Bounds` payload.
@(require_results)
fit_bounds_update :: proc(
	margin: mln_engine.Edge_Insets,
	mode: mln_engine.Camera_Update_Mode,
	duration_ms: Maybe(u64),
) -> mln_engine.Camera_Fit_Update {
	animation: mln_engine.Animation_Options
	if ms, ok := duration_ms.?; ok {
		// A longer one becomes the longest that a `time.Duration` holds.
		duration := time.Duration(min(ms, u64(max(time.Duration) / time.Millisecond))) * time.Millisecond
		animation = mln_engine.Animation_Options {
			duration = duration,
		}
	}
	return mln_engine.Camera_Fit_Update{mode = mode, fit = {margin = margin}, animation = animation}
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

// Pitch-limit preset shown in the Camera popover.
Pitch_Limit_Preset :: enum {
	// Zoom-curved ceiling (`0°` at orbital zoom rising smoothly to the demo's max pitch).
	Dynamic,
	// Constant ceiling up to the demo's max pitch at every zoom.
	Fixed,
	// Flat top-down map (`0°` max pitch).
	Flat,
}

@(require_results)
pitch_limit_preset_as_str :: proc(self: Pitch_Limit_Preset) -> string {
	@(static, rodata)
	names := [Pitch_Limit_Preset]string {
		.Dynamic = "dynamic",
		.Fixed   = "fixed",
		.Flat    = "flat",
	}
	return names[self]
}

@(require_results)
pitch_limit_preset_parse :: proc(value: string) -> (preset: Pitch_Limit_Preset, ok: bool) {
	switch value {
	case "dynamic":
		return .Dynamic, true
	case "fixed":
		return .Fixed, true
	case "flat":
		return .Flat, true
	}
	return {}, false
}

// Bearing-limit preset shown in the Camera popover.
Bearing_Limit_Preset :: enum {
	// North-up below zoom 5.5, free above (`mln_engine.BEARING_LIMIT_DEFAULT`).
	Auto,
	// Free rotation at every zoom (`mln_engine.Bearing_Limit_Free`).
	Free,
	// Always locked north-up (`mln_engine.Bearing_Limit_Locked{bearing = 0.0}`).
	Locked,
}

@(require_results)
bearing_limit_preset_as_str :: proc(self: Bearing_Limit_Preset) -> string {
	@(static, rodata)
	names := [Bearing_Limit_Preset]string {
		.Auto   = "auto",
		.Free   = "free",
		.Locked = "locked",
	}
	return names[self]
}

@(require_results)
bearing_limit_preset_parse :: proc(value: string) -> (preset: Bearing_Limit_Preset, ok: bool) {
	switch value {
	case "auto":
		return .Auto, true
	case "free":
		return .Free, true
	case "locked":
		return .Locked, true
	}
	return {}, false
}

// Host-owned state mirrored into `Lab` so controls stay in sync with
// user gestures and host toggles.
//
// The default is `HOST_STATE_DEFAULT`, not the zero value.
Host_State :: struct {
	camera: Live_Camera,
}

HOST_STATE_DEFAULT :: Host_State {
	camera = LIVE_CAMERA_DEFAULT,
}

// Static metadata describing one showcase. Its strings are constants.
Probe_Meta :: struct {
	id:          string,
	title:       string,
	// Lucide icon name (e.g. `"clock"`, `"sparkles"`, `"compass"`).
	icon:        string,
	// Plain-English one-line description (<= 70 characters, zero jargon).
	description: string,
	// When true, tapping the map forwards `Tap_Event` to this showcase even
	// if global Tap inspect is off.
	needs_tap:   bool,
	// When true, this showcase loads its own standalone style JSON and leaves
	// the user's catalog style untouched until deactivation.
	owns_style:  bool,
}

// One option inside a segmented pill bar.
// derive(Json)
Segment_Option :: struct {
	value: string,
	label: string,
	icon:  Maybe(string) `json:",omitempty"`,
}

@(require_results)
segment_option_equal :: proc(a, b: ^Segment_Option) -> bool {
	return a.value == b.value && a.label == b.label && a.icon == b.icon
}

// Copies its arguments to `allocator`.
@(require_results)
segment_option_make :: proc(value, label: string, allocator := context.allocator) -> Segment_Option {
	return Segment_Option{value = strings.clone(value, allocator), label = strings.clone(label, allocator), icon = nil}
}

// `self` with a copy of `icon`, from `allocator`.
@(require_results)
segment_option_with_icon :: proc(
	self: Segment_Option,
	icon: string,
	allocator := context.allocator,
) -> Segment_Option {
	self := self
	self.icon = strings.clone(icon, allocator)
	return self
}

// Visual layout for a segmented control.
// derive(Json)
Segment_Style :: enum {
	Pills,
	Compact,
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

@(require_results)
place_item_equal :: proc(a, b: ^Place_Item) -> bool {
	return a.id == b.id && a.name == b.name && a.subtitle == b.subtitle
}

// Copies its arguments to `allocator`; an empty `subtitle` is none.
@(require_results)
place_item_make :: proc(id, name, subtitle: string, allocator := context.allocator) -> Place_Item {
	item := Place_Item {
		id   = strings.clone(id, allocator),
		name = strings.clone(name, allocator),
	}
	if subtitle != "" {
		item.subtitle = strings.clone(subtitle, allocator)
	}
	return item
}

// Control primitives rendered identically by the web and desktop shells.
//
// In JSON, an object with the variant's name as its member `type` (kebab-case).
// derive(Json(tag = type))
Control_Kind :: union #no_nil {
	Control_Kind_Segmented,
	Control_Kind_Slider,
	Control_Kind_Switch,
	Control_Kind_Swatches,
	Control_Kind_Search,
	Control_Kind_Places,
	Control_Kind_Play,
	Control_Kind_Stat,
}

Control_Kind_Segmented :: struct {
	value:   string,
	options: []Segment_Option,
	style:   Segment_Style `json:",optional"`,
}

Control_Kind_Slider :: struct {
	value:   f64,
	min:     f64,
	max:     f64,
	step:    f64,
	unit:    string `json:",optional"`,
	display: Maybe(string) `json:",omitempty"`,
	live:    Maybe(Camera_Field) `json:",omitempty"`,
}

Control_Kind_Switch :: struct {
	value: bool,
}

Control_Kind_Swatches :: struct {
	value:   string,
	presets: [dynamic]string,
}

Control_Kind_Search :: struct {
	value:       string,
	placeholder: string `json:",optional"`,
}

Control_Kind_Places :: struct {
	items:  [dynamic]Place_Item,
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

@(require_results)
control_kind_equal :: proc(a, b: ^Control_Kind) -> bool {
	switch &x in a {
	case Control_Kind_Segmented:
		y := b.(Control_Kind_Segmented) or_return
		return x.value == y.value && list_equal(x.options, y.options, segment_option_equal) && x.style == y.style
	case Control_Kind_Slider:
		return x == (b.(Control_Kind_Slider) or_return)
	case Control_Kind_Switch:
		return x == (b.(Control_Kind_Switch) or_return)
	case Control_Kind_Swatches:
		y := b.(Control_Kind_Swatches) or_return
		return x.value == y.value && slice.equal(x.presets[:], y.presets[:])
	case Control_Kind_Search:
		return x == (b.(Control_Kind_Search) or_return)
	case Control_Kind_Places:
		y := b.(Control_Kind_Places) or_return
		return list_equal(x.items[:], y.items[:], place_item_equal) && x.active == y.active
	case Control_Kind_Play:
		return x == (b.(Control_Kind_Play) or_return)
	case Control_Kind_Stat:
		return x == (b.(Control_Kind_Stat) or_return)
	}
	return false
}

// One control row in a showcase's sheet.
//
// In JSON, the members of `kind` follow its own.
//
// It is part of a `Lab_Snapshot`, and is freed with that. Its constructors copy
// the strings they are given to their `allocator`, and keep a list they are
// given.
// derive(Json)
Control :: struct {
	id:    string,
	label: string,
	kind:  Control_Kind `json:",flatten"`,
}

@(require_results)
control_equal :: proc(a, b: ^Control) -> bool {
	return a.id == b.id && a.label == b.label && control_kind_equal(&a.kind, &b.kind)
}

// Keeps `options`.
@(require_results)
control_segmented :: proc(
	id, label, value: string,
	options: []Segment_Option,
	allocator := context.allocator,
) -> Control {
	return Control {
		id = strings.clone(id, allocator),
		label = strings.clone(label, allocator),
		kind = Control_Kind_Segmented{value = strings.clone(value, allocator), options = options, style = .Pills},
	}
}

// Keeps `options`.
@(require_results)
control_segmented_compact :: proc(
	id, label, value: string,
	options: []Segment_Option,
	allocator := context.allocator,
) -> Control {
	return Control {
		id = strings.clone(id, allocator),
		label = strings.clone(label, allocator),
		kind = Control_Kind_Segmented{value = strings.clone(value, allocator), options = options, style = .Compact},
	}
}

@(require_results)
control_slider :: proc(
	id, label: string,
	value, min_, max_, step: f64,
	unit: string,
	allocator := context.allocator,
) -> Control {
	return Control {
		id = strings.clone(id, allocator),
		label = strings.clone(label, allocator),
		kind = Control_Kind_Slider {
			value = value,
			min = min_,
			max = max_,
			step = step,
			unit = strings.clone(unit, allocator),
			display = nil,
			live = nil,
		},
	}
}

// `self`, a slider, following `field`.
@(require_results)
control_with_live :: proc(self: Control, field: Camera_Field) -> Control {
	self := self
	if slider, ok := &self.kind.(Control_Kind_Slider); ok {
		slider.live = field
	}
	return self
}

@(require_results)
control_slider_display :: proc(
	id, label: string,
	value, min_, max_, step: f64,
	display: string,
	allocator := context.allocator,
) -> Control {
	return Control {
		id = strings.clone(id, allocator),
		label = strings.clone(label, allocator),
		kind = Control_Kind_Slider {
			value = value,
			min = min_,
			max = max_,
			step = step,
			unit = "",
			display = strings.clone(display, allocator),
			live = nil,
		},
	}
}

@(require_results)
control_switch :: proc(id, label: string, value: bool, allocator := context.allocator) -> Control {
	return Control {
		id = strings.clone(id, allocator),
		label = strings.clone(label, allocator),
		kind = Control_Kind_Switch{value = value},
	}
}

// Copies `presets`.
@(require_results)
control_swatches :: proc(id, label, value: string, presets: []string, allocator := context.allocator) -> Control {
	return Control {
		id = strings.clone(id, allocator),
		label = strings.clone(label, allocator),
		kind = Control_Kind_Swatches {
			value = strings.clone(value, allocator),
			presets = strings_clone(presets, allocator),
		},
	}
}

@(require_results)
control_search :: proc(id, label, value, placeholder: string, allocator := context.allocator) -> Control {
	return Control {
		id = strings.clone(id, allocator),
		label = strings.clone(label, allocator),
		kind = Control_Kind_Search {
			value = strings.clone(value, allocator),
			placeholder = strings.clone(placeholder, allocator),
		},
	}
}

// Keeps `items`.
@(require_results)
control_places :: proc(
	id, label: string,
	items: [dynamic]Place_Item,
	active: Maybe(string),
	allocator := context.allocator,
) -> Control {
	active := active
	if text, ok := active.?; ok {
		active = strings.clone(text, allocator)
	}
	return Control {
		id = strings.clone(id, allocator),
		label = strings.clone(label, allocator),
		kind = Control_Kind_Places{items = items, active = active},
	}
}

@(require_results)
control_play :: proc(id, play_label, pause_label: string, playing: bool, allocator := context.allocator) -> Control {
	return Control {
		id = strings.clone(id, allocator),
		label = "",
		kind = Control_Kind_Play {
			playing = playing,
			play_label = strings.clone(play_label, allocator),
			pause_label = strings.clone(pause_label, allocator),
		},
	}
}

@(require_results)
control_stat :: proc(id, text: string, allocator := context.allocator) -> Control {
	return Control {
		id = strings.clone(id, allocator),
		label = "",
		kind = Control_Kind_Stat{text = strings.clone(text, allocator)},
	}
}

// User interaction value sent from a host back to `lab_set_control`.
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

@(require_results)
map_popup_equal :: proc(a, b: ^Map_Popup) -> bool {
	return(
		a.screen_x == b.screen_x &&
		a.screen_y == b.screen_y &&
		a.title == b.title &&
		a.subtitle == b.subtitle &&
		slice.equal(a.rows[:], b.rows[:]) \
	)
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

// Summary row for the showcase gallery.
// derive(Json)
Probe_List_Item :: struct {
	id:          string,
	title:       string,
	icon:        string,
	description: string,
}

@(require_results)
probe_list_item_equal :: proc(a, b: ^Probe_List_Item) -> bool {
	return a^ == b^
}

// Full UI state for the currently active showcase.
// derive(Json)
Active_Probe_Snapshot :: struct {
	id:          string,
	title:       string,
	icon:        string,
	description: string,
	controls:    []Control,
	needs_tap:   bool,
	owns_style:  bool,
}

@(require_results)
active_probe_snapshot_equal :: proc(a, b: ^Active_Probe_Snapshot) -> bool {
	return(
		a.id == b.id &&
		a.title == b.title &&
		a.icon == b.icon &&
		a.description == b.description &&
		list_equal(a.controls, b.controls, control_equal) &&
		a.needs_tap == b.needs_tap &&
		a.owns_style == b.owns_style \
	)
}

// Complete serializable snapshot of the Showcase & Tools UI state.
//
// All of it is in one arena, or in temp memory, and is freed with that: no part
// of it is freed on its own.
// derive(Json)
Lab_Snapshot :: struct {
	showcases: [dynamic]Probe_List_Item,
	active:    Maybe(Active_Probe_Snapshot),
	// The Camera popover's controls, independent of the active showcase.
	camera:    []Control,
	// The Level of detail popover's controls, independent of the active
	// showcase.
	lod:       []Control,
	tools:     Tool_State,
	popup:     Maybe(Map_Popup) `json:",omitempty"`,
}

@(require_results)
lab_snapshot_equal :: proc(a, b: ^Lab_Snapshot) -> bool {
	return(
		list_equal(a.showcases[:], b.showcases[:], probe_list_item_equal) &&
		maybe_equal(&a.active, &b.active, active_probe_snapshot_equal) &&
		list_equal(a.camera, b.camera, control_equal) &&
		list_equal(a.lod, b.lod, control_equal) &&
		a.tools == b.tools &&
		maybe_equal(&a.popup, &b.popup, map_popup_equal) \
	)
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
	case mln_style.Value_Object:
		return fmt.aprintf("%d fields", mln_style.sorted_map_len(&v), allocator = allocator)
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
strings_clone :: proc(self: []string, allocator: runtime.Allocator) -> [dynamic]string {
	clone := make([dynamic]string, 0, len(self), allocator)
	for text in self {
		append(&clone, strings.clone(text, allocator))
	}
	return clone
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

@(private = "file")
list_equal :: proc(a, b: []$T, equal: proc(a, b: ^T) -> bool) -> bool {
	if len(a) != len(b) {
		return false
	}
	for &item, i in a {
		if !equal(&item, &b[i]) {
			return false
		}
	}
	return true
}

// Whether both are nil, or neither is and `equal` holds for the values.
@(private = "file")
maybe_equal :: proc(a, b: ^Maybe($T), equal: proc(a, b: ^T) -> bool) -> bool {
	x, has_x := &a.?
	y, has_y := &b.?
	return has_x == has_y && (!has_x || equal(x, y))
}
