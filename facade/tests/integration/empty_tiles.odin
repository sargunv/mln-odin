#+test
#+private file
package mln_facade_tests_integration

// The empty and absent tiles of vector and raster sources. Raster sources and
// `sparse` vector sources draw an ancestor in place of an absent tile (HTTP
// 404), up to ten zoom levels up; a non-sparse vector source's 404 and any
// source's empty response (HTTP 204) draw empty.

import "core:fmt"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// A tile whose layer "l" has one polygon over the whole tile and its buffer.
// Free it with `delete`.
@(require_results)
full_tile :: proc() -> [dynamic]u8 {
	return full_tile_with_id(1)
}

// How tile 1/0/0 answers.
Answer :: enum {
	// HTTP 204.
	No_Content,
	// HTTP 404, as the HTTP file source and the archives report a tile the
	// tileset doesn't have.
	Not_Found,
	// A file source's Not Found error.
	Not_Found_Error,
}

// What a provider makes of a tile's `z/x/y`.
Zxy_Answer :: support.Closure(proc(env: rawptr, zxy: [3]i64) -> mln_engine.Response)

// Serves the tiles of `map_` with what `answer` makes of their `z/x/y`. Takes
// ownership of `answer`.
serve_tiles :: proc(map_: ^Still_Map, answer: Zxy_Answer) {
	requests := serve(
		&map_.context_,
		support.closure_create(answer, proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
				answer := (^Zxy_Answer)(env)
				tile_data, ok := resource.tile_data.?
				fmt.assertf(ok, "tile data")
				return answer.call(answer.env, {i64(tile_data.z), i64(tile_data.x), i64(tile_data.y)})
			}, support.closure_destroy),
	)
	support.arc_release(requests)
}

// An answer that serves `data` for some tiles. Takes ownership of `data`, a
// strong reference, which `call` gets as its `env`, a `^mln_engine.Data`.
@(require_results)
answer_with :: proc(data: mln_engine.Data, call: proc(env: rawptr, zxy: [3]i64) -> mln_engine.Response) -> Zxy_Answer {
	return support.closure_create(data, call, proc(env: ^mln_engine.Data) {
		support.arc_release(env^)
	})
}

// A response of the bytes that `answer_with` shares.
@(require_results)
ok :: proc(env: rawptr) -> mln_engine.Response {
	return mln_engine.response_ok(support.arc_clone((^mln_engine.Data)(env)^))
}

// Renders a red background under a green fill of the vector source
// `source` in a 256 px view at `zoom` and `center`, whose tiles each answer
// with what `answer` makes of their `z/x/y`. Takes ownership of `answer`; free
// the image with `mln_style.bitmap_image_destroy`.
@(require_results)
render :: proc(source: string, zoom: f64, center: [2]f64, answer: Zxy_Answer) -> mln_style.Premultiplied_Image {
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	serve_tiles(&map_, answer)
	still_map_load_json(
		&map_,
		fmt.tprintf(
			`{{
  "version": 8,
  "center": [%s, %s],
  "zoom": %s,
  "sources": {{ "tiles": %s }},
  "layers": [
    {{ "id": "background", "type": "background", "paint": {{ "background-color": "#f00" }} }},
    {{ "id": "layer", "source": "tiles", "type": "fill", "source-layer": "l",
      "paint": {{ "fill-color": "#0f0", "fill-antialias": false }} }}
  ]
}}`,
			number(center[0]),
			number(center[1]),
			number(zoom),
			source,
		),
	)
	return still_map_render(&map_)
}

GREEN :: [4]u8{0, 255, 0, 255}
RED :: [4]u8{255, 0, 0, 255}

// Checks the pixel of `image` at `x`, `y`.
expect_pixel :: proc(
	t: ^testing.T,
	image: ^mln_style.Premultiplied_Image,
	x, y: u32,
	expected: [4]u8,
	message: string,
	loc := #caller_location,
) {
	drawn := pixel(image, x, y)
	testing.expectf(t, drawn == expected, "%s, at %d, %d: %v, expected %v", message, x, y, drawn, expected, loc = loc)
}

