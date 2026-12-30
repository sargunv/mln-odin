package mln_tools_bench

import "core:math"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"
import mln_bench_workload "mln:tools/bench/workload"

// Drawing one layer type: a style of that one layer, over data already loaded,
// at a fixed view, frame after frame. A frame's work is then mostly the layer's
// draw calls and its shader programs, which run on the GPU, or as code of the
// process on a CPU rasterizer, whose instructions count them. The cases set a
// layer's paint as constants, which its programs take as uniforms, or from each
// feature's data, which they read per vertex.

// The frames each scenario measures.
@(private = "file")
FRAMES :: int(30)

@(private, rodata)
draw_scenarios := [?]Scenario {
	{
		name = "micro/draw/fill/constant",
		kind = .Micro,
		question = "What does drawing a city's buildings as fills of one colour cost?",
		run = fill_constant,
	},
	{
		name = "micro/draw/fill/data-driven",
		kind = .Micro,
		question = "What does drawing a city's buildings as fills coloured by their height cost?",
		run = fill_data_driven,
	},
	{
		name = "micro/draw/fill/pattern",
		kind = .Micro,
		question = "What does drawing a city's buildings as fills of a sprite's pattern cost?",
		run = fill_pattern,
	},
	{
		name = "micro/draw/fill/rounded",
		kind = .Micro,
		question = "What does drawing a city's buildings as fills with rounded corners cost?",
		run = fill_rounded,
	},
	{
		name = "micro/draw/line/constant",
		kind = .Micro,
		question = "What does drawing a city's roads as lines of one width and colour cost?",
		run = line_constant,
	},
	{
		name = "micro/draw/line/data-driven",
		kind = .Micro,
		question = "What does drawing a city's roads as lines whose width and colour follow their class cost?",
		run = line_data_driven,
	},
	{
		name = "micro/draw/line/dash",
		kind = .Micro,
		question = "What does drawing a city's roads as dashed lines cost?",
		run = line_dash,
	},
	{
		name = "micro/draw/line/pattern",
		kind = .Micro,
		question = "What does drawing a city's roads as lines of a sprite's pattern cost?",
		run = line_pattern,
	},
	{
		name = "micro/draw/line/gradient",
		kind = .Micro,
		question = "What does drawing a long route as a line coloured along its length cost?",
		run = line_gradient,
	},
	{
		name = "micro/draw/fill-extrusion/constant",
		kind = .Micro,
		question = "What does drawing a city's buildings as extrusions of one height and colour cost, seen tilted?",
		run = fill_extrusion_constant,
	},
	{
		name = "micro/draw/fill-extrusion/data-driven",
		kind = .Micro,
		question = "What does drawing a city's buildings as extrusions of their own height, coloured by it, cost, seen tilted?",
		run = fill_extrusion_data_driven,
	},
	{
		name = "micro/draw/fill-extrusion/roofs",
		kind = .Micro,
		question = "What does drawing a city's buildings as extrusions under gabled and hipped roofs cost, seen tilted?",
		run = fill_extrusion_roofs,
	},
	{
		name = "micro/draw/circle/constant",
		kind = .Micro,
		question = "What does drawing a month's earthquakes over the world as circles of one size and colour cost?",
		run = circle_constant,
	},
	{
		name = "micro/draw/circle/data-driven",
		kind = .Micro,
		question = "What does drawing a month's earthquakes over the world as circles sized by magnitude and coloured by depth cost?",
		run = circle_data_driven,
	},
	{
		name = "micro/draw/circle/globe",
		kind = .Micro,
		question = "What does drawing a month's earthquakes over the globe as circles of one size and colour cost?",
		run = circle_globe,
	},
	{
		name = "micro/draw/circle/globe-map",
		kind = .Micro,
		question = "What does drawing a month's earthquakes over the globe as large map-aligned circles cost?",
		run = circle_globe_map,
	},
	{
		name = "micro/draw/heatmap/constant",
		kind = .Micro,
		question = "What does drawing a month's earthquakes over the world as a heatmap of equal weights cost?",
		run = heatmap_constant,
	},
	{
		name = "micro/draw/heatmap/data-driven",
		kind = .Micro,
		question = "What does drawing a month's earthquakes over the world as a heatmap weighted by magnitude cost?",
		run = heatmap_data_driven,
	},
	{
		name = "micro/draw/heatmap/globe",
		kind = .Micro,
		question = "What does drawing a month's earthquakes over the globe as a heatmap of equal weights cost?",
		run = heatmap_globe,
	},
	{
		name = "micro/draw/heatmap/line",
		kind = .Micro,
		question = "What does drawing the density of a city's roads along their length cost?",
		run = heatmap_line,
	},
	{
		name = "micro/draw/heatmap/polygon",
		kind = .Micro,
		question = "What does drawing the density of a city's building footprints with radii set by height cost?",
		run = heatmap_polygon,
	},
	{
		name = "micro/draw/heatmap/mixed",
		kind = .Micro,
		question = "What does drawing overlapping storm swaths, tracks and landfalls as a tilted polygon-mode heatmap with data-driven radii cost?",
		run = heatmap_mixed,
	},
	{
		name = "micro/draw/symbol/icon",
		kind = .Micro,
		question = "What does drawing a city's points of interest as icons cost, those that collide hidden?",
		run = symbol_icon,
	},
	{
		name = "micro/draw/symbol/text",
		kind = .Micro,
		question = "What does drawing a city's points of interest as haloed labels cost, those that collide hidden?",
		run = symbol_text,
	},
	{
		name = "micro/draw/symbol/text-and-icon",
		kind = .Micro,
		question = "What does drawing a city's points of interest as haloed labels led by their icon cost, those that collide hidden?",
		run = symbol_text_and_icon,
	},
	{
		name = "micro/draw/raster/terrain",
		kind = .Micro,
		question = "What does drawing a city's terrain tiles as raster images cost?",
		run = raster_terrain,
	},
	{
		name = "micro/draw/hillshade/terrain",
		kind = .Micro,
		question = "What does hillshading a city's hills cost?",
		run = hillshade_terrain,
	},
	{
		name = "micro/draw/color-relief/terrain",
		kind = .Micro,
		question = "What does tinting a city's hills by elevation cost?",
		run = color_relief_terrain,
	},
}

