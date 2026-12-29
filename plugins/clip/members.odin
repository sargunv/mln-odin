package mln_plugins_clip

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// Style layer type name (`"type": "org.maplibre.mlnrs.plugin.clip"`).
LAYER_TYPE :: "org.maplibre.mlnrs.plugin.clip"

// Layer extension member listing the target layer IDs to clip.
CLIP_LAYERS_MEMBER :: "org.maplibre.mlnrs.plugin:clip-layers"

// Optional layer extension member selecting `"exclude"` (default) or
// `"include"` clipping mode.
CLIP_MODE_MEMBER :: "org.maplibre.mlnrs.plugin:clip-mode"

// Parsed value of `org.maplibre.mlnrs.plugin:clip-layers`: target layer IDs in
// style order with duplicates removed. Free with `clip_layers_destroy`.
Clip_Layers :: struct {
	ids: [dynamic]string, // Owned, strings too, by the array's allocator.
}

// Returns memory from `allocator`; free with `clip_layers_destroy`.
@(require_results)
clip_layers_clone :: proc(layers: ^Clip_Layers, allocator := context.allocator) -> Clip_Layers {
	ids := make([dynamic]string, 0, len(layers.ids), allocator)
	for id in layers.ids {
		append(&ids, strings.clone(id, allocator))
	}
	return {ids}
}

clip_layers_destroy :: proc(layers: ^Clip_Layers) {
	for id in layers.ids {
		delete(id, layers.ids.allocator)
	}
	delete(layers.ids)
	layers^ = {}
}

@(require_results)
clip_layers_equal :: proc(a, b: ^Clip_Layers) -> bool {
	return slice.equal(a.ids[:], b.ids[:])
}

// Parsed value of `org.maplibre.mlnrs.plugin:clip-mode`.
// derive(Debug)
Clip_Mode :: enum u8 {
	// Remove portions of target features inside the clip geometry (default).
	Exclude = 0,
	// Keep only portions of target features inside the clip geometry.
	Include = 1,
}

@(private, require_results)
clip_mode_from_byte :: proc(byte_: u8) -> (mode: Clip_Mode, ok: bool) {
	switch byte_ {
	case 0:
		return .Exclude, true
	case 1:
		return .Include, true
	}
	return {}, false
}

@(private)
Clip_Layers_Member :: struct {}

// The type of `Clip_Layers_Member`, which `register` adds. It owns nothing, so
// `destroy` is nil.
@(private, rodata)
clip_layers_member_type := mln_plugin.Style_Member_Type(Clip_Layers_Member) {
	name  = CLIP_LAYERS_MEMBER,
	place = clip_layers_member_place,
	parse = clip_layers_member_parse,
}

@(private = "file")
clip_layers_member_place :: proc(member: ^Clip_Layers_Member) -> mln_plugin.Member_Place {
	return .Layer
}

// Returns a `Clip_Layers` erased in memory from `allocator`; free with
// `support.erased_destroy`.
@(private = "file")
clip_layers_member_parse :: proc(
	member: ^Clip_Layers_Member,
	json_: string,
	cx: ^mln_plugin.Expr_Compile_Cx,
	allocator: runtime.Allocator,
) -> (
	value: support.Erased,
	err: mln_plugin.Error,
) {
	document, json_err := serde_json.from_str(json_, context.temp_allocator)
	if json_err != nil {
		return {}, mln_plugin.error_invalid_argumentf("invalid JSON: %s", serde_json.error_text(json_err))
	}
	items, ok := document.(serde_json.Array)
	if !ok {
		return {}, mln_plugin.error_invalid_argument("'" + CLIP_LAYERS_MEMBER + "' must be a non-empty array of layer IDs")
	}
	if len(items) == 0 {
		return {}, mln_plugin.error_invalid_argument("'" + CLIP_LAYERS_MEMBER + "' must contain at least one target layer ID")
	}
	layers := Clip_Layers{make([dynamic]string, 0, len(items), allocator)}
	defer if err != nil {
		clip_layers_destroy(&layers)
	}
	for item in items {
		id, is_string := item.(string)
		if !is_string {
			return {}, mln_plugin.error_invalid_argument("'" + CLIP_LAYERS_MEMBER + "' entries must be strings")
		}
		if len(id) == 0 {
			return {}, mln_plugin.error_invalid_argument("'" + CLIP_LAYERS_MEMBER + "' entries must not be empty")
		}
		if !slice.contains(layers.ids[:], id) {
			append(&layers.ids, strings.clone(id, allocator))
		}
	}
	return support.erased_make(layers, clip_layers_destroy, allocator), nil
}

