#+test
#+private file
package mln_ffi_plugin_c_examples_dynamic_test_plugin

// Tests of the plugin in process; dynamic_loading.odin of the plugin_c tests
// loads the library.
//
// The layer, expression and projection plugins run at the plugin SDK's
// boundary, against a host of this file; the configuration and the
// registrations go through `mln_plugin_entry`.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin_c "mln:ffi/plugin_c"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

// ---- A host for the layer plugin: it writes each call down, answers as its
// fields say, and counts the handles that live.

Host :: struct {
	host:          mln_plugin.Host,
	build:         mln_plugin.Tile_Build_Cx,
	builder:       mln_plugin.Tile_Geometry_Builder,
	geometry:      mln_plugin.Tile_Geometry,
	resources:     mln_plugin.Resources,
	prepare_read:  mln_plugin.Prepare_Cx_Read_Backend,
	prepare_mut:   mln_plugin.Prepare_Cx_Backend,
	draws:         mln_plugin.Draws,
	group:         mln_plugin.Draw_Group,
	t:             ^testing.T,
	calls:         strings.Builder,
	fail:          string, // The call that fails, as `calls` has it.
	live:          int, // The programs, buffers and meshes that live.
	feature_count: int,
	has_geometry:  bool,
	has_vertices:  bool,
	has_indexes:   bool,
	vertex_count:  int,
	program:       ^mln_plugin.Program, // Borrowed: the program a mesh must draw with.
	vertices:      ^mln_plugin.Vertex_Buffer, // Borrowed: the last one handed out.
	indexes:       ^mln_plugin.Index_Buffer, // Borrowed: the last one handed out.
	vertex_bytes:  [dynamic]u8,
	tiles:         []Tile,
}

Tile :: struct {
	backend:   mln_plugin.Tile,
	host:      ^Host,
	id:        mln_plugin.Tile_Id,
	resources: ^Dynamic_Tile_Resources, // Borrowed, nil: none.
	fails:     bool, // Its resources can't be borrowed.
}

ranges := [?]mln_plugin.Draw_Range{{first_index = 3, index_count = 6, instance_count = 1}}

host_make :: proc(t: ^testing.T) -> Host {
	return {
		host = {&host_vtable},
		build = {&build_vtable},
		builder = {&builder_vtable},
		geometry = {&geometry_vtable},
		resources = {&resources_vtable},
		prepare_read = {&prepare_read_vtable},
		prepare_mut = {&prepare_mut_vtable},
		draws = {&draws_vtable},
		group = {&group_vtable},
		t = t,
		calls = strings.builder_make(),
		vertex_bytes = make([dynamic]u8),
		feature_count = 1,
		has_geometry = true,
		has_vertices = true,
		has_indexes = true,
		vertex_count = 4,
	}
}

host_destroy :: proc(host: ^Host) {
	testing.expect_value(host.t, host.live, 0)
	strings.builder_destroy(&host.calls)
	delete(host.vertex_bytes)
}

// Writes `call` down; an error when it is the one that fails.
host_call :: proc(host: ^Host, call: string) -> mln_plugin.Error {
	fmt.sbprintf(&host.calls, "%s;", call)
	return mln_plugin.error_native(call) if call == host.fail else nil
}

// Expects the calls since the last one, and forgets them.
expect_calls :: proc(host: ^Host, expected: string, loc := #caller_location) {
	testing.expect_value(host.t, strings.to_string(host.calls), expected, loc = loc)
	strings.builder_reset(&host.calls)
}

expect_error :: proc(
	t: ^testing.T,
	err: mln_plugin.Error,
	status: mln_plugin.Status,
	message: string,
	loc := #caller_location,
) {
	if !testing.expect(t, err != nil, loc = loc) {
		return
	}
	testing.expect_value(t, err.status, status, loc = loc)
	testing.expect_value(t, err.message, message, loc = loc)
}

Program_Impl :: struct {
	using arc: support.Arc,
	handle:    mln_plugin.Program,
	host:      ^Host,
}

@(rodata)
program_vtable: mln_plugin.Program_VTable

program_create :: proc(host: ^Host) -> ^mln_plugin.Program {
	impl := support.arc_create(Program_Impl{host = host}, proc(self: ^Program_Impl) {self.host.live -= 1})
	impl.handle = {
		owner  = &impl.arc,
		vtable = &program_vtable,
	}
	host.live += 1
	return &impl.handle
}

Vertex_Buffer_Impl :: struct {
	handle: mln_plugin.Vertex_Buffer,
	host:   ^Host,
}

