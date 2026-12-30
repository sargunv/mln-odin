#+test
package mln_engine

// The renderer through its frames: what the terrain loads and tells the map,
// which drapes draw again and what they hold, cross-fades, and what the
// orchestrator destroys on its workers. The tests are in render_tests_*.odin,
// and share the helpers here.

import "core:fmt"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// The message of `err`, for the harness procs' asserts; "" for nil.
@(private = "file")
error_text :: proc(err: mln_style.Error) -> string {
	text := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&text, err)
	return strings.to_string(text)
}

// A waker that asks nobody for an update. One strong reference from
// `allocator`.
@(private = "file", require_results)
no_waker :: proc(allocator := context.allocator) -> ^Event_Queue_Waker {
	return support.arc_closure_from_proc(proc(env: rawptr) {}, allocator)
}

// The still image request numbered `n`, which counts from 1.
@(private, require_results)
still :: proc(n: u64) -> Still_Image_Id {
	fmt.assertf(n != 0, "requests number from 1")
	return Still_Image_Id(n)
}

// An update in `mode` of `style_`, loaded, in `view`, with the map's
// defaults otherwise: no clock, file source, fades or ground.
//
// Takes ownership of `style_` (a strong reference) and of `view`. Held by value;
// the default contents it shares come from `allocator`. Free it with
// `update_parameters_destroy`, or put it behind a reference with
// `support.arc_create(.., update_parameters_destroy)`.
@(private, require_results)
update_parameters :: proc(
	style_: ^mln_style.Shared_Style,
	view: View,
	mode: Map_Mode,
	allocator := context.allocator,
) -> Update_Parameters {
	context.allocator = allocator
	return {
		style_loaded = true,
		mode = mode,
		pixel_ratio = 1.0,
		time_point = nil,
		view = view,
		min_zoom = 0.0,
		max_zoom = 22.0,
		camera_moving = false,
		style = style_,
		font_faces = nil,
		sprite_loaded = true,
		feature_states = shared_feature_states_by_source_create(feature_states_by_source_default()),
		file_source = nil,
		prefetch_zoom_delta = 0,
		still_image = 0,
		update_id = 0,
		cross_source_collisions = true,
		fade_duration = nil,
		fades = true,
		terrain = TERRAIN_OPTIONS_DEFAULT,
		elevation = nil,
		tile_lod_zoom_tolerance = DEFAULT_ZOOM_TOLERANCE,
		tile_lod_zoom_shift = 0.0,
		subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		image_frames = shared_image_frames_create(make(Image_Frames)),
		image_source_frames = shared_image_frames_create(make(Image_Frames)),
		host_expression_epochs = support.arc_create(host_expression_epochs_default(), host_expression_epochs_destroy),
		clear_color = {},
		antialiasing_sample_count = 1,
	}
}

// The style of `json_`: its sources with what their types know without a
// fetch, its layers, its terrain, its sky and its transition. A style that
// doesn't parse ends the test. Returns memory from `allocator`; free it with
// `mln_style.style_destroy`, or give it to `mln_style.shared_style_create`.
@(private, require_results)
style_of :: proc(json_: string, allocator := context.allocator) -> mln_style.Style {
	registry_ := registry()
	defer support.arc_release(registry_)
	return style_with_registry(registry_, json_, allocator)
}

