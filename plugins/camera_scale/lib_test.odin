#+test
#+private file
package mln_plugins_camera_scale

import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

@(test)
port__lib__evaluate_returns_meters_per_pixel_or_the_missing_camera_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	table := &camera_scale_plugin_type
	plugin := Camera_Scale_Plugin{}
	testing.expect_value(t, table.name, "org.maplibre.mlnrs.plugin.camera-scale")
	testing.expect(t, table.destroy == nil)

	// Every other field differs, so reading a wrong one shows.
	camera := mln_plugin.Expr_Camera {
		zoom             = 1,
		bearing          = 2,
		pitch            = 3,
		roll             = 4,
		field_of_view    = 5,
		center_altitude  = 6,
		viewport_width   = 7,
		viewport_height  = 8,
		meters_per_pixel = 19.109,
	}
	cx := mln_plugin.Expr_Eval_Cx {
		camera = &camera,
	}
	value, err := table.evaluate(&plugin, 0, nil, &cx, context.allocator)
	testing.expect_value(t, err, nil)
	number, is_number := value.(f64)
	testing.expect(t, is_number)
	testing.expect_value(t, number, 19.109)

	// The overload index and the arguments are ignored.
	value, err = table.evaluate(&plugin, 7, {true}, &cx, context.allocator)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, value.(f64) or_else 0, 19.109)

	none: mln_plugin.Expr_Eval_Cx
	value, err = table.evaluate(&plugin, 0, nil, &none, context.allocator)
	testing.expect_value(t, err.? or_else "", "org.maplibre.mlnrs.plugin.camera-scale requires camera context")
	_, is_null := value.(mln_plugin.Expr_Value_Null)
	testing.expect(t, is_null)
}

@(test)
port__lib__overloads_is_one_number_without_parameters_that_reads_the_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := Camera_Scale_Plugin{}
	expect_overloads(t, camera_scale_plugin_type.overloads(&plugin, context.allocator))
}

// Takes ownership of `overloads`, which are from `context.allocator`.
expect_overloads :: proc(t: ^testing.T, overloads: []mln_plugin.Expr_Overload_Desc) {
	defer {
		support.destroy_all(overloads[:], mln_plugin.expr_overload_desc_destroy)
		delete(overloads, context.allocator)
	}
	if !testing.expect_value(t, len(overloads), 1) {
		return
	}
	params, is_fixed := overloads[0].params.([dynamic]mln_plugin.Expr_Type)
	testing.expect(t, is_fixed)
	testing.expect_value(t, len(params), 0)
	// The array comes from the caller's allocator.
	testing.expect(t, params.allocator == context.allocator)
	_, is_number := overloads[0].result.(mln_plugin.Expr_Type_Number)
	testing.expect(t, is_number)
	testing.expect_value(t, overloads[0].capabilities, mln_plugin.Expr_Capabilities{.Camera})
}

// A host that calls the plugin it is given, then drops it and returns `err`.
Host :: struct {
	registrar: mln_plugin.Plugin_Registrar,
	t:         ^testing.T,
	calls:     int,
	err:       mln_plugin.Error,
}

@(rodata)
host_vtable := mln_plugin.Plugin_Registrar_VTable {
	add_expression_plugin = host_add_expression_plugin,
}

host_add_expression_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	table: ^mln_plugin.Expression_Plugin_Type(struct {}),
) -> mln_plugin.Error {
	host := container_of(registrar, Host, "registrar")
	plugin := plugin
	defer support.erased_destroy(&plugin)
	host.calls += 1
	_, is_camera_scale := support.erased_get(plugin, Camera_Scale_Plugin)
	testing.expect(host.t, is_camera_scale)
	unit := (^struct{})(plugin.ptr)
	testing.expect_value(host.t, table.name, CAMERA_SCALE_EXPRESSION)
	expect_overloads(host.t, table.overloads(unit, context.allocator))
	return host.err
}

@(test)
port__lib__register_adds_the_expression_and_returns_the_hosts_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := Host {
		registrar = {vtable = &host_vtable},
		t = t,
	}
	testing.expect(t, register(&host.registrar) == nil)
	testing.expect_value(t, host.calls, 1)

	host.err = mln_plugin.error_already_exists("taken")
	testing.expect(t, register(&host.registrar) == host.err)
	testing.expect_value(t, host.calls, 2)
}