@(rodata)
vertex_buffer_vtable := mln_plugin.Vertex_Buffer_VTable {
	destroy = proc(handle: ^mln_plugin.Vertex_Buffer) {
		impl := container_of(handle, Vertex_Buffer_Impl, "handle")
		impl.host.live -= 1
		free(impl)
	},
}

Index_Buffer_Impl :: struct {
	handle: mln_plugin.Index_Buffer,
	host:   ^Host,
}

@(rodata)
index_buffer_vtable := mln_plugin.Index_Buffer_VTable {
	destroy = proc(handle: ^mln_plugin.Index_Buffer) {
		impl := container_of(handle, Index_Buffer_Impl, "handle")
		impl.host.live -= 1
		free(impl)
	},
}

Mesh_Impl :: struct {
	handle: mln_plugin.Mesh,
	host:   ^Host,
	seq:    i64,
}

@(rodata)
mesh_vtable := mln_plugin.Mesh_VTable {
	seq = proc(handle: ^mln_plugin.Mesh) -> i64 {
		return container_of(handle, Mesh_Impl, "handle").seq
	},
	destroy = proc(handle: ^mln_plugin.Mesh) {
		impl := container_of(handle, Mesh_Impl, "handle")
		impl.host.live -= 1
		free(impl)
	},
}

mesh_create :: proc(host: ^Host, seq: i64) -> ^mln_plugin.Mesh {
	host.live += 1
	return &new_clone(Mesh_Impl{{&mesh_vtable}, host, seq}).handle
}

@(rodata)
host_vtable := mln_plugin.Host_VTable {
	create_program = proc(
		backend: ^mln_plugin.Host,
		desc: ^mln_plugin.Program_Desc,
	) -> (
		program: ^mln_plugin.Program,
		err: mln_plugin.Error,
	) {
		host := container_of(backend, Host, "host")
		t := host.t
		host_call(host, "create_program") or_return
		testing.expect_value(t, desc.name, "test.dynamic-layer.program")
		stages, reads_paint_params := desc.paint_params.?
		testing.expect(t, reads_paint_params)
		testing.expect_value(t, stages, mln_plugin.Shader_Stages.Vertex)
		testing.expect_value(t, desc.projection, mln_plugin.Projection_Uniforms.None)
		if testing.expect_value(t, len(desc.attributes), 2) {
			pos := mln_plugin.Attribute_Desc {
				name   = "pos",
				format = .Float2,
			}
			testing.expect_value(t, desc.attributes[0], pos)
			color := mln_plugin.Attribute_Desc {
				name   = "color",
				format = .Float4,
			}
			testing.expect_value(t, desc.attributes[1], color)
		}
		testing.expect_value(t, len(desc.buffers), 0)
		testing.expect_value(t, len(desc.instance_attributes), 0)
		testing.expect_value(t, len(desc.textures), 0)
		testing.expect_value(t, len(desc.properties), 0)
		msl, has_msl := desc.msl.?
		testing.expect(t, has_msl)
		testing.expect_value(t, msl.vertex_main_function, "vertexMain")
		testing.expect_value(t, msl.fragment_main_function, "fragmentMain")
		testing.expect(t, msl.fast_math)
		// The shader is the one of dynamic_test_plugin.rs, which the C ABI
		// suite loads too.
		rust :=
			testkit.read_crate_file(
				t,
				"ffi/plugin-c",
				"examples/dynamic_test_plugin.rs",
				context.temp_allocator,
			) or_else nil
		literal := fmt.tprintf("const MSL_SOURCE: &str = r\"%s\";\n", msl.source)
		testing.expect(t, strings.contains(string(rust), literal))
		return program_create(host), nil
	},
}

@(rodata)
build_vtable := mln_plugin.Tile_Build_Cx_VTable {
	feature_count = proc(backend: ^mln_plugin.Tile_Build_Cx) -> int {
		return container_of(backend, Host, "build").feature_count
	},
	load_feature = proc(
		backend: ^mln_plugin.Tile_Build_Cx,
		selected_index: int,
		allocator: runtime.Allocator,
	) -> (
		info: mln_plugin.Loaded_Feature_Info,
		err: mln_plugin.Error,
	) {
		host := container_of(backend, Host, "build")
		host_call(host, fmt.tprintf("load_feature %d", selected_index)) or_return
		// A string id, which the plugin must free.
		return {id = mln_plugin.Feature_Id(strings.clone("feature", allocator))}, nil
	},
	index_current_feature = proc(backend: ^mln_plugin.Tile_Build_Cx) -> mln_plugin.Error {
		return host_call(container_of(backend, Host, "build"), "index_current_feature")
	},
}