// `style_of`, parsed against `registry_`, which it borrows.
@(private, require_results)
style_with_registry :: proc(registry_: ^Registry, json_: string, allocator := context.allocator) -> mln_style.Style {
	context.allocator = allocator
	parsed, parse_err := mln_style.style_from_json(registry_.style, json_)
	fmt.assertf(parse_err == nil, "the style: %s", error_text(parse_err))
	defer mln_style.style_destroy(&parsed)
	style_ := mln_style.style_make(support.arc_clone(registry_.style))
	apply :: proc(style_: ^mln_style.Style, edit: mln_style.Edit) {
		err := mln_style.style_apply(style_, edit)
		fmt.assertf(err == nil, "the style's edit: %s", error_text(err))
	}
	for &source in parsed.sources.sources {
		apply(&style_, mln_style.Edit_Add_Source(ready(mln_style.source_clone(&source))))
	}
	layers := mln_style.layer_list_iter(parsed.layers)
	for layer_ in mln_style.layer_list_iter_next(&layers) {
		apply(&style_, mln_style.Edit_Add_Layer{layer = mln_style.layer_clone(layer_), before = nil})
	}
	terrain: Maybe(mln_style.Terrain)
	if parsed_terrain := parsed.terrain; parsed_terrain != nil {
		terrain = mln_style.terrain_clone(parsed_terrain)
	}
	apply(&style_, mln_style.Edit_Set_Terrain{terrain})
	sky: Maybe(mln_style.Sky)
	if parsed_sky := parsed.sky; parsed_sky != nil {
		sky = mln_style.Sky {
			properties = mln_style.sky_properties_clone(&parsed_sky.properties),
		}
	}
	apply(&style_, mln_style.Edit_Set_Sky{sky})
	apply(&style_, parsed.transition)
	return style_
}

// A file source whose every response is a DEM tile at sea level, in the
// Mapbox encoding: (1 * 65536 + 134 * 256 + 160) * 0.1 - 10000 = 0 m. A strong
// reference from `allocator`; release it with `file_source_release`.
@(private, require_results)
sea_level_dem :: proc(allocator := context.allocator) -> ^File_Source {
	context.allocator = allocator
	sea_level := mln_style.bitmap_image_make(mln_style.Premultiplied, {256, 256})
	defer mln_style.bitmap_image_destroy(&sea_level)
	for i := 0; i < len(sea_level.data); i += 4 {
		copy(sea_level.data[i:], []u8{1, 134, 160, 255})
	}
	tile := response_ok(mln_wire.shared_bytes_create(encode_png(&sea_level)))
	tiles := stub_file_source_create(.Synchronous)
	stub_file_source_set_global_response(
		tiles,
		support.closure_create(tile, proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
				return response_clone((^Response)(env), support.process_allocator())
			}, response_destroy),
	)
	return &tiles.file_source
}

// Draws frames of `parameters` until one draws the whole map, running the
// background work they start between them and telling each the ground the
// last one drew. Frames that fail, or that never draw the whole map, end the
// test. `pool_` is a `pool_local`: nothing waits for what a worker has taken.
// Takes ownership of `parameters`.
@(private)
draw_whole_map :: proc(renderer: ^Test_Renderer, pool_: ^Pool, parameters: Update_Parameters) {
	parameters := parameters
	defer update_parameters_destroy(&parameters)
	for _ in 0 ..< 20 {
		full := false
		elevation: ^Elevation // Strong; may be nil.
		reported := false // Whether the frame reported `elevation`.
		update_ := support.arc_create(update_parameters_clone(&parameters), update_parameters_destroy)
		events := test_renderer_frame(renderer, update_)
		for &event in events {
			#partial switch &e in event {
			case Renderer_Event_Render_Frame_Finished:
				fmt.assertf(e.error == nil, "the frame's error: %s", error_text(e.error))
				full = e.mode == .Full
			case Renderer_Event_Terrain_Elevation:
				elevation_release(elevation)
				elevation = (^Elevation)(e)
				reported = true
				e = nil
			case:
			}
		}
		test_renderer_events_destroy(events)
		support.arc_release(update_)
		grounded := !reported
		if reported {
			elevation_release(parameters.elevation)
			parameters.elevation = elevation
		}
		if full && grounded {
			return
		}
		pool_run_all(pool_)
	}
	fmt.assertf(false, "the frames never drew the whole map")
}

// An orchestrator whose background work runs on `pool_`, which it borrows.
// Returns memory from `allocator`; free it with `render_orchestrator_destroy`.
@(private, require_results)
orchestrator :: proc(pool_: ^Pool, allocator := context.allocator) -> Render_Orchestrator {
	context.allocator = allocator
	return render_orchestrator_make(
		true,
		8192,
		Local_Glyphs{},
		support.arc_create(glyph_cache_default(), glyph_cache_destroy),
		default_engine(),
		registry(),
		no_waker(),
		pool_,
	)
}

