#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// End-to-end C Plugin ABI tests of:
// - `TILE_EXTENT` constant (`8192`)
// - `Loaded_Feature_Info.id` (`u64`, `i64`, `string` via `promoteId`, nil)
// - `Layer_Desc.reads_style_images` + `tile_build_cx_depend_on_image`
// - `prepare_cx_style_image_{version, info, pixels}`
// - `prepare_cx_{request_repaint, request_repaint_after_ns}`
// - `prepare_cx_tile_resources` errors for a tile id the host rejects
// - `mln_plugin_c.clock_now_ns`

import "core:slice"
import "core:sync"
import "core:testing"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin_c "mln:ffi/plugin_c"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

// What the plugin saw. `mutex` guards every field after it. The library can
// drop a plugin after the test has its result, so its memory is the process
// allocator's; the arrays and what they hold are Owned, from `arc.allocator`.
// Crosses threads.
Probe :: struct {
	using arc:                  support.Arc,
	mutex:                      sync.Mutex,
	feature_ids:                [dynamic]Maybe(mln_plugin.Feature_Id),
	build_count:                int,
	seen_versions:              [dynamic]u64,
	seen_info:                  Maybe(mln_plugin.Style_Image_Info),
	seen_pixels:                Maybe([]u8),
	texture:                    Maybe(u64),
	writable:                   bool,
	missing_info:               Maybe(mln_plugin.Style_Image_Info),
	missing_pixels_present:     bool,
	invalid_tile_lookup_failed: bool,
}

// Release it with `support.arc_release`.
probe_create :: proc() -> ^Probe {
	allocator := support.process_allocator()
	return support.arc_create(
		Probe {
			feature_ids = make([dynamic]Maybe(mln_plugin.Feature_Id), allocator),
			seen_versions = make([dynamic]u64, allocator),
		},
		probe_destroy,
		allocator,
	)
}

// What the refcount's `destroy` runs.
probe_destroy :: proc(self: ^Probe) {
	feature_ids_destroy(&self.feature_ids)
	delete(self.seen_versions)
	if pixels, ok := self.seen_pixels.?; ok {
		delete(pixels, self.arc.allocator)
	}
}

// Frees `ids`, whose strings come from the array's allocator.
feature_ids_destroy :: proc(ids: ^[dynamic]Maybe(mln_plugin.Feature_Id)) {
	for &id in ids {
		if value, ok := &id.?; ok {
			mln_plugin.feature_id_destroy(value, ids.allocator)
		}
	}
	delete(ids^)
	ids^ = nil
}

Phase2_Plugin :: struct {
	probe: ^Probe, // Strong.
}

phase2_plugin_destroy :: proc(plugin: ^Phase2_Plugin) {
	support.arc_release(plugin.probe)
	plugin^ = {}
}

Phase2_Instance :: struct {
	texture: ^mln_plugin.Texture, // Owned.
	probe:   ^Probe, // Strong.
}

phase2_instance_destroy :: proc(instance: ^Phase2_Instance) {
	mln_plugin.texture_destroy(instance.texture)
	support.arc_release(instance.probe)
	instance^ = {}
}

phase2_plugin_type := mln_plugin.Layer_Plugin_Type(Phase2_Plugin, Phase2_Instance, struct {}) {
	instance_type       = &phase2_instance_type,
	desc                = phase2_plugin_desc,
	create_instance     = phase2_plugin_create_instance,
	build_tile_geometry = phase2_plugin_build_tile_geometry,
	destroy             = phase2_plugin_destroy,
}

phase2_plugin_desc :: proc(plugin: ^Phase2_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = "org.maplibre.test-phase2",
		input = .Geometry_Tiles,
		tile_order = .By_Id,
		terrain_mode = .Flat,
		is_volume = false,
		reports_content_elevation = false,
		reads_style_images = true,
		participates_in_placement = false,
		properties = nil,
	}
}

phase2_plugin_create_instance :: proc(
	plugin: ^Phase2_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Phase2_Instance,
	err: mln_plugin.Error,
) {
	return {texture = nil, probe = support.arc_clone(plugin.probe)}, nil
}

phase2_plugin_build_tile_geometry :: proc(
	plugin: ^Phase2_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	p := plugin.probe
	// Moved into the probe at the end.
	ids := make([dynamic]Maybe(mln_plugin.Feature_Id), p.arc.allocator)
	defer feature_ids_destroy(&ids)
	vertices := make([dynamic]u8)
	defer delete(vertices)
	for i in 0 ..< mln_plugin.tile_build_cx_feature_count(cx) {
		info := mln_plugin.tile_build_cx_load_feature(cx, i, ids.allocator) or_return
		append(&ids, info.id)
		zeros: [8]u8
		append(&vertices, ..zeros[:])
		mln_plugin.tile_build_cx_populate_binders(cx, i + 1) or_return
		mln_plugin.tile_build_cx_index_current_feature(cx) or_return
	}
	mln_plugin.tile_build_cx_depend_on_image(cx, "anim-icon") or_return
	if len(vertices) != 0 {
		_ = mln_plugin.tile_geometry_builder_add_vertices(out, vertices[:], len(vertices) / 8, 8) or_return
		idx := make([dynamic]u16)
		defer delete(idx)
		for i in 0 ..< u16(len(vertices) / 8) {
			append(&idx, i)
		}
		_ = mln_plugin.tile_geometry_builder_add_indexes(out, idx[:]) or_return
		mln_plugin.tile_geometry_builder_add_draw_range(out, mln_plugin.draw_range_indexes(u32(len(idx)))) or_return
	}
	sync.guard(&p.mutex)
	p.build_count += 1
	// The old ids leave with `ids`.
	p.feature_ids, ids = ids, p.feature_ids
	return nil
}