// Checks that the quarters but the top left one are green.
expect_other_quarters_green :: proc(t: ^testing.T, image: ^mln_style.Premultiplied_Image, loc := #caller_location) {
	expect_pixel(t, image, 192, 64, GREEN, "the quarter", loc)
	expect_pixel(t, image, 64, 192, GREEN, "the quarter", loc)
	expect_pixel(t, image, 192, 192, GREEN, "the quarter", loc)
}

// Whether `sparse` or not, a source's tile 1/0/0 that answers with
// `answer` draws as `drawn`: a sparse tileset's tile that isn't there draws
// its parent in its place, and every other is empty, as is a tile that
// answers without content. The 256 px view at z1 shows a quarter of each z1
// tile; tile 1/0/0 is its top left quarter.
a_tile_without_data_draws_its_parent_only_where_a_sparse_tileset_leaves_it_out :: proc(
	t: ^testing.T,
	sparse: bool,
	answer: Answer,
	drawn: [4]u8,
) {
	if !testkit.require_device(t, has_device()) do return
	call: proc(env: rawptr, zxy: [3]i64) -> mln_engine.Response
	switch answer {
	case .No_Content:
		call = proc(env: rawptr, zxy: [3]i64) -> mln_engine.Response {
			return ok(env) if zxy != {1, 0, 0} else mln_engine.response_no_content()
		}
	case .Not_Found:
		call = proc(env: rawptr, zxy: [3]i64) -> mln_engine.Response {
			return ok(env) if zxy != {1, 0, 0} else mln_engine.response_absent_tile()
		}
	case .Not_Found_Error:
		call = proc(env: rawptr, zxy: [3]i64) -> mln_engine.Response {
			return ok(env) if zxy != {1, 0, 0} else mln_engine.response_not_found("not found")
		}
	}
	source := strings.concatenate(
		{`{ "type": "vector", "sparse": `, "true" if sparse else "false", `, "tiles": ["{z}/{x}/{y}"] }`},
		context.temp_allocator,
	)
	image := render(source, 1.0, {0.0, 0.0}, answer_with(mln_wire.shared_bytes_create(full_tile()), call))
	defer mln_style.bitmap_image_destroy(&image)
	expect_pixel(t, &image, 64, 64, drawn, "tile 1/0/0")
	expect_other_quarters_green(t, &image)
}

@(test)
empty_tiles__a_tile_without_data_draws_its_parent_only_where_a_sparse_tileset_leaves_it_out__case_1_sparse_not_found :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tile_without_data_draws_its_parent_only_where_a_sparse_tileset_leaves_it_out(t, true, .Not_Found, GREEN)
}

@(test)
empty_tiles__a_tile_without_data_draws_its_parent_only_where_a_sparse_tileset_leaves_it_out__case_2_sparse_not_found_error :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tile_without_data_draws_its_parent_only_where_a_sparse_tileset_leaves_it_out(t, true, .Not_Found_Error, GREEN)
}

@(test)
empty_tiles__a_tile_without_data_draws_its_parent_only_where_a_sparse_tileset_leaves_it_out__case_3_sparse_no_content :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tile_without_data_draws_its_parent_only_where_a_sparse_tileset_leaves_it_out(t, true, .No_Content, RED)
}

@(test)
empty_tiles__a_tile_without_data_draws_its_parent_only_where_a_sparse_tileset_leaves_it_out__case_4_dense_not_found :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tile_without_data_draws_its_parent_only_where_a_sparse_tileset_leaves_it_out(t, false, .Not_Found, RED)
}

@(test)
empty_tiles__a_tile_without_data_draws_its_parent_only_where_a_sparse_tileset_leaves_it_out__case_5_dense_not_found_error :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tile_without_data_draws_its_parent_only_where_a_sparse_tileset_leaves_it_out(t, false, .Not_Found_Error, RED)
}

@(test)
empty_tiles__a_tile_without_data_draws_its_parent_only_where_a_sparse_tileset_leaves_it_out__case_6_dense_no_content :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tile_without_data_draws_its_parent_only_where_a_sparse_tileset_leaves_it_out(t, false, .No_Content, RED)
}

