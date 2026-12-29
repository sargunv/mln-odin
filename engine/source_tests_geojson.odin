#+test
#+private file
package mln_engine

// A GeoJSON source's tiles as its data changes: what they show meanwhile, and
// when they lay out.

import "core:fmt"
import "core:sync"
import "core:testing"
import "core:thread"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"

// The GeoJSON of `text`, cut into tiles: a strong reference.
@(require_results)
data :: proc(text: string, options: ^mln_style.Geo_JSON_Options) -> ^Test_Geo_Json {
	geojson_, parse_err := geojson.geo_json_from_str(text)
	fmt.assertf(parse_err == nil, "%s is no GeoJSON", text)
	data_, err := test_geo_json_create(geojson_, options)
	fmt.assertf(err == nil, "%s doesn't cut into tiles", text)
	return data_
}

// A point at 1.1, 1.1.
POINT :: `{"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [1.1, 1.1]}}`

// `source` with `data_` in place of its data. Takes ownership of `data_`, a
// strong reference or nil. Free the result with `mln_style.source_destroy`.
@(require_results)
with_data :: proc(source: ^mln_style.Source, data_: ^Test_Geo_Json) -> mln_style.Source {
	return edited(source, set_data("source", data_))
}

// Replaces `source` with itself after `edit`, which it takes ownership of.
edit_source :: proc(source: ^mln_style.Source, edit: mln_style.Edit) {
	next := edited(source, edit)
	mln_style.source_destroy(source)
	source^ = next
}

// A source with nothing to make tiles from keeps the tiles it has, still
// loading, until its origin clears them, and is then loaded.
@(test)
source__tests__geojson__a_source_without_data_keeps_its_tiles_until_they_are_cleared :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	test := source_test_make()
	defer source_test_destroy(&test)
	options := mln_style.geo_json_options_default()
	defer mln_style.geo_json_options_destroy(&options)
	geojson_ := data(POINT, &options)
	empty := mln_style.geojson_source("source", mln_style.geo_json_options_default_options())
	defer mln_style.source_destroy(&empty)
	source := with_data(&empty, nil)
	defer mln_style.source_destroy(&source)
	store := source_test_store(&test)
	defer tile_store_destroy(&store)
	render_source := create_render_source(&source, &store)
	defer render_source_destroy(&render_source)
	layers := circle_layers()
	defer layers_destroy(&layers)
	parameters := source_test_parameters(&test, .Continuous, nil)
	defer tile_parameters_destroy(&parameters)

	// The tests' GeoJSON sources have no cover without data, and clear their
	// tiles when their synchronous updates turn on or off.
	Case :: struct {
		edit:   mln_style.Edit, // Owned, until `edit_source` takes it.
		loaded: bool,
	}
	cases := [?]Case {
		{set_data("source", geojson_), false},
		{set_data("source", nil), false},
		{mln_style.geo_json_source_type_set_synchronous("source", true), true},
	}
	for c, i in cases {
		edit_source(&source, c.edit)
		render_source_update(
			&render_source,
			&store,
			mln_style.source_clone(&source),
			layers[:],
			true,
			true,
			&parameters,
		)
		loaded := render_source_is_loaded(&render_source, &store)
		testing.expectf(t, loaded == c.loaded, "after edit %v: %v != %v", i, loaded, c.loaded)
	}
}

// A clustered GeoJSON source rendered with a circle layer. Clustering
// slices a tile within the call in either mode, so whether the tiles
// complete within an update shows only how they lay out. Free it with
// `clustered_destroy`.
Clustered :: struct {
	options:       ^mln_style.Geo_JSON_Options, // Strong.
	source:        mln_style.Source, // Owned.
	store:         Tile_Store, // Owned.
	render_source: Render_Source, // Owned.
}

@(require_results)
clustered_make :: proc(test: ^Source_Test, synchronous_update: bool) -> Clustered {
	self: Clustered
	options := mln_style.geo_json_options_default()
	options.cluster = true
	options.synchronous_update = synchronous_update
	self.options = support.arc_create(options, mln_style.geo_json_options_destroy)
	self.source = mln_style.geojson_source("source", support.arc_clone(self.options))
	self.store = source_test_store(test)
	self.render_source = create_render_source(&self.source, &self.store)
	return self
}

