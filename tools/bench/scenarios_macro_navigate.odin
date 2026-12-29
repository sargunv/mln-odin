package mln_tools_bench

// Camera flights across zooms, as when a user flies to a place and looks
// around it, with the tiles they need arriving over a network while they
// fly (support_network.odin).

// feature: bench
@(require) import "base:runtime"

import mln_engine "mln:engine"
// feature: bench
@(require) import "mln:support"
import mln_bench_workload "mln:tools/bench/workload"

@(private, rodata)
navigate_scenarios := [?]Scenario {
	{
		name = "macro/navigate/street",
		kind = .Macro,
		question = "What does a flight into a city's streets and back out cost, with tiles arriving while it flies?",
		run = street,
	},
	{
		name = "macro/navigate/fly",
		kind = .Macro,
		question = "What does a flight from one city's streets, out over an ocean and into another city's streets, cost, with tiles arriving while it flies?",
		run = fly,
	},
	{
		name = "macro/navigate/zoom",
		kind = .Macro,
		question = "What does zooming from a city's streets out to the world and back in cost, with tiles arriving while it zooms?",
		run = zoom,
	},
	{
		name = "macro/navigate/fly-4g",
		kind = .Macro,
		question = "How much of the view does a flight from one city to another leave blank over a mobile link, and how many bytes go to tiles it passes over?",
		run = fly_4g,
	},
	{
		name = "macro/navigate/street-flaky",
		kind = .Macro,
		question = "How soon does the view of a city's streets come back complete after the network drops out during a flight?",
		run = street_flaky,
	},
	{
		name = "macro/navigate/street-pmtiles-flaky",
		kind = .Macro,
		question = "How soon does the view of a city's streets, read from a PMTiles archive by byte ranges, come back complete after the network drops out during a flight?",
		run = street_pmtiles_flaky,
	},
	{
		name = "macro/navigate/zoom-slow",
		kind = .Macro,
		question = "Does zooming out to the world and back in over a slow link fetch again the street tiles the map just let go of?",
		run = zoom_slow,
	},
	{
		name = "macro/navigate/terrain",
		kind = .Macro,
		question = "What does a flight across a city's hills in 3D cost, low and tilted, with elevation and street tiles arriving while it flies?",
		run = terrain,
	},
}

// How many frames a flight that waits for the view to complete may draw
// after the camera stops: 30 seconds.
@(private = "file")
REST_LIMIT :: u64(1_800)

// Whether a flight measures the frames after the camera stops, until the
// view is complete.
@(private = "file")
Rest :: enum {
	Skip,
	Until_Complete,
}

// A point of a flight: at frame `frame`, the camera is over `center`
// (latitude, longitude; a longitude past 180 degrees goes on around the
// world), at `zoom`, `bearing` and `pitch`.
@(private = "file")
Key :: struct {
	frame:   int,
	center:  [2]f64,
	zoom:    f64,
	bearing: f64,
	pitch:   f64,
}

// A key whose bearing and pitch are 0.
@(private = "file", require_results)
key_at :: proc(frame: int, center: [2]f64, zoom: f64) -> Key {
	return {frame = frame, center = center, zoom = zoom}
}

// The question: what does flying from a view of San Francisco at zoom 11
// into its streets at zoom 15.5 and back out to zoom 12 cost
// (`street_keys`), with tiles coming from a nearby CDN?
@(private = "file")
street :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		style := macro_value(mln_bench_workload.snapshot_style(&fixtures, .Street))
		server := server_create(&fixtures, style, .Tiles)
		delete(style)
		keys := street_keys(&fixtures)
		flight(bench, server, keys[:], CDN, .Skip)
	}
}