@(rodata)
builder_vtable := mln_plugin.Tile_Geometry_Builder_VTable {
	add_vertices = proc(
		backend: ^mln_plugin.Tile_Geometry_Builder,
		bytes_: []u8,
		vertex_count: int,
		stride: u32,
	) -> (
		stream: mln_plugin.Vertex_Stream_Id,
		err: mln_plugin.Error,
	) {
		host := container_of(backend, Host, "builder")
		clear(&host.vertex_bytes)
		append(&host.vertex_bytes, ..bytes_)
		return {}, host_call(host, fmt.tprintf("add_vertices %d %d", vertex_count, stride))
	},
	add_indexes = proc(
		backend: ^mln_plugin.Tile_Geometry_Builder,
		indexes: []u16,
	) -> (
		stream: mln_plugin.Index_Stream_Id,
		err: mln_plugin.Error,
	) {
		return {}, host_call(container_of(backend, Host, "builder"), fmt.tprintf("add_indexes %v", indexes))
	},
	add_draw_range = proc(
		backend: ^mln_plugin.Tile_Geometry_Builder,
		range: mln_plugin.Draw_Range,
	) -> mln_plugin.Error {
		r := range
		call := fmt.tprintf(
			"add_draw_range %d %d %d %d %d",
			r.first_index,
			r.index_count,
			r.base_vertex,
			r.first_instance,
			r.instance_count,
		)
		return host_call(container_of(backend, Host, "builder"), call)
	},
}

@(rodata)
geometry_vtable := mln_plugin.Tile_Geometry_VTable {
	vertex_count = proc(backend: ^mln_plugin.Tile_Geometry, stream: mln_plugin.Vertex_Stream_Id) -> int {
		host := container_of(backend, Host, "geometry")
		return host.vertex_count if stream == 0 else 99
	},
	draw_ranges = proc(backend: ^mln_plugin.Tile_Geometry) -> []mln_plugin.Draw_Range {
		return ranges[:]
	},
}

@(rodata)
tile_vtable := mln_plugin.Tile_VTable {
	id = proc(backend: ^mln_plugin.Tile) -> mln_plugin.Tile_Id {
		return container_of(backend, Tile, "backend").id
	},
	geometry = proc(backend: ^mln_plugin.Tile) -> ^mln_plugin.Tile_Geometry {
		host := container_of(backend, Tile, "backend").host
		if !host.has_geometry {
			return nil
		}
		return &host.geometry
	},
	geometry_vertices = proc(
		backend: ^mln_plugin.Tile,
		stream: mln_plugin.Vertex_Stream_Id,
	) -> ^mln_plugin.Vertex_Buffer {
		host := container_of(backend, Tile, "backend").host
		_ = host_call(host, fmt.tprintf("vertices %d", stream))
		if !host.has_vertices {
			return nil
		}
		host.live += 1
		host.vertices = &new_clone(Vertex_Buffer_Impl{{&vertex_buffer_vtable}, host}).handle
		return host.vertices
	},
	geometry_indexes = proc(
		backend: ^mln_plugin.Tile,
		stream: mln_plugin.Index_Stream_Id,
	) -> ^mln_plugin.Index_Buffer {
		host := container_of(backend, Tile, "backend").host
		_ = host_call(host, fmt.tprintf("indexes %d", stream))
		if !host.has_indexes {
			return nil
		}
		host.live += 1
		host.indexes = &new_clone(Index_Buffer_Impl{{&index_buffer_vtable}, host}).handle
		return host.indexes
	},
}

@(rodata)
resources_vtable := mln_plugin.Resources_VTable {
	create_mesh = proc(
		backend: ^mln_plugin.Resources,
		desc: ^mln_plugin.Mesh_Desc,
	) -> (
		mesh: ^mln_plugin.Mesh,
		err: mln_plugin.Error,
	) {
		host := container_of(backend, Host, "resources")
		t := host.t
		host_call(host, "create_mesh") or_return
		testing.expect(t, desc.program == host.program)
		testing.expect_value(t, desc.projection_variant, mln_plugin.Projection_Variant.Globe)
		testing.expect_value(t, len(desc.extra_defines), 0)
		testing.expect(t, desc.paint_attributes == nil)
		testing.expect_value(t, desc.color_mode, mln_plugin.Color_Mode.Alpha_Blended)
		testing.expect(t, !desc.cull_face_mode.enabled)
		_, triangles := desc.draw_mode.(mln_plugin.Draw_Mode_Triangles)
		testing.expect(t, triangles)
		if testing.expect_value(t, len(desc.vertex_bindings), 1) {
			binding := desc.vertex_bindings[0]
			testing.expect(t, binding.buffer == host.vertices)
			testing.expect_value(t, binding.stride, 24)
			testing.expect_value(t, binding.first_vertex, 0)
			if testing.expect_value(t, len(binding.attributes), 2) {
				pos := mln_plugin.Vertex_Attribute{"pos", .Float2, 0}
				testing.expect_value(t, binding.attributes[0], pos)
				color := mln_plugin.Vertex_Attribute{"color", .Float4, 8}
				testing.expect_value(t, binding.attributes[1], color)
			}
		}
		testing.expect_value(t, desc.vertex_count, host.vertex_count)
		testing.expect_value(t, len(desc.instance_bindings), 0)
		testing.expect(t, desc.indexes == host.indexes)
		testing.expect(t, slice.equal(desc.ranges, ranges[:]))
		testing.expect_value(t, len(desc.textures), 0)
		return mesh_create(host, 7), nil
	},
}

