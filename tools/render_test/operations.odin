package mln_tools_render_test

// The operations of a test's `metadata.test.operations`: each a JSON array of
// the operation's name and its arguments, run in order before the test's image
// or query.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// The camera fields an operation sets.
Camera :: struct {
	center:          Maybe(mln_style.Lat_Lng),
	center_altitude: Maybe(f64),
	zoom:            Maybe(f64),
	bearing:         Maybe(f64),
	pitch:           Maybe(f64),
	roll:            Maybe(f64),
	// The vertical field of view, in degrees.
	fov:             Maybe(f64),
}

// The feature whose state an operation sets, reads or removes, or with no id,
// every feature of the source (layer). It owns its strings, from the allocator
// that `feature_selector_clone` and `feature_selector_destroy` take.
Feature_Selector :: struct {
	source:       string, // Owned.
	source_layer: Maybe(string), // Owned.
	id:           Maybe(string), // Owned.
}

// Returns memory from `allocator`; free it with `feature_selector_destroy`.
@(require_results)
feature_selector_clone :: proc(self: ^Feature_Selector, allocator := context.allocator) -> Feature_Selector {
	return {
		source = strings.clone(self.source, allocator),
		source_layer = maybe_string_clone(self.source_layer, allocator),
		id = maybe_string_clone(self.id, allocator),
	}
}

// Frees what `self` owns, which came from `allocator`.
feature_selector_destroy :: proc(self: ^Feature_Selector, allocator := context.allocator) {
	delete(self.source, allocator)
	maybe_string_destroy(&self.source_layer, allocator)
	maybe_string_destroy(&self.id, allocator)
	self^ = {}
}

@(require_results)
feature_selector_equal :: proc(a, b: ^Feature_Selector) -> bool {
	return a.source == b.source && a.source_layer == b.source_layer && a.id == b.id
}

// A style to load: a URL, or a style's JSON. It owns its text, from the
// allocator that `style_source_clone` and `style_source_destroy` take.
Style_Source :: union #no_nil {
	Style_Source_Url,
	Style_Source_Json,
}
Style_Source_Url :: distinct string
Style_Source_Json :: distinct string

// Returns memory from `allocator`; free it with `style_source_destroy`.
@(require_results)
style_source_clone :: proc(self: ^Style_Source, allocator := context.allocator) -> Style_Source {
	switch text in self {
	case Style_Source_Url:
		return Style_Source_Url(strings.clone(string(text), allocator))
	case Style_Source_Json:
		return Style_Source_Json(strings.clone(string(text), allocator))
	}
	return {}
}

// Frees what `self` owns, which came from `allocator`.
style_source_destroy :: proc(self: ^Style_Source, allocator := context.allocator) {
	switch text in self {
	case Style_Source_Url:
		delete(string(text), allocator)
	case Style_Source_Json:
		delete(string(text), allocator)
	}
	self^ = {}
}

@(require_results)
style_source_equal :: proc(a, b: ^Style_Source) -> bool {
	return a^ == b^
}

// An operation of a test. A value tree on the allocator that `operation_clone`
// and `operation_destroy` take.
Operation :: union #no_nil {
	Operation_Wait,
	Operation_Idle,
	Operation_Ease_To,
	Operation_Sleep,
	Operation_Add_Image,
	Operation_Remove_Image,
	Operation_Set_Style,
	Operation_Set_Camera,
	Operation_Set_Padding,
	Operation_Set_Center_Clamped_To_Ground,
	Operation_Set_Filter,
	Operation_Set_Layer_Zoom_Range,
	Operation_Set_Layer_Property,
	Operation_Set_Light,
	Operation_Set_Terrain,
	Operation_Add_Layer,
	Operation_Remove_Layer,
	Operation_Add_Source,
	Operation_Remove_Source,
	Operation_Set_Global_State_Property,
	Operation_Set_Feature_State,
	Operation_Get_Feature_State,
	Operation_Remove_Feature_State,
	Operation_Set_Tile_Lod_Zoom_Shift,
	Operation_Resize,
}

// Waits until the view is loaded, and in a continuous map, with a duration,
// first moves the map's clock on by it.
Operation_Wait :: struct {
	duration: Maybe(time.Duration),
}

