#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// End-to-end C Plugin ABI tests of:
// - Extended data-driven paint binders (`[2]f32`, `Property_Default_Rotation_Degrees`,
//   `Property_Default_Enum`, `bool`) and `Property_Desc.transitions` /
//   `property_desc_layout_data_driven`
// - `Layer_Desc.reports_content_elevation`, `frame_light`,
//   `Tile_Transform.{volume_depth, depth_setback}`
// - `View_Info.{center, roll_rad, fov_rad}`, `view_eye_world`,
//   `frame_camera_relative_projection`
// - `texture_{id, clone, equal}`, `target_{set_size, holds}`,
//   `resources_write_texture_region`
// - `hit_cx_eval_paint_rotation_degrees`, `hit_cx_eval_layout_*`

import "core:fmt"
import "core:math"
import "core:slice"
import "core:sync"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

// Each entry is what an SDK's `property_desc_*` proc returns for it, written
// out, as a package-level initializer can't call one (`transitions` is
// `property_default_default_transitions`, false for `p-vec2`, which turns it
// off).
phase1_properties := [?]mln_plugin.Property_Desc {
	// Paint slots: 0..4
	{
		name = "p-vec2",
		scope = .Paint,
		data_driven = true,
		attribute_name = "a_vec2",
		default = [2]f32{1.0, 2.0},
		transitions = false,
	},
	{
		name = "p-rot",
		scope = .Paint,
		data_driven = true,
		attribute_name = "a_rot",
		default = mln_plugin.Property_Default_Rotation_Degrees(15.0),
		transitions = true,
	},
	{
		name = "p-enum",
		scope = .Paint,
		data_driven = true,
		attribute_name = "a_enum",
		default = mln_plugin.Property_Default_Enum{variants = {"low", "mid", "high"}, default_index = 0},
		transitions = false,
	},
	{
		name = "p-bool",
		scope = .Paint,
		data_driven = true,
		attribute_name = "a_bool",
		default = false,
		transitions = false,
	},
	// Layout slots: 0..7
	{
		name = "l-f32",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Float(1.0),
		transitions = false,
	},
	{name = "l-bool", scope = .Layout, data_driven = true, default = false, transitions = false},
	{name = "l-color", scope = .Layout, data_driven = true, default = mln_plugin.COLOR_WHITE, transitions = false},
	{name = "l-vec2", scope = .Layout, data_driven = true, default = [2]f32{0.0, 0.0}, transitions = false},
	{
		name = "l-rot",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Rotation_Degrees(0.0),
		transitions = false,
	},
	{
		name = "l-enum",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Enum{variants = {"north", "south"}, default_index = 0},
		transitions = false,
	},
	{name = "l-str", scope = .Layout, data_driven = true, default = "default", transitions = false},
}

// What the plugin saw. `mutex` guards every field after it. The library can
// drop a plugin after the test has its result, so its memory is the process
// allocator's. Crosses threads.
Probe :: struct {
	using arc:                 support.Arc,
	mutex:                     sync.Mutex,
	light:                     Maybe(mln_plugin.Light_Info),
	center:                    Maybe([2]f64), // latitude, longitude
	roll_rad:                  Maybe(f64),
	fov_rad:                   Maybe(f64),
	eye_world:                 Maybe([3]f64),
	cam_rel_center_clip:       Maybe([4]f32),
	proj_with_setback_differs: bool,
	texture_id_matches_clone:  bool,
	target_holds_before_draw:  Maybe(bool),
	target_resize_ok:          bool,
	write_region_ok:           bool,
	hit_paint_rot:             Maybe(f32),
	hit_layout_f32:            Maybe(f32),
	hit_layout_bool:           Maybe(bool),
	hit_layout_color:          Maybe(mln_plugin.Color),
	hit_layout_vec2:           Maybe([2]f32),
	hit_layout_rot:            Maybe(f32),
	hit_layout_enum:           Maybe(u32),
	hit_layout_str:            Maybe(string), // Owned, from `arc.allocator`.
}

// Release it with `support.arc_release`.
probe_create :: proc() -> ^Probe {
	return support.arc_create(Probe{}, probe_destroy, support.process_allocator())
}

// What the refcount's `destroy` runs.
probe_destroy :: proc(self: ^Probe) {
	set_string(&self.hit_layout_str, nil, self)
}

