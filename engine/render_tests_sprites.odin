#+test
#+private file
package mln_engine

// The images of sprite plugins that layers ask for without a tile's layout: when
// they load, draw and animate, and what ends their demand.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

SIZE :: mln_style.Size{64, 64}

// The style half of `test.pattern` layers.
Pattern :: struct {
	layout:        mln_style.No_Properties,
	paint:         mln_style.No_Properties,
	transitioning: mln_style.No_Properties,
	evaluated:     mln_style.No_Properties,
	extra:         struct{},
}

PATTERN_INFO :: mln_style.Layer_Type_Info {
	name      = "test.pattern",
	source    = .None,
	from_json = false,
}

// Not written after start.
pattern_style_layer_type := mln_style.Style_Layer_Type_Type(Pattern) {
	INFO = PATTERN_INFO,
}

// A layer without a tile layout, which asks for a provider's image directly.
Pattern_Layer :: struct {}

pattern_layer_type := Layer_Type(Pattern_Layer, Pattern, No_Tiles, struct {}) {
	style = &pattern_style_layer_type,
	new = proc(_values: ^Layer_Values(Pattern), _allocator: runtime.Allocator) -> Pattern_Layer {return {}},
	update = proc(_self: ^Pattern_Layer, cx: ^Render_Layer_Update_Cx(Pattern), _tiles: []Frame_Tile(No_Tiles)) {
		_ = render_layer_update_cx_style_image(cx, "status:live", .Pattern)
	},
}

// A sprite whose first two frames each ask for another, or whose every frame is
// invalid.
Signal :: struct {
	fail: bool,
}

Animation :: struct {
	step: u8,
	fail: bool,
}

signal_instance_type := mln_plugin.Sprite_Instance_Type(Animation) {
	render = proc(self: ^Animation, cx: ^mln_plugin.Sprite_Render_Cx) -> mln_plugin.Error {
		if self.fail {
			return mln_plugin.sprite_render_cx_write_pixels(cx, nil)
		}
		switch self.step {
		case 0:
			mln_plugin.sprite_render_cx_request_repaint_after_ns(cx, 100_000_000)
		case 1:
			mln_plugin.sprite_render_cx_request_repaint(cx)
		}
		self.step += 1
		return mln_plugin.sprite_render_cx_write_pixels(cx, {self.step, 0, 0, 255})
	},
}

signal_plugin_type := mln_plugin.Sprite_Plugin_Type(Signal, Animation) {
	name = "test.signal",
	instance_type = &signal_instance_type,
	prepare = proc(
		_plugin: ^Signal,
		_request: ^mln_plugin.Sprite_Request,
		_allocator: runtime.Allocator,
	) -> (
		mln_plugin.Prepared_Sprite,
		mln_plugin.Error,
	) {
		return mln_plugin.Prepared_Sprite_Render{info = {width = 1, height = 1, pixel_ratio = 1}}, nil
	},
	create_instance = proc(
		plugin: ^Signal,
		_info: mln_plugin.Style_Image_Info,
		_recipe: []u8,
	) -> (
		Animation,
		mln_plugin.Error,
	) {
		return {fail = plugin.fail}, nil
	},
}

// A sprite of 1 by 1 logical pixels, at the density it is asked for.
Density_Pixels :: struct {}

density_plugin_type := mln_plugin.Sprite_Plugin_Type(Density_Pixels, struct {}) {
	name = "test.density",
	prepare = proc(
		_plugin: ^Density_Pixels,
		request: ^mln_plugin.Sprite_Request,
		allocator: runtime.Allocator,
	) -> (
		mln_plugin.Prepared_Sprite,
		mln_plugin.Error,
	) {
		side := max(support.saturating_cast(u32, support.round(request.density)), 1)
		rgba := make([]u8, side * side * 4, allocator)
		for &byte_ in rgba {
			byte_ = 255
		}
		return mln_plugin.Prepared_Sprite_Pixels {
				info = {width = side, height = side, pixel_ratio = f32(side)},
				rgba = rgba,
			},
			nil
	},
}

