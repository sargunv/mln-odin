#+test
#+private file
package mln_engine

// What the answers to a source's tile requests become, and what a source
// without a cover waits for.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// An error's source, tile and text.
Take_Errors_Result :: struct {
	source: string,
	tile:   Data_Tile_ID,
	text:   string,
}

// The errors `store` reported, with their sources and tiles, and whether
// it reported a change. The list and its strings are temp memory.
@(require_results)
take_errors :: proc(store: ^Tile_Store) -> (errors: [dynamic]Take_Errors_Result, changed: bool) {
	errors = make([dynamic]Take_Errors_Result, context.temp_allocator)
	events := tile_store_take_events(store)
	defer delete(events)
	for &event in events {
		switch &e in event {
		case Store_Event_Changed:
			changed = true
		case Store_Event_Error:
			text := strings.builder_make(context.temp_allocator)
			mln_style.error_format(&text, e.error)
			append(
				&errors,
				Take_Errors_Result{strings.clone(e.source, context.temp_allocator), e.tile, strings.to_string(text)},
			)
		case Store_Event_Action:
		}
		store_event_destroy(&event)
	}
	return errors, changed
}

// What the source reports of the tile: a change without errors, or the
// error, whose text is nil where the image decoder words it.
Reported :: union #no_nil {
	Reported_Change,
	Reported_Error,
}
Reported_Change :: struct {}
Reported_Error :: struct {
	text: Maybe(string), // Borrowed: static.
}

// An empty answer is a tile that changed, drawing nothing; a failed one is
// the tile's error, and so is one whose data doesn't decode.
@(test)
source__tests__responses__a_tile_answer_becomes_a_change_or_the_tiles_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	empty :: proc() -> Response {
		return response_no_content()
	}
	failed :: proc() -> Response {
		return response_error(resource_error_make(.Other, "Failed by the test case"))
	}
	corrupt :: proc() -> Response {
		text := "CORRUPTED"
		return response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)text)))
	}
	Case :: struct {
		kind:     Tiled,
		response: proc() -> Response,
		reported: Reported,
	}
	cases := [?]Case {
		{.Raster, empty, Reported_Change{}},
		{.Raster_Dem, empty, Reported_Change{}},
		{.Vector, empty, Reported_Change{}},
		{.Raster, failed, Reported_Error{"Failed by the test case"}},
		{.Raster_Dem, failed, Reported_Error{"Failed by the test case"}},
		{.Vector, failed, Reported_Error{"Failed by the test case"}},
		{.Raster, corrupt, Reported_Error{nil}},
		{.Raster_Dem, corrupt, Reported_Error{nil}},
		{.Vector, corrupt, Reported_Error{"protobuf decode error: invalid wire type: 7"}},
	}
	for c in cases {
		test := source_test_make()
		defer source_test_destroy(&test)
		// Inside one world copy, whose one tile answers.
		source_test_look_at(&test, mln_style.Lat_Lng{}, 0.25)
		file_source := stub_file_source_on_queue(&test.run_loop, .Asynchronous)
		defer support.arc_release(file_source)
		stub_file_source_set_response(
			file_source,
			.Tile,
			support.closure_create(c.response(), proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
					return response_clone((^Response)(env))
				}, response_destroy),
		)
		source := tiled_source(c.kind, tiles_tileset())
		defer mln_style.source_destroy(&source)
		store := source_test_store(&test)
		defer tile_store_destroy(&store)
		render_source := create_render_source(&source, &store)
		defer render_source_destroy(&render_source)
		parameters := source_test_parameters(&test, .Continuous, file_source_retain(&file_source.file_source))
		defer tile_parameters_destroy(&parameters)
		layers := tiled_layers(c.kind)
		defer layers_destroy(&layers)
		render_source_update(
			&render_source,
			&store,
			mln_style.source_clone(&source),
			layers[:],
			true,
			true,
			&parameters,
		)
		source_test_turn_until(&test, &store, proc(store: ^Tile_Store, render_source: ^Render_Source) -> bool {
				return render_source_is_loaded(render_source, store)
			}, &render_source)

		errors, changed := take_errors(&store)
		root := data_tile_id_from_zxy(0, 0, 0)
		switch reported in c.reported {
		case Reported_Change:
			testing.expectf(t, changed, "%v", c.kind)
			testing.expectf(t, len(errors) == 0, "%v: %v", c.kind, errors)
		case Reported_Error:
			if !testing.expectf(t, len(errors) == 1, "%v: %v", c.kind, errors) {
				continue
			}
			error := errors[0]
			testing.expectf(t, error.source == "source" && error.tile == root, "%v: %v", c.kind, error)
			if message, ok := reported.text.?; ok {
				testing.expectf(t, error.text == message, "%v: %v != %v", c.kind, error.text, message)
			}
		}
	}
}