// Assigns `value`, which `slot` takes over, and frees the text it replaces;
// both are from the allocator of the block `arc`.
set_string :: proc(slot: ^Maybe(string), value: Maybe(string), arc: ^support.Arc) {
	if old, ok := slot.?; ok {
		delete(old, arc.allocator)
	}
	slot^ = value
}

result_ok :: proc(value: $T, err: mln_plugin.Error) -> Maybe(T) {
	if err != nil {
		return nil
	}
	return value
}

Phase1_Plugin :: struct {
	probe: ^Probe, // Strong.
}

phase1_plugin_destroy :: proc(plugin: ^Phase1_Plugin) {
	support.arc_release(plugin.probe)
	plugin^ = {}
}

Phase1_Instance :: struct {
	probe:  ^Probe, // Strong.
	tex:    ^mln_plugin.Texture, // Owned.
	target: ^mln_plugin.Target, // Owned.
}

phase1_instance_destroy :: proc(instance: ^Phase1_Instance) {
	support.arc_release(instance.probe)
	mln_plugin.texture_destroy(instance.tex)
	mln_plugin.target_destroy(instance.target)
	instance^ = {}
}

phase1_plugin_type := mln_plugin.Layer_Plugin_Type(Phase1_Plugin, Phase1_Instance, struct {}) {
	instance_type       = &phase1_instance_type,
	desc                = phase1_plugin_desc,
	create_instance     = phase1_plugin_create_instance,
	build_tile_geometry = phase1_plugin_build_tile_geometry,
	query_radius        = phase1_plugin_query_radius,
	destroy             = phase1_plugin_destroy,
}

phase1_plugin_desc :: proc(plugin: ^Phase1_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = "org.maplibre.test-phase1",
		input = .Geometry_Tiles,
		tile_order = .By_Id,
		terrain_mode = .Flat,
		is_volume = false,
		reports_content_elevation = true,
		reads_style_images = false,
		participates_in_placement = false,
		properties = phase1_properties[:],
	}
}

phase1_plugin_create_instance :: proc(
	plugin: ^Phase1_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Phase1_Instance,
	err: mln_plugin.Error,
) {
	return {probe = support.arc_clone(plugin.probe), tex = nil, target = nil}, nil
}

phase1_plugin_build_tile_geometry :: proc(
	plugin: ^Phase1_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	vertices := make([dynamic]u8)
	defer delete(vertices)
	for i in 0 ..< mln_plugin.tile_build_cx_feature_count(cx) {
		info := mln_plugin.tile_build_cx_load_feature(cx, i) or_return
		mln_plugin.loaded_feature_info_destroy(&info)
		mln_plugin.tile_build_cx_populate_binders(cx, 3) or_return
		mln_plugin.tile_build_cx_index_current_feature(cx) or_return
		zeros: [12]u8
		append(&vertices, ..zeros[:])
	}
	if len(vertices) != 0 {
		_ = mln_plugin.tile_geometry_builder_add_vertices(out, vertices[:], len(vertices) / 4, 4) or_return
		_ = mln_plugin.tile_geometry_builder_add_indexes(out, {0, 1, 2}) or_return
		mln_plugin.tile_geometry_builder_add_draw_range(out, mln_plugin.draw_range_indexes(3)) or_return
		mln_plugin.tile_geometry_builder_set_max_elevation(out, 42.0) or_return
	}
	return nil
}