// Waits until the view is loaded, after which the map may fade (see
// `Test_Options.fade_duration`).
Operation_Idle :: struct {}

// Sets the viewport's padding, if given, and then eases the camera to the
// fields it sets over the duration.
Operation_Ease_To :: struct {
	camera:   Camera,
	padding:  Maybe(mln_engine.Edge_Insets),
	duration: time.Duration,
}

// Lets the map run for the duration: a continuous map's clock moves on by it. A
// still image waits for all it shows, which a sleep doesn't change.
Operation_Sleep :: distinct time.Duration

// `addImage`, `updateImage`: adds or replaces a style image from an image file
// of the test's assets.
Operation_Add_Image :: struct {
	name:        string, // Owned.
	path:        string, // Owned.
	pixel_ratio: f32,
	sdf:         bool,
}

Operation_Remove_Image :: distinct string // Owned.

Operation_Set_Style :: struct {
	source: Style_Source, // Owned.
}

// `setCenter`, `setZoom`, `setBearing`, `setPitch`, `setRoll`,
// `setCenterElevation`, `setVerticalFieldOfView`.
Operation_Set_Camera :: distinct Camera

// Sets the viewport's padding, keeping the center.
Operation_Set_Padding :: distinct mln_engine.Edge_Insets

Operation_Set_Center_Clamped_To_Ground :: distinct bool

Operation_Set_Filter :: struct {
	layer:  string, // Owned.
	filter: serde_json.Value, // Owned.
}

Operation_Set_Layer_Zoom_Range :: struct {
	layer: string, // Owned.
	min:   f64,
	max:   f64,
}

// `setPaintProperty`, `setLayoutProperty`.
Operation_Set_Layer_Property :: struct {
	layer: string, // Owned.
	name:  string, // Owned.
	value: serde_json.Value, // Owned.
}

Operation_Set_Light :: struct {
	light: serde_json.Value, // Owned.
}

// Sets the terrain, or with `null` removes it.
Operation_Set_Terrain :: struct {
	terrain: serde_json.Value, // Owned.
}

Operation_Add_Layer :: struct {
	layer:  serde_json.Value, // Owned.
	before: Maybe(string), // Owned.
}

Operation_Remove_Layer :: distinct string // Owned.

Operation_Add_Source :: struct {
	id:     string, // Owned.
	source: serde_json.Value, // Owned.
}

Operation_Remove_Source :: distinct string // Owned.

Operation_Set_Global_State_Property :: struct {
	name:  string, // Owned.
	value: serde_json.Value, // Owned.
}

Operation_Set_Feature_State :: struct {
	feature: Feature_Selector, // Owned.
	state:   mln_style.Property_Map, // Owned.
}

Operation_Get_Feature_State :: struct {
	feature: Feature_Selector, // Owned.
}

// Removes the state's `key`, or all of it.
Operation_Remove_Feature_State :: struct {
	feature: Feature_Selector, // Owned.
	key:     Maybe(string), // Owned.
}

// Adds zoom levels to the map's zoom for picking the tiles' detail.
Operation_Set_Tile_Lod_Zoom_Shift :: distinct f64

// Resizes the map and its render target to logical pixels.
Operation_Resize :: distinct mln_style.Size