// What a `Cached_Lookup` layer did.
Lookups :: struct {
	prepares: int,
	ratio:    f32, // The pixel ratio of the image it last found.
}

// A plugin layer that looks its image up again only when its name or the images'
// version changes, also when it was missing.
Cached_Lookup :: struct {
	drapes:  bool,
	lookups: ^Lookups, // Borrowed: valid while the test runs.
}

Cached_Lookup_Instance :: struct {
	lookups:     ^Lookups, // Borrowed: valid while the test runs.
	name:        string, // Owned.
	has_version: bool,
	version:     u64,
	texture:     ^mln_plugin.Texture, // Owned.
}

// Not written after start.
cached_lookup_properties := [?]mln_plugin.Property_Desc {
	{name = "icon", scope = .Paint, default = "icons:badge"},
	{name = "scale", scope = .Paint, default = mln_plugin.Property_Default_Float(1.0)},
}

cached_lookup_forget :: proc(self: ^Cached_Lookup_Instance) {
	mln_plugin.texture_destroy(self.texture)
	self.texture = nil
}

cached_lookup_instance_type := mln_plugin.Layer_Instance_Type(Cached_Lookup_Instance, struct {}) {
	evaluate = proc(_self: ^Cached_Lookup_Instance, _cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
		return {passes = {.Translucent}}
	},
	prepare = proc(self: ^Cached_Lookup_Instance, cx: ^mln_plugin.Prepare_Cx(struct {}), _draws: ^mln_plugin.Draws) {
		self.lookups.prepares += 1
		name, _ := mln_plugin.evaluated_layer_paint_str(cx.evaluated, 0)
		version := mln_plugin.prepare_cx_style_image_version(cx)
		if name != "" && self.name == name && self.has_version && self.version == version {
			return
		}
		delete(self.name)
		self.name = strings.clone(name)
		self.has_version, self.version = name != "", version
		cached_lookup_forget(self)
		if name == "" {
			return
		}
		info, found := mln_plugin.prepare_cx_style_image_info(cx, name)
		if !found {
			return
		}
		self.texture = mln_plugin.prepare_cx_style_image_texture(cx, name)
		if self.texture != nil {
			self.lookups.ratio = info.pixel_ratio
		}
	},
	destroy = proc(self: ^Cached_Lookup_Instance) {
		delete(self.name)
		cached_lookup_forget(self)
	},
}

cached_lookup_type := mln_plugin.Layer_Plugin_Type(Cached_Lookup, Cached_Lookup_Instance, struct {}) {
	instance_type = &cached_lookup_instance_type,
	desc = proc(plugin: ^Cached_Lookup) -> mln_plugin.Layer_Desc {
		return {
			name = "test.cached-sprite",
			input = .Frame,
			terrain_mode = .Drapes if plugin.drapes else .Flat,
			properties = cached_lookup_properties[:],
		}
	},
	create_instance = proc(
		plugin: ^Cached_Lookup,
		_evaluated: ^mln_plugin.Evaluated_Layer,
	) -> (
		Cached_Lookup_Instance,
		mln_plugin.Error,
	) {
		return {lookups = plugin.lookups}, nil
	},
}

// A map of one style, and the renderer that draws it. Free it with
// `session_destroy`.
Session :: struct {
	pool_:       Pool, // Owned.
	registry:    ^Registry, // Strong.
	style:       mln_style.Style, // Owned.
	renderer:    Test_Renderer, // Owned.
	transform:   Transform, // Owned.
	files:       ^Stub_File_Source, // Strong; nil for none.
	now:         time.Tick,
	pixel_ratio: f32,
}