phase1_plugin_query_radius :: proc(
	plugin: ^Phase1_Plugin,
	_geometry: ^mln_plugin.Tile_Geometry,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> f32 {
	return 32.0
}

@(rodata)
phase1_instance_type := mln_plugin.Layer_Instance_Type(Phase1_Instance, struct {}) {
	evaluate = phase1_instance_evaluate,
	update   = phase1_instance_update,
	prepare  = phase1_instance_prepare,
	hit      = phase1_instance_hit,
	destroy  = phase1_instance_destroy,
}

phase1_instance_evaluate :: proc(instance: ^Phase1_Instance, _cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
	return {passes = {.Translucent}}
}

phase1_instance_update :: proc(instance: ^Phase1_Instance, cx: ^mln_plugin.Update_Cx) {
	err := mln_plugin.update_cx_set_elevation_bounds(cx, -5.0, 150.0)
	assert(err == nil, "set_elevation_bounds over C ABI")
}

phase1_instance_prepare :: proc(
	instance: ^Phase1_Instance,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	_draws: ^mln_plugin.Draws,
) {
	frame := cx.frame
	light := mln_plugin.frame_light(frame)
	view := mln_plugin.frame_view(frame)
	vinfo := mln_plugin.view_info(view)
	eye := mln_plugin.view_eye_world(view)
	cx_w, cy_w, world_err := mln_plugin.view_world_from_lat_lng(view, vinfo.center)
	assert(world_err == nil, "world_from_lat_lng")
	mat := mln_plugin.frame_camera_relative_projection(frame, {cx_w, cy_w, 0.0}, true)
	// Column 3 of `mat` is `mat * [0, 0, 0, 1]^T`, the clip position of `origin_world`.
	center_clip := [4]f32{mat[12], mat[13], mat[14], mat[15]}

	proj_with_setback_differs := false
	it := mln_plugin.prepare_cx_tiles(cx)
	if tile, ok := mln_plugin.prepare_cx_tiles_next(&it); ok {
		ubo_a, a_err := mln_plugin.frame_tile_projection(frame, mln_plugin.tile_draw_id(tile), {})
		assert(a_err == nil, "tile_projection default")
		ubo_b, b_err := mln_plugin.frame_tile_projection(
			frame,
			mln_plugin.tile_draw_id(tile),
			{
				translate = {0.0, 0.0},
				translate_anchor = .Map,
				matrix_ = .Main,
				volume_depth = true,
				depth_setback = 0.01,
			},
		)
		assert(b_err == nil, "tile_projection setback")
		proj_with_setback_differs = ubo_a.matrix_ != ubo_b.matrix_
	}

	res := mln_plugin.prepare_cx_resources(cx)
	if instance.tex == nil {
		t, create_err := mln_plugin.resources_create_texture(res, .Rgba8_Unorm, mln_plugin.SAMPLER_STATE_DEFAULT)
		assert(create_err == nil, "create_texture")
		zeros: [4 * 4 * 4]u8
		write_err := mln_plugin.resources_write_texture(res, t, zeros[:], 4, 4)
		assert(write_err == nil, "write_texture")
		instance.tex = t
	}
	tex := instance.tex
	cloned := mln_plugin.texture_clone(tex)
	defer mln_plugin.texture_destroy(cloned)
	texture_id_matches_clone :=
		mln_plugin.texture_id(tex) != 0 &&
		mln_plugin.texture_id(tex) == mln_plugin.texture_id(cloned) &&
		mln_plugin.texture_equal(tex, cloned)
	region: [2 * 2 * 4]u8
	slice.fill(region[:], 255)
	write_region_ok := mln_plugin.resources_write_texture_region(res, tex, region[:], 1, 1, 2, 2) == nil

	if instance.target == nil {
		created, create_err := mln_plugin.resources_create_target(
			res,
			8,
			8,
			.Unsigned_Byte,
			mln_plugin.COLOR_TRANSPARENT,
		)
		assert(create_err == nil, "create_target")
		instance.target = created
	}
	target := instance.target
	target_holds_before_draw := mln_plugin.target_holds(target, res)
	target_resize_ok := mln_plugin.target_set_size(target, res, 16, 16) == nil

	probe := instance.probe
	sync.guard(&probe.mutex)
	probe.light = light
	probe.center = [2]f64{vinfo.center.latitude, vinfo.center.longitude}
	probe.roll_rad = vinfo.roll_rad
	probe.fov_rad = vinfo.fov_rad
	probe.eye_world = eye
	probe.cam_rel_center_clip = center_clip
	probe.proj_with_setback_differs = proj_with_setback_differs
	probe.texture_id_matches_clone = texture_id_matches_clone
	probe.target_holds_before_draw = target_holds_before_draw
	probe.target_resize_ok = target_resize_ok
	probe.write_region_ok = write_region_ok
}

phase1_instance_hit :: proc(instance: ^Phase1_Instance, cx: ^mln_plugin.Hit_Cx) -> mln_plugin.Hit {
	probe := instance.probe
	sync.guard(&probe.mutex)
	probe.hit_paint_rot = result_ok(mln_plugin.hit_cx_eval_paint_rotation_degrees(cx, 1))
	probe.hit_layout_f32 = result_ok(mln_plugin.hit_cx_eval_layout_f32(cx, 0))
	probe.hit_layout_bool = result_ok(mln_plugin.hit_cx_eval_layout_bool(cx, 1))
	probe.hit_layout_color = result_ok(mln_plugin.hit_cx_eval_layout_color(cx, 2))
	probe.hit_layout_vec2 = result_ok(mln_plugin.hit_cx_eval_layout_vec2(cx, 3))
	probe.hit_layout_rot = result_ok(mln_plugin.hit_cx_eval_layout_rotation_degrees(cx, 4))
	probe.hit_layout_enum = result_ok(mln_plugin.hit_cx_eval_layout_enum(cx, 5))
	set_string(
		&probe.hit_layout_str,
		result_ok(mln_plugin.hit_cx_eval_layout_string(cx, 6, probe.arc.allocator)),
		probe,
	)
	return mln_plugin.Hit_In_Place{}
}

@(test)
layer_lifecycle_api__phase1_c_plugin_abi_surface :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	probe := probe_create()
	defer support.arc_release(probe)

	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "registry builder")
	defer registry_builder_destroy(&builder)
	register_err := registry_builder_register_layer(
		&builder,
		Phase1_Plugin{probe = support.arc_clone(probe)},
		&phase1_plugin_type,
	)
	expect_ok(register_err, "register phase1 plugin")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)

	host := c_map_host_make(&registry, 64, 64)
	defer c_map_host_destroy(&host)
	style_json := `{
        "version": 8,
        "center": [0, 0],
        "zoom": 0,
        "state": {
            "hitSize": { "default": 9.5 }
        },
        "light": {
            "anchor": "map",
            "color": "#ff8000",
            "intensity": 0.75,
            "ambient-color": "#0000ff",
            "position": [1.5, 90, 45]
        },
        "sources": {
            "pts": {
                "type": "geojson",
                "data": {
                    "type": "FeatureCollection",
                    "features": [{
                        "type": "Feature",
                        "id": 1,
                        "properties": {
                            "rot": 123,
                            "lf": 9.5,
                            "lb": true,
                            "lc": "#00ff00",
                            "lv": [7, 8],
                            "lr": 270,
                            "le": "south",
                            "ls": "hello"
                        },
                        "geometry": { "type": "Point", "coordinates": [0, 0] }
                    }]
                }
            }
        },
        "layers": [{
            "id": "p1",
            "type": "org.maplibre.test-phase1",
            "source": "pts",
            "layout": {
                "l-f32": ["global-state", "hitSize"],
                "l-bool": ["get", "lb"],
                "l-color": ["get", "lc"],
                "l-vec2": ["get", "lv"],
                "l-rot": ["get", "lr"],
                "l-enum": ["get", "le"],
                "l-str": ["get", "ls"]
            },
            "paint": {
                "p-vec2": ["get", "lv"],
                "p-rot": ["get", "rot"],
                "p-enum": "high",
                "p-bool": true
            }
        }]
    }`
	c_map_host_set_style_json(&host, style_json)
	c_map_host_render_still(&host)

	hits := c_map_host_query_point(&host, 32.0, 32.0, nil)
	defer {
		support.destroy_list(&hits, queried_feature_destroy)
	}
	testing.expectf(t, len(hits) == 1, "expected point feature hit at map center, got %d hits", len(hits))

	sync.guard(&probe.mutex)
	light, has_light := probe.light.?
	if !testing.expect(t, has_light, "light recorded") do return
	testing.expect_value(t, light.anchor, mln_plugin.Light_Anchor.Map)
	testing.expect(t, abs(light.intensity - 0.75) < 1e-4)
	testing.expect(t, abs(light.color.r - 1.0) < 1e-3 && abs(light.color.g - f32(128.0) / f32(255.0)) < 1e-2)
	ambient, has_ambient := light.ambient.?
	if !testing.expect(t, has_ambient, "ambient color sets an override") do return
	testing.expect_value(t, ambient.color, mln_plugin.Color{0.0, 0.0, 1.0, 1.0})
	testing.expect_value(t, ambient.intensity, 0.25)
	// Cartesian position for spherical [1.5, 90, 45] is non-zero.
	pos_len := math.sqrt(
		support.powi(light.position[0], 2) + support.powi(light.position[1], 2) + support.powi(light.position[2], 2),
	)
	testing.expectf(t, abs(pos_len - 1.5) < 1e-3, "expected light radius ~1.5, got %v", pos_len)

	center, has_center := probe.center.?
	if !testing.expect(t, has_center, "center recorded") do return
	lat, lng := center[0], center[1]
	testing.expect(t, abs(lat) < 1e-4 && abs(lng) < 1e-4)
	roll_rad, has_roll := probe.roll_rad.?
	if !testing.expect(t, has_roll, "roll_rad") do return
	testing.expect(t, abs(roll_rad) < 1e-6)
	fov_rad, has_fov := probe.fov_rad.?
	if !testing.expect(t, has_fov, "fov_rad") do return
	testing.expect(t, fov_rad > 0.1)
	eye, has_eye := probe.eye_world.?
	if !testing.expect(t, has_eye, "eye_world") do return
	testing.expect(t, abs(eye[0] - 0.5) < 1e-4 && abs(eye[1] - 0.5) < 1e-4 && eye[2] > 0.0)
	clip, has_clip := probe.cam_rel_center_clip.?
	if !testing.expect(t, has_clip, "cam_rel_center_clip") do return
	testing.expect(t, abs(clip[3]) > 1e-4)
	testing.expect(t, abs(clip[0] / clip[3]) < 1e-3 && abs(clip[1] / clip[3]) < 1e-3)

	testing.expect(t, probe.proj_with_setback_differs, "depth_setback should modify tile projection matrix")
	testing.expect(t, probe.texture_id_matches_clone, "texture_clone should preserve id and equality")
	testing.expect_value(t, probe.target_holds_before_draw, false)
	testing.expect(t, probe.target_resize_ok)
	testing.expect(t, probe.write_region_ok)

	testing.expect_value(t, probe.hit_paint_rot, 123.0)
	testing.expect_value(t, probe.hit_layout_f32, 9.5)
	testing.expect_value(t, probe.hit_layout_bool, true)
	lc, has_lc := probe.hit_layout_color.?
	if !testing.expect(t, has_lc, "hit_layout_color") do return
	testing.expect(t, lc.r < 1e-3 && abs(lc.g - 1.0) < 1e-3 && lc.b < 1e-3)
	testing.expect_value(t, probe.hit_layout_vec2, {7.0, 8.0})
	testing.expect_value(t, probe.hit_layout_rot, 270.0)
	testing.expect_value(t, probe.hit_layout_enum, 1)
	testing.expect_value(t, probe.hit_layout_str, "hello")
}