@(private = "file")
fill_constant :: proc(bench: ^Bench) {
	draw(bench, case_street(fill("#d6c8bc")))
}

@(private = "file")
fill_data_driven :: proc(bench: ^Bench) {
	draw(bench, case_street(fill(by_height("#e8ded4", "#a08670"))))
}

@(private = "file")
fill_pattern :: proc(bench: ^Bench) {
	layer := serde_json.json_object(
		{"id", "layer"},
		{"type", "fill"},
		{"source", "openmaptiles"},
		{"source-layer", "building"},
		{"paint", serde_json.json_object({"fill-pattern", "wetland_bg_11"})},
	)
	draw(bench, case_street(layer))
}

@(private = "file")
fill_rounded :: proc(bench: ^Bench) {
	layer := serde_json.json_object(
		{"id", "layer"},
		{"type", "fill"},
		{"source", "openmaptiles"},
		{"source-layer", "building"},
		{"paint", serde_json.json_object({"fill-color", "#d6c8bc"}, {"fill-rounded-corner-distance", u64(3)})},
	)
	draw(bench, case_street(layer))
}

@(private = "file")
line_constant :: proc(bench: ^Bench) {
	paint := serde_json.json_object({"line-color", "#f2934a"}, {"line-width", u64(3)})
	draw(bench, case_street(line(paint)))
}

