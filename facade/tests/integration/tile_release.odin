#+test
#+private file
package mln_facade_tests_integration

// What layers draw and hold as they leave and return to their zoom range, as
// frames and their rendering stats show it.

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

CIRCLE_STYLE :: `{"version":8,"sources":{"points":{"type":"geojson","data":{
    "type":"Point","coordinates":[0,0]}}},"layers":[{"id":"circle","type":"circle","source":"points"}]}`

// The stats of a new frame, a strong reference, with the update that the frame
// shows.
@(require_results)
frame_stats :: proc(map_: ^Still_Map) -> (stats: ^mln_gfx.Shared_Rendering_Stats, map_update_generation: u64) {
	frame := still_map_frame(map_)
	defer mln_engine.frame_result_destroy(&frame)
	status := still_map_frame_status(map_, &frame)
	defer mln_engine.render_frame_status_destroy(&status)
	return support.arc_clone(status.rendering_stats), frame.map_update_generation
}

// Each frame's rendering stats count its draws, and the running counts
// grow by them.
@(test)
tile_release__rendering_stats_count_the_draws_of_each_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	options := still_options_default()
	options.mode = .Continuous
	map_ := still_map_make(options)
	defer still_map_destroy(&map_)
	still_map_load_json(&map_, CIRCLE_STYLE)
	frame_result_destroy(still_map_settle(&map_))
	draws :: proc(t: ^testing.T, stats: ^mln_gfx.Rendering_Stats) -> u64 {
		testing.expect(t, stats.num_draw_calls >= 0, "a count of draws")
		return u64(max(stats.num_draw_calls, 0))
	}
	shared_first, _ := frame_stats(&map_)
	defer support.arc_release(shared_first)
	first := &shared_first.rendering_stats
	testing.expect(t, first.num_frames > 0)
	testing.expect(t, first.num_draw_calls > 0)
	testing.expect(t, first.total_draw_calls >= draws(t, first))

	shared_second, _ := frame_stats(&map_)
	defer support.arc_release(shared_second)
	second := &shared_second.rendering_stats
	testing.expect_value(t, second.num_frames, first.num_frames + 1)
	testing.expect(t, second.num_draw_calls > 0)
	testing.expect_value(t, second.total_draw_calls, first.total_draw_calls + draws(t, second))

	expect_ok(mln_engine.map_set_style_layer_property(&map_.map_, "circle", "visibility", `"none"`))
	hidden := mln_engine.map_update_generation(&map_.map_)
	shared_empty, shown := frame_stats(&map_)
	defer support.arc_release(shared_empty)
	testing.expect(t, shown >= hidden)
	empty := &shared_empty.rendering_stats
	testing.expect_value(t, empty.num_frames, second.num_frames + 1)
	testing.expect_value(t, empty.num_draw_calls, 0)
	testing.expect_value(t, empty.total_draw_calls, second.total_draw_calls)
}

// Layers without a source draw what they drew before once they return to
// their zoom range: a background, which draws as the clear color, and a
// second one over it, which draws as a layer.
@(test)
tile_release__sourceless_layers_draw_again_once_they_return_to_their_zoom_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	still_map_load_json(
		&map_,
		`{
      "version": 8,
      "sources": {},
      "layers": [
        {"id": "background", "type": "background", "minzoom": 10, "paint": {"background-color": "red"}},
        {"id": "tint", "type": "background", "minzoom": 10,
         "paint": {"background-color": "blue", "background-opacity": 0.5}}
      ]
    }`,
	)
	render :: proc(map_: ^Still_Map, zoom: f64) -> mln_style.Premultiplied_Image {
		still_map_jump(map_, {center = ll(0.0, 0.0), zoom = zoom})
		return still_map_render(map_)
	}

	image := render(&map_, 16.0)
	defer mln_style.bitmap_image_destroy(&image)
	center := center_pixel(&image)
	testing.expectf(t, center[0] > 0 && center[2] > 0 && center[3] == 255, "%v", center)
	outside := render(&map_, 5.0)
	defer mln_style.bitmap_image_destroy(&outside)
	blank := true
	for v in outside.data {
		blank &&= v == 0
	}
	testing.expect(t, blank)
	back := render(&map_, 16.0)
	defer mln_style.bitmap_image_destroy(&back)
	testing.expect(
		t,
		mln_style.bitmap_image_equal(&back, &image),
		"the layers draw otherwise once back in their zoom range",
	)
}

// At zoom 16.1 to 16.45, a 256 pixel view shows one raster tile at the
// small center, and four at the large one.
SMALL_TILE :: mln_style.Canonical_Tile_ID {
	z = 15,
	x = 16484,
	y = 16283,
}

@(require_results)
small_center :: proc() -> mln_style.Lat_Lng {
	bounds := mln_style.lat_lng_bounds_from_canonical_tile(SMALL_TILE.z, SMALL_TILE.x, SMALL_TILE.y)
	return mln_style.lat_lng_bounds_center(&bounds)
}

