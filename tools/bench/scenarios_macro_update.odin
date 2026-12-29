package mln_tools_bench

// Edits an application makes to a live map: each scenario edits a
// settled map of a city's streets, and runs until the map has drawn a
// complete frame showing the edit, with nothing left to load or animate.
//
// The data an application would supply (points, layers, colors, images
// and the features it hovers) is generated from a fixed seed.

// feature: bench
@(require) import "base:runtime"

import "core:c/libc"
import "core:fmt"
import "core:math"
// feature: bench
@(require) import "core:strings"

import mln_engine "mln:engine"
import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"
import serde_json "mln:third_party/serde_json"
// feature: bench
@(require) import mln_bench_workload "mln:tools/bench/workload"

@(private, rodata)
update_scenarios := [?]Scenario {
	{
		name = "macro/update/geojson",
		kind = .Macro,
		question = "What does replacing a GeoJSON source's data cost, until the map shows the new data?",
		run = geojson_,
	},
	{
		name = "macro/update/layers",
		kind = .Macro,
		question = "What does adding a batch of layers to a city's map, then removing them, cost until the map shows each?",
		run = layers,
	},
	{
		name = "macro/update/paint",
		kind = .Macro,
		question = "What does setting a layer's paint property cost, until the map shows the new value?",
		run = paint,
	},
	{
		name = "macro/update/feature-state",
		kind = .Macro,
		question = "What does a frame cost that moves a hover state from one feature to another?",
		run = feature_state,
	},
	{
		name = "macro/update/images",
		kind = .Macro,
		question = "What does adding the images that visible symbols use cost, until the map shows them?",
		run = images,
	},
}

// The zoom of every update's map: a street view of central San
// Francisco, with buildings in 3D and points of interest.
@(private = "file")
ZOOM :: f64(15.0)

// The question: what does replacing the data of a GeoJSON source of 2,000
// points cost, until the map shows the points where the new data puts
// them? 2,000 points are the vehicles of a city's transit or delivery
// fleet that a tracking application shows live. One measured unit is one
// update: parsing the GeoJSON text, indexing it for tiling, cutting and
// laying out the tiles in view, and the frames until the map shows them.
// Ten updates run, each moving every point a step along its heading.
@(private = "file")
geojson_ :: proc(bench: ^Bench) {
	POINTS :: 2000
	UPDATES :: 10

	when ODIN_TEST || mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		Env :: struct {
			map_: Headless_Map, // Owned.
			json: string, // Borrowed: valid for the measured part.
		}
		env: Env
		view: mln_style.Lat_Lng_Bounds
		env.map_, view = open(bench, &fixtures)
		defer headless_map_destroy(&env.map_)
		random := Random(1)
		Vehicle :: struct {
			longitude, latitude, heading: f64,
		}
		vehicles := make([dynamic]Vehicle, 0, POINTS)
		defer delete(vehicles)
		for _ in 0 ..< POINTS {
			vehicle: Vehicle
			vehicle.longitude = random_range(&random, view.sw.lon, view.ne.lon)
			vehicle.latitude = random_range(&random, view.sw.lat, view.ne.lat)
			vehicle.heading = random_range(&random, 0.0, 360.0)
			append(&vehicles, vehicle)
		}
		collection :: proc(vehicles: []Vehicle) -> string {
			kinds := [4]string{"bus", "tram", "van", "bike"}
			features := make(serde_json.Array, 0, len(vehicles))
			for vehicle, id in vehicles {
				append(
					&features,
					serde_json.json_object(
						{"type", "Feature"},
						{"id", u64(id)},
						{
							"geometry",
							serde_json.json_object(
								{"type", "Point"},
								{
									"coordinates",
									serde_json.json_array(
										serde_json.value_from_f64(vehicle.longitude),
										serde_json.value_from_f64(vehicle.latitude),
									),
								},
							),
						},
						{
							"properties",
							serde_json.json_object(
								{"kind", kinds[id % 4]},
								{"heading", serde_json.value_from_f64(support.round(vehicle.heading))},
							),
						},
					),
				)
			}
			return feature_collection(features)
		}
		first := collection(vehicles[:])
		headless_map_add_geojson_source(&env.map_, "vehicles", first)
		delete(first)
		layer := serde_json.json_object(
			{"id", "vehicles"},
			{"type", "circle"},
			{"source", "vehicles"},
			{
				"paint",
				serde_json.json_object(
					{"circle-radius", u64(4)},
					{
						"circle-color",
						serde_json.json_array(
							"match",
							serde_json.json_array("get", "kind"),
							"bus",
							"#d7301f",
							"tram",
							"#2b8cbe",
							"van",
							"#31a354",
							"#756bb1",
						),
					},
					{"circle-stroke-width", u64(1)},
					{"circle-stroke-color", "#ffffff"},
				),
			},
		)
		add_layer(&env.map_, layer)
		serde_json.value_destroy(&layer)
		headless_map_settle(&env.map_)

		frames := u64(0)
		for _ in 0 ..< UPDATES {
			for &vehicle in vehicles {
				vehicle.heading += random_range(&random, -20.0, 20.0)
				// About 30 m, a few seconds of driving.
				sin_, cos_ := support.sin_cos(math.to_radians(vehicle.heading))
				vehicle.longitude += 0.0003 * sin_
				vehicle.latitude += 0.0003 * cos_
			}
			env.json = collection(vehicles[:])
			defer delete(env.json)
			frames += bench_measure(
				bench,
				proc(env: ^Env) -> u64 {
					// What the edit leaves in temp memory.
					runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
					headless_map_set_geojson(&env.map_, "vehicles", env.json)
					return headless_map_settle(&env.map_)
				},
				&env,
			)
		}
		bench_per_part(bench, "update")
		finish(bench, &env.map_, frames)
	}
}