// Returns memory from `allocator`; free it with `operation_destroy`.
@(require_results)
operation_clone :: proc(self: ^Operation, allocator := context.allocator) -> Operation {
	switch &x in self {
	case Operation_Wait,
	     Operation_Idle,
	     Operation_Ease_To,
	     Operation_Sleep,
	     Operation_Set_Camera,
	     Operation_Set_Padding,
	     Operation_Set_Center_Clamped_To_Ground,
	     Operation_Set_Tile_Lod_Zoom_Shift,
	     Operation_Resize:
		return self^
	case Operation_Add_Image:
		return Operation_Add_Image {
			name = strings.clone(x.name, allocator),
			path = strings.clone(x.path, allocator),
			pixel_ratio = x.pixel_ratio,
			sdf = x.sdf,
		}
	case Operation_Remove_Image:
		return Operation_Remove_Image(strings.clone(string(x), allocator))
	case Operation_Set_Style:
		return Operation_Set_Style{style_source_clone(&x.source, allocator)}
	case Operation_Set_Filter:
		return Operation_Set_Filter{strings.clone(x.layer, allocator), serde_json.value_clone(x.filter, allocator)}
	case Operation_Set_Layer_Zoom_Range:
		return Operation_Set_Layer_Zoom_Range{strings.clone(x.layer, allocator), x.min, x.max}
	case Operation_Set_Layer_Property:
		return Operation_Set_Layer_Property {
			strings.clone(x.layer, allocator),
			strings.clone(x.name, allocator),
			serde_json.value_clone(x.value, allocator),
		}
	case Operation_Set_Light:
		return Operation_Set_Light{serde_json.value_clone(x.light, allocator)}
	case Operation_Set_Terrain:
		return Operation_Set_Terrain{serde_json.value_clone(x.terrain, allocator)}
	case Operation_Add_Layer:
		return Operation_Add_Layer{serde_json.value_clone(x.layer, allocator), maybe_string_clone(x.before, allocator)}
	case Operation_Remove_Layer:
		return Operation_Remove_Layer(strings.clone(string(x), allocator))
	case Operation_Add_Source:
		return Operation_Add_Source{strings.clone(x.id, allocator), serde_json.value_clone(x.source, allocator)}
	case Operation_Remove_Source:
		return Operation_Remove_Source(strings.clone(string(x), allocator))
	case Operation_Set_Global_State_Property:
		return Operation_Set_Global_State_Property {
			strings.clone(x.name, allocator),
			serde_json.value_clone(x.value, allocator),
		}
	case Operation_Set_Feature_State:
		return Operation_Set_Feature_State {
			feature_selector_clone(&x.feature, allocator),
			mln_style.value_object_clone(&x.state, allocator),
		}
	case Operation_Get_Feature_State:
		return Operation_Get_Feature_State{feature_selector_clone(&x.feature, allocator)}
	case Operation_Remove_Feature_State:
		return Operation_Remove_Feature_State {
			feature_selector_clone(&x.feature, allocator),
			maybe_string_clone(x.key, allocator),
		}
	}
	return {}
}

// Frees what `self` owns, which came from `allocator`.
operation_destroy :: proc(self: ^Operation, allocator := context.allocator) {
	switch &x in self {
	case Operation_Wait,
	     Operation_Idle,
	     Operation_Ease_To,
	     Operation_Sleep,
	     Operation_Set_Camera,
	     Operation_Set_Padding,
	     Operation_Set_Center_Clamped_To_Ground,
	     Operation_Set_Tile_Lod_Zoom_Shift,
	     Operation_Resize:
	case Operation_Add_Image:
		delete(x.name, allocator)
		delete(x.path, allocator)
	case Operation_Remove_Image:
		delete(string(x), allocator)
	case Operation_Set_Style:
		style_source_destroy(&x.source, allocator)
	case Operation_Set_Filter:
		delete(x.layer, allocator)
		serde_json.value_destroy(&x.filter, allocator)
	case Operation_Set_Layer_Zoom_Range:
		delete(x.layer, allocator)
	case Operation_Set_Layer_Property:
		delete(x.layer, allocator)
		delete(x.name, allocator)
		serde_json.value_destroy(&x.value, allocator)
	case Operation_Set_Light:
		serde_json.value_destroy(&x.light, allocator)
	case Operation_Set_Terrain:
		serde_json.value_destroy(&x.terrain, allocator)
	case Operation_Add_Layer:
		serde_json.value_destroy(&x.layer, allocator)
		maybe_string_destroy(&x.before, allocator)
	case Operation_Remove_Layer:
		delete(string(x), allocator)
	case Operation_Add_Source:
		delete(x.id, allocator)
		serde_json.value_destroy(&x.source, allocator)
	case Operation_Remove_Source:
		delete(string(x), allocator)
	case Operation_Set_Global_State_Property:
		delete(x.name, allocator)
		serde_json.value_destroy(&x.value, allocator)
	case Operation_Set_Feature_State:
		feature_selector_destroy(&x.feature, allocator)
		mln_style.value_object_destroy(&x.state, allocator)
	case Operation_Get_Feature_State:
		feature_selector_destroy(&x.feature, allocator)
	case Operation_Remove_Feature_State:
		feature_selector_destroy(&x.feature, allocator)
		maybe_string_destroy(&x.key, allocator)
	}
	self^ = {}
}

