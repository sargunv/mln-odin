#+test
#+private file
package mln_plugin_sdk

import "core:testing"

import "mln:support"
import "mln:support/testkit"

// A `Program` that gives every texture the slot it holds.
Slots :: struct {
	using arc:      support.Arc,
	program_handle: Program,
	slot:           u32,
}

@(rodata)
slots_vtable := Program_VTable {
	buffer_id    = slots_buffer_id,
	texture_slot = slots_texture_slot,
}

slots_buffer_id :: proc(handle: ^Program, _: string) -> (id: u32, err: Error) {
	return 0, nil
}

slots_texture_slot :: proc(handle: ^Program, _: string) -> (slot: u32, err: Error) {
	slots := container_of(handle, Slots, "program_handle")
	return slots.slot, nil
}

@(test)
program__tests__texture_slots_past_the_maximum_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	slot :: proc(host: u32) -> (Texture_Slot, Error) {
		slots := support.arc_create(Slots{slot = host})
		slots.program_handle = {
			owner  = &slots.arc,
			vtable = &slots_vtable,
		}
		program := &slots.program_handle
		defer program_destroy(program)
		return program_texture_slot(program, "image")
	}
	{
		s, err := slot(MAX_TEXTURES - 1)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, u32(s), MAX_TEXTURES - 1)
	}
	{
		_, err := slot(MAX_TEXTURES)
		testing.expect(t, err != nil)
	}
	{
		_, err := slot(max(u32))
		testing.expect(t, err != nil)
	}
}

// What the handles destroy and what the registrar erases, for source.odin,
// extension.odin and transform.odin too.

@(test)
port__program__a_clone_shares_the_host_program :: proc(t: ^testing.T) {
	testkit.begin(t)
	slots := support.arc_create(Slots{slot = 3})
	slots.program_handle = {
		owner  = &slots.arc,
		vtable = &slots_vtable,
	}
	program := &slots.program_handle
	clone := program_clone(program)
	testing.expect_value(t, support.arc_strong_count(&slots.arc), 2)
	testing.expect(t, clone == program)
	_, err := program_texture_slot(clone, "image")
	testing.expect_value(t, err.status, Status.Invalid_Argument)
	testing.expect_value(t, err.message, "the host gave texture 'image' slot 3, past the maximum (3)")
	program_destroy(clone)
	testing.expect_value(t, support.arc_strong_count(&slots.arc), 1)
	program_destroy(program)
	program_destroy(nil)
}

// A `Tile_Request` that counts what happens to it.
Counted_Request :: struct {
	tile_request_backend: Tile_Request,
	delivered, dropped:   ^int,
}

@(rodata)
counted_request_vtable := Tile_Request_VTable {
	deliver = proc(backend: ^Tile_Request, response: Tile_Response) -> Error {
		request := container_of(backend, Counted_Request, "tile_request_backend")
		request.delivered^ += 1
		free(request)
		if _, ok := response.(Tile_Response_Error); ok {
			return error_invalid_state("refused")
		}
		return nil
	},
	destroy = proc(backend: ^Tile_Request) {
		request := container_of(backend, Counted_Request, "tile_request_backend")
		request.dropped^ += 1
		free(request)
	},
}

counted_request :: proc(delivered, dropped: ^int) -> ^Tile_Request {
	request := new_clone(Counted_Request{{&counted_request_vtable}, delivered, dropped})
	return &request.tile_request_backend
}

@(test)
port__source__a_tile_request_is_answered_or_dropped_exactly_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	delivered, dropped: int

	answered := counted_request(&delivered, &dropped)
	testing.expect(t, tile_request_deliver(answered, Tile_Response_Empty{}) == nil)
	testing.expect_value(t, [2]int{delivered, dropped}, [2]int{1, 0})

	refused := counted_request(&delivered, &dropped)
	testing.expect(t, tile_request_deliver(refused, Tile_Response_Error{message = "gone", retrying = true}) != nil)
	testing.expect_value(t, [2]int{delivered, dropped}, [2]int{2, 0})

	unanswered := counted_request(&delivered, &dropped)
	tile_request_destroy(unanswered)
	tile_request_destroy(nil)
	testing.expect_value(t, [2]int{delivered, dropped}, [2]int{2, 1})
}

@(test)
port__source__a_source_plugin_may_ignore_cancellation :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := Source_Plugin{&Source_Plugin_VTable{}}
	source_plugin_cancel_tile(&plugin, {})
}

// A `Compiled_Expr_Handle` that counts its drops.
Counted_Expr :: struct {
	compiled_expr_handle: Compiled_Expr_Handle,
	dropped:              ^int,
}

