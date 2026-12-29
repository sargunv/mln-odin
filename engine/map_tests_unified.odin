#+test
package mln_engine

// A map made from a context: headless, driven by a gesture recognizer, and
// drawing offscreen on the build's backend.

@(require) import "base:runtime" // feature: metal
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(private = "file", require_results)
ll :: proc(lat, lng: f64) -> mln_style.Lat_Lng {
	lat_lng, err := mln_style.lat_lng_make(lat, lng)
	fmt.assertf(err == nil, "valid lat/lng")
	return lat_lng
}

// Free it with `context_destroy`.
@(private = "file", require_results)
test_context :: proc() -> Context {
	pool_ := pool()
	stub := stub_file_source_create(.Synchronous)
	return context_with_pool_and_file_source(registry(), pool_, &stub.file_source)
}

// The style's JSON, in temp memory.
@(private, require_results)
solid_background_style :: proc(color: string) -> string {
	return strings.concatenate(
		{
			`{
            "version": 8,
            "transition": { "duration": 0, "delay": 0 },
            "sources": {},
            "layers": [
                {
                    "id": "bg",
                    "type": "background",
                    "paint": { "background-color": "`,
			color,
			`" }
                }
            ]
        }`,
		},
		context.temp_allocator,
	)
}

// Free it with `map_destroy`.
@(private = "file", require_results)
headless_map :: proc(mode: Map_Mode, size: mln_style.Size) -> Map {
	ctx := test_context()
	defer context_destroy(&ctx)
	options := MAP_OPTIONS_DEFAULT
	options.size = size
	options.map_mode = mode
	options.system_fonts = false
	map_, err := context_create_map(&ctx, options)
	fmt.assertf(err == nil, "create map")
	return map_
}

// Fails the test `t` with the error, if there is one, and ends it.
@(private)
unified_unwrap :: proc(t: ^testing.T, err: mln_style.Error, message := "", loc := #caller_location) {
	if err != nil {
		text := err.message
		if message != "" {
			text = strings.concatenate({message, ": ", text}, context.temp_allocator)
		}
		testing.fail_now(t, text, loc)
	}
}

@(private)
unified_expect_kind :: proc(t: ^testing.T, err: mln_style.Error, kind: mln_style.Error_Kind, loc := #caller_location) {
	if testing.expect(t, err != nil, "the call fails", loc = loc) {
		testing.expect_value(t, err.kind, kind, loc)
	}
}

// Renders in `mode` and fails unless the frame's disposition is `disposition`.
// Returns the frame's `frame_generation`, the only other part of it that the
// tests read.
@(private)
unified_render :: proc(
	t: ^testing.T,
	map_: ^Map,
	mode: Demand_Mode,
	disposition: Frame_Disposition,
	message := "",
	loc := #caller_location,
) -> (
	frame_generation: u64,
) {
	frame, err := map_render(map_, mode)
	defer frame_result_destroy(&frame)
	unified_unwrap(t, err, message, loc)
	testing.expect_value(t, frame.disposition, disposition, loc)
	return frame.frame_generation
}

@(private, require_results)
unified_extent :: proc(map_: ^Map) -> Logical_Extent {
	snapshot := map_snapshot(map_)
	defer map_snapshot_destroy(&snapshot)
	return snapshot.view.extent
}

@(test)
map__tests__unified__map_options_validation :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctx := test_context()
	defer context_destroy(&ctx)

	// Takes ownership of `options`.
	expect_rejects :: proc(t: ^testing.T, ctx: ^Context, options: Map_Options, loc := #caller_location) {
		map_, err := context_create_map(ctx, options)
		defer map_destroy(&map_)
		unified_expect_kind(t, err, .Invalid_Argument, loc)
	}

	empty := MAP_OPTIONS_DEFAULT
	empty.size = {0, 64}
	expect_rejects(t, &ctx, empty)

	bad_ratio := MAP_OPTIONS_DEFAULT
	bad_ratio.scale_factor = 0.0
	expect_rejects(t, &ctx, bad_ratio)

	bad_fonts := MAP_OPTIONS_DEFAULT
	bad_fonts.fallback_font_faces = strings.clone("not-json")
	expect_rejects(t, &ctx, bad_fonts)
}