@(require_results)
operation_equal :: proc(a, b: ^Operation) -> bool {
	switch &x in a {
	case Operation_Wait:
		y, ok := b.(Operation_Wait)
		return ok && x == y
	case Operation_Idle:
		_, ok := b.(Operation_Idle)
		return ok
	case Operation_Ease_To:
		y, ok := b.(Operation_Ease_To)
		return ok && x.camera == y.camera && x.padding == y.padding && x.duration == y.duration
	case Operation_Sleep:
		y, ok := b.(Operation_Sleep)
		return ok && x == y
	case Operation_Add_Image:
		y, ok := b.(Operation_Add_Image)
		return ok && x == y
	case Operation_Remove_Image:
		y, ok := b.(Operation_Remove_Image)
		return ok && x == y
	case Operation_Set_Style:
		y, ok := &b.(Operation_Set_Style)
		return ok && style_source_equal(&x.source, &y.source)
	case Operation_Set_Camera:
		y, ok := b.(Operation_Set_Camera)
		return ok && x == y
	case Operation_Set_Padding:
		y, ok := b.(Operation_Set_Padding)
		return ok && x == y
	case Operation_Set_Center_Clamped_To_Ground:
		y, ok := b.(Operation_Set_Center_Clamped_To_Ground)
		return ok && x == y
	case Operation_Set_Filter:
		y, ok := b.(Operation_Set_Filter)
		return ok && x.layer == y.layer && serde_json.value_equal(x.filter, y.filter)
	case Operation_Set_Layer_Zoom_Range:
		y, ok := b.(Operation_Set_Layer_Zoom_Range)
		return ok && x == y
	case Operation_Set_Layer_Property:
		y, ok := b.(Operation_Set_Layer_Property)
		return ok && x.layer == y.layer && x.name == y.name && serde_json.value_equal(x.value, y.value)
	case Operation_Set_Light:
		y, ok := b.(Operation_Set_Light)
		return ok && serde_json.value_equal(x.light, y.light)
	case Operation_Set_Terrain:
		y, ok := b.(Operation_Set_Terrain)
		return ok && serde_json.value_equal(x.terrain, y.terrain)
	case Operation_Add_Layer:
		y, ok := b.(Operation_Add_Layer)
		return ok && serde_json.value_equal(x.layer, y.layer) && x.before == y.before
	case Operation_Remove_Layer:
		y, ok := b.(Operation_Remove_Layer)
		return ok && x == y
	case Operation_Add_Source:
		y, ok := b.(Operation_Add_Source)
		return ok && x.id == y.id && serde_json.value_equal(x.source, y.source)
	case Operation_Remove_Source:
		y, ok := b.(Operation_Remove_Source)
		return ok && x == y
	case Operation_Set_Global_State_Property:
		y, ok := b.(Operation_Set_Global_State_Property)
		return ok && x.name == y.name && serde_json.value_equal(x.value, y.value)
	case Operation_Set_Feature_State:
		y, ok := &b.(Operation_Set_Feature_State)
		return(
			ok &&
			feature_selector_equal(&x.feature, &y.feature) &&
			mln_style.sorted_map_equal(&x.state, &y.state, mln_style.feature_value_equal) \
		)
	case Operation_Get_Feature_State:
		y, ok := &b.(Operation_Get_Feature_State)
		return ok && feature_selector_equal(&x.feature, &y.feature)
	case Operation_Remove_Feature_State:
		y, ok := &b.(Operation_Remove_Feature_State)
		return ok && feature_selector_equal(&x.feature, &y.feature) && x.key == y.key
	case Operation_Set_Tile_Lod_Zoom_Shift:
		y, ok := b.(Operation_Set_Tile_Lod_Zoom_Shift)
		return ok && x == y
	case Operation_Resize:
		y, ok := b.(Operation_Resize)
		return ok && x == y
	}
	return false
}

// Whether the test goes on when the map rejects the value this operation sets,
// as GL JS does for a property value that doesn't fit.
@(require_results)
operation_ignores_invalid_value :: proc(self: ^Operation) -> bool {
	#partial switch _ in self {
	case Operation_Set_Layer_Property, Operation_Set_Layer_Zoom_Range:
		return true
	}
	return false
}