// What the paint map plugin read, shared as `Probe` is: its mutex guards every
// field after it. The strings and arrays are Owned, from `arc.allocator`.
// Crosses threads.
Map_Probe :: struct {
	using arc:     support.Arc,
	mutex:         sync.Mutex,
	color_keys:    []string,
	body_color:    Maybe(mln_plugin.Color),
	trim_is_const: bool,
	trim_color:    Maybe(mln_plugin.Color),
	missing_color: Maybe(mln_plugin.Color),
	float_keys:    []string,
	glass_f32:     Maybe(f32),
	bool_flag:     Maybe(bool),
	vec2_val:      Maybe([2]f32),
	lat_lng_val:   Maybe(mln_plugin.Lat_Lng),
	rot_val:       Maybe(f32),
	str_val:       Maybe(string),
	enum_str:      Maybe(string),
	enum_idx:      Maybe(u32),
}

// Release it with `support.arc_release`.
map_probe_create :: proc() -> ^Map_Probe {
	return support.arc_create(Map_Probe{}, map_probe_destroy, support.process_allocator())
}

// What the refcount's `destroy` runs.
map_probe_destroy :: proc(self: ^Map_Probe) {
	set_strings(&self.color_keys, nil, self)
	set_strings(&self.float_keys, nil, self)
	set_string(&self.str_val, nil, self)
	set_string(&self.enum_str, nil, self)
}