// The question: how soon does the view come back complete after the
// network drops out? The flight of `macro/navigate/street` into the
// streets, stopping there, tilted at zoom 15.5 after 160 frames, over a
// 4G link that drops: every transfer fails for 3 seconds from a second
// into the flight, as the street tiles start to load, and 2% of the others
// do. Its counts run until the view is complete after the camera stops, so
// `frames_to_complete` counts the frames from the end of the flight, which
// the outage reaches 1.3 seconds past, until the tiles that failed in it
// have come back.
@(private = "file")
street_flaky :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		keys := street_keys(&fixtures)
		style := macro_value(mln_bench_workload.snapshot_style(&fixtures, .Street))
		server := server_create(&fixtures, style, .Tiles)
		delete(style)
		flight(bench, server, keys[:3], FLAKY, .Until_Complete)
	}
}

// The question of `macro/navigate/street-flaky`, the tiles read from a
// PMTiles archive on the server: each tile's range, and the directories
// before it, fail in the outage and come back through the archive's
// requests.
@(private = "file")
street_pmtiles_flaky :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		keys := street_keys(&fixtures)
		style := macro_value(mln_bench_workload.snapshot_style(&fixtures, .Street))
		server := server_create(&fixtures, style, .Archive)
		delete(style)
		flight(bench, server, keys[:3], FLAKY, .Until_Complete)
	}
}

// The question: what does a flight across San Francisco's hills in 3D
// cost, as a user who tilts the map to look across them does? Four
// seconds at 60 Hz over `mln_bench_workload.snapshot_terrain_3d_style`, with
// tiles from a nearby CDN: from Ocean Beach at zoom 12.5, tilted to
// 45 degrees, east up the Sunset to Twin Peaks at zoom 14.5 and 60
// degrees, over them toward downtown, and back out to zoom 13. Each leg
// needs elevation and street tiles that the one before didn't, the camera
// stands on the ground the elevation tiles give it, and its zoom or
// bearing changes in every frame, which draws drapes again. It also
// reports what the frames drew of their drapes, and the most they held
// (`Drapes`).
@(private = "file")
terrain :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		keys := [?]Key {
			{frame = 0, center = {37.757, -122.502}, zoom = 12.5, bearing = 70.0, pitch = 45.0},
			{frame = 100, center = {37.753, -122.458}, zoom = 14.5, bearing = 80.0, pitch = 60.0},
			{frame = 160, center = {37.762, -122.432}, zoom = 14.5, bearing = 50.0, pitch = 60.0},
			{frame = 240, center = {37.765, -122.445}, zoom = 13.0, bearing = 20.0, pitch = 40.0},
		}
		style := macro_value(mln_bench_workload.snapshot_terrain_3d_style(&fixtures))
		server := server_create(&fixtures, style, .Tiles)
		delete(style)
		flight(bench, server, keys[:], CDN, .Skip)
	}
}

// The flight of `macro/navigate/street`: from a view of San Francisco at
// zoom 11 into its streets at zoom 15.5 and back out to zoom 12, four
// seconds at 60 Hz, tilted along the streets. Every center stays inside
// the street tiles' area, so the camera only sees tiles of the set.
@(private = "file", require_results)
street_keys :: proc(fixtures: ^Fixtures) -> [4]Key {
	center := mln_bench_workload.snapshot_area_center(fixtures, .Street)
	lat, lon := center.lat, center.lon
	return {
		key_at(0, {lat - 0.01, lon - 0.03}, 11.0),
		{frame = 100, center = {lat + 0.012, lon + 0.015}, zoom = 15.0, bearing = 20.0, pitch = 30.0},
		{frame = 160, center = {lat + 0.018, lon + 0.035}, zoom = 15.5, bearing = 40.0, pitch = 30.0},
		key_at(240, {lat, lon}, 12.0),
	}
}