@(rodata)
prepare_read_vtable := mln_plugin.Prepare_Cx_Read_Backend_VTable {
	tile_count = proc(backend: ^mln_plugin.Prepare_Cx_Read_Backend) -> int {
		return len(container_of(backend, Host, "prepare_read").tiles)
	},
	tile = proc(backend: ^mln_plugin.Prepare_Cx_Read_Backend, index: int) -> ^mln_plugin.Tile {
		host := container_of(backend, Host, "prepare_read")
		_ = host_call(host, "tile")
		return &host.tiles[index].backend
	},
}

@(rodata)
prepare_mut_vtable := mln_plugin.Prepare_Cx_Backend_VTable {
	tile_resources = proc(
		backend: ^mln_plugin.Prepare_Cx_Backend,
		tile_id: mln_plugin.Tile_Id,
	) -> (
		tile_resources: any,
		err: mln_plugin.Error,
	) {
		host := container_of(backend, Host, "prepare_mut")
		_ = host_call(host, fmt.tprintf("tile_resources %d", tile_id.canonical_x))
		for tile in host.tiles {
			if tile.id == tile_id {
				if tile.fails {
					return {}, mln_plugin.error_native("no resources")
				}
				return any{tile.resources, typeid_of(Dynamic_Tile_Resources)} if tile.resources != nil else {}, nil
			}
		}
		return {}, mln_plugin.error_not_found("no such tile")
	},
}

@(rodata)
draws_vtable := mln_plugin.Draws_VTable {
	main = proc(backend: ^mln_plugin.Draws) -> ^mln_plugin.Draw_Group {
		host := container_of(backend, Host, "draws")
		_ = host_call(host, "main")
		return &host.group
	},
}

@(rodata)
group_vtable := mln_plugin.Draw_Group_VTable {
	push = proc(
		backend: ^mln_plugin.Draw_Group,
		mesh: ^mln_plugin.Mesh,
		options: mln_plugin.Draw_Options,
		blocks: [][]u8,
	) -> mln_plugin.Error {
		host := container_of(backend, Host, "group")
		testing.expect(host.t, !options.opaque)
		testing.expect(host.t, !options.clip)
		_, depth_off := options.depth.(mln_plugin.Depth_Mode_Off)
		testing.expect(host.t, depth_off)
		testing.expect_value(host.t, len(blocks), 0)
		return host_call(host, fmt.tprintf("push %d %d", mln_plugin.mesh_seq(mesh), options.order))
	},
}

// ---- The layer plugin.

@(test)
port__layer_plugin__describes_itself_and_creates_instances_once_initialized :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := host_make(t)
	defer host_destroy(&host)
	table := &dynamic_layer_plugin_type
	plugin: Dynamic_Layer_Plugin
	defer table.destroy(&plugin)

	desc := table.desc(&plugin)
	testing.expect_value(t, desc.name, "test.dynamic-layer")
	testing.expect_value(t, desc.input, mln_plugin.Layer_Input.Geometry_Tiles)

	_, err := table.create_instance(&plugin, {})
	expect_error(t, err, .Invalid_State, "test.dynamic-layer program not initialized")

	// A program the host refuses leaves the plugin without one.
	sdk_host := &host.host
	host.fail = "create_program"
	expect_error(t, table.init(&plugin, sdk_host), mln_plugin.Status.Native_Error, "create_program")
	testing.expect(t, plugin.program == nil)
	host.fail = ""
	testing.expect(t, table.init(&plugin, sdk_host) == nil)
	testing.expect_value(t, host.live, 1)
	// Another `init` drops the program it replaces.
	testing.expect(t, table.init(&plugin, sdk_host) == nil)
	testing.expect_value(t, host.live, 1)

	// The instance shares the program, and keeps it when the plugin goes.
	instance, instance_err := table.create_instance(&plugin, {})
	testing.expect(t, instance_err == nil)
	defer table.instance_type.destroy(&instance)
	program := plugin.program
	testing.expect(t, instance.program == program)
	table.destroy(&plugin)
	testing.expect_value(t, host.live, 1)
	table.instance_type.destroy(&instance)
	testing.expect_value(t, host.live, 0)
}

