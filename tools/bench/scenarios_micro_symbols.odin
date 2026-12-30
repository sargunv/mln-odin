package mln_tools_bench

// feature: bench
@(require) import "base:runtime"

// feature: bench
@(require) import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
// feature: bench
@(require) import mln_bench_workload "mln:tools/bench/workload"

// A street tile's labels and icons in a view, as a renderer finds which
// to show: the cross-tile index, which gives each symbol an id that holds
// across zooms, and the placement, which shows each symbol where it
// collides with none shown before it.
//
// The view is a map at zoom 15 that shows one whole street tile, 1,024
// pixels across: the street tiles stop at zoom 14, so the map shows that
// tile laid out at zoom 15, with the symbol layers that start there.
//
// Both stages are the renderer's, reached through its `bench` entry points
// (engine/bench.odin).

@(private, rodata)
symbols_scenarios := [?]Scenario {
	{
		name = "micro/symbols/index/sparse",
		kind = .Micro,
		question = "What does indexing a sparse tile's symbols across zooms cost, as the view zooms in on them?",
		run = index_sparse,
	},
	{
		name = "micro/symbols/index/dense",
		kind = .Micro,
		question = "What does indexing a dense tile's symbols across zooms cost, as the view zooms in on them?",
		run = index_dense,
	},
	{
		name = "micro/symbols/place/sparse",
		kind = .Micro,
		question = "What does placing a sparse tile's labels and icons cost, each where it collides with none shown?",
		run = place_sparse,
	},
	{
		name = "micro/symbols/place/dense",
		kind = .Micro,
		question = "What does placing a dense tile's labels and icons cost, each where it collides with none shown?",
		run = place_dense,
	},
}

// The zoom of the view.
@(private = "file")
ZOOM :: u8(15)

// The view's size: the street tile, 512 pixels at its zoom, at twice its
// size.
@(private = "file")
VIEW :: [2]u32{1024, 1024}

// The sparse street tile (`SPARSE`) as the view zooms in from 14 to 15:
// the cross-tile index holds the tile's symbols laid out at zoom 14, and
// takes them laid out at zoom 15. Each symbol at 15 takes the id of the
// same symbol at 14 if there is one, or a new one, and the symbols at 14
// drop out. Each run indexes both, from an empty index.
@(private = "file")
index_sparse :: proc(bench: ^Bench) {
	index(bench, SPARSE)
}

// `index_sparse` for the dense tile (`DENSE`).
@(private = "file")
index_dense :: proc(bench: ^Bench) {
	index(bench, DENSE)
}

@(private = "file")
index :: proc(bench: ^Bench, tile: Street_Tile) {
	when mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		style := loaded_liberty(&fixtures)
		defer mln_style.style_destroy(&style)
		before := lay_out(&fixtures, &style, tile, ZOOM - 1)
		defer mln_engine.laid_out_destroy(&before)
		after := lay_out(&fixtures, &style, tile, ZOOM)
		defer mln_engine.laid_out_destroy(&after)
		Env :: struct {
			repeats:    u64,
			zoomed_out: mln_builtins.Symbol_View, // Owned.
			zoomed_in:  mln_builtins.Symbol_View, // Owned.
		}
		env := Env {
			repeats    = tile.repeats,
			zoomed_out = view(&style, &before, tile, ZOOM - 1),
		}
		defer mln_builtins.symbol_view_destroy(&env.zoomed_out)
		env.zoomed_in = view(&style, &after, tile, ZOOM)
		defer mln_builtins.symbol_view_destroy(&env.zoomed_in)

		added := bench_measure(bench, proc(captures: ^Env) -> int {
				total := 0
				for _ in 0 ..< captures.repeats {
					runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
					symbols := mln_builtins.symbol_index_default()
					defer mln_builtins.symbol_index_destroy(&symbols)
					mln_builtins.symbol_view_index(&captures.zoomed_out, &symbols)
					total += mln_builtins.symbol_view_index(&captures.zoomed_in, &symbols)
				}
				return total
			}, &env)
		ensure(added > 0, "the tile has symbols")
		bench_per(bench, "tile", tile.repeats)
	}
}

// The sparse street tile's symbols, indexed, placed in the view, topmost
// layer first, after a placement that showed none, as a renderer places
// them when the view changes: each where its text and its icon collide
// with none placed before it, and the placement records how each fades.
@(private = "file")
place_sparse :: proc(bench: ^Bench) {
	place(bench, SPARSE)
}

// `place_sparse` for the dense tile.
@(private = "file")
place_dense :: proc(bench: ^Bench) {
	place(bench, DENSE)
}

// The placements of a tile for each time the layout scenarios lay it out.
// A placement's cost varies a little from one to the next, more than a
// layout's, so a run averages over more of them.
@(private = "file")
PLACEMENTS :: u64(4)