// Parses `operations`.
//
// Fails for an operation the runner doesn't know, or arguments that don't fit
// it: a test whose operations don't parse can't run. The text lives in temp
// memory. Returns memory from `allocator`: free each operation with
// `operation_destroy`, then the array.
@(private, require_results)
parse_operations :: proc(
	operations: []serde_json.Value,
	allocator := context.allocator,
) -> (
	parsed: [dynamic]Operation,
	err: Maybe(string),
) {
	parsed = make([dynamic]Operation, 0, len(operations), allocator)
	for &operation in operations {
		next, next_err := parse_operation(&operation, allocator)
		if next_err != nil {
			operations_destroy(&parsed, allocator)
			return nil, next_err
		}
		append(&parsed, next)
	}
	return parsed, nil
}

// Frees each operation, which came from `allocator`, and the array, and leaves
// nil.
@(private)
operations_destroy :: proc(operations: ^[dynamic]Operation, allocator: runtime.Allocator) {
	support.destroy_all(operations[:], operation_destroy, allocator)
	delete(operations^)
	operations^ = nil
}

// The JSON of `value`, in temp memory.
@(private = "file", require_results)
json_text :: proc(value: ^serde_json.Value) -> string {
	return serde_json.to_string(value^, context.temp_allocator)
}

// The error text lives in temp memory. Returns memory from `allocator`; free it
// with `operation_destroy`.
@(private = "file", require_results)
parse_operation :: proc(
	operation: ^serde_json.Value,
	allocator := context.allocator,
) -> (
	parsed: Operation,
	err: Maybe(string),
) {
	array, is_array := operation.(serde_json.Array)
	if !is_array || len(array) == 0 {
		return {}, fmt.tprintf("An operation is an array of its name and arguments, not %s", json_text(operation))
	}
	name, is_string := serde_json.value_as_str(array[0])
	if !is_string {
		return {}, fmt.tprintf("An operation's name is a string, not %s", json_text(&array[0]))
	}
	args := Args{name, array[1:]}
	// The operation as it borrows from the JSON and temp memory, which the end
	// copies.
	borrowed: Operation
	switch name {
	case "idle":
		borrowed = Operation_Idle{}
	case "wait":
		wait: Operation_Wait
		if argument := args_optional(&args, 0); argument != nil {
			if text, ok := serde_json.value_as_str(argument^); ok && text == "idle" {
				borrowed = Operation_Idle{}
				break
			}
			wait.duration = args_millis(&args, 0) or_return
		}
		borrowed = wait
	case "sleep":
		// GL JS's harness passes the argument to `setTimeout`, which takes a
		// number's string too.
		length := 3 * time.Second
		if argument := args_optional(&args, 0); argument != nil {
			if text, ok := serde_json.value_as_str(argument^); ok {
				millis, parses := support.parse_f64(text)
				if !parses {
					b := strings.builder_make(context.temp_allocator)
					strings.write_string(&b, "sleep's argument 1 is a number, not ")
					support.write_rust_debug_str(&b, text)
					return {}, strings.to_string(b)
				}
				length = duration(name, millis) or_return
			} else {
				length = args_millis(&args, 0) or_return
			}
		}
		borrowed = Operation_Sleep(length)
	case "addImage", "updateImage":
		options: serde_json.Value
		if argument := args_optional(&args, 2); argument != nil {
			options = argument^
		}
		pixel_ratio, _ := serde_json.value_get(options, "pixelRatio")
		sdf, _ := serde_json.value_get(options, "sdf")
		borrowed = Operation_Add_Image {
			name        = args_string(&args, 0, context.temp_allocator) or_return,
			path        = args_string(&args, 1, context.temp_allocator) or_return,
			pixel_ratio = f32(serde_json.value_as_f64(pixel_ratio) or_else 1.0),
			sdf         = serde_json.value_as_bool(sdf) or_else false,
		}
	case "removeImage":
		borrowed = Operation_Remove_Image(args_string(&args, 0, context.temp_allocator) or_return)
	case "setStyle":
		style := args_value(&args, 0) or_return
		if url, ok := serde_json.value_as_str(style^); ok {
			borrowed = Operation_Set_Style{Style_Source_Url(url)}
		} else {
			borrowed = Operation_Set_Style{Style_Source_Json(json_text(style))}
		}
	case "setCenter":
		borrowed = Operation_Set_Camera {
			center = lat_lng(name, args_value(&args, 0) or_return) or_return,
		}
	case "setPadding":
		borrowed = Operation_Set_Padding(padding(name, args_value(&args, 0) or_return) or_return)
	case "easeTo":
		argument := args_value(&args, 0) or_return
		options, is_object := argument.(serde_json.Object)
		if !is_object {
			return {}, fmt.tprintf("easeTo takes an object of options, not %s", json_text(argument))
		}
		ease := Operation_Ease_To {
			// GL JS's default.
			duration = 500 * time.Millisecond,
		}
		number :: proc(option: ^serde_json.Member) -> (n: f64, err: Maybe(string)) {
			number, ok := serde_json.value_as_f64(option.value)
			if !ok {
				return 0, fmt.tprintf("easeTo's %s is a number, not %s", option.key, json_text(&option.value))
			}
			return number, nil
		}
		for &option in options {
			switch option.key {
			case "center":
				ease.camera.center = lat_lng(name, &option.value) or_return
			case "zoom":
				ease.camera.zoom = number(&option) or_return
			case "bearing":
				ease.camera.bearing = number(&option) or_return
			case "pitch":
				ease.camera.pitch = number(&option) or_return
			case "padding":
				ease.padding = padding(name, &option.value) or_return
			case "duration":
				ease.duration = duration(name, number(&option) or_return) or_return
			case:
				return {}, fmt.tprintf("Unsupported easeTo option: %s", option.key)
			}
		}
		borrowed = ease
	case "setZoom":
		borrowed = Operation_Set_Camera {
			zoom = args_number(&args, 0) or_return,
		}
	case "setBearing":
		borrowed = Operation_Set_Camera {
			bearing = args_number(&args, 0) or_return,
		}
	case "setPitch":
		borrowed = Operation_Set_Camera {
			pitch = args_number(&args, 0) or_return,
		}
	case "setRoll":
		borrowed = Operation_Set_Camera {
			roll = args_number(&args, 0) or_return,
		}
	case "setCenterElevation":
		borrowed = Operation_Set_Camera {
			center_altitude = args_number(&args, 0) or_return,
		}
	case "setVerticalFieldOfView":
		borrowed = Operation_Set_Camera {
			fov = args_number(&args, 0) or_return,
		}
	case "setCenterClampedToGround":
		borrowed = Operation_Set_Center_Clamped_To_Ground(args_boolean(&args, 0) or_return)
	case "setFilter":
		filter: Operation_Set_Filter
		filter.layer = args_string(&args, 0, context.temp_allocator) or_return
		filter.filter = (args_value(&args, 1) or_return)^
		borrowed = filter
	case "setLayerZoomRange":
		borrowed = Operation_Set_Layer_Zoom_Range {
			layer = args_string(&args, 0, context.temp_allocator) or_return,
			min   = args_number(&args, 1) or_return,
			max   = args_number(&args, 2) or_return,
		}
	case "setPaintProperty", "setLayoutProperty":
		borrowed = Operation_Set_Layer_Property {
			layer = args_string(&args, 0, context.temp_allocator) or_return,
			name  = args_string(&args, 1, context.temp_allocator) or_return,
			value = (args_value(&args, 2) or_return)^,
		}
	case "setLight":
		borrowed = Operation_Set_Light{(args_value(&args, 0) or_return)^}
	case "setTerrain":
		terrain: Operation_Set_Terrain
		if argument := args_optional(&args, 0); argument != nil {
			terrain.terrain = argument^
		}
		borrowed = terrain
	case "addLayer":
		layer := Operation_Add_Layer {
			layer = (args_value(&args, 0) or_return)^,
		}
		if args_optional(&args, 1) != nil {
			layer.before = args_string(&args, 1, context.temp_allocator) or_return
		}
		borrowed = layer
	case "removeLayer":
		borrowed = Operation_Remove_Layer(args_string(&args, 0, context.temp_allocator) or_return)
	case "addSource":
		borrowed = Operation_Add_Source {
			id     = args_string(&args, 0, context.temp_allocator) or_return,
			source = (args_value(&args, 1) or_return)^,
		}
	case "removeSource":
		borrowed = Operation_Remove_Source(args_string(&args, 0, context.temp_allocator) or_return)
	case "setGlobalStateProperty":
		borrowed = Operation_Set_Global_State_Property {
			name  = args_string(&args, 0, context.temp_allocator) or_return,
			value = (args_value(&args, 1) or_return)^,
		}
	case "setFeatureState":
		argument := args_value(&args, 1) or_return
		if !serde_json.value_is_object(argument^) {
			return {}, fmt.tprintf("setFeatureState's state is an object, not %s", json_text(argument))
		}
		copied := serde_json.value_clone(argument^, context.temp_allocator)
		converted := mln_style.feature_value_from_json(copied, context.temp_allocator)
		// An object's value is one.
		state, _ := mln_style.feature_value_into_object(converted, context.temp_allocator)
		borrowed = Operation_Set_Feature_State {
			feature = args_feature(&args, 0, context.temp_allocator) or_return,
			state   = state,
		}
	case "getFeatureState":
		borrowed = Operation_Get_Feature_State{args_feature(&args, 0, context.temp_allocator) or_return}
	case "removeFeatureState":
		remove := Operation_Remove_Feature_State {
			feature = args_feature(&args, 0, context.temp_allocator) or_return,
		}
		if args_optional(&args, 1) != nil {
			remove.key = args_string(&args, 1, context.temp_allocator) or_return
		}
		borrowed = remove
	case "setTileLodZoomShift":
		borrowed = Operation_Set_Tile_Lod_Zoom_Shift(args_number(&args, 0) or_return)
	case "resize":
		borrowed = Operation_Resize {
			width  = args_dimension(&args, 0) or_return,
			height = args_dimension(&args, 1) or_return,
		}
	case:
		return {}, fmt.tprintf("Unsupported operation: %s", name)
	}
	return operation_clone(&borrowed, allocator), nil
}

