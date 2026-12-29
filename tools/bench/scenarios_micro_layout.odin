package mln_tools_bench

import "base:runtime"

// feature: bench
@(require) import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"
import serde_json "mln:third_party/serde_json"
// feature: bench
@(require) import mln_wire "mln:wire"

// A vector tile laid out into buckets by some of a style's layers, as the job
// that a tile worker runs: the layers' features selected and evaluated, and
// their vertices, indices and paint data built, with the feature index.
//
// The layout is the renderer's, reached through its `bench` entry points
// (engine/bench.odin).

@(private, rodata)
layout_scenarios := [?]Scenario {
	{
		name = "micro/layout/fill/sparse",
		kind = .Micro,
		question = "What does laying out a sparse tile's fill layers cost?",
		run = fill_sparse,
	},
	{
		name = "micro/layout/fill/dense",
		kind = .Micro,
		question = "What does laying out a dense tile's fill layers cost?",
		run = fill_dense,
	},
	{
		name = "micro/layout/fill-rounded/sparse",
		kind = .Micro,
		question = "What does laying out a sparse tile's buildings as fills with rounded corners cost?",
		run = fill_rounded_sparse,
	},
	{
		name = "micro/layout/fill-rounded/dense",
		kind = .Micro,
		question = "What does laying out a dense tile's buildings as fills with rounded corners cost?",
		run = fill_rounded_dense,
	},
	{
		name = "micro/layout/line/sparse",
		kind = .Micro,
		question = "What does laying out a sparse tile's line layers cost?",
		run = line_sparse,
	},
	{
		name = "micro/layout/line/dense",
		kind = .Micro,
		question = "What does laying out a dense tile's line layers cost?",
		run = line_dense,
	},
	{
		name = "micro/layout/fill-extrusion/sparse",
		kind = .Micro,
		question = "What does laying out a sparse tile's extruded buildings cost?",
		run = fill_extrusion_sparse,
	},
	{
		name = "micro/layout/fill-extrusion/dense",
		kind = .Micro,
		question = "What does laying out a dense tile's extruded buildings cost?",
		run = fill_extrusion_dense,
	},
	{
		name = "micro/layout/fill-extrusion/roofs",
		kind = .Micro,
		question = "What does laying out a dense tile's extruded buildings under roofs of every shape cost?",
		run = fill_extrusion_roofs,
	},
	{
		name = "micro/layout/symbol/sparse",
		kind = .Micro,
		question = "What does laying out a sparse tile's labels and icons cost?",
		run = symbol_sparse,
	},
	{
		name = "micro/layout/symbol/dense",
		kind = .Micro,
		question = "What does laying out a dense tile's labels and icons cost?",
		run = symbol_dense,
	},
	{
		name = "micro/layout/sort-key/sparse",
		kind = .Micro,
		question = "What does laying out a sparse tile's points of interest cost, as labels and circles ordered by their rank?",
		run = sort_key_sparse,
	},
	{
		name = "micro/layout/sort-key/dense",
		kind = .Micro,
		question = "What does laying out a dense tile's points of interest cost, as labels and circles ordered by their rank?",
		run = sort_key_dense,
	},
	{
		name = "micro/layout/cut/sparse",
		kind = .Micro,
		question = "What does laying out the tiles cut from a sparse tile two zooms past its tileset's last cost?",
		run = cut_sparse,
	},
	{
		name = "micro/layout/cut/dense",
		kind = .Micro,
		question = "What does laying out the tiles cut from a dense tile two zooms past its tileset's last cost?",
		run = cut_dense,
	},
}

// The sparse street tile (`SPARSE`) laid out by Liberty's 16 fill
// layers: land use and cover, water, parks and buildings.
@(private = "file")
fill_sparse :: proc(bench: ^Bench) {
	lay_out(bench, "fill", SPARSE)
}

// `fill_sparse` for the dense tile (`DENSE`).
@(private = "file")
fill_dense :: proc(bench: ^Bench) {
	lay_out(bench, "fill", DENSE)
}

// The sparse street tile laid out by a single fill layer over its buildings
// with rounded corners (`rounded_buildings`).
@(private = "file")
fill_rounded_sparse :: proc(bench: ^Bench) {
	run_layout(bench, rounded_buildings, proc(type_name: string) -> bool {return true}, SPARSE)
}

// `fill_rounded_sparse` for the dense tile.
@(private = "file")
fill_rounded_dense :: proc(bench: ^Bench) {
	run_layout(bench, rounded_buildings, proc(type_name: string) -> bool {return true}, DENSE)
}

// The sparse street tile laid out by Liberty's 67 line layers: roads by
// class, with casings, dashes and bridges, rails, waterways and borders.
@(private = "file")
line_sparse :: proc(bench: ^Bench) {
	lay_out(bench, "line", SPARSE)
}

