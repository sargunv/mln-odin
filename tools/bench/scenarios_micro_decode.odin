package mln_tools_bench

import "base:runtime"

import "core:fmt"
import "core:math"
import "core:strings"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"
import mln_bench_workload "mln:tools/bench/workload"
import mln_wire "mln:wire"

// Tiles and images decoded: vector tiles, MVT and MLT, as a layout reads
// them, each source layer that the style's layers draw, its features, the
// filters that select them, and the geometry of those selected; and images,
// WebP and PNG, as a tile worker or the style loader decodes them.

@(private, rodata)
decode_scenarios := [?]Scenario {
	{
		name = "micro/decode/mvt/sparse",
		kind = .Micro,
		question = "What does decoding a sparse MVT tile cost, its features selected by a style's filters?",
		run = mvt_sparse,
	},
	{
		name = "micro/decode/mvt/dense",
		kind = .Micro,
		question = "What does decoding a dense MVT tile cost, its features selected by a style's filters?",
		run = mvt_dense,
	},
	{
		name = "micro/decode/mlt/sparse",
		kind = .Micro,
		question = "What does decoding a sparse MLT tile cost, its features selected by a style's filters?",
		run = mlt_sparse,
	},
	{
		name = "micro/decode/mlt/dense",
		kind = .Micro,
		question = "What does decoding a dense MLT tile cost, its features selected by a style's filters?",
		run = mlt_dense,
	},
	{
		name = "micro/decode/webp/terrain",
		kind = .Micro,
		question = "What does decoding a DEM tile's WebP image cost?",
		run = webp_terrain,
	},
	{
		name = "micro/decode/png/sprite",
		kind = .Micro,
		question = "What does decoding a style's sprite sheet, a PNG image, cost?",
		run = png_sprite,
	},
}

// The sparse street tile (`SPARSE`) as MVT, decoded from its bytes: for
// each source layer that Liberty's visible layers of zoom 14 draw, every
// feature, the filters of those layers evaluated on it, and the geometry
// of each feature that one selects.
@(private = "file")
mvt_sparse :: proc(bench: ^Bench) {
	decode(bench, .Street, SPARSE)
}

// `mvt_sparse` for the dense tile (`DENSE`).
@(private = "file")
mvt_dense :: proc(bench: ^Bench) {
	decode(bench, .Street, DENSE)
}

// `mvt_sparse` for the same tile as MLT.
@(private = "file")
mlt_sparse :: proc(bench: ^Bench) {
	decode(bench, .Street_Mlt, SPARSE)
}

// `mvt_dense` for the same tile as MLT.
@(private = "file")
mlt_dense :: proc(bench: ^Bench) {
	decode(bench, .Street_Mlt, DENSE)
}

// The terrain tiles of zoom 12, the set's highest, over its area: 654 to
// 655 by 1582 to 1584, central San Francisco's hills and the bay's shore,
// Terrarium-encoded WebP images of 512 pixels. Each is decoded from its
// bytes as a DEM tile's job decodes it, before reading its elevations.
@(private = "file")
webp_terrain :: proc(bench: ^Bench) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	images := make([dynamic][dynamic]u8)
	defer {
		for image in images {
			delete(image)
		}
		delete(images)
	}
	for x in u32(654) ..= 655 {
		for y in u32(1582) ..= 1584 {
			image, ok := fixtures_tile(&fixtures, .Terrain, 12, x, y)
			ensure(ok, "a terrain tile of the area")
			append(&images, image)
		}
	}
	decode_images(bench, images[:])
}

// Liberty's sprite sheets, of pixel ratios 1 and 2: RGBA PNG images of
// 512 by 263 and 1024 by 526 pixels, each decoded from its bytes as the
// style loader decodes it, before cutting it into the style's images.
@(private = "file")
png_sprite :: proc(bench: ^Bench) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	path: string
	defer delete(path)
	{
		style := micro_style_value(&fixtures, .Street)
		defer serde_json.value_destroy(&style)
		sprite, ok := serde_json.value_index(style, "sprite").(string)
		ensure(ok, "Liberty's sprite URL")
		path = asset_path(sprite)
	}
	images: [2][dynamic]u8
	defer for image in images {
		delete(image)
	}
	for ratio, i in ([2]string{"", "@2x"}) {
		images[i] = micro_read(&fixtures, fmt.tprintf("%s%s.png", path, ratio))
	}
	decode_images(bench, images[:])
}

