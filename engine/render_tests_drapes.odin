#+test
package mln_engine

// The terrain's drapes: the frame's tiles a drape draws, the drapes that hold a
// texture, and the meshes they share.

import "core:fmt"
import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// render_test.odin's `update_parameters` under a name of its own, for
// render_tests_terrain.odin, whose own proc of the name hides it. Takes
// ownership of `style_` and of `view`.
@(private, require_results)
render_tests_update_parameters :: proc(
	style_: ^mln_style.Shared_Style,
	view: View,
	mode: Map_Mode,
) -> Update_Parameters {
	return update_parameters(style_, view, mode)
}

@(private = "file", require_results)
tile :: proc(wrap: i16, z: u8, x, y: u32) -> Unwrapped_Tile_ID {
	return {wrap, mln_style.canonical_tile_id_make(z, x, y)}
}

// A drape draws the frame's tiles that overlap its tile, its own, its
// ancestors and its descendants: on Mercator those of its world copy, and
// on the globe, which has no world copies, those of every copy. Near the
// antimeridian, a zoom 0 drape in copy 0 draws the western zoom 1 tile
// that the globe's cover puts in copy 1, as its west half.
@(test)
render__tests__drapes__a_drape_draws_the_tiles_that_overlap_its_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	mercator := [?]Unwrapped_Tile_ID {
		tile(0, 3, 5, 2), // the drape's tile
		tile(0, 2, 2, 1), // its parent
		tile(0, 0, 0, 0), // the world's
		tile(0, 5, 21, 9), // a descendant
		tile(0, 3, 4, 2), // a neighbor
		tile(0, 4, 8, 4), // the neighbor's child
		tile(0, 2, 3, 1), // a cousin
		tile(1, 3, 5, 2), // the drape's tile in the next world copy
	}
	antimeridian := [?]Unwrapped_Tile_ID{tile(1, 1, 0, 0), tile(0, 1, 1, 0), tile(1, 2, 0, 1)}
	Case :: struct {
		ids:      []Unwrapped_Tile_ID,
		drape:    Unwrapped_Tile_ID,
		globe:    bool,
		expected: []Unwrapped_Tile_ID,
	}
	cases := [3]Case {
		{mercator[:], mercator[0], false, mercator[:4]},
		{antimeridian[:], tile(0, 0, 0, 0), true, antimeridian[:]},
		{antimeridian[:], tile(0, 0, 0, 0), false, antimeridian[1:2]},
	}
	for c_ in cases {
		render_tiles := make([dynamic]Render_Tile)
		defer {
			support.destroy_list(&render_tiles, render_tile_destroy)
		}
		for id in c_.ids {
			append(
				&render_tiles,
				render_tile_of_tile_id(id, unwrapped_tile_id_overscale_to(id, id.canonical.z), false),
			)
		}
		contents := make([]Maybe(Tile_Content), len(render_tiles), context.temp_allocator)
		found := make([]Found_Tile, len(render_tiles), context.temp_allocator)
		for &found_tile, index in found {
			found_tile = Found_Tile {
				tile = index,
				view = nil,
			}
		}
		source := Frame_Source_Tiles {
			tiles     = render_tiles[:],
			contents  = contents,
			found     = found,
			occluders = nil,
		}
		// For a layer whose input is `Raster_Tiles`.
		overlapping := frame_source_tiles_overlapping(
			source,
			Raster_Tiles,
			{0, len(found)},
			"raster",
			c_.drape,
			c_.globe,
		)
		drawn := make([dynamic]Unwrapped_Tile_ID, context.temp_allocator)
		for frame_tile in overlapping {
			append(&drawn, frame_tile.tile.id)
		}
		testing.expectf(
			t,
			slice.equal(c_.expected, drawn[:]),
			"drape %v, globe %v: expected %v, got %v",
			c_.drape,
			c_.globe,
			c_.expected,
			drawn,
		)
	}
}

// Answers every request at once with a PNG of sea level in the Mapbox
// encoding, (1 · 65536 + 134 · 256 + 160) · 0.1 − 10000 = 0 m, which a
// raster source draws as an opaque color. A new strong reference; release it
// with `file_source_release`.
@(private = "file", require_results)
sea_level :: proc() -> ^File_Source {
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {256, 256})
	defer mln_style.bitmap_image_destroy(&image)
	for start := 0; start < len(image.data); start += 4 {
		copy(image.data[start:][:4], []u8{1, 134, 160, 255})
	}
	bytes_ := mln_wire.shared_bytes_create(encode_png(&image))
	source := stub_file_source_create(.Synchronous)
	stub_file_source_set_global_response(
		source,
		support.closure_create(bytes_, proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
				return response_ok(support.arc_clone((^Data)(env)^))
			}, proc(env: ^Data) {
				support.arc_release(env^)
			}),
	)
	return &source.file_source
}