@(test)
map__tests__unified__headless_map_style_camera_projection_feature_state_and_target_not_ready :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := headless_map(.Continuous, {256, 256})
	defer map_destroy(&map_)
	testing.expect(t, !map_has_target(&map_))
	expect_absent(t, map_backend(&map_))
	testing.expect(t, map_device(&map_) == nil)

	// Invalid style JSON returns Style_Load_Error.
	testing.expect(t, map_set_style_json(&map_, "{ invalid") != nil)

	// Valid style JSON parses synchronously and emits Map_Event_Style_Loaded.
	testing.expect(t, map_set_style_json(&map_, solid_background_style("#ff0000")) == nil, "valid style")
	layers := 0
	layers_iter := mln_style.style_layers(&map_.style.style)
	for _ in mln_style.style_layers_next(&layers_iter) {
		layers += 1
	}
	testing.expect_value(t, layers, 1)
	testing.expect(t, map_.loader.url == nil)
	{
		events := map_drain_events(&map_)
		defer {
			support.destroy_all(events[:], map_event_destroy)
			delete(events, context.allocator)
		}
		style_loaded := false
		for event in events {
			if _, ok := event.(Map_Event_Style_Loaded); ok {
				style_loaded = true
				break
			}
		}
		testing.expect(t, style_loaded)
	}

	// Style edits: add/remove layer, set property, source + feature state, image, root/global-state.
	unified_unwrap(
		t,
		map_add_style_source_json(
			&map_,
			"pts",
			`{"type": "geojson", "data": {"type": "FeatureCollection", "features": []}}`,
		),
		"add source",
	)
	unified_unwrap(t, map_add_style_layer_json(&map_, `{"id": "extra", "type": "background"}`, nil), "add layer")
	unified_unwrap(t, map_set_style_layer_property(&map_, "extra", "background-color", `"#00ff00"`), "set layer prop")
	unified_unwrap(t, map_remove_style_layer(&map_, "extra"), "remove layer")

	image, image_err := mln_style.style_image_make(
		strings.clone("dot"),
		mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 2}),
		1.0,
		false,
		nil,
		nil,
		nil,
		nil,
		nil,
	)
	unified_unwrap(t, image_err, "style image")
	unified_unwrap(t, map_set_style_image(&map_, image), "set image")
	unified_unwrap(t, map_remove_style_image(&map_, "dot"), "remove image")

	unified_unwrap(t, map_set_style_root_property(&map_, "projection", `{"type": "globe"}`), "set root prop")
	{
		projection, err := map_style_root_property(&map_, "projection")
		unified_unwrap(t, err, "read root prop")
		text, ok := projection.?
		defer delete(text)
		testing.expect(t, ok)
	}
	unified_unwrap(t, map_set_global_state_property(&map_, "theme", `"dark"`), "set global state")
	map_invalidate_expression_functions(&map_, nil)

	// Feature state round-trip and cleanup on source removal.
	selector := feature_state_selector_feature("pts", u64(7))
	defer feature_state_selector_destroy(&selector)
	hover := mln_style.Feature_Value(true)
	state := mln_style.sorted_map_make(string, mln_style.Feature_Value, proc(key: ^string) {
		delete(key^)
	}, proc(value: ^mln_style.Feature_Value) {
		mln_style.feature_value_destroy(value)
	})
	mln_style.sorted_map_insert(&state, strings.clone("hover"), hover)
	{
		_, err := map_set_feature_state(&map_, &selector, state)
		unified_unwrap(t, err, "set feature state")
	}
	{
		read, err := map_feature_state(&map_, &selector)
		defer mln_style.sorted_map_destroy(&read)
		unified_unwrap(t, err, "read state")
		value, ok := mln_style.sorted_map_get(&read, "hover")
		testing.expect(t, ok && mln_style.feature_value_equal(value, &hover))
	}
	unified_unwrap(t, map_remove_style_source(&map_, "pts"), "remove source")
	{
		read, err := map_feature_state(&map_, &selector)
		defer mln_style.sorted_map_destroy(&read)
		unified_unwrap(t, err, "state cleared on source removal")
		testing.expect(t, mln_style.sorted_map_is_empty(&read))
	}

	// Camera & projection.
	map_update_camera(&map_, &Camera_Update{camera = {center = ll(37.7749, -122.4194), zoom = 10.0}})
	testing.expect(t, abs(map_camera(&map_).zoom - 10.0) < 1e-6)
	testing.expect(t, abs(map_camera(&map_).center.lat - 37.7749) < 1e-4)

	proj := map_view_converter(&map_)
	defer view_converter_destroy(&proj)
	san_francisco := ll(37.7749, -122.4194)
	px := view_converter_pixel_for_lat_lng(&proj, &san_francisco).point
	testing.expect(t, abs(px.x - 128.0) < 1.0 && abs(px.y - 128.0) < 1.0)

	bounds, bounds_err := map_lat_lng_bounds_for_camera(&map_, &Camera_Options{})
	unified_unwrap(t, bounds_err, "bounds")
	testing.expect(t, mln_style.lat_lng_bounds_contains(&bounds, ll(37.7749, -122.4194)))

	// It owns nothing: bounds are plain values.
	area := Camera_Fit_Area(mln_style.lat_lng_bounds_hull(ll(37.0, -123.0), ll(38.0, -122.0)))
	{
		_, err := map_fit_camera(&map_, &area, &Camera_Fit_Update{})
		unified_unwrap(t, err, "fit camera")
	}
	{
		_, err := map_camera_for(&map_, &area, &Camera_Fit_Options{})
		unified_unwrap(t, err, "camera_for")
	}

	unified_unwrap(
		t,
		map_set_camera_settings(&map_, &Camera_Settings_Options{min_zoom = 1.0, max_zoom = 18.0}),
		"set bounds",
	)
	map_set_viewport_options(
		&map_,
		&Viewport_Options {
			center_clamped_to_ground = true,
			camera_projection = Camera_Projection(Camera_Projection_Perspective{}),
		},
	)
	map_set_tile_options(&map_, &Tile_Options{prefetch_zoom_delta = 2})
	map_cancel_transitions(&map_)
	unified_unwrap(t, map_resize(&map_, Logical_Extent{size = {300, 200}, scale_factor = 2.0}), "resize")
	testing.expect_value(t, map_.scale_factor, 2.0)
	testing.expect_value(t, unified_extent(&map_).size, {300, 200})

	// Render without a target returns Target_Not_Ready.
	unified_render(t, &map_, .If_Changed, .Target_Not_Ready, "render without target")
	{
		pixels, err := map_read_pixels(&map_)
		defer mln_style.bitmap_image_destroy(&pixels)
		unified_expect_kind(t, err, .Invalid_State)
	}
	{
		geometry := Rendered_Query_Geometry(Screen_Coordinate{10.0, 10.0})
		features, err := map_query_rendered_features(&map_, &geometry, &Rendered_Query_Options{})
		defer features_destroy(&features)
		unified_expect_kind(t, err, .Invalid_State)
	}
}