// The question: what does adding 20 layers over the map's vector source,
// then removing them, cost until the map shows each change? 20 layers
// are an overlay an application turns on and off as a group, such as a
// theme of roads, areas and places to highlight: five each of lines over
// roads, fills over land use, circles and labels over points of interest,
// each picking one class of feature. One measured unit is one batch: the
// edits, laying out the tiles in view again, and the frames until the map
// shows them. Two batches run, the additions and the removals.
@(private = "file")
layers :: proc(bench: ^Bench) {
	LAYERS :: 20

	when ODIN_TEST || mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		Env :: struct {
			map_:   Headless_Map, // Owned.
			layers: [dynamic]string, // Owned.
			ids:    [dynamic]string, // Owned.
		}
		env: Env
		env.map_, _ = open(bench, &fixtures)
		defer headless_map_destroy(&env.map_)
		headless_map_settle(&env.map_)

		random := Random(2)
		env.layers = make([dynamic]string, 0, LAYERS)
		defer strings_destroy(&env.layers)
		for index in 0 ..< LAYERS {
			layer := overlay_layer(index, &random)
			defer serde_json.value_destroy(&layer)
			append(&env.layers, serde_json.to_string(layer))
		}
		env.ids = make([dynamic]string, 0, LAYERS)
		defer strings_destroy(&env.ids)
		for index in 0 ..< LAYERS {
			append(&env.ids, fmt.aprintf("overlay-%d", index))
		}
		frames := bench_measure(
			bench,
			proc(env: ^Env) -> u64 {
				// What the edits leave in temp memory.
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				for layer in env.layers {
					headless_map_add_layer_json(&env.map_, layer)
				}
				return headless_map_settle(&env.map_)
			},
			&env,
		)
		// The image shows the layers added (the map without them is
		// macro/load/street's), written before the removals so that it holds no
		// memory while they run.
		if path, ok := bench.image.?; ok {
			headless_map_save_image(&env.map_, path)
		}
		frames += bench_measure(bench, proc(env: ^Env) -> u64 {
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				for id in env.ids {
					headless_map_remove_layer(&env.map_, id)
				}
				return headless_map_settle(&env.map_)
			}, &env)
		bench_per(bench, "batch", 2)
		bench_count(bench, "frames", frames)
		bench_bytes(bench, "gpu_buffers", headless_map_gpu_buffer_bytes(&env.map_))
	}
}

