package mln_tools_bench

// A map shown from nothing: the map, its renderer and its workers start,
// the style loads, and the tiles, glyphs and sprite it needs load, until
// the first frame with nothing missing: from the fixtures, or from a
// server over a simulated network (support_network.odin).

// feature: bench
@(require) import "base:runtime"

// feature: bench
@(require) import "core:fmt"
// feature: bench
@(require) import "core:strings"

import mln_engine "mln:engine"
// feature: bench
@(require) import mln_rs "mln:facade"
// feature: bench
@(require) import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"
import serde_json "mln:third_party/serde_json"
import mln_bench_workload "mln:tools/bench/workload"

@(private, rodata)
load_scenarios := [?]Scenario {
	{
		name = "macro/load/street",
		kind = .Macro,
		question = "What does showing a city's streets from nothing take, until the first complete frame?",
		run = street,
	},
	{
		name = "macro/load/globe",
		kind = .Macro,
		question = "What does showing the whole world on the globe from nothing take, until the first complete frame?",
		run = globe,
	},
	{
		name = "macro/load/geojson-identity",
		kind = .Macro,
		question = "What does showing a GeoJSON source of the world's countries in a registered projection from nothing take, until the first complete frame?",
		run = geojson_identity,
	},
	{
		name = "macro/load/cjk",
		kind = .Macro,
		question = "What does showing a city labelled in Japanese script from nothing take, until the first complete frame?",
		run = cjk,
	},
	{
		name = "macro/load/cjk-font-faces",
		kind = .Macro,
		question = "What does showing a city labelled in Japanese script with style font-faces from nothing take, until the first complete frame?",
		run = cjk_font_faces,
	},
	{
		name = "macro/load/street-4g",
		kind = .Macro,
		question = "How long does a city's streets take to show complete from nothing over a mobile link, and how much of the view is blank meanwhile?",
		run = street_4g,
	},
	{
		name = "macro/load/street-z16-4g",
		kind = .Macro,
		question = "How long does a city's streets take to show complete from nothing over a mobile link, closer in than its tileset's last zoom?",
		run = street_z16_4g,
	},
	{
		name = "macro/load/street-pmtiles-4g",
		kind = .Macro,
		question = "How long does a city's streets take to show complete from nothing over a mobile link, read from a PMTiles archive by byte ranges?",
		run = street_pmtiles_4g,
	},
	{
		name = "macro/load/street-slow",
		kind = .Macro,
		question = "How long does a city's streets take to show complete from nothing over a slow link, and how much of the view is blank meanwhile?",
		run = street_slow,
	},
	{
		name = "macro/load/street-warm",
		kind = .Macro,
		question = "What does a disk cache that holds a city's streets save a map that shows them again over a mobile link?",
		run = street_warm,
	},
	{
		name = "macro/load/street-expired",
		kind = .Macro,
		question = "What does revalidating a disk cache of a city's streets that has expired cost a map that shows them again over a mobile link?",
		run = street_expired,
	},
	{
		name = "macro/load/runtime",
		kind = .Macro,
		question = "What does showing a city's streets take through the runtime, from its start until a still image?",
		run = runtime_,
	},
}

// The question: what does showing central San Francisco at street level
// (zoom 14) from nothing take? One measured unit is one load: from making
// the map until the first complete frame.
@(private = "file")
street :: proc(bench: ^Bench) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	style := macro_value(mln_bench_workload.snapshot_style(&fixtures, .Street))
	defer delete(style)
	camera := street_center(&fixtures, 14.0)
	load(bench, &fixtures, style, &camera)
}

// The question: what does showing the whole world on the globe (zoom 1.5,
// tiles of zooms 0 and 1) from nothing take? One measured unit is one load.
@(private = "file")
globe :: proc(bench: ^Bench) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	style := macro_value(mln_bench_workload.snapshot_globe_style(&fixtures))
	defer delete(style)
	camera := mln_engine.Camera_Options {
		center = macro_lat_lng(30.0, 10.0, "a center"),
		zoom   = 1.5,
	}
	load(bench, &fixtures, style, &camera)
}