// For what a query returned.
@(private = "file")
features_destroy :: proc(features: ^[dynamic]Tile_Feature) {
	support.destroy_all(features[:], tile_feature_destroy)
	delete(features^)
	features^ = nil
}

@(private = "file")
Shared_Atomic_Usize :: struct {
	using arc:    support.Arc,
	atomic_usize: int, // atomic
}

@(test)
map__tests__unified__headless_map_works_with_gesture_recognizer_and_waker :: proc(t: ^testing.T) {
	testkit.begin(t)
	network_status_ := support.arc_create(network_status_make(), network_status_destroy)
	defer support.arc_release(network_status_)
	ctx, ctx_err := context_with_registry(&Context_Options{network_status = network_status_}, registry())
	defer context_destroy(&ctx)
	unified_unwrap(t, ctx_err, "context")
	options := MAP_OPTIONS_DEFAULT
	options.size = {256, 256}
	options.system_fonts = false
	map_, map_err := context_create_map(&ctx, options)
	unified_unwrap(t, map_err, "map")
	wakes := support.arc_create(Shared_Atomic_Usize{})
	defer support.arc_release(wakes)
	wakes_clone := support.arc_clone(wakes)
	map_set_waker(&map_, support.arc_closure_create(wakes_clone, proc(env: rawptr) {
			wakes_clone := (^^Shared_Atomic_Usize)(env)^
			sync.atomic_add_explicit(&wakes_clone.atomic_usize, 1, .Seq_Cst)
		}, proc(env: ^^Shared_Atomic_Usize) {
			support.arc_release(env^)
		}))
	map_update_camera(&map_, &Camera_Update{camera = {center = ll(0.0, 0.0), zoom = 4.0}})
	before := map_camera(&map_).center

	// It takes the map over.
	gestures := gesture_recognizer_make(map_, map_destroy)
	defer gesture_recognizer_destroy(&gestures)
	gesture_recognizer_handle(
		&gestures,
		Input_Pointer_Down {
			id = 1,
			kind = .Mouse,
			position = {128.0, 128.0},
			drag_action = .Pan,
			flags = pointer_flags_for_kind(.Mouse),
		},
		0.0,
	)
	gesture_recognizer_handle(&gestures, Input_Pointer_Move{id = 1, position = {168.0, 128.0}}, 16.0)
	gesture_recognizer_handle(&gestures, Input_Pointer_Move{id = 1, position = {208.0, 128.0}}, 32.0)
	gesture_recognizer_handle(&gestures, Input_Pointer_Up{id = 1, position = {208.0, 128.0}}, 48.0)

	after := map_camera(&gestures.camera).center
	testing.expectf(
		t,
		abs(after.lon - before.lon) > 1.0,
		"expected pan gesture to move camera longitude: before=%v, after=%v",
		before,
		after,
	)
}