clustered_destroy :: proc(self: ^Clustered) {
	support.arc_release(self.options)
	mln_style.source_destroy(&self.source)
	tile_store_destroy(&self.store)
	render_source_destroy(&self.render_source)
	self^ = {}
}

@(require_results)
clustered_is_loaded :: proc(self: ^Clustered) -> bool {
	return render_source_is_loaded(&self.render_source, &self.store)
}

// Turns the source's synchronous updates on or off.
clustered_set_synchronous :: proc(self: ^Clustered, synchronous: bool) {
	edit_source(&self.source, mln_style.geo_json_source_type_set_synchronous("source", synchronous))
}

// Sets new data and updates the render source, as a frame would.
clustered_update :: proc(self: ^Clustered, test: ^Source_Test) {
	data_ := data(`{"type": "FeatureCollection", "features": [` + POINT + `]}`, self.options)
	edit_source(&self.source, set_data("source", data_))
	parameters := source_test_parameters(test, .Continuous, nil)
	defer tile_parameters_destroy(&parameters)
	layers := circle_layers()
	defer layers_destroy(&layers)
	render_source_update(
		&self.render_source,
		&self.store,
		mln_style.source_clone(&self.source),
		layers[:],
		true,
		true,
		&parameters,
	)
	// The end of the renderer's update.
	tile_store_drive(&self.store)
}

// Turning a GeoJSON source's synchronous updates on or off applies to the
// tiles it has: synchronous tiles complete within the update that gives
// them data, the others lay out in the background.
@(test)
source__tests__geojson__synchronous_updates_apply_to_the_tiles_a_geojson_source_has :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	test := source_test_make()
	defer source_test_destroy(&test)

	synchronous := clustered_make(&test, true)
	defer clustered_destroy(&synchronous)
	clustered_update(&synchronous, &test)
	testing.expect(t, clustered_is_loaded(&synchronous))
	clustered_set_synchronous(&synchronous, false)
	clustered_update(&synchronous, &test)
	testing.expect(t, !clustered_is_loaded(&synchronous))

	asynchronous := clustered_make(&test, false)
	defer clustered_destroy(&asynchronous)
	clustered_update(&asynchronous, &test)
	testing.expect(t, !clustered_is_loaded(&asynchronous))
	source_test_turn_until(
		&test,
		&asynchronous.store,
		proc(store: ^Tile_Store, render_source: ^Render_Source) -> bool {
			return render_source_is_loaded(render_source, store)
		},
		&asynchronous.render_source,
	)
	clustered_set_synchronous(&asynchronous, true)
	clustered_update(&asynchronous, &test)
	testing.expect(t, clustered_is_loaded(&asynchronous))
}