// A source with nothing to cover holds no frame back, and reports no
// error; one that comes to cover tiles waits for them, until its origin
// clears them.
@(test)
source__tests__responses__a_source_without_a_cover_is_loaded :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	test := source_test_make()
	defer source_test_destroy(&test)
	file_source := stub_file_source_on_queue(&test.run_loop, .Asynchronous)
	defer support.arc_release(file_source)
	// The tests' tileset sources cover nothing while their tileset lists no
	// tiles, and clear their tiles when it changes.
	without_tiles := tiled_source(.Vector, {tiles = make([dynamic]string), allocator = context.allocator})
	defer mln_style.source_destroy(&without_tiles)
	with_tiles := tiled_source(.Vector, tiles_tileset())
	defer mln_style.source_destroy(&with_tiles)
	store := source_test_store(&test)
	defer tile_store_destroy(&store)
	render_source := create_render_source(&without_tiles, &store)
	defer render_source_destroy(&render_source)
	parameters := source_test_parameters(&test, .Continuous, file_source_retain(&file_source.file_source))
	defer tile_parameters_destroy(&parameters)
	layers := tiled_layers(.Vector)
	defer layers_destroy(&layers)

	Case :: struct {
		source: ^mln_style.Source,
		loaded: bool,
	}
	cases := [?]Case{{&without_tiles, true}, {&with_tiles, false}, {&without_tiles, true}}
	for c in cases {
		render_source_update(
			&render_source,
			&store,
			mln_style.source_clone(c.source),
			layers[:],
			true,
			false,
			&parameters,
		)
		testing.expect_value(t, render_source_is_loaded(&render_source, &store), c.loaded)
	}
	errors, _ := take_errors(&store)
	testing.expectf(t, len(errors) == 0, "%v", errors)
}

// Raster-dem tiles that meet at the antimeridian backfill each other's
// borders both in two copies of the world (Mercator) and at wrap 0 (full
// globe). Takes ownership of `projection`.
raster_dem_borders_across_a_world_wrap :: proc(t: ^testing.T, projection: View_Projection, expected_wrap_delta: i16) {
	defer support.run_thread_destructors()
	test := source_test_make()
	defer source_test_destroy(&test)
	transform_set_projection(&test.transform, projection)
	center, center_err := mln_style.lat_lng_make(0.0, 180.0)
	testing.expect(t, center_err == nil, "a location")
	source_test_look_at(&test, center, 2.0)
	file_source := stub_file_source_on_queue(&test.run_loop, .Asynchronous)
	defer support.arc_release(file_source)
	stub_file_source_set_response(file_source, .Tile, {
		call = proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
			tile, ok := resource.tile_data.?
			if !ok {
				return nil
			}
			return response_ok(dem_png(tile.x))
		},
	})
	layers := tiled_layers(.Raster_Dem)
	defer layers_destroy(&layers)
	source := tiled_source(.Raster_Dem, tiles_tileset())
	defer mln_style.source_destroy(&source)
	store := source_test_store(&test)
	defer tile_store_destroy(&store)
	render_source := create_render_source(&source, &store)
	defer render_source_destroy(&render_source)
	key, tiled := render_source_tiles(&render_source)
	if !testing.expect(t, tiled, "the source's tiles") {
		return
	}
	relayout := true
	for {
		// The store backfills the tiles as their DEMs arrive.
		parameters := source_test_parameters(&test, .Continuous, file_source_retain(&file_source.file_source))
		defer tile_parameters_destroy(&parameters)
		render_source_update(
			&render_source,
			&store,
			mln_style.source_clone(&source),
			layers[:],
			true,
			relayout,
			&parameters,
		)
		relayout = false
		has_slots := false
		if tiles := &store.sources[key]; tiles != nil {
			has_slots = len(source_tiles_slots(tiles)) > 0
		}
		if has_slots && render_source_is_loaded(&render_source, &store) {
			break
		}
		source_test_turn(&test, &store)
	}

	tiles := &store.sources[key]
	if !testing.expect(t, tiles != nil, "the source's tiles") {
		return
	}
	// The wrap that tile 2/`x`/1 renders at, and its DEM; ends the test
	// without them.
	tile :: proc(t: ^testing.T, source: ^Source_Tiles, x: u32) -> (wrap: i16, dem: ^DEM_Data) {
		canonical := mln_style.canonical_tile_id_make(2, x, 1)
		matching: ^Tile
		count := 0
		for &slot in source_tiles_slots(source) {
			if slot.tile.id.canonical == canonical {
				matching = &slot.tile
				count += 1
			}
		}
		testing.expectf(t, count == 1, "one canonical tile for 2/%v/1: %v", x, count)
		contents := tile_contents(matching) if matching != nil else nil
		if contents != nil {
			if held, ok := &contents.(Dem_Contents); ok {
				dem = &held.dem
			}
		}
		fmt.assertf(dem != nil, "tile 2/%v/1 has no DEM", x)
		found := false
		it := source_tiles_rendered(source)
		for rendered in source_tiles_rendered_next(&it) {
			if rendered.id.canonical == canonical {
				wrap, found = rendered.id.wrap, true
				break
			}
		}
		fmt.assertf(found, "no rendered entry for 2/%v/1", x)
		return wrap, dem
	}
	// The east edge of a copy of the world, and the west edge of the copy
	// east of it.
	east_wrap, east := tile(t, tiles, 3)
	west_wrap, west := tile(t, tiles, 0)
	testing.expect_value(t, west_wrap, east_wrap + expected_wrap_delta)
	for y in i32(0) ..< 16 {
		testing.expectf(
			t,
			dem_data_get(east, 16, y) == dem_data_get(west, 0, y),
			"row %v of the east tile's border",
			y,
		)
		testing.expectf(
			t,
			dem_data_get(west, -1, y) == dem_data_get(east, 15, y),
			"row %v of the west tile's border",
			y,
		)
	}
}

@(test)
source__tests__responses__raster_dem_borders_across_a_world_wrap__case_1_mercator :: proc(t: ^testing.T) {
	testkit.begin(t)
	raster_dem_borders_across_a_world_wrap(t, view_projection_mercator(), 1)
}

@(test)
source__tests__responses__raster_dem_borders_across_a_world_wrap__case_2_globe :: proc(t: ^testing.T) {
	testkit.begin(t)
	raster_dem_borders_across_a_world_wrap(t, view_projection_vertical_perspective(), 0)
}