// A sparse tileset's ancestor draws in place of a tile the tileset leaves
// out from at most ten zoom levels above it: for a view past the tileset's
// last zoom, z12, above the tile there that the view's tiles are cut from.
// The tileset has only the tiles of `data_zoom`.
a_sparse_tileset_draws_an_ancestor_from_ten_zoom_levels_up :: proc(t: ^testing.T, data_zoom: i64, drawn: [4]u8) {
	if !testkit.require_device(t, has_device()) do return
	Env :: struct {
		data_zoom: i64,
		tile:      mln_engine.Data, // Strong.
	}
	env := Env{data_zoom, mln_wire.shared_bytes_create(full_tile())}
	answer := support.closure_create(env, proc(env: rawptr, zxy: [3]i64) -> mln_engine.Response {
		env := (^Env)(env)
		if zxy[0] != env.data_zoom {
			return mln_engine.response_absent_tile()
		}
		return mln_engine.response_ok(support.arc_clone(env.tile))
	}, proc(env: ^Env) {
		support.arc_release(env.tile)
	})
	source := `{ "type": "vector", "sparse": true, "maxzoom": 12, "tiles": ["{z}/{x}/{y}"] }`
	image := render(source, 14.0, {45.0, 45.0}, answer)
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect_value(t, pixel(&image, 128, 128), drawn)
}

@(test)
empty_tiles__a_sparse_tileset_draws_an_ancestor_from_ten_zoom_levels_up__case_1_ten_levels_up :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_sparse_tileset_draws_an_ancestor_from_ten_zoom_levels_up(t, 2, GREEN)
}

@(test)
empty_tiles__a_sparse_tileset_draws_an_ancestor_from_ten_zoom_levels_up__case_2_eleven_levels_up :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_sparse_tileset_draws_an_ancestor_from_ten_zoom_levels_up(t, 1, RED)
}

// The PNG of a green raster tile of 256 pixels a side: a strong reference.
@(require_results)
green_png :: proc() -> mln_engine.Data {
	green := mln_style.bitmap_image_make(mln_style.Premultiplied, {256, 256})
	defer mln_style.bitmap_image_destroy(&green)
	for i := 0; i < len(green.data); i += 4 {
		copy(green.data[i:], []u8{0, 255, 0, 255})
	}
	return mln_wire.shared_bytes_create(mln_engine.encode_png(&green))
}

// A raster tileset's tile that answers without content is there, with nothing
// in it: the ancestor that draws in place of a sibling the tileset leaves out
// doesn't draw over it. Tile 1/0/0 answers with a 204 and tile 1/1/0 with a
// 404, which the tileset's z0 tile stands in for.
@(test)
empty_tiles__an_ancestor_doesnt_draw_over_an_empty_raster_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	serve_tiles(&map_, answer_with(green_png(), empty_west_absent_east))
	still_map_load_json(
		&map_,
		`{
  "version": 8,
  "center": [0, 0],
  "zoom": 1,
  "sources": { "tiles": { "type": "raster", "tileSize": 512, "tiles": ["{z}/{x}/{y}"] } },
  "layers": [
    { "id": "background", "type": "background", "paint": { "background-color": "#f00" } },
    { "id": "layer", "source": "tiles", "type": "raster", "paint": { "raster-fade-duration": 0 } }
  ]
}`,
	)
	image := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&image)
	expect_pixel(t, &image, 64, 64, RED, "tile 1/0/0")
	expect_other_quarters_green(t, &image)
}

// Tile 1/0/0 is empty, tile 1/1/0 absent, and the others have data.
empty_west_absent_east :: proc(env: rawptr, zxy: [3]i64) -> mln_engine.Response {
	switch zxy {
	case {1, 0, 0}:
		return mln_engine.response_no_content()
	case {1, 1, 0}:
		return mln_engine.response_absent_tile()
	}
	return ok(env)
}