// Takes ownership of `registry` and of `style`.
session_init :: proc(self: ^Session, registry: ^Registry, style: mln_style.Style, files: ^Stub_File_Source) {
	self^ = {
		pool_       = pool_local(),
		registry    = registry,
		style       = style,
		transform   = transform_make(.Height_Only),
		files       = files,
		now         = start_time(),
		pixel_ratio = 1.0,
	}
	self.renderer = test_renderer_with_registry(SIZE, support.arc_clone(registry), &self.pool_)
	err := transform_resize(&self.transform, SIZE)
	fmt.assertf(err == nil, "resizes: %v", err)
}

session_destroy :: proc(self: ^Session) {
	test_renderer_destroy(&self.renderer)
	transform_destroy(&self.transform)
	mln_style.style_destroy(&self.style)
	support.arc_release(self.files)
	support.arc_release(self.registry)
	pool_destroy(&self.pool_)
}

// The caller owns the parameters: `update_parameters_destroy`.
session_parameters :: proc(self: ^Session, mode: Map_Mode) -> Update_Parameters {
	parameters := update_parameters(
		mln_style.shared_style_create(mln_style.style_clone(&self.style)),
		view_clone(&self.transform.state.view),
		mode,
	)
	if self.files != nil {
		parameters.file_source = file_source_retain(&self.files.file_source)
	}
	parameters.pixel_ratio = self.pixel_ratio
	return parameters
}

// What a test reads of a frame.
Drawn :: struct {
	full:         bool,
	repaint:      Repaint,
	// Whether `status:live` was reported missing.
	missing:      bool,
	drapes_drawn: u32,
}

// Draws a frame of a continuous map.
session_frame :: proc(self: ^Session) -> Drawn {
	parameters := session_parameters(self, .Continuous)
	parameters.time_point = self.now
	return session_draw(self, parameters)
}

// Takes ownership of `parameters`.
session_draw :: proc(self: ^Session, parameters: Update_Parameters) -> (drawn: Drawn) {
	update := support.arc_create(parameters, update_parameters_destroy)
	defer support.arc_release(update)
	_, events := test_renderer_try_frame(&self.renderer, update)
	defer test_renderer_events_destroy(events)
	for &event in events {
		#partial switch &e in event {
		case string:
			drawn.missing ||= e == "status:live"
		case Renderer_Event_Render_Frame_Finished:
			fmt.assertf(e.error == nil, "the frame's error: %v", e.error)
			drawn.full = e.mode == .Full
			drawn.repaint = e.repaint
			drawn.drapes_drawn = u32(e.stats.rendering_stats.terrain.drapes_drawn)
		}
	}
	return drawn
}

// Draws frames of a continuous map until one shows everything.
session_settle :: proc(t: ^testing.T, self: ^Session, loc := #caller_location) -> Drawn {
	missing := false
	for _ in 0 ..< 12 {
		drawn := session_frame(self)
		missing ||= drawn.missing
		if drawn.full {
			drawn.missing = missing
			return drawn
		}
		pool_run_all(&self.pool_)
	}
	testing.fail_now(t, "the sprite never settled", loc)
}

session_set_property :: proc(self: ^Session, layer, property, json_: string) {
	err := mln_style.style_set_layer_property_json(&self.style, layer, property, json_)
	fmt.assertf(err == nil, "sets %s: %v", property, err)
}

// The URLs of the requests that the files have yet to answer, in temp memory.
held_urls :: proc(files: ^Stub_File_Source) -> string {
	resources := stub_file_source_held(files)
	defer stub_file_source_resources_destroy(&resources)
	urls := make([dynamic]string, context.temp_allocator)
	for resource in resources {
		append(&urls, strings.clone(resource.url, context.temp_allocator))
	}
	return strings.join(urls[:], " ", context.temp_allocator)
}

respond_held :: proc(files: ^Stub_File_Source) {
	stub_file_source_respond_held(files, proc(_: ^Resource) -> (Response, bool) {
		data := make([dynamic]u8, support.process_allocator())
		append(&data, 1)
		return response_ok(
				mln_wire.shared_bytes_create(data, support.process_allocator()),
				support.process_allocator(),
			),
			true
	})
}