@(private = "file")
line_data_driven :: proc(bench: ^Bench) {
	paint := serde_json.json_object(
		{
			"line-color",
			serde_json.json_array(
				"match",
				serde_json.json_array("get", "class"),
				serde_json.json_array("motorway", "trunk"),
				"#e892a2",
				"primary",
				"#fcd6a4",
				"#ffffff",
			),
		},
		{
			"line-width",
			serde_json.json_array(
				"match",
				serde_json.json_array("get", "class"),
				serde_json.json_array("motorway", "trunk"),
				u64(6),
				"primary",
				u64(4),
				u64(2),
			),
		},
	)
	draw(bench, case_street(line(paint)))
}

@(private = "file")
line_dash :: proc(bench: ^Bench) {
	paint := serde_json.json_object(
		{"line-color", "#9e9cab"},
		{"line-width", u64(2)},
		{"line-dasharray", serde_json.json_array(u64(2), u64(2))},
	)
	draw(bench, case_street(line(paint)))
}

@(private = "file")
line_pattern :: proc(bench: ^Bench) {
	paint := serde_json.json_object({"line-pattern", "pedestrian_polygon"}, {"line-width", u64(6)})
	draw(bench, case_street(line(paint)))
}

@(private = "file")
line_gradient :: proc(bench: ^Bench) {
	layer := serde_json.json_object(
		{"id", "layer"},
		{"type", "line"},
		{"source", "data"},
		{"layout", serde_json.json_object({"line-cap", "round"}, {"line-join", "round"})},
		{
			"paint",
			serde_json.json_object(
				{"line-width", u64(8)},
				{
					"line-gradient",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("line-progress"),
						u64(0),
						"#2c7bb6",
						f64(0.5),
						"#ffffbf",
						u64(1),
						"#d7191c",
					),
				},
			),
		},
	)
	draw(bench, {layer = layer, source = route_source, camera = soma(0.0)})
}

@(private = "file")
fill_extrusion_constant :: proc(bench: ^Bench) {
	draw(bench, case_tilted(extrusion(u64(20), "#d6c8bc")))
}

@(private = "file")
fill_extrusion_data_driven :: proc(bench: ^Bench) {
	height := serde_json.json_array("get", "render_height")
	color := by_height("#e8ded4", "#a08670")
	draw(bench, case_tilted(extrusion(height, color)))
}

@(private = "file")
fill_extrusion_roofs :: proc(bench: ^Bench) {
	layer := serde_json.json_object(
		{"id", "layer"},
		{"type", "fill-extrusion"},
		{"source", "openmaptiles"},
		{"source-layer", "building"},
		{
			"layout",
			serde_json.json_object(
				{
					"fill-extrusion-roof-shape",
					serde_json.json_array(
						"match",
						serde_json.json_array(
							"%",
							serde_json.json_array("round", serde_json.json_array("get", "render_height")),
							u64(2),
						),
						u64(0),
						"gabled",
						"hipped",
					),
				},
			),
		},
		{
			"paint",
			serde_json.json_object(
				{"fill-extrusion-height", serde_json.json_array("get", "render_height")},
				{"fill-extrusion-color", "#d6c8bc"},
				{"fill-extrusion-roof-color", "#a8563f"},
			),
		},
	)
	draw(bench, case_tilted(layer))
}

@(private = "file")
circle_constant :: proc(bench: ^Bench) {
	draw(bench, case_earthquakes(circle(u64(4), "#d73027")))
}

@(private = "file")
circle_data_driven :: proc(bench: ^Bench) {
	radius := serde_json.json_array(
		"interpolate",
		serde_json.json_array("linear"),
		serde_json.json_array("get", "mag"),
		u64(0),
		u64(2),
		u64(7),
		u64(12),
	)
	color := serde_json.json_array(
		"interpolate",
		serde_json.json_array("linear"),
		serde_json.json_array("coalesce", serde_json.json_array("get", "depth"), u64(0)),
		u64(0),
		"#d73027",
		u64(300),
		"#4575b4",
	)
	draw(bench, case_earthquakes(circle(radius, color)))
}