@(rodata)
counted_expr_vtable := Compiled_Expr_Handle_VTable {
	destroy = proc(handle: ^Compiled_Expr_Handle) {
		expr := container_of(handle, Counted_Expr, "compiled_expr_handle")
		expr.dropped^ += 1
		free(expr)
	},
}

@(test)
port__extension__a_compiled_expr_drops_its_constant_or_its_host_handle_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	dropped: int
	constant := compiled_expr_constant(Counted{&dropped}, counted_destroy)
	testing.expect(t, compiled_expr_constant_value(&constant).dropped == &dropped)
	testing.expect(t, compiled_expr_handle(&constant) == nil)
	compiled_expr_destroy(&constant)
	compiled_expr_destroy(&constant)
	testing.expect_value(t, dropped, 1)

	handle := new_clone(Counted_Expr{{&counted_expr_vtable}, &dropped})
	host := compiled_expr_from_handle(Counted, &handle.compiled_expr_handle, counted_destroy)
	testing.expect(t, compiled_expr_constant_value(&host) == nil)
	testing.expect(t, compiled_expr_handle(&host) == &handle.compiled_expr_handle)
	compiled_expr_destroy(&host)
	compiled_expr_destroy(&host)
	testing.expect_value(t, dropped, 2)
}

@(test)
port__transform__a_feature_info_owns_its_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	info := Transform_Feature_Info {
		feature_index = 1,
		ring_count    = 2,
		id            = Feature_Id("a"),
		bounds        = [4]i16{0, 1, 2, 3},
	}
	clone := transform_feature_info_clone(&info)
	defer transform_feature_info_destroy(&clone)
	testing.expect(t, transform_feature_info_equal(&info, &clone))
	other := info
	other.id = Feature_Id("b")
	testing.expect(t, !transform_feature_info_equal(&info, &other))
	other.id = nil
	testing.expect(t, !transform_feature_info_equal(&info, &other))
	other = info
	other.bounds = nil
	testing.expect(t, !transform_feature_info_equal(&info, &other))
}

// A value whose drop is counted: the plugin, the instance and the tile
// resources of the layer below.
Counted :: struct {
	dropped: ^int,
}

counted_destroy :: proc(value: ^Counted) {
	value.dropped^ += 1
}

Drops :: struct {
	plugin, instance, resources, prepared: int,
}

Test_Layer :: struct {
	drops: ^Drops,
}

Test_Instance :: struct {
	drops: ^Drops,
	made:  u64,
}

Test_Resources :: struct {
	drops: ^Drops,
	n:     u64,
}

@(rodata)
test_instance_type := Layer_Instance_Type(Test_Instance, Test_Resources) {
	evaluate = proc(instance: ^Test_Instance, _: ^Evaluate_Cx) -> Evaluation {
		return {repaint_after_ns = instance.made}
	},
	create_tile_resources = proc(
		instance: ^Test_Instance,
		_: ^Tile_Cx,
		previous: ^Test_Resources,
	) -> (
		resources: Maybe(Test_Resources),
		err: Error,
	) {
		if previous != nil && previous.n == 1 {
			return nil, nil
		}
		if instance.made == 2 {
			return nil, error_invalid_state("no more")
		}
		instance.made += 1
		return Test_Resources{instance.drops, instance.made}, nil
	},
	prepare = proc(instance: ^Test_Instance, cx: ^Prepare_Cx(Test_Resources), _: ^Draws) {
		if cx.projection_variant == max(Projection_Variant) {
			instance.drops.prepared += 1
		}
	},
	destroy = proc(instance: ^Test_Instance) {instance.drops.instance += 1},
	destroy_tile_resources = proc(resources: ^Test_Resources) {resources.drops.resources += 1},
}

test_layer_type := Layer_Plugin_Type(Test_Layer, Test_Instance, Test_Resources) {
	instance_type = &test_instance_type,
	desc = proc(_: ^Test_Layer) -> Layer_Desc {return {name = "test"}},
	create_instance = proc(plugin: ^Test_Layer, evaluated: ^Evaluated_Layer) -> (instance: Test_Instance, err: Error) {
		if evaluated != nil {
			return {}, error_unsupported("none")
		}
		return Test_Instance{drops = plugin.drops}, nil
	},
	destroy = proc(plugin: ^Test_Layer) {plugin.drops.plugin += 1},
}

// A host that holds the layer it is given, or refuses it.
Test_Registrar :: struct {
	plugin_registrar: Plugin_Registrar,
	refuses:          bool,
	plugin:           support.Erased, // Owned.
	table:            ^Layer_Plugin_Type(struct {}, support.Erased, support.Erased), // Borrowed: valid while `plugin` lives.
}