// `line_sparse` for the dense tile.
@(private = "file")
line_dense :: proc(bench: ^Bench) {
	lay_out(bench, "line", DENSE)
}

// The sparse street tile laid out by Liberty's fill-extrusion layer, its
// buildings in 3D.
@(private = "file")
fill_extrusion_sparse :: proc(bench: ^Bench) {
	lay_out(bench, "fill-extrusion", SPARSE)
}

// `fill_extrusion_sparse` for the dense tile.
@(private = "file")
fill_extrusion_dense :: proc(bench: ^Bench) {
	lay_out(bench, "fill-extrusion", DENSE)
}

// The dense street tile's buildings laid out by a fill-extrusion layer
// that gives each a roof (`roofed_buildings`): the roofs' meshes, and
// the walls that rise to them, where `fill_extrusion_dense` lays out
// flat ones.
@(private = "file")
fill_extrusion_roofs :: proc(bench: ^Bench) {
	run_layout(bench, roofed_buildings, proc(type_name: string) -> bool {return true}, DENSE)
}

// The sparse street tile laid out by Liberty's 25 symbol layers: the
// labels of places, roads, water and points of interest, the icons of
// points of interest and road shields, their text shaped with the
// snapshot's glyphs and their icons from its sprite.
@(private = "file")
symbol_sparse :: proc(bench: ^Bench) {
	lay_out(bench, "symbol", SPARSE)
}

// `symbol_sparse` for the dense tile.
@(private = "file")
symbol_dense :: proc(bench: ^Bench) {
	lay_out(bench, "symbol", DENSE)
}

// The sparse street tile's 83 points of interest, of 33 distinct ranks,
// laid out by a label layer and a circle layer (`ranked_pois`), each
// ordering its features by a sort key read from each feature's `rank`, as
// a style ranks its labels.
@(private = "file")
sort_key_sparse :: proc(bench: ^Bench) {
	run_layout(bench, ranked_pois, proc(type_name: string) -> bool {return true}, SPARSE)
}

// `sort_key_sparse` for the dense tile's 5,137 points of interest, of
// 379 distinct ranks.
@(private = "file")
sort_key_dense :: proc(bench: ^Bench) {
	run_layout(bench, ranked_pois, proc(type_name: string) -> bool {return true}, DENSE)
}

// The sparse street tile's 16 tiles of zoom 16, two past the street
// tiles' last, each cut from it as a map shows them, laid out by Liberty's
// layers and a circle and a heatmap layer over its points of interest
// (`liberty_with_points`): the layer types whose layouts read a cut
// feature's geometry. The tiles share the street tile's data, which each
// run decodes afresh, once for all of them.
@(private = "file")
cut_sparse :: proc(bench: ^Bench) {
	lay_out_cut(bench, SPARSE)
}

// `cut_sparse` for the dense tile.
@(private = "file")
cut_dense :: proc(bench: ^Bench) {
	lay_out_cut(bench, DENSE)
}

// Liberty as a map holds it once it has loaded, with circles and a heatmap
// of the points of interest above its layers, as an application adds them.
//
// Returns memory from `allocator`; free it with `mln_style.style_destroy`.
@(private = "file", require_results)
liberty_with_points :: proc(fixtures: ^Fixtures, allocator := context.allocator) -> mln_style.Style {
	context.allocator = allocator // what the JSON below is made from
	style := micro_style_value(fixtures, .Street)
	defer serde_json.value_destroy(&style)
	layers := micro_layers(&style)
	for layer in ([2][2]string{{"poi-circles", "circle"}, {"poi-heatmap", "heatmap"}}) {
		id, kind := layer[0], layer[1]
		append(
			layers,
			serde_json.json_object({"id", id}, {"type", kind}, {"source", "openmaptiles"}, {"source-layer", "poi"}),
		)
	}
	return with_sprite(fixtures, parse_value(&style))
}

// The street tiles' sources with one fill layer of buildings whose corners
// round 3 m.
//
// Returns memory from `allocator`; free it with `mln_style.style_destroy`.
@(private = "file", require_results)
rounded_buildings :: proc(fixtures: ^Fixtures, allocator := context.allocator) -> mln_style.Style {
	context.allocator = allocator // what the JSON below is made from
	style := micro_style_value(fixtures, .Street)
	defer serde_json.value_destroy(&style)
	micro_set(
		&style,
		"layers",
		serde_json.json_array(
			serde_json.json_object(
				{"id", "buildings"},
				{"type", "fill"},
				{"source", "openmaptiles"},
				{"source-layer", "building"},
				{"paint", serde_json.json_object({"fill-color", "#d6c8bc"}, {"fill-rounded-corner-distance", u64(3)})},
			),
		),
	)
	return parse_value(&style)
}

