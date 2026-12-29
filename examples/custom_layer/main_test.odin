#+test
#+private file
package mln_examples_custom_layer

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import mln_ngon "mln:plugins/ngon"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(test)
tests__the_style_has_a_layer_of_each_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry_, registry_err := registry()
	if message, failed := registry_err.?; failed {
		testing.fail_now(t, message)
	}
	defer support.arc_release(registry_)
	style, style_err := mln_style.style_from_json(registry_.style, STYLE)
	if style_err != nil {
		testing.fail_now(t, style_err.message)
	}
	defer mln_style.style_destroy(&style)

	dots_layer := mln_style.style_layer(&style, "dots")
	if dots_layer == nil {
		testing.fail_now(t, "no layer dots")
	}
	testing.expect_value(t, mln_style.layer_info(dots_layer).name, "org.example.dot")
	dots := mln_style.dynamic_layer_style_recover(dots_layer.style)
	if dots == nil {
		testing.fail_now(t, "dots is not a dynamic layer")
	}
	defer support.arc_release(dots)
	radius, is_float := &dots.paint[0].(mln_style.Dynamic_Value_Float(.Transitionable))
	if !is_float {
		testing.fail_now(t, "expected float paint property for dot-radius")
	}
	constant := mln_style.property_value_as_constant(&radius.style_value.value)
	testing.expect(t, constant != nil && constant^ == 3.0)

	ngons_layer := mln_style.style_layer(&style, "ngons")
	if ngons_layer == nil {
		testing.fail_now(t, "no layer ngons")
	}
	testing.expect_value(t, mln_style.layer_info(ngons_layer).name, mln_ngon.LAYER_TYPE)
	ngons := mln_style.dynamic_layer_style_recover(ngons_layer.style)
	testing.expect(t, ngons != nil)
	support.arc_release(ngons)
}

@(test)
port__main__prints_each_layers_id_and_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		main()
		return
	}
	run, ok := testkit.child_run(t, {#procedure})
	if !ok {
		return
	}
	testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
	testing.expectf(
		t,
		strings.contains(run.output, "ngons: org.maplibre.mlnrs.plugin.ngon\ndots: org.example.dot\n"),
		"%s",
		run.output,
	)
}

@(test)
port__main__errors_become_their_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, register_error_text(nil) == nil)
	testing.expect_value(
		t,
		register_error_text(mln_style.Register_Error_Duplicate("fill")).? or_else "",
		`"fill" is already registered`,
	)
	testing.expect(t, plugin_error_text(nil) == nil)
	testing.expect_value(t, plugin_error_text(mln_plugin.error_native("no dots")).? or_else "", "NativeError: no dots")
}

@(test)
port__main__the_plugin_describes_itself_and_draws_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin: Dot_Plugin
	desc := dot_plugin_type.desc(&plugin)
	testing.expect_value(t, desc.name, "org.example.dot")
	testing.expect_value(t, desc.input, mln_plugin.Layer_Input.Geometry_Tiles)
	testing.expect_value(t, desc.tile_order, mln_plugin.Tile_Order.By_Id)
	testing.expect_value(t, desc.terrain_mode, mln_plugin.Terrain_Mode.Flat)
	testing.expect(t, !desc.is_volume)
	testing.expect(t, !desc.reports_content_elevation)
	testing.expect(t, !desc.reads_style_images)
	testing.expect(t, !desc.participates_in_placement)
	testing.expect_value(t, len(desc.properties), 1)
	expected := mln_plugin.property_desc_paint_data_driven(
		"dot-radius",
		"radius",
		mln_plugin.Property_Default_Float(4.0),
	)
	testing.expect_value(t, fmt.tprint(desc.properties[0]), fmt.tprint(expected))

	instance, err := dot_plugin_type.create_instance(&plugin, {})
	testing.expect(t, err == nil)
	evaluation := dot_plugin_type.instance_type.evaluate(&instance, {})
	none := mln_plugin.Evaluation {
		passes = {},
	}
	testing.expect_value(t, fmt.tprint(evaluation), fmt.tprint(none))
}

// A feature whose second ring is missing, one with an empty ring, and one of
// two rings: the counts are of every point so far, and the vertices follow in
// one stream.
@(test)
port__main__build_tile_geometry_writes_each_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	features := [][][][2]i16 {
		{{{1, -2}, {300, 4}}, nil, {{-32768, 32767}}},
		{empty_ring[:0]},
		{{{5, 6}}, {{7, 8}, {9, 10}}},
	}
	host := build(features)
	testing.expect_value(t, host.error, "")
	testing.expect_value(
		t,
		strings.to_string(host.calls),
		"load 0;ring 0;ring 1;ring 2;populate 3;index;" +
		"load 1;ring 0;populate 3;index;" +
		"load 2;ring 0;ring 1;populate 6;index;" +
		"vertices [1, -2, 300, 4, -32768, 32767, 5, 6, 7, 8, 9, 10] 6 4;",
	)
}

