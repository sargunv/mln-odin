package mln_tools_bench

import "core:fmt"
import "core:sync"

import mln_builtins "mln:builtins"
import mln_style "mln:style"
import "mln:support"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"
import mln_bench_workload "mln:tools/bench/workload"

// GeoJSON as a GeoJSON source takes it: its text parsed, and the data that
// the source cuts its tiles from built and cut.

@(private, rodata)
geojson_scenarios := [?]Scenario {
	{
		name = "micro/geojson/parse/small",
		kind = .Micro,
		question = "What does parsing GeoJSON text of 1.5 MB cost?",
		run = parse_small,
	},
	{
		name = "micro/geojson/parse/large",
		kind = .Micro,
		question = "What does parsing GeoJSON text of 13 MB cost?",
		run = parse_large,
	},
	{
		name = "micro/geojson/cut/small",
		kind = .Micro,
		question = "What does cutting the world's tiles of zooms 0 to 4 from 33 countries' borders cost?",
		run = cut_small,
	},
	{
		name = "micro/geojson/cut/large",
		kind = .Micro,
		question = "What does cutting the world's tiles of zooms 0 to 4 from 258 countries' borders cost?",
		run = cut_large,
	},
}

// The small input keeps every eighth of the countries.
@(private = "file")
SMALL :: int(8)

// Natural Earth's countries at 1:10m, or every `every`th of them, as
// GeoJSON text.
//
// Returns memory from `allocator`.
@(private = "file", require_results)
countries :: proc(fixtures: ^Fixtures, every: int, allocator := context.allocator) -> []u8 {
	text := micro_read(fixtures, mln_bench_workload.COUNTRIES, allocator)
	if every == 1 {
		return text[:]
	}
	defer delete(text)
	collection, err := serde_json.from_slice(text[:], allocator)
	if err != nil {
		fmt.panicf("the countries are JSON: %s", serde_json.error_text(err))
	}
	defer serde_json.value_destroy(&collection, allocator)
	all, ok := serde_json.value_index(collection, "features").(serde_json.Array)
	ensure(ok, "a feature collection")
	features := make(serde_json.Array, allocator)
	for i := 0; i < len(all); i += every {
		append(&features, serde_json.value_clone(all[i], allocator))
	}
	micro_set(&collection, "features", features, allocator)
	return transmute([]u8)serde_json.to_string(collection, allocator)
}

// Every eighth of Natural Earth's countries, their borders at 1:10m, as
// the text an application gives a GeoJSON source: parsed into GeoJSON
// values, as the runtime does before the source builds its data.
@(private = "file")
parse_small :: proc(bench: ^Bench) {
	parse(bench, SMALL)
}

// `parse_small` with every country.
@(private = "file")
parse_large :: proc(bench: ^Bench) {
	parse(bench, 1)
}

@(private = "file")
parse :: proc(bench: ^Bench, every: int) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	bytes_ := countries(&fixtures, every)
	defer delete(bytes_, context.allocator)
	_, valid := support.utf8_validate(bytes_)
	ensure(valid, "UTF-8")
	text := string(bytes_)
	geojson_ := bench_measure(bench, proc(env: ^string) -> geojson.Geo_Json {
			geojson_, err := mln_builtins.parse_geojson(black_box(env^))
			micro_expect(err, "GeoJSON")
			return geojson_
		}, &text)
	black_box(&geojson_)
	geojson.geo_json_destroy(&geojson_)
	bench_per(bench, "kb", u64(len(text) / 1024))
}

// The tiles cut: every tile of zooms 0 to 4, those that a view of the
// whole world asks a source for.
@(private = "file")
MAX_ZOOM :: u8(4)

// Every eighth of Natural Earth's countries, as GeoJSON values: the data a
// GeoJSON source with the default options builds from them (the features
// converted, projected, simplified and indexed), and every tile of zooms 0
// to 4 cut from it, as the source's tiles ask for them.
@(private = "file")
cut_small :: proc(bench: ^Bench) {
	cut(bench, SMALL)
}

// `cut_small` with every country.
@(private = "file")
cut_large :: proc(bench: ^Bench) {
	cut(bench, 1)
}

@(private = "file")
cut :: proc(bench: ^Bench, every: int) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	bytes_ := countries(&fixtures, every)
	defer delete(bytes_, context.allocator)
	_, valid := support.utf8_validate(bytes_)
	ensure(valid, "UTF-8")
	text := string(bytes_)
	Env :: struct {
		geojson:  geojson.Geo_Json, // Owned, until the measured part takes it over.
		options:  ^mln_style.Geo_JSON_Options, // Strong.
		tiles:    [dynamic]mln_style.Canonical_Tile_ID, // Owned.
		features: int, // atomic
	}
	env: Env
	err: mln_style.Error
	env.geojson, err = mln_builtins.parse_geojson(text)
	micro_expect(err, "GeoJSON")
	env.options = mln_style.geo_json_options_default_options()
	defer support.arc_release(env.options)
	env.tiles = make([dynamic]mln_style.Canonical_Tile_ID)
	defer delete(env.tiles)
	for z in 0 ..= MAX_ZOOM {
		for x in 0 ..< u32(1) << z {
			for y in 0 ..< u32(1) << z {
				append(&env.tiles, mln_style.canonical_tile_id_make(z, x, y))
			}
		}
	}
	data := bench_measure(bench, proc(captures: ^Env) -> ^mln_builtins.Geo_JSON_Data {
			geojson_ := captures.geojson
			captures.geojson = {}
			data, data_err := mln_builtins.create_geojson_data(geojson_, captures.options)
			micro_expect(data_err, "GeoJSON data")
			for id in captures.tiles {
				tile := mln_builtins.geo_json_data_tile(data, id)
				sync.atomic_add_explicit(&captures.features, len(tile.geo_json_features), .Relaxed)
				black_box(&tile)
				support.arc_release(tile)
			}
			return data
		}, &env)
	ensure(sync.atomic_load_explicit(&env.features, .Relaxed) > len(env.tiles), "the tiles hold the countries")
	mln_builtins.geo_json_data_release(data)
	bench_per(bench, "kb", u64(len(text) / 1024))
}