// In a mixed-zoom cover (pitched Mercator with zero LOD tolerance), near
// tiles at z12 of a sparse tileset search only down to z2 and stay empty,
// while far tiles at z11 reach a shared z1 ancestor (`1/1/0`) and render it.
// The z1 ancestor must not paint over the near z12 region—for raster masks
// or vector stencil clipping.
a_shared_ancestor_doesnt_paint_over_an_exhausted_sparse_region :: proc(t: ^testing.T, raster: bool, zoom: f64) {
	if !testkit.require_device(t, has_device()) do return
	payload := green_png() if raster else mln_wire.shared_bytes_create(full_tile())
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	settings := mln_engine.Camera_Settings_Options {
		max_pitch = mln_engine.Pitch_Limit(f64(60.0)),
	}
	expect_ok(mln_engine.map_set_camera_settings(&map_.map_, &settings))
	tile_options := mln_engine.Tile_Options {
		lod_zoom_tolerance = 0.0,
	}
	mln_engine.map_set_tile_options(&map_.map_, &tile_options)
	serve_tiles(&map_, answer_with(payload, proc(env: rawptr, zxy: [3]i64) -> mln_engine.Response {
			return ok(env) if zxy[0] == 1 else mln_engine.response_absent_tile()
		}))
	source := `{ "type": "vector", "sparse": true, "tiles": ["{z}/{x}/{y}"] }`
	layer := `{ "id": "layer", "source": "tiles", "type": "fill", "source-layer": "l", "paint": { "fill-color": "#0f0", "fill-antialias": false } }`
	if raster {
		source = `{ "type": "raster", "tileSize": 512, "tiles": ["{z}/{x}/{y}"] }`
		layer = `{ "id": "layer", "source": "tiles", "type": "raster", "paint": { "raster-fade-duration": 0 } }`
	}
	still_map_load_json(
		&map_,
		fmt.tprintf(
			`{{
  "version": 8,
  "center": [45, 45],
  "zoom": %s,
  "pitch": 60,
  "sources": {{ "tiles": %s }},
  "layers": [
    {{ "id": "background", "type": "background", "paint": {{ "background-color": "#f00" }} }},
    %s
  ]
}}`,
			number(zoom),
			source,
			layer,
		),
	)
	image := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&image)
	expect_pixel(t, &image, 128, 8, GREEN, "far z11 region reaches z1 ancestor")
	expect_pixel(t, &image, 128, 224, RED, "near z12 region stops at z2 and stays empty")
}

@(test)
empty_tiles__a_shared_ancestor_doesnt_paint_over_an_exhausted_sparse_region__case_1_vector :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_shared_ancestor_doesnt_paint_over_an_exhausted_sparse_region(t, false, 11.4)
}

@(test)
empty_tiles__a_shared_ancestor_doesnt_paint_over_an_exhausted_sparse_region__case_2_raster :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_shared_ancestor_doesnt_paint_over_an_exhausted_sparse_region(t, true, 11.1)
}

// Across the antimeridian on the full globe, an ancestor standing in for an
// absent sparse tile doesn't overwrite a loaded empty sibling's stencil mask
// (vector) or paint over it (raster). Looking at -179° E, 1/1/0 lies west of
// the antimeridian (left) and 1/0/0 east of it (right).
@(test)
empty_tiles__globe_antimeridian_vector_stencil_clips_ancestor_under_empty_sibling :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	tile := mln_wire.shared_bytes_create(full_tile())
	serve_tiles(&map_, answer_with(tile, proc(env: rawptr, zxy: [3]i64) -> mln_engine.Response {
			switch zxy {
			case {1, 1, 0}:
				return mln_engine.response_no_content()
			case {1, 0, 0}:
				return mln_engine.response_absent_tile()
			}
			return ok(env)
		}))
	still_map_load_json(
		&map_,
		`{
  "version": 8,
  "projection": { "type": "globe" },
  "center": [-179, 0],
  "zoom": 1.5,
  "sources": { "tiles": { "type": "vector", "sparse": true, "tiles": ["{z}/{x}/{y}"] } },
  "layers": [
    { "id": "background", "type": "background", "paint": { "background-color": "#f00" } },
    { "id": "layer", "source": "tiles", "type": "fill", "source-layer": "l",
      "paint": { "fill-color": "#0f0", "fill-antialias": false } }
  ]
}`,
	)
	image := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&image)
	expect_pixel(t, &image, 96, 96, RED, "empty tile 1/1/0 west of antimeridian")
	expect_pixel(t, &image, 160, 96, GREEN, "absent tile 1/0/0 east of antimeridian draws z0")
}