// Liberty's sources and sprite with two layers over every point of
// interest, labels with icons and circles, each ordering its features by
// a sort key of their `rank`, as a style ranks them within one layer
// where Liberty splits them into layers by rank.
//
// Returns memory from `allocator`; free it with `mln_style.style_destroy`.
@(private = "file", require_results)
ranked_pois :: proc(fixtures: ^Fixtures, allocator := context.allocator) -> mln_style.Style {
	context.allocator = allocator // what the JSON below is made from
	style := micro_style_value(fixtures, .Street)
	defer serde_json.value_destroy(&style)
	sort_key := serde_json.json_array("get", "rank")
	defer serde_json.value_destroy(&sort_key)
	micro_set(
		&style,
		"layers",
		serde_json.json_array(
			serde_json.json_object(
				{"id", "poi-labels"},
				{"type", "symbol"},
				{"source", "openmaptiles"},
				{"source-layer", "poi"},
				{
					"layout",
					serde_json.json_object(
						{"symbol-sort-key", serde_json.value_clone(sort_key)},
						{"icon-image", serde_json.json_array("get", "class")},
						{"text-field", serde_json.json_array("get", "name")},
						{"text-font", serde_json.json_array("Noto Sans Regular")},
						{"text-size", u64(12)},
						{"text-anchor", "top"},
						{"text-offset", serde_json.json_array(u64(0), f64(0.6))},
					),
				},
			),
			serde_json.json_object(
				{"id", "poi-circles"},
				{"type", "circle"},
				{"source", "openmaptiles"},
				{"source-layer", "poi"},
				{"layout", serde_json.json_object({"circle-sort-key", serde_json.value_clone(sort_key)})},
			),
		),
	)
	return with_sprite(fixtures, parse_value(&style))
}

// Liberty's sources with one layer, its buildings extruded as Liberty
// extrudes them, under roofs of the ten shapes that aren't flat: each
// building's by its height in whole meters, which spreads the shapes over
// a tile's buildings, since the tiles don't say what roofs they have.
//
// Returns memory from `allocator`; free it with `mln_style.style_destroy`.
@(private = "file", require_results)
roofed_buildings :: proc(fixtures: ^Fixtures, allocator := context.allocator) -> mln_style.Style {
	context.allocator = allocator // what the JSON below is made from
	style := micro_style_value(fixtures, .Street)
	defer serde_json.value_destroy(&style)
	shapes := [?]string {
		"skillion",
		"gabled",
		"hipped",
		"half_hipped",
		"pyramidal",
		"mansard",
		"gambrel",
		"saltbox",
		"round",
		"dome",
	}
	shape := make(serde_json.Array)
	append(
		&shape,
		serde_json.value_from_str("match"),
		serde_json.json_array(
			"%",
			serde_json.json_array("round", serde_json.json_array("get", "render_height")),
			u64(len(shapes)),
		),
	)
	for i in 1 ..< len(shapes) {
		append(&shape, u64(i), serde_json.value_from_str(shapes[i]))
	}
	append(&shape, serde_json.value_from_str(shapes[0]))
	micro_set(
		&style,
		"layers",
		serde_json.json_array(
			serde_json.json_object(
				{"id", "building-3d"},
				{"type", "fill-extrusion"},
				{"source", "openmaptiles"},
				{"source-layer", "building"},
				{"layout", serde_json.json_object({"fill-extrusion-roof-shape", shape})},
				{
					"paint",
					serde_json.json_object(
						{"fill-extrusion-height", serde_json.json_array("get", "render_height")},
						{"fill-extrusion-base", serde_json.json_array("get", "render_min_height")},
						{"fill-extrusion-color", "#d6c8bc"},
					),
				},
			),
		),
	)
	return parse_value(&style)
}

// `style`, parsed. Returns memory from `context.allocator`; free it with
// `mln_style.style_destroy`.
@(private = "file", require_results)
parse_value :: proc(style: ^serde_json.Value) -> mln_style.Style {
	json_ := serde_json.to_string(style^)
	defer delete(json_)
	return micro_parse_style(json_, "the style parses")
}

@(private = "file")
lay_out :: proc(bench: ^Bench, $layer_type: string, tile: Street_Tile) {
	run_layout(bench, loaded_liberty, proc(type_name: string) -> bool {return type_name == layer_type}, tile)
}

