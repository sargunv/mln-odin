package mln_engine// lint: os-token (only the tests of a module for browsers use it)

// feature: testing
@(require) import "core:strings"

// feature: testing
@(require) import mln_gfx "mln:gfx"
// feature: testing
@(require) import mln_style "mln:style"
// feature: testing
@(require) import "mln:support"

// A renderer for the tests of a module without a graphics device, such as those
// that run in Node: it asks for the tiles, glyphs and images of its map's view, and
// lays them out, and draws its frames on the tests' `Gpu`, which draws nothing. And
// what lets those tests see the browser's services at work by themselves.

when FEATURE_TESTING {
	// Free it with `web_test_renderer_destroy`.
	Web_Test_Renderer :: struct {
		gpu:      Fake_Gpu, // Owned.
		// Its frames are textures of `gpu`.
		target:   mln_gfx.Offscreen_Target,
		renderer: Renderer, // Owned.
	}

	// A renderer of frames of `size` pixels for `map_`, which must have no target of
	// its own, on the pool of its context. The map must come from a context. Returns
	// memory from `allocator`.
	@(require_results)
	web_test_renderer_make :: proc(
		map_: ^Map,
		size: mln_style.Size,
		allocator := context.allocator,
	) -> (
		self: Web_Test_Renderer,
		err: mln_style.Error,
	) {
		factory := map_renderer_factory(map_) or_return
		defer renderer_factory_destroy(&factory)
		self.gpu = fake_gpu_default(allocator)
		self.target = mln_gfx.offscreen_target_make({size.width, size.height})
		self.renderer = renderer_with_fonts(
			&self.gpu.gpu,
			map_pixel_ratio(map_),
			local_glyphs_clone(&factory.local_glyphs),
			support.arc_clone(factory.glyph_cache),
			font_face_engine_retain(factory.font_face_engine),
			support.arc_clone(factory.registry),
			pump_waker(),
			&factory.pool,
			allocator,
		)
		renderer_set_event_buffering(&self.renderer, true)
		return self, nil
	}

	web_test_renderer_destroy :: proc(self: ^Web_Test_Renderer) {
		mln_gfx.frame_target_tear_down(&self.target.frame_target, &self.gpu.gpu)
		fake_gpu_destroy(&self.gpu)
		renderer_destroy(&self.renderer)
		self^ = {}
	}

	// Takes the tiles that arrived, and draws the map's last update if there is
	// something to draw, once the time has come where the map waits for one. The map gets what the renderer reports, as from a target of
	// its own.
	web_test_renderer_frame :: proc(self: ^Web_Test_Renderer, map_: ^Map) {
		map_sample_frame(map_)
		if at, ok := map_.repaint_at.?; ok && !tick_before(mln_style.clock_now(nil), at) {
			map_trigger_repaint(map_)
		}
		map_process_events(map_)
		renderer_receive_tiles(&self.renderer)
		if latest, has_latest := map_latest_update(map_); has_latest {
			defer update_destroy(&latest)
			gpu, target := &self.gpu.gpu, &self.target.frame_target
			if frame, updated := renderer_update(&self.renderer, gpu, latest.parameters); updated {
				if image, begun := mln_gfx.frame_target_begin_frame(target, gpu); begun {
					drawn := renderer_render(&self.renderer, gpu, &image, frame)
					handoff, err := mln_gfx.frame_target_end_frame(target, gpu)
					renderer_finish_frame(&self.renderer, gpu, drawn, handoff, err)
				} else {
					updated_frame_destroy(&frame)
				}
			}
		}
		events := renderer_take_events(&self.renderer)
		defer delete(events)
		for event in events {
			map_handle_renderer_event(map_, event)
		}
		map_process_reports(map_)
	}

	// How the browser's decode of an image compares with the engine's own.
	Web_Test_Decoded :: struct {
		size:       mln_style.Size,
		// The most that a byte of the straight RGBA8 pixels differs by.
		difference: u32,
		// nil is success. It lives in temp memory.
		err:        mln_style.Error,
	}

	// Decodes `data` with the browser's decoder, as the map does, and compares it with
	// what `decode_image` makes of it. Takes ownership of `done`, which runs once,
	// later unless `data` is no image.
	web_test_decode :: proc(data: []u8, done: support.Task(Web_Test_Decoded), allocator := context.allocator) {
		Captures :: struct {
			done: support.Task(Web_Test_Decoded), // Owned.
			own:  mln_style.Premultiplied_Image, // Owned.
		}
		own, _ := decode_image(data, allocator)
		decode_source(data, support.task_make(Captures{done, own}, proc(captured: ^Captures, decoded: Decode_Result) {
					image := decoded.value
					defer mln_style.bitmap_image_destroy(&image)
					result := Web_Test_Decoded {
						size = image.size,
						err  = decoded.err,
					}
					if len(image.data) == len(captured.own.data) {
						for texel, i in image.data {
							result.difference = max(
								result.difference,
								u32(abs(i32(texel) - i32(captured.own.data[i]))),
							)
						}
					} else {
						result.difference = max(u32)
					}
					support.task_run(&captured.done, result)
				}, proc(captured: ^Captures) {
					mln_style.bitmap_image_destroy(&captured.own)
				}, allocator), allocator)
	}

	// The glyph of `character` that the browser draws in the font `name`, with the
	// forms for `language`. Returns memory from `allocator`; free it with
	// `glyph_destroy`.
	@(require_results)
	web_test_rasterize :: proc(
		name: string,
		character: u16,
		language: Maybe(string),
		allocator := context.allocator,
	) -> (
		glyph: Glyph,
		ok: bool,
	) {
		local := map_local_glyphs_for(true, true, allocator)
		defer local_glyphs_destroy(&local)
		font_stack := make(Font_Stack, context.temp_allocator)
		append(&font_stack, name)
		return(
			local_glyph_rasterizer_rasterize_glyph(
				local.rasterizer,
				&font_stack,
				{code = character},
				language,
				allocator,
			).? \
		)
	}

	// What `web_test_fetch` asks for, all borrowed for the call.
	Web_Test_Fetch :: struct {
		url:          string,
		// Whether it is an image, with an image's `Accept`, or a resource of any kind.
		image:        bool,
		// A header of the host's; none without a name.
		header_name:  string,
		header_value: string,
		range:        Maybe([2]u64),
		// The tag of a copy that the requester has.
		etag:         Maybe(string),
	}

	// Has the browser's transport make a request, whose response goes to `done`.
	// Takes ownership of `done`. Destroying the request (`request_destroy`) cancels
	// it.
	@(require_results)
	web_test_fetch :: proc(
		fetch: Web_Test_Fetch,
		done: support.Task(Response),
		allocator := context.allocator,
	) -> Request {
		resource := resource_make(.Image if fetch.image else .Unknown, fetch.url, allocator)
		resource.data_range = fetch.range
		if etag, ok := fetch.etag.?; ok {
			resource.prior = Prior {
				etag      = strings.clone(etag, allocator),
				allocator = allocator,
			}
		}
		headers := make(Http_Headers, allocator)
		if fetch.header_name != "" {
			append(
				&headers,
				Http_Headers_Header {
					name = strings.clone(fetch.header_name, allocator),
					value = strings.clone(fetch.header_value, allocator),
				},
			)
		}
		request, responder := request_once(done, allocator)
		transport := default_transport("")
		defer http_transport_release(transport)
		http_transport_start(transport, transfer_request_make(resource, headers, responder, allocator))
		return request
	}
}
