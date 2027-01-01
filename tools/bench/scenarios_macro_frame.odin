package mln_tools_bench

// Frames of a loaded map as its camera pans, turns and tilts, as during a
// gesture or an animation over tiles already there.

// feature: bench
@(require) import "core:fmt"
// feature: bench
@(require) import "core:strings"

// feature: bench
@(require) import mln_engine "mln:engine"
// feature: bench
@(require) import "mln:support"
// feature: bench
@(require) import serde_json "mln:third_party/serde_json"
import mln_bench_workload "mln:tools/bench/workload"

@(private, rodata)
frame_scenarios := [?]Scenario {
	{
		name = "macro/frame/street",
		kind = .Macro,
		question = "What does a frame of a city's streets cost while the camera pans, turns and tilts over loaded tiles?",
		run = street,
	},
	{
		name = "macro/frame/overzoom",
		kind = .Macro,
		question = "What does a frame of a city's streets cost far past its tiles' maximum zoom, tilted, while the camera turns over loaded tiles?",
		run = overzoom,
	},
	{
		name = "macro/frame/globe",
		kind = .Macro,
		question = "What does a frame of the globe cost while it turns and tilts over loaded tiles?",
		run = globe,
	},
	{
		name = "macro/frame/identity",
		kind = .Macro,
		question = "What does a frame of the world in a registered projection cost while the camera circles, turns and tilts over loaded tiles?",
		run = identity,
	},
	{
		name = "macro/frame/antimeridian",
		kind = .Macro,
		question = "What does a frame of the world on a flat map cost while the view crosses the antimeridian over loaded tiles?",
		run = antimeridian,
	},
	{
		name = "macro/frame/earthquakes",
		kind = .Macro,
		question = "What does a frame of a map of earthquakes cost, a heatmap that gives way to circles, while the camera circles and zooms in and out?",
		run = earthquakes,
	},
	{
		name = "macro/frame/terrain",
		kind = .Macro,
		question = "What does a frame of a city's hills cost, tinted by elevation and hillshaded, while the camera circles, turns and tilts over loaded tiles?",
		run = terrain,
	},
	{
		name = "macro/frame/terrain-3d",
		kind = .Macro,
		question = "What does a frame of a city's hills in 3D cost, tinted by elevation and hillshaded, while the camera circles, turns and tilts over loaded tiles?",
		run = terrain_3d,
	},
	{
		name = "macro/frame/labels",
		kind = .Macro,
		question = "What does a frame of a city's dense labels cost, POI labels choosing among anchors, while the tilted camera turns over loaded tiles?",
		run = labels,
	},
	{
		name = "macro/frame/buildings",
		kind = .Macro,
		question = "What does a frame of a city's extruded buildings cost up close, while the camera turns and tilts toward the horizon over loaded tiles?",
		run = buildings,
	},
	{
		name = "macro/frame/shadows",
		kind = .Macro,
		question = "What does a frame of a sunlit city cost as the camera turns and tilts across building shadows?",
		run = shadows,
	},
	{
		name = "macro/frame/shadows-terrain",
		kind = .Macro,
		question = "What does a frame of sunlit terrain cost as the camera circles hills that cast shadows across the map?",
		run = shadows_terrain,
	},
	{
		name = "macro/frame/buildings-globe",
		kind = .Macro,
		question = "What does a frame of a city's extruded buildings cost up close on the globe, while the camera turns and tilts toward the horizon over loaded tiles?",
		run = buildings_globe,
	},
	{
		name = "macro/frame/buildings-vertical-perspective",
		kind = .Macro,
		question = "What does a frame of a city's extruded buildings cost up close on the sphere, while the camera turns and tilts toward the horizon over loaded tiles?",
		run = buildings_vertical_perspective,
	},
}

// The question: what does a frame of western San Francisco at zoom 13.5
// cost while the camera turns, pans and tilts over loaded tiles
// (`Path.Street`)? One measured unit is one frame: its update, symbol
// placement, draw calls and the GPU finishing it.
@(private = "file")
street :: proc(bench: ^Bench) {
	path(bench, .Street)
}

// The question: what does a frame of downtown San Francisco cost at zoom
// 22, eight zooms past its tiles' 14 and tilted to 60 degrees, while the
// camera turns over loaded tiles (`Path.Overzoom`)? The tiles in view
// are drawn many times their size, so what a tile's symbols cost per frame
// shows here as it does at no other zoom. One measured unit is one frame.
@(private = "file")
overzoom :: proc(bench: ^Bench) {
	path(bench, .Overzoom)
}