// The question: what does showing Natural Earth's 258 countries from a
// GeoJSON source in a registered projection, the identity, take from
// nothing? The source reads and parses their 13 MB of GeoJSON, projects
// its 548,471 positions into the identity's world square, and cuts the
// tiles in view, which the map fills and outlines. At zoom 1 the view is
// as wide as the square. One measured unit is one load.
@(private = "file")
geojson_identity :: proc(bench: ^Bench) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	style := mln_bench_workload.snapshot_countries_identity_style(&fixtures)
	defer delete(style)
	camera := mln_engine.Camera_Options {
		center = mln_style.Lat_Lng{},
		zoom   = 1.0,
	}
	load(bench, &fixtures, style, &camera)
}

// The question: what does showing central Tokyo (zoom 14), whose labels
// are in Japanese script, from nothing take: its many glyph ranges to load
// and its shaping included? One measured unit is one load.
@(private = "file")
cjk :: proc(bench: ^Bench) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	style := macro_value(mln_bench_workload.snapshot_style(&fixtures, .Cjk))
	defer delete(style)
	camera := mln_engine.Camera_Options {
		center = mln_bench_workload.snapshot_area_center(&fixtures, .Cjk),
		zoom   = 14.0,
	}
	load(bench, &fixtures, style, &camera)
}

// `cjk` with style `font-faces` mapping Japanese Unicode ranges to
// `NotoSansJP-Regular.otf` across Liberty's font stacks, exercising font-face
// decoding, HarfRust shaping, SDF generation, and `Glyph_Store` caching
// alongside Latin PBF glyph ranges.
@(private = "file")
cjk_font_faces :: proc(bench: ^Bench) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	style := macro_value(mln_bench_workload.snapshot_style_value(&fixtures, .Cjk))
	defer serde_json.value_destroy(&style)
	face := serde_json.json_array(
		serde_json.json_object(
			{"url", "asset://fonts/NotoSansJP-Regular.otf"},
			{"unicode-range", serde_json.json_array("U+3000-30FF", "U+4E00-9FFF", "U+FF00-FFEF")},
		),
	)
	defer serde_json.value_destroy(&face)
	micro_set(
		&style,
		"font-faces",
		serde_json.json_object(
			{"Noto Sans Regular", serde_json.value_clone(face)},
			{"Noto Sans Bold", serde_json.value_clone(face)},
			{"Noto Sans Italic", serde_json.value_clone(face)},
		),
	)
	camera := mln_engine.Camera_Options {
		center = mln_bench_workload.snapshot_area_center(&fixtures, .Cjk),
		zoom   = 14.0,
	}
	json_ := serde_json.to_string(style)
	defer delete(json_)
	load(bench, &fixtures, json_, &camera)
}

// Measures a map's start, over the fixtures, at `camera`, with `style`,
// until its first complete frame: the runtime, the map, its render session
// and its target are made inside. The GPU device is made before, and left
// out.
@(private = "file")
load :: proc(bench: ^Bench, fixtures: ^Fixtures, style: string, camera: ^mln_engine.Camera_Options) {
	when ODIN_TEST || mln_engine.FEATURE_BENCH {
		Env :: struct {
			fixtures: ^Fixtures, // Borrowed: valid for the measured part, as `camera` and `style`.
			frontend: Frontend, // Owned.
			camera:   ^mln_engine.Camera_Options,
			style:    string,
		}
		Result :: struct {
			map_:   Headless_Map, // Owned.
			frames: u64,
		}
		env := Env {
			fixtures = fixtures,
			frontend = frontend_make(mln_bench_workload.VIEW),
			camera   = camera,
			style    = style,
		}
		macro_record_gpu(bench, &env.frontend)
		result := bench_measure(
			bench,
			proc(env: ^Env) -> (result: Result) {
				// What making the map leaves in temp memory.
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				file_source := fixtures_file_source(env.fixtures, &env.frontend.pool)
				result.map_ = headless_map_make(env.frontend, .Continuous, file_source)
				env.frontend = {} // Moved.
				headless_map_jump(&result.map_, env.camera)
				headless_map_load_style_json(&result.map_, env.style)
				result.frames = headless_map_load(&result.map_)
				return
			},
			&env,
		)
		map_ := &result.map_
		defer headless_map_destroy(map_)
		bench_count(bench, "frames", result.frames)
		bench_bytes(bench, "gpu_buffers", headless_map_gpu_buffer_bytes(map_))
		bench_count(bench, "gpu_objects", headless_map_gpu_objects_created(map_))
		// The first complete frame shows its symbols faded out: the image shows
		// them once they have faded in.
		if path, ok := bench.image.?; ok {
			headless_map_settle(map_)
			headless_map_save_image(map_, path)
		}
	}
}

