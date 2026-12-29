package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// Changes to a style, as values: `Edit`, which `style_apply` makes.

// A change to a style, which `style_apply` makes.
//
// A tree that owns its strings, JSON values and payloads, the strings and JSON
// values from one allocator: free it with `edit_destroy`. Crosses threads.
Edit :: union #no_nil {
	Edit_Add_Layer,
	Edit_Remove_Layer,
	Edit_Move_Layer,
	// Replaces the layer with the layer's id.
	Layer,
	Edit_Set_Layer_Property,
	Edit_Set_Layer_Filter,
	Edit_Set_Layer_Zoom_Range,
	Edit_Set_Layer_Visibility,
	Light,
	Edit_Set_Sky,
	Edit_Set_Terrain,
	Projection,
	Edit_Set_Member,
	// Sets the style's default transition, its root `transition`.
	Property_Transition,
	Host_Transition_Settings,
	Edit_Set_Global_State,
	// Replaces the defaults that the style's root `state` gives, and sets
	// every global state value to its new default, as a style that loads
	// with this `state` would.
	Global_State_Map,
	// Adds an image, replacing the image with its id. Strong.
	^Style_Image,
	Edit_Remove_Image,
	// A sprite's images, each replacing the image with its id. Each element
	// is Strong.
	[dynamic]^Style_Image,
	Edit_Add_Source,
	Edit_Remove_Source,
	Edit_Set_Source_Description,
	Edit_Set_Source_Common,
	Edit_Update_Source,
}

// Adds `layer` below the layer `before`, or on top when `before` is nil or
// names no layer.
Edit_Add_Layer :: struct {
	layer:  Layer, // Owned.
	before: Maybe(string), // Owned.
}

Edit_Remove_Layer :: distinct string

// Moves the layer `id` below the layer `before`, or on top when `before` is
// nil or names no layer. A move below itself changes nothing.
Edit_Move_Layer :: struct {
	id:     string, // Owned.
	before: Maybe(string), // Owned.
}

// Sets a layer type's property, `<name>-transition`, `filter`, `minzoom`,
// `maxzoom`, `visibility`, `source`, `source-layer` or an extension member
// from a style JSON value; null resets the ones that have a default, and
// unsets an extension member.
Edit_Set_Layer_Property :: struct {
	layer: string, // Owned.
	name:  string, // Owned.
	value: serde_json.Value, // Owned.
}

Edit_Set_Layer_Filter :: struct {
	layer:  string, // Owned.
	filter: Filter, // Owned.
}

Edit_Set_Layer_Zoom_Range :: struct {
	layer: string, // Owned.
	min:   f64,
	max:   f64,
}

Edit_Set_Layer_Visibility :: struct {
	layer:      string, // Owned.
	visibility: Visibility_Type,
}

// Sets the sky; nil removes it.
Edit_Set_Sky :: struct {
	sky: Maybe(Sky), // Owned.
}

// Sets the terrain; nil removes it. Fails with `.Invalid_Argument` if the
// terrain's exaggeration is below 0 or not finite, or its source is in the
// style and isn't a `raster-dem` source.
Edit_Set_Terrain :: struct {
	terrain: Maybe(Terrain), // Owned.
}

// Sets the extension member `name` of the style's root from a style JSON
// value; null unsets it. Fails with `.Invalid_Argument` for a value that the
// registry's member of the name doesn't take.
Edit_Set_Member :: struct {
	name:  string, // Owned.
	value: serde_json.Value, // Owned.
}

// Sets a value that `global-state` expressions read. Null resets it to the
// default that the style's `state` gives.
Edit_Set_Global_State :: struct {
	name:  string, // Owned.
	value: Feature_Value, // Owned.
}

// Removes the image with this id; an id the style lacks is logged.
Edit_Remove_Image :: distinct string

// Adds the source last. Fails when a layer that names its id can't draw a
// source of its kind.
Edit_Add_Source :: distinct Source

Edit_Remove_Source :: distinct string

// Gives the source `id` the description a load of it found: nil for one
// that found nothing. The load is the source's `instance` with its data's
// `load`; once the source moved on from that load, this changes nothing.
Edit_Set_Source_Description :: struct {
	id:          string, // Owned.
	instance:    Source_Instance,
	load:        u64,
	description: Erased_Description, // Strong; may be nil.
}

// Sets the members every source has.
Edit_Set_Source_Common :: struct {
	id:     string, // Owned.
	common: Source_Common,
}

// Changes the data of the source `id` as `update` says. A source type makes
// the updates its sources take, such as `geo_json_source_type_set_url`;
// `edit_update_source` makes one from a change to a source's data.
Edit_Update_Source :: struct {
	id:     string, // Owned.
	update: Source_Update, // Owned.
}

// What `Edit_Update_Source` does to a source: it returns the source with
// new data, made by `source_with_data`, or nil if it changes nothing, or
// fails, as for a source of a type it doesn't update.
//
// Run it once with `support.task_run(&update, &call)`, where `call.source` is
// the source; the task writes `call.updated` or `call.err`. Crosses threads.
Source_Update :: support.Task(^Source_Update_Call)