// The arguments of the operation `name`. A stack-built view, never stored.
@(private = "file")
Args :: struct {
	name: string, // Borrowed: valid until the operation is parsed.
	args: []serde_json.Value, // Borrowed: valid until the operation is parsed.
}

// The `[longitude, latitude]` that `name` takes. The error text lives in temp
// memory, as those of the procs below.
@(private = "file", require_results)
lat_lng :: proc(name: string, value: ^serde_json.Value) -> (location: mln_style.Lat_Lng, err: Maybe(string)) {
	coordinate :: proc(value: ^serde_json.Value, i: int) -> (n: f64, ok: bool) {
		return serde_json.value_as_f64(serde_json.value_index_array(value^, i))
	}
	lng, has_lng := coordinate(value, 0)
	lat, has_lat := coordinate(value, 1)
	if !has_lng || !has_lat {
		return {}, fmt.tprintf("%s takes [longitude, latitude], not %s", name, json_text(value))
	}
	made, made_err := mln_style.lat_lng_make(lat, lng)
	if made_err != nil {
		return {}, fmt.tprintf("%s: %s", name, made_err.message)
	}
	return made, nil
}

// The padding that `name` takes: `top`, `bottom`, `left` and `right`, in pixels.
@(private = "file", require_results)
padding :: proc(name: string, value: ^serde_json.Value) -> (insets: mln_engine.Edge_Insets, err: Maybe(string)) {
	side :: proc(name: string, value: ^serde_json.Value, side: string) -> (n: f64, err: Maybe(string)) {
		pixels, ok := serde_json.value_as_f64(serde_json.value_index(value^, side))
		if !ok {
			return 0, fmt.tprintf("%s's padding has no %s: %s", name, side, json_text(value))
		}
		return pixels, nil
	}
	insets.top = side(name, value, "top") or_return
	insets.left = side(name, value, "left") or_return
	insets.bottom = side(name, value, "bottom") or_return
	insets.right = side(name, value, "right") or_return
	return insets, nil
}