@(private = "file")
run_layout :: proc(
	bench: ^Bench,
	style: proc(fixtures: ^Fixtures, allocator: runtime.Allocator) -> mln_style.Style,
	include: proc(type_name: string) -> bool,
	tile: Street_Tile,
) {
	when mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		layout: Street_Layout
		{
			style_ := style(&fixtures, context.allocator)
			defer mln_style.style_destroy(&style_)
			layout = street_layout_make(&fixtures, &style_, include, tile.id.z, tile.id.x, tile.id.y)
		}
		defer street_layout_destroy(&layout)
		Result :: struct {
			value: mln_engine.Laid_Out,
			err:   mln_style.Error,
		}
		for _ in 0 ..< tile.repeats {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			laid_out := bench_measure(bench, proc(captures: ^Street_Layout) -> (result: Result) {
					result.value, result.err = mln_engine.tile_layout_run(&captures.job, street_layout_data(captures))
					return
				}, &layout)
			micro_ensure(laid_out.err)
			defer mln_engine.laid_out_destroy(&laid_out.value)
			ensure(mln_engine.laid_out_buckets(&laid_out.value) > 0, "the tile has features for the layers")
		}
		bench_per(bench, "tile", tile.repeats)
	}
}

@(private = "file")
lay_out_cut :: proc(bench: ^Bench, tile: Street_Tile) {
	when mln_engine.FEATURE_BENCH {
		DZ :: u8(2)
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		z, x, y := tile.id.z, tile.id.x, tile.id.y
		Job :: struct {
			layout: mln_engine.Tile_Layout, // Owned.
			cut:    mln_engine.Cut,
		}
		Env :: struct {
			bytes: ^mln_wire.Shared_Bytes, // Strong.
			jobs:  [dynamic]Job, // Owned.
		}
		// The data of the whole street tile, which the cut tiles share. Returns
		// a strong reference.
		ancestor_create :: proc(bytes_: ^mln_wire.Shared_Bytes) -> ^mln_engine.Ancestor {
			return support.arc_create(
				mln_engine.ancestor_make(tile_data(.Street, bytes_)),
				mln_engine.ancestor_destroy,
			)
		}
		cut_data :: proc(ancestor: ^mln_engine.Ancestor, cut: mln_engine.Cut) -> mln_engine.Tile_Tile_Data {
			return support.arc_create(
				mln_engine.cut_data_make(support.arc_clone(ancestor), cut),
				mln_engine.cut_data_destroy,
			)
		}
		env := Env {
			bytes = tile_bytes(&fixtures, .Street, z, x, y),
		}
		defer support.arc_release(env.bytes)
		env.jobs = make([dynamic]Job)
		defer {
			for &job in env.jobs {
				mln_engine.tile_layout_destroy(&job.layout)
			}
			delete(env.jobs)
		}
		{
			style := liberty_with_points(&fixtures)
			defer mln_style.style_destroy(&style)
			ancestor := ancestor_create(env.bytes)
			defer support.arc_release(ancestor)
			side := u32(1) << DZ
			for index_ in 0 ..< side * side {
				id := Street_Tile_Id{z + DZ, (x << DZ) + index_ % side, (y << DZ) + index_ / side}
				cut, deeper := mln_engine.cut_of(mln_style.canonical_tile_id_make(id.z, id.x, id.y), z)
				ensure(deeper, "a deeper tile")
				data := cut_data(ancestor, cut)
				defer mln_engine.tile_tile_data_destroy(&data)
				registry_ := mln_builtins.registry()
				defer support.arc_release(registry_)
				job, err := mln_engine.tile_layout_make(
					registry_,
					&style,
					"openmaptiles",
					proc(type_name: string) -> bool {return true},
					id.z,
					id.x,
					id.y,
					&data,
					micro_load,
					&fixtures,
				)
				micro_ensure(err)
				append(&env.jobs, Job{job, cut})
			}
		}
		Result :: struct {
			value: mln_engine.Laid_Out,
			err:   mln_style.Error,
		}
		for _ in 0 ..< tile.repeats {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			laid_out := bench_measure(bench, proc(captures: ^Env) -> [dynamic]Result {
					ancestor := ancestor_create(captures.bytes)
					defer support.arc_release(ancestor)
					results := make([dynamic]Result, 0, len(captures.jobs))
					for &job in captures.jobs {
						result: Result
						result.value, result.err = mln_engine.tile_layout_run(&job.layout, cut_data(ancestor, job.cut))
						append(&results, result)
					}
					return results
				}, &env)
			defer delete(laid_out)
			for &result in laid_out {
				micro_ensure(result.err)
				ensure(mln_engine.laid_out_buckets(&result.value) > 0, "the tile has features for the layers")
				mln_engine.laid_out_destroy(&result.value)
			}
		}
		bench_per(bench, "tile", tile.repeats * u64(len(env.jobs)))
	}
}