@(private = "file")
place :: proc(bench: ^Bench, tile: Street_Tile) {
	when mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		style := loaded_liberty(&fixtures)
		defer mln_style.style_destroy(&style)
		symbols := lay_out(&fixtures, &style, tile, ZOOM)
		defer mln_engine.laid_out_destroy(&symbols)
		Env :: struct {
			placements: u64,
			view:       mln_builtins.Symbol_View, // Owned.
		}
		env := Env {
			view = view(&style, &symbols, tile, ZOOM),
		}
		defer mln_builtins.symbol_view_destroy(&env.view)
		{
			index_ := mln_builtins.symbol_index_default()
			defer mln_builtins.symbol_index_destroy(&index_)
			mln_builtins.symbol_view_index(&env.view, &index_)
		}
		// The first placement marks the buckets as placed, once.
		shown := mln_builtins.symbol_view_place(&env.view)
		ensure(shown > 0, "the tile shows symbols")

		env.placements = tile.repeats * PLACEMENTS
		placed := bench_measure(bench, proc(captures: ^Env) -> [dynamic]int {
				placed := make([dynamic]int, 0, int(captures.placements))
				for _ in 0 ..< captures.placements {
					runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
					append(&placed, mln_builtins.symbol_view_place(&captures.view))
				}
				return placed
			}, &env)
		defer delete(placed)
		for count in placed {
			ensure(count == shown, "each placement shows the same symbols")
		}
		bench_per(bench, "tile", env.placements)
	}
}

when mln_engine.FEATURE_BENCH {
	// `tile` laid out by `style`'s symbol layers, shown at `zoom`.
	//
	// Returns memory from `allocator`; free it with
	// `mln_engine.laid_out_destroy`.
	@(private = "file", require_results)
	lay_out :: proc(
		fixtures: ^Fixtures,
		style: ^mln_style.Style,
		tile: Street_Tile,
		zoom: u8,
		allocator := context.allocator,
	) -> mln_engine.Laid_Out {
		layout := street_layout_shown_at(
			fixtures,
			style,
			proc(type_name: string) -> bool {return type_name == "symbol"},
			tile.id.z,
			tile.id.x,
			tile.id.y,
			zoom,
			allocator,
		)
		defer street_layout_destroy(&layout)
		return street_layout_run(&layout, allocator)
	}

	// The view of `symbols`, at `zoom`, centered on `tile`.
	//
	// Returns memory from `allocator`; free it with
	// `mln_builtins.symbol_view_destroy`, on the calling thread.
	@(private = "file", require_results)
	view :: proc(
		style: ^mln_style.Style,
		symbols: ^mln_engine.Laid_Out,
		tile: Street_Tile,
		zoom: u8,
		allocator := context.allocator,
	) -> mln_builtins.Symbol_View {
		state := mln_engine.transform_state_default(allocator)
		defer mln_engine.transform_state_destroy(&state)
		mln_engine.transform_state_set_size(&state, {VIEW.x, VIEW.y})
		center := mln_style.Unwrapped_Lat_Lng(mln_bench_workload.tile_center(tile.id.z, tile.id.x, tile.id.y))
		mln_engine.transform_state_set_lat_lng_zoom(&state, &center, f64(zoom))
		made, err := mln_builtins.symbol_view_make(
			"openmaptiles",
			{symbols},
			update(style, &state, allocator),
			allocator,
		)
		micro_ensure(err)
		return made
	}
}

// The update that a continuous map at pixel ratio 1 with `style` loaded
// gives its renderer for `state`'s view.
//
// Returns memory from `allocator`; free it with
// `mln_engine.update_parameters_destroy`.
@(private = "file", require_results)
update :: proc(
	style: ^mln_style.Style,
	state: ^mln_engine.Transform_State,
	allocator := context.allocator,
) -> mln_engine.Update_Parameters {
	return {
		style_loaded = true,
		mode = .Continuous,
		pixel_ratio = 1.0,
		time_point = mln_style.clock_now(nil),
		view = mln_engine.view_clone(&state.view),
		min_zoom = mln_engine.transform_state_min_zoom(state),
		max_zoom = state.limits.max_zoom,
		camera_moving = false,
		style = mln_style.shared_style_create(mln_style.style_clone(style), allocator),
		font_faces = nil,
		sprite_loaded = true,
		feature_states = mln_engine.shared_feature_states_by_source_create(
			mln_engine.feature_states_by_source_default(allocator),
			allocator,
		),
		image_frames = mln_engine.shared_image_frames_create(make(mln_engine.Image_Frames, allocator), allocator),
		image_source_frames = mln_engine.shared_image_frames_create(
			make(mln_engine.Image_Frames, allocator),
			allocator,
		),
		host_expression_epochs = support.arc_create(
			mln_engine.host_expression_epochs_default(allocator),
			mln_engine.host_expression_epochs_destroy,
			allocator,
		),
		file_source = nil,
		prefetch_zoom_delta = 0,
		still_image = 0,
		update_id = 0,
		cross_source_collisions = true,
		fade_duration = nil,
		fades = true,
		terrain = mln_engine.TERRAIN_OPTIONS_DEFAULT,
		elevation = nil,
		tile_lod_zoom_tolerance = mln_engine.DEFAULT_ZOOM_TOLERANCE,
		tile_lod_zoom_shift = 0.0,
		subdivision_granularity = mln_style.projection_subdivision_granularity(style.projection),
		clear_color = {},
		antialiasing_sample_count = 1,
	}
}