@(private = "file")
circle_globe :: proc(bench: ^Bench) {
	draw(bench, case_earthquakes_on_globe(circle(u64(4), "#d73027")))
}

@(private = "file")
circle_globe_map :: proc(bench: ^Bench) {
	layer := serde_json.json_object(
		{"id", "layer"},
		{"type", "circle"},
		{"source", "data"},
		{
			"paint",
			serde_json.json_object(
				{"circle-radius", u64(16)},
				{"circle-color", "#d73027"},
				{"circle-stroke-color", "#ffffff"},
				{"circle-stroke-width", u64(1)},
				{"circle-pitch-alignment", "map"},
				{"circle-pitch-scale", "map"},
			),
		},
	)
	draw(bench, case_earthquakes_on_globe(layer))
}

@(private = "file")
heatmap_constant :: proc(bench: ^Bench) {
	draw(bench, case_earthquakes(heatmap(u64(1))))
}

@(private = "file")
heatmap_data_driven :: proc(bench: ^Bench) {
	weight := serde_json.json_array(
		"interpolate",
		serde_json.json_array("linear"),
		serde_json.json_array("get", "mag"),
		u64(0),
		u64(0),
		u64(6),
		u64(1),
	)
	draw(bench, case_earthquakes(heatmap(weight)))
}

@(private = "file")
heatmap_globe :: proc(bench: ^Bench) {
	draw(bench, case_earthquakes_on_globe(heatmap(u64(1))))
}

@(private = "file")
heatmap_line :: proc(bench: ^Bench) {
	layer := serde_json.json_object(
		{"id", "layer"},
		{"type", "heatmap"},
		{"source", "openmaptiles"},
		{"source-layer", "transportation"},
		{"layout", serde_json.json_object({"heatmap-geometry-mode", "line"})},
		{"paint", serde_json.json_object({"heatmap-radius", u64(12)}, {"heatmap-weight", f64(0.2)})},
	)
	draw(bench, case_street(layer))
}

@(private = "file")
heatmap_polygon :: proc(bench: ^Bench) {
	layer := serde_json.json_object(
		{"id", "layer"},
		{"type", "heatmap"},
		{"source", "openmaptiles"},
		{"source-layer", "building"},
		{"layout", serde_json.json_object({"heatmap-geometry-mode", "polygon"})},
		{
			"paint",
			serde_json.json_object(
				{
					"heatmap-radius",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("coalesce", serde_json.json_array("get", "render_height"), u64(0)),
						u64(0),
						u64(6),
						u64(60),
						u64(24),
					),
				},
			),
		},
	)
	draw(bench, case_street(layer))
}

@(private = "file")
heatmap_mixed :: proc(bench: ^Bench) {
	layer := serde_json.json_object(
		{"id", "layer"},
		{"type", "heatmap"},
		{"source", "data"},
		{"layout", serde_json.json_object({"heatmap-geometry-mode", "polygon"})},
		{
			"paint",
			serde_json.json_object(
				{
					"heatmap-radius",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("get", "category"),
						u64(0),
						f64(7.5),
						u64(5),
						u64(36),
					),
				},
				{"heatmap-intensity", f64(0.08)},
				{
					"heatmap-color",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("heatmap-density"),
						u64(0),
						"rgba(0, 0, 255, 0)",
						f64(0.2),
						"royalblue",
						f64(0.4),
						"cyan",
						f64(0.6),
						"lime",
						f64(0.8),
						"yellow",
						u64(1),
						"red",
					),
				},
			),
		},
	)
	center, err := mln_style.lat_lng_make(27.0, -72.0)
	micro_expect(err, "a center")
	camera := mln_engine.Camera_Options {
		center  = center,
		zoom    = 3.5,
		pitch   = 60.0,
		bearing = 15.0,
	}
	draw(bench, {layer = layer, source = storms_source, camera = camera})
}