// The question: what does a frame of the whole globe cost while it turns
// and tilts over loaded tiles (`Path.Globe`)? One measured unit is one
// frame.
@(private = "file")
globe :: proc(bench: ^Bench) {
	path(bench, .Globe)
}

// The question: what does a frame of the world cost in a registered
// projection while the camera circles, turns and tilts over loaded tiles
// (`Path.Identity`)? The identity is built in, and its conversions are
// the library's own, so the counts measure no application's code. One
// measured unit is one frame.
@(private = "file")
identity :: proc(bench: ^Bench) {
	path(bench, .Identity)
}

// The question: what does a frame of the world on a flat map cost while
// its center swings across the antimeridian and back
// (`Path.Antimeridian`), each crossing moving the tiles in view to other
// world copies? One measured unit is one frame.
@(private = "file")
antimeridian :: proc(bench: ^Bench) {
	path(bench, .Antimeridian)
}

// The question: what does a frame of a month's earthquakes over the world
// cost, a heatmap and a circle for each over Liberty, while the camera
// circles central Japan zooming in and out (`Path.Earthquakes`)? One
// measured unit is one frame. Tiles keep leaving the view and coming back
// along this path, and the map lays a tile out again when it comes back, so
// most frames start background work, which counts in them.
@(private = "file")
earthquakes :: proc(bench: ^Bench) {
	path(bench, .Earthquakes)
}

// The question: what does a frame of San Francisco's hills cost, Liberty
// with color relief and hillshading from the terrain tiles, while the
// camera circles Twin Peaks (`Path.Terrain`)? One measured unit is one
// frame.
@(private = "file")
terrain :: proc(bench: ^Bench) {
	path(bench, .Terrain)
}

// The question: what does the frame of `macro/frame/terrain` cost with 3D
// terrain on (`Path.Terrain3d`): the terrain tiles raise the ground,
// Liberty's fills and lines and the color relief and hillshade drape over
// it, and its labels stand on it? The two differ only in the terrain, so
// their difference is what it adds. One measured unit is one frame. It also
// reports what the frames drew of their drapes, and the most they held
// (`Drapes`).
@(private = "file")
terrain_3d :: proc(bench: ^Bench) {
	path(bench, .Terrain3d)
}

// The question: what does a frame of downtown San Francisco's labels cost,
// Liberty with POI labels that choose among anchors, while the camera turns
// a full circle tilted to 60 degrees (`Path.Labels`)? One measured unit
// is one frame.
@(private = "file")
labels :: proc(bench: ^Bench) {
	path(bench, .Labels)
}

// The question: what does a frame of downtown San Francisco's extruded
// buildings cost at zoom 16, while the camera turns a full circle over
// Union Square, tilting from 60 degrees to 77 and back
// (`Path.Buildings`)? Tilted past 60 degrees, the view reaches across
// the city to the horizon, over tiles of every zoom from 16 down. The
// `buildings-` scenarios draw the same path in other projections, so
// their difference from this one is what the projection adds. One
// measured unit is one frame.
@(private = "file")
buildings :: proc(bench: ^Bench) {
	path(bench, .Buildings)
}

// The question: what does the frame of `macro/frame/buildings` cost under a
// fixed afternoon sun, whose light the buildings keep off one another and the
// ground? One measured unit is one frame.
@(private = "file")
shadows :: proc(bench: ^Bench) {
	path(bench, .Buildings, sunlit = true)
}

// The question: what does the frame of `macro/frame/terrain-3d` cost under the
// sun of `macro/frame/shadows`, whose light the hills keep off one another? One
// measured unit is one frame.
@(private = "file")
shadows_terrain :: proc(bench: ^Bench) {
	path(bench, .Terrain3d, sunlit = true)
}

// The question: what does the frame of `macro/frame/buildings` cost on the
// globe (`Path.Buildings_Globe`)? At zoom 16 the globe draws the map
// flat, so what it adds over the flat map is what the globe costs where it
// no longer draws a sphere. One measured unit is one frame.
@(private = "file")
buildings_globe :: proc(bench: ^Bench) {
	path(bench, .Buildings_Globe)
}

// The question: what does the frame of `macro/frame/buildings` cost in the
// vertical perspective projection (`Path.Buildings_Vertical_Perspective`),
// which draws the map on the sphere at every zoom? One measured unit is
// one frame.
@(private = "file")
buildings_vertical_perspective :: proc(bench: ^Bench) {
	path(bench, .Buildings_Vertical_Perspective)
}

