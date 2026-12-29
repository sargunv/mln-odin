package mln_tools_bench

// Tiles rendered as a tile server renders them: one map in tile mode and
// its renderer, reused for each tile, drawing tiles it hasn't drawn
// before as still images and reading them back.

// feature: bench
@(require) import mln_engine "mln:engine"
import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"
// feature: bench
@(require) import mln_bench_workload "mln:tools/bench/workload"

@(private, rodata)
tile_server_scenarios := [?]Scenario {
	{
		name = "macro/tile-server/street",
		kind = .Macro,
		question = "What does a tile server's renderer spend on each new tile of a city, from zoom 7 to 14?",
		run = street,
	},
}

// A tile mode map shows exactly one 512-pixel tile.
@(private = "file")
TILE :: mln_style.Size {
	width  = 512,
	height = 512,
}

// A zoom, and its tiles' offsets.
@(private = "file")
Zoom_Tiles :: struct {
	zoom:    u8,
	offsets: [][2]u32, // A constant.
}

// The tiles each zoom renders, as offsets from the tile holding the street
// tiles' center: a 2 x 2 block at the last zoom, where a server gets the
// most requests, two at the two before, and one at each other zoom.
@(private = "file", rodata)
catalog_tiles := [?]Zoom_Tiles {
	{7, {{0, 0}}},
	{8, {{0, 0}}},
	{9, {{0, 0}}},
	{10, {{0, 0}}},
	{11, {{0, 0}}},
	{12, {{0, 0}, {1, 0}}},
	{13, {{0, 0}, {1, 0}}},
	{14, {{0, 0}, {1, 0}, {0, 1}, {1, 1}}},
}

// The question: what does rendering one new tile of central San Francisco
// cost a renderer that has the style loaded and has drawn other tiles?
// One measured unit is one tile: moving the map to it, laying out its
// source tile, placing its symbols, drawing it and reading its pixels
// back. Thirteen tiles of zooms 7 to 14 run; the style, its sprite and a
// first tile load before.
@(private = "file")
street :: proc(bench: ^Bench) {
	when ODIN_TEST || mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		center := mln_bench_workload.snapshot_area_center(&fixtures, .Street)
		camera :: proc(z: u8, x, y: u32) -> mln_engine.Camera_Options {
			return {center = mln_bench_workload.tile_center(z, x, y), zoom = f64(z)}
		}
		Tile :: struct {
			z:    u8,
			x, y: u32,
		}
		tiles := make([dynamic]Tile)
		defer delete(tiles)
		for entry in catalog_tiles {
			z := entry.zoom
			x, y := mln_bench_workload.tile_at(z, center)
			for offset in entry.offsets {
				append(&tiles, Tile{z, x + offset[0], y + offset[1]})
			}
		}

		// A server's renderer has its style loaded: a tile of zoom 6, which
		// the measured tiles don't reuse.
		x, y := mln_bench_workload.tile_at(6, center)
		style := macro_value(mln_bench_workload.snapshot_style(&fixtures, .Street))
		defer delete(style)
		Env :: struct {
			map_: Headless_Map, // Owned.
			tile: Tile,
		}
		env: Env
		first := camera(6, x, y)
		env.map_ = headless_map_open(bench, &fixtures, TILE, .Tile, style, &first)
		defer headless_map_destroy(&env.map_)
		still := headless_map_render_still(&env.map_)
		mln_style.bitmap_image_destroy(&still)

		image: Maybe(mln_style.Premultiplied_Image) // Owned.
		defer if last, ok := &image.?; ok {
			mln_style.bitmap_image_destroy(last)
		}
		for tile in tiles {
			env.tile = tile
			rendered := bench_measure(bench, proc(env: ^Env) -> mln_style.Premultiplied_Image {
					at := camera(env.tile.z, env.tile.x, env.tile.y)
					headless_map_jump(&env.map_, &at)
					return headless_map_render_still(&env.map_)
				}, &env)
			if last, ok := &image.?; ok {
				mln_style.bitmap_image_destroy(last)
			}
			image = rendered
		}
		bench_per_part(bench, "tile")
		bench_bytes(bench, "gpu_buffers", headless_map_gpu_buffer_bytes(&env.map_))
		if path, asked := bench.image.?; asked {
			if last, ok := &image.?; ok {
				save_png(last, path)
			}
		}
	}
}