// `set_string` for an array of strings.
set_strings :: proc(slot: ^[]string, value: []string, arc: ^support.Arc) {
	for text in slot {
		delete(text, arc.allocator)
	}
	delete(slot^, arc.allocator)
	slot^ = value
}

must :: proc(value: $T, err: mln_plugin.Error) -> T {
	assert(err == nil, "paint map entry over C ABI")
	return value
}

// What the `Property_Default_Map`s below point at.
map_props_color := mln_plugin.Property_Default(mln_plugin.COLOR_NONE)
map_props_float := mln_plugin.Property_Default(mln_plugin.Property_Default_Float(1.0))
map_props_bool := mln_plugin.Property_Default(false)
map_props_vec2 := mln_plugin.Property_Default([2]f32{0.0, 0.0})
map_props_lat_lng := mln_plugin.Property_Default(mln_plugin.Lat_Lng{0.0, 0.0})
map_props_rot := mln_plugin.Property_Default(mln_plugin.Property_Default_Rotation_Degrees(0.0))
map_props_str := mln_plugin.Property_Default("")
map_props_enum := mln_plugin.Property_Default(
	mln_plugin.Property_Default_Enum{variants = {"flat", "lit"}, default_index = 1},
)

// Written out as `phase1_properties` is; an entry transitions when its values do.
map_probe_properties := [?]mln_plugin.Property_Desc {
	{
		name = "m-color",
		scope = .Paint,
		data_driven = true,
		attribute_name = "a_mcolor",
		default = &map_props_color,
		transitions = true,
	},
	{
		name = "m-float",
		scope = .Paint,
		data_driven = true,
		attribute_name = "a_mfloat",
		default = &map_props_float,
		transitions = true,
	},
	{
		name = "m-bool",
		scope = .Paint,
		data_driven = true,
		attribute_name = "a_mbool",
		default = &map_props_bool,
		transitions = false,
	},
	{name = "m-vec2", scope = .Paint, data_driven = false, default = &map_props_vec2, transitions = true},
	{name = "m-latlng", scope = .Paint, data_driven = false, default = &map_props_lat_lng, transitions = true},
	{
		name = "m-rot",
		scope = .Paint,
		data_driven = true,
		attribute_name = "a_mrot",
		default = &map_props_rot,
		transitions = true,
	},
	{name = "m-str", scope = .Paint, data_driven = false, default = &map_props_str, transitions = false},
	{
		name = "m-enum",
		scope = .Paint,
		data_driven = true,
		attribute_name = "a_menum",
		default = &map_props_enum,
		transitions = false,
	},
}

