// Package mln_examples_custom_layer registers a custom layer plugin,
// `org.example.dot`, written with `mln_plugin`, beside the built-in types and
// `mln_ngon`'s `org.maplibre.mlnrs.plugin.ngon`, and parses a style that has a
// layer of each.
package mln_examples_custom_layer

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_ngon "mln:plugins/ngon"
import mln_style "mln:style"
import "mln:support"

// The entry is what `property_desc_paint_data_driven("dot-radius", "radius",
// Property_Default_Float(4.0))` returns, written out (a float transitions by
// default).
@(private = "file")
dot_properties := [?]mln_plugin.Property_Desc {
	{
		name = "dot-radius",
		scope = .Paint,
		data_driven = true,
		paint_lays_out = false,
		attribute_name = "radius",
		default = mln_plugin.Property_Default_Float(4.0),
		transitions = true,
	},
}

// Custom layer plugin for `org.example.dot`: a layer of a geometry source
// with one data-driven paint property.
@(private)
Dot_Plugin :: struct {}

// Render-thread instance for `Dot_Plugin`, which draws nothing.
@(private)
Dot_Instance :: struct {}

// What the engine calls for `Dot_Plugin`, which `registry` adds. The plugin
// owns nothing, so it has no `destroy`.
@(private)
dot_plugin_type := mln_plugin.Layer_Plugin_Type(Dot_Plugin, Dot_Instance, struct {}) {
	instance_type       = &dot_instance_type,
	desc                = dot_plugin_desc,
	create_instance     = dot_plugin_create_instance,
	build_tile_geometry = dot_plugin_build_tile_geometry,
}

@(private = "file")
dot_plugin_desc :: proc(plugin: ^Dot_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = "org.example.dot",
		input = .Geometry_Tiles,
		tile_order = .By_Id,
		terrain_mode = .Flat,
		is_volume = false,
		reports_content_elevation = false,
		reads_style_images = false,
		participates_in_placement = false,
		properties = dot_properties[:],
	}
}

@(private = "file")
dot_plugin_create_instance :: proc(
	plugin: ^Dot_Plugin,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Dot_Instance,
	err: mln_plugin.Error,
) {
	return {}, nil
}

@(private = "file")
dot_plugin_build_tile_geometry :: proc(
	plugin: ^Dot_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	points := make([dynamic][2]i16)
	defer delete(points)
	feature_count := mln_plugin.tile_build_cx_feature_count(cx)
	for i in 0 ..< feature_count {
		info := mln_plugin.tile_build_cx_load_feature(cx, i) or_return
		defer mln_plugin.loaded_feature_info_destroy(&info)
		for ring_idx in 0 ..< info.ring_count {
			ring := mln_plugin.tile_build_cx_feature_ring(cx, ring_idx)
			if ring == nil {
				continue
			}
			append(&points, ..ring)
		}
		mln_plugin.tile_build_cx_populate_binders(cx, len(points)) or_return
		mln_plugin.tile_build_cx_index_current_feature(cx) or_return
	}
	if len(points) != 0 {
		_ = mln_plugin.tile_geometry_builder_add_vertices(
			out,
			slice.to_bytes(points[:]),
			len(points),
			size_of([2]i16),
		) or_return
	}
	return nil
}

// What the engine calls for `Dot_Instance`, which owns nothing either.
@(private = "file", rodata)
dot_instance_type := mln_plugin.Layer_Instance_Type(Dot_Instance, struct {}) {
	evaluate = dot_instance_evaluate,
}

@(private = "file")
dot_instance_evaluate :: proc(instance: ^Dot_Instance, cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
	return {}
}

// The text of `err` in temp memory, nil for nil.
@(private)
register_error_text :: proc(err: mln_style.Register_Error) -> Maybe(string) {
	if err == nil {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.register_error_format(&b, err)
	return strings.to_string(b)
}

// The text of `err` in temp memory, nil for nil.
@(private)
plugin_error_text :: proc(err: mln_plugin.Error) -> Maybe(string) {
	if err == nil {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&b, err)
	return strings.to_string(b)
}

// The registry that a context takes: the built-in types,
// `org.maplibre.mlnrs.plugin.ngon` and `org.example.dot`.
//
// A strong reference from `allocator`; release it with `support.arc_release`.
// `err` is a text in temp memory; nil is success.
@(private)
registry :: proc(allocator := context.allocator) -> (registry_: ^mln_engine.Registry, err: Maybe(string)) {
	builder := mln_engine.registry_builder_make(allocator)
	defer mln_engine.registry_builder_destroy(&builder)
	register_error_text(mln_builtins.register_builtins(&builder)) or_return
	plugin_error_text(
		mln_engine.registry_builder_add_layer_plugin(&builder, mln_ngon.Ngon_Plugin{}, &mln_ngon.ngon_plugin_type),
	) or_return
	plugin_error_text(mln_engine.registry_builder_add_layer_plugin(&builder, Dot_Plugin{}, &dot_plugin_type)) or_return
	registry_ = mln_engine.registry_builder_build(builder)
	builder = {}
	return registry_, nil
}

@(private)
STYLE :: `{
    "version": 8,
    "sources": {"points": {"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}}},
    "layers": [
        {"id": "ngons", "type": "org.maplibre.mlnrs.plugin.ngon", "source": "points", "paint": {"ngon-corners": 6}},
        {"id": "dots", "type": "org.example.dot", "source": "points", "paint": {"dot-radius": 3}}
    ]
}`

// Prints each layer's id and type name. A failure prints its text to standard
// error and exits with status 1.
@(private)
main :: proc() {
	context.allocator = support.process_allocator()
	registry_, registry_err := registry()
	if message, failed := registry_err.?; failed {
		fmt.eprintln(message)
		os.exit(1)
	}
	defer support.arc_release(registry_)
	style, style_err := mln_style.style_from_json(registry_.style, STYLE)
	if style_err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_style.error_format(&b, style_err)
		fmt.eprintln(strings.to_string(b))
		os.exit(1)
	}
	defer mln_style.style_destroy(&style)
	for id in ([2]string{"ngons", "dots"}) {
		layer := mln_style.style_layer(&style, id)
		if layer == nil {
			fmt.eprintln("a layer is missing")
			os.exit(1)
		}
		fmt.printfln("%s: %s", id, mln_style.layer_info(layer).name)
	}
}