// The `index`th layer of the overlay that `layers` adds: a line, a
// fill, a circle or a label layer in turn, over one class of feature, its
// colors and sizes from `random`.
//
// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private, require_results)
overlay_layer :: proc(index: int, random: ^Random, allocator := context.allocator) -> serde_json.Value {
	context.allocator = allocator // what the JSON below is made from
	// A source layer, and a class in it.
	Area :: struct {
		source_layer, class: string,
	}
	roads := [6]string{"primary", "secondary", "tertiary", "minor", "service", "path"}
	areas := [5]Area {
		{"landuse", "residential"},
		{"landuse", "commercial"},
		{"landcover", "grass"},
		{"landcover", "wood"},
		{"park", "park"},
	}
	places := [8]string{"restaurant", "cafe", "shop", "bus", "school", "lodging", "bar", "grocery"}
	// The JSON copies its strings.
	id := fmt.aprintf("overlay-%d", index)
	defer delete(id)
	color_ := color(random)
	defer delete(color_)
	class :: proc(classes: []string, random: ^Random) -> string {
		return classes[random_below(random, len(classes))]
	}

	// `["==", ["get", "class"], class]`.
	filter :: proc(class: string) -> serde_json.Value {
		return serde_json.json_array("==", serde_json.json_array("get", "class"), class)
	}

	// Every draw from `random` comes before the literal that holds it: the
	// draws and their order decide what the scenario does.
	switch index % 4 {
	case 0:
		class_ := class(roads[:], random)
		width := random_range(random, 1.0, 4.0)
		return serde_json.json_object(
			{"id", id},
			{"type", "line"},
			{"source", "openmaptiles"},
			{"source-layer", "transportation"},
			{"filter", filter(class_)},
			{"layout", serde_json.json_object({"line-cap", "round"}, {"line-join", "round"})},
			{
				"paint",
				serde_json.json_object(
					{"line-color", color_},
					{"line-width", serde_json.value_from_f64(width)},
					{"line-opacity", f64(0.7)},
				),
			},
		)
	case 1:
		area := areas[random_below(random, len(areas))]
		return serde_json.json_object(
			{"id", id},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", area.source_layer},
			{"filter", filter(area.class)},
			{"paint", serde_json.json_object({"fill-color", color_}, {"fill-opacity", f64(0.3)})},
		)
	case 2:
		class_ := class(places[:], random)
		radius := random_range(random, 3.0, 6.0)
		return serde_json.json_object(
			{"id", id},
			{"type", "circle"},
			{"source", "openmaptiles"},
			{"source-layer", "poi"},
			{"filter", filter(class_)},
			{
				"paint",
				serde_json.json_object(
					{"circle-radius", serde_json.value_from_f64(radius)},
					{"circle-color", color_},
					{"circle-stroke-width", u64(1)},
					{"circle-stroke-color", "#ffffff"},
				),
			},
		)
	case:
		class_ := class(places[:], random)
		size := support.round(random_range(random, 10.0, 14.0))
		return serde_json.json_object(
			{"id", id},
			{"type", "symbol"},
			{"source", "openmaptiles"},
			{"source-layer", "poi"},
			{"filter", filter(class_)},
			{
				"layout",
				serde_json.json_object(
					{"text-field", serde_json.json_array("get", "name")},
					{"text-font", serde_json.json_array("Noto Sans Regular")},
					{"text-size", serde_json.value_from_f64(size)},
					{"text-offset", serde_json.json_array(u64(0), f64(1.2))},
					{"text-anchor", "top"},
				),
			},
			{
				"paint",
				serde_json.json_object(
					{"text-color", color_},
					{"text-halo-color", "#ffffff"},
					{"text-halo-width", u64(1)},
				),
			},
		)
	}
}

// The question: what does setting the color of the city's 3D buildings
// to a new value that depends on each building's height cost, until the
// map shows it? Such a value is how an application colors features by
// their data; one that depends on a feature's properties is evaluated for
// each feature, so it shows at once rather than easing from the old one,
// on buildings laid out again with it. One measured unit is one edit: the
// edit, laying out the tiles in view again, and the frames until the map
// shows them. Six edits run, each with new colors.
@(private = "file")
paint :: proc(bench: ^Bench) {
	EDITS :: 6

	when ODIN_TEST || mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		Env :: struct {
			map_:  Headless_Map, // Owned.
			value: string, // Borrowed: valid for the measured part.
		}
		env: Env
		env.map_, _ = open(bench, &fixtures)
		defer headless_map_destroy(&env.map_)
		random := Random(3)
		by_height :: proc(random: ^Random) -> string {
			low := color(random)
			defer delete(low)
			high := color(random)
			defer delete(high)
			value := serde_json.json_array(
				"interpolate",
				serde_json.json_array("linear"),
				serde_json.json_array("get", "render_height"),
				u64(0),
				low,
				u64(60),
				high,
			)
			defer serde_json.value_destroy(&value)
			return serde_json.to_string(value)
		}
		first := by_height(&random)
		defer delete(first)
		headless_map_set_layer_property(&env.map_, "building-3d", "fill-extrusion-color", first)
		headless_map_settle(&env.map_)

		frames := u64(0)
		for _ in 0 ..< EDITS {
			env.value = by_height(&random)
			defer delete(env.value)
			frames += bench_measure(
				bench,
				proc(env: ^Env) -> u64 {
					// What the edit leaves in temp memory.
					runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
					headless_map_set_layer_property(&env.map_, "building-3d", "fill-extrusion-color", env.value)
					return headless_map_settle(&env.map_)
				},
				&env,
			)
		}
		bench_per_part(bench, "edit")
		finish(bench, &env.map_, frames)
	}
}