@(rodata)
phase2_instance_type := mln_plugin.Layer_Instance_Type(Phase2_Instance, struct {}) {
	evaluate = phase2_instance_evaluate,
	prepare  = phase2_instance_prepare,
	destroy  = phase2_instance_destroy,
}

phase2_instance_evaluate :: proc(instance: ^Phase2_Instance, _cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
	return {passes = {.Translucent}}
}

phase2_instance_prepare :: proc(
	instance: ^Phase2_Instance,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	_out: ^mln_plugin.Draws,
) {
	p := instance.probe
	// Exercise both prepare-time repaint hooks over C ABI (safe no-ops in static mode).
	mln_plugin.prepare_cx_request_repaint(cx)
	mln_plugin.prepare_cx_request_repaint_after_ns(cx, 50_000_000)

	version := mln_plugin.prepare_cx_style_image_version(cx)
	info, has_info := mln_plugin.prepare_cx_style_image_info(cx, "anim-icon")
	pixels: Maybe([]u8)
	if borrowed := mln_plugin.prepare_cx_style_image_pixels(cx, "anim-icon"); borrowed != nil {
		pixels = slice.clone(borrowed, p.arc.allocator)
	}
	texture := mln_plugin.prepare_cx_style_image_texture(cx, "anim-icon")
	writable := false
	if texture != nil {
		res := mln_plugin.prepare_cx_resources(cx)
		writable = mln_plugin.resources_write_texture(res, texture, {0, 0, 0, 0}, 1, 1) == nil
	}
	mln_plugin.texture_destroy(instance.texture)
	instance.texture = texture
	missing_info := testkit.maybe(mln_plugin.prepare_cx_style_image_info(cx, "does-not-exist"))
	missing_pixels_present := mln_plugin.prepare_cx_style_image_pixels(cx, "does-not-exist") != nil
	invalid_tile := mln_plugin.Tile_Id {
		overscaled_z = 0,
		wrap         = 0,
		canonical_z  = 1,
		canonical_x  = 0,
		canonical_y  = 0,
	}
	_, lookup_err := mln_plugin.prepare_cx_tile_resources(cx, invalid_tile)
	invalid_tile_lookup_failed := lookup_err != nil

	sync.guard(&p.mutex)
	append(&p.seen_versions, version)
	if has_info {
		p.seen_info = info
	}
	if old, ok := p.seen_pixels.?; ok {
		delete(old, p.arc.allocator)
	}
	p.seen_pixels = pixels
	p.texture = nil
	if instance.texture != nil {
		p.texture = mln_plugin.texture_id(instance.texture)
	}
	p.writable = writable
	p.missing_info = missing_info
	p.missing_pixels_present = missing_pixels_present
	p.invalid_tile_lookup_failed = invalid_tile_lookup_failed
}

// Whether `probe` saw exactly `pixels`. Its mutex is held.
saw_pixels :: proc(probe: ^Probe, pixels: []u8) -> bool {
	seen, ok := probe.seen_pixels.?
	return ok && slice.equal(seen, pixels)
}