// A GeoJSON source that turns synchronous while its tiles slice in the
// background makes new tiles that slice the same data inline, and the
// background slices' replies, to tiles that are gone, change nothing.
@(test)
source__tests__geojson__a_geojson_source_slices_inline_while_a_background_slice_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	test := source_test_make()
	defer source_test_destroy(&test)
	// At zoom 3 the index slices its tiles on demand, which fills its tile cache.
	source_test_look_at(&test, mln_style.Lat_Lng{}, 3.0)

	// Unclustered data slices on the store's pool while the source is
	// asynchronous: a pool that holds its tasks until the test runs them.
	queued: bool // atomic
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	pool_set_waker(&pool_, support.arc_closure_create(&queued, proc(env: rawptr) {
			sync.atomic_store_explicit((^^bool)(env)^, true, .Seq_Cst)
		}))
	square := `{"type": "Polygon", "coordinates": [[[-10, -10], [10, -10], [10, 10], [-10, 10], [-10, -10]]]}`
	empty := mln_style.geojson_source("source", mln_style.geo_json_options_default_options())
	defer mln_style.source_destroy(&empty)
	options := mln_style.geo_json_options_default()
	defer mln_style.geo_json_options_destroy(&options)
	source := with_data(&empty, data(square, &options))
	defer mln_style.source_destroy(&source)
	group := task_group_make(&pool_)
	defer task_group_destroy(&group)
	store := pool_store(&group)
	defer tile_store_destroy(&store)
	render_source := create_render_source(&source, &store)
	defer render_source_destroy(&render_source)
	layers := circle_layers()
	defer layers_destroy(&layers)
	update_source :: proc(
		test: ^Source_Test,
		layers: []^Erased_Evaluated_Layer,
		render_source: ^Render_Source,
		store: ^Tile_Store,
		source: ^mln_style.Source,
	) {
		parameters := source_test_parameters(test, .Continuous, nil)
		defer tile_parameters_destroy(&parameters)
		render_source_update(render_source, store, mln_style.source_clone(source), layers, true, true, &parameters)
		tile_store_drive(store)
	}

	update_source(&test, layers[:], &render_source, &store, &source)
	testing.expect(t, sync.atomic_load_explicit(&queued, .Seq_Cst))
	testing.expect(t, !render_source_is_loaded(&render_source, &store))

	// The queued slices run in the background while the source turns
	// synchronous and recreates its tiles, which slice the same index inline.
	edit_source(&source, mln_style.geo_json_source_type_set_synchronous("source", true))
	background := thread.create_and_start_with_poly_data(
		&pool_,
		proc(background_pool: ^Pool) {
			// This thread owns the pool.
			pool_run_all(background_pool)
			pool_destroy(background_pool)
			support.run_thread_destructors()
		},
		init_context = context,
	)
	update_source(&test, layers[:], &render_source, &store, &source)
	thread.join(background)
	thread.destroy(background)
	testing.expect(t, render_source_is_loaded(&render_source, &store))

	update(&store)
	testing.expect(t, render_source_is_loaded(&render_source, &store))
}

// A GeoJSON source of `data_` over a continuous map. Takes ownership of a
// strong reference to `data_`. Free the result with `mln_style.source_destroy`.
@(require_results)
source_of :: proc(data_: ^Test_Geo_Json) -> mln_style.Source {
	arc_options := support.arc_create(mln_style.geo_json_options_default(), mln_style.geo_json_options_destroy)
	options := mln_style.geo_json_source_options_make(arc_options)
	description := support.arc_erased_create(support.erased_make(data_, proc(description: ^^Test_Geo_Json) {
			support.arc_release(description^)
			description^ = nil
		}))
	return mln_style.source_make(
		"source",
		mln_style.Source_Data(mln_style.Geo_Json_Source_Type){options = options, description = description},
	)
}

// A circle layer as its render layer evaluates it, which the worker codec
// can send to evaluate it again. A strong reference; release it with
// `erased_evaluated_layer_release`.
@(require_results)
evaluated_circle_layer :: proc() -> ^Erased_Evaluated_Layer {
	registry_ := registry()
	defer support.arc_release(registry_)
	layer_, err := mln_style.layer_make(registry_.style, "circle", "circle", "source")
	defer mln_style.layer_destroy(&layer_)
	fmt.assertf(err == nil, "a circle layer")
	render_layer_ := render_layer(layer_.style)
	defer render_layer_destroy(render_layer_)
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	render_layer_evaluate(render_layer_, &parameters)
	return erased_evaluated_layer_retain(render_layer_base(render_layer_).evaluated_properties)
}