parse :: proc(registry: ^Registry, json_: string) -> mln_style.Style {
	style, err := mln_style.style_from_json(registry.style, json_)
	fmt.assertf(err == nil, "the style: %v", err)
	return style
}

// A style with a `test.pattern` layer, whose image is the `test.signal` sprite of
// the asset `asset`.
signal_session :: proc(self: ^Session, fail: bool, asset: string, files: ^Stub_File_Source) {
	builder := registry_builder_make()
	fmt.assertf(mln_style.register_builtin_functions(&builder.functions) == nil, "the builtins register")
	fmt.assertf(registry_builder_add_layer_type(&builder, &pattern_layer_type) == nil, "the layer registers")
	err := registry_builder_add_sprite_plugin(&builder, Signal{fail}, &signal_plugin_type)
	fmt.assertf(err == nil, "the sprites register: %v", err)
	registry := registry_builder_build(builder)
	json_, _ := strings.replace_all(
		`{
                "version": 8,
                "sprite": [{
                    "id": "status",
                    "org.maplibre.mlnrs:type": "test.signal",
                    "org.maplibre.mlnrs:assets": {"live": ASSET}
                }],
                "sources": {},
                "layers": []
            }`,
		"ASSET",
		asset,
		context.temp_allocator,
	)
	style := parse(registry, json_)
	layer_style := mln_style.layer_style_create(&pattern_style_layer_type, strings.clone("p"), strings.clone(""))
	layer := mln_style.layer_from_style(&layer_style.erased_layer_style, registry.style)
	edit_err := mln_style.style_apply(&style, mln_style.Edit_Add_Layer{layer = layer})
	fmt.assertf(edit_err == nil, "adds the layer: %v", edit_err)
	session_init(self, registry, style, files)
}

// The registry of `builder`, which it takes ownership of, with `test.cached-sprite`
// layers and `test.density` sprites.
cached_registry :: proc(builder: Registry_Builder, drapes: bool, lookups: ^Lookups) -> ^Registry {
	builder := builder
	err := registry_builder_add_layer_plugin(&builder, Cached_Lookup{drapes, lookups}, &cached_lookup_type)
	fmt.assertf(err == nil, "the layer registers: %v", err)
	err = registry_builder_add_sprite_plugin(&builder, Density_Pixels{}, &density_plugin_type)
	fmt.assertf(err == nil, "the sprites register: %v", err)
	return registry_builder_build(builder)
}

functions_builder :: proc() -> Registry_Builder {
	builder := registry_builder_make()
	fmt.assertf(mln_style.register_builtin_functions(&builder.functions) == nil, "the builtins register")
	return builder
}

@(test)
render__tests__sprites__only_visible_sprites_schedule_frames_and_resume_at_the_current_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	session: Session
	signal_session(&session, false, "{}", nil)
	defer session_destroy(&session)
	start := session.now
	due := Repaint(Repaint_At(time.tick_add(start, 100 * time.Millisecond)))
	Case :: struct {
		ms:      time.Duration,
		visible: bool,
		repaint: Repaint,
	}
	shown := true
	for c in ([?]Case{{0, true, due}, {50, true, due}, {120, false, Repaint_Idle{}}, {500, true, Repaint_Now{}}, {516, true, Repaint_Idle{}}, {532, true, Repaint_Idle{}}}) {
		if shown != c.visible {
			session_set_property(&session, "p", "visibility", `"visible"` if c.visible else `"none"`)
			shown = c.visible
		}
		session.now = time.tick_add(start, c.ms * time.Millisecond)
		drawn := session_settle(t, &session)
		testing.expectf(t, drawn.repaint == c.repaint && !drawn.missing, "at %d ms: %v", c.ms, drawn)
	}
}