@(test)
empty_tiles__globe_antimeridian_raster_mask_excludes_empty_sibling :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	serve_tiles(&map_, answer_with(green_png(), empty_west_absent_east))
	still_map_load_json(
		&map_,
		`{
  "version": 8,
  "projection": { "type": "globe" },
  "center": [179, 0],
  "zoom": 1,
  "sources": { "tiles": { "type": "raster", "tileSize": 512, "tiles": ["{z}/{x}/{y}"] } },
  "layers": [
    { "id": "background", "type": "background", "paint": { "background-color": "#f00" } },
    { "id": "layer", "source": "tiles", "type": "raster", "paint": { "raster-fade-duration": 0 } }
  ]
}`,
	)
	image := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&image)
	expect_pixel(t, &image, 96, 96, GREEN, "absent tile 1/1/0 west of antimeridian draws z0")
	expect_pixel(t, &image, 160, 96, RED, "empty tile 1/0/0 east of antimeridian")
}

// A missing northwest tile needs the parent. Its northeast sibling is
// explicitly empty, and the two southern tiles have heat of their own.
@(test)
empty_tiles__a_sparse_heatmap_uses_the_parents_heat_only_in_the_missing_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	Env :: struct {
		parent, child: mln_engine.Data, // Strong.
	}
	env := Env {
		parent = mln_wire.shared_bytes_create(full_tile_with_id(1)),
		child  = mln_wire.shared_bytes_create(full_tile_with_id(2)),
	}
	serve_tiles(&map_, support.closure_create(env, proc(env: rawptr, zxy: [3]i64) -> mln_engine.Response {
			env := (^Env)(env)
			switch zxy {
			case {1, 0, 0}:
				return mln_engine.response_absent_tile()
			case {1, 1, 0}:
				return mln_engine.response_no_content()
			}
			return mln_engine.response_ok(support.arc_clone(env.parent if zxy[0] == 0 else env.child))
		}, proc(env: ^Env) {
			support.arc_release(env.parent)
			support.arc_release(env.child)
		}))
	still_map_load_json(
		&map_,
		`{
        "version": 8, "center": [0,0], "zoom": 1,
        "sources": {"tiles": {"type": "vector", "sparse": true, "tiles": ["{z}/{x}/{y}"]}},
        "layers": [{"id":"heat","type":"heatmap","source":"tiles","source-layer":"l",
            "layout":{"heatmap-geometry-mode":"polygon"},
            "paint":{"heatmap-weight":["case",["==",["id"],1],0.4,0.6],"heatmap-radius":12,
                "heatmap-color":["interpolate",["linear"],["heatmap-density"],0,"transparent",0.35,"lime",0.45,"lime",0.55,"blue",0.65,"blue",0.75,"red"]}}]
    }`,
	)
	image := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect_value(t, pixel(&image, 64, 64), GREEN)
	testing.expect_value(t, pixel(&image, 192, 64), [4]u8{})
	testing.expect_value(t, pixel(&image, 64, 192), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, pixel(&image, 192, 192), [4]u8{0, 0, 255, 255})
	seam := pixel(&image, 64, 128)
	testing.expectf(t, seam[0] == 0 && seam[1] > 0 && seam[2] > 0 && seam[3] == 255, "%v", seam)
	spill := pixel(&image, 129, 64)
	testing.expectf(t, spill[3] > 0 && spill[3] < 255, "%v", spill)
}