@(test)
port__layer_plugin__builds_a_premultiplied_quad_for_a_tile_with_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := host_make(t)
	defer host_destroy(&host)
	table := &dynamic_layer_plugin_type
	plugin := Dynamic_Layer_Plugin {
		color = mln_plugin.Color{1.0, 0.5, 0.25, 0.5},
	}
	cx := &host.build
	out := &host.builder

	host.feature_count = 0
	testing.expect(t, table.build_tile_geometry(&plugin, cx, out) == nil)
	expect_calls(&host, "")

	host.feature_count = 2
	testing.expect(t, table.build_tile_geometry(&plugin, cx, out) == nil)
	calls := [?]string {
		"load_feature 0",
		"index_current_feature",
		"add_vertices 4 24",
		"add_indexes [0, 1, 2, 0, 2, 3]",
		"add_draw_range 0 6 0 0 1",
	}
	all := strings.concatenate({strings.join(calls[:], ";", context.temp_allocator), ";"}, context.temp_allocator)
	expect_calls(&host, all)
	values := [?]f32le {
		-1.0,
		-1.0,
		0.5,
		0.25,
		0.125,
		0.5,
		1.0,
		-1.0,
		0.5,
		0.25,
		0.125,
		0.5,
		1.0,
		1.0,
		0.5,
		0.25,
		0.125,
		0.5,
		-1.0,
		1.0,
		0.5,
		0.25,
		0.125,
		0.5,
	}
	testing.expect(t, slice.equal(host.vertex_bytes[:], slice.to_bytes(values[:])))

	// The host's error ends the build at the call that failed.
	expected := strings.builder_make(context.temp_allocator)
	for call in calls {
		host.fail = call
		fmt.sbprintf(&expected, "%s;", call)
		err := table.build_tile_geometry(&plugin, cx, out)
		expect_error(t, err, .Native_Error, call)
		expect_calls(&host, strings.to_string(expected))
	}
}

@(test)
port__layer_instance__creates_a_mesh_for_a_tile_with_vertices_and_indexes :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := host_make(t)
	defer host_destroy(&host)
	table := dynamic_layer_plugin_type.instance_type
	instance := Dynamic_Layer_Instance {
		program = program_create(&host),
	}
	defer table.destroy(&instance)
	host.program = instance.program

	evaluation := table.evaluate(&instance, {})
	expected := mln_plugin.Evaluation {
		passes = {.Translucent},
	}
	testing.expect_value(t, evaluation.passes, expected.passes)
	testing.expect(t, evaluation.solid_color == nil)
	testing.expect(t, !evaluation.needs_repaint)

	tile := Tile {
		backend = {&tile_vtable},
		host    = &host,
	}
	cx := mln_plugin.Tile_Cx {
		evaluated          = {},
		projection_variant = .Globe,
		frame              = {},
		tile               = &tile.backend,
		resources          = &host.resources,
		paint_resources    = nil,
	}
	// Expects no resources, no error, the calls, and every buffer released.
	expect_none :: proc(host: ^Host, instance: ^Dynamic_Layer_Instance, cx: ^mln_plugin.Tile_Cx, calls: string) {
		resources, err := dynamic_layer_plugin_type.instance_type.create_tile_resources(instance, cx, nil)
		testing.expect(host.t, resources == nil)
		testing.expect(host.t, err == nil)
		expect_calls(host, calls)
		testing.expect_value(host.t, host.live, 1)
	}
	host.has_geometry = false
	expect_none(&host, &instance, &cx, "")
	host.has_geometry = true
	host.vertex_count = 0
	expect_none(&host, &instance, &cx, "")
	host.vertex_count = 4
	host.has_vertices = false
	expect_none(&host, &instance, &cx, "vertices 0;")
	host.has_vertices = true
	host.has_indexes = false
	expect_none(&host, &instance, &cx, "vertices 0;indexes 0;")
	host.has_indexes = true

	host.fail = "create_mesh"
	none, err := table.create_tile_resources(&instance, &cx, nil)
	testing.expect(t, none == nil)
	expect_error(t, err, .Native_Error, "create_mesh")
	expect_calls(&host, "vertices 0;indexes 0;create_mesh;")
	testing.expect_value(t, host.live, 1)
	host.fail = ""

	made, made_err := table.create_tile_resources(&instance, &cx, nil)
	testing.expect(t, made_err == nil)
	resources, ok := made.?
	testing.expect(t, ok)
	testing.expect_value(t, mln_plugin.mesh_seq(resources.mesh), 7)
	// The program and the mesh live; both buffers are released.
	testing.expect_value(t, host.live, 2)
	table.destroy_tile_resources(&resources)
	testing.expect_value(t, host.live, 1)
}