// The question: what does a frame cost that moves the hover state from
// one feature of a GeoJSON source to the next, as a pointer moving over a
// map of regions does? The source holds 600 regions, about the census
// block groups of a city such as San Francisco, which an application
// shades and highlights under the pointer. One measured unit is one
// frame: clearing the state of the feature hovered before, setting the
// state of the next, the frame that shows it, and any background work the
// frame starts. The pointer moves to a neighbouring region at each of 120
// frames.
@(private = "file")
feature_state :: proc(bench: ^Bench) {
	COLUMNS :: 30
	ROWS :: 20
	FRAMES :: 120

	when ODIN_TEST || mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		Env :: struct {
			map_:    Headless_Map, // Owned.
			hovered: Maybe(string), // Owned.
			next:    string, // Borrowed: valid for the measured part.
		}
		env: Env
		view: mln_style.Lat_Lng_Bounds
		env.map_, view = open(bench, &fixtures)
		defer headless_map_destroy(&env.map_)
		random := Random(4)
		// A lattice of corners across the view, each moved by up to a third of
		// a region, which the regions share.
		west, east := view.sw.lon, view.ne.lon
		south, north := view.sw.lat, view.ne.lat
		width, height := (east - west) / f64(COLUMNS), (north - south) / f64(ROWS)
		corners := make([][COLUMNS + 1][2]f64, ROWS + 1)
		defer delete(corners)
		for &of_row, row in corners {
			for &corner, column in of_row {
				inner :: proc(i, n: int) -> bool {
					return i > 0 && i < n
				}
				jitter :: proc(random: ^Random, size: f64, moves: bool) -> f64 {
					return random_range(random, -size / 3.0, size / 3.0) if moves else 0.0
				}
				moves := inner(row, ROWS) && inner(column, COLUMNS)
				corner[0] = west + f64(column) * width + jitter(&random, width, moves)
				corner[1] = south + f64(row) * height + jitter(&random, height, moves)
			}
		}
		features := make(serde_json.Array, 0, ROWS * COLUMNS)
		for row in 0 ..< ROWS {
			for column in 0 ..< COLUMNS {
				ring := [5][2]f64 {
					corners[row][column],
					corners[row][column + 1],
					corners[row + 1][column + 1],
					corners[row + 1][column],
					corners[row][column],
				}
				ring_ := make(serde_json.Array, 0, len(ring))
				for corner in ring {
					append(
						&ring_,
						serde_json.json_array(
							serde_json.value_from_f64(corner[0]),
							serde_json.value_from_f64(corner[1]),
						),
					)
				}
				share := serde_json.value_from_f64(random_range(&random, 0.0, 1.0))
				append(
					&features,
					serde_json.json_object(
						{"type", "Feature"},
						{"id", u64(row * COLUMNS + column)},
						{
							"geometry",
							serde_json.json_object({"type", "Polygon"}, {"coordinates", serde_json.json_array(ring_)}),
						},
						{"properties", serde_json.json_object({"share", share})},
					),
				)
			}
		}
		regions := feature_collection(features)
		headless_map_add_geojson_source(&env.map_, "regions", regions)
		delete(regions)
		layer := serde_json.json_object(
			{"id", "regions"},
			{"type", "fill"},
			{"source", "regions"},
			{
				"paint",
				serde_json.json_object(
					{
						"fill-color",
						serde_json.json_array(
							"case",
							serde_json.json_array("boolean", serde_json.json_array("feature-state", "hover"), false),
							"#f03b20",
							serde_json.json_array(
								"interpolate",
								serde_json.json_array("linear"),
								serde_json.json_array("get", "share"),
								u64(0),
								"#ffffcc",
								u64(1),
								"#253494",
							),
						),
					},
					{"fill-opacity", f64(0.45)},
					{"fill-outline-color", "#ffffff"},
				),
			},
		)
		add_layer(&env.map_, layer)
		serde_json.value_destroy(&layer)
		headless_map_settle(&env.map_)

		hover :: proc(hovered: bool) -> mln_engine.Feature_State {
			state := mln_engine.feature_state_make()
			mln_style.sorted_map_insert(&state, strings.clone("hover"), mln_style.Feature_Value(hovered))
			return state
		}
		row, column := ROWS / 2, COLUMNS / 2
		defer if last, ok := env.hovered.?; ok {
			delete(last)
		}
		work := headless_map_background_work(&env.map_)
		for _ in 0 ..< FRAMES {
			switch random_below(&random, 4) {
			case 0:
				row = min(row + 1, ROWS - 1)
			case 1:
				row = max(row - 1, 0)
			case 2:
				column = min(column + 1, COLUMNS - 1)
			case:
				column = max(column - 1, 0)
			}
			env.next = fmt.aprintf("%d", row * COLUMNS + column)
			bench_measure(
				bench,
				proc(env: ^Env) {
					// What the edits leave in temp memory.
					runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
					if previous, ok := env.hovered.?; ok {
						headless_map_set_feature_state(&env.map_, "regions", previous, hover(false))
					}
					headless_map_set_feature_state(&env.map_, "regions", env.next, hover(true))
					headless_map_draw_frame(&env.map_)
					headless_map_wait_for_workers(&env.map_)
				},
				&env,
			)
			if previous, ok := env.hovered.?; ok {
				delete(previous)
			}
			env.hovered = env.next
		}
		bench_count(bench, "background_work", headless_map_background_work(&env.map_) - work)
		bench_per_part(bench, "frame")
		bench_bytes(bench, "gpu_buffers", headless_map_gpu_buffer_bytes(&env.map_))
		if path, ok := bench.image.?; ok {
			headless_map_save_image(&env.map_, path)
		}
	}
}

