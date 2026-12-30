package mln_tools_bench

import "base:runtime"

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import mln_bench_workload "mln:tools/bench/workload"

// Text, as the labels of a city written in Japanese script need it: the
// glyph ranges of a style's font parsed, the glyphs that a font face draws
// turned into signed distance fields, and labels shaped into lines of
// positioned glyphs.
//
// The scenarios read the labels of a tile of the Tokyo tiles as Liberty
// writes them: a place's or a road's name in Latin script, then in
// Japanese, on a line of its own for a place.

@(private, rodata)
text_scenarios := [?]Scenario {
	{
		name = "micro/text/glyph-ranges/small",
		kind = .Micro,
		question = "What does parsing 7 glyph ranges, those of a tile's labels in Latin script, cost?",
		run = glyph_ranges_small,
	},
	{
		name = "micro/text/glyph-ranges/large",
		kind = .Micro,
		question = "What does parsing 99 glyph ranges, those of a tile's labels in Japanese script, cost?",
		run = glyph_ranges_large,
	},
	{
		name = "micro/text/glyph-sdf/sparse",
		kind = .Micro,
		question = "What does drawing a sparse tile's Japanese glyphs from a font, as distance fields, cost?",
		run = glyph_sdf_sparse,
	},
	{
		name = "micro/text/glyph-sdf/dense",
		kind = .Micro,
		question = "What does drawing a dense tile's Japanese glyphs from a font, as distance fields, cost?",
		run = glyph_sdf_dense,
	},
	{
		name = "micro/text/font-shape/sparse",
		kind = .Micro,
		question = "What does shaping a sparse tile's Japanese labels with a font face cost?",
		run = font_shape_sparse,
	},
	{
		name = "micro/text/font-shape/dense",
		kind = .Micro,
		question = "What does shaping a dense tile's Japanese labels with a font face cost?",
		run = font_shape_dense,
	},
	{
		name = "micro/text/shape/sparse",
		kind = .Micro,
		question = "What does shaping a sparse tile's labels into lines of glyphs cost?",
		run = shape_sparse,
	},
	{
		name = "micro/text/shape/dense",
		kind = .Micro,
		question = "What does shaping a dense tile's labels into lines of glyphs cost?",
		run = shape_dense,
	},
}

// A tile whose labels a text scenario reads.
@(private = "file")
Label_Tile :: struct {
	tiles: mln_bench_workload.Tiles,
	id:    Street_Tile_Id,
}

// A tile of a city's overview: 12/3638/1612, central and eastern Tokyo at
// zoom 12, whose 518 labels name its districts, stations, rivers and main
// roads, with 357 Japanese glyphs.
@(private = "file")
SPARSE :: Label_Tile {
	tiles = .Cjk,
	id    = {12, 3638, 1612},
}

// The Tokyo tile with the most labels: 14/14553/6450, Akihabara and Ueno,
// whose 12,371 labels are mostly the names of shops, restaurants and
// other points of interest, with 1,772 Japanese glyphs.
@(private = "file")
DENSE :: Label_Tile {
	tiles = .Cjk,
	id    = {14, 14553, 6450},
}

// The street tile with the most features (`STREET_DENSE`), whose 3,093
// labels are in Latin script.
@(private = "file")
LATIN :: Label_Tile {
	tiles = .Street,
	id    = STREET_DENSE.id,
}

// A source layer whose features have labels, and what separates the scripts of a name.
@(private = "file")
Labelled_Layer :: struct {
	source_layer: string,
	separator:    string,
}

// The source layers whose features Liberty labels, and what its text
// puts between a name's Latin and Japanese forms: a line break for a point,
// a space along a line.
@(private = "file")
LABELLED :: [4]Labelled_Layer{{"place", "\n"}, {"poi", "\n"}, {"water_name", "\n"}, {"transportation_name", " "}}

// The font stack of Liberty's labels.
@(private = "file")
FONT :: "Noto Sans Regular"

// A label, as characters, and its name in Japanese script alone, when it
// has one. Free it with `label_destroy`.
@(private = "file")
Label :: struct {
	text:     []rune, // Owned.
	japanese: Maybe([]rune), // Owned.
}