@(test)
port__layer_instance__draws_each_tile_that_has_resources_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := host_make(t)
	defer host_destroy(&host)
	first := Dynamic_Tile_Resources{mesh_create(&host, 11)}
	defer dynamic_tile_resources_destroy(&first)
	second := Dynamic_Tile_Resources{mesh_create(&host, 5)}
	defer dynamic_tile_resources_destroy(&second)
	tiles := [?]Tile {
		{id = {canonical_x = 1}, resources = &first},
		{id = {canonical_x = 2}},
		{id = {canonical_x = 3}, resources = &first, fails = true},
		{id = {canonical_x = 4}, resources = &second},
	}
	for &tile in tiles {
		tile.backend = {&tile_vtable}
		tile.host = &host
	}
	host.tiles = tiles[:]
	// A push the host refuses doesn't stop the others.
	host.fail = "push 11 11"

	instance: Dynamic_Layer_Instance
	cx := mln_plugin.Prepare_Cx(Dynamic_Tile_Resources) {
		evaluated          = {},
		frame              = {},
		projection_variant = .Mercator,
		ro                 = &host.prepare_read,
		rw                 = &host.prepare_mut,
	}
	draws := &host.draws
	dynamic_layer_plugin_type.instance_type.prepare(&instance, &cx, draws)
	expect_calls(
		&host,
		"tile;tile;tile;tile;main;tile_resources 1;push 11 11;tile_resources 2;tile_resources 3;tile_resources 4;push 5 5;",
	)
}

// ---- The expression and projection plugins.

// The one overload of `table`, whose parameters and arrays must be from the
// allocator the caller gives.
expect_overload :: proc(
	t: ^testing.T,
	plugin: ^$P,
	table: ^mln_plugin.Expression_Plugin_Type(P),
	params: []mln_plugin.Expr_Type,
	result: mln_plugin.Expr_Type,
) {
	tracking: runtime.Allocator = context.allocator
	context.allocator = runtime.panic_allocator()
	overloads := table.overloads(plugin, tracking)
	context.allocator = tracking
	expected := mln_plugin.Expr_Overload_Desc {
		params = slice.clone_to_dynamic(params),
		result = result,
	}
	defer mln_plugin.expr_overload_desc_destroy(&expected)
	testing.expect_value(t, len(overloads), 1)
	for &overload in overloads {
		testing.expect(t, mln_plugin.expr_overload_desc_equal(&overload, &expected))
		mln_plugin.expr_overload_desc_destroy(&overload)
	}
	delete(overloads, tracking)
}

@(test)
port__double_expr__doubles_its_one_number :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin: Double_Expr
	table := &double_expr_type
	testing.expect_value(t, table.name, "test.double")
	number := mln_plugin.Expr_Type(mln_plugin.Expr_Type_Number{})
	expect_overload(t, &plugin, table, {number}, number)

	cx: mln_plugin.Expr_Eval_Cx
	value, err := table.evaluate(&plugin, 0, {f64(-1.25)}, &cx, runtime.panic_allocator())
	testing.expect(t, err == nil)
	testing.expect_value(t, value.(f64) or_else 0, -2.5)
	for args in ([][]mln_plugin.Expr_Arg{nil, {f64(1), f64(2)}, {true}, {mln_plugin.Expr_Arg_String("1")}}) {
		_, err = table.evaluate(&plugin, 0, args, &cx, runtime.panic_allocator())
		testing.expect_value(t, err.? or_else "", "test.double expects one number argument")
	}
}

@(test)
port__config_tag_expr__returns_a_copy_of_its_tag :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := Config_Tag_Expr {
		tag       = strings.clone("dyn-ok"),
		allocator = context.allocator,
	}
	table := &config_tag_expr_type
	testing.expect_value(t, table.name, "test.config-tag")
	expect_overload(t, &plugin, table, nil, mln_plugin.Expr_Type_String{})

	cx: mln_plugin.Expr_Eval_Cx
	value, err := table.evaluate(&plugin, 0, nil, &cx, context.allocator)
	defer mln_plugin.expr_value_destroy(&value)
	_, args_err := table.evaluate(&plugin, 0, {f64(1)}, &cx, runtime.panic_allocator())
	testing.expect_value(t, args_err.? or_else "", "test.config-tag takes no arguments")
	// The value outlives the plugin.
	table.destroy(&plugin)
	testing.expect(t, err == nil)
	testing.expect_value(t, string(value.(mln_plugin.Expr_Value_String) or_else ""), "dyn-ok")
}