@(test)
render__tests__sprites__invalid_first_frame_resolves_as_missing_and_stops_retrying :: proc(t: ^testing.T) {
	testkit.begin(t)
	session: Session
	signal_session(&session, true, "{}", nil)
	defer session_destroy(&session)
	drawn := session_settle(t, &session)
	testing.expectf(t, drawn.repaint == Repaint(Repaint_Idle{}) && drawn.missing, "%v", drawn)
	session.now = time.tick_add(session.now, 16 * time.Millisecond)
	drawn = session_settle(t, &session)
	testing.expectf(t, drawn.repaint == Repaint(Repaint_Idle{}) && !drawn.missing, "%v", drawn)
}

@(test)
render__tests__sprites__hiding_the_last_layer_waiting_on_a_sprite_releases_the_fetch_and_completes_the_frame :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	session: Session
	signal_session(&session, false, `{"url":"https://example.org/live"}`, stub_file_source_create(.Manual))
	defer session_destroy(&session)
	session_frame(&session)
	session_frame(&session)
	testing.expect_value(t, held_urls(session.files), "https://example.org/live")
	session_set_property(&session, "p", "visibility", `"none"`)
	drawn := session_frame(&session)
	testing.expect_value(t, held_urls(session.files), "")
	testing.expect(t, drawn.full)
}

@(test)
render__tests__sprites__a_new_still_retries_a_temporarily_unavailable_pattern :: proc(t: ^testing.T) {
	testkit.begin(t)
	files := stub_file_source_create(.Synchronous)
	session: Session
	signal_session(&session, false, `{"url":"https://example.org/live"}`, files)
	defer session_destroy(&session)
	stub_file_source_set_global_response(
		files,
		support.closure_create(struct{}{}, proc(_: rawptr, _: ^Resource) -> Maybe(Response) {
				return response_error(resource_error_make(.Connection, "offline"), support.process_allocator())
			}),
	)
	parameters := session_parameters(&session, .Static)
	parameters.still_image = still(1)
	draw_whole_map(&session.renderer, &session.pool_, parameters)
	stub_file_source_set_global_response(
		files,
		support.closure_create(struct{}{}, proc(_: rawptr, _: ^Resource) -> Maybe(Response) {return nil}),
	)
	// An unanswered retry must hold the next still until its file arrives.
	parameters = session_parameters(&session, .Static)
	parameters.still_image = still(2)
	drawn := session_draw(&session, parameters)
	testing.expect(t, !drawn.full)
	testing.expect_value(t, held_urls(files), "https://example.org/live")
	respond_held(files)
	parameters = session_parameters(&session, .Static)
	parameters.still_image = still(2)
	draw_whole_map(&session.renderer, &session.pool_, parameters)
}

@(test)
render__tests__sprites__miss_caching_plugin_keeps_fetch_alive_cancels_on_hide_restarts_on_show_and_upgrades_scale :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	lookups: Lookups
	registry := cached_registry(functions_builder(), false, &lookups)
	style := parse(
		registry,
		`{
                "version": 8,
                "sprite": [{
                    "id": "icons",
                    "org.maplibre.mlnrs:type": "test.density",
                    "org.maplibre.mlnrs:assets": {"badge": {"url": "https://example.org/badge.bin"}}
                }],
                "sources": {},
                "layers": [{"id": "plugin", "type": "test.cached-sprite"}]
            }`,
	)
	session: Session
	session_init(&session, registry, style, stub_file_source_create(.Manual))
	defer session_destroy(&session)
	BADGE :: "https://example.org/badge.bin"

	// The first frame discovers demand, the second starts the fetch, and the third
	// hits the plugin's miss cache without cancelling the request in flight.
	session_frame(&session)
	session_frame(&session)
	testing.expect_value(t, held_urls(session.files), BADGE)
	session_frame(&session)
	testing.expect_value(t, held_urls(session.files), BADGE)
	testing.expect(t, lookups.prepares >= 3)

	// Hiding the layer drops demand, cancels the fetch, and finishes the frame.
	session_set_property(&session, "plugin", "visibility", `"none"`)
	drawn := session_frame(&session)
	testing.expect_value(t, held_urls(session.files), "")
	testing.expect(t, drawn.full)

	// Showing the layer again restarts the fetch even though the images' version
	// never changed while it was hidden.
	session_set_property(&session, "plugin", "visibility", `"visible"`)
	session_frame(&session)
	session_frame(&session)
	testing.expect_value(t, held_urls(session.files), BADGE)

	// Answering the fetch resolves the sprite at 1x.
	respond_held(session.files)
	session_settle(t, &session)
	testing.expect_value(t, lookups.ratio, 1.0)

	// Raising the display's scale to 2x upgrades the cached standalone texture even
	// though the plugin hits its cache.
	renderer_set_pixel_ratio(&session.renderer.renderer, 2.0)
	session.pixel_ratio = 2.0
	for _ in 0 ..< 8 {
		drawn = session_frame(&session)
		pool_run_all(&session.pool_)
		if lookups.ratio == 2.0 && drawn.full {
			break
		}
	}
	testing.expect_value(t, lookups.ratio, 2.0)
}