@(private = "file")
label_destroy :: proc(self: ^Label, allocator: runtime.Allocator) {
	delete(self.text, allocator)
	if japanese, ok := self.japanese.?; ok {
		delete(japanese, allocator)
	}
	self^ = {}
}

// The labels of `tile`'s features, as Liberty's text writes them: a name
// in Latin and Japanese script has both, the Latin first; another has its
// name.
//
// Returns memory from `allocator`; free each with `label_destroy`, then the
// array.
@(private = "file", require_results)
labels :: proc(fixtures: ^Fixtures, tile: Label_Tile, allocator := context.allocator) -> [dynamic]Label {
	bytes_ := tile_bytes(fixtures, tile.tiles, tile.id.z, tile.id.x, tile.id.y, allocator)
	data := tile_data(tile.tiles, bytes_, allocator)
	support.arc_release(bytes_)
	defer mln_engine.tile_tile_data_destroy(&data)
	// The feature's value of `key`, if it is text.
	text_value :: proc(
		feature: ^mln_engine.Tile_Data_Feature,
		key: string,
		allocator: runtime.Allocator,
	) -> (
		text: string,
		ok: bool,
	) {
		value := mln_style.geometry_tile_feature_value(&feature.geometry_tile_feature, key, allocator) or_return
		if text, ok = value.(string); !ok {
			mln_style.feature_value_destroy(&value, allocator)
		}
		return text, ok
	}
	found := make([dynamic]Label, allocator)
	for labelled in LABELLED {
		name, separator := labelled.source_layer, labelled.separator
		layer, ok, err := mln_engine.tile_tile_data_layer(&data, name, allocator)
		fmt.ensuref(err == nil, "a tile that decodes: %v", err)
		if !ok {
			continue
		}
		defer mln_engine.tile_layer_destroy(&layer)
		for index_ in 0 ..< mln_engine.tile_layer_len(&layer) {
			feature, feature_err := mln_engine.tile_layer_feature(&layer, index_, allocator)
			fmt.ensuref(feature_err == nil, "a feature that decodes: %v", feature_err)
			defer mln_engine.tile_data_feature_destroy(&feature)
			japanese, is_japanese := text_value(&feature, "name:nonlatin", allocator)
			defer if is_japanese {
				delete(japanese, allocator)
			}
			latin, is_latin := text_value(&feature, "name:latin", allocator)
			defer if is_latin {
				delete(latin, allocator)
			}
			text: string
			if is_japanese && is_latin {
				text = strings.concatenate({latin, separator, japanese}, allocator)
			} else {
				named: bool
				if text, named = text_value(&feature, "name_en", allocator); !named {
					text = text_value(&feature, "name", allocator) or_continue
				}
			}
			defer delete(text, allocator)
			label := Label {
				text = utf8.string_to_runes(text, allocator),
			}
			if is_japanese {
				label.japanese = utf8.string_to_runes(japanese, allocator)
			}
			append(&found, label)
		}
	}
	return found
}

// Destroys each label and the array, and leaves nil.
@(private = "file")
labels_destroy :: proc(list: ^[dynamic]Label) {
	support.destroy_all(list[:], label_destroy, list.allocator)
	delete(list^)
	list^ = nil
}

// The glyph ranges of `FONT` that `labels` need.
//
// Returns memory from `allocator`; free it with `mln_style.sorted_set_destroy`.
@(private = "file", require_results)
glyph_ranges :: proc(labels: []Label, allocator := context.allocator) -> mln_style.Sorted_Set(mln_engine.Glyph_Range) {
	ranges := mln_style.sorted_set_make(mln_engine.Glyph_Range, nil, mln_engine.glyph_range_cmp, allocator)
	for label in labels {
		for c in label.text {
			if glyph, ok := mln_engine.glyph_id_from_char(c); ok {
				mln_style.sorted_set_insert(&ranges, mln_engine.glyph_range(glyph))
			}
		}
	}
	return ranges
}

// The snapshot's path of `range` of `FONT`.
//
// Returns memory from `allocator`.
@(private = "file", require_results)
range_path :: proc(range: mln_engine.Glyph_Range, allocator := context.allocator) -> string {
	return fmt.aprintf("glyphs/%s/%d-%d.pbf", FONT, range.first, range.second, allocator = allocator)
}