// What a map's disk cache holds when it starts.
@(private = "file")
Cached :: enum {
	// Nothing: the map has no cache.
	Nothing,
	// What an earlier visit stored, still fresh: nothing goes to the
	// network.
	Fresh,
	// What an earlier visit stored, expired since: the map shows it at
	// once and revalidates it, which the server answers with 304s.
	Expired,
}

// The question: how long does central San Francisco at street level
// (zoom 14) take to show complete from nothing over a 4G link, its style,
// sprite, glyphs and tiles coming from a server?
@(private = "file")
street_4g :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		load_online(bench, MOBILE_4G, .Nothing)
	}
}

// The question of `macro/load/street-4g` at zoom 16, past the tileset's
// last zoom, 14: each tile the view shows is cut from one there, which
// the tiles cut from it all need at once.
@(private = "file")
street_z16_4g :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		load_online_from(bench, 16.0, MOBILE_4G, .Nothing, .Tiles)
	}
}

// The question of `macro/load/street-4g`, the tiles read from a PMTiles
// archive on the server: the map reads its header and directories before
// each tile's range, through the disk cache's place in the loader.
@(private = "file")
street_pmtiles_4g :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		load_online_from(bench, 14.0, MOBILE_4G, .Nothing, .Archive)
	}
}

// The question of `macro/load/street-4g` over a slow link.
@(private = "file")
street_slow :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		load_online(bench, SLOW, .Nothing)
	}
}

// The question: what does a disk cache save? `macro/load/street-4g` with
// a cache that an earlier visit to the view filled, still fresh.
@(private = "file")
street_warm :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		load_online(bench, MOBILE_4G, .Fresh)
	}
}

// The question: what does revalidating a cache that has expired cost?
// `macro/load/street-warm` with the cache's entries expired: the map
// shows them while it revalidates each over the 4G link.
@(private = "file")
street_expired :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		load_online(bench, MOBILE_4G, .Expired)
	}
}

// How many frames a load over the network may take: 60 seconds.
@(private = "file")
ONLINE_FRAME_LIMIT :: u64(3_600)

when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
	// Measures a map's start over the simulated network on `profile`, at San
	// Francisco's streets (zoom 14), with what `cached` says in its disk
	// cache, each frame a part, until the first complete frame and then until
	// no transfer is in flight, such as a revalidation of what the cache
	// showed. The GPU device and its target, and filling the cache, are left
	// out.
	@(private = "file")
	load_online :: proc(bench: ^Bench, profile: Profile, cached: Cached) {
		load_online_from(bench, 14.0, profile, cached, .Tiles)
	}

	// `load_online` at `zoom`, the server serving the tiles as `serve` says.
	@(private = "file")
	load_online_from :: proc(bench: ^Bench, zoom: f64, profile: Profile, cached: Cached, serve: Serve) {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		camera := street_center(&fixtures, zoom)
		style := macro_value(mln_bench_workload.snapshot_style(&fixtures, .Street))
		server := server_create(&fixtures, style, serve)
		delete(style)
		cache: ^Disk_Cache
		if cached != .Nothing {
			// An earlier visit's, over a link that takes no time, on a map of
			// its own.
			cache = disk_cache_create()
			server_set_expired(server, cached == .Expired)
			network := network_make(support.arc_clone(server), LOCAL)
			earlier := online_map_make(
				frontend_make(mln_bench_workload.VIEW),
				network,
				support.arc_clone(cache),
				&camera,
			)
			online_map_settle(&earlier)
			online_map_destroy(&earlier)
			server_set_expired(server, false)
		}

		frontend := frontend_make(mln_bench_workload.VIEW)
		macro_record_gpu(bench, &frontend)
		network := network_make(server, profile)
		online := online_map_make(frontend, network, cache, &camera)
		defer online_map_destroy(&online)
		for {
			online_map_frame(&online, bench)
			if sight_is_complete(&online.sight) && network_is_idle(&online.network) {
				break
			}
			fmt.ensuref(
				online.map_.frames < ONLINE_FRAME_LIMIT,
				"the load isn't done after %d frames",
				ONLINE_FRAME_LIMIT,
			)
		}
		bench_per_part(bench, "frame")
		sight_declare(&online.sight, bench, true, true)
		counts := network_counts(&online.network)
		counts_declare(&counts, bench, {})
		if path, ok := bench.image.?; ok {
			online_map_settle(&online)
			headless_map_save_image(&online.map_, path)
		}
	}
}