@(test)
render_frame_api__phase2_c_plugin_abi_surface :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	testing.expect_value(t, mln_plugin.TILE_EXTENT, 8192)
	testing.expect_value(t, mln_plugin_abi.TILE_EXTENT, mln_plugin.TILE_EXTENT)

	probe := probe_create()
	defer support.arc_release(probe)
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "registry builder")
	defer registry_builder_destroy(&builder)
	Register :: struct {
		t:     ^testing.T,
		probe: ^Probe, // Borrowed: valid until `registry_builder_load_plugin` returns.
	}
	load_err := registry_builder_load_plugin(
		&builder,
		proc(reg: ^mln_plugin_c.Plugin_Registrar, register: Register) -> mln_plugin.Error {
			t0 := mln_plugin_c.plugin_registrar_clock_now_ns(reg) or_return
			t1, now := mln_plugin_c.clock_now_ns()
			testing.expect(register.t, now, "clock_now_ns inside an entry point")
			testing.expectf(register.t, t1 >= t0, "clock_now_ns must be monotonic (%d -> %d)", t0, t1)
			return mln_plugin_c.plugin_registrar_register_layer(
				reg,
				Phase2_Plugin{probe = support.arc_clone(register.probe)},
				&phase2_plugin_type,
			)
		},
		Register{t, probe},
	)
	expect_ok(load_err, "register phase2 plugin")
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
        "sources": {
            "pts": {
                "type": "geojson",
                "promoteId": "key",
                "data": {
                    "type": "FeatureCollection",
                    "features": [
                        {
                            "type": "Feature",
                            "properties": { "key": 42 },
                            "geometry": { "type": "Point", "coordinates": [0, 0] }
                        },
                        {
                            "type": "Feature",
                            "properties": { "key": -7 },
                            "geometry": { "type": "Point", "coordinates": [1, 0] }
                        },
                        {
                            "type": "Feature",
                            "properties": { "key": "alpha" },
                            "geometry": { "type": "Point", "coordinates": [0, 1] }
                        },
                        {
                            "type": "Feature",
                            "properties": {},
                            "geometry": { "type": "Point", "coordinates": [-1, 0] }
                        }
                    ]
                }
            }
        },
        "layers": [{
            "id": "p2",
            "type": "org.maplibre.test-phase2",
            "source": "pts"
        }]
    }`
	c_map_host_set_style_json(&host, style_json)

	pixels_v1 := [?]u8 {
		10,
		20,
		30,
		255,
		40,
		50,
		60,
		255, // row 0
		70,
		80,
		90,
		255,
		100,
		110,
		120,
		255, // row 1
	}
	c_map_host_set_style_image(&host, "anim-icon", 2, 2, pixels_v1[:], 2.0, true)
	c_map_host_render_still(&host)

	v1: u64
	builds_v1: int
	{
		sync.guard(&probe.mutex)
		expected := [4]Maybe(mln_plugin.Feature_Id) {
			mln_plugin.Feature_Id(u64(42)),
			mln_plugin.Feature_Id(i64(-7)),
			mln_plugin.Feature_Id("alpha"),
			nil,
		}
		testing.expectf(
			t,
			slice.equal(probe.feature_ids[:], expected[:]),
			"promoteId must surface u64, i64, string, and nil Feature_Ids across the C ABI, got %v",
			probe.feature_ids,
		)
		testing.expect_value(
			t,
			probe.seen_info,
			mln_plugin.Style_Image_Info{width = 2, height = 2, pixel_ratio = 2.0, sdf = true},
		)
		testing.expectf(t, saw_pixels(probe, pixels_v1[:]), "got %v", probe.seen_pixels)
		testing.expect_value(t, probe.missing_info, nil)
		testing.expect(t, !probe.missing_pixels_present)
		testing.expect(
			t,
			probe.invalid_tile_lookup_failed,
			"a tile resources lookup the host rejects must be an error, not nil",
		)
		if !testing.expect(t, len(probe.seen_versions) > 0, "at least one prepare call") do return
		v1 = slice.last(probe.seen_versions[:])
		testing.expectf(t, v1 >= 1, "expected style_image_version >= 1 after adding image, got %d", v1)
		builds_v1 = probe.build_count
	}

	// Updating the image (with a new size) must bump style_image_version, expose
	// the new metadata + pixels, and trigger tile relayout because of depend_on_image.
	pixels_v2 := [?]u8{200, 100, 50, 255}
	c_map_host_set_style_image(&host, "anim-icon", 1, 1, pixels_v2[:], 1.0, false)
	c_map_host_render_still(&host)

	{
		sync.guard(&probe.mutex)
		if !testing.expect(t, len(probe.seen_versions) > 0, "prepare after update") do return
		v2 := slice.last(probe.seen_versions[:])
		testing.expectf(t, v2 > v1, "style_image_version must increment on image update (%d -> %d)", v1, v2)
		testing.expect(t, probe.build_count > builds_v1, "changing depended-on image dimensions must trigger relayout")
		testing.expect_value(
			t,
			probe.seen_info,
			mln_plugin.Style_Image_Info{width = 1, height = 1, pixel_ratio = 1.0, sdf = false},
		)
		testing.expectf(t, saw_pixels(probe, pixels_v2[:]), "got %v", probe.seen_pixels)
		testing.expect(t, probe.texture != nil)
		testing.expect(t, !probe.writable)
	}

	c_map_host_dynamic_icon(&host, "anim-icon", nil)
	c_map_host_render_still(&host)
	texture: u64
	version: u64
	builds: int
	{
		sync.guard(&probe.mutex)
		testing.expect(t, probe.seen_pixels == nil)
		has_texture: bool
		texture, has_texture = probe.texture.?
		if !testing.expect(t, has_texture, "transparent dynamic texture") do return
		version = slice.last(probe.seen_versions[:])
		builds = probe.build_count
	}
	for rgba in ([2][4]u8{{1, 2, 3, 4}, {50, 0, 0, 128}}) {
		c_map_host_dynamic_icon(&host, "anim-icon", rgba)
		c_map_host_render_still(&host)
		sync.guard(&probe.mutex)
		testing.expect(t, probe.seen_pixels == nil)
		testing.expect_value(t, probe.texture, texture)
		testing.expect(t, !probe.writable)
		testing.expect_value(t, slice.last(probe.seen_versions[:]), version)
		testing.expect_value(t, probe.build_count, builds)
	}
}