// The tests that draw, and what only they use.
when HAS_ANY_BACKEND {
	// The style's JSON, in temp memory.
	@(private = "file", require_results)
	geojson_fill_style :: proc(color: string) -> string {
		return strings.concatenate(
			{
				`{
            "version": 8,
            "sources": {
                "world": {
                    "type": "geojson",
                    "data": {
                        "type": "FeatureCollection",
                        "features": [
                            {
                                "type": "Feature",
                                "id": 42,
                                "properties": { "name": "world-box" },
                                "geometry": {
                                    "type": "Polygon",
                                    "coordinates": [[
                                        [-180, -85],
                                        [180, -85],
                                        [180, 85],
                                        [-180, 85],
                                        [-180, -85]
                                    ]]
                                }
                            }
                        ]
                    }
                }
            },
            "layers": [
                {
                    "id": "bg",
                    "type": "background",
                    "paint": { "background-color": "#000000" }
                },
                {
                    "id": "land",
                    "type": "fill",
                    "source": "world",
                    "paint": { "fill-color": "`,
				color,
				`" }
                }
            ]
        }`,
			},
			context.temp_allocator,
		)
	}

	// Whether the build's backend has a GPU, for `testkit.require_metal`. A
	// device that fails for another reason, a missing or misnamed backend's
	// `.Unsupported` included, fails the test that asks for it. It names the
	// backend: `target_device_make` ends with the last one's error, so it hides
	// Metal's.
	@(private, require_results)
	unified_has_device :: proc() -> bool {
		device, err := target_device_with_backend(.Metal, DEVICE_OPTIONS_DEFAULT)
		defer target_device_destroy(&device)
		return err == nil || err.message != "No Metal device"
	}

	// A minimal background layer that reports a solid backdrop color so it
	// renders on every graphics backend (Metal, Vulkan, D3D12, GL, WebGPU)
	// without backend-specific shaders.
	@(private = "file")
	Solid_Background :: struct {}

	// It points at another table, so it is not `rodata`.
	@(private = "file")
	solid_background_type := Layer_Type(Solid_Background, mln_style.Background, No_Tiles, struct {}) {
		style    = &mln_style.background_style_layer_type,
		new      = solid_background_make,
		evaluate = solid_background_evaluate,
		prepare  = solid_background_prepare,
	}

	@(private = "file")
	solid_background_make :: proc(
		_values: ^Layer_Values(mln_style.Background),
		_allocator: runtime.Allocator,
	) -> Solid_Background {
		return {}
	}

	@(private = "file")
	solid_background_evaluate :: proc(self: ^Solid_Background, cx: Evaluate_Cx(mln_style.Background)) -> Evaluation {
		evaluated := &cx.evaluated.paint
		opacity := mln_style.evaluated_uniform(&evaluated.background_opacity)
		color := mln_style.evaluated_uniform(&evaluated.background_color)
		evaluation := EVALUATION_OPAQUE
		if opacity > 0.0 {
			evaluation.solid = mln_style.color_mul(color, opacity)
		}
		return evaluation
	}

	@(private = "file")
	solid_background_prepare :: proc(
		self: ^Solid_Background,
		_cx: ^Render_Layer_Prepare_Cx(mln_style.Background, struct {}),
		_tiles: []Frame_Tile(No_Tiles),
		_out: ^Draws,
	) {
	}

	// A minimal queryable fill layer that indexes GeoJSON/vector features and
	// answers `hit` without requiring backend-specific shaders.
	@(private = "file")
	Queryable_Fill :: struct {}

	// What a `Queryable_Fill` draws of a tile.
	@(private = "file")
	Queryable_Fill_Input :: Features(Test_Layout(mln_style.Fill), mln_style.Fill, Test_Bucket(Test_Fill_Binders))

	// It points at other tables, so it is not `rodata`.
	@(private = "file")
	queryable_fill_type := Layer_Type(Queryable_Fill, mln_style.Fill, Queryable_Fill_Input, struct {}) {
		style    = &mln_style.fill_style_layer_type,
		layout   = &test_fill_layout_type,
		new      = queryable_fill_make,
		evaluate = queryable_fill_evaluate,
		prepare  = queryable_fill_prepare,
		hit      = queryable_fill_hit,
	}

	@(private = "file")
	queryable_fill_make :: proc(
		_values: ^Layer_Values(mln_style.Fill),
		_allocator: runtime.Allocator,
	) -> Queryable_Fill {
		return {}
	}

	@(private = "file")
	queryable_fill_evaluate :: proc(self: ^Queryable_Fill, _cx: Evaluate_Cx(mln_style.Fill)) -> Evaluation {
		return EVALUATION_TRANSLUCENT
	}

	@(private = "file")
	queryable_fill_prepare :: proc(
		self: ^Queryable_Fill,
		_cx: ^Render_Layer_Prepare_Cx(mln_style.Fill, struct {}),
		_tiles: []Frame_Tile(Queryable_Fill_Input),
		_out: ^Draws,
	) {
	}

	@(private = "file")
	queryable_fill_hit :: proc(
		self: ^Queryable_Fill,
		_values: ^Layer_Values(mln_style.Fill),
		_region: ^Query_Region,
		_feature: ^mln_style.Geometry_Tile_Feature,
		_geometry: ^mln_style.Tile_Feature_Geometry_Collection,
		_feature_state: ^mln_style.Feature_State,
	) -> Hit {
		return Hit_In_Place{}
	}

	// Free it with `map_destroy`.
	@(private, require_results)
	portable_map :: proc(mode: Map_Mode, size: mln_style.Size) -> Map {
		builder := registry_builder_make()
		fns_err := mln_style.register_builtin_functions(&builder.functions)
		fmt.assertf(fns_err == nil, "fns")
		fmt.assertf(register_builtin_projections(&builder) == nil, "projections")
		fmt.assertf(register_source_types(&builder) == nil, "sources")
		fmt.assertf(registry_builder_add_layer_type(&builder, &solid_background_type) == nil, "solid bg")
		fmt.assertf(registry_builder_add_layer_type(&builder, &queryable_fill_type) == nil, "queryable fill")
		registry_ := registry_builder_build(builder)
		builder = {}
		ctx := context_with_pool_and_file_source(registry_, pool(), &stub_file_source_create(.Synchronous).file_source)
		defer context_destroy(&ctx)
		options := MAP_OPTIONS_DEFAULT
		options.size = size
		options.map_mode = mode
		options.system_fonts = false
		map_, err := context_create_map(&ctx, options)
		fmt.assertf(err == nil, "create map")
		return map_
	}

	// `portable_map` under a name of its own, for map_tests_rings.odin, whose
	// own proc of the name hides it.
	@(private, require_results)
	unified_portable_map :: proc(mode: Map_Mode, size: mln_style.Size) -> Map {
		return portable_map(mode, size)
	}

	@(private = "file", require_results)
	pixel_at :: proc(image: ^mln_style.Premultiplied_Image, x, y: u32) -> [4]u8 {
		idx := int((y * image.size.width + x) * 4)
		return {image.data[idx], image.data[idx + 1], image.data[idx + 2], image.data[idx + 3]}
	}

	// Reads the map's pixels and compares their size and the pixel at `x`, `y`.
	@(private = "file")
	expect_pixels :: proc(
		t: ^testing.T,
		map_: ^Map,
		size: mln_style.Size,
		x, y: u32,
		pixel: [4]u8,
		message: string,
		loc := #caller_location,
	) {
		pixels, err := map_read_pixels(map_)
		defer mln_style.bitmap_image_destroy(&pixels)
		unified_unwrap(t, err, message, loc)
		if testing.expect_value(t, pixels.size, size, loc) {
			testing.expect_value(t, pixel_at(&pixels, x, y), pixel, loc)
		}
	}

	@(private = "file")
	expect_world_box :: proc(t: ^testing.T, feature: ^Tile_Feature, loc := #caller_location) {
		value, ok := mln_style.sorted_map_get(&feature.properties, "name")
		if testing.expect(t, ok, "the feature has a name", loc = loc) {
			name, is_string := value.(string)
			testing.expect(t, is_string, "the name is a string", loc = loc)
			testing.expect_value(t, name, "world-box", loc)
		}
	}

	@(test)
	map__tests__unified__gpu_tests__an_offscreen_still_without_pixels_fails_without_publishing_a_frame :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		if !testkit.require_metal(t, unified_has_device()) do return
		size := mln_style.Size{64, 64}
		map_ := portable_map(.Static, size)
		defer map_destroy(&map_)
		unified_unwrap(t, map_set_target(&map_, Map_Target_Offscreen{size = size, device = nil}))
		testing.expect(t, map_set_style_json(&map_, solid_background_style("red")) == nil)
		unified_unwrap(t, map_resize(&map_, Logical_Extent{size = {1, 64}, scale_factor = 0.25}))
		unified_unwrap(t, map_request_still_image(&map_))
		unified_render(t, &map_, .If_Changed, .No_Update)
		still_err, ended := map_take_still_image(&map_)
		testing.expect(t, ended)
		unified_expect_kind(t, still_err, .Invalid_State)
		pixels, pixels_err := map_read_pixels(&map_)
		defer mln_style.bitmap_image_destroy(&pixels)
		unified_expect_kind(t, pixels_err, .Invalid_State)
	}

	@(test)
	map__tests__unified__gpu_tests__offscreen_target_renders_background_edits_resize_and_reattach :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		if !testkit.require_metal(t, unified_has_device()) do return
		map_ := portable_map(.Continuous, {32, 32})
		defer map_destroy(&map_)
		unified_unwrap(
			t,
			map_set_target(&map_, Map_Target_Offscreen{size = {32, 32}, device = nil}),
			"attach offscreen",
		)
		testing.expect(t, map_has_target(&map_))
		_, has_backend := map_backend(&map_)
		testing.expect(t, has_backend)
		testing.expect(t, map_device(&map_) != nil)
		// Before any style loads (`update_generation == 0`), `map_render` returns `No_Update`,
		// so `map_has_pending_update` must stay false rather than spinning callers.
		testing.expect(t, !map_has_pending_update(&map_))

		// Solid red background renders and reads back as red.
		testing.expect(t, map_set_style_json(&map_, solid_background_style("#ff0000")) == nil, "load red style")
		testing.expect(t, map_has_pending_update(&map_))
		frame_generation := unified_render(t, &map_, .If_Changed, .Rendered, "render red")
		testing.expect_value(t, frame_generation, 1)

		expect_pixels(t, &map_, {32, 32}, 16, 16, {255, 0, 0, 255}, "read red pixels")

		// No change -> No_Update; Force -> Rendered.
		unified_render(t, &map_, .If_Changed, .No_Update, "render idle")
		unified_render(t, &map_, .Force, .Rendered, "render forced")

		// Live style edit changes output color to green.
		unified_unwrap(t, map_set_style_layer_property(&map_, "bg", "background-color", `"#00ff00"`), "set green")
		unified_render(t, &map_, .If_Changed, .Rendered, "render green")
		expect_pixels(t, &map_, {32, 32}, 16, 16, {0, 255, 0, 255}, "read green pixels")

		// Resize + pixel_ratio lockstep updates physical framebuffer size.
		unified_unwrap(t, map_resize(&map_, Logical_Extent{size = {40, 30}, scale_factor = 2.0}), "resize 40x30 @ 2x")
		testing.expect_value(t, map_.scale_factor, 2.0)
		unified_render(t, &map_, .If_Changed, .Rendered, "render resized")
		expect_pixels(t, &map_, {80, 60}, 40, 30, {0, 255, 0, 255}, "read resized pixels")

		// Move camera, detach target, verify state preserved, then reattach.
		map_update_camera(&map_, &Camera_Update{camera = {center = ll(12.34, 56.78), zoom = 5.0}})
		map_clear_target(&map_)
		testing.expect(t, !map_has_target(&map_))
		unified_render(t, &map_, .If_Changed, .Target_Not_Ready, "render detached")
		testing.expect(t, abs(map_camera(&map_).zoom - 5.0) < 1e-6)

		unified_unwrap(t, map_set_target(&map_, Map_Target_Offscreen{size = {24, 24}, device = nil}), "reattach")
		testing.expect(t, map_has_target(&map_))
		testing.expect(t, abs(map_camera(&map_).zoom - 5.0) < 1e-6)
		unified_render(t, &map_, .If_Changed, .Rendered, "render reattached")
		expect_pixels(t, &map_, {48, 48}, 24, 24, {0, 255, 0, 255}, "read reattached pixels")

		// Memory/data management and abandon.
		map_reduce_memory_use(&map_)
		map_clear_data(&map_)
		unified_render(t, &map_, .If_Changed, .Rendered, "render after clear_data")
		map_abandon_target(&map_)
		testing.expect(t, !map_has_target(&map_))
		unified_render(t, &map_, .If_Changed, .Target_Not_Ready, "render abandoned")
	}

	@(test)
	map__tests__unified__gpu_tests__offscreen_still_render_and_query_features_on_default_backend :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		if !testkit.require_metal(t, unified_has_device()) do return
		map_ := portable_map(.Static, {64, 64})
		defer map_destroy(&map_)
		unified_unwrap(
			t,
			map_set_target(&map_, Map_Target_Offscreen{size = {64, 64}, device = nil}),
			"attach offscreen",
		)
		testing.expect(t, map_set_style_json(&map_, geojson_fill_style("#0000ff")) == nil, "load geojson style")

		{
			pixels, err := map_render_still(&map_)
			defer mln_style.bitmap_image_destroy(&pixels)
			unified_unwrap(t, err, "render still")
			if testing.expect_value(t, pixels.size, {64, 64}) {
				testing.expect_value(t, pixel_at(&pixels, 32, 32), [4]u8{0, 0, 0, 255})
			}
		}

		// Query rendered features finds the GeoJSON feature covering the viewport center.
		{
			geometry := Rendered_Query_Geometry(Screen_Coordinate{32.0, 32.0})
			layer_ids := make([dynamic]string)
			append(&layer_ids, strings.clone("land"))
			options := rendered_query_options_make(layer_ids, nil)
			defer rendered_query_options_destroy(&options)
			features, err := map_query_rendered_features(&map_, &geometry, &options)
			defer features_destroy(&features)
			unified_unwrap(t, err, "query rendered features")
			if testing.expect(t, len(features) != 0, "expected GeoJSON fill feature at viewport center") {
				expect_world_box(t, &features[0])
			}
		}

		// Query source features also finds the feature.
		source_features, err := map_query_source_features(&map_, "world", &Source_Query_Options{})
		defer features_destroy(&source_features)
		unified_unwrap(t, err, "query source features")
		if testing.expect_value(t, len(source_features), 1) {
			expect_world_box(t, &source_features[0])
		}
	}

}
