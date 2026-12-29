#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// A plugin layer's `build_tile_geometry` over the C Plugin ABI: empty builds,
// `MLN_STATUS_UNSUPPORTED`, and errors are isolated to the plugin layer so
// other layers on the same tile still draw.

import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support/testkit"

// What a build of a tile's geometry returns.
Build :: #type proc() -> mln_plugin.Error

Geometry_Plugin :: struct {
	built: Build,
}

Geometry_Instance :: struct {}

geometry_plugin_type := mln_plugin.Layer_Plugin_Type(Geometry_Plugin, Geometry_Instance, struct {}) {
	instance_type       = &geometry_instance_type,
	desc                = geometry_plugin_desc,
	create_instance     = geometry_plugin_create_instance,
	build_tile_geometry = geometry_plugin_build_tile_geometry,
}

geometry_plugin_desc :: proc(plugin: ^Geometry_Plugin) -> mln_plugin.Layer_Desc {
	return {name = "org.maplibre.test-geometry-layer", input = .Geometry_Tiles}
}

geometry_plugin_create_instance :: proc(
	plugin: ^Geometry_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Geometry_Instance,
	err: mln_plugin.Error,
) {
	return {}, nil
}

geometry_plugin_build_tile_geometry :: proc(
	plugin: ^Geometry_Plugin,
	_cx: ^mln_plugin.Tile_Build_Cx,
	_out: ^mln_plugin.Tile_Geometry_Builder,
) -> mln_plugin.Error {
	return plugin.built()
}

@(rodata)
geometry_instance_type := mln_plugin.Layer_Instance_Type(Geometry_Instance, struct {}) {
	evaluate = geometry_instance_evaluate,
}

geometry_instance_evaluate :: proc(
	instance: ^Geometry_Instance,
	_cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	return {passes = {.Translucent}}
}

STYLE :: `{
  "version": 8,
  "center": [0, 0],
  "zoom": 0,
  "sources": {
    "shapes": {
      "type": "geojson",
      "data": {
        "type": "Feature",
        "properties": {},
        "geometry": {
          "type": "Polygon",
          "coordinates": [[[-60, -60], [60, -60], [60, 60], [-60, 60], [-60, -60]]]
        }
      }
    }
  },
  "layers": [
    {
      "id": "built-in-fill",
      "type": "fill",
      "source": "shapes",
      "paint": { "fill-color": "#00ff00" }
    },
    {
      "id": "geometry",
      "type": "org.maplibre.test-geometry-layer",
      "source": "shapes"
    }
  ]
}`

@(test)
tile_geometry_plugin__plugin_tile_geometry_empty_unsupported_and_error_do_not_blank_sibling_layers :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	cases := [3]Build {
		proc() -> mln_plugin.Error {return nil},
		proc() -> mln_plugin.Error {return mln_plugin.error_unsupported("build_tile_geometry not implemented")},
		proc() -> mln_plugin.Error {return mln_plugin.error_invalid_state("plugin geometry failure")},
	}
	for built in cases {
		builder, builder_err := registry_builder_with_builtins()
		expect_ok(builder_err, "RegistryBuilder::new")
		defer registry_builder_destroy(&builder)
		register_err := registry_builder_register_layer(&builder, Geometry_Plugin{built}, &geometry_plugin_type)
		expect_ok(register_err, "register_layer")
		registry, build_err := registry_builder_build(builder)
		builder = {}
		expect_ok(build_err, "build registry")
		defer registry_destroy(&registry)
		host := c_map_host_make(&registry, 64, 64)
		defer c_map_host_destroy(&host)
		c_map_host_set_style_json(&host, STYLE)
		c_map_host_render_still(&host)
		image := c_map_host_read_image(&host)
		defer readback_image_destroy(&image)
		center := readback_image_pixel(&image, 32, 32)
		testing.expectf(
			t,
			center == {0, 255, 0, 255},
			"built-in sibling layer must still render on the tile, got %v",
			center,
		)
	}
}