Map_Probe_Plugin :: struct {
	probe: ^Map_Probe, // Strong.
}

map_probe_plugin_destroy :: proc(plugin: ^Map_Probe_Plugin) {
	support.arc_release(plugin.probe)
	plugin^ = {}
}

Map_Probe_Instance :: struct {
	probe: ^Map_Probe, // Strong.
}

map_probe_instance_destroy :: proc(instance: ^Map_Probe_Instance) {
	support.arc_release(instance.probe)
	instance^ = {}
}

map_probe_plugin_type := mln_plugin.Layer_Plugin_Type(Map_Probe_Plugin, Map_Probe_Instance, struct {}) {
	instance_type       = &map_probe_instance_type,
	desc                = map_probe_plugin_desc,
	create_instance     = map_probe_plugin_create_instance,
	build_tile_geometry = map_probe_plugin_build_tile_geometry,
	destroy             = map_probe_plugin_destroy,
}

map_probe_plugin_desc :: proc(plugin: ^Map_Probe_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = "org.maplibre.test-paint-maps",
		input = .Geometry_Tiles,
		tile_order = .By_Id,
		terrain_mode = .Flat,
		is_volume = false,
		reports_content_elevation = false,
		reads_style_images = false,
		participates_in_placement = false,
		properties = map_probe_properties[:],
	}
}

map_probe_plugin_create_instance :: proc(
	plugin: ^Map_Probe_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Map_Probe_Instance,
	err: mln_plugin.Error,
) {
	return {probe = support.arc_clone(plugin.probe)}, nil
}

map_probe_plugin_build_tile_geometry :: proc(
	plugin: ^Map_Probe_Plugin,
	_cx: ^mln_plugin.Tile_Build_Cx,
	_builder: ^mln_plugin.Tile_Geometry_Builder,
) -> mln_plugin.Error {
	return nil
}

@(rodata)
map_probe_instance_type := mln_plugin.Layer_Instance_Type(Map_Probe_Instance, struct {}) {
	evaluate = map_probe_instance_evaluate,
	prepare  = map_probe_instance_prepare,
	destroy  = map_probe_instance_destroy,
}