// The question: what does showing central San Francisco at street level
// (zoom 14) take through `mln_engine.Context` and its worker pool, as an
// application drives it? One measured unit is one load: the context and its
// background workers start, a static map is made on it, its style and camera
// are set, an offscreen target attaches to it, and the map renders a still
// image once it has loaded everything. The GPU device is made before, and
// left out.
//
// The other load scenarios drive the map and its background work on the
// scenario's thread, a step at a time, so they do the same work every run.
// Here the context's workers run on threads of their own, so how their work
// interleaves, and with it the counts, varies a little from run to run. A
// static map renders one frame, once nothing is missing, so the frames drawn
// don't vary.
@(private = "file")
runtime_ :: proc(bench: ^Bench) {
	when ODIN_TEST || mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		// What the measured closure takes over, and drops as it ends.
		Env :: struct {
			style:       string, // Owned.
			camera:      mln_engine.Camera_Options,
			options:     mln_rs.Context_Options, // Owned.
			map_options: mln_rs.Map_Options, // Owned.
			target:      mln_rs.Map_Target, // Owned.
		}
		Result :: struct {
			context_: mln_rs.Context, // Owned.
			map_:     mln_rs.Map, // Owned.
			image:    mln_style.Premultiplied_Image, // Owned.
		}
		env: Env
		env.style = macro_value(mln_bench_workload.snapshot_style(&fixtures, .Street))
		env.camera = street_center(&fixtures, 14.0)
		device: mln_engine.Target_Device
		{
			frontend := frontend_make({1, 1})
			defer frontend_destroy(&frontend)
			macro_record_gpu(bench, &frontend)
			device = frontend_device(&frontend)
		}
		env.options.asset_path = strings.clone(fixtures.dir)
		env.map_options = mln_engine.MAP_OPTIONS_DEFAULT
		env.map_options.size = mln_bench_workload.VIEW
		env.map_options.scale_factor = 1.0
		env.map_options.map_mode = .Static
		// The fonts of the machine would make the work differ between
		// machines: the snapshot's glyphs have every label's.
		env.map_options.system_fonts = false
		env.target = mln_engine.Map_Target_Offscreen {
			size   = mln_bench_workload.VIEW,
			device = device,
		}
		result := bench_measure(
			bench,
			proc(env: ^Env) -> (result: Result) {
				// What the calls below leave in temp memory.
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				defer {
					delete(env.style)
					mln_engine.context_options_destroy(&env.options)
					env^ = {}
				}
				err: mln_style.Error
				result.context_, err = mln_rs.context_(&env.options)
				micro_expect(err, "a context")
				result.map_, err = mln_engine.context_create_map(&result.context_, env.map_options)
				micro_expect(err, "a map")
				update := mln_engine.Camera_Update {
					camera = env.camera,
				}
				mln_engine.map_update_camera(&result.map_, &update)
				if style_err := mln_engine.map_set_style_json(&result.map_, env.style); style_err != nil {
					fmt.panicf("the style: %s", mln_style.style_load_error_message(style_err))
				}
				micro_expect(mln_engine.map_set_target(&result.map_, env.target), "an offscreen target")
				result.image, err = mln_engine.map_render_still(&result.map_)
				micro_expect(err, "the still image")
				return
			},
			&env,
		)
		defer mln_style.bitmap_image_destroy(&result.image)
		if path, ok := bench.image.?; ok {
			save_png(&result.image, path)
		}
		// Drop the map before the context so the renderer shuts down before the pool.
		mln_engine.map_destroy(&result.map_)
		mln_engine.context_destroy(&result.context_)
	}
}