// A GeoJSON source's tiles that take new data keep showing what they laid
// out until the new data lays out, so that nothing flickers, whether their
// jobs run on a pool or in worker instances through the worker codec; one
// reloaded for a relayout also waits for a style again.
@(test)
source__tests__geojson__geojson_tiles_keep_their_layout_until_new_data_lays_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	// A source of a point in every tile. Free it with `mln_style.source_destroy`.
	point_source :: proc() -> mln_style.Source {
		feature := geo_json_feature_default()
		feature.geometry = geo_types.Geometry(i16)(geo_types.point_make(i16(0), i16(0)))
		features := make([dynamic]Geo_Json_Feature)
		append(&features, feature)
		return source_of(test_geo_json_every_tile(features))
	}
	// Has the tiles' origin take in a source of new data.
	update_origin :: proc(tiles: ^One_Tile, relayout: bool) {
		source, ok := &tiles.store.sources[tiles.key]
		ctx := &tiles.store.ctx
		fmt.assertf(ok, "the source")
		points := point_source()
		defer mln_style.source_destroy(&points)
		settings := map_settings(.Continuous, nil)
		defer source_map_settings_destroy(&settings)
		source_tiles_update_origin(source, &points, ctx, &settings, relayout)
	}
	set_style :: proc(tiles: ^One_Tile, id: Data_Tile_ID, style_: ^Source_Style) {
		tile, source := one_tile_begin_at(tiles, id)
		tile_update_set_style(&tile, style_, 1.0, mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE)
		source_tiles_end_update(source, &tile)
	}
	shows_layout :: proc(tiles: ^One_Tile, id: Data_Tile_ID, layer_: ^Erased_Evaluated_Layer) -> bool {
		tile, source := one_tile_begin_at(tiles, id)
		defer source_tiles_end_update(source, &tile)
		_, tile_ := tile_update_parts(&tile)
		return tile_layer_properties_updated(tile_, layer_)
	}

	thread_pool: Task_Group
	{
		pool_ := pool()
		defer pool_destroy(&pool_)
		thread_pool = task_group_make(&pool_)
	}
	defer task_group_destroy(&thread_pool)
	Case :: struct {
		on:      string,
		workers: ^Tile_Workers, // Owned, until the case's store takes them.
	}
	cases := [?]Case {
		{"a pool", pool_workers_create(pool_workers_make(task_group_clone(&thread_pool), 8))},
		// Two instances, which the two tiles share.
		{"worker instances", remote_workers_create(remote_workers(2))},
	}
	layer_ := evaluated_circle_layer()
	defer erased_evaluated_layer_release(layer_)
	ids := [2]Data_Tile_ID{data_tile_id_from_zxy(1, 0, 0), data_tile_id_from_zxy(1, 1, 0)}
	for c in cases {
		on := c.on
		store := tile_store(&thread_pool, c.workers)
		points := point_source()
		tiles := one_tile_with_origin(store, &points, nil, ids[:], .Continuous)
		mln_style.source_destroy(&points)
		defer one_tile_destroy(&tiles)
		style_ := style({layer_})
		defer support.arc_release(style_)
		for id in ids {
			set_style(&tiles, id, style_)
		}
		one_tile_settle(&tiles, ids[:])
		for id in ids {
			testing.expectf(t, tile_is_renderable(one_tile_tile_at(&tiles, id)), "on %s", on)
			testing.expectf(t, shows_layout(&tiles, id, layer_), "on %s", on)
		}

		update_origin(&tiles, false)
		testing.expectf(t, !tile_is_complete(one_tile_tile_at(&tiles, ids[0])), "on %s", on)
		for !tile_is_complete(one_tile_tile_at(&tiles, ids[0])) {
			testing.expectf(t, shows_layout(&tiles, ids[0], layer_), "on %s", on)
			one_tile_update(&tiles)
		}
		testing.expectf(t, tile_is_renderable(one_tile_tile_at(&tiles, ids[0])), "on %s", on)
		testing.expectf(t, shows_layout(&tiles, ids[0], layer_), "on %s", on)

		// A reload for a relayout drops a tile's style with its data: the
		// tile lays out anew only once it has a style again, and shows its
		// layout until then.
		update_origin(&tiles, true)
		one_tile_update(&tiles)
		task_group_wait(&thread_pool)
		one_tile_update(&tiles)
		testing.expectf(t, !tile_is_complete(one_tile_tile_at(&tiles, ids[0])), "on %s", on)
		testing.expectf(t, shows_layout(&tiles, ids[0], layer_), "on %s", on)
		set_style(&tiles, ids[0], style_)
		one_tile_settle(&tiles, ids[:1])
		testing.expectf(t, shows_layout(&tiles, ids[0], layer_), "on %s", on)
	}
	task_group_wait(&thread_pool)
}

// The frame whose data the layout that `tile` shows was made from: the
// "frame" of its point.
@(require_results)
shown_frame :: proc(tile: ^Tile) -> Maybe(u64) {
	contents := tile_contents(tile)
	if contents == nil {
		return nil
	}
	geometry := contents_geometry(contents)
	if geometry == nil {
		return nil
	}
	data_ := query_feature_index_data(geometry.result.feature_index)
	if data_ == nil {
		return nil
	}
	features, are_features := data_.(^Shared_Geo_Json_Features)
	if !are_features || len(features.geo_json_features) == 0 {
		return nil
	}
	value, _ := mln_style.sorted_map_get(&features.geo_json_features[0].properties.property_map, "frame")
	frame, ok := value.(u64)
	return frame if ok else nil
}

