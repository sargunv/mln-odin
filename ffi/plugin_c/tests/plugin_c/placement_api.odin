#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// End-to-end C Plugin ABI tests of a layer that takes part in placement:
// - `Layer_Desc.participates_in_placement`
// - `tile_geometry_builder_add_collision_item`
// - `Evaluation.placement` (`Placement_Params`, `Overlap_Mode`)
// - `tile_placement_{version, states}` & `Frame_Info.placement_fade`
// - `query_rendered_features` via shared `Collision_Index`
// - Style-order interleaving with built-in `symbol` layers

import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

// What the plugin saw. `mutex` guards every field after it. The library can
// drop a plugin after the test has its result, so its memory is the process
// allocator's. Crosses threads.
Probe :: struct {
	using arc:         support.Arc,
	mutex:             sync.Mutex,
	placement_fade:    Maybe(f32),
	placement_version: u64,
	placement_states:  []mln_plugin.Placement_Item_State, // Owned, from `arc.allocator`.
}

// Release it with `support.arc_release`.
probe_create :: proc() -> ^Probe {
	return support.arc_create(Probe{}, probe_destroy, support.process_allocator())
}

// What the refcount's `destroy` runs.
probe_destroy :: proc(self: ^Probe) {
	delete(self.placement_states, self.arc.allocator)
}

Placing_Plugin :: struct {
	probe: ^Probe, // Strong.
}

placing_plugin_destroy :: proc(plugin: ^Placing_Plugin) {
	support.arc_release(plugin.probe)
	plugin^ = {}
}

Placing_Instance :: struct {
	probe: ^Probe, // Strong.
}

placing_instance_destroy :: proc(instance: ^Placing_Instance) {
	support.arc_release(instance.probe)
	instance^ = {}
}

placing_plugin_type := mln_plugin.Layer_Plugin_Type(Placing_Plugin, Placing_Instance, struct {}) {
	instance_type       = &placing_instance_type,
	desc                = placing_plugin_desc,
	create_instance     = placing_plugin_create_instance,
	build_tile_geometry = placing_plugin_build_tile_geometry,
	destroy             = placing_plugin_destroy,
}

placing_plugin_desc :: proc(plugin: ^Placing_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = "org.maplibre.test-phase3-placing",
		input = .Geometry_Tiles,
		tile_order = .By_Id,
		terrain_mode = .Flat,
		is_volume = false,
		reports_content_elevation = false,
		reads_style_images = false,
		participates_in_placement = true,
		properties = nil,
	}
}

placing_plugin_create_instance :: proc(
	plugin: ^Placing_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Placing_Instance,
	err: mln_plugin.Error,
) {
	return {probe = support.arc_clone(plugin.probe)}, nil
}

placing_plugin_build_tile_geometry :: proc(
	plugin: ^Placing_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	for i in 0 ..< mln_plugin.tile_build_cx_feature_count(cx) {
		info := mln_plugin.tile_build_cx_load_feature(cx, i) or_return
		defer mln_plugin.loaded_feature_info_destroy(&info)
		ring := mln_plugin.tile_build_cx_feature_ring(cx, 0)
		assert(ring != nil, "point feature has ring 0")
		pt := ring[0]
		// Feature 0 gets sort_key 20.0, feature 1 gets sort_key 5.0 (places first),
		// feature 2 gets sort_key 10.0 (distant, places independently).
		mln_plugin.tile_geometry_builder_add_collision_item(
			out,
			{
				anchor = ([2]f32)(pt),
				elevation = 0.0,
				base_box_px = {-16.0, -16.0, 16.0, 16.0},
				sort_key = 20.0 if i == 0 else 5.0 if i == 1 else 10.0,
				cross_tile_key = 0,
				feature_index = u32(info.feature_index),
			},
		) or_return
		mln_plugin.tile_build_cx_index_current_feature(cx) or_return
	}
	return nil
}

@(rodata)
placing_instance_type := mln_plugin.Layer_Instance_Type(Placing_Instance, struct {}) {
	evaluate = placing_instance_evaluate,
	prepare  = placing_instance_prepare,
	destroy  = placing_instance_destroy,
}