// Only the northwest tile is absent. Its parent has a point in each
// northern quadrant and a line across both. The northeast tile is empty.
@(test)
empty_tiles__a_sparse_heatmap_cuts_lines_and_selects_points_before_spreading_their_heat :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	parent := mln_wire.shared_bytes_create(
		tile_with_features(
		{
			{1, 1, {9, 4608, 3584}}, // Point at (2304, 1792)
			{2, 1, {9, 3584, 3584}}, // Point at (1792, 1792)
			{3, 2, {9, 3584, 3840, 10, 1024, 0}}, // Line from (1792, 1920) to (2304, 1920)
		},
		),
	)
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	serve_tiles(&map_, answer_with(parent, proc(env: rawptr, zxy: [3]i64) -> mln_engine.Response {
			if zxy == {1, 0, 0} {
				return mln_engine.response_absent_tile()
			}
			return ok(env) if zxy[0] == 0 else mln_engine.response_no_content()
		}))
	still_map_load_json(
		&map_,
		`{
        "version": 8, "center": [0,0], "zoom": 1,
        "sources": {"tiles": {"type": "vector", "sparse": true, "tiles": ["{z}/{x}/{y}"]}},
        "layers": [{"id":"heat","type":"heatmap","source":"tiles","source-layer":"l",
            "layout":{"heatmap-geometry-mode":"line"},
            "paint":{"heatmap-weight":["case",["boolean",["feature-state","hidden"],false],0,["==",["id"],1],0.1,1],"heatmap-radius":12,
                "heatmap-color":["interpolate",["linear"],["heatmap-density"],0,"transparent",0.2,"lime"]}}]
    }`,
	)
	image := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&image)
	expect_pixel(t, &image, 64, 64, GREEN, "point in missing tile")
	expect_pixel(t, &image, 192, 64, {}, "point in empty tile")
	expect_pixel(t, &image, 96, 96, GREEN, "line in missing tile")
	expect_pixel(t, &image, 160, 96, {}, "line in empty tile")
	testing.expect(t, pixel(&image, 129, 96)[3] > 0, "heat from the line end")

	point := mln_engine.feature_state_selector_with_source_layer(
		mln_engine.feature_state_selector_feature("tiles", u64(2)),
		"l",
	)
	defer mln_engine.feature_state_selector_destroy(&point)
	_, state_err := mln_engine.map_set_feature_state(&map_.map_, &point, feature_state_of({"hidden"}))
	expect_ok(state_err)
	updated := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&updated)
	expect_pixel(t, &updated, 64, 64, {}, "updated point weight in the parent")
	expect_pixel(t, &updated, 96, 96, GREEN, "line in the same parent")
}

// The missing 3/5/3 falls back to the root. Its siblings are empty. Takes
// `parent`, the root's tile, whose memory the map frees. Free the image with
// `mln_style.bitmap_image_destroy`.
@(require_results)
fallback_heatmap :: proc(camera: string, parent: [dynamic]u8) -> mln_style.Premultiplied_Image {
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	tile := mln_wire.shared_bytes_create(parent)
	serve_tiles(&map_, answer_with(tile, proc(env: rawptr, zxy: [3]i64) -> mln_engine.Response {
			switch zxy {
			case {0, 0, 0}:
				return ok(env)
			case {3, 5, 3}, {2, 2, 1}, {1, 1, 0}:
				return mln_engine.response_absent_tile()
			}
			return mln_engine.response_no_content()
		}))
	style := fmt.tprintf(
		`{{
        "version": 8, "zoom": 3, %s,
        "sources": {{"tiles": {{"type": "vector", "sparse": true, "tiles": ["{{z}}/{{x}}/{{y}}"]}}}},
        "layers": [{{"id":"heat","type":"heatmap","source":"tiles","source-layer":"l",
            "layout":{{"heatmap-geometry-mode":"line"}},
            "paint":{{"heatmap-radius":24,
                "heatmap-color":["interpolate",["linear"],["heatmap-density"],0,"transparent",0.2,"lime"]}}}}]
    }}`,
		camera,
	)
	still_map_load_json(&map_, style)
	return still_map_render(&map_)
}

// At zoom 3 the globe anchors the fallback near the camera, away from
// the middle of its zoom-0 tile. Its kernels stay over their features.
@(test)
empty_tiles__a_sparse_globe_heatmap_keeps_the_parent_point_and_line_in_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	parent := tile_with_features(
	{
		{1, 1, {9, 6016, 3968}}, // (3008, 1984)
		{2, 2, {9, 5952, 4032, 10, 128, 0}}, // (2976, 2016) to (3040, 2016)
	},
	)
	image := fallback_heatmap(`"center":[84.375,5.615986],"projection":{"type":"vertical-perspective"}`, parent)
	defer mln_style.bitmap_image_destroy(&image)
	expect_pixel(t, &image, 128, 128, GREEN, "point at the center")
	expect_pixel(t, &image, 128, 160, GREEN, "line south of the center")
}

// The missing 3/5/3 needs the parent. The point is in 3/4/3, five pixels
// west of the viewport, but the edge of its kernel is on screen.
@(test)
empty_tiles__heat_from_an_offscreen_part_of_a_fallback_reaches_the_viewport :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	parent := tile_with_features({{1, 1, {9, 5118, 3168}}}) // (2559, 1584)
	image := fallback_heatmap(`"center":[56.6015625,37.71859]`, parent)
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect_value(t, pixel(&image, 0, 128), GREEN)
}