// A GeoJSON source whose data changes in every frame, faster than its
// tiles cut and lay out it, as a host that animates the data does on one
// thread that runs a task or two between frames: each tile shows the data
// it finishes, newer as the frames go on, and the latest data once the
// changes stop.
@(test)
source__tests__geojson__geojson_tiles_show_data_that_changes_faster_than_they_finish :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	test := source_test_make()
	defer source_test_destroy(&test)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	group := task_group_make(&pool_)
	defer task_group_destroy(&group)
	store := pool_store(&group)
	defer tile_store_destroy(&store)
	layers := circle_layers()
	defer layers_destroy(&layers)
	options := mln_style.geo_json_options_default()
	defer mln_style.geo_json_options_destroy(&options)
	// A strong reference to the data of `frame`.
	point :: proc(options: ^mln_style.Geo_JSON_Options, frame: u64) -> ^Test_Geo_Json {
		return data(
			fmt.tprintf(
				"%s%d%s",
				`{"type": "Feature", "properties": {"frame": `,
				frame,
				`}, "geometry": {"type": "Point", "coordinates": [1.1, 1.1]}}`,
			),
			options,
		)
	}
	empty := mln_style.geojson_source("source", mln_style.geo_json_options_default_options())
	defer mln_style.source_destroy(&empty)
	source := with_data(&empty, point(&options, 0))
	defer mln_style.source_destroy(&source)
	render_source := create_render_source(&source, &store)
	defer render_source_destroy(&render_source)
	Framing :: struct {
		test:          ^Source_Test,
		pool:          ^Pool,
		layers:        []^Erased_Evaluated_Layer,
		render_source: ^Render_Source,
		relayout:      bool,
	}
	framing := Framing{&test, &pool_, layers[:], &render_source, true}
	// Draws a frame of `source`, runs `tasks` of the pool's tasks, and returns
	// the frame each tile shows, in temp memory.
	run_frame :: proc(self: ^Framing, store: ^Tile_Store, source: ^mln_style.Source, tasks: int) -> []Maybe(u64) {
		parameters := source_test_parameters(self.test, .Continuous, nil)
		defer tile_parameters_destroy(&parameters)
		relayout := self.relayout
		self.relayout = false
		render_source_update(
			self.render_source,
			store,
			mln_style.source_clone(source),
			self.layers,
			true,
			relayout,
			&parameters,
		)
		update(store)
		Budget :: struct {
			ran:   int,
			tasks: int,
		}
		budget := Budget{0, tasks}
		_ = pool_run_until(self.pool, proc(budget: ^Budget) -> bool {
				budget.ran += 1
				return budget.ran == budget.tasks
			}, &budget)
		key, tiled := render_source_tiles(self.render_source)
		tiles := &store.sources[key] if tiled else nil
		fmt.assertf(tiles != nil, "the source's tiles")
		shown := make([dynamic]Maybe(u64), context.temp_allocator)
		it := source_tiles_cover(tiles)
		for tile in source_tiles_cover_next(&it) {
			append(&shown, shown_frame(tile))
		}
		return shown[:]
	}

	seen := make(map[u64]struct{})
	defer delete(seen)
	for next in u64(1) ..= 30 {
		for shown in run_frame(&framing, &store, &source, 2) {
			if frame, ok := shown.?; ok {
				seen[frame] = {}
			}
		}
		edit_source(&source, set_data("source", point(&options, next)))
	}
	testing.expectf(t, len(seen) > 1, "the tiles show the data as it changes, not only once: %v", seen)

	// Each frame now runs all the tasks there are: the tiles that still lay
	// out older data take the latest once they finish.
	shown: []Maybe(u64)
	for _ in 0 ..< 5 {
		shown = run_frame(&framing, &store, &source, max(int))
	}
	testing.expect(t, len(shown) > 0, "the frames show tiles")
	for frame in shown {
		testing.expectf(t, frame == u64(30), "the tiles show the latest data: %v", shown)
	}
}