// A continuous map of `style` at zoom 2 over 10° E, 10° S, seen from above
// over a 256 px target, drawn until a frame of the camera on the terrain's
// ground is complete. Returns what `read` reads of its drapes then.
@(private = "file")
drapes_of :: proc(style: string, read: proc(drapes: ^Drapes) -> $R) -> R {
	style_ := mln_style.shared_style_create(style_of(style))
	defer support.arc_release(style_)
	size := mln_style.Size{256, 256}
	// The renderer's background work runs between its frames.
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make(size, &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, size)
	fmt.assertf(resize_err == nil, "resizes: %v", resize_err)
	center, center_err := mln_style.lat_lng_make(-10.0, 10.0)
	fmt.assertf(center_err == nil, "a location: %v", center_err)
	transform_jump_to(&transform, &Camera_Options{center = center, zoom = 2.0})
	file_source := sea_level()
	defer file_source_release(file_source)
	elevation: ^Elevation // Strong. May be nil.
	defer elevation_release(elevation)
	for {
		parameters := update_parameters(support.arc_clone(style_), view_clone(&transform.state.view), .Continuous)
		parameters.file_source = file_source_retain(file_source)
		parameters.elevation = elevation_retain(elevation)
		complete := false
		{
			update_ := support.arc_create(parameters, update_parameters_destroy)
			defer support.arc_release(update_)
			events := test_renderer_frame(&renderer, update_)
			defer test_renderer_events_destroy(events)
			for event in events {
				#partial switch e in event {
				case Renderer_Event_Render_Frame_Finished:
					complete = e.mode == .Full
				case Renderer_Event_Terrain_Elevation:
					elevation_release(elevation)
					elevation = elevation_retain((^Elevation)(e))
				case:
				}
			}
		}
		if complete {
			return read(&renderer.renderer.orchestrator.terrain.drapes)
		}
		pool_run_all(&pool_)
	}
}

// A stack has a drape with a texture only in the terrain tiles where its
// layers draw something, so a stack holds no memory where it draws
// nothing: here each raster's stack, only in the tile of its source's
// bounds, of a style whose circle splits two raster layers into two
// stacks.
@(test)
render__tests__drapes__a_stack_has_a_drape_texture_only_where_its_layers_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	TWO_STACKS :: `{
        "version": 8,
        "terrain": {"source": "dem"},
        "sources": {
            "dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "tileSize": 256, "maxzoom": 10},
            "north-west": {"type": "raster", "tiles": ["a/{z}/{x}/{y}.png"], "bounds": [-20, 10, -10, 20]},
            "south-east": {"type": "raster", "tiles": ["b/{z}/{x}/{y}.png"], "bounds": [20, -30, 30, -20]},
            "point": {"type": "geojson", "data": {"type": "Point", "coordinates": [10, -10]}}
        },
        "layers": [
            {"id": "north-west", "type": "raster", "source": "north-west", "paint": {"raster-fade-duration": 0}},
            {"id": "circle", "type": "circle", "source": "point"},
            {"id": "south-east", "type": "raster", "source": "south-east", "paint": {"raster-fade-duration": 0}}
        ]
    }`
	overscaled :: proc(x, y: u32) -> Overscaled_Tile_ID {
		return overscaled_tile_id_make(2, 0, mln_style.canonical_tile_id_make(2, x, y))
	}
	expected := [?]Drapes_Textured_Result{{overscaled(1, 1), 0}, {overscaled(2, 2), 1}}
	textured := drapes_of(TWO_STACKS, proc(drapes: ^Drapes) -> []Drapes_Textured_Result {
		return drapes_textured(drapes)
	})
	defer delete(textured, context.allocator)
	// Compared as sets.
	same := true
	for drape in expected {
		same &&= slice.contains(textured, drape)
	}
	for drape in textured {
		same &&= slice.contains(expected[:], drape)
	}
	testing.expectf(t, same, "expected %v, got %v", expected, textured)
}

// The drapes that a tile overlaps draw its one value: each draws the same
// mesh of a raster source's one tile, which covers the world.
@(test)
render__tests__drapes__the_drapes_a_tile_overlaps_draw_its_one_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	ONE_TILE_UNDER_EVERY_DRAPE :: `{
        "version": 8,
        "terrain": {"source": "dem"},
        "sources": {
            "dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "tileSize": 256, "maxzoom": 10},
            "world": {"type": "raster", "tiles": ["a/{z}/{x}/{y}.png"], "maxzoom": 0}
        },
        "layers": [{"id": "world", "type": "raster", "source": "world", "paint": {"raster-fade-duration": 0}}]
    }`
	meshes := drapes_of(ONE_TILE_UNDER_EVERY_DRAPE, proc(drapes: ^Drapes) -> []Drapes_Meshes_Result {
		return drapes_meshes(drapes, 0)
	})
	defer {
		for drape in meshes {
			delete(drape.meshes)
		}
		delete(meshes, context.allocator)
	}
	if !testing.expectf(t, len(meshes) > 1, "the tile under more than one drape: %v", meshes) {
		return
	}
	first := meshes[0].meshes[:]
	testing.expectf(t, len(first) == 1, "one draw of the tile in each drape: %v", meshes)
	for drape in meshes {
		testing.expectf(
			t,
			slice.equal(first, drape.meshes[:]),
			"the drape of %v draws another mesh: expected %v, got %v",
			drape.tile_id,
			first,
			drape.meshes,
		)
	}
}