@(require_results)
large_center :: proc() -> mln_style.Lat_Lng {
	return ll(0.0, 0.0)
}

// A few features at the small center, and many at the large one. In temp
// memory.
@(require_results)
features :: proc() -> string {
	features := make([dynamic]string, context.temp_allocator)
	feature :: proc(features: ^[dynamic]string, geometry: string) {
		append(features, fmt.tprintf(`{{"type":"Feature","properties":{{}},"geometry":%s}}`, geometry))
	}
	point :: proc(center: mln_style.Lat_Lng, dx, dy: f64) -> string {
		return fmt.tprintf("[%s,%s]", number(center.lon + dx), number(center.lat + dy))
	}

	small := small_center()
	feature(
		&features,
		fmt.tprintf(
			`{{"type":"Polygon","coordinates":[[%s,%s,%s,%s]]}}`,
			point(small, 0.0, 0.0),
			point(small, 0.001, 0.0),
			point(small, 0.0, 0.001),
			point(small, 0.0, 0.0),
		),
	)
	feature(
		&features,
		fmt.tprintf(
			`{{"type":"LineString","coordinates":[%s,%s]}}`,
			point(small, 0.0, 0.0),
			point(small, 0.001, 0.001),
		),
	)
	feature(&features, fmt.tprintf(`{{"type":"Point","coordinates":%s}}`, point(small, 0.0, 0.0)))

	large := large_center()
	ring: [257]string
	for &corner, i in ring {
		angle := math.TAU * f64(i % 256) / 256.0
		sin, cos := support.sin_cos(angle)
		corner = point(large, 0.002 * cos, 0.002 * sin)
	}
	feature(
		&features,
		fmt.tprintf(`{{"type":"Polygon","coordinates":[[%s]]}}`, strings.join(ring[:], ",", context.temp_allocator)),
	)
	for row in 0 ..< 32 {
		line: [32]string
		for column in 0 ..< 32 {
			coordinates := point(large, -0.002 + f64(column) * 0.000_125, -0.002 + f64(row) * 0.000_125)
			feature(&features, fmt.tprintf(`{{"type":"Point","coordinates":%s}}`, coordinates))
			line[column] = coordinates
		}
		feature(
			&features,
			fmt.tprintf(
				`{{"type":"LineString","coordinates":[%s]}}`,
				strings.join(line[:], ",", context.temp_allocator),
			),
		)
	}
	return strings.concatenate(
		{`{"type":"FeatureCollection","features":[`, strings.join(features[:], ",", context.temp_allocator), "]}"},
		context.temp_allocator,
	)
}

// The GPU resources that the stats count: the vertex buffers and their bytes,
// the index buffers and theirs, and the active textures.
@(require_results)
resources :: proc(stats: ^mln_gfx.Shared_Rendering_Stats) -> [5]int {
	stats := &stats.rendering_stats
	return {
		int(stats.num_vertex_buffers),
		stats.mem_vertex_buffers,
		int(stats.num_index_buffers),
		stats.mem_index_buffers,
		int(stats.num_active_textures),
	}
}

NO_FEATURES :: `{"type":"circle","filter":["==",["get","missing"],1]}`
DEM_KEEPER :: `{"type":"color-relief","paint":{"color-relief-opacity":0}}`

// A layer outside its zoom range, and a source whose layers all are,
// release the tiles they last drew, for each layer type: the GPU resources
// after a layer with little data leaves are those after one with much data
// leaves, and once the layer returns it draws as many calls from as many
// resources as before.
@(test)
tile_release__layers_release_their_tiles_outside_their_zoom_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	Case :: struct {
		source, layer, keeper: string,
	}
	cases := [9]Case {
		{"geojson", `{"type":"fill","paint":{"fill-color":"red"}}`, NO_FEATURES},
		{"geojson", `{"type":"line","paint":{"line-width":4}}`, NO_FEATURES},
		{"geojson", `{"type":"circle"}`, NO_FEATURES},
		{"geojson", `{"type":"fill-extrusion","paint":{"fill-extrusion-height":100}}`, NO_FEATURES},
		{
			"geojson",
			`{"type":"symbol","layout":{"text-field":"x","text-font":["Open Sans Regular"],"text-allow-overlap":true}}`,
			NO_FEATURES,
		},
		{"geojson", `{"type":"heatmap"}`, NO_FEATURES},
		{"raster", `{"type":"raster"}`, `{"type":"raster","paint":{"raster-opacity":0}}`},
		{"raster-dem", `{"type":"hillshade"}`, DEM_KEEPER},
		{
			"raster-dem",
			`{"type":"color-relief","paint":{"color-relief-color":["interpolate",["linear"],["elevation"],-10000,"black",10000,"white"]}}`,
			DEM_KEEPER,
		},
	}
	for case_ in cases {
		releases_tiles_outside_zoom_range(t, case_.source, case_.layer, case_.keeper)
	}
}