// `millis` milliseconds, which `name` takes.
@(private = "file", require_results)
duration :: proc(name: string, millis: f64) -> (length: time.Duration, err: Maybe(string)) {
	converted, ok := support.duration_try_from_secs_f64(millis / 1000.0)
	if !ok {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, name)
		strings.write_string(&b, " takes a number of milliseconds, not ")
		support.write_rust_display_f64(&b, millis)
		return 0, strings.to_string(b)
	}
	return converted, nil
}

// Argument `i`, borrowed from the arguments; nil when there is none.
@(private = "file", require_results)
args_optional :: proc(self: ^Args, i: int) -> ^serde_json.Value {
	return &self.args[i] if i < len(self.args) else nil
}

// Argument `i`, borrowed from the arguments.
@(private = "file", require_results)
args_value :: proc(self: ^Args, i: int) -> (value: ^serde_json.Value, err: Maybe(string)) {
	if value = args_optional(self, i); value == nil {
		return nil, fmt.tprintf("%s needs an argument %d", self.name, i + 1)
	}
	return value, nil
}

@(private = "file", require_results)
args_number :: proc(self: ^Args, i: int) -> (n: f64, err: Maybe(string)) {
	value := args_value(self, i) or_return
	number, ok := serde_json.value_as_f64(value^)
	if !ok {
		return 0, fmt.tprintf("%s's argument %d is a number, not %s", self.name, i + 1, json_text(value))
	}
	return number, nil
}