// A renderer that draws its frames on the tests' GPU, which draws nothing,
// into an offscreen target.
//
// A movable value, made by `test_renderer_make`, `test_renderer_with_registry`
// or `test_renderer_with_window_attachments`; free it with
// `test_renderer_destroy`.
@(private)
Test_Renderer :: struct {
	gpu:                Fake_Gpu, // Owned.
	// Its frames are textures of `gpu`.
	target:             mln_gfx.Offscreen_Target,
	renderer:           Renderer, // Owned.
	events:             Renderer_Events, // Owned.
	// Whether passes draw into the frame's depth and stencil only with its
	// color, as into a window's.
	window_attachments: bool,
}

// A renderer of `size` pixels whose background work runs on `pool_`, which it
// borrows. Returns memory from `allocator`; free it with
// `test_renderer_destroy`.
@(private, require_results)
test_renderer_make :: proc(size: mln_style.Size, pool_: ^Pool, allocator := context.allocator) -> Test_Renderer {
	return test_renderer_with_registry(size, registry(), pool_, allocator)
}

// A renderer of `size` pixels with `registry_` whose background work runs
// on `pool_`. Takes ownership of `registry_`, a strong reference; otherwise as
// `test_renderer_make`.
@(private, require_results)
test_renderer_with_registry :: proc(
	size: mln_style.Size,
	registry_: ^Registry,
	pool_: ^Pool,
	allocator := context.allocator,
) -> Test_Renderer {
	context.allocator = allocator
	gpu := fake_gpu_default()
	renderer := renderer_make(&gpu.gpu, 1.0, Local_Glyphs{}, registry_, no_waker(), pool_)
	events := event_queue_make(Renderer_Event, renderer_event_destroy)
	renderer_set_event_queue(&renderer, event_queue_clone(&events))
	target := mln_gfx.offscreen_target_make({size.width, size.height})
	return {gpu = gpu, target = target, renderer = renderer, events = events, window_attachments = false}
}

// A renderer of `size` pixels whose background work runs on `pool_`,
// whose frames' depth and stencil passes draw into only with the
// frames' color, as into a window's. Otherwise as `test_renderer_make`.
@(private, require_results)
test_renderer_with_window_attachments :: proc(
	size: mln_style.Size,
	pool_: ^Pool,
	allocator := context.allocator,
) -> Test_Renderer {
	renderer := test_renderer_make(size, pool_, allocator)
	renderer.window_attachments = true
	return renderer
}

// Draws a frame of `parameters`, and returns what the renderer reported. An
// update that draws no frame ends the test.
//
// Borrows `parameters`. The caller owns the list, in memory from `allocator`, and
// its events: free both with `test_renderer_events_destroy`.
@(private, require_results)
test_renderer_frame :: proc(
	self: ^Test_Renderer,
	parameters: ^Update_Parameters,
	allocator := context.allocator,
) -> [dynamic]Renderer_Event {
	rendered, events := test_renderer_try_frame(self, parameters, allocator)
	fmt.assertf(rendered, "a continuous map's frame")
	return events
}

// Updates and, if ready, draws a frame of `parameters`. Returns whether a
// frame was rendered alongside the events the renderer reported, which the
// caller owns as `test_renderer_frame`'s.
@(private, require_results)
test_renderer_try_frame :: proc(
	self: ^Test_Renderer,
	parameters: ^Update_Parameters,
	allocator := context.allocator,
) -> (
	rendered: bool,
	events: [dynamic]Renderer_Event,
) {
	gpu := &self.gpu.gpu
	target := &self.target.frame_target
	frame, updated := renderer_update(&self.renderer, gpu, parameters)
	if !updated {
		return false, event_queue_take(&self.events, allocator)
	}
	image, begun := mln_gfx.frame_target_begin_frame(target, gpu)
	fmt.assertf(begun, "the frame's image")
	if depth_stencil, ok := image.depth_stencil.?; self.window_attachments && ok {
		fake_gpu_pair_attachments(&self.gpu, image.color, depth_stencil)
		image.depth_attachable_to_any_color = false
	}
	drawn := renderer_render(&self.renderer, gpu, &image, frame)
	handoff, handoff_err := mln_gfx.frame_target_end_frame(target, gpu)
	renderer_finish_frame(&self.renderer, gpu, drawn, handoff, handoff_err)
	return true, event_queue_take(&self.events, allocator)
}