@(test)
port__main__build_tile_geometry_without_points_adds_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	none := build({})
	testing.expect_value(t, none.error, "")
	testing.expect_value(t, strings.to_string(none.calls), "")
	empty := build([][][][2]i16{{}, {nil}})
	testing.expect_value(t, empty.error, "")
	testing.expect_value(t, strings.to_string(empty.calls), "load 0;populate 0;index;load 1;ring 0;populate 0;index;")
}

// Each call's error ends the build and is the result; what was read is freed.
@(test)
port__main__build_tile_geometry_stops_at_the_first_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	features := [][][][2]i16{{{{1, 2}}}, {{{3, 4}}}}
	FIRST :: "load 0;ring 0;populate 1;index;"
	Case :: struct {
		fails, calls: string,
	}
	for c in ([?]Case{{"load 1", FIRST + "load 1;"}, {"populate 2", FIRST + "load 1;ring 0;populate 2;"}, {"index", "load 0;ring 0;populate 1;index;"}, {"vertices [1, 2, 3, 4] 2 4", FIRST + "load 1;ring 0;populate 2;index;vertices [1, 2, 3, 4] 2 4;"}}) {
		host := build(features, c.fails)
		testing.expect_value(t, host.error, fmt.tprintf("NativeError: %s", c.fails))
		testing.expect_value(t, strings.to_string(host.calls), c.calls)
	}
}

// An empty ring's storage: `empty_ring[:0]` is a ring without points, nil a
// ring that is missing.
@(rodata)
empty_ring := [1][2]i16{}

// A host that lends `features` to `build_tile_geometry` and records its calls.
Host :: struct {
	tile_build:    mln_plugin.Tile_Build_Cx,
	tile_geometry: mln_plugin.Tile_Geometry_Builder,
	features:      [][][][2]i16,
	loaded:        int,
	fails:         string, // the call that fails; "" for none
	calls:         strings.Builder, // in temp memory
	error:         string, // the build's error, in temp memory; "" for none
}

// Records `call`, which fails if the host is told so.
host_call :: proc(host: ^Host, format: string, args: ..any) -> mln_plugin.Error {
	call := fmt.tprintf(format, ..args)
	strings.write_string(&host.calls, call)
	strings.write_byte(&host.calls, ';')
	return mln_plugin.error_native(call) if call == host.fails else nil
}

@(rodata)
tile_build_vtable := mln_plugin.Tile_Build_Cx_VTable {
	feature_count = proc(backend: ^mln_plugin.Tile_Build_Cx) -> int {
		return len(container_of(backend, Host, "tile_build").features)
	},
	load_feature = proc(
		backend: ^mln_plugin.Tile_Build_Cx,
		selected_index: int,
		allocator: runtime.Allocator,
	) -> (
		info: mln_plugin.Loaded_Feature_Info,
		err: mln_plugin.Error,
	) {
		host := container_of(backend, Host, "tile_build")
		host_call(host, "load %d", selected_index) or_return
		host.loaded = selected_index
		info.feature_index = selected_index
		info.ring_count = len(host.features[selected_index])
		info.id = mln_plugin.Feature_Id(strings.clone("an owned id", allocator))
		return info, nil
	},
	feature_ring = proc(backend: ^mln_plugin.Tile_Build_Cx, ring_index: int) -> [][2]i16 {
		host := container_of(backend, Host, "tile_build")
		_ = host_call(host, "ring %d", ring_index)
		return host.features[host.loaded][ring_index]
	},
	populate_binders = proc(backend: ^mln_plugin.Tile_Build_Cx, vertex_count: int) -> mln_plugin.Error {
		return host_call(container_of(backend, Host, "tile_build"), "populate %d", vertex_count)
	},
	index_current_feature = proc(backend: ^mln_plugin.Tile_Build_Cx) -> mln_plugin.Error {
		return host_call(container_of(backend, Host, "tile_build"), "index")
	},
}

@(rodata)
tile_geometry_vtable := mln_plugin.Tile_Geometry_Builder_VTable {
	add_vertices = proc(
		backend: ^mln_plugin.Tile_Geometry_Builder,
		bytes_: []u8,
		vertex_count: int,
		stride: u32,
	) -> (
		stream: mln_plugin.Vertex_Stream_Id,
		err: mln_plugin.Error,
	) {
		host := container_of(backend, Host, "tile_geometry")
		host_call(host, "vertices %v %d %d", slice.reinterpret([]i16, bytes_), vertex_count, stride) or_return
		return {}, nil
	},
}

// Runs the plugin's `build_tile_geometry` on a host of `features`.
build :: proc(features: [][][][2]i16, fails := "") -> Host {
	host := Host {
		tile_build = {vtable = &tile_build_vtable},
		tile_geometry = {vtable = &tile_geometry_vtable},
		features = features,
		fails = fails,
		calls = strings.builder_make(context.temp_allocator),
	}
	plugin: Dot_Plugin
	cx := &host.tile_build
	out := &host.tile_geometry
	host.error = plugin_error_text(dot_plugin_type.build_tile_geometry(&plugin, cx, out)).? or_else ""
	return host
}