// The argument and results of a `Source_Update`.
@(private)
Source_Update_Call :: struct {
	// The source the update changes. Borrowed: valid for the call.
	source:  ^Source,
	// The source with new data, which the caller owns (free it with
	// `source_destroy`); nil when the update changes nothing.
	updated: Maybe(Source),
	// Its text lives in temp memory.
	err:     Error,
}

@(private = "file")
delete_maybe_string :: proc(s: Maybe(string), allocator: runtime.Allocator) {
	if text, ok := s.?; ok {
		delete(text, allocator)
	}
}

// Frees what the variant holds, its strings and JSON values from `allocator`,
// and leaves `e` an `Edit_Remove_Layer` of the empty string.
edit_destroy :: proc(e: ^Edit, allocator := context.allocator) {
	switch &v in e {
	case Edit_Add_Layer:
		layer_destroy(&v.layer)
		delete_maybe_string(v.before, allocator)
	case Edit_Remove_Layer:
		delete(string(v), allocator)
	case Edit_Move_Layer:
		delete(v.id, allocator)
		delete_maybe_string(v.before, allocator)
	case Layer:
		layer_destroy(&v)
	case Edit_Set_Layer_Property:
		delete(v.layer, allocator)
		delete(v.name, allocator)
		serde_json.value_destroy(&v.value, allocator)
	case Edit_Set_Layer_Filter:
		delete(v.layer, allocator)
		filter_destroy(&v.filter)
	case Edit_Set_Layer_Zoom_Range:
		delete(v.layer, allocator)
	case Edit_Set_Layer_Visibility:
		delete(v.layer, allocator)
	case Light:
		light_properties_destroy(&v.properties, allocator)
	case Edit_Set_Sky:
		if sky, ok := &v.sky.?; ok {
			sky_properties_destroy(&sky.properties, allocator)
		}
	case Edit_Set_Terrain:
		if terrain, ok := &v.terrain.?; ok {
			terrain_destroy(terrain)
		}
	case Projection:
		projection_destroy(&v)
	case Edit_Set_Member:
		delete(v.name, allocator)
		serde_json.value_destroy(&v.value, allocator)
	case Property_Transition, Host_Transition_Settings:
	case Edit_Set_Global_State:
		delete(v.name, allocator)
		feature_value_destroy(&v.value, allocator)
	case Global_State_Map:
		// Destroyed as a value, which frees the keys and values of a map
		// without drop procs too.
		state := Feature_Value(v)
		feature_value_destroy(&state, allocator)
	case ^Style_Image:
		support.arc_release(v)
	case Edit_Remove_Image:
		delete(string(v), allocator)
	case [dynamic]^Style_Image:
		for image in v {
			support.arc_release(image)
		}
		delete(v)
	case Edit_Add_Source:
		source_destroy((^Source)(&v))
	case Edit_Remove_Source:
		delete(string(v), allocator)
	case Edit_Set_Source_Description:
		delete(v.id, allocator)
		support.arc_release(v.description)
	case Edit_Set_Source_Common:
		delete(v.id, allocator)
	case Edit_Update_Source:
		delete(v.id, allocator)
		support.task_discard(&v.update)
	}
	e^ = Edit_Remove_Layer("")
}

// The edit that changes the data of the source `id`, a `T` source: `change`
// changes a copy of the data and returns whether it changed anything. It
// fails with `.Invalid_Argument` for a source of another type, which isn't
// `kind`, as in `source "water" is not a GeoJSON source`.
//
// Takes ownership of `captured`, what `change` captures; `release` (nil when
// that owns nothing) frees it after `change` runs or when the edit is destroyed
// unrun. What `change` puts in the data comes from the allocator that the
// data's options store. Copies `id` into memory from `allocator`; `kind` is a
// constant. Free the result with `edit_destroy`.
@(require_results)
edit_update_source :: proc(
	$T: typeid,
	id: string,
	kind: string,
	captured: $D,
	change: proc(captured: ^D, data: ^Source_Data(T)) -> bool,
	release: proc(captured: ^D) = nil,
	allocator := context.allocator,
) -> Edit {
	Update :: struct {
		captured: D,
		kind:     string, // Borrowed: a constant.
		change:   proc(captured: ^D, data: ^Source_Data(T)) -> bool,
		release:  proc(captured: ^D),
	}
	update :: proc(self: ^Update, call: ^Source_Update_Call) {
		data := source_data_recover(T, call.source)
		if data == nil {
			call.err = error_invalid_argumentf("source \"%s\" is not %s", source_id(call.source), self.kind)
			return
		}
		// The new data comes from the allocator of the data it replaces, as
		// the edit may come from another thread's.
		source_allocator := data.arc.allocator
		changed := source_data_clone(data, source_allocator)
		if self.change(&self.captured, &changed) {
			call.updated = source_with_data(call.source, changed, source_allocator)
		} else {
			source_data_destroy(&changed)
		}
	}
	return Edit_Update_Source {
		id = strings.clone(id, allocator),
		update = support.task_make(Update{captured, kind, change, release}, update, proc(self: ^Update) {
				if self.release != nil {
					self.release(&self.captured)
				}
			}, allocator),
	}
}