// The question: what does flying from San Francisco's streets to Tokyo's
// cost, as a user who looks up another city does? Four seconds at 60 Hz:
// the camera zooms out over San Francisco from 14 to 3, pans west across
// the Pacific and the antimeridian at zoom 3, and zooms into Tokyo to 14.
// The tiles of every zoom of the way come and go, and Tokyo's labels need
// their Japanese glyphs. Over the flight tiles, which hold each city's
// tiles to zoom 14 and the world's to 4, so that every view of the way
// shows only tiles of the set.
@(private = "file")
fly :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		style := macro_value(mln_bench_workload.snapshot_style(&fixtures, .Flight))
		server := server_create(&fixtures, style, .Tiles)
		delete(style)
		keys := fly_keys(&fixtures)
		flight(bench, server, keys[:], CDN, .Skip)
	}
}

// The question: how much of the view does the flight of
// `macro/navigate/fly` leave blank over a 4G link, and what does it spend
// on tiles it passes over? `bytes_wasted` counts the bytes of transfers
// that the map cancelled once the camera had passed their tiles. Its
// counts end with the flight: Tokyo's labels need about 30 MiB of glyphs,
// half a minute of the link, which is a question of its own.
@(private = "file")
fly_4g :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		style := macro_value(mln_bench_workload.snapshot_style(&fixtures, .Flight))
		server := server_create(&fixtures, style, .Tiles)
		delete(style)
		keys := fly_keys(&fixtures)
		flight(bench, server, keys[:], MOBILE_4G, .Skip)
	}
}

// The flight of `macro/navigate/fly`: four seconds at 60 Hz, zooming out
// over San Francisco from 14 to 3, west across the Pacific and the
// antimeridian at zoom 3, and into Tokyo to 14.
@(private = "file", require_results)
fly_keys :: proc(fixtures: ^Fixtures) -> [4]Key {
	from_ := mln_bench_workload.snapshot_area_center(fixtures, .Street)
	to_ := mln_bench_workload.snapshot_area_center(fixtures, .Cjk)
	from := [2]f64{from_.lat, from_.lon}
	to := [2]f64{to_.lat, to_.lon - 360.0}
	return {key_at(0, from, 14.0), key_at(80, from, 3.0), key_at(160, to, 3.0), key_at(240, to, 14.0)}
}

// The question: what does zooming out from San Francisco's streets at
// zoom 15 to the world at zoom 2, and back in to the same view, cost? Two
// seconds at 60 Hz, a second each way: the map lets go of the street
// tiles on the way out and needs them again on the way back.
@(private = "file")
zoom :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		style := macro_value(mln_bench_workload.snapshot_style(&fixtures, .Street))
		server := server_create(&fixtures, style, .Tiles)
		delete(style)
		keys := zoom_keys(&fixtures)
		flight(bench, server, keys[:], CDN, .Skip)
	}
}

// The question: does the map fetch again what it just let go of? The zoom
// of `macro/navigate/zoom` over a slow link, whose counts run until the
// street view is complete again after it: `refetches` counts the
// transfers of tiles that an earlier transfer had brought.
@(private = "file")
zoom_slow :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		style := macro_value(mln_bench_workload.snapshot_style(&fixtures, .Street))
		server := server_create(&fixtures, style, .Tiles)
		delete(style)
		keys := zoom_keys(&fixtures)
		flight(bench, server, keys[:], SLOW, .Until_Complete)
	}
}

// The zoom of `macro/navigate/zoom`: from San Francisco's streets at zoom
// 15 to the world at zoom 2 and back, a second each way.
@(private = "file", require_results)
zoom_keys :: proc(fixtures: ^Fixtures) -> [3]Key {
	center_ := mln_bench_workload.snapshot_area_center(fixtures, .Street)
	center := [2]f64{center_.lat, center_.lon}
	return {key_at(0, center, 15.0), key_at(60, center, 2.0), key_at(120, center, 15.0)}
}