// The question: what does adding the 24 marker images that a layer of
// visible symbols names cost, until the map shows the markers? 24 images
// are an application's set of category icons, and its 300 markers the
// results of a search or the stores of a locator in view. One measured
// unit is the 24 additions, laying out the tiles that use them again, and
// the frames until the markers have faded in.
@(private = "file")
images :: proc(bench: ^Bench) {
	IMAGES :: 24
	MARKERS :: 300

	when ODIN_TEST || mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		Env :: struct {
			map_:   Headless_Map, // Owned.
			images: [dynamic]mln_style.Style_Image, // Owned: the measured part takes them over.
		}
		env: Env
		view: mln_style.Lat_Lng_Bounds
		env.map_, view = open(bench, &fixtures)
		defer headless_map_destroy(&env.map_)
		random := Random(5)
		features := make(serde_json.Array, 0, MARKERS)
		for id in 0 ..< MARKERS {
			longitude := random_range(&random, view.sw.lon, view.ne.lon)
			latitude := random_range(&random, view.sw.lat, view.ne.lat)
			icon := fmt.aprintf("marker-%d", random_below(&random, IMAGES))
			defer delete(icon) // The JSON copies it.
			append(
				&features,
				serde_json.json_object(
					{"type", "Feature"},
					{"id", u64(id)},
					{
						"geometry",
						serde_json.json_object(
							{"type", "Point"},
							{
								"coordinates",
								serde_json.json_array(
									serde_json.value_from_f64(longitude),
									serde_json.value_from_f64(latitude),
								),
							},
						),
					},
					{"properties", serde_json.json_object({"icon", icon})},
				),
			)
		}
		markers := feature_collection(features)
		headless_map_add_geojson_source(&env.map_, "markers", markers)
		delete(markers)
		layer := serde_json.json_object(
			{"id", "markers"},
			{"type", "symbol"},
			{"source", "markers"},
			{
				"layout",
				serde_json.json_object(
					{"icon-image", serde_json.json_array("get", "icon")},
					{"icon-allow-overlap", true},
				),
			},
		)
		add_layer(&env.map_, layer)
		serde_json.value_destroy(&layer)
		headless_map_settle(&env.map_)

		env.images = make([dynamic]mln_style.Style_Image, 0, IMAGES)
		for index in 0 ..< IMAGES {
			append(&env.images, marker(index, &random))
		}
		frames := bench_measure(
			bench,
			proc(env: ^Env) -> u64 {
				// What the edits leave in temp memory.
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				for image in env.images {
					headless_map_add_image(&env.map_, image)
				}
				delete(env.images)
				env.images = nil
				return headless_map_settle(&env.map_)
			},
			&env,
		)
		finish(bench, &env.map_, frames)
	}
}