releases_tiles_outside_zoom_range :: proc(t: ^testing.T, source: string, layer: string, keeper: string) {
	options := still_options_default()
	options.mode = .Continuous
	options.map_.tile_cache_enabled = false
	map_ := still_map_make(options)
	defer still_map_destroy(&map_)
	tile_options := mln_engine.Tile_Options {
		prefetch_zoom_delta = 0,
	}
	mln_engine.map_set_tile_options(&map_.map_, &tile_options)
	// What the provider captures.
	Env :: struct {
		small_tile, large_tile: mln_engine.Data, // Strong.
	}
	small_image := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 4})
	defer mln_style.bitmap_image_destroy(&small_image)
	env := Env {
		small_tile = mln_wire.shared_bytes_create(mln_engine.encode_png(&small_image)),
		large_tile = mln_wire.shared_bytes_create(read_bytes("test/fixtures/resources/raster.tile")),
	}
	answer := support.closure_create(env, proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
		env := (^Env)(env)
		if resource.kind == .Glyphs {
			return file_response("test/fixtures/resources/glyphs.pbf")
		}
		tile, ok := resource.tile_data.?
		if resource.kind != .Tile || !ok {
			return not_found()
		}
		if tile.z == 15 && tile.x == SMALL_TILE.x && tile.y == SMALL_TILE.y {
			return mln_engine.response_ok(support.arc_clone(env.small_tile))
		} else if tile.z == 15 && (tile.x == 16383 || tile.x == 16384) && (tile.y == 16383 || tile.y == 16384) {
			return mln_engine.response_ok(support.arc_clone(env.large_tile))
		}
		return mln_engine.response_absent_tile()
	}, proc(env: ^Env) {
		support.arc_release(env.small_tile)
		support.arc_release(env.large_tile)
	})
	requests := serve(&map_.context_, answer)
	defer support.arc_release(requests)

	source_json: string
	if source == "geojson" {
		source_json = strings.concatenate({`{"type":"geojson","data":`, features(), "}"}, context.temp_allocator)
	} else {
		source_json = strings.concatenate(
			{`{"type":"`, source, `","tiles":["https://example.com/{z}/{x}/{y}.png"]}`},
			context.temp_allocator,
		)
	}
	layer_json :: proc(id, zoom, json_: string) -> string {
		return strings.concatenate({`{"id":"`, id, `","source":"data",`, zoom, ",", json_[1:]}, context.temp_allocator)
	}
	style := strings.concatenate(
		{
			`{"version":8,"transition":{"duration":0},"glyphs":"https://example.com/{fontstack}/{range}.pbf","sources":{"data":`,
			source_json,
			`},"layers":[`,
			layer_json("layer", `"minzoom":16.4`, layer),
			",",
			layer_json("keeper", `"minzoom":16.2,"maxzoom":16.35`, keeper),
			"]}",
		},
		context.temp_allocator,
	)
	still_map_load_json(&map_, style)

	// The stats of a frame drawn after the map settles, a strong reference. The
	// frame that settles it may also draw one-off work, such as preparing
	// hillshade slopes, depending on whether a tile response arrived during it.
	render :: proc(map_: ^Still_Map, center: mln_style.Lat_Lng, zoom: f64) -> ^mln_gfx.Shared_Rendering_Stats {
		still_map_jump(map_, {center = center, zoom = zoom})
		frame_result_destroy(still_map_settle(map_))
		stats, _ := frame_stats(map_)
		return stats
	}
	leave_zoom_range :: proc(map_: ^Still_Map, center: mln_style.Lat_Lng) -> ^mln_gfx.Shared_Rendering_Stats {
		support.arc_release(render(map_, center, 16.3))
		return render(map_, center, 16.1)
	}

	support.arc_release(render(&map_, large_center(), 16.45))
	support.arc_release(leave_zoom_range(&map_, large_center()))
	small := render(&map_, small_center(), 16.45)
	defer support.arc_release(small)
	testing.expect(t, small.rendering_stats.num_draw_calls > 0, layer)
	released := leave_zoom_range(&map_, small_center())
	defer support.arc_release(released)

	rendered := render(&map_, large_center(), 16.45)
	defer support.arc_release(rendered)
	testing.expect(t, rendered.rendering_stats.num_draw_calls > 0, layer)
	left := leave_zoom_range(&map_, large_center())
	defer support.arc_release(left)
	testing.expectf(
		t,
		resources(released) == resources(left),
		"%s: released: %v, then %v",
		layer,
		resources(released),
		resources(left),
	)

	rendered_again := render(&map_, large_center(), 16.45)
	defer support.arc_release(rendered_again)
	draws, draws_again := rendered.rendering_stats.num_draw_calls, rendered_again.rendering_stats.num_draw_calls
	testing.expectf(t, draws == draws_again, "%s: drawn again: %d, then %d", layer, draws, draws_again)
	testing.expectf(
		t,
		resources(rendered) == resources(rendered_again),
		"%s: drawn again: %v, then %v",
		layer,
		resources(rendered),
		resources(rendered_again),
	)
}