// Decodes each of `images`, a measured part each.
@(private = "file")
decode_images :: proc(bench: ^Bench, images: [][dynamic]u8) {
	for &bytes_ in images {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		image := bench_measure(bench, proc(env: ^[dynamic]u8) -> mln_style.Premultiplied_Image {
				image, err := mln_engine.decode_image(env[:])
				micro_expect(err, "an image that decodes")
				return image
			}, &bytes_)
		black_box(&image)
		mln_style.bitmap_image_destroy(&image)
	}
	bench_per(bench, "image", u64(len(images)))
}

@(private = "file")
decode :: proc(bench: ^Bench, tiles: mln_bench_workload.Tiles, tile: Street_Tile) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	Env :: struct {
		tiles:         mln_bench_workload.Tiles,
		bytes:         ^mln_wire.Shared_Bytes, // Strong.
		source_layers: [dynamic]Select_Source_Layer, // Owned.
		zoom:          f64,
	}
	env := Env {
		tiles = tiles,
		bytes = tile_bytes(&fixtures, tiles, tile.id.z, tile.id.x, tile.id.y),
		zoom  = f64(tile.id.z),
	}
	defer support.arc_release(env.bytes)
	zoom := env.zoom
	style := parse_liberty(&fixtures, 1)
	defer mln_style.style_destroy(&style)
	// Each source layer the style draws at the tile's zoom, with the
	// filters of its layers.
	env.source_layers = make([dynamic]Select_Source_Layer)
	defer {
		for &source_layer in env.source_layers {
			delete(source_layer.name)
			support.destroy_list(&source_layer.filters, mln_style.filter_destroy)
		}
		delete(env.source_layers)
	}
	it := mln_style.style_layers(&style)
	layers: for layer in mln_style.style_layers_next(&it) {
		drawn :=
			mln_style.layer_source_layer(layer) != "" &&
			mln_style.layer_visibility(layer) != .None &&
			zoom >= math.floor(mln_style.layer_min_zoom(layer)) &&
			zoom < math.ceil(mln_style.layer_max_zoom(layer))
		if !drawn {
			continue
		}
		filter := mln_style.layer_filter(layer)
		for &source_layer in env.source_layers {
			if source_layer.name == mln_style.layer_source_layer(layer) {
				append(&source_layer.filters, filter)
				continue layers
			}
		}
		source_layer := Select_Source_Layer {
			name    = strings.clone(mln_style.layer_source_layer(layer)),
			filters = make([dynamic]mln_style.Filter),
		}
		append(&source_layer.filters, filter)
		append(&env.source_layers, source_layer)
	}

	selected := 0
	for _ in 0 ..< tile.repeats {
		selected = bench_measure(bench, proc(captures: ^Env) -> int {
				bytes_ := support.arc_clone(captures.bytes)
				defer support.arc_release(bytes_)
				data := tile_data(captures.tiles, bytes_)
				defer mln_engine.tile_tile_data_destroy(&data)
				return select(&data, captures.source_layers[:], captures.zoom)
			}, &env)
	}
	ensure(selected > 0, "the filters select some of the tile's features")
	bench_per(bench, "tile", tile.repeats)
}

// A source layer that the style draws, with the filters of its layers.
@(private = "file")
Select_Source_Layer :: struct {
	name:    string, // Owned.
	filters: [dynamic]mln_style.Filter, // Owned.
}

// The features of `data` that any of their source layer's filters selects,
// each with its geometry decoded.
@(private = "file", require_results)
select :: proc(data: ^mln_engine.Tile_Tile_Data, source_layers: []Select_Source_Layer, zoom: f64) -> int {
	selected := 0
	for &source_layer in source_layers {
		layer, ok, err := mln_engine.tile_tile_data_layer(data, source_layer.name)
		fmt.ensuref(err == nil, "a tile that decodes: %v", err)
		if !ok {
			continue
		}
		defer mln_engine.tile_layer_destroy(&layer)
		for index_ in 0 ..< mln_engine.tile_layer_len(&layer) {
			// The feature's geometry is in temp memory.
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			feature, feature_err := mln_engine.tile_layer_feature(&layer, index_)
			fmt.ensuref(feature_err == nil, "a feature that decodes: %v", feature_err)
			defer mln_engine.tile_data_feature_destroy(&feature)
			context_ := mln_style.Evaluation_Context {
				zoom    = zoom,
				feature = &feature.geometry_tile_feature,
			}
			any_selects := false
			for &filter in source_layer.filters {
				if mln_style.filter_evaluate(&filter, &context_) {
					any_selects = true
					break
				}
			}
			if any_selects {
				geometry, geometry_err := mln_engine.tile_data_feature_geometry(&feature)
				fmt.ensuref(geometry_err == nil, "a geometry that decodes: %v", geometry_err)
				black_box(geometry)
				selected += 1
			}
		}
	}
	return selected
}
