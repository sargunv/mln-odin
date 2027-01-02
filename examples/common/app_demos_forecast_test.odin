#+test
#+private file
package mln_examples_common

import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

SAMPLE_CITIES :: `{
        "type": "FeatureCollection",
        "features": [
            {"type":"Feature","geometry":{"type":"Point","coordinates":[-73.981,40.752]},"properties":{"name":"New York","pop_max":19000000}},
            {"type":"Feature","geometry":{"type":"Point","coordinates":[139.749,35.687]},"properties":{"name":"Tokyo","pop_max":37000000}}
        ]
    }`

// A fetch's request ID and its URL.
Fetch :: struct {
	request_id: u64,
	url:        string,
}

// Returns temp memory.
fetch_requests :: proc(effects: []Host_Request) -> []Fetch {
	fetches := make([dynamic]Fetch, context.temp_allocator)
	for effect in effects {
		if fetch, ok := effect.(Host_Request_Fetch_Json); ok {
			append(&fetches, Fetch{fetch.request_id, strings.clone(fetch.url, context.temp_allocator)})
		}
	}
	return fetches[:]
}

// Takes ownership of `effects`; returns temp memory.
take_fetch_requests :: proc(effects: [dynamic]Host_Request) -> []Fetch {
	effects := effects
	defer host_requests_destroy(&effects)
	return fetch_requests(effects[:])
}

// The ID of the request for the cities.
find_cities_request :: proc(t: ^testing.T, fetches: []Fetch, loc := #caller_location) -> u64 {
	for fetch in fetches {
		if fetch.url == CITIES_URL {
			return fetch.request_id
		}
	}
	testing.fail_now(t, "no request for the cities", loc = loc)
}

// An error of an engine call ends the test.
expect_success :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc = loc)
	}
}

set_style_json :: proc(t: ^testing.T, map_: ^mln_engine.Map, json_: string, loc := #caller_location) {
	if err := mln_engine.map_set_style_json(map_, json_); err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_style.style_load_error_format(&b, err)
		testing.fail_now(t, strings.to_string(b), loc = loc)
	}
}

// Free it with `mln_engine.update_destroy`.
latest :: proc(t: ^testing.T, reader: ^mln_engine.Update_Reader, loc := #caller_location) -> mln_engine.Update {
	update, ok := mln_engine.update_reader_latest(reader)
	if !ok {
		testing.fail_now(t, "the map published no update", loc = loc)
	}
	return update
}

