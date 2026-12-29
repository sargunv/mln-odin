#+test
#+private file
package mln_facade_tests_integration

// The tiles and symbols of maps drawn as a globe.

import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// The tiles of `source`, or of every source (nil), that the map started to
// parse after the first `from` of its events. Returns memory from `allocator`;
// free it with `delete`.
@(require_results)
parsed_since :: proc(
	map_: ^Still_Map,
	from: int,
	source: Maybe(string),
	allocator := context.allocator,
) -> []mln_engine.Data_Tile_ID {
	parsed := make([dynamic]mln_engine.Data_Tile_ID, allocator)
	for &event in map_.events[from:] {
		action := event.(mln_engine.Map_Event_Tile_Action) or_continue
		if action.op != .Start_Parse {
			continue
		}
		if wanted, ok := source.?; ok && wanted != action.source_id {
			continue
		}
		append(&parsed, action.id)
	}
	return parsed[:]
}

// Renders a still image, and returns the tiles of `source`, or of every
// source (nil), that the map started to parse for it, as `parsed_since` does.
@(require_results)
render_parsing :: proc(
	map_: ^Still_Map,
	source: Maybe(string),
	allocator := context.allocator,
) -> []mln_engine.Data_Tile_ID {
	from := len(map_.events)
	image_destroy(still_map_render(map_))
	return parsed_since(map_, from, source, allocator)
}

@(require_results)
globe_rendering :: proc(map_: ^Still_Map) -> bool {
	snapshot := mln_engine.map_snapshot(&map_.map_)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	return snapshot.globe_rendering
}

// Crossing the globe's hand-off to Mercator lays the tiles on screen out
// again, without the globe's subdivision, once: the frames after it parse
// none of them again.
@(test)
globe__the_globes_hand_off_lays_its_tiles_out_again_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	options := still_options_default()
	options.size = {512, 512}
	options.context_options.asset_path = strings.concatenate({fixtures_root(), "/test/fixtures/api/assets"})
	map_ := still_map_make(options)
	defer still_map_destroy(&map_)
	still_map_load_json(&map_, read_file("test/fixtures/api/water.json"))
	expect_ok(mln_engine.map_set_style_root_property(&map_.map_, "projection", `{"type":"globe"}`))
	// The fixtures have tile 10/163/395.
	center := ll(37.8, -122.5)
	still_map_jump(&map_, {center = center, zoom = 10.5})
	first_visit := render_parsing(&map_, "mapbox")
	defer delete(first_visit, context.allocator)
	testing.expect(t, globe_rendering(&map_))
	testing.expect(t, len(first_visit) != 0)

	// Zoom 12.5 is Mercator. The zoom 10 tiles stay on screen while their
	// children load.
	still_map_jump(&map_, {center = center, zoom = 12.5})
	parsed := render_parsing(&map_, "mapbox")
	defer delete(parsed, context.allocator)
	testing.expect(t, !globe_rendering(&map_))
	on_screen := mln_engine.data_tile_id_from_zxy(10, 163, 395)
	testing.expectf(t, slice.contains(first_visit, on_screen) && slice.contains(parsed, on_screen), "%v", parsed)

	again := render_parsing(&map_, "mapbox")
	defer delete(again, context.allocator)
	testing.expectf(t, len(again) == 0, "%v", again)
}

// The globe's zoom 0 tile takes the wrap of the world copy that the center
// is in, so it changes wrap whenever the center crosses the antimeridian.
// It is the same piece of the sphere in either, and isn't parsed again.
@(test)
globe__the_globe_keeps_its_tiles_across_the_antimeridian :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	options := still_options_default()
	options.size = {512, 512}
	map_ := still_map_make(options)
	defer still_map_destroy(&map_)
	ocean := mln_wire.shared_bytes_create(read_bytes("test/fixtures/map/globe_tile_masks/ocean.mvt"))
	requests := serve(&map_.context_, serving(ocean))
	defer support.arc_release(requests)
	still_map_load_json(
		&map_,
		`{"version": 8, "projection": {"type": "globe"},
            "sources": {"ocean": {"type": "vector", "tiles": ["a/{z}/{x}/{y}"]}},
            "layers": [{"id": "ocean", "type": "fill", "source": "ocean", "source-layer": "water",
                        "paint": {"fill-color": "blue"}}]}`,
	)

	still_map_jump(&map_, {center = ll(0.0, 179.0), zoom = 0.0})
	parsed := render_parsing(&map_, nil)
	defer delete(parsed, context.allocator)
	testing.expect(t, globe_rendering(&map_))
	testing.expect(t, len(parsed) != 0)
	for id in parsed {
		testing.expect_value(t, id, mln_engine.data_tile_id_from_zxy(0, 0, 0))
	}

	still_map_jump(&map_, {center = ll(0.0, 181.0)})
	parsed_again := render_parsing(&map_, nil)
	defer delete(parsed_again, context.allocator)
	// The map reports the center in the world copy that it wraps to.
	snapshot := mln_engine.map_snapshot(&map_.map_)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	center := snapshot.view.camera.center
	turns := (center.lon - 181.0) / 360.0
	testkit.expect_abs_diff_eq(t, turns, math.round(turns), epsilon = 1e-9)
	testing.expectf(t, len(parsed_again) == 0, "%d tiles parsed again: %v", len(parsed_again), parsed_again)
}

// A screen-aligned icon hides once the globe turns its anchor behind the
// planet, in the first frame after the turn.
@(test)
globe__the_globe_hides_a_screen_aligned_icon_once_its_anchor_is_behind_the_planet :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	SIDE :: u32(24)

	options := still_options_default()
	options.mode = .Continuous
	map_ := still_map_make(options)
	defer still_map_destroy(&map_)
	still_map_load_json(
		&map_,
		`{"version": 8, "projection": {"type": "vertical-perspective"},
            "sources": {"point": {"type": "geojson", "data": {"type": "Point", "coordinates": [30, 0]}}},
            "layers": [{"id": "background", "type": "background", "paint": {"background-color": "white"}},
                       {"id": "icon", "type": "symbol", "source": "point",
                        "layout": {"icon-image": "square", "icon-allow-overlap": true}}]}`,
	)
	square := plain_style_image("square", {SIDE, SIDE}, {255, 0, 0, 255})
	expect_ok(mln_engine.map_set_style_image(&map_.map_, square))
	still_map_jump(&map_, {center = ll(0.0, 0.0), zoom = 1.0})

	red_pixels :: proc(map_: ^Still_Map) -> (count: int) {
		image := still_map_image(map_)
		defer mln_style.bitmap_image_destroy(&image)
		for i := 0; i + 4 <= len(image.data); i += 4 {
			if image.data[i] > 200 && image.data[i + 1] < 60 && image.data[i + 2] < 60 {
				count += 1
			}
		}
		return count
	}
	frame_result_destroy(still_map_settle(&map_))
	testing.expect(t, red_pixels(&map_) > int(SIDE * SIDE / 2))

	// Turn the planet so that the icon's anchor is 130 degrees from the
	// center. A long fade keeps placement showing it at full opacity on the
	// next frame, so only the horizon test in the shader can hide it there.
	expect_ok(mln_engine.map_set_style_root_property(&map_.map_, "transition", `{"duration":30000}`))
	still_map_jump(&map_, {center = ll(0.0, -100.0)})
	turned := mln_engine.map_update_generation(&map_.map_)
	frame := still_map_frame(&map_)
	defer mln_engine.frame_result_destroy(&frame)
	testing.expect(t, frame.map_update_generation >= turned)
	testing.expect_value(t, red_pixels(&map_), 0)
}