// The glyph ranges of the style's font that the labels of the densest
// street tile need (`LATIN`), 7 ranges of Latin script and punctuation,
// 0.9 MB: their glyph PBFs parsed into glyphs, each with its metrics and
// its distance field, as a renderer parses each range that a tile's labels
// ask for.
@(private = "file")
glyph_ranges_small :: proc(bench: ^Bench) {
	parse_glyph_ranges(bench, LATIN, 20)
}

// `glyph_ranges_small` for the labels of the densest Tokyo tile
// (`DENSE`): 99 ranges, most of them of Japanese script, 17 MB.
@(private = "file")
glyph_ranges_large :: proc(bench: ^Bench) {
	parse_glyph_ranges(bench, DENSE, 1)
}

// The glyphs of a glyph PBF, which must parse. Returns memory from
// `context.allocator`; free it with `glyphs_destroy`.
@(private = "file", require_results)
parse_glyphs :: proc(range: mln_engine.Glyph_Range, pbf: []u8) -> [dynamic]mln_engine.Glyph {
	glyphs, err := mln_engine.parse_glyph_pbf(range, pbf)
	fmt.ensuref(err == nil, "a glyph PBF: %v", err)
	return glyphs
}

// Destroys each glyph and the array, and leaves nil.
@(private = "file")
glyphs_destroy :: proc(list: ^[dynamic]mln_engine.Glyph) {
	support.destroy_all(list[:], mln_engine.glyph_destroy)
	delete(list^)
	list^ = nil
}

@(private = "file")
parse_glyph_ranges :: proc(bench: ^Bench, tile: Label_Tile, repeats: u64) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	Range :: struct {
		range: mln_engine.Glyph_Range,
		pbf:   [dynamic]u8, // Its glyph PBF. Owned.
	}
	ranges := make([dynamic]Range)
	defer {
		for range in ranges {
			delete(range.pbf)
		}
		delete(ranges)
	}
	{
		labels_ := labels(&fixtures, tile)
		defer labels_destroy(&labels_)
		needed := glyph_ranges(labels_[:])
		defer mln_style.sorted_set_destroy(&needed)
		for range in mln_style.sorted_set_iter(&needed) {
			append(&ranges, Range{range, micro_read(&fixtures, range_path(range, context.temp_allocator))})
		}
	}
	bytes_ := 0
	for range in ranges {
		bytes_ += len(range.pbf)
	}
	for _ in 0 ..< repeats {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		glyphs := bench_measure(bench, proc(env: ^[dynamic]Range) -> int {
				total := 0
				for range in env {
					glyphs := parse_glyphs(range.range, range.pbf[:])
					total += len(glyphs)
					glyphs_destroy(&glyphs)
				}
				return total
			}, &ranges)
		ensure(glyphs > 0, "the ranges have glyphs")
	}
	bench_per(bench, "kb", repeats * u64(bytes_ / 1024))
}

// The Japanese glyphs of the labels of a sparse tile of the Tokyo tiles
// (`SPARSE`), as a style whose font faces cover Japanese script draws
// them: each name in Japanese script shaped with Noto Sans JP to find its
// glyphs, then each glyph drawn once from the font's outline, as a bitmap
// of its coverage, and turned into a signed distance field. Only the
// drawing is measured.
@(private = "file")
glyph_sdf_sparse :: proc(bench: ^Bench) {
	glyph_sdf(bench, SPARSE, 4)
}

// `glyph_sdf_sparse` for the dense tile (`DENSE`).
@(private = "file")
glyph_sdf_dense :: proc(bench: ^Bench) {
	glyph_sdf(bench, DENSE, 1)
}

when mln_engine.FEATURE_FONT_FACE_SHAPER {
	// A shaper of the snapshot's Noto Sans JP, as the font face 1. A strong
	// reference; release it with `support.arc_release`.
	@(private = "file", require_results)
	noto_sans_jp :: proc(fixtures: ^Fixtures) -> ^mln_engine.Shaper {
		face := mln_engine.Glyph_Font(1)
		file := micro_read(fixtures, "fonts/NotoSansJP-Regular.otf")
		shaper := mln_engine.shaper_create(face, mln_engine.font_data_from_dynamic(file))
		ensure(mln_engine.shaper_valid(shaper), "Noto Sans JP opens")
		return shaper
	}
}