// Draws `path`, `sunlit` under a light that casts shadows.
@(private = "file")
path :: proc(bench: ^Bench, path: mln_bench_workload.Path, sunlit := false) {
	when ODIN_TEST || mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		camera := mln_bench_workload.path_camera(path, &fixtures)
		style := macro_value(mln_bench_workload.path_style(path, &fixtures))
		defer delete(style)
		if sunlit {
			lit := in_sunlight(style)
			delete(style)
			style = lit
		}
		first := mln_bench_workload.path_camera_call(camera, 0)
		map_ := headless_map_open(bench, &fixtures, mln_bench_workload.VIEW, .Continuous, style, &first)
		headless_map_set_max_pitch(&map_, mln_bench_workload.MAX_PITCH)
		frames(bench, map_, camera)
	}
}

when ODIN_TEST || mln_engine.FEATURE_BENCH {
	// The style of the text `style` with an afternoon sun that casts shadows.
	@(private = "file", require_results)
	in_sunlight :: proc(style: string, allocator := context.allocator) -> string {
		value, err := serde_json.from_str(style, context.temp_allocator)
		ensure(err == nil, "the path's style is JSON")
		root, ok := &value.(serde_json.Object)
		ensure(ok, "the path's style is an object")
		light := serde_json.json_object(
			{"anchor", "map"},
			{"position", serde_json.json_array(f64(1.5), i64(248), i64(68), allocator = context.temp_allocator)},
			{"intensity", f64(0.78)},
			{"shadow-intensity", f64(0.85)},
			allocator = context.temp_allocator,
		)
		_, _ = serde_json.object_insert(root, strings.clone("light", context.temp_allocator), light)
		return serde_json.to_string(value, allocator)
	}

	// Loads the path, drawing it once with its tiles loaded before each
	// frame, then measures one frame at each of its cameras: the frame, and
	// the background work it starts, such as the layout of a tile that came
	// back into view, which the frame doesn't wait for, but a frame soon after
	// shows. Over terrain, it also reports what the frames drew of their
	// drapes (`Drapes`).
	//
	// Takes ownership of `map_`.
	@(private = "file")
	frames :: proc(bench: ^Bench, map_: Headless_Map, camera: mln_bench_workload.Path_Camera) {
		map_ := map_
		defer headless_map_destroy(&map_)
		headless_map_settle(&map_)
		for frame in 0 ..< mln_bench_workload.FRAMES {
			at := mln_bench_workload.path_camera_call(camera, frame)
			headless_map_jump(&map_, &at)
			headless_map_wait_for_workers(&map_)
			headless_map_draw_frame(&map_)
		}
		first := mln_bench_workload.path_camera_call(camera, 0)
		headless_map_jump(&map_, &first)
		headless_map_settle(&map_)

		drawn := map_.frames
		objects := headless_map_gpu_objects_created(&map_)
		work := headless_map_background_work(&map_)
		pipeline := headless_map_pipeline_statistics(&map_)
		draw_calls := headless_map_draw_calls(&map_)
		drapes: Drapes
		for frame in 0 ..< mln_bench_workload.FRAMES {
			at := mln_bench_workload.path_camera_call(camera, frame)
			headless_map_jump(&map_, &at)
			bench_measure(bench, proc(map_: ^Headless_Map) {
					headless_map_draw_frame(map_)
					headless_map_wait_for_workers(map_)
				}, &map_)
			drapes_frame(&drapes, &map_)
		}
		bench_count(bench, "draw_calls", headless_map_draw_calls(&map_) - draw_calls)
		drapes_declare(&drapes, bench, &map_)
		bench_count(bench, "background_work", headless_map_background_work(&map_) - work)
		headless_map_count_pipeline(&map_, bench, pipeline)
		frames_drawn := map_.frames - drawn
		fmt.ensuref(
			frames_drawn == u64(mln_bench_workload.FRAMES),
			"one frame per camera: %d, not %d",
			frames_drawn,
			mln_bench_workload.FRAMES,
		)
		bench_per_part(bench, "frame")
		bench_bytes(bench, "gpu_buffers", headless_map_gpu_buffer_bytes(&map_))
		bench_count(bench, "gpu_objects", headless_map_gpu_objects_created(&map_) - objects)
		if path, ok := bench.image.?; ok {
			headless_map_save_image(&map_, path)
		}
	}
}