@(private)
Clip_Mode_Member :: struct {}

// The type of `Clip_Mode_Member`, which `register` adds. It owns nothing, so
// `destroy` is nil.
@(private, rodata)
clip_mode_member_type := mln_plugin.Style_Member_Type(Clip_Mode_Member) {
	name  = CLIP_MODE_MEMBER,
	place = clip_mode_member_place,
	parse = clip_mode_member_parse,
}

@(private = "file")
clip_mode_member_place :: proc(member: ^Clip_Mode_Member) -> mln_plugin.Member_Place {
	return .Layer
}

// Returns a `Clip_Mode` erased in memory from `allocator`; free with
// `support.erased_destroy`.
@(private = "file")
clip_mode_member_parse :: proc(
	member: ^Clip_Mode_Member,
	json_: string,
	cx: ^mln_plugin.Expr_Compile_Cx,
	allocator: runtime.Allocator,
) -> (
	value: support.Erased,
	err: mln_plugin.Error,
) {
	document, json_err := serde_json.from_str(json_, context.temp_allocator)
	if json_err != nil {
		return {}, mln_plugin.error_invalid_argumentf("invalid JSON: %s", serde_json.error_text(json_err))
	}
	switch document.(string) or_else "" {
	case "exclude":
		return support.erased_make(Clip_Mode.Exclude, nil, allocator), nil
	case "include":
		return support.erased_make(Clip_Mode.Include, nil, allocator), nil
	}
	return {}, mln_plugin.error_invalid_argument("'" + CLIP_MODE_MEMBER + "' must be \"exclude\" or \"include\"")
}

// Data-only geometry layer plugin for `org.maplibre.mlnrs.plugin.clip`.
//
// Draws nothing of its own; its `source`, `source-layer`, `filter`,
// `minzoom`/`maxzoom`, and `visibility` define the clipping geometry consumed
// by `Clip_Transform`.
Clip_Layer_Plugin :: struct {}

@(private = "file")
Clip_Layer_Instance :: struct {}

@(private = "file", rodata)
clip_layer_instance_type := mln_plugin.Layer_Instance_Type(Clip_Layer_Instance, struct {}) {
	evaluate = clip_layer_instance_evaluate,
}

@(private = "file")
clip_layer_instance_evaluate :: proc(
	instance: ^Clip_Layer_Instance,
	cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	return {}
}

// The type of `Clip_Layer_Plugin`, which `register` adds. It owns nothing, so
// `destroy` is nil. Not written after start.
@(private)
clip_layer_plugin_type := mln_plugin.Layer_Plugin_Type(Clip_Layer_Plugin, Clip_Layer_Instance, struct {}) {
	instance_type   = &clip_layer_instance_type,
	desc            = clip_layer_plugin_desc,
	create_instance = clip_layer_plugin_create_instance,
}

@(private = "file")
clip_layer_plugin_desc :: proc(plugin: ^Clip_Layer_Plugin) -> mln_plugin.Layer_Desc {
	return {name = LAYER_TYPE, input = .Geometry_Data}
}

@(private = "file")
clip_layer_plugin_create_instance :: proc(
	plugin: ^Clip_Layer_Plugin,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Clip_Layer_Instance,
	err: mln_plugin.Error,
) {
	return {}, nil
}