@(test)
port__planar_projection__swaps_the_axes_over_a_square_of_180_degrees :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin: Dynamic_Planar_Projection
	table := &dynamic_planar_projection_type
	desc := table.desc(&plugin)
	testing.expect_value(t, desc.name, "test:dynamic-planar")
	testing.expect_value(t, desc.tile_matrix_set, mln_plugin.Tile_Matrix_Set{{-90.0, 90.0}, 180.0})
	testing.expect_value(t, desc.latitude_range, [2]f64{-90.0, 90.0})
	testing.expect(t, !desc.wraps)
	point, _ := table.forward(&plugin, {latitude = 10.0, longitude = 20.0})
	testing.expect_value(t, point, mln_plugin.Crs_Point{20.0, 10.0})
	coord, _ := table.inverse(&plugin, {x = 20.0, y = 10.0})
	testing.expect_value(t, coord, mln_plugin.Lat_Lng{latitude = 10.0, longitude = 20.0})
}

// ---- The entry point, over a host of the plugin ABI that refuses the
// registration numbered `refuse`.

Abi_Host :: struct {
	calls:         [16]mln_plugin_abi.mln_plugin_host_op,
	count:         int,
	registrations: int,
	refuse:        int,
	callbacks:     [6]mln_plugin_abi.Registration_Callbacks, // Those it accepted.
	accepted:      int,
}

abi_host_call :: proc "c" (
	host_context: rawptr,
	opcode: u32,
	_handle: u64,
	_request: mln_plugin_abi.Buffer_View,
	payload: mln_plugin_abi.Buffer_View,
	out_reply: ^mln_plugin_abi.Reply_Writer,
	_out_diagnostic: ^mln_plugin_abi.Diagnostic,
) -> mln_plugin_abi.Status {
	host := (^Abi_Host)(host_context)
	op := mln_plugin_abi.mln_plugin_host_op(opcode)
	if host.count < len(host.calls) {
		host.calls[host.count] = op
		host.count += 1
	}
	#partial switch op {
	case .REGISTER_LAYER, .REGISTER_SPRITE, .REGISTER_EXPRESSION, .REGISTER_PROJECTION:
		host.registrations += 1
		if host.registrations == host.refuse || host.accepted == len(host.callbacks) {
			return .Invalid_State
		}
		host.callbacks[host.accepted] = (^mln_plugin_abi.Registration_Callbacks)(payload.data)^
		host.accepted += 1
	}
	if out_reply == nil {
		return .Ok
	}
	// A program's or a registration's handle.
	id := u64le(1)
	return out_reply.write(out_reply.context_, {data = &id, size = size_of(id)}, {})
}

abi_plugin_host :: proc(host: ^Abi_Host) -> mln_plugin_abi.Plugin_Host {
	return {
		size = size_of(mln_plugin_abi.Plugin_Host),
		abi_version = mln_plugin_abi.ABI_VERSION,
		context_ = host,
		call = abi_host_call,
	}
}

enter :: proc(host: ^Abi_Host, config: string) -> (status: mln_plugin_abi.Status, message: string) {
	raw := abi_plugin_host(host)
	diagnostic := mln_plugin_abi.DIAGNOSTIC_EMPTY
	view := mln_plugin_abi.buffer_view_from_slice(transmute([]u8)config)
	status = mln_plugin_entry(&raw, nil, view, &diagnostic)
	// The host releases what it accepted.
	for callbacks in host.callbacks[:host.accepted] {
		callbacks.release_user_data(callbacks.user_data)
	}
	return status, strings.clone_from_cstring(cstring(&diagnostic.message[0]), context.temp_allocator)
}