@(private = "file")
symbol_icon :: proc(bench: ^Bench) {
	layer := serde_json.json_object(
		{"id", "layer"},
		{"type", "symbol"},
		{"source", "openmaptiles"},
		{"source-layer", "poi"},
		{"layout", serde_json.json_object({"icon-image", serde_json.json_array("get", "class")})},
	)
	draw(bench, case_street(layer))
}

@(private = "file")
symbol_text :: proc(bench: ^Bench) {
	layer := serde_json.json_object(
		{"id", "layer"},
		{"type", "symbol"},
		{"source", "openmaptiles"},
		{"source-layer", "poi"},
		{
			"layout",
			serde_json.json_object(
				{"text-field", serde_json.json_array("get", "name")},
				{"text-font", serde_json.json_array("Noto Sans Regular")},
				{"text-size", u64(12)},
			),
		},
		{
			"paint",
			serde_json.json_object(
				{"text-color", "#666666"},
				{"text-halo-color", "#ffffff"},
				{"text-halo-width", u64(1)},
				{"text-halo-blur", f64(0.5)},
			),
		},
	)
	draw(bench, case_street(layer))
}

@(private = "file")
symbol_text_and_icon :: proc(bench: ^Bench) {
	layer := serde_json.json_object(
		{"id", "layer"},
		{"type", "symbol"},
		{"source", "openmaptiles"},
		{"source-layer", "poi"},
		{
			"layout",
			serde_json.json_object(
				{
					"text-field",
					serde_json.json_array(
						"format",
						serde_json.json_array("image", serde_json.json_array("get", "class")),
						serde_json.json_object(),
						" ",
						serde_json.json_object(),
						serde_json.json_array("get", "name"),
						serde_json.json_object(),
					),
				},
				{"text-font", serde_json.json_array("Noto Sans Regular")},
				{"text-size", u64(12)},
			),
		},
		{
			"paint",
			serde_json.json_object(
				{"text-color", "#666666"},
				{"text-halo-color", "#ffffff"},
				{"text-halo-width", u64(1)},
				{"text-halo-blur", f64(0.5)},
			),
		},
	)
	draw(bench, case_street(layer))
}

@(private = "file")
raster_terrain :: proc(bench: ^Bench) {
	raster_source :: proc(snapshot: ^mln_bench_workload.Snapshot, allocator := context.allocator) -> serde_json.Value {
		source := mln_bench_workload.snapshot_terrain_source(snapshot, allocator)
		micro_set(&source, "type", serde_json.value_from_str("raster", allocator), allocator)
		return source
	}
	layer := serde_json.json_object({"id", "layer"}, {"type", "raster"}, {"source", "data"})
	draw(bench, case_terrain(raster_source, layer))
}

@(private = "file")
hillshade_terrain :: proc(bench: ^Bench) {
	layer := serde_json.json_object(
		{"id", "layer"},
		{"type", "hillshade"},
		{"source", "data"},
		{"paint", serde_json.json_object({"hillshade-shadow-color", "#473b24"})},
	)
	draw(bench, case_terrain(mln_bench_workload.snapshot_terrain_source, layer))
}

@(private = "file")
color_relief_terrain :: proc(bench: ^Bench) {
	layer := serde_json.json_object(
		{"id", "layer"},
		{"type", "color-relief"},
		{"source", "data"},
		{
			"paint",
			serde_json.json_object(
				{
					"color-relief-color",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("elevation"),
						u64(0),
						"#709959",
						u64(100),
						"#f2eea2",
						u64(250),
						"#deb887",
						u64(500),
						"#a67b5b",
					),
				},
			),
		},
	)
	draw(bench, case_terrain(mln_bench_workload.snapshot_terrain_source, layer))
}