@(test)
render__tests__sprites__draped_layer_waiting_on_sprite_does_not_redraw_drapes_while_pending :: proc(t: ^testing.T) {
	testkit.begin(t)
	lookups: Lookups
	registry := cached_registry(registry_builder(), true, &lookups)
	style := parse(
		registry,
		`{
            "version": 8,
            "terrain": {"source": "dem"},
            "sprite": [{
                "id": "icons",
                "org.maplibre.mlnrs:type": "test.density",
                "org.maplibre.mlnrs:assets": {"badge": {"url": "https://example.org/badge.bin"}}
            }],
            "sources": {
                "dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "tileSize": 256, "maxzoom": 4}
            },
            "layers": [{"id": "plugin", "type": "test.cached-sprite"}]
        }`,
	)
	dem := ready(mln_style.source_clone(mln_style.style_source(&style, "dem")))
	for edit in ([?]mln_style.Edit{mln_style.Edit_Remove_Source(strings.clone("dem")), mln_style.Edit_Add_Source(dem)}) {
		err := mln_style.style_apply(&style, edit)
		fmt.assertf(err == nil, "the style's edit: %v", err)
	}

	sea_level := mln_style.bitmap_image_make(mln_style.Premultiplied, {256, 256})
	defer mln_style.bitmap_image_destroy(&sea_level)
	for i := 0; i < len(sea_level.data); i += 4 {
		copy(sea_level.data[i:], []u8{1, 134, 160, 255})
	}
	files := stub_file_source_create(.Synchronous)
	stub_file_source_set_global_response(
		files,
		support.closure_create(
			response_ok(mln_wire.shared_bytes_create(encode_png(&sea_level))),
			proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
				if !strings.has_prefix(resource.url, "dem/") {
					return nil
				}
				return response_clone((^Response)(env), support.process_allocator())
			},
			response_destroy,
		),
	)
	session: Session
	session_init(&session, registry, style, files)
	defer session_destroy(&session)

	// Settle the DEM tiles and start the sprite's fetch.
	for _ in 0 ..< 6 {
		session_frame(&session)
		pool_run_all(&session.pool_)
	}
	testing.expect_value(t, held_urls(files), "https://example.org/badge.bin")

	// Once the drape is cached, later frames while the fetch is pending must not run
	// `prepare` or draw drapes again, and must keep the fetch alive.
	before := lookups.prepares
	drawn := session_frame(&session)
	testing.expect_value(t, lookups.prepares, before)
	testing.expect_value(t, held_urls(files), "https://example.org/badge.bin")
	testing.expect_value(t, drawn.drapes_drawn, 0)

	// When the sprite arrives, the images' version changes, drapes draw again, and the
	// plugin finds the image.
	respond_held(files)
	for _ in 0 ..< 8 {
		pool_run_all(&session.pool_)
		drawn = session_frame(&session)
		if lookups.ratio == 1.0 && drawn.full {
			break
		}
	}
	testing.expect_value(t, lookups.ratio, 1.0)
}