@(rodata)
test_registrar_vtable := Plugin_Registrar_VTable {
	add_layer_plugin = proc(
		registrar: ^Plugin_Registrar,
		plugin: support.Erased,
		table: ^Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
	) -> (
		err: Error,
	) {
		plugin := plugin
		self := container_of(registrar, Test_Registrar, "plugin_registrar")
		if self.refuses {
			support.erased_destroy(&plugin)
			return error_already_exists("test")
		}
		self.plugin, self.table = plugin, table
		return nil
	},
}

@(test)
port__extension__a_registered_layer_is_called_through_its_erased_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops: Drops
	registrar := Test_Registrar {
		plugin_registrar = {&test_registrar_vtable},
		refuses          = true,
	}
	err := plugin_registrar_add_layer_plugin(&registrar.plugin_registrar, Test_Layer{&drops}, &test_layer_type)
	testing.expect_value(t, err.status, Status.Already_Exists)
	testing.expect_value(t, drops, Drops{plugin = 1})

	registrar.refuses = false
	err = plugin_registrar_add_layer_plugin(&registrar.plugin_registrar, Test_Layer{&drops}, &test_layer_type)
	testing.expect(t, err == nil)
	table := registrar.table
	plugin := (^struct{})(registrar.plugin.ptr)
	testing.expect_value(t, table.desc(plugin).name, "test")
	// A default stays the host's to supply.
	testing.expect(t, table.init == nil && table.query_radius == nil)
	type := table.instance_type
	testing.expect(
		t,
		type.update == nil && type.hit == nil && type.hit_frame == nil && type.lend == nil && type.prepare != nil,
	)

	unsupported: Evaluated_Layer
	_, err = table.create_instance(plugin, &unsupported)
	testing.expect_value(t, err.status, Status.Unsupported)
	instance: support.Erased
	instance, err = table.create_instance(plugin, {})
	testing.expect(t, err == nil)
	made, is_instance := support.erased_get(instance, Test_Instance)
	testing.expect(t, is_instance)

	cx: Tile_Cx
	resources, again: Maybe(support.Erased)
	resources, err = type.create_tile_resources(&instance, &cx, nil)
	testing.expect(t, err == nil)
	first, ok := resources.?
	testing.expect(t, ok)
	value, is_resources := support.erased_get(first, Test_Resources)
	testing.expect(t, is_resources && value.n == 1)
	again, err = type.create_tile_resources(&instance, &cx, &first)
	testing.expect(t, again == nil && err == nil)
	again, err = type.create_tile_resources(&instance, &cx, nil)
	second := again.? or_else {}
	testing.expect_value(t, made.made, 2)
	_, err = type.create_tile_resources(&instance, &cx, &second)
	testing.expect_value(t, err.status, Status.Invalid_State)
	testing.expect_value(t, type.evaluate(&instance, {}).repaint_after_ns, 2)

	prepare_cx := Prepare_Cx(support.Erased) {
		projection_variant = max(Projection_Variant),
	}
	draws: ^Draws
	type.prepare(&instance, &prepare_cx, draws)
	testing.expect_value(t, drops, Drops{plugin = 1, prepared = 1})

	type.destroy_tile_resources(&first)
	support.erased_destroy(&second)
	testing.expect_value(t, drops, Drops{plugin = 1, prepared = 1, resources = 2})
	type.destroy(&instance)
	support.erased_destroy(&instance)
	testing.expect_value(t, drops, Drops{plugin = 1, instance = 1, prepared = 1, resources = 2})
	support.erased_destroy(&registrar.plugin)
	testing.expect_value(t, drops, Drops{plugin = 2, instance = 1, prepared = 1, resources = 2})
}

// A host whose style has one root member and one layer member.
Test_Style :: struct {
	style_view_backend: Style_View,
	member:             u32,
}

@(rodata)
test_style_vtable := Style_View_VTable {
	root_member_any = proc(backend: ^Style_View, name: string) -> any {
		style := container_of(backend, Test_Style, "style_view_backend")
		return any{&style.member, typeid_of(u32)} if name == "a" else {}
	},
	layer_member_any = proc(backend: ^Style_View, index: int, name: string) -> any {
		style := container_of(backend, Test_Style, "style_view_backend")
		return any{&style.member, typeid_of(u32)} if index == 0 && name == "a" else {}
	},
}

@(test)
port__extension__a_style_view_gives_a_member_only_as_its_own_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := Test_Style{{&test_style_vtable}, 7}
	view := &style.style_view_backend
	testing.expect(t, style_view_root_member(view, u32, "a") == &style.member)
	testing.expect(t, style_view_root_member(view, f32, "a") == nil)
	testing.expect(t, style_view_root_member(view, u32, "b") == nil)
	testing.expect(t, style_view_layer_member(view, u32, 0, "a") == &style.member)
	testing.expect(t, style_view_layer_member(view, f32, 0, "a") == nil)
	testing.expect(t, style_view_layer_member(view, u32, 1, "a") == nil)
}