@(private = "file")
glyph_sdf :: proc(bench: ^Bench, tile: Label_Tile, repeats: u64) {
	when mln_engine.FEATURE_FONT_FACE_SHAPER {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		Env :: struct {
			shaper: ^mln_engine.Shaper, // Strong.
			glyphs: mln_style.Sorted_Set(mln_engine.Glyph_ID), // Owned.
		}
		env := Env {
			shaper = noto_sans_jp(&fixtures),
		}
		defer support.arc_release(env.shaper)
		env.glyphs = mln_style.sorted_set_make(mln_engine.Glyph_ID, nil, mln_engine.glyph_id_cmp)
		defer mln_style.sorted_set_destroy(&env.glyphs)
		{
			labels_ := labels(&fixtures, tile)
			defer labels_destroy(&labels_)
			for label in labels_ {
				japanese := label.japanese.? or_continue
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				shaped := mln_engine.shaped_text_default()
				defer mln_engine.shaped_text_destroy(&shaped)
				mln_engine.shaper_shape(env.shaper, japanese, .Left_To_Right, nil, &shaped)
				for glyph in shaped.glyphs {
					mln_style.sorted_set_insert(&env.glyphs, glyph.id)
				}
			}
		}
		for _ in 0 ..< repeats {
			bench_measure(bench, proc(captures: ^Env) {
					for glyph in mln_style.sorted_set_iter(&captures.glyphs) {
						runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
						drawn := mln_engine.shaper_rasterize_glyph(captures.shaper, glyph)
						defer mln_engine.glyph_destroy(&drawn)
						coverage := (&drawn.bitmap.(mln_style.Alpha_Image)) or_continue
						field := mln_engine.transform_raster_to_sdf(coverage, 8.0, 0.25)
						black_box(&field)
						mln_style.bitmap_image_destroy(&field)
					}
				}, &env)
		}
		bench_per(bench, "glyph", repeats * u64(mln_style.sorted_set_len(&env.glyphs)))
	}
}

// The Japanese names of a sparse Tokyo tile (`SPARSE`), shaped through
// HarfRust with Noto Sans JP, as `mln_engine.Glyph_Store` shapes font-face text.
@(private = "file")
font_shape_sparse :: proc(bench: ^Bench) {
	font_shape(bench, SPARSE, 20)
}

// `font_shape_sparse` for the dense Tokyo tile (`DENSE`).
@(private = "file")
font_shape_dense :: proc(bench: ^Bench) {
	font_shape(bench, DENSE, 2)
}

@(private = "file")
font_shape :: proc(bench: ^Bench, tile: Label_Tile, repeats: u64) {
	when mln_engine.FEATURE_FONT_FACE_SHAPER {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		Env :: struct {
			shaper: ^mln_engine.Shaper, // Strong.
			texts:  [dynamic][]rune, // Owned.
		}
		env := Env {
			shaper = noto_sans_jp(&fixtures),
		}
		defer support.arc_release(env.shaper)
		env.texts = make([dynamic][]rune)
		defer {
			for text in env.texts {
				delete(text, context.allocator)
			}
			delete(env.texts)
		}
		{
			labels_ := labels(&fixtures, tile)
			defer labels_destroy(&labels_)
			for &label in labels_ {
				if japanese, ok := label.japanese.?; ok {
					append(&env.texts, japanese)
					label.japanese = nil // Moved.
				}
			}
		}
		ensure(len(env.texts) > 0, "the tile has Japanese labels")
		for _ in 0 ..< repeats {
			glyphs := bench_measure(bench, proc(captures: ^Env) -> int {
					total := 0
					for text in captures.texts {
						runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
						shaped := mln_engine.shaped_text_default()
						defer mln_engine.shaped_text_destroy(&shaped)
						mln_engine.shaper_shape(captures.shaper, text, .Left_To_Right, nil, &shaped)
						total += len(shaped.glyphs)
					}
					return black_box(total)
				}, &env)
			ensure(glyphs > 0, "the labels shape to glyphs")
		}
		bench_per(bench, "label", repeats * u64(len(env.texts)))
	}
}