@(test)
render__tests__sprites__style_edit_cancels_dropped_pending_sprite_and_keeps_unrelated_edit_alive :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	lookups: Lookups
	registry := cached_registry(functions_builder(), false, &lookups)
	style := parse(
		registry,
		`{
                "version": 8,
                "sprite": [{
                    "id": "icons",
                    "org.maplibre.mlnrs:type": "test.density",
                    "org.maplibre.mlnrs:assets": {
                        "badge": {"url": "https://example.org/badge.bin"},
                        "other": {"url": "https://example.org/other.bin"}
                    }
                }],
                "sources": {},
                "layers": [{"id": "plugin", "type": "test.cached-sprite"}]
            }`,
	)
	session: Session
	session_init(&session, registry, style, stub_file_source_create(.Manual))
	defer session_destroy(&session)

	session_frame(&session)
	session_frame(&session)
	testing.expect_value(t, held_urls(session.files), "https://example.org/badge.bin")

	// Editing an unrelated paint property keeps the pending fetch alive.
	session_set_property(&session, "plugin", "scale", "2.0")
	session_frame(&session)
	testing.expect_value(t, held_urls(session.files), "https://example.org/badge.bin")

	// Switching to another sprite cancels the old fetch and starts the new one.
	session_set_property(&session, "plugin", "icon", `"icons:other"`)
	session_frame(&session)
	session_frame(&session)
	testing.expect_value(t, held_urls(session.files), "https://example.org/other.bin")

	// Clearing the sprite property drops demand, cancels the fetch, and finishes the
	// frame.
	session_set_property(&session, "plugin", "icon", `""`)
	drawn := session_frame(&session)
	testing.expect_value(t, held_urls(session.files), "")
	testing.expect(t, drawn.full)
}

// A sprite that keeps the options it was last asked with.
Options_Capture :: struct {
	seen: ^string, // Borrowed: valid while the test runs; the test's.
}

options_capture_type := mln_plugin.Sprite_Plugin_Type(Options_Capture, struct {}) {
	name = "test.capture-options",
	prepare = proc(
		plugin: ^Options_Capture,
		request: ^mln_plugin.Sprite_Request,
		allocator: runtime.Allocator,
	) -> (
		mln_plugin.Prepared_Sprite,
		mln_plugin.Error,
	) {
		plugin.seen^ = strings.clone(request.options, context.temp_allocator)
		rgba := make([]u8, 2 * 2 * 4, allocator)
		return mln_plugin.Prepared_Sprite_Pixels{info = {width = 2, height = 2, pixel_ratio = 1}, rgba = rgba}, nil
	},
}

@(test)
render__tests__sprites__template_sprite_requests_receive_collection_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	lookups: Lookups
	seen: string
	builder := functions_builder()
	err := registry_builder_add_sprite_plugin(&builder, Options_Capture{&seen}, &options_capture_type)
	testing.expect(t, err == nil)
	registry := cached_registry(builder, false, &lookups)
	style := parse(
		registry,
		`{
                "version": 8,
                "sprite": [{
                    "id": "icons",
                    "org.maplibre.mlnrs:type": "test.capture-options",
                    "url": "https://example.org/{name}.svg",
                    "org.maplibre.mlnrs:options": {"size": 36}
                }],
                "sources": {},
                "layers": [{"id": "plugin", "type": "test.cached-sprite"}]
            }`,
	)
	session: Session
	session_init(&session, registry, style, stub_file_source_create(.Manual))
	defer session_destroy(&session)

	session_frame(&session)
	session_frame(&session)
	testing.expect_value(t, held_urls(session.files), "https://example.org/badge.svg")
	respond_held(session.files)
	session_settle(t, &session)
	testing.expect_value(t, seen, `{"size":36}`)
}