// Tears the target down on the GPU too.
@(private)
test_renderer_destroy :: proc(self: ^Test_Renderer) {
	if self.target.frame_target.vtable != nil {
		mln_gfx.frame_target_tear_down(&self.target.frame_target, &self.gpu.gpu)
	}
	fake_gpu_destroy(&self.gpu)
	renderer_destroy(&self.renderer)
	event_queue_destroy(&self.events)
	self^ = {}
}

// Frees what `test_renderer_frame` and `test_renderer_try_frame` return, the
// events and their list, for a test that ignores them:
// `test_renderer_events_destroy(test_renderer_frame(&renderer, parameters))`.
@(private)
test_renderer_events_destroy :: proc(events: [dynamic]Renderer_Event) {
	support.destroy_all(events[:], renderer_event_destroy)
	delete(events)
}

@(test)
render__tests__a_frame_flushes_once_in_end_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	size := mln_style.Size{64, 64}
	renderer := test_renderer_make(size, &pool_)
	defer test_renderer_destroy(&renderer)
	style_ := mln_style.shared_style_create(style_of(`{"version": 8, "sources": {}, "layers": []}`))
	transform := transform_make(.None)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, size) == nil)
	parameters := support.arc_create(
		update_parameters(style_, view_clone(&transform.state.view), .Continuous),
		update_parameters_destroy,
	)
	defer support.arc_release(parameters)

	gpu := &renderer.gpu.gpu
	target := &renderer.target.frame_target
	frame, updated := renderer_update(&renderer.renderer, gpu, parameters)
	if !testing.expect(t, updated, "frame update") {
		return
	}
	image, begun := mln_gfx.frame_target_begin_frame(target, gpu)
	if !testing.expect(t, begun, "frame image") {
		updated_frame_destroy(&frame)
		return
	}
	before := renderer.gpu.flushes
	drawn := renderer_render(&renderer.renderer, gpu, &image, frame)
	testing.expectf(
		t,
		renderer.gpu.flushes == before,
		"Renderer::render must not flush before target::end_frame: %d flushes, had %d",
		renderer.gpu.flushes,
		before,
	)
	handoff, handoff_err := mln_gfx.frame_target_end_frame(target, gpu)
	testing.expectf(
		t,
		renderer.gpu.flushes == before + 1,
		"target::end_frame flushes the frame once: %d flushes, had %d",
		renderer.gpu.flushes,
		before,
	)
	renderer_finish_frame(&renderer.renderer, gpu, drawn, handoff, handoff_err)
	testing.expectf(
		t,
		renderer.gpu.flushes == before + 1,
		"Renderer::finish_frame adds no extra flush: %d flushes, had %d",
		renderer.gpu.flushes,
		before,
	)
}

// Every tile of `sea_level_dem` is 256 texels wide and high, all of them the
// encoding of 0 m.
@(test)
port__render__tests__sea_level_dem_answers_with_tiles_at_sea_level :: proc(t: ^testing.T) {
	testkit.begin(t)
	source := sea_level_dem()
	defer file_source_release(source)
	for z in u8(0) ..= 1 {
		resource := resource_tile("{z}", 1.0, 0, 0, z, tile_addressing_from_scheme(.Xyz), .Image, .All)
		defer resource_destroy(&resource)
		response := answer(source, &resource)
		defer response_destroy(&response)
		data := response_data(&response)
		if !testing.expect(t, data != nil) {
			return
		}
		image, err := decode_png(data.bytes[:])
		defer mln_style.bitmap_image_destroy(&image)
		testing.expect(t, err == nil)
		testing.expect_value(t, image.size, {256, 256})
		testing.expect_value(t, len(image.data), 256 * 256 * 4)
		sea_level := [4]u8{1, 134, 160, 255}
		others := 0
		for byte_, i in image.data {
			if byte_ != sea_level[i % 4] {
				others += 1
			}
		}
		testing.expect_value(t, others, 0)
	}
}