@(test)
app__demos__forecast__tests__forecast_uses_sprite_collection_and_ticks_only_during_hour_playback :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	context_options: mln_engine.Context_Options
	context_, context_err := mln_engine.context_with_registry(&context_options, registry())
	defer mln_engine.context_destroy(&context_)
	expect_success(t, context_err)
	map_, map_err := mln_engine.context_create_map(&context_, mln_engine.MAP_OPTIONS_DEFAULT)
	defer mln_engine.map_destroy(&map_)
	expect_success(t, map_err)
	set_style_json(t, &map_, `{"version":8,"sources":{},"layers":[]}`)
	reader := mln_engine.map_update_reader(&map_)
	defer mln_engine.update_reader_destroy(&reader)

	app := app_make()
	defer app_destroy(&app)
	fetches := take_fetch_requests(app_select_demo(&app, "forecast", &map_))
	cities_req := find_cities_request(t, fetches)
	testing.expect_value(t, len(fetches), 1)
	drop_requests(app_on_style_loaded(&app, &map_))
	testing.expect(t, !app_needs_tick(&app), "the sprites move without the host's ticks")

	// Deliver cities -> triggers Open-Meteo request ordered by population.
	after_cities := take_fetch_requests(app_on_fetch_result(&app, cities_req, SAMPLE_CITIES, nil, &map_))
	if len(after_cities) == 0 {
		testing.fail_now(t, "no request for the forecast")
	}
	forecast_req, forecast_url := after_cities[0].request_id, after_cities[0].url
	testing.expect(
		t,
		strings.has_prefix(
			forecast_url,
			"https://api.open-meteo.com/v1/forecast?latitude=35.69,40.75&longitude=139.75,-73.98",
		),
	)

	body := `[
            {"hourly":{"time":[1797408000,1797411600],"temperature_2m":[5.4,6.6],"weather_code":[0,63],"is_day":[1,1]}},
            {"hourly":{"time":[1797408000,1797411600],"temperature_2m":[-2.0,null],"weather_code":[73,73],"is_day":[0,0]}}
        ]`
	drop_requests(app_on_fetch_result(&app, forecast_req, body, nil, &map_))
	testing.expect(t, !app_needs_tick(&app))
	first := latest(t, &reader)
	defer mln_engine.update_destroy(&first)
	testing.expect_value(t, len(first.parameters.image_frames.image_frames), 0)
	icon_property, icon_err := mln_style.style_layer_property_json(
		&map_.style.style,
		"app-forecast",
		"icon-image",
		context.temp_allocator,
	)
	testing.expect(t, icon_err == nil)
	icon_image := icon_property.? or_else ""
	testing.expectf(t, strings.contains(icon_image, "forecast:clear-day"), "no sprite's ID: %s", icon_image)

	// Playback ticks the selected forecast hour; pausing stops ticking.
	app_set_control(&app, "play", Control_Value_Trigger{}, &map_)
	testing.expect(t, app_needs_tick(&app))
	drop_requests(app_tick(&app, HOUR_SECONDS * 1000.0, &map_))
	advanced := latest(t, &reader)
	defer mln_engine.update_destroy(&advanced)
	testing.expect(t, first.parameters.style != advanced.parameters.style)
	app_set_control(&app, "play", Control_Value_Trigger{}, &map_)
	testing.expect(t, !app_needs_tick(&app))

	app_set_control(&app, "hour", 0.0, &map_)
	rewound := latest(t, &reader)
	defer mln_engine.update_destroy(&rewound)
	testing.expect(t, advanced.parameters.style != rewound.parameters.style)
	testing.expect_value(t, len(rewound.parameters.image_frames.image_frames), 0)
}