map_probe_instance_evaluate :: proc(
	instance: ^Map_Probe_Instance,
	cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	ev := mln_plugin.evaluate_cx_evaluated(cx)
	p := instance.probe
	allocator := p.arc.allocator
	sync.guard(&p.mutex)
	mc := mln_plugin.evaluated_layer_paint_map(ev, 0)
	set_strings(&p.color_keys, must(mln_plugin.paint_map_keys(mc, allocator)), p)
	p.body_color = must(mln_plugin.paint_map_color(mc, "body"))
	p.trim_is_const = mln_plugin.paint_map_is_constant(mc, "trim")
	p.trim_color = must(mln_plugin.paint_map_color(mc, "trim"))
	p.missing_color = must(mln_plugin.paint_map_color(mc, "missing"))

	mf := mln_plugin.evaluated_layer_paint_map(ev, 1)
	set_strings(&p.float_keys, must(mln_plugin.paint_map_keys(mf, allocator)), p)
	p.glass_f32 = must(mln_plugin.paint_map_f32(mf, "glass"))
	p.bool_flag = must(mln_plugin.paint_map_bool(mln_plugin.evaluated_layer_paint_map(ev, 2), "visible"))
	p.vec2_val = must(mln_plugin.paint_map_vec2(mln_plugin.evaluated_layer_paint_map(ev, 3), "offset"))
	p.lat_lng_val = must(mln_plugin.paint_map_lat_lng(mln_plugin.evaluated_layer_paint_map(ev, 4), "pin"))
	p.rot_val = must(mln_plugin.paint_map_rotation_degrees(mln_plugin.evaluated_layer_paint_map(ev, 5), "turret"))
	set_string(
		&p.str_val,
		must(mln_plugin.paint_map_string(mln_plugin.evaluated_layer_paint_map(ev, 6), "label", allocator)),
		p,
	)
	set_string(
		&p.enum_str,
		must(mln_plugin.paint_map_string(mln_plugin.evaluated_layer_paint_map(ev, 7), "top", allocator)),
		p,
	)
	p.enum_idx = must(mln_plugin.paint_map_enum_index(mln_plugin.evaluated_layer_paint_map(ev, 7), "top"))
	return {passes = {.Translucent}}
}

map_probe_instance_prepare :: proc(
	instance: ^Map_Probe_Instance,
	_cx: ^mln_plugin.Prepare_Cx(struct {}),
	_draws: ^mln_plugin.Draws,
) {
}

@(test)
layer_lifecycle_api__paint_map_properties_round_trip_over_c_abi :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	probe := map_probe_create()
	defer support.arc_release(probe)
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "registry builder")
	defer registry_builder_destroy(&builder)
	register_err := registry_builder_register_layer(
		&builder,
		Map_Probe_Plugin{probe = support.arc_clone(probe)},
		&map_probe_plugin_type,
	)
	expect_ok(register_err, "register map plugin")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)
	host := c_map_host_make(&registry, 64, 64)
	defer c_map_host_destroy(&host)

	style_json := `{
        "version": 8,
        "sources": {
            "pts": {
                "type": "geojson",
                "data": {
                    "type": "FeatureCollection",
                    "features": [{
                        "type": "Feature",
                        "properties": { "trim": "#0000ff" },
                        "geometry": { "type": "Point", "coordinates": [0, 0] }
                    }]
                }
            }
        },
        "layers": [{
            "id": "maps",
            "type": "org.maplibre.test-paint-maps",
            "source": "pts",
            "paint": {
                "m-color": {
                    "body": "#ff0000",
                    "trim": ["get", "trim"],
                    "absent": null
                },
                "m-float": { "glass": 1.0, "tint": 0.4 },
                "m-bool": { "visible": true },
                "m-vec2": { "offset": [3, -4] },
                "m-latlng": { "pin": [-122.25, 37.5] },
                "m-rot": { "turret": 90 },
                "m-str": { "label": "cab" },
                "m-enum": { "top": "flat" }
            }
        }]
    }`
	c_map_host_set_style_json(&host, style_json)
	c_map_host_render_still(&host)

	sync.guard(&probe.mutex)
	testing.expectf(t, slice.equal(probe.color_keys, []string{"body", "trim"}), "got %v", probe.color_keys)
	body, has_body := probe.body_color.?
	if !testing.expect(t, has_body, "body color") do return
	testing.expect(t, abs(body.r - 1.0) < 1e-3 && abs(body.g) < 1e-3 && abs(body.b) < 1e-3)
	testing.expect(t, !probe.trim_is_const)
	testing.expect_value(t, probe.trim_color, nil)
	testing.expect_value(t, probe.missing_color, nil)
	testing.expectf(t, slice.equal(probe.float_keys, []string{"glass", "tint"}), "got %v", probe.float_keys)
	testing.expect_value(t, probe.glass_f32, 1.0)
	testing.expect_value(t, probe.bool_flag, true)
	testing.expect_value(t, probe.vec2_val, {3.0, -4.0})
	ll, has_ll := probe.lat_lng_val.?
	if !testing.expect(t, has_ll, "pin lat_lng") do return
	testing.expect(t, abs(ll.latitude - 37.5) < 1e-4 && abs(ll.longitude - -122.25) < 1e-4)
	testing.expect_value(t, probe.rot_val, 90.0)
	testing.expect_value(t, probe.str_val, "cab")
	testing.expect_value(t, probe.enum_str, "flat")
	testing.expect_value(t, probe.enum_idx, 0)
}