// What a scenario draws.
@(private = "file")
Case :: struct {
	// Its one layer, from `context.allocator`. `draw` takes it over.
	layer:  serde_json.Value, // Owned.
	// Makes the source `data` that the layer reads, from `allocator`; nil for a
	// layer of the street tiles.
	source: proc(snapshot: ^mln_bench_workload.Snapshot, allocator := context.allocator) -> serde_json.Value,
	camera: mln_engine.Camera_Options,
	globe:  bool,
}

// A layer of the street tiles, over the street tile with the most
// features (South of Market) at zoom 14.
@(private = "file", require_results)
case_street :: proc(layer: serde_json.Value) -> Case {
	return {layer = layer, camera = soma(0.0)}
}

// `case_street`, tilted by 50 degrees and turned, so that walls show.
@(private = "file", require_results)
case_tilted :: proc(layer: serde_json.Value) -> Case {
	return {layer = layer, camera = soma(50.0)}
}

// A layer of the earthquakes, over the Pacific at zoom 2, where most of
// them are.
@(private = "file", require_results)
case_earthquakes :: proc(layer: serde_json.Value) -> Case {
	center, err := mln_style.lat_lng_make(15.0, 160.0)
	micro_expect(err, "a center")
	return {
		layer = layer,
		source = mln_bench_workload.snapshot_earthquakes_source,
		camera = {center = center, zoom = 2.0},
	}
}

// `case_earthquakes` on the globe.
@(private = "file", require_results)
case_earthquakes_on_globe :: proc(layer: serde_json.Value) -> Case {
	case_ := case_earthquakes(layer)
	case_.globe = true
	return case_
}

// A layer of the terrain tiles, which `source` gives, over Twin Peaks at
// zoom 12.
@(private = "file", require_results)
case_terrain :: proc(
	source: proc(snapshot: ^mln_bench_workload.Snapshot, allocator := context.allocator) -> serde_json.Value,
	layer: serde_json.Value,
) -> Case {
	center, err := mln_style.lat_lng_make(37.752, -122.447)
	micro_expect(err, "a center")
	return {layer = layer, source = source, camera = {center = center, zoom = 12.0}}
}

// A route of 2,000 points wandering across the view, as a navigation app
// draws the route ahead.
//
// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
route_source :: proc(snapshot: ^mln_bench_workload.Snapshot, allocator := context.allocator) -> serde_json.Value {
	context.allocator = allocator
	center := soma_center()
	random := Random(0x707e)
	lon, lat, heading := center.lon - 0.012, center.lat, f64(0.0)
	points := make(serde_json.Array)
	for _ in 0 ..< 2000 {
		heading += random_range(&random, -0.3, 0.3)
		sin_, cos_ := support.sin_cos(heading)
		lon += 0.000_012 * cos_ + 0.000_012
		lat += 0.000_012 * sin_
		append(&points, serde_json.json_array(serde_json.value_from_f64(lon), serde_json.value_from_f64(lat)))
	}
	data := serde_json.json_object(
		{"type", "Feature"},
		{"properties", serde_json.json_object()},
		{"geometry", serde_json.json_object({"type", "LineString"}, {"coordinates", points})},
	)
	return serde_json.json_object({"type", "geojson"}, {"data", data}, {"lineMetrics", true})
}

