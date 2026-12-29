#+test
#+private file
package mln_examples_common

@(require) import "core:fmt" // feature: metal, vulkan, d3d12
@(require) import "core:slice" // feature: metal, vulkan, d3d12
import "core:strings"
import "core:testing"
@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_mtl "mln:backends/metal" // feature: metal
import mln_engine "mln:engine"
@(require) import mln_gfx "mln:gfx" // feature: metal, vulkan, d3d12
import mln_style "mln:style"
import "mln:support/testkit"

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
fetch_effects :: proc(effects: []Lab_Effect) -> []Fetch {
	fetches := make([dynamic]Fetch, context.temp_allocator)
	for effect in effects {
		if fetch, ok := effect.(Lab_Effect_Fetch_Json); ok {
			append(&fetches, Fetch{fetch.request_id, strings.clone(fetch.url, context.temp_allocator)})
		}
	}
	return fetches[:]
}

// Takes ownership of `effects`; returns temp memory.
take_fetch_effects :: proc(effects: [dynamic]Lab_Effect) -> []Fetch {
	effects := effects
	defer lab_effects_destroy(&effects)
	return fetch_effects(effects[:])
}

// Takes ownership of `effects`.
destroy_effects :: proc(effects: [dynamic]Lab_Effect) {
	effects := effects
	lab_effects_destroy(&effects)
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
lab__probes__forecast__tests__forecast_publishes_dynamic_frames_without_editing_the_style :: proc(t: ^testing.T) {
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

	lab := lab_make()
	defer lab_destroy(&lab)
	fetches := take_fetch_effects(lab_select_probe(&lab, "forecast", &map_))
	cities_req := find_cities_request(t, fetches)
	testing.expect_value(t, len(fetches), 1)
	destroy_effects(lab_on_style_loaded(&lab, &map_))
	testing.expect(t, lab_needs_tick(&lab))

	// Deliver cities -> triggers Open-Meteo request ordered by population.
	after_cities := take_fetch_effects(lab_on_fetch_result(&lab, cities_req, SAMPLE_CITIES, nil, &map_))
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
	destroy_effects(lab_on_fetch_result(&lab, forecast_req, body, nil, &map_))
	testing.expect(t, lab_needs_tick(&lab))
	first := latest(t, &reader)
	defer mln_engine.update_destroy(&first)
	testing.expect_value(t, len(first.parameters.image_frames.image_frames), len(ICONS) + 1)

	destroy_effects(lab_tick(&lab, 100.0, &map_))
	moved := latest(t, &reader)
	defer mln_engine.update_destroy(&moved)
	testing.expect(t, first.parameters.style == moved.parameters.style)
	testing.expect(t, first.generation != moved.generation)

	destroy_effects(lab_set_control(&lab, "hour", 1.0, &map_))
	next_hour := latest(t, &reader)
	defer mln_engine.update_destroy(&next_hour)
	testing.expect(t, moved.parameters.style != next_hour.parameters.style)
	testing.expect_value(t, len(next_hour.parameters.image_frames.image_frames), len(ICONS) + 1)
}

when HAS_METAL || HAS_VULKAN || HAS_D3D12 {
	@(test)
	lab__probes__forecast__tests__a_gpu_map_draws_the_icons_and_pattern_from_one_shared_texture :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		when HAS_METAL {
			device, device_err := mln_mtl.device_make(nil)
			// Only a machine without a GPU skips the backend.
			has_device := device_err == nil || device_err.message != "No Metal device"
			if testkit.require_metal(t, has_device) {
				if device_err != nil {
					testing.fail_now(t, "expected a Metal device")
				}
				expect_one_animated_texture(t, "metal", device)
			}
		}
		when HAS_VULKAN {
			if vulkan_device, has_vulkan := vulkan_test_device(t); has_vulkan {
				expect_one_animated_texture(t, "vulkan", vulkan_device)
				expect_no_validation_messages(t)
			}
		}
		when HAS_D3D12 {
			d3d12_device, d3d12_err := mln_d3d12.device_make(nil)
			if testing.expectf(t, d3d12_err == nil, "a D3D12 device: %s", d3d12_err.message) {
				expect_one_animated_texture(t, "d3d12", d3d12_device)
			}
		}
	}

	// Draws the forecast on a map of `device`, which it takes, and expects its icons and
	// its pattern to be the cells of one texture, whose pattern moves with time.
	expect_one_animated_texture :: proc(t: ^testing.T, backend: string, device: mln_engine.Target_Device) {
		size := mln_style.Size{256, 256}
		context_options: mln_engine.Context_Options
		context_, context_err := mln_engine.context_with_registry(&context_options, registry())
		defer mln_engine.context_destroy(&context_)
		expect_success(t, context_err)
		options := mln_engine.MAP_OPTIONS_DEFAULT
		options.map_mode = .Static
		options.size = size
		map_, map_err := mln_engine.context_create_map(&context_, options)
		defer mln_engine.map_destroy(&map_)
		expect_success(t, map_err)
		expect_success(
			t,
			mln_engine.map_set_target(&map_, mln_engine.Map_Target_Offscreen{size = size, device = device}),
		)
		set_style_json(
			t,
			&map_,
			`{
                    "version": 8,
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
                            "paint": { "fill-color": "#17222f", "fill-pattern": "forecast-water-pattern" }
                        }
                    ]
                }`,
		)
		lab := lab_make()
		defer lab_destroy(&lab)
		fetches := take_fetch_effects(lab_select_probe(&lab, "forecast", &map_))
		cities_req := find_cities_request(t, fetches)
		destroy_effects(lab_on_style_loaded(&lab, &map_))
		after_cities := take_fetch_effects(lab_on_fetch_result(&lab, cities_req, SAMPLE_CITIES, nil, &map_))
		if len(after_cities) == 0 {
			testing.fail_now(t, "no request for the forecast")
		}
		forecast_req := after_cities[0].request_id
		body := `[{"hourly":{"time":[1797408000],"temperature_2m":[5.4],"weather_code":[63],"is_day":[1]}}]`
		destroy_effects(lab_on_fetch_result(&lab, forecast_req, body, nil, &map_))
		camera: mln_engine.Camera_Update
		if center, center_err := mln_style.lat_lng_make(35.69, 139.75); center_err == nil {
			camera.camera.center = center
		}
		camera.camera.zoom = 3.4
		mln_engine.map_update_camera(&map_, &camera)

		first, first_err := mln_engine.map_render_still(&map_)
		defer mln_style.bitmap_image_destroy(&first)
		expect_success(t, first_err)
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
		frames := update.parameters.image_frames.image_frames
		testing.expectf(
			t,
			len(frames) == len(ICONS) + 1,
			"%s: expected %d frames, got %d",
			backend,
			len(ICONS) + 1,
			len(frames),
		)
		// The texture of each frame, nil for one of pixels.
		sources := make([dynamic]^mln_gfx.Gpu_Image, context.temp_allocator)
		for _, frame in frames {
			switch &f in frame.image_frame {
			case mln_engine.Image_Frame_Texture:
				append(&sources, f.source)
			case mln_style.Premultiplied_Image:
				append(&sources, nil)
			}
		}
		if len(sources) == 0 || sources[0] == nil {
			testing.fail_now(t, fmt.tprintf("%s: expected GPU texture frame", backend))
		}
		head := sources[0]
		shared := true
		for source in sources[1:] {
			if source == nil || source != head {
				shared = false
				break
			}
		}
		testing.expectf(t, shared, "%s: frames must share texture", backend)

		destroy_effects(lab_tick(&lab, 400.0, &map_))
		second, second_err := mln_engine.map_render_still(&map_)
		defer mln_style.bitmap_image_destroy(&second)
		expect_success(t, second_err)
		top_strip := 256 * 32 * 4
		testing.expectf(
			t,
			!slice.equal(first.data[:top_strip], second.data[:top_strip]),
			"%s: water fill-pattern did not animate (corner=%v)",
			backend,
			corner_first,
		)
		testing.expectf(t, !slice.equal(first.data[:], second.data[:]), "%s: animation did not change frame", backend)
	}
}

@(test)
lab__probes__forecast__tests__a_failed_forecast_says_so :: proc(t: ^testing.T) {
	testkit.begin(t)
	context_options: mln_engine.Context_Options
	context_, context_err := mln_engine.context_with_registry(&context_options, registry())
	defer mln_engine.context_destroy(&context_)
	expect_success(t, context_err)
	map_, map_err := mln_engine.context_create_map(&context_, mln_engine.MAP_OPTIONS_DEFAULT)
	defer mln_engine.map_destroy(&map_)
	expect_success(t, map_err)
	lab := lab_make()
	defer lab_destroy(&lab)
	fetches := take_fetch_effects(lab_select_probe(&lab, "forecast", &map_))
	cities_req := find_cities_request(t, fetches)
	destroy_effects(lab_on_fetch_result(&lab, cities_req, "", "offline", &map_))
	snapshot := lab_snapshot(&lab, context.temp_allocator)
	active, is_active := snapshot.active.?
	if !is_active {
		testing.fail_now(t, "no showcase is active")
	}
	testing.expect_value(t, len(active.controls), 1)
	testing.expect(t, !lab_needs_tick(&lab))
}