// The property tables written out above are what the SDK's `property_desc_*`
// procs return.
@(test)
port__layer_lifecycle_api__property_tables_are_what_the_sdk_procs_return :: proc(t: ^testing.T) {
	testkit.begin(t)
	props := [?]mln_plugin.Property_Desc {
		mln_plugin.property_desc_paint_data_driven("p-vec2", "a_vec2", [2]f32{1.0, 2.0}),
		mln_plugin.property_desc_paint_data_driven(
			"p-rot",
			"a_rot",
			mln_plugin.Property_Default_Rotation_Degrees(15.0),
		),
		mln_plugin.property_desc_paint_data_driven("p-enum", "a_enum", phase1_properties[2].default),
		mln_plugin.property_desc_paint_data_driven("p-bool", "a_bool", false),
		mln_plugin.property_desc_layout_data_driven("l-f32", mln_plugin.Property_Default_Float(1.0)),
		mln_plugin.property_desc_layout_data_driven("l-bool", false),
		mln_plugin.property_desc_layout_data_driven("l-color", mln_plugin.COLOR_WHITE),
		mln_plugin.property_desc_layout_data_driven("l-vec2", [2]f32{0.0, 0.0}),
		mln_plugin.property_desc_layout_data_driven("l-rot", mln_plugin.Property_Default_Rotation_Degrees(0.0)),
		mln_plugin.property_desc_layout_data_driven("l-enum", phase1_properties[9].default),
		mln_plugin.property_desc_layout_data_driven("l-str", "default"),
	}
	props[0].transitions = false
	expect_descs(t, phase1_properties[:], props[:])
	map_props := [?]mln_plugin.Property_Desc {
		mln_plugin.property_desc_paint_data_driven("m-color", "a_mcolor", &map_props_color),
		mln_plugin.property_desc_paint_data_driven("m-float", "a_mfloat", &map_props_float),
		mln_plugin.property_desc_paint_data_driven("m-bool", "a_mbool", &map_props_bool),
		mln_plugin.property_desc_paint("m-vec2", &map_props_vec2),
		mln_plugin.property_desc_paint("m-latlng", &map_props_lat_lng),
		mln_plugin.property_desc_paint_data_driven("m-rot", "a_mrot", &map_props_rot),
		mln_plugin.property_desc_paint("m-str", &map_props_str),
		mln_plugin.property_desc_paint_data_driven("m-enum", "a_menum", &map_props_enum),
	}
	expect_descs(t, map_probe_properties[:], map_props[:])
}

expect_descs :: proc(t: ^testing.T, actual, expected: []mln_plugin.Property_Desc, loc := #caller_location) {
	if !testing.expect_value(t, len(actual), len(expected), loc = loc) do return
	for desc, i in actual {
		want := expected[i]
		testing.expect_value(t, desc.name, want.name, loc = loc)
		testing.expect_value(t, desc.scope, want.scope, loc = loc)
		testing.expect_value(t, desc.data_driven, want.data_driven, loc = loc)
		testing.expect_value(t, desc.paint_lays_out, want.paint_lays_out, loc = loc)
		testing.expect_value(t, desc.attribute_name, want.attribute_name, loc = loc)
		testing.expect_value(t, desc.transitions, want.transitions, loc = loc)
		// The enums' lists are the table's own.
		_, is_enum := desc.default.(mln_plugin.Property_Default_Enum)
		testing.expect(t, is_enum || fmt.tprint(desc.default) == fmt.tprint(want.default), desc.name, loc = loc)
	}
}