// Points, tracks and overlapping polygons with radii of their own, for one
// `polygon`-mode heatmap layer: 48 seeded storm tracks with landfall points and
// wind-swath envelopes, and 8 large overlapping circular polygons. They cover
// all three geometry kinds and draw fills and boundaries many times over.
//
// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
storms_source :: proc(snapshot: ^mln_bench_workload.Snapshot, allocator := context.allocator) -> serde_json.Value {
	STEPS :: 24
	feature :: proc(category: f64, type: string, coordinates: serde_json.Value) -> serde_json.Value {
		return serde_json.json_object(
			{"type", "Feature"},
			{"properties", serde_json.json_object({"category", category})},
			{"geometry", serde_json.json_object({"type", type}, {"coordinates", coordinates})},
		)
	}
	position :: proc(p: [2]f64) -> serde_json.Value {
		return serde_json.json_array(serde_json.value_from_f64(p.x), serde_json.value_from_f64(p.y))
	}

	context.allocator = allocator
	random := Random(0x5702_4e53)
	features := make(serde_json.Array, 0, 48 * 3 + 8)
	for i in 0 ..< 48 {
		category := f64(i % 6)
		p: [2]f64
		p.x = random_range(&random, -90.0, -52.0)
		p.y = random_range(&random, 12.0, 26.0)
		heading := random_range(&random, 1.2, 2.3)
		track: [STEPS][2]f64
		for &vertex in track {
			vertex = p
			heading += random_range(&random, -0.18, 0.08)
			step := random_range(&random, 0.55, 1.05)
			sin_, cos_ := support.sin_cos(heading)
			p += {step * cos_, step * sin_}
		}

		// The landfall, midway along the track.
		append(&features, feature(category, "Point", position(track[STEPS / 2])))

		// The track, a line of many segments.
		line := make(serde_json.Array, 0, STEPS)
		for vertex in track {
			append(&line, position(vertex))
		}
		append(&features, feature(category, "LineString", line))

		// The wind swath, a polygon that lies on both sides of the track.
		half_width := 0.6 + 0.35 * category
		left, right: [STEPS][2]f64
		for vertex, k in track {
			d := track[min(k + 1, STEPS - 1)] - track[max(k - 1, 0)]
			length := max(support.hypot(d.x, d.y), 1e-6)
			normal := [2]f64{-d.y / length, d.x / length}
			taper := max(math.sin(math.PI * (f64(k) + 0.5) / STEPS), 0.25)
			w := half_width * taper
			left[k] = vertex + normal * w
			right[k] = vertex - normal * w
		}
		ring := make(serde_json.Array, 0, 2 * STEPS + 1)
		for vertex in left {
			append(&ring, position(vertex))
		}
		#reverse for vertex in right {
			append(&ring, position(vertex))
		}
		append(&ring, position(left[0]))
		append(&features, feature(category, "Polygon", serde_json.json_array(ring)))
	}

	// Eight large, overlapping circular polygons of many vertices, with
	// varied radii across the basin.
	for i in 0 ..< 8 {
		center := [2]f64{-86.0 + 4.0 * f64(i), 22.0 if i % 2 == 0 else 32.0}
		r := 4.0 + 1.2 * f64(i)
		category := 1.0 + 0.55 * f64(i)
		ring := make(serde_json.Array, 0, 361)
		for k in 0 ..= 360 {
			sin_, cos_ := support.sin_cos(math.TAU * f64(k % 360) / 360.0)
			append(&ring, position({center.x + r * cos_, center.y + r * sin_}))
		}
		append(&features, feature(category, "Polygon", serde_json.json_array(ring)))
	}
	data := serde_json.json_object({"type", "FeatureCollection"}, {"features", features})
	return serde_json.json_object({"type", "geojson"}, {"data", data})
}

// The center of the densest street tile, 14/2621/6332.
@(private = "file", require_results)
soma_center :: proc() -> mln_style.Lat_Lng {
	return mln_bench_workload.tile_center(14, 2621, 6332)
}

// A camera over the densest street tile at zoom 14, tilted by `pitch`.
@(private = "file", require_results)
soma :: proc(pitch: f64) -> mln_engine.Camera_Options {
	return {center = soma_center(), zoom = 14.0, pitch = pitch, bearing = 30.0 if pitch > 0.0 else 0.0}
}

// A colour from `low` to `high` by a building's height, up to 60 m.
//
// Returns memory from `context.allocator`, as the procs below do; free it with
// `serde_json.value_destroy`.
@(private = "file", require_results)
by_height :: proc(low, high: string) -> serde_json.Value {
	return serde_json.json_array(
		"interpolate",
		serde_json.json_array("linear"),
		serde_json.json_array("coalesce", serde_json.json_array("get", "render_height"), u64(0)),
		u64(0),
		low,
		u64(60),
		high,
	)
}