// The labels of a sparse tile of the Tokyo tiles (`SPARSE`), each
// shaped as Liberty's labels of points of interest are: their text split
// into lines no wider than 9 ems, ordered for display, each glyph placed
// from its advance, the lines centered under the point. The glyphs'
// metrics come from the style's glyph ranges, parsed beforehand.
@(private = "file")
shape_sparse :: proc(bench: ^Bench) {
	shape(bench, SPARSE, 10)
}

// `shape_sparse` for the dense tile (`DENSE`).
@(private = "file")
shape_dense :: proc(bench: ^Bench) {
	shape(bench, DENSE, 1)
}

// Liberty's text size of points of interest, in pixels.
@(private = "file")
TEXT_SIZE :: f32(12.0)

@(private = "file")
shape :: proc(bench: ^Bench, tile: Label_Tile, repeats: u64) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	labels_ := labels(&fixtures, tile)
	defer labels_destroy(&labels_)
	font_stack := make(mln_engine.Font_Stack, 0, 1)
	append(&font_stack, strings.clone(FONT))
	Env :: struct {
		texts:     [dynamic]mln_engine.Tagged_String, // Owned.
		options:   mln_engine.Shaping_Options,
		positions: mln_engine.Glyph_Positions, // Owned.
		images:    mln_engine.Image_Positions, // Owned.
	}
	env: Env
	env.positions = mln_engine.glyph_positions_default()
	defer mln_engine.glyph_positions_destroy(&env.positions)
	{
		font_positions := mln_engine.glyph_positions_stack_default()
		ranges := glyph_ranges(labels_[:])
		defer mln_style.sorted_set_destroy(&ranges)
		for range in mln_style.sorted_set_iter(&ranges) {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			pbf := micro_read(&fixtures, range_path(range, context.temp_allocator))
			defer delete(pbf)
			glyphs := parse_glyphs(range, pbf[:])
			defer glyphs_destroy(&glyphs)
			for &glyph in glyphs {
				mln_style.sorted_map_insert(
					&font_positions,
					glyph.id,
					mln_engine.Glyph_Position{metrics = mln_engine.glyph_metrics_layout(&glyph.metrics)},
				)
			}
		}
		mln_style.sorted_map_insert(&env.positions.glyphs, mln_engine.font_stack_hash(&font_stack), font_positions)
	}
	section := mln_engine.section_options_make(1.0, font_stack, mln_engine.Glyph_Font_Font_PBF, nil)
	defer mln_engine.section_options_destroy(&section)
	env.texts = make([dynamic]mln_engine.Tagged_String, 0, len(labels_))
	defer {
		support.destroy_list(&env.texts, mln_engine.tagged_string_destroy)
	}
	for label in labels_ {
		append(
			&env.texts,
			mln_engine.tagged_string_make(
				slice.clone_to_dynamic(label.text),
				mln_engine.section_options_clone(&section),
			),
		)
	}
	env.images = make(mln_engine.Image_Positions)
	defer mln_engine.image_positions_destroy(&env.images)
	env.options = {
		max_width                = 9.0 * mln_engine.ONE_EM,
		line_height              = 1.2 * mln_engine.ONE_EM,
		anchor                   = .Top,
		justify                  = .Center,
		spacing                  = 0.0,
		offset                   = {0.0, 0.6 * mln_engine.ONE_EM},
		writing_mode             = .Horizontal,
		allow_vertical_placement = false,
		text_size                = TEXT_SIZE,
		text_size_at_bucket_zoom = TEXT_SIZE,
	}

	for _ in 0 ..< repeats {
		lines := bench_measure(bench, proc(captures: ^Env) -> int {
				total := 0
				for &text in captures.texts {
					runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
					shaping := mln_engine.shape_text(&text, &captures.options, &captures.positions, &captures.images)
					total += len(shaping.lines)
					mln_engine.shaping_destroy(&shaping)
				}
				return total
			}, &env)
		ensure(lines >= len(env.texts), "each label has a line")
	}
	bench_per(bench, "label", repeats * u64(len(env.texts)))
}