@(test)
port__parse_config__reads_the_color_and_the_tag_or_their_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	GREEN :: mln_plugin.Color{0.0, 1.0, 0.0, 1.0}
	Row :: struct {
		config: string,
		color:  mln_plugin.Color,
		tag:    string,
	}
	rows := [?]Row {
		{"", GREEN, "default"},
		{"null", GREEN, "default"},
		{`["color","tag"]`, GREEN, "default"},
		{`{"color":"red","tag":7,"other":[1]}`, GREEN, "default"},
		{`{"tag":"dyn-ok"}`, GREEN, "dyn-ok"},
		{`{"tag":""}`, GREEN, ""},
		// Integers and numbers past an f32's range count, unclamped.
		{`{"color":[0.1,-2,18446744073709551615,1e40]}`, {0.1, -2.0, 18446744073709551616.0, math.INF_F32}, "default"},
		{`{"color":[1,0.5,0.25,0.75],"tag":"x"}`, {1.0, 0.5, 0.25, 0.75}, "x"},
	}
	for row in rows {
		registrar := mln_plugin_c.Plugin_Registrar {
			config = transmute([]u8)row.config,
		}
		color, tag, err := parse_config(&registrar)
		testing.expect(t, err == nil)
		testing.expect_value(t, color, row.color)
		testing.expect_value(t, tag, row.tag)
		delete(tag)
	}
	// The parsed document is freed on the error paths too.
	for config in ([]string{`{"color":[],"tag":"x"}`, `{"color":[1,2,3,"4"],"tag":"x"}`}) {
		registrar := mln_plugin_c.Plugin_Registrar {
			config = transmute([]u8)config,
		}
		_, _, err := parse_config(&registrar)
		testing.expect(t, err != nil)
	}
}

@(test)
port__entry__a_wrong_color_is_an_invalid_argument_before_any_registration :: proc(t: ^testing.T) {
	testkit.begin(t)
	LENGTH :: "config.color must be an array of 4 numbers"
	for row in ([][2]string {
			{`{"color":[]}`, LENGTH},
			{`{"color":[1,2,3],"tag":"x"}`, LENGTH},
			{`{"color":[1,2,3,4,5]}`, LENGTH},
			// The first that is not a number is the one named.
			{`{"color":["1",true,null,{}]}`, "config.color[0] must be a number"},
			{`{"color":[1,true,null,{}]}`, "config.color[1] must be a number"},
			{`{"color":[1,-2,null,{}]}`, "config.color[2] must be a number"},
			{`{"color":[1,-2,0.5,{}]}`, "config.color[3] must be a number"},
		}) {
		host: Abi_Host
		status, message := enter(&host, row[0])
		testing.expect_value(t, status, mln_plugin_abi.Status.Invalid_Argument)
		testing.expect_value(t, message, row[1])
		testing.expect_value(t, host.count, 0)
	}
}

@(test)
port__entry__registers_the_layer_the_sprites_the_expressions_and_the_projection_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [?]mln_plugin_abi.mln_plugin_host_op {
		.PROGRAM_CREATE,
		.REGISTER_LAYER,
		.REGISTER_SPRITE,
		.REGISTER_SPRITE,
		.REGISTER_EXPRESSION,
		.REGISTER_EXPRESSION,
		.REGISTER_PROJECTION,
	}
	// Any other shape of `color`, `tag` or the document is ignored.
	for config in ([]string{"", "null", "[1]", `{"color":"red","tag":7}`, `{"color":[0,1e40,-1,1],"tag":"a"}`}) {
		host: Abi_Host
		status, message := enter(&host, config)
		testing.expect_value(t, status, mln_plugin_abi.Status.Ok)
		testing.expect_value(t, message, "")
		// Dropping the layer plugin releases its program.
		testing.expect_value(t, host.count, len(expected) + 1)
		testing.expect(t, slice.equal(host.calls[:len(expected)], expected[:]))
		testing.expect_value(t, host.calls[len(expected)], mln_plugin_abi.mln_plugin_host_op.PROGRAM_RELEASE)
	}
}

@(test)
port__entry__stops_at_the_registration_the_host_refuses :: proc(t: ^testing.T) {
	testkit.begin(t)
	for refuse in 1 ..= 6 {
		host := Abi_Host {
			refuse = refuse,
		}
		status, _ := enter(&host, `{"tag":"x"}`)
		testing.expect_value(t, status, mln_plugin_abi.Status.Invalid_State)
		testing.expect_value(t, host.registrations, refuse)
		testing.expect_value(t, host.accepted, refuse - 1)

		// Again on this test's allocator, which must have the tag back.
		host = Abi_Host {
			refuse = refuse,
		}
		raw := abi_plugin_host(&host)
		diagnostic := mln_plugin_abi.DIAGNOSTIC_EMPTY
		config := mln_plugin_abi.buffer_view_from_slice(transmute([]u8)string(`{"tag":"x"}`))
		status = mln_plugin_c.run_native_entry(&raw, nil, config, &diagnostic, register_dynamic_test_plugin)
		testing.expect_value(t, status, mln_plugin_abi.Status.Invalid_State)
		for callbacks in host.callbacks[:host.accepted] {
			callbacks.release_user_data(callbacks.user_data)
		}
	}
}