// Takes over the value it is given.
@(private = "file", require_results)
fill :: proc(color: serde_json.Value) -> serde_json.Value {
	return serde_json.json_object(
		{"id", "layer"},
		{"type", "fill"},
		{"source", "openmaptiles"},
		{"source-layer", "building"},
		{"paint", serde_json.json_object({"fill-color", color})},
	)
}

// Takes over the value it is given.
@(private = "file", require_results)
line :: proc(paint: serde_json.Value) -> serde_json.Value {
	return serde_json.json_object(
		{"id", "layer"},
		{"type", "line"},
		{"source", "openmaptiles"},
		{"source-layer", "transportation"},
		{"paint", paint},
	)
}

// Takes over the values it is given.
@(private = "file", require_results)
extrusion :: proc(height, color: serde_json.Value) -> serde_json.Value {
	return serde_json.json_object(
		{"id", "layer"},
		{"type", "fill-extrusion"},
		{"source", "openmaptiles"},
		{"source-layer", "building"},
		{"paint", serde_json.json_object({"fill-extrusion-height", height}, {"fill-extrusion-color", color})},
	)
}

// Takes over the values it is given.
@(private = "file", require_results)
circle :: proc(radius, color: serde_json.Value) -> serde_json.Value {
	return serde_json.json_object(
		{"id", "layer"},
		{"type", "circle"},
		{"source", "data"},
		{
			"paint",
			serde_json.json_object(
				{"circle-radius", radius},
				{"circle-color", color},
				{"circle-stroke-color", "#ffffff"},
				{"circle-stroke-width", u64(1)},
			),
		},
	)
}

// Takes over the value it is given.
@(private = "file", require_results)
heatmap :: proc(weight: serde_json.Value) -> serde_json.Value {
	return serde_json.json_object(
		{"id", "layer"},
		{"type", "heatmap"},
		{"source", "data"},
		{"paint", serde_json.json_object({"heatmap-weight", weight}, {"heatmap-radius", u64(12)})},
	)
}

// Draws `case_`'s layer alone, once its data has loaded and its symbols have
// faded in, then measures `FRAMES` frames of it at the same view.
@(private = "file")
draw :: proc(bench: ^Bench, case_: Case) {
	when ODIN_TEST || mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		style := micro_style_value(&fixtures, .Street)
		defer serde_json.value_destroy(&style)
		if case_.source != nil {
			micro_set(serde_json.value_member(&style, "sources"), "data", case_.source(&fixtures))
		}
		micro_set(&style, "layers", serde_json.json_array(case_.layer))
		if case_.globe {
			micro_set(&style, "projection", serde_json.json_object({"type", "globe"}))
		}
		style_json := serde_json.to_string(style)
		camera := case_.camera
		map_ := headless_map_open(bench, &fixtures, mln_bench_workload.VIEW, .Continuous, style_json, &camera)
		defer headless_map_destroy(&map_)
		delete(style_json)
		headless_map_settle(&map_)
		work := headless_map_background_work(&map_)
		pipeline := headless_map_pipeline_statistics(&map_)
		for _ in 0 ..< FRAMES {
			bench_measure(bench, proc(map_: ^Headless_Map) {
					headless_map_draw_frame(map_)
					headless_map_wait_for_workers(map_)
				}, &map_)
		}
		bench_per_part(bench, "frame")
		bench_count(bench, "background_work", headless_map_background_work(&map_) - work)
		headless_map_count_pipeline(&map_, bench, pipeline)
		bench_bytes(bench, "gpu_buffers", headless_map_gpu_buffer_bytes(&map_))
		if path, ok := bench.image.?; ok {
			headless_map_save_image(&map_, path)
		}
	}
}