placing_instance_evaluate :: proc(instance: ^Placing_Instance, _cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
	placement := mln_plugin.PLACEMENT_PARAMS_DEFAULT
	placement.overlap = .Never
	return {passes = {.Translucent}, placement = placement}
}

placing_instance_prepare :: proc(
	instance: ^Placing_Instance,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	_out: ^mln_plugin.Draws,
) {
	p := instance.probe
	sync.guard(&p.mutex)
	p.placement_fade = mln_plugin.frame_info(cx.frame).placement_fade
	for i in 0 ..< mln_plugin.prepare_cx_tile_count(cx) {
		tile := mln_plugin.prepare_cx_tile(cx, i)
		if tile == nil {
			continue
		}
		version := mln_plugin.tile_placement_version(tile)
		if version > 0 {
			p.placement_version = version
			delete(p.placement_states, p.arc.allocator)
			p.placement_states = slice.clone(mln_plugin.tile_placement_states(tile), p.arc.allocator)
		}
	}
}

// Compares field by field, as the states have padding.
expect_placement_states :: proc(
	t: ^testing.T,
	probe: ^Probe,
	expected: []mln_plugin.Placement_Item_State,
	message: string,
	loc := #caller_location,
) {
	sync.guard(&probe.mutex)
	equal := len(probe.placement_states) == len(expected)
	if equal {
		for state, i in probe.placement_states {
			equal &&= state.opacity == expected[i].opacity && state.placed == expected[i].placed
		}
	}
	testing.expectf(t, equal, "%s; got %v", message, probe.placement_states, loc = loc)
}

// Frees `hits` with its features.
queried_features_destroy :: proc(hits: ^[dynamic]Queried_Feature) {
	support.destroy_all(hits[:], queried_feature_destroy)
	delete(hits^)
	hits^ = nil
}

@(test)
placement_api__phase3_c_plugin_placement_and_query :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	probe := probe_create()
	defer support.arc_release(probe)
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "registry builder")
	defer registry_builder_destroy(&builder)
	register_err := registry_builder_register_layer(
		&builder,
		Placing_Plugin{probe = support.arc_clone(probe)},
		&placing_plugin_type,
	)
	expect_ok(register_err, "register placing plugin")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)

	host := c_map_host_make(&registry, 256, 256)
	defer c_map_host_destroy(&host)
	style_json := `{
        "version": 8,
        "center": [0, 0],
        "zoom": 0,
        "sources": {
            "pts": {
                "type": "geojson",
                "data": {
                    "type": "FeatureCollection",
                    "features": [
                        {
                            "type": "Feature",
                            "properties": { "name": "loser" },
                            "geometry": { "type": "Point", "coordinates": [0, 0] }
                        },
                        {
                            "type": "Feature",
                            "properties": { "name": "winner" },
                            "geometry": { "type": "Point", "coordinates": [0, 0] }
                        },
                        {
                            "type": "Feature",
                            "properties": { "name": "distant" },
                            "geometry": { "type": "Point", "coordinates": [80, 0] }
                        }
                    ]
                }
            }
        },
        "layers": [{
            "id": "pins",
            "type": "org.maplibre.test-phase3-placing",
            "source": "pts"
        }]
    }`
	c_map_host_set_style_json(&host, style_json)
	c_map_host_render_still(&host)

	{
		sync.guard(&probe.mutex)
		testing.expectf(
			t,
			probe.placement_fade == 1.0,
			"static mode placement_fade must be 1.0; got %v",
			probe.placement_fade,
		)
		testing.expect(t, probe.placement_version >= 1, "placement_version must advance after placement")
	}
	expect_placement_states(
		t,
		probe,
		{{opacity = 0.0, placed = false}, {opacity = 1.0, placed = true}, {opacity = 1.0, placed = true}},
		"item 1 (sort_key 5) must beat colliding item 0 (sort_key 20); distant item 2 must place",
	)

	// Center pixel (128, 128) maps to (0, 0): query_rendered_features must return only the placed winner!
	hits := c_map_host_query_point(&host, 128.0, 128.0, nil)
	defer queried_features_destroy(&hits)
	if !testing.expectf(t, len(hits) == 1, "expected only the placed item at viewport center; got %v", hits) do return
	testing.expect_value(t, hits[0].layer_id, "pins")
	testing.expectf(
		t,
		strings.contains(hits[0].feature_json, "winner"),
		"expected winner feature; got %s",
		hits[0].feature_json,
	)
}

