// The `org.maplibre.mlnrs.plugin.camera-scale` style expression,
// `Camera_Scale_Plugin`: the ground resolution at the camera's center, in
// meters per logical pixel.
//
// It is built solely on the plugin SDK, so it registers alike on an in-process
// registry and over the C plugin ABI.
package mln_plugins_camera_scale

import "base:runtime"
import mln_plugin "mln:plugin_sdk"

// Style expression name for `Camera_Scale_Plugin`.
CAMERA_SCALE_EXPRESSION :: "org.maplibre.mlnrs.plugin.camera-scale"

// `["org.maplibre.mlnrs.plugin.camera-scale"] -> number` (`CAMERA` capability).
//
// Returns `meters_per_pixel` at the camera center.
Camera_Scale_Plugin :: struct {}

// The type of `Camera_Scale_Plugin`, which `register` adds. It owns nothing, so
// `destroy` is nil.
@(rodata)
camera_scale_plugin_type := mln_plugin.Expression_Plugin_Type(Camera_Scale_Plugin) {
	name      = CAMERA_SCALE_EXPRESSION,
	overloads = camera_scale_plugin_overloads,
	evaluate  = camera_scale_plugin_evaluate,
}

// Returns memory from `allocator`; the caller frees each descriptor with
// `expr_overload_desc_destroy`, then the array.
@(private = "file")
camera_scale_plugin_overloads :: proc(
	plugin: ^Camera_Scale_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	overloads := make([dynamic]mln_plugin.Expr_Overload_Desc, 0, 1, allocator)
	append(
		&overloads,
		mln_plugin.Expr_Overload_Desc {
			params = make([dynamic]mln_plugin.Expr_Type, allocator),
			result = mln_plugin.Expr_Type_Number{},
			capabilities = {.Camera},
		},
	)
	return overloads[:]
}

// The error text is a constant.
@(private = "file")
camera_scale_plugin_evaluate :: proc(
	plugin: ^Camera_Scale_Plugin,
	overload_index: int,
	args: []mln_plugin.Expr_Arg,
	cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	camera := cx.camera
	if camera == nil {
		return {}, "org.maplibre.mlnrs.plugin.camera-scale requires camera context"
	}
	return camera.meters_per_pixel, nil
}

// Registers `Camera_Scale_Plugin` on `registrar`.
register :: proc(registrar: ^mln_plugin.Plugin_Registrar) -> (err: mln_plugin.Error) {
	return mln_plugin.plugin_registrar_add_expression_plugin(
		registrar,
		Camera_Scale_Plugin{},
		&camera_scale_plugin_type,
	)
}