when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
	// Flies through `keys`, at least one, over `server`'s style, every resource
	// coming from the server over `profile`, and measures each frame: the
	// answers that came since the frame before, laying out what they brought,
	// its update, symbol placement, draw calls, the GPU finishing it and the
	// transfers it starts. Each leg between keys eases in and out. With
	// `Rest.Until_Complete`, the frames after the camera stops count too, until
	// one shows the view complete, or `REST_LIMIT` of them.
	//
	// The map starts settled at the first key, over a link that takes no time
	// and has no faults, which then changes to `profile`. Its frames then show
	// what has arrived, and parent or child tiles where a tile is missing, as a
	// map does over a network; transfers take a time that only frames advance,
	// so every run draws the same frames with the same tiles.
	//
	// Takes ownership of `server`, a strong reference.
	@(private = "file")
	flight :: proc(bench: ^Bench, server: ^Server, keys: []Key, profile: Profile, rest: Rest) {
		ensure(len(keys) > 0, "a flight's keys")
		frames := keys[len(keys) - 1].frame
		frontend := frontend_make(mln_bench_workload.VIEW)
		macro_record_gpu(bench, &frontend)
		network := network_make(server, LOCAL)
		first := flight_camera(keys, 0)
		online := online_map_make(frontend, network, nil, &first)
		defer online_map_destroy(&online)
		online_map_settle(&online)

		network_set_profile(&online.network, profile)
		network_begin_faults(&online.network)
		incomplete := online.map_.incomplete
		counts := network_counts(&online.network)
		draw_calls := headless_map_draw_calls(&online.map_)
		drapes: Drapes
		for frame in 1 ..= frames {
			// What the jump leaves in temp memory.
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			at := flight_camera(keys, frame)
			headless_map_jump(&online.map_, &at)
			online_map_frame(&online, bench)
			drapes_frame(&drapes, &online.map_)
		}
		if rest == .Until_Complete {
			sight_rest(&online.sight)
			for _ in 0 ..< REST_LIMIT {
				if sight_is_complete(&online.sight) {
					break
				}
				online_map_frame(&online, bench)
				drapes_frame(&drapes, &online.map_)
			}
		}
		bench_per_part(bench, "frame")
		bench_count(bench, "draw_calls", headless_map_draw_calls(&online.map_) - draw_calls)
		drapes_declare(&drapes, bench, &online.map_)
		bench_count(bench, "frames_incomplete", online.map_.incomplete - incomplete)
		sight_declare(&online.sight, bench, false, rest == .Until_Complete)
		counted := network_counts(&online.network)
		counts_declare(&counted, bench, counts)
		bench_bytes(bench, "gpu_buffers", headless_map_gpu_buffer_bytes(&online.map_))
		// The image shows where the flight ends, once everything has arrived.
		if path, ok := bench.image.?; ok {
			network_set_profile(&online.network, LOCAL)
			online_map_settle(&online)
			headless_map_save_image(&online.map_, path)
		}
	}

	// The camera at frame `frame`, which is not after the last key's.
	@(private = "file", require_results)
	flight_camera :: proc(keys: []Key, frame: int) -> mln_engine.Camera_Options {
		leg: []Key
		for i in 0 ..< len(keys) - 1 {
			if frame <= keys[i + 1].frame {
				leg = keys[i:i + 2]
				break
			}
		}
		ensure(leg != nil, "a frame of the flight")
		from, to := leg[0], leg[1]
		t := f64(frame - from.frame) / f64(to.frame - from.frame)
		// Smoothstep: the leg starts and ends at rest.
		t = t * t * (3.0 - 2.0 * t)
		at :: proc(from, to, t: f64) -> f64 {
			return from + (to - from) * t
		}
		longitude := support.rem_euclid(at(from.center[1], to.center[1], t) + 540.0, 360.0) - 180.0
		return {
			center = macro_lat_lng(at(from.center[0], to.center[0], t), longitude, "a center"),
			zoom = at(from.zoom, to.zoom, t),
			bearing = at(from.bearing, to.bearing, t),
			pitch = at(from.pitch, to.pitch, t),
		}
	}
}