// A number of pixels, at least 1.
@(private = "file", require_results)
args_dimension :: proc(self: ^Args, i: int) -> (n: u32, err: Maybe(string)) {
	value := args_value(self, i) or_return
	number, ok := serde_json.value_as_u64(value^)
	if !ok || number == 0 || number > u64(max(u32)) {
		return 0, fmt.tprintf("%s's argument %d is a positive integer, not %s", self.name, i + 1, json_text(value))
	}
	return u32(number), nil
}

// A number of milliseconds.
@(private = "file", require_results)
args_millis :: proc(self: ^Args, i: int) -> (length: time.Duration, err: Maybe(string)) {
	return duration(self.name, args_number(self, i) or_return)
}

// A copy of argument `i`, from `allocator`.
@(private = "file", require_results)
args_string :: proc(self: ^Args, i: int, allocator := context.allocator) -> (s: string, err: Maybe(string)) {
	value := args_value(self, i) or_return
	text, ok := serde_json.value_as_str(value^)
	if !ok {
		return "", fmt.tprintf("%s's argument %d is a string, not %s", self.name, i + 1, json_text(value))
	}
	return strings.clone(text, allocator), nil
}

@(private = "file", require_results)
args_boolean :: proc(self: ^Args, i: int) -> (b: bool, err: Maybe(string)) {
	value := args_value(self, i) or_return
	flag, ok := serde_json.value_as_bool(value^)
	if !ok {
		return false, fmt.tprintf("%s's argument %d is a boolean, not %s", self.name, i + 1, json_text(value))
	}
	return flag, nil
}

// The feature of a feature state operation: `{source, sourceLayer, id}`. Returns
// memory from `allocator`; free it with `feature_selector_destroy`.
@(private = "file", require_results)
args_feature :: proc(
	self: ^Args,
	i: int,
	allocator := context.allocator,
) -> (
	feature: Feature_Selector,
	err: Maybe(string),
) {
	// The string `key`, borrowed; nil for one that is missing or null.
	string_field :: proc(
		self: ^Args,
		value: ^serde_json.Value,
		key: string,
	) -> (
		s: Maybe(string),
		err: Maybe(string),
	) {
		field := serde_json.value_index(value^, key)
		if field == nil {
			return nil, nil
		}
		text, ok := serde_json.value_as_str(field)
		if !ok {
			return nil, fmt.tprintf("%s's %s is a string, not %s", self.name, key, json_text(&field))
		}
		return text, nil
	}

	value := args_value(self, i) or_return
	borrowed: Feature_Selector
	id := serde_json.value_index(value^, "id")
	#partial switch x in id {
	case nil:
	case string:
		borrowed.id = x
	case:
		n, ok := serde_json.value_as_u64(id)
		if !ok {
			return {}, fmt.tprintf("%s's id is a string or an unsigned integer, not %s", self.name, json_text(&id))
		}
		borrowed.id = fmt.tprintf("%d", n)
	}
	source, ok := (string_field(self, value, "source") or_return).?
	if !ok {
		return {}, fmt.tprintf("%s needs a source", self.name)
	}
	borrowed.source = source
	borrowed.source_layer = string_field(self, value, "sourceLayer") or_return
	return feature_selector_clone(&borrowed, allocator), nil
}