@(test)
placement_api__phase3_c_plugin_interleaves_with_builtin_symbol_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	probe := probe_create()
	defer support.arc_release(probe)
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "registry builder")
	defer registry_builder_destroy(&builder)
	register_err := registry_builder_register_layer(
		&builder,
		Placing_Plugin{probe = support.arc_clone(probe)},
		&placing_plugin_type,
	)
	expect_ok(register_err, "register placing plugin")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)

	host := c_map_host_make(&registry, 256, 256)
	defer c_map_host_destroy(&host)
	// 1) Built-in symbol layer ABOVE the placing plugin layer -> symbol wins at (0, 0), plugin does not place.
	style_symbol_above := `{
        "version": 8,
        "center": [0, 0],
        "zoom": 0,
        "sources": {
            "pts": {
                "type": "geojson",
                "data": {
                    "type": "FeatureCollection",
                    "features": [{
                        "type": "Feature",
                        "properties": { "name": "center" },
                        "geometry": { "type": "Point", "coordinates": [0, 0] }
                    }]
                }
            }
        },
        "layers": [
            {
                "id": "plugin-pins",
                "type": "org.maplibre.test-phase3-placing",
                "source": "pts"
            },
            {
                "id": "builtin-icons",
                "type": "symbol",
                "source": "pts",
                "layout": {
                    "icon-image": "dot"
                }
            }
        ]
    }`
	c_map_host_set_style_json(&host, style_symbol_above)
	icon_pixels: [32 * 32 * 4]u8
	slice.fill(icon_pixels[:], 255)
	c_map_host_set_style_image(&host, "dot", 32, 32, icon_pixels[:], 1.0, false)
	c_map_host_render_still(&host)

	expect_placement_states(
		t,
		probe,
		{{opacity = 0.0, placed = false}},
		"built-in symbol layer above plugin layer must block the plugin item in style order",
	)
	{
		hits := c_map_host_query_point(&host, 128.0, 128.0, nil)
		defer queried_features_destroy(&hits)
		if !testing.expectf(t, len(hits) == 1, "expected only built-in symbol hit; got %v", hits) do return
		testing.expect_value(t, hits[0].layer_id, "builtin-icons")
	}

	// 2) Flip order: placing plugin layer ABOVE built-in symbol layer -> plugin wins at (0, 0) and blocks symbol.
	style_plugin_above := `{
        "version": 8,
        "center": [0, 0],
        "zoom": 0,
        "sources": {
            "pts": {
                "type": "geojson",
                "data": {
                    "type": "FeatureCollection",
                    "features": [{
                        "type": "Feature",
                        "properties": { "name": "center" },
                        "geometry": { "type": "Point", "coordinates": [0, 0] }
                    }]
                }
            }
        },
        "layers": [
            {
                "id": "builtin-icons",
                "type": "symbol",
                "source": "pts",
                "layout": {
                    "icon-image": "dot"
                }
            },
            {
                "id": "plugin-pins",
                "type": "org.maplibre.test-phase3-placing",
                "source": "pts"
            }
        ]
    }`
	c_map_host_set_style_json(&host, style_plugin_above)
	c_map_host_set_style_image(&host, "dot", 32, 32, icon_pixels[:], 1.0, false)
	c_map_host_render_still(&host)

	expect_placement_states(
		t,
		probe,
		{{opacity = 1.0, placed = true}},
		"plugin layer above built-in symbol layer must place first and win in style order",
	)
	hits := c_map_host_query_point(&host, 128.0, 128.0, nil)
	defer queried_features_destroy(&hits)
	if !testing.expectf(t, len(hits) == 1, "expected only plugin hit when plugin blocks symbol; got %v", hits) do return
	testing.expect_value(t, hits[0].layer_id, "plugin-pins")
}
