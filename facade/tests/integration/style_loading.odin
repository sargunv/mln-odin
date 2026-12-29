#+test
#+private file
package mln_facade_tests_integration

// Styles that load from the cache and the network, and what a loaded style
// reports and requests. Only a build with the `sqlite-cache` feature has these
// tests.

@(require) import "core:fmt" // feature: sqlite-cache
@(require) import "core:slice" // feature: sqlite-cache
@(require) import "core:strings" // feature: sqlite-cache
@(require) import "core:sync" // feature: sqlite-cache
@(require) import "core:testing" // feature: sqlite-cache
import mln_engine "mln:engine"
@(require) import mln_rs "mln:facade" // feature: sqlite-cache
@(require) import mln_style "mln:style" // feature: sqlite-cache
@(require) import "mln:support" // feature: sqlite-cache
@(require) import "mln:support/testkit" // feature: sqlite-cache
@(require) import serde_json "mln:third_party/serde_json" // feature: sqlite-cache
@(require) import mln_wire "mln:wire" // feature: sqlite-cache

when mln_engine.FEATURE_SQLITE_CACHE {
	// A new temporary directory. Free it with `testkit.temp_dir_destroy`.
	@(require_results)
	new_dir :: proc() -> testkit.Temp_Dir {
		dir, err := testkit.temp_dir_make()
		fmt.assertf(err == nil, "a temporary directory: %v", err)
		return dir
	}

	// A context that keeps its cache in `dir`. Free it with
	// `mln_engine.context_destroy`, or give it to a map.
	@(require_results)
	cached_context :: proc(dir: ^testkit.Temp_Dir) -> mln_rs.Context {
		options := mln_rs.Context_Options {
			cache_path = strings.concatenate({dir.path, "/cache.db"}, context.temp_allocator),
		}
		context_, err := mln_rs.context_(&options)
		expect_ok(err)
		return context_
	}

	// `response`, which went stale at the epoch.
	@(require_results)
	expired :: proc(response: mln_engine.Response) -> mln_engine.Response {
		response := response
		response.caching.expires = mln_engine.Timestamp(0)
		return response
	}

	// The last segment of `url`'s path. Borrows `url`.
	@(require_results)
	file_name :: proc(url: string) -> string {
		return url[strings.last_index_byte(url, '/') + 1:]
	}

	// A provider that holds its requests until it opens, and then answers them
	// and those after with `answer`.
	//
	// The context's provider shares it; release a reference with
	// `support.arc_release`. Crosses threads.
	Gate :: struct {
		using arc: support.Arc,
		// Whether it opened, and the requests it holds until then.
		mutex:     sync.Mutex,
		opened:    bool, // guarded by mutex
		held:      [dynamic]mln_rs.Resource_Request, // guarded by mutex. Owned, as are the requests.
		answer:    support.Closure(proc(env: rawptr, request: ^mln_rs.Resource_Request) -> mln_engine.Response), // Owned.
	}

	gate_destroy :: proc(self: ^Gate) {
		support.destroy_list(&self.held, mln_engine.resource_request_destroy)
		support.closure_destroy(&self.answer)
	}

	// Sets `context_`'s provider to one that holds every request, and answers
	// them with `answer` once `gate_open` is called. Takes ownership of
	// `answer`, which runs on the context's threads; the gate is a strong
	// reference.
	@(require_results)
	gate_install :: proc(
		context_: ^mln_rs.Context,
		answer: support.Closure(proc(env: rawptr, request: ^mln_rs.Resource_Request) -> mln_engine.Response),
	) -> ^Gate {
		gate := support.arc_create(Gate{held = make([dynamic]mln_rs.Resource_Request), answer = answer}, gate_destroy)
		provider := support.closure_create(
			support.arc_clone(gate),
			proc(env: rawptr, request: mln_rs.Resource_Request) {
				provider := (^^Gate)(env)^
				request := request
				sync.mutex_lock(&provider.mutex)
				if !provider.opened {
					append(&provider.held, request)
					sync.mutex_unlock(&provider.mutex)
					return
				}
				sync.mutex_unlock(&provider.mutex)
				response := provider.answer.call(provider.answer.env, &request)
				_ = mln_engine.resource_request_respond(request, response)
			},
			proc(env: ^^Gate) {
				support.arc_release(env^)
			},
		)
		mln_engine.context_set_resource_provider(context_, mln_engine.resource_provider_from_closure(provider))
		return gate
	}

	// Answers the requests held so far, and those after at once.
	gate_open :: proc(self: ^Gate) {
		sync.mutex_lock(&self.mutex)
		self.opened = true
		held := self.held
		self.held = nil
		sync.mutex_unlock(&self.mutex)
		defer delete(held)
		for &request in held {
			response := self.answer.call(self.answer.env, &request)
			_ = mln_engine.resource_request_respond(request, response)
		}
	}

	// A style with no sources publishes an update once it loads: a continuous
	// map whose camera was set first, so that the style's default camera
	// doesn't jump it, still renders the style and finishes loading.
	@(test)
	style_loading__a_sourceless_style_loaded_after_the_camera_renders :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) do return
		map_ := still_map_continuous()
		defer still_map_destroy(&map_)
		still_map_jump(&map_, {center = ll(10.0, 20.0), zoom = 3.0})
		still_map_load_json(
			&map_,
			`{"version": 8, "sources": {}, "layers": [
            {"id": "bg", "type": "background", "paint": {"background-color": "#00ff00"}}
        ]}`,
		)

		frame_result_destroy(still_map_settle(&map_))
		finished := false
		for event in map_.events {
			if _, ok := event.(mln_engine.Map_Event_Loading_Finished); ok {
				finished = true
				break
			}
		}
		testing.expect(t, finished)
		testing.expect_value(t, still_map_image_center(&map_), [4]u8{0, 255, 0, 255})
	}

	// A map shows what the cache holds while the network doesn't answer, even
	// once it has expired: what the map that filled the cache showed.
	@(test)
	style_loading__an_expired_cache_stands_in_for_a_network_that_never_answers :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) do return
		style_url := "http://127.0.0.1:3000/style.json"
		dir := new_dir()
		defer testkit.temp_dir_destroy(&dir)
		online: mln_style.Premultiplied_Image
		defer mln_style.bitmap_image_destroy(&online)
		{
			// The cache gets expired copies of everything the map needs.
			seeding := still_map_on(cached_context(&dir), still_options_default())
			defer still_map_destroy(&seeding)
			requests := serve(&seeding.context_, {
				call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
					file := file_name(resource.url)
					switch file {
					case "sprite.json", "sprite.png", "streets.json", "style.json", "0-0-0.vector.pbf":
					case "0-255.pbf":
						file = "glyph.pbf"
					case:
						return not_found()
					}
					path := strings.concatenate({"test/fixtures/map/offline/", file}, context.temp_allocator)
					return expired(file_response(path))
				},
			})
			defer support.arc_release(requests)
			still_map_load_url(&seeding, style_url)
			online = still_map_render(&seeding)
		}

		// The network never answers: the gate never opens.
		map_ := still_map_on(cached_context(&dir), still_options_default())
		defer still_map_destroy(&map_)
		gate := gate_install(&map_.context_, {
			call = proc(env: rawptr, request: ^mln_rs.Resource_Request) -> mln_engine.Response {
				return not_found()
			},
		})
		// The provider keeps a reference of its own.
		support.arc_release(gate)
		still_map_load_url(&map_, style_url)
		offline := still_map_render(&map_)
		defer mln_style.bitmap_image_destroy(&offline)
		drawn := false
		for i := 3; i < len(offline.data); i += 4 {
			if offline.data[i] > 0 {
				drawn = true
				break
			}
		}
		testing.expect(t, drawn, "the map draws")
		testing.expect_value(t, differing(&offline, &online), 0)
	}

	STYLE_URL :: "https://example.com/maps/test"

	// Pumps `map_`, and takes its events: whether one reports that the style
	// loaded.
	@(require_results)
	style_loaded :: proc(map_: ^mln_rs.Map) -> (loaded: bool) {
		mln_engine.map_process_events(map_)
		events := mln_engine.map_drain_events(map_)
		defer delete(events, context.allocator)
		for &event in events {
			if _, ok := event.(mln_engine.Map_Event_Style_Loaded); ok {
				loaded = true
			}
			mln_engine.map_event_destroy(&event)
		}
		return loaded
	}

	// Pumps `map_` until its style loads, waiting for `woken` between checks.
	wait_for_style :: proc(map_: ^mln_rs.Map, woken: ^Still_Map_Woken) {
		for !style_loaded(map_) {
			sync.mutex_lock(&woken.mutex)
			for !woken.flag {
				sync.cond_wait(&woken.condvar, &woken.mutex)
			}
			woken.flag = false
			sync.mutex_unlock(&woken.mutex)
		}
	}

	// Creates a headless map on `context_` with a condvar waker, loads `url`, and
	// waits for `Map_Event_Style_Loaded`. Free the map with
	// `mln_engine.map_destroy` and release the wake with `support.arc_release`.
	@(require_results)
	create_and_load_url :: proc(
		context_: ^mln_rs.Context,
		url: string,
	) -> (
		map_: mln_rs.Map,
		woken: ^Still_Map_Woken,
	) {
		err: mln_rs.Error
		map_, err = mln_engine.context_create_map(context_, mln_engine.MAP_OPTIONS_DEFAULT)
		expect_ok(err)
		woken = support.arc_create(Still_Map_Woken{})
		waker := support.arc_closure_create(support.arc_clone(woken), proc(env: rawptr) {
			signal := (^^Still_Map_Woken)(env)^
			if sync.guard(&signal.mutex) {
				signal.flag = true
			}
			sync.cond_broadcast(&signal.condvar)
		}, proc(env: ^^Still_Map_Woken) {
			support.arc_release(env^)
		})
		mln_engine.map_set_waker(&map_, waker)
		mln_engine.map_set_style_url(&map_, url)
		wait_for_style(&map_, woken)
		return map_, woken
	}

	// A context whose cache holds a copy of empty.json for `STYLE_URL` that
	// has expired, and the revalidations of that copy that its provider gets
	// after, unanswered. Free the context with `mln_engine.context_destroy` and
	// the receiver with `support.receiver_destroy`.
	@(require_results)
	expired_style_context :: proc(
		dir: ^testkit.Temp_Dir,
	) -> (
		context_: mln_rs.Context,
		revalidations: support.Receiver(mln_rs.Resource_Request),
	) {
		context_ = cached_context(dir)
		sender: support.Sender(mln_rs.Resource_Request)
		sender, revalidations = support.channel_make(
			mln_rs.Resource_Request,
			proc(request: ^mln_rs.Resource_Request) {mln_engine.resource_request_destroy(request)},
		)
		provider := support.closure_create(
			sender,
			proc(env: rawptr, request: mln_rs.Resource_Request) {
				request := request
				// The cached copy is usable, so the revalidation carries its
				// validators rather than its data.
				prior, ok := request.resource.prior.?
				if ok && prior.caching.expires != nil {
					// Once the receiver is gone, the test is over, and the
					// channel drops the request.
					support.sender_send((^support.Sender(mln_rs.Resource_Request))(env)^, request)
				} else {
					response := expired(file_response("test/fixtures/api/empty.json"))
					_ = mln_engine.resource_request_respond(request, response)
				}
			},
			support.sender_destroy,
		)
		mln_engine.context_set_resource_provider(&context_, mln_engine.resource_provider_from_closure(provider))
		// A map caches the expired copy. Destroyed, it cancels its own
		// revalidations, which go: the tests answer their maps' alone.
		caching, woken := create_and_load_url(&context_, STYLE_URL)
		mln_engine.map_destroy(&caching)
		support.arc_release(woken)
		for {
			request, ok, _ := support.receiver_try_recv(revalidations)
			if !ok {
				break
			}
			mln_engine.resource_request_destroy(&request)
		}
		return context_, revalidations
	}

	// The next revalidation that a map that's still live waits for. The caller
	// owns it.
	@(require_results)
	live_revalidation :: proc(
		revalidations: support.Receiver(mln_rs.Resource_Request),
		loc := #caller_location,
	) -> mln_rs.Resource_Request {
		for {
			revalidation := recv(revalidations, loc)
			if !mln_engine.resource_request_is_cancelled(&revalidation) {
				return revalidation
			}
			mln_engine.resource_request_destroy(&revalidation)
		}
	}

	// A fresh style with one layer, "revalidated". Free it with
	// `mln_engine.response_destroy`, or answer a request with it.
	@(require_results)
	revalidated_style :: proc() -> mln_engine.Response {
		style := `{"version": 8, "sources": {}, "layers": [{"id": "revalidated", "type": "background"}]}`
		bytes_ := slice.clone_to_dynamic(transmute([]u8)style)
		return mln_engine.response_ok(mln_wire.shared_bytes_create(bytes_))
	}

	// Whether the style of `map_` has a layer `id`.
	@(require_results)
	has_layer :: proc(map_: ^mln_rs.Map, id: string) -> bool {
		return mln_style.style_layer(&map_.style.style, id) != nil
	}

	// A map that shows an expired style from the cache takes the style that
	// its revalidation brings and reports that it loaded, unless an edit to the
	// style, or a projection set at runtime, came before it.
	@(test)
	style_loading__a_revalidated_style_replaces_an_expired_one_that_nothing_edited :: proc(t: ^testing.T) {
		testkit.begin(t)
		for edit in ([3]string{"nothing", "a layer", "the projection"}) {
			dir := new_dir()
			defer testkit.temp_dir_destroy(&dir)
			context_, revalidations := expired_style_context(&dir)
			defer mln_engine.context_destroy(&context_)
			defer support.receiver_destroy(&revalidations)
			map_, woken := create_and_load_url(&context_, STYLE_URL)
			defer support.arc_release(woken)
			defer mln_engine.map_destroy(&map_)
			revalidation := live_revalidation(revalidations)
			switch edit {
			case "a layer":
				layer := `{"id": "bg", "type": "background"}`
				expect_ok(mln_engine.map_add_style_layer_json(&map_, layer, nil))
			case "the projection":
				expect_ok(mln_engine.map_set_style_root_property(&map_, "projection", `{"type": "globe"}`))
			}
			expect_ok(mln_engine.resource_request_respond(revalidation, revalidated_style()))
			if edit == "nothing" {
				wait_for_style(&map_, woken)
				testing.expect(t, has_layer(&map_, "revalidated"), "the revalidated style loads")
				continue
			}
			// Pump any response that arrived, and verify the edit stays and the
			// revalidated style never loads.
			mln_engine.map_process_events(&map_)
			if edit == "a layer" {
				testing.expect(t, has_layer(&map_, "bg"), "the added layer stays")
			} else {
				property, property_err := mln_engine.map_style_root_property(&map_, "projection")
				expect_ok(property_err)
				text, ok := property.?
				defer delete(text)
				testing.expect(t, ok, "a projection")
				projection, parse_err := serde_json.from_str(text)
				defer serde_json.value_destroy(&projection)
				testing.expect(t, parse_err == nil)
				type, _ := serde_json.value_get(projection, "type")
				name, is_string := type.(string)
				testing.expectf(t, is_string && name == "globe", "%s", text)
			}
			testing.expect(t, !has_layer(&map_, "revalidated"), edit)
		}
	}

	// The fixture of the expired sprite test for the file `file`: its style,
	// source and sprite sheet's JSON, or the offline test's tile and sprite
	// image. Free it with `mln_engine.response_destroy`, or answer a request with
	// it.
	@(require_results)
	online_fixture :: proc(file: string) -> mln_engine.Response {
		dir := "online"
		switch file {
		case "sprite.png", "0-0-0.vector.pbf":
			dir = "offline"
		}
		return file_response(fmt.tprintf("test/fixtures/map/%s/%s", dir, file))
	}

	// The network's copy of the expired test's sprite sheet index: the cached
	// copy's images "a", "b" and "c", and a new one, "d". Free it with
	// `mln_engine.response_destroy`, or answer a request with it.
	@(require_results)
	revalidated_sprite_json :: proc() -> mln_engine.Response {
		index, err := serde_json.from_str(read_file("test/fixtures/map/online/sprite.json"))
		defer serde_json.value_destroy(&index)
		fmt.assertf(err == nil, "the sprite's JSON")
		a, _ := serde_json.value_get(index, "a")
		object, ok := &index.(serde_json.Object)
		fmt.assertf(ok, "the sprite's index is an object")
		_, replaced := serde_json.object_insert(object, strings.clone("d"), serde_json.value_clone(a))
		fmt.assertf(!replaced, "the sprite's index has no \"d\"")
		text := serde_json.to_bytes(index)
		defer delete(text)
		return mln_engine.response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(text)))
	}

	// The sprite files a provider served.
	Sprites_Served :: struct {
		using arc: support.Arc,
		mutex:     sync.Mutex,
		files:     map[string]struct{}, // guarded by mutex. Owned, as are the names.
	}

	// A sprite sheet that expired in the cache loads again once the network
	// answers, after the map has loaded from the cache, and its images stay in
	// the style.
	@(test)
	style_loading__an_expired_sprite_sheet_loads_again_once_the_network_answers :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) do return
		style_url := "http://127.0.0.1:3000/online/style.json"
		dir := new_dir()
		defer testkit.temp_dir_destroy(&dir)
		{
			// The cache gets copies of the style, its source and tile that never
			// expire, and expired ones of the sprite sheet.
			seeding := still_map_on(cached_context(&dir), still_options_default())
			defer still_map_destroy(&seeding)
			requests := serve(&seeding.context_, {
				call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
					response := online_fixture(file_name(resource.url))
					#partial switch resource.kind {
					case .Sprite_JSON, .Sprite_Image:
						return expired(response)
					}
					return response
				},
			})
			defer support.arc_release(requests)
			still_map_load_url(&seeding, style_url)
			image_destroy(still_map_render(&seeding))
		}

		options := still_options_default()
		options.mode = .Continuous
		map_ := still_map_on(cached_context(&dir), options)
		defer still_map_destroy(&map_)
		sprites_served := support.arc_create(
			Sprites_Served{files = make(map[string]struct{})},
			proc(self: ^Sprites_Served) {
				for file in self.files {
					delete(file)
				}
				delete(self.files)
				self.files = nil
			},
		)
		defer support.arc_release(sprites_served)
		answer := support.closure_create(
		support.arc_clone(sprites_served),
		proc(env: rawptr, request: ^mln_rs.Resource_Request) -> mln_engine.Response {
			sprites_served := (^^Sprites_Served)(env)^
			resource := &request.resource
			file := file_name(resource.url)
			#partial switch resource.kind {
			case .Sprite_JSON, .Sprite_Image:
				if sync.guard(&sprites_served.mutex) {
					if file not_in sprites_served.files {
						sprites_served.files[strings.clone(file, sprites_served.files.allocator)] = {}
					}
				}
				return revalidated_sprite_json() if resource.kind == .Sprite_JSON else online_fixture(file)
			}
			// The cache asks the network about every copy. These are
			// current: a new style would replace the one loaded, and its
			// images, until its own sprite sheet loads.
			return mln_engine.response_not_modified()
		},
		proc(env: ^^Sprites_Served) {
			support.arc_release(env^)
		},
		)
		gate := gate_install(&map_.context_, answer)
		defer support.arc_release(gate)
		// Whether the map's style has an image `id`.
		has_image :: proc(map_: ^Still_Map, id: string) -> bool {
			return mln_style.style_image(&map_.map_.style.style, id) != nil
		}
		still_map_load_url(&map_, style_url)
		frame_result_destroy(still_map_settle(&map_))
		if sync.guard(&sprites_served.mutex) {
			testing.expect_value(t, len(sprites_served.files), 0)
		}
		testing.expect(t, has_image(&map_, "a"), "the cached sprite sheet loads")
		testing.expect(t, !has_image(&map_, "d"))

		// The network answers once the map has loaded from the cache, as it
		// would coming online then. Each sprite sheet that loads ends with a
		// `Map_Event_Sprite_Loaded`, and the network's has "d".
		gate_open(gate)
		for !has_image(&map_, "d") {
			still_map_wait_wake(&map_)
		}
		if sync.guard(&sprites_served.mutex) {
			testing.expectf(
				t,
				len(sprites_served.files) == 2 &&
				"sprite.json" in sprites_served.files &&
				"sprite.png" in sprites_served.files,
				"%v",
				sprites_served.files,
			)
		}
		for image in ([3]string{"a", "b", "c"}) {
			testing.expect(t, has_image(&map_, image), image)
		}
	}

	// Switching styles drops the glyphs of the font stacks the new style no
	// longer uses, so switching back requests them again, and keeps the glyphs
	// of those it still uses. The glyphs stay out of the ambient cache, so each
	// load of them asks the provider before the still is drawn.
	@(test)
	style_loading__style_switch_evicts_the_glyphs_of_unused_font_stacks :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) do return
		map_ := still_map_still()
		defer still_map_destroy(&map_)
		requests := serve(&map_.context_, {
			call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
				if resource.kind == .Glyphs {
					r := file_response("test/fixtures/resources/glyphs.pbf")
					r.no_store = true
					return r
				}
				return not_found()
			},
		})
		defer support.arc_release(requests)
		// In temp memory.
		style :: proc(fonts: []string) -> string {
			layers := make([]string, len(fonts), context.temp_allocator)
			for font, i in fonts {
				layers[i] = fmt.tprintf(
					`{{"id": "%s", "type": "symbol", "source": "point",
                        "layout": {{"text-field": "a", "text-font": ["%s"]}}}}`,
					font,
					font,
				)
			}
			return strings.concatenate(
				{
					`{
                "version": 8,
                "glyphs": "test://glyphs/{fontstack}/{range}.pbf",
                "sources": {
                    "point": {"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}}
                },
                "layers": [`,
					strings.join(layers, ", ", context.temp_allocator),
					`]
            }`,
				},
				context.temp_allocator,
			)
		}

		still_map_load_json(&map_, style({"Kept", "Dropped"}))
		image_destroy(still_map_render(&map_))
		testing.expectf(t, requests_count(requests, .Glyphs) == 2, "%v", requests_all(requests))
		requests_clear(requests)
		still_map_load_json(&map_, style({"Kept"}))
		image_destroy(still_map_render(&map_))
		testing.expectf(t, requests_count(requests, .Glyphs) == 0, "%v", requests_all(requests))

		still_map_load_json(&map_, style({"Kept", "Dropped"}))
		image_destroy(still_map_render(&map_))
		urls := requests_urls(requests, .Glyphs)
		testing.expectf(t, len(urls) == 1 && urls[0] == "test://glyphs/Dropped/0-255.pbf", "%v", urls)
	}

	// A style whose glyphs come from another URL draws the labels of the tiles
	// that the map already shows with that URL's glyphs, as a map that began
	// with it does: after a style with another glyphs URL, and after one with
	// none, whose labels the device's fonts drew. The tiles stay: they are
	// asked for once.
	a_new_glyphs_url_draws_the_shown_tiles_labels_with_its_glyphs :: proc(t: ^testing.T, glyphs_before: string) {
		if !testkit.require_metal(t, has_metal_device()) do return
		serve_all :: proc(map_: ^Still_Map) -> ^Requests {
			return serve(&map_.context_, {
				call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
					file: string
					if resource.kind == .Tile {
						file = "test/fixtures/map/offline/0-0-0.vector.pbf"
					} else if resource.kind == .Glyphs && strings.has_prefix(resource.url, "one://") {
						file = "test/fixtures/resources/glyphs.pbf"
					} else if resource.kind == .Glyphs && strings.has_prefix(resource.url, "two://") {
						file = "test/fixtures/map/offline/glyph.pbf"
					} else {
						return not_found()
					}
					response := file_response(file)
					response.no_store = true
					return response
				},
			})
		}
		// In temp memory.
		style :: proc(glyphs: string) -> string {
			return strings.concatenate(
				{
					`{
                "version": 8,
                `,
					glyphs,
					`
                "sources": {"tiles": {"type": "vector", "maxzoom": 0, "tiles": ["tiles://{z}-{x}-{y}"]}},
                "layers": [{"id": "label", "type": "symbol", "source": "tiles", "source-layer": "admin",
                    "layout": {"text-field": "Text", "text-font": ["Font"], "text-size": 48}}]
            }`,
				},
				context.temp_allocator,
			)
		}
		glyphs_after := `"glyphs": "two://glyphs/{fontstack}/{range}.pbf",`

		map_ := still_map_still()
		defer still_map_destroy(&map_)
		requests := serve_all(&map_)
		defer support.arc_release(requests)
		still_map_load_json(&map_, style(glyphs_before))
		before := still_map_render(&map_)
		defer mln_style.bitmap_image_destroy(&before)
		still_map_load_json(&map_, style(glyphs_after))
		after := still_map_render(&map_)
		defer mln_style.bitmap_image_destroy(&after)
		testing.expectf(t, requests_count(requests, .Tile) == 1, "%v", requests_all(requests))
		urls := requests_urls(requests, .Glyphs)
		testing.expectf(t, len(urls) > 0 && urls[len(urls) - 1] == "two://glyphs/Font/0-255.pbf", "%v", urls)

		began_with_it := still_map_still()
		defer still_map_destroy(&began_with_it)
		its_requests := serve_all(&began_with_it)
		defer support.arc_release(its_requests)
		still_map_load_json(&began_with_it, style(glyphs_after))
		expected := still_map_render(&began_with_it)
		defer mln_style.bitmap_image_destroy(&expected)
		testing.expect(t, slice.equal(after.data[:], expected.data[:]), "as a map that began with it")
		testing.expect(t, !slice.equal(after.data[:], before.data[:]), "the fixtures' glyphs differ")
	}

	@(test)
	style_loading__a_new_glyphs_url_draws_the_shown_tiles_labels_with_its_glyphs__case_1_after_another_url :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_new_glyphs_url_draws_the_shown_tiles_labels_with_its_glyphs(
			t,
			`"glyphs": "one://glyphs/{fontstack}/{range}.pbf",`,
		)
	}

	@(test)
	style_loading__a_new_glyphs_url_draws_the_shown_tiles_labels_with_its_glyphs__case_2_after_no_url :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_new_glyphs_url_draws_the_shown_tiles_labels_with_its_glyphs(t, "")
	}

	// A style with another font face shapes the labels of the tiles that the
	// map already shows with it, as a map that began with it does.
	@(test)
	style_loading__a_new_font_face_shapes_the_shown_tiles_labels :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) do return
		options :: proc() -> Still_Options {
			options := still_options_default()
			options.map_ = mln_engine.MAP_OPTIONS_DEFAULT
			options.map_.system_fonts = false
			options.map_.local_ideographs = false
			return options
		}
		serve_all :: proc(map_: ^Still_Map) -> ^Requests {
			return serve(
				&map_.context_,
				{
					call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
						file: string
						if resource.kind == .Tile {
							file = "test/fixtures/map/offline/0-0-0.vector.pbf"
						} else if resource.url == "fonts/khmer.ttf" {
							file = "../crates/core/engine/tests/fixtures/khmer.ttf"
						} else if resource.url == "fonts/serbian.ttf" {
							file = "../crates/core/engine/tests/fixtures/serbian-forms.ttf"
						} else {
							return not_found()
						}
						// Kept out of the cache, so that each load asks here.
						response := file_response(file)
						response.no_store = true
						return response
					},
				},
			)
		}
		// In temp memory.
		style :: proc(font: string) -> string {
			return strings.concatenate(
				{
					`{
                "version": 8,
                "font-faces": {"Font": [{"url": "fonts/`,
					font,
					`.ttf"}]},
                "sources": {"tiles": {"type": "vector", "maxzoom": 0, "tiles": ["tiles://{z}-{x}-{y}"]}},
                "layers": [{"id": "label", "type": "symbol", "source": "tiles", "source-layer": "admin",
                    "layout": {"text-field": "б", "text-font": ["Font"], "text-size": 48}}]
            }`,
				},
				context.temp_allocator,
			)
		}
		drawn :: proc(image: ^mln_style.Premultiplied_Image) -> (count: int) {
			for i := 3; i < len(image.data); i += 4 {
				count += int(image.data[i] > 200)
			}
			return count
		}

		map_ := still_map_make(options())
		defer still_map_destroy(&map_)
		requests := serve_all(&map_)
		defer support.arc_release(requests)
		still_map_load_json(&map_, style("khmer"))
		without := still_map_render(&map_)
		defer mln_style.bitmap_image_destroy(&without)
		testing.expectf(t, drawn(&without) == 0, "the Khmer font has no 'б': %d", drawn(&without))
		still_map_load_json(&map_, style("serbian"))
		after := still_map_render(&map_)
		defer mln_style.bitmap_image_destroy(&after)
		testing.expectf(t, requests_count(requests, .Tile) == 1, "%v", requests_all(requests))

		began_with_it := still_map_make(options())
		defer still_map_destroy(&began_with_it)
		its_requests := serve_all(&began_with_it)
		defer support.arc_release(its_requests)
		still_map_load_json(&began_with_it, style("serbian"))
		expected := still_map_render(&began_with_it)
		defer mln_style.bitmap_image_destroy(&expected)
		testing.expect(t, drawn(&expected) > 0, "the Serbian font draws 'б'")
		testing.expect(t, slice.equal(after.data[:], expected.data[:]), "as a map that began with it")

		// The same style again has the same faces: its tiles stay as they are,
		// and ask for nothing.
		requests_clear(requests)
		still_map_load_json(&map_, style("serbian"))
		again := still_map_render(&map_)
		defer mln_style.bitmap_image_destroy(&again)
		testing.expect(t, slice.equal(again.data[:], expected.data[:]), "the same style again")
		testing.expectf(t, requests_len(requests) == 0, "%v", requests_all(requests))
	}

	// A map that is destroyed cancels its revalidation, which
	// `live_revalidation` passes over for that of a map that is live.
	@(test)
	port__style_loading__the_revalidation_of_a_destroyed_map_is_not_a_live_one :: proc(t: ^testing.T) {
		testkit.begin(t)
		dir := new_dir()
		defer testkit.temp_dir_destroy(&dir)
		context_, revalidations := expired_style_context(&dir)
		defer mln_engine.context_destroy(&context_)
		defer support.receiver_destroy(&revalidations)
		sender, received := support.channel_make(
			mln_rs.Resource_Request,
			proc(request: ^mln_rs.Resource_Request) {mln_engine.resource_request_destroy(request)},
		)
		defer support.sender_destroy(&sender)
		defer support.receiver_destroy(&received)

		destroyed, its_woken := create_and_load_url(&context_, STYLE_URL)
		cancelled := live_revalidation(revalidations)
		mln_engine.map_destroy(&destroyed)
		support.arc_release(its_woken)
		testing.expect(t, mln_engine.resource_request_is_cancelled(&cancelled))
		support.sender_send(sender, cancelled)

		map_, woken := create_and_load_url(&context_, STYLE_URL)
		defer support.arc_release(woken)
		defer mln_engine.map_destroy(&map_)
		support.sender_send(sender, live_revalidation(revalidations))
		live := live_revalidation(received)
		defer mln_engine.resource_request_destroy(&live)
		testing.expect(t, !mln_engine.resource_request_is_cancelled(&live))
	}
}