// A round marker of 24 pixels, its color from `random`, with a white
// ring.
//
// Returns memory from `allocator`; free it with `mln_style.style_image_destroy`.
@(private, require_results)
marker :: proc(index: int, random: ^Random, allocator := context.allocator) -> mln_style.Style_Image {
	SIZE :: u32(24)
	color_: [4]u8
	for i in 0 ..< 3 {
		color_[i] = u8(random_below(random, 256))
	}
	color_[3] = 255
	pixels := make([dynamic]u8, 0, int(SIZE * SIZE * 4), allocator)
	for y in 0 ..< SIZE {
		for x in 0 ..< SIZE {
			center := f64(SIZE) / 2.0
			distance := libc.hypot(f64(x) + 0.5 - center, f64(y) + 0.5 - center)
			switch {
			case distance <= 9.0:
				append(&pixels, ..color_[:])
			case distance <= 11.5:
				append(&pixels, 255, 255, 255, 255)
			case:
				append(&pixels, 0, 0, 0, 0)
			}
		}
	}
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {SIZE, SIZE},
		data = pixels,
	}
	style_image, err := mln_style.style_image_make(
		fmt.aprintf("marker-%d", index, allocator = allocator),
		image,
		1.0,
		false,
		make(mln_style.Image_Stretches, allocator),
		make(mln_style.Image_Stretches, allocator),
		nil,
		nil,
		nil,
		allocator,
	)
	micro_expect(err, "an image")
	return style_image
}

when ODIN_TEST || mln_engine.FEATURE_BENCH {
	// A map of the street tiles at `ZOOM` over their center, and the bounds
	// of its view. The scenario settles it once it has added what it needs.
	//
	// Returns memory from `allocator`; free the map with `headless_map_destroy`.
	@(private = "file", require_results)
	open :: proc(
		bench: ^Bench,
		fixtures: ^Fixtures,
		allocator := context.allocator,
	) -> (
		map_: Headless_Map,
		view: mln_style.Lat_Lng_Bounds,
	) {
		camera := street_center(fixtures, ZOOM)
		style := macro_value(mln_bench_workload.snapshot_style(fixtures, .Street))
		defer delete(style)
		map_ = headless_map_open(bench, fixtures, mln_bench_workload.VIEW, .Continuous, style, &camera, allocator)
		view = headless_map_lat_lng_bounds_for_camera(&map_, &camera)
		return map_, view
	}

	// Borrows `layer`.
	@(private = "file")
	add_layer :: proc(map_: ^Headless_Map, layer: serde_json.Value) {
		json_ := serde_json.to_string(layer)
		defer delete(json_)
		headless_map_add_layer_json(map_, json_)
	}
}

// The JSON text of the features. Takes ownership of `features`, from
// `context.allocator`, as the text it returns is.
@(private = "file", require_results)
feature_collection :: proc(features: serde_json.Array) -> string {
	collection := serde_json.json_object({"type", "FeatureCollection"}, {"features", features})
	defer serde_json.value_destroy(&collection)
	return serde_json.to_string(collection)
}

// A color of a hue, saturation and lightness from `random`.
//
// Returns memory from `allocator`.
@(private = "file", require_results)
color :: proc(random: ^Random, allocator := context.allocator) -> string {
	hue := random_below(random, 360)
	saturation := 40 + random_below(random, 50)
	lightness := 35 + random_below(random, 30)
	return fmt.aprintf("hsl(%d, %d%%, %d%%)", hue, saturation, lightness, allocator = allocator)
}

when ODIN_TEST || mln_engine.FEATURE_BENCH {
	// Declares the frames the measured edits drew and the GPU buffers they
	// left, and writes the last frame as the image.
	@(private = "file")
	finish :: proc(bench: ^Bench, map_: ^Headless_Map, frames: u64) {
		bench_count(bench, "frames", frames)
		bench_bytes(bench, "gpu_buffers", headless_map_gpu_buffer_bytes(map_))
		if path, ok := bench.image.?; ok {
			headless_map_save_image(map_, path)
		}
	}
}