when mln_engine.HAS_ANY_BACKEND {
	@(test)
	app__demos__forecast__tests__a_gpu_map_draws_and_animates_forecast_icons_and_ocean_pattern :: proc(t: ^testing.T) {
		testkit.begin(t)
		drawn := 0
		for type in mln_gfx.Type {
			#partial switch type {
			case .Metal:
				mln_engine.HAS_METAL or_continue
			case .Vulkan:
				mln_engine.HAS_VULKAN or_continue
				when mln_engine.HAS_VULKAN {
					collect_validation_messages()
				}
			case .D3_D12:
				mln_engine.HAS_D3D12 or_continue
			case .Open_GL:
				mln_engine.HAS_NATIVE_GL or_continue
			case:
				continue
			}
			name := mln_gfx.type_debug_names[type]
			device, err := mln_engine.target_device_with_backend(type, mln_engine.DEVICE_OPTIONS_DEFAULT)
			if err != nil {
				testing.expectf(t, testkit.device_missing(err.message), "%s: %s", name, err.message)
				continue
			}
			expect_animated_forecast(t, name, device)
			when mln_engine.HAS_VULKAN {
				if type == .Vulkan {
					for message in mln_vulkan.testing_validation_messages() {
						testing.expect(t, false, message)
					}
				}
			}
			drawn += 1
		}
		testkit.require_device(t, drawn > 0)
	}

	when mln_engine.HAS_VULKAN {
		// Collects what the validation layer says from here on.
		collect_validation_messages :: proc() {
			@(static) set_up: sync.Once
			sync.once_do(&set_up, proc() {
				mln_vulkan.testing_collect_validation_messages()
				testkit.vulkan_environment(mln_vulkan.testing_make_instance)
			})
		}
	}

	// Whether the map's waker ran since `render_at` last looked. Crosses threads.
	Signal :: struct {
		using arc: support.Arc,
		mutex:     sync.Mutex,
		cond:      sync.Cond,
		woken:     bool, // guarded by mutex
	}

	// The map's first frame with everything loaded, at `now` of its clock. Free it with
	// `mln_style.bitmap_image_destroy`.
	render_at :: proc(
		t: ^testing.T,
		map_: ^mln_engine.Map,
		now: time.Tick,
		backend: string,
	) -> mln_style.Premultiplied_Image {
		signal := support.arc_create(Signal{})
		defer support.arc_release(signal)
		waker := support.arc_closure_create(support.arc_clone(signal), proc(env: rawptr) {
			wake := (^^Signal)(env)^
			if sync.guard(&wake.mutex) {
				wake.woken = true
			}
			sync.cond_signal(&wake.cond)
		}, proc(env: ^^Signal) {support.arc_release(env^)})
		mln_engine.map_set_waker(map_, waker)
		defer mln_engine.map_set_waker(map_, nil)
		hold_clock(map_, now)
		mln_engine.map_trigger_repaint(map_)
		for {
			mln_engine.map_process_events(map_)
			result, render_err := mln_engine.map_render(map_, .If_Changed)
			mln_engine.frame_result_destroy(&result)
			expect_success(t, render_err)
			rendered, needs_repaint := false, false
			events := mln_engine.map_drain_events(map_)
			for event in events {
				if status, ok := event.(mln_engine.Render_Frame_Status); ok && status.mode == .Full {
					rendered = true
					needs_repaint = status.needs_repaint
				}
			}
			support.destroy_all(events, mln_engine.map_event_destroy)
			delete(events)
			if rendered {
				testing.expectf(t, needs_repaint, "%s: the sprites ask for no other frame", backend)
				break
			}
			if mln_engine.map_has_pending_update(map_) do continue
			sync.guard(&signal.mutex)
			for !signal.woken {
				sync.cond_wait(&signal.cond, &signal.mutex)
			}
			signal.woken = false
		}
		image, err := mln_engine.map_read_pixels(map_)
		expect_success(t, err)
		return image
	}

	hold_clock :: proc(map_: ^mln_engine.Map, now: time.Tick) {
		clock := mln_engine.map_frame_clock(map_)
		defer mln_engine.transform_frame_clock_destroy(&clock)
		mln_engine.transform_frame_clock_hold(&clock, now)
	}

	// Draws the forecast on a map of `device`, which it takes, and expects its icon and
	// its pattern to move with the map's clock.
	expect_animated_forecast :: proc(t: ^testing.T, backend: string, device: mln_engine.Target_Device) {
		size := mln_style.Size{256, 256}
		context_options: mln_engine.Context_Options
		context_, context_err := mln_engine.context_with_registry(&context_options, registry())
		defer mln_engine.context_destroy(&context_)
		expect_success(t, context_err)
		options := mln_engine.MAP_OPTIONS_DEFAULT
		options.map_mode = .Continuous
		options.size = size
		map_, map_err := mln_engine.context_create_map(&context_, options)
		defer mln_engine.map_destroy(&map_)
		expect_success(t, map_err)
		t0 := mln_style.clock_now(nil)
		hold_clock(&map_, t0)
		expect_success(
			t,
			mln_engine.map_set_target(&map_, mln_engine.Map_Target_Offscreen{size = size, device = device}),
		)
		collection := serde_json.to_string(
			forecast_sprite_collection_json(context.temp_allocator),
			context.temp_allocator,
		)
		set_style_json(
			t,
			&map_,
			strings.concatenate(
				{
					`{
                    "version": 8,
                    "sprite": [`,
					collection,
					`],
                    "sources": {
                        "ocean": {
                            "type": "geojson",
                            "data": {
                                "type": "Feature",
                                "geometry": {
                                    "type": "Polygon",
                                    "coordinates": [[[-180, -85], [180, -85], [180, 85], [-180, 85], [-180, -85]]]
                                }
                            }
                        }
                    },
                    "layers": [
                        { "id": "land", "type": "background", "paint": { "background-color": "#ff00ff" } },
                        {
                            "id": "water", "type": "fill", "source": "ocean",
                            "paint": { "fill-color": "#17222f", "fill-pattern": "` +
					WATER_PATTERN_ID +
					`" }
                        }
                    ]
                }`,
				},
				context.temp_allocator,
			),
		)
		app := app_make()
		defer app_destroy(&app)
		fetches := take_fetch_requests(app_select_demo(&app, "forecast", &map_))
		cities_req := find_cities_request(t, fetches)
		drop_requests(app_on_style_loaded(&app, &map_))
		after_cities := take_fetch_requests(app_on_fetch_result(&app, cities_req, SAMPLE_CITIES, nil, &map_))
		if len(after_cities) == 0 {
			testing.fail_now(t, "no request for the forecast")
		}
		forecast_req := after_cities[0].request_id
		body := `[{"hourly":{"time":[1797408000],"temperature_2m":[5.4],"weather_code":[63],"is_day":[1]}}]`
		drop_requests(app_on_fetch_result(&app, forecast_req, body, nil, &map_))
		camera: mln_engine.Camera_Update
		if center, center_err := mln_style.lat_lng_make(35.69, 139.75); center_err == nil {
			camera.camera.center = center
		}
		camera.camera.zoom = 3.4
		mln_engine.map_update_camera(&map_, &camera)

		first := render_at(t, &map_, t0, backend)
		defer mln_style.bitmap_image_destroy(&first)
		corner_first := [4]u8{first.data[0], first.data[1], first.data[2], first.data[3]}
		testing.expectf(
			t,
			corner_first != {255, 0, 255, 255},
			"%s: water fill-pattern did not draw (saw background)",
			backend,
		)
		testing.expectf(
			t,
			corner_first != {23, 34, 47, 255},
			"%s: water drew flat fill-color instead of fill-pattern",
			backend,
		)
		reader := mln_engine.map_update_reader(&map_)
		update := latest(t, &reader)
		mln_engine.update_reader_destroy(&reader)
		defer mln_engine.update_destroy(&update)
		testing.expect_value(t, len(update.parameters.image_frames.image_frames), 0)

		// The center has Tokyo's rain icon: a bright cloud over the dark ocean.
		center_first := center_patch(&first)
		bright := false
		for px in center_first {
			bright ||= px.r > 160 && px.g > 160 && px.b > 160
		}
		testing.expectf(t, bright, "%s: expected bright cloud icon pixels near viewport center", backend)

		second := render_at(t, &map_, time.tick_add(t0, 400 * time.Millisecond), backend)
		defer mln_style.bitmap_image_destroy(&second)
		top_strip := 256 * 32 * 4
		testing.expectf(
			t,
			!slice.equal(first.data[:top_strip], second.data[:top_strip]),
			"%s: water fill-pattern did not animate (corner=%v)",
			backend,
			corner_first,
		)
		testing.expectf(
			t,
			!slice.equal(center_first, center_patch(&second)),
			"%s: weather icon did not animate",
			backend,
		)
	}

	// The 64 by 64 pixels in the middle of an image of 256 by 256. Returns temp memory.
	center_patch :: proc(image: ^mln_style.Premultiplied_Image) -> [][4]u8 {
		pixels := slice.reinterpret([][4]u8, image.data[:])
		patch := make([dynamic][4]u8, 0, 64 * 64, context.temp_allocator)
		for y in 96 ..< 160 {
			append(&patch, ..pixels[y * 256 + 96:][:64])
		}
		return patch[:]
	}
}

@(test)
app__demos__forecast__tests__a_failed_forecast_says_so :: proc(t: ^testing.T) {
	testkit.begin(t)
	context_options: mln_engine.Context_Options
	context_, context_err := mln_engine.context_with_registry(&context_options, registry())
	defer mln_engine.context_destroy(&context_)
	expect_success(t, context_err)
	map_, map_err := mln_engine.context_create_map(&context_, mln_engine.MAP_OPTIONS_DEFAULT)
	defer mln_engine.map_destroy(&map_)
	expect_success(t, map_err)
	app := app_make()
	defer app_destroy(&app)
	fetches := take_fetch_requests(app_select_demo(&app, "forecast", &map_))
	cities_req := find_cities_request(t, fetches)
	drop_requests(app_on_fetch_result(&app, cities_req, "", "offline", &map_))
	snapshot := app_snapshot(&app, context.temp_allocator)
	active, is_active := snapshot.active.?
	if !is_active {
		testing.fail_now(t, "no showcase is active")
	}
	testing.expect_value(t, len(active.controls), 1)
	testing.expect(t, !app_needs_tick(&app))
}
