#+test
#+private file
package mln_engine

// A map over terrain draws a drape again only when what it shows changed: its
// layers or their values, the tiles or image they draw, their feature state,
// the style's images, the zoom and the globe's scale, or the bearing for a
// layer that draws by it, but not for a hillshade lit from the viewport, which
// the surface shades. A byte cap halves the drapes of the tiles farthest from
// the center first.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

SIDE :: 256

// A white map with a raster layer, a fill whose color follows the feature
// state "hover", and a line, over a terrain of flat ground.
STYLE :: `{
    "version": 8,
    "transition": {"duration": 0},
    "terrain": {"source": "dem"},
    "sources": {
        "dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "tileSize": 256, "maxzoom": 10},
        "raster": {"type": "raster", "tiles": ["raster/{z}/{x}/{y}.png"], "tileSize": 256},
        "shapes": {
            "type": "geojson",
            "data": {
                "type": "Feature",
                "id": 1,
                "properties": {},
                "geometry": {"type": "Polygon", "coordinates": [[[-80, 50], [-70, 50], [-70, 60], [-80, 60], [-80, 50]]]}
            }
        }
    },
    "layers": [
        {"id": "background", "type": "background", "paint": {"background-color": "white"}},
        {"id": "raster", "type": "raster", "source": "raster", "paint": {"raster-opacity": 0.5}},
        {
            "id": "fill",
            "type": "fill",
            "source": "shapes",
            "paint": {"fill-color": ["case", ["boolean", ["feature-state", "hover"], false], "red", "blue"]}
        },
        {"id": "line", "type": "line", "source": "shapes", "paint": {"line-width": 4}}
    ]
}`

// A PNG of 256 pixels a side, every pixel `pixel`. Free it with
// `response_destroy`.
@(require_results)
png_ :: proc(pixel: [4]u8) -> Response {
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {256, 256})
	defer mln_style.bitmap_image_destroy(&image)
	for i in 0 ..< len(image.data) / 4 {
		image.data[i * 4 + 0] = pixel[0]
		image.data[i * 4 + 1] = pixel[1]
		image.data[i * 4 + 2] = pixel[2]
		image.data[i * 4 + 3] = pixel[3]
	}
	return response_ok(mln_wire.shared_bytes_create(encode_png(&image)))
}

// The raster tile that `Tiles` holds back.
Tiles_Held :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	held:      Maybe(mln_style.Canonical_Tile_ID), // guarded by mutex
}

// Answers every tile request at once, sea level for the DEM, grey for the
// raster source, but the raster tile `held`, which waits until released. Made
// by `tiles_default`; free one with `tiles_destroy`.
Tiles :: struct {
	held:   ^Tiles_Held, // Strong.
	source: ^Stub_File_Source, // Strong.
}

// The tile that `resource` asks for, and whether it is a DEM's.
requested_tile :: proc(resource: ^Resource) -> (tile: mln_style.Canonical_Tile_ID, dem: bool) {
	data, ok := resource.tile_data.?
	fmt.assertf(ok, "only tiles are requested")
	return mln_style.canonical_tile_id_make(data.z, data.x, data.y), strings.has_prefix(data.url_template, "dem/")
}

@(require_results)
tiles_holding :: proc(held: Maybe(mln_style.Canonical_Tile_ID)) -> Tiles {
	held_ := support.arc_create(Tiles_Held{held = held})
	source := stub_file_source_create(.Synchronous)
	stub_file_source_set_global_response(
		source,
		support.closure_create(support.arc_clone(held_), proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
				held := (^^Tiles_Held)(env)^
				tile, dem := requested_tile(resource)
				if !dem {
					sync.mutex_guard(&held.mutex)
					if held_tile, ok := held.held.?; ok && held_tile == tile {
						return nil
					}
				}
				return tiles_response(dem)
			}, proc(env: ^^Tiles_Held) {
				support.arc_release(env^)
			}),
	)
	return {held = held_, source = source}
}

// Free it with `response_destroy`.
@(require_results)
tiles_response :: proc(dem: bool) -> Response {
	// (1 * 65536 + 134 * 256 + 160) * 0.1 - 10000 = 0 m.
	return png_({1, 134, 160, 255} if dem else {128, 128, 128, 255})
}

// A new strong reference; release it with `file_source_release`.
@(require_results)
tiles_file_source :: proc(self: ^Tiles) -> ^File_Source {
	return file_source_retain(&self.source.file_source)
}

// Answers the held tile.
tiles_release :: proc(self: ^Tiles) {
	if sync.mutex_guard(&self.held.mutex) {
		self.held.held = nil
	}
	stub_file_source_respond_held(self.source, proc(resource: ^Resource) -> (response: Response, ok: bool) {
		_, dem := requested_tile(resource)
		return tiles_response(dem), true
	})
}

@(require_results)
tiles_default :: proc() -> Tiles {
	return tiles_holding(nil)
}

tiles_destroy :: proc(self: ^Tiles) {
	support.arc_release(self.held)
	support.arc_release(self.source)
	self^ = {}
}

// The number of requests that `self` holds.
@(require_results)
tiles_held_count :: proc(self: ^Tiles) -> int {
	held := stub_file_source_held(self.source)
	defer stub_file_source_resources_destroy(&held)
	return len(held)
}

// A source and a tile of it.
Tile_Work_Tile :: struct {
	source:  string, // Owned.
	tile_id: Overscaled_Tile_ID,
}

// The tiles that the renderer requested and that weren't answered yet, and
// those being parsed, as its events tell. Made by `tile_work_make`; free it
// with `tile_work_destroy`.
Tile_Work :: struct {
	unanswered: map[Tile_Work_Tile]struct{}, // Owned.
	parsing:    map[Tile_Work_Tile]struct{}, // Owned.
}

@(require_results)
tile_work_make :: proc() -> Tile_Work {
	return {unanswered = make(map[Tile_Work_Tile]struct{}), parsing = make(map[Tile_Work_Tile]struct{})}
}

// Copies `source_id` where it keeps it.
tile_work_record :: proc(self: ^Tile_Work, op: Tile_Operation, source_id: string, id: Overscaled_Tile_ID) {
	insert :: proc(set: ^map[Tile_Work_Tile]struct{}, tile: Tile_Work_Tile) {
		if tile not_in set^ {
			set[Tile_Work_Tile{strings.clone(tile.source), tile.tile_id}] = {}
		}
	}
	remove :: proc(set: ^map[Tile_Work_Tile]struct{}, tile: Tile_Work_Tile) {
		if tile in set^ {
			key, _ := delete_key(set, tile)
			delete(key.source)
		}
	}
	tile := Tile_Work_Tile{source_id, id}
	switch op {
	case .Requested_From_Cache, .Requested_From_Network:
		insert(&self.unanswered, tile)
	case .Load_From_Cache, .Load_From_Network:
		remove(&self.unanswered, tile)
	case .Start_Parse:
		insert(&self.parsing, tile)
	case .End_Parse:
		remove(&self.parsing, tile)
	case .Error, .Cancelled:
		remove(&self.unanswered, tile)
		remove(&self.parsing, tile)
	}
}

// Whether the renderer waits for no tile but `held` unanswered ones.
@(require_results)
tile_work_idle :: proc(self: ^Tile_Work, held: int) -> bool {
	return len(self.unanswered) == held && len(self.parsing) == 0
}

tile_work_destroy :: proc(self: ^Tile_Work) {
	for tile in self.unanswered {
		delete(tile.source)
	}
	delete(self.unanswered)
	for tile in self.parsing {
		delete(tile.source)
	}
	delete(self.parsing)
	self^ = {}
}

// A drape's tile and stack.
Tile_Stack :: Drapes_Textured_Result

// The tiles and stacks of drapes, in order, each once. A map's procs make
// theirs from the map's `sets`, which frees them with the map, and the set
// operations from the allocator of their first operand.
Tile_Stacks :: [dynamic]Tile_Stack

// The order of a `BTreeSet`: by tile, then stack.
tile_stack_cmp :: proc(a, b: Tile_Stack) -> slice.Ordering {
	if order := overscaled_tile_id_cmp(a.tile_id, b.tile_id); order != .Equal {
		return order
	}
	return slice.cmp(a.stack, b.stack)
}

tile_stacks_insert :: proc(set: ^Tile_Stacks, drape: Tile_Stack) {
	index := 0
	for index < len(set) && tile_stack_cmp(set[index], drape) == .Less {
		index += 1
	}
	if index < len(set) && tile_stack_cmp(set[index], drape) == .Equal {
		return
	}
	inject_at(set, index, drape)
}

// The set of `drapes`, which can be in any order.
@(require_results)
tile_stacks_from :: proc(drapes: []Tile_Stack, allocator: runtime.Allocator) -> Tile_Stacks {
	set := make(Tile_Stacks, 0, len(drapes), allocator)
	for drape in drapes {
		tile_stacks_insert(&set, drape)
	}
	return set
}

// The drapes of either set.
@(require_results)
tile_stacks_union :: proc(a: Tile_Stacks, b: []Tile_Stack) -> Tile_Stacks {
	set := tile_stacks_from(a[:], a.allocator)
	for drape in b {
		tile_stacks_insert(&set, drape)
	}
	return set
}

// The tiles of `drapes`, each with `stack`.
@(require_results)
in_stack :: proc(drapes: Tile_Stacks, stack: int) -> Tile_Stacks {
	set := make(Tile_Stacks, 0, len(drapes), drapes.allocator)
	for drape in drapes {
		tile_stacks_insert(&set, {drape.tile_id, stack})
	}
	return set
}

// Expects two equal sets; a literal `expected` lists its drapes in order.
expect_drapes :: proc(
	t: ^testing.T,
	expected: []Tile_Stack,
	found: Tile_Stacks,
	message := "the drapes",
	loc := #caller_location,
) {
	same := len(expected) == len(found)
	for i := 0; same && i < len(expected); i += 1 {
		same = tile_stack_cmp(expected[i], found[i]) == .Equal
	}
	testing.expectf(t, same, "%s: expected %v, found %v", message, expected, found, loc = loc)
}

expect_none :: proc(t: ^testing.T, drawn: Tile_Stacks, message := "drapes drawn again", loc := #caller_location) {
	testing.expectf(t, len(drawn) == 0, "%s: %v", message, drawn, loc = loc)
}

Shared_Atomic_Bool :: struct {
	using arc:   support.Arc,
	atomic_bool: bool, // atomic
}

// A continuous map of `STYLE`, at zoom 2 over 10 degrees E, 10 degrees S,
// seen from above over four terrain tiles, drawn frame by frame.
//
// A movable value; free it with `draped_map_destroy`. A frame that fails ends
// the test.
Draped_Map :: struct {
	renderer:      Test_Renderer, // Owned.
	tiles:         Tiles, // Owned.
	style:         ^mln_style.Shared_Style, // Strong.
	transform:     Transform, // Owned.
	// The ground the renderer last told of, which the updates carry, as a map's
	// do. May be nil.
	elevation:     ^Elevation, // Strong.
	// The terrain options the updates carry.
	terrain:       Terrain_Options,
	// Whether the updates report the camera as moving.
	camera_moving: bool,
	// The still image request that the updates carry, or 0 for none.
	still_image:   Still_Image_Id,
	// The held frame clock carried in updates, if any.
	time_point:    Maybe(time.Tick),
	// The screen's pixel ratio that the updates carry.
	pixel_ratio:   f32,
	work:          Tile_Work, // Owned.
	// The pool of the renderer's background work, which runs between its
	// frames.
	pool:          Pool, // Owned.
	// Set as a task arrives for the pool.
	queued:        ^Shared_Atomic_Bool, // Strong.
	// What the sets and lists that the map's procs return are allocated from.
	// In a box of its own, as the map moves.
	sets:          ^mem.Dynamic_Arena, // Owned.
}

// Takes ownership of `tiles`. Free it with `draped_map_destroy`.
@(require_results)
draped_map_make :: proc(tiles: Tiles) -> Draped_Map {
	return draped_map_with_style(tiles, registry(), STYLE)
}

// Takes ownership of `tiles` and of `registry_`, a strong reference. Free it with
// `draped_map_destroy`.
@(require_results)
draped_map_with_style :: proc(tiles: Tiles, registry_: ^Registry, json_: string) -> Draped_Map {
	pool_ := pool_local()
	queued := support.arc_create(Shared_Atomic_Bool{atomic_bool = false})
	pool_set_waker(&pool_, support.arc_closure_create(support.arc_clone(queued), proc(env: rawptr) {
			sync.atomic_store_explicit(&(^^Shared_Atomic_Bool)(env)^.atomic_bool, true, .Seq_Cst)
		}, proc(env: ^^Shared_Atomic_Bool) {
			support.arc_release(env^)
		}))
	transform := transform_make(.Height_Only)
	resize_err := transform_resize(&transform, {SIDE, SIDE})
	fmt.assertf(resize_err == nil, "resizes: %v", resize_err)
	transform_jump_to(&transform, &Camera_Options{center = lat_lng(-10.0, 10.0), zoom = 2.0})
	style_ := mln_style.shared_style_create(style_with_registry(registry_, json_))
	sets := new(mem.Dynamic_Arena)
	mem.dynamic_arena_init(sets)
	return {
		style = style_,
		renderer = test_renderer_with_registry({SIDE, SIDE}, registry_, &pool_),
		tiles = tiles,
		transform = transform,
		elevation = nil,
		terrain = TERRAIN_OPTIONS_DEFAULT,
		camera_moving = false,
		still_image = 0,
		time_point = nil,
		pixel_ratio = 1.0,
		work = tile_work_make(),
		pool = pool_,
		queued = queued,
		sets = sets,
	}
}

draped_map_destroy :: proc(self: ^Draped_Map) {
	test_renderer_destroy(&self.renderer)
	tiles_destroy(&self.tiles)
	support.arc_release(self.style)
	transform_destroy(&self.transform)
	elevation_release(self.elevation)
	tile_work_destroy(&self.work)
	pool_destroy(&self.pool)
	support.arc_release(self.queued)
	if self.sets != nil {
		mem.dynamic_arena_destroy(self.sets)
		free(self.sets)
	}
	self^ = {}
}

// Draws a frame, and returns whether everything it shows had loaded,
// whether it requested an immediate repaint, any scheduled repaint time,
// and the tiles and stacks of the drapes it drew.
draped_map_frame_info :: proc(
	self: ^Draped_Map,
) -> (
	full: bool,
	repaint: bool,
	repaint_at: Maybe(time.Tick),
	drawn: Tile_Stacks,
) {
	file_source := tiles_file_source(&self.tiles)
	parameters := update_parameters(support.arc_clone(self.style), view_clone(&self.transform.state.view), .Continuous)
	parameters.file_source = file_source
	parameters.terrain = self.terrain
	parameters.elevation = elevation_retain(self.elevation)
	parameters.camera_moving = self.camera_moving
	parameters.still_image = self.still_image
	parameters.time_point = self.time_point
	parameters.pixel_ratio = self.pixel_ratio
	update := support.arc_create(parameters, update_parameters_destroy)
	defer support.arc_release(update)
	events := test_renderer_frame(&self.renderer, update)
	defer test_renderer_events_destroy(events)
	for &event in events {
		#partial switch &e in event {
		case Renderer_Event_Render_Frame_Finished:
			fmt.assertf(e.error == nil, "the frame failed: %v", e.error)
			full = e.mode == .Full
			repaint = e.repaint == Repaint(Repaint_Now{})
			switch requested in e.repaint {
			case Repaint_At:
				repaint_at = time.Tick(requested)
			case Repaint_Idle, Repaint_Now:
				repaint_at = nil
			}
		case Renderer_Event_Terrain_Elevation:
			elevation_release(self.elevation)
			self.elevation = elevation_retain((^Elevation)(e))
		case Renderer_Event_Tile_Action:
			tile_work_record(&self.work, e.op, e.source_id, data_tile_id_unwrap_to(e.id, 0))
		case:
		}
	}
	allocator := mem.dynamic_arena_allocator(self.sets)
	listed := drapes_drawn(draped_map_drapes(self), allocator)
	stats := draped_map_stats(self)
	fmt.assertf(len(listed) == stats.drapes_drawn, "drew %v, but counted %d", listed, stats.drapes_drawn)
	return full, repaint, repaint_at, tile_stacks_from(listed, allocator)
}

// Draws a frame, and returns whether everything it shows had loaded,
// whether it requested another repaint, and the tiles and stacks of the
// drapes it drew.
draped_map_frame_status :: proc(self: ^Draped_Map) -> (full: bool, repaint: bool, drawn: Tile_Stacks) {
	full, repaint, _, drawn = draped_map_frame_info(self)
	return
}

// Draws a frame, and returns whether everything it shows had loaded and
// the tiles and stacks of the drapes it drew.
draped_map_frame :: proc(self: ^Draped_Map) -> (full: bool, drawn: Tile_Stacks) {
	full, _, drawn = draped_map_frame_status(self)
	return
}

draped_map_frame_drawn :: proc(self: ^Draped_Map) -> Tile_Stacks {
	_, drawn := draped_map_frame(self)
	return drawn
}

// Draws frames, and runs the background work they start between them,
// until the renderer waits for nothing but the held tile, and then one
// more. Returns the tiles and stacks of the drapes they drew.
draped_map_settle :: proc(self: ^Draped_Map) -> Tile_Stacks {
	drawn := make(Tile_Stacks, mem.dynamic_arena_allocator(self.sets))
	for {
		drawn = tile_stacks_union(drawn, draped_map_frame_drawn(self)[:])
		worked := sync.atomic_exchange_explicit(&self.queued.atomic_bool, false, .Seq_Cst)
		pool_run_all(&self.pool)
		if !worked && tile_work_idle(&self.work, tiles_held_count(&self.tiles)) {
			return tile_stacks_union(drawn, draped_map_frame_drawn(self)[:])
		}
	}
}

// The tiles and stacks of the drapes that have a texture.
@(require_results)
draped_map_textured :: proc(self: ^Draped_Map) -> Tile_Stacks {
	allocator := mem.dynamic_arena_allocator(self.sets)
	listed := drapes_textured(draped_map_drapes(self), allocator)
	return tile_stacks_from(listed, allocator)
}

// The sides of the drapes, by tile, in the cover's order.
@(require_results)
draped_map_sides :: proc(self: ^Draped_Map) -> []Drapes_Sizes_Result {
	return drapes_sizes(draped_map_drapes(self), mem.dynamic_arena_allocator(self.sets))
}

// The sides of the drapes' textures, by tile and stack, in the cover's order.
@(require_results)
draped_map_texture_sides :: proc(self: ^Draped_Map) -> []Drapes_Texture_Sides_Result {
	return drapes_texture_sides(draped_map_drapes(self), mem.dynamic_arena_allocator(self.sets))
}

// The drapes of the map's terrain. Borrowed: valid while the map stays in
// place.
@(require_results)
draped_map_drapes :: proc(self: ^Draped_Map) -> ^Drapes {
	return &self.renderer.renderer.orchestrator.terrain.drapes
}

@(require_results)
draped_map_stats :: proc(self: ^Draped_Map) -> mln_gfx.Terrain_Stats {
	return renderer_rendering_stats(&self.renderer.renderer).terrain
}

// Takes ownership of `edit`.
draped_map_edit :: proc(self: ^Draped_Map, edit: mln_style.Edit) {
	style_ := mln_style.style_clone(&self.style.style)
	err := mln_style.style_apply(&style_, edit)
	fmt.assertf(err == nil, "the edit applies: %v", err)
	support.arc_release(self.style)
	self.style = mln_style.shared_style_create(style_)
}

// Adds the first layer of `json_`, a style's, with its sources, before
// the layer `before` or on top.
draped_map_add_layer :: proc(self: ^Draped_Map, json_: string, before: Maybe(string)) {
	registry_ := registry()
	defer support.arc_release(registry_)
	parsed, err := mln_style.style_from_json(registry_.style, json_)
	fmt.assertf(err == nil, "the style: %v", err)
	defer mln_style.style_destroy(&parsed)
	sources := mln_style.source_list_iter(parsed.sources)
	for source in mln_style.source_list_iter_next(&sources) {
		draped_map_edit(self, mln_style.Edit_Add_Source(ready(mln_style.source_clone(source))))
	}
	layers := mln_style.layer_list_iter(parsed.layers)
	layer_, ok := mln_style.layer_list_iter_next(&layers)
	fmt.assertf(ok, "the layer")
	before_: Maybe(string)
	if id, named := before.?; named {
		before_ = strings.clone(id)
	}
	draped_map_edit(self, mln_style.Edit_Add_Layer{layer = mln_style.layer_clone(layer_), before = before_})
}

@(require_results)
lat_lng :: proc(lat, lon: f64) -> mln_style.Lat_Lng {
	location, err := mln_style.lat_lng_make(lat, lon)
	fmt.assertf(err == nil, "a location: %v", err)
	return location
}

zoom_to :: proc(map_: ^Draped_Map, zoom: f64) {
	transform_jump_to(&map_.transform, &Camera_Options{zoom = zoom})
}

// The edit that sets a layer's property to `value`, JSON text.
@(require_results)
set_layer_property :: proc(layer_, name, json_: string) -> mln_style.Edit {
	value, err := serde_json.from_str(json_)
	fmt.assertf(err == nil, "a JSON value: %v", err)
	return mln_style.Edit_Set_Layer_Property{layer = strings.clone(layer_), name = strings.clone(name), value = value}
}

// `x` as JSON text, in temp memory.
@(require_results)
float_text :: proc(x: f64) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f64(&b, x)
	return strings.to_string(b)
}

// `millis` ms after `start`.
@(require_results)
after :: proc(start: time.Tick, millis: int) -> time.Tick {
	return time.tick_add(start, time.Duration(millis) * time.Millisecond)
}

// The map, settled, and the tiles and stacks of its drapes, one stack over
// four tiles. Takes ownership of `tiles`. Free the map, and with it the set, with
// `draped_map_destroy`.
settled :: proc(t: ^testing.T, tiles: Tiles) -> (map_: Draped_Map, drapes: Tile_Stacks) {
	map_ = draped_map_make(tiles)
	draped_map_settle(&map_)
	drapes = draped_map_textured(&map_)
	testing.expectf(t, len(drapes) == 4, "drapes: %v", drapes)
	return
}

// The terrain tile at zoom 2 north-west of the view's center, which holds
// the shapes.
@(require_results)
north_west :: proc() -> Overscaled_Tile_ID {
	return overscaled_tile_id_make(2, 0, mln_style.canonical_tile_id_make(2, 1, 1))
}

@(test)
render__tests__drape_redraws__a_map_at_rest_draws_no_drape_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	full, drawn := draped_map_frame(&map_)
	testing.expect(t, full)
	expect_none(t, drawn)
	expect_drapes(t, drapes[:], draped_map_textured(&map_))
}

// A change of the zoom changes what a drape shows, line widths and the
// layers' values, so every drape draws again, once.
@(test)
render__tests__drape_redraws__a_zoom_change_draws_every_drape_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	zoom_to(&map_, 2.1)
	drawn := draped_map_frame_drawn(&map_)
	expect_drapes(t, drapes[:], draped_map_textured(&map_), "the same drapes cover the view")
	expect_drapes(t, drapes[:], drawn)
	expect_none(t, draped_map_frame_drawn(&map_), "the drapes are drawn again once only")
}

// A pan that keeps the view over the same terrain tiles keeps their
// drapes.
@(test)
render__tests__drape_redraws__a_pan_keeps_the_drapes :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(-9.0, 11.0)})
	drawn := draped_map_settle(&map_)
	expect_drapes(t, drapes[:], draped_map_textured(&map_), "the same drapes cover the view")
	expect_none(t, drawn)
}

@(test)
render__tests__drape_redraws__tilting_the_camera_reuses_drapes_whose_resolution_is_unchanged :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := draped_map_make(tiles_default())
	defer draped_map_destroy(&map_)
	testing.expect(t, transform_set_limits(&map_.transform, camera_limits_fixed()) == nil)
	transform_jump_to(&map_.transform, &Camera_Options{zoom = 2.1})
	_ = draped_map_settle(&map_)
	sides := draped_map_sides(&map_)
	transform_jump_to(&map_.transform, &Camera_Options{pitch = 2.0})
	drawn := draped_map_settle(&map_)
	expect_sides(t, sides, draped_map_sides(&map_))
	expect_none(t, drawn)
}

// On the globe, a drape's lines take their width from the globe's pixel
// scale, so a change of it at the same zoom, as through the projection's
// transition, draws the drapes again, once.
@(test)
render__tests__drape_redraws__a_change_of_the_globes_scale_draws_every_drape_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	globe :: proc(transition: f64) -> View_Projection {
		projection, err := view_projection_between(
			mln_style.map_projection_mercator(),
			mln_style.map_projection_vertical_perspective(),
			transition,
		)
		fmt.assertf(err == nil, "a blend: %v", err)
		return projection
	}
	map_ := draped_map_make(tiles_default())
	defer draped_map_destroy(&map_)
	transform_set_projection(&map_.transform, globe(1.0))
	draped_map_settle(&map_)
	drapes := draped_map_textured(&map_)
	transform_set_projection(&map_.transform, globe(0.5))
	drawn := draped_map_frame_drawn(&map_)
	expect_drapes(t, drapes[:], draped_map_textured(&map_), "the same drapes cover the view")
	expect_drapes(t, drapes[:], drawn)
	expect_none(t, draped_map_frame_drawn(&map_), "the drapes are drawn again once only")
}

// A circle at one point, in the north-west drape's tile.
CIRCLE :: `{
    "version": 8,
    "sources": {
        "point": {"type": "geojson", "data": {"type": "Point", "coordinates": [-75, 55]}}
    },
    "layers": [{"id": "circle", "type": "circle", "source": "point"}]
}`

// Another layer of `CIRCLE`'s source.
SECOND_CIRCLE :: `{
    "version": 8,
    "sources": {},
    "layers": [{"id": "circle2", "type": "circle", "source": "point"}]
}`

// A change of a layer in the second of two stacks draws only that stack's
// drapes again.
@(test)
render__tests__drape_redraws__a_paint_change_in_a_stack_draws_only_its_drapes_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	draped_map_add_layer(&map_, CIRCLE, "raster")
	draped_map_settle(&map_)
	both := tile_stacks_union(in_stack(drapes, 0), in_stack(drapes, 1)[:])
	expect_drapes(t, both[:], draped_map_textured(&map_), "two stacks that both draw in every tile")
	expect_none(t, draped_map_frame_drawn(&map_))
	draped_map_edit(&map_, set_layer_property("raster", "raster-opacity", "0.7"))
	second := in_stack(drapes, 1)
	expect_drapes(t, second[:], draped_map_frame_drawn(&map_))
	expect_none(t, draped_map_frame_drawn(&map_), "the drapes are drawn again once only")
}

// New data for a source draws again the drapes whose tiles show something
// else.
@(test)
render__tests__drape_redraws__new_data_draws_the_drapes_whose_tiles_changed_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, _ := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	geojson_, parse_err := geojson.geo_json_from_str(
		`{
        "type": "Feature",
        "id": 1,
        "properties": {},
        "geometry": {"type": "Polygon", "coordinates": [[[-60, 50], [-50, 50], [-50, 60], [-60, 60], [-60, 50]]]}
    }`,
	)
	testing.expectf(t, parse_err == nil, "the GeoJSON parses: %v", parse_err)
	options := mln_style.geo_json_options_default_options()
	defer support.arc_release(options)
	data, err := test_geo_json_create(geojson_, options)
	testing.expectf(t, err == nil, "the data: %v", err)
	draped_map_edit(&map_, set_data("shapes", data))
	// The source indexes its new data in the background before its tiles
	// lay out again.
	drawn := draped_map_settle(&map_)
	drawn = tile_stacks_union(drawn, draped_map_settle(&map_)[:])
	expect_drapes(t, {{north_west(), 0}}, drawn, "only the north-west tile shows the polygon")
}

// The drapes' keys don't tell what the style's images draw.
@(test)
render__tests__drape_redraws__a_new_image_draws_every_drape_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	pixels := make([dynamic]u8)
	for _ in 0 ..< 4 {
		append(&pixels, 255, 0, 0, 255)
	}
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {2, 2},
		data = pixels,
	}
	style_image, err := mln_style.style_image_make(
		strings.clone("red"),
		image,
		1.0,
		false,
		make(mln_style.Image_Stretches),
		make(mln_style.Image_Stretches),
		nil,
		nil,
		nil,
	)
	testing.expectf(t, err == nil, "an image: %v", err)
	draped_map_edit(&map_, support.arc_create(style_image, mln_style.style_image_destroy))
	expect_drapes(t, drapes[:], draped_map_frame_drawn(&map_))
	expect_none(t, draped_map_frame_drawn(&map_))
}

@(test)
render__tests__drape_redraws__a_new_source_tile_draws_the_drapes_it_overlaps_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	held := mln_style.canonical_tile_id_make(3, 3, 3)
	map_, drapes := settled(t, tiles_holding(held))
	defer draped_map_destroy(&map_)
	testing.expect(t, tiles_held_count(&map_.tiles) != 0, "the held tile was requested")
	tiles_release(&map_.tiles)
	drawn := draped_map_settle(&map_)
	overlapping := make(Tile_Stacks, drapes.allocator)
	for drape in drapes {
		if mln_style.canonical_tile_id_is_child_of(held, drape.tile_id.canonical) {
			tile_stacks_insert(&overlapping, drape)
		}
	}
	testing.expect_value(t, len(overlapping), 1)
	expect_drapes(t, overlapping[:], drawn)
}

@(test)
render__tests__drape_redraws__a_feature_state_change_draws_its_drapes_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, _ := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	hover := feature_state_make()
	defer mln_style.sorted_map_destroy(&hover)
	mln_style.sorted_map_insert(&hover, strings.clone("hover"), true)
	renderer_set_feature_state(&map_.renderer.renderer, "shapes", nil, "1", &hover)
	expect_drapes(t, {{north_west(), 0}}, draped_map_frame_drawn(&map_))
	expect_none(t, draped_map_frame_drawn(&map_))
}

// A line translated in the viewport, which draws by the bearing, in the
// north-west tile.
VIEWPORT_SHIFTED_LINE :: `{
    "version": 8,
    "sources": {
        "shifted": {"type": "geojson", "data": {"type": "LineString", "coordinates": [[-80, 50], [-70, 60]]}}
    },
    "layers": [{
        "id": "shifted",
        "type": "line",
        "source": "shifted",
        "paint": {"line-width": 8, "line-translate": [20, 0], "line-translate-anchor": "viewport"}
    }]
}`

// A hillshade of the DEM's tiles, lit from the viewport, as hillshades are
// by default.
VIEWPORT_LIT_HILLSHADE :: `{
    "version": 8,
    "sources": {
        "hills": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "tileSize": 256, "maxzoom": 10}
    },
    "layers": [{"id": "hillshade", "type": "hillshade", "source": "hills"}]
}`

// A fill that multiplies what is under it, in the north-west tile.
MULTIPLIED_FILL :: `{
    "version": 8,
    "sources": {
        "multiplied": {
            "type": "geojson",
            "data": {"type": "Polygon", "coordinates": [[[-80, 50], [-70, 50], [-70, 60], [-80, 50]]]}
        }
    },
    "layers": [{"id": "multiplied", "type": "fill", "source": "multiplied", "paint": {"fill-layer-blend": "multiply"}}]
}`

// A turn of the map draws again the drapes of a stack with a layer that
// draws by the bearing, and only them, whatever the bearing: none for the
// layers that draw the same at every bearing; the stack over a circle
// with a line translated in the viewport, while the stack under it keeps
// its drapes; none for a hillshade lit from the viewport, which has a
// stack to itself whose drapes hold its slopes for the surface to shade
// with the frame's bearing; and every drape of the one stack of a layer
// that blends over such a hillshade, over its colors.
@(test)
render__tests__drape_redraws__a_rotation_draws_again_only_the_stacks_that_draw_by_the_bearing :: proc(t: ^testing.T) {
	testkit.begin(t)
	Added :: struct {
		layer:  string,
		before: Maybe(string),
	}
	Case :: struct {
		layers:   []Added,
		// From the drapes of the settled map, those that have a texture with
		// `layers`, and those that a turn draws.
		expected: proc(drapes: Tile_Stacks) -> (textured, turned: Tile_Stacks),
	}
	cases := [4]Case{{layers = {}, expected = proc(drapes: Tile_Stacks) -> (textured, turned: Tile_Stacks) {
				return drapes, nil
			}}, {
			layers = {{CIRCLE, nil}, {VIEWPORT_SHIFTED_LINE, nil}},
			expected = proc(drapes: Tile_Stacks) -> (textured, turned: Tile_Stacks) {
				shifted := tile_stacks_from({{north_west(), 1}}, drapes.allocator)
				return tile_stacks_union(shifted, drapes[:]), shifted
			},
		}, {
			layers = {{VIEWPORT_LIT_HILLSHADE, "fill"}},
			expected = proc(drapes: Tile_Stacks) -> (textured, turned: Tile_Stacks) {
				stacks := tile_stacks_union(
					tile_stacks_union(in_stack(drapes, 0), in_stack(drapes, 1)[:]),
					{{north_west(), 2}},
				)
				return stacks, nil
			},
		}, {
			layers = {{VIEWPORT_LIT_HILLSHADE, "fill"}, {MULTIPLIED_FILL, nil}},
			expected = proc(drapes: Tile_Stacks) -> (textured, turned: Tile_Stacks) {
				return drapes, drapes
			},
		}}
	for case_ in cases {
		map_, drapes := settled(t, tiles_default())
		defer draped_map_destroy(&map_)
		limits_err := transform_set_limits(&map_.transform, camera_limits_fixed())
		testing.expectf(t, limits_err == nil, "takes the limits: %v", limits_err)
		for added in case_.layers {
			draped_map_add_layer(&map_, added.layer, added.before)
		}
		draped_map_settle(&map_)
		textured, turned := case_.expected(drapes)
		expect_drapes(t, textured[:], draped_map_textured(&map_), fmt.tprintf("%v", case_.layers))
		for bearing in ([2]f64{1.0, 2.0}) {
			transform_jump_to(&map_.transform, &Camera_Options{bearing = bearing})
			drawn := draped_map_frame_drawn(&map_)
			expect_drapes(
				t,
				turned[:],
				drawn,
				fmt.tprintf("the drapes drawn at bearing %s: %v", float_text(bearing), case_.layers),
			)
		}
		drawn := draped_map_frame_drawn(&map_)
		expect_none(t, drawn, fmt.tprintf("a drape drawn again at the same bearing: %v", case_.layers))
	}
}

// The center at `longitude`, at 10 degrees S.
@(require_results)
center :: proc(longitude: f64) -> Camera_Options {
	return {center = lat_lng(-10.0, longitude)}
}

// Once the map's center crosses the antimeridian, the terrain tiles over
// the same ground are in another world copy, and the map has the drapes
// that a map that started there has.
@(test)
render__tests__drape_redraws__a_pan_across_the_antimeridian_drapes_as_a_new_map_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := draped_map_make(tiles_default())
	defer draped_map_destroy(&map_)
	east := center(179.0)
	transform_jump_to(&map_.transform, &east)
	draped_map_settle(&map_)
	before := draped_map_textured(&map_)
	west := center(-179.0)
	transform_jump_to(&map_.transform, &west)
	draped_map_settle(&map_)
	// The tiles over the ground in view before, a world copy west.
	crossed := false
	textured := draped_map_textured(&map_)
	for drape in before {
		shifted := drape
		shifted.tile_id.wrap -= 1
		for found in textured {
			crossed ||= tile_stack_cmp(found, shifted) == .Equal
		}
	}
	testing.expectf(
		t,
		crossed,
		"the view crossed into another world copy: %v, then %v",
		before,
		draped_map_textured(&map_),
	)

	fresh := draped_map_make(tiles_default())
	defer draped_map_destroy(&fresh)
	fresh_west := center(-179.0)
	transform_jump_to(&fresh.transform, &fresh_west)
	draped_map_settle(&fresh)
	expect_drapes(
		t,
		draped_map_textured(&fresh)[:],
		draped_map_textured(&map_),
		"the drapes of a map that started there",
	)
	expect_sides(t, draped_map_sides(&fresh), draped_map_sides(&map_))
}

expect_sides :: proc(
	t: ^testing.T,
	expected, found: []Drapes_Sizes_Result,
	message := "the drapes' sides",
	loc := #caller_location,
) {
	same := len(expected) == len(found)
	for i := 0; same && i < len(expected); i += 1 {
		same =
			expected[i].size == found[i].size &&
			overscaled_tile_id_cmp(expected[i].tile_id, found[i].tile_id) == .Equal
	}
	testing.expectf(t, same, "%s: expected %v, found %v", message, expected, found, loc = loc)
}

// The rendering stats count the drapes, their bytes and what each frame
// drew of them.
@(test)
render__tests__drape_redraws__the_rendering_stats_count_the_drapes :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	draped_map_edit(&map_, set_layer_property("line", "line-color", `"green"`))
	draped_map_frame(&map_)
	terrain := draped_map_stats(&map_)
	// The DEM's tiles of 256 pixels make terrain tiles of 512, and drapes
	// of 1024 texels a side, with their mips, which draw with a depth and
	// stencil of that side, and no layer composite.
	testing.expect_value(t, terrain.drapes, len(drapes))
	testing.expect_value(t, u64(terrain.mem_drapes), u64(len(drapes)) * DRAPE_BYTES + DEPTH_STENCIL_BYTES)
	testing.expectf(
		t,
		terrain.drapes_drawn == len(drapes),
		"the line's stack: drew %d drapes, not %d",
		terrain.drapes_drawn,
		len(drapes),
	)

	draped_map_frame(&map_)
	at_rest := draped_map_stats(&map_)
	testing.expect_value(t, at_rest.drapes_drawn, 0)
	testing.expect_value(t, at_rest.mem_drapes, terrain.mem_drapes)
}

// A drape of 1024 texels a side, with its mips, and a depth and stencil of
// that side.
DRAPE_BYTES :: u64(4 * 1024 * 1024 * 4 / 3)
DEPTH_STENCIL_BYTES :: u64(4 * 1024 * 1024)

// A memory limit under what the drapes would hold halves the drapes of the
// tiles farthest from the view's center, last in the cover, which draw
// again once, smaller; every tile keeps its drape. Raised again, it lets
// them draw again at their whole side.
@(test)
render__tests__drape_redraws__a_memory_limit_halves_the_drapes_of_the_farthest_tiles_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	whole := draped_map_sides(&map_)
	for &drape in whole {
		drape.size = 1024
	}
	expect_sides(t, whole, draped_map_sides(&map_))

	map_.terrain.drape_memory_limit = 4 * DRAPE_BYTES + DEPTH_STENCIL_BYTES - 1
	drawn := draped_map_frame_drawn(&map_)
	sides := draped_map_sides(&map_)
	if !testing.expect(t, len(sides) != 0 && len(whole) >= 3) {
		return
	}
	last := sides[len(sides) - 1].tile_id
	expect_sides(t, {whole[0], whole[1], whole[2], {last, 512}}, sides, "the farthest tile's drape halved")
	expect_drapes(t, {{last, 0}}, drawn, "the halved drape draws again")
	terrain := draped_map_stats(&map_)
	testing.expectf(
		t,
		terrain.drapes == len(drapes),
		"every tile keeps its drape: %d drapes, not %d",
		terrain.drapes,
		len(drapes),
	)
	testing.expectf(t, u64(terrain.mem_drapes) < 4 * DRAPE_BYTES + DEPTH_STENCIL_BYTES, "%v", terrain)
	expect_none(t, draped_map_frame_drawn(&map_), "the drapes are drawn again once only")

	map_.terrain.drape_memory_limit = nil
	expect_drapes(t, {{last, 0}}, draped_map_frame_drawn(&map_))
	expect_sides(t, whole, draped_map_sides(&map_))
}

// A zoom change draws again only the stacks whose layers depend on zoom:
// a stack with plain background and constant raster, a viewport-lit hillshade
// stack, and a fill colored only by feature-state keep their drapes across
// zoom changes; a line stack (or a stack with a zoom-interpolated paint
// property) draws again.
@(test)
render__tests__drape_redraws__a_zoom_change_draws_again_only_the_stacks_that_draw_by_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	draped_map_add_layer(&map_, VIEWPORT_LIT_HILLSHADE, "fill")
	draped_map_add_layer(&map_, CIRCLE, "line")
	draped_map_settle(&map_)
	// Stack 0: background + raster (constant opacity).
	// Stack 1: viewport-lit hillshade.
	// Stack 2: fill (feature-state expression, zoom-constant; only in north-west).
	// Stack 3: line (only in north-west).
	expected_textured := tile_stacks_union(
		tile_stacks_union(in_stack(drapes, 0), in_stack(drapes, 1)[:]),
		{{north_west(), 2}, {north_west(), 3}},
	)
	expect_drapes(t, expected_textured[:], draped_map_textured(&map_))
	expect_none(t, draped_map_frame_drawn(&map_))

	zoom_to(&map_, 2.1)
	expect_drapes(t, {{north_west(), 3}}, draped_map_frame_drawn(&map_), "only the line stack redraws")
	expect_none(t, draped_map_frame_drawn(&map_))

	// An unrelated global-state edit keeps every drape.
	draped_map_edit(&map_, mln_style.Edit_Set_Global_State{name = strings.clone("unused"), value = true})
	expect_none(t, draped_map_frame_drawn(&map_), "unrelated global state keeps drapes")

	// A zoom-dependent paint expression on raster makes stack 0 redraw on zoom,
	// while the hillshade and feature-state fill stacks still keep their drapes.
	draped_map_edit(
		&map_,
		set_layer_property("raster", "raster-opacity", `["interpolate", ["linear"], ["zoom"], 0, 0.2, 10, 0.8]`),
	)
	first := in_stack(drapes, 0)
	expect_drapes(t, first[:], draped_map_frame_drawn(&map_))
	zoom_to(&map_, 2.2)
	expected := tile_stacks_union(first, {{north_west(), 3}})
	expect_drapes(
		t,
		expected[:],
		draped_map_frame_drawn(&map_),
		"zoom-interpolated raster and line stacks redraw, hillshade and fill keep drapes",
	)
	expect_none(t, draped_map_frame_drawn(&map_))
}

// Continuous zooming defers zoom-only drape redraws while zoom stays within
// the step threshold, requests a repaint, redraws once zoom drifts past the
// threshold, and refines to the exact zoom once zooming stops. Style edits
// and still-image requests during active zoom redraw immediately.
@(test)
render__tests__drape_redraws__continuous_zoom_defers_drape_redraws_until_step_or_settle :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)

	// First zoom step from rest (camera_moving == false) redraws immediately.
	zoom_to(&map_, 2.05)
	_, repaint, drawn := draped_map_frame_status(&map_)
	expect_drapes(t, drapes[:], drawn)
	testing.expect(t, !repaint)

	// Consecutive zoom frames within 0.5 zoom of 2.05 defer and request repaint.
	for zoom in ([2]f64{2.15, 2.35}) {
		zoom_to(&map_, zoom)
		_, repaint, drawn = draped_map_frame_status(&map_)
		expect_none(t, drawn, fmt.tprintf("deferred at zoom %s", float_text(zoom)))
		testing.expectf(t, repaint, "repaint requested while deferred at zoom %s", float_text(zoom))
	}

	// Crossing the 0.5 zoom step staggers redraws at 2 drapes/frame (nearest first).
	zoom_to(&map_, 2.60)
	first_batch: Tile_Stacks
	_, repaint, first_batch = draped_map_frame_status(&map_)
	testing.expectf(t, len(first_batch) == 2, "staggered to 2 drapes on step frame: %v", first_batch)
	testing.expect(t, repaint, "immediate repaint requested for remaining 2 drapes")

	// Next frame at zoom 2.60 drains the remaining 2 drapes.
	second_batch: Tile_Stacks
	_, repaint, second_batch = draped_map_frame_status(&map_)
	testing.expect_value(t, len(second_batch), 2)
	expect_drapes(
		t,
		drapes[:],
		tile_stacks_union(first_batch, second_batch[:]),
		"all 4 drapes updated across 2 frames",
	)
	testing.expect(t, !repaint)

	// Consecutive zoom steps defer, then refine progressively (2/frame) when zoom settles.
	zoom_to(&map_, 2.65)
	_, _, drawn = draped_map_frame_status(&map_)
	expect_drapes(t, drapes[:], drawn, "first jump after rest redraws immediately")
	zoom_to(&map_, 2.70)
	_, repaint, drawn = draped_map_frame_status(&map_)
	expect_none(t, drawn)
	testing.expect(t, repaint)

	// Zoom stops changing: follow-up frames refine 2 drapes/frame to exact zoom 2.70.
	r1, r2: Tile_Stacks
	_, repaint, r1 = draped_map_frame_status(&map_)
	testing.expectf(t, len(r1) == 2, "first refine batch draws 2 drapes: %v", r1)
	testing.expect(t, repaint)
	_, repaint, r2 = draped_map_frame_status(&map_)
	testing.expectf(t, len(r2) == 2, "second refine batch draws remaining 2 drapes: %v", r2)
	expect_drapes(t, drapes[:], tile_stacks_union(r1, r2[:]))
	testing.expect(t, !repaint)
	_, repaint, drawn = draped_map_frame_status(&map_)
	expect_none(t, drawn)
	testing.expect(t, !repaint)

	// Style edits and still-image requests during active zoom redraw immediately.
	map_.camera_moving = true
	zoom_to(&map_, 2.65)
	_, repaint, drawn = draped_map_frame_status(&map_)
	expect_none(t, drawn, "camera_moving defers from the first zoom frame")
	testing.expect(t, repaint)

	zoom_to(&map_, 2.60)
	draped_map_edit(&map_, set_layer_property("line", "line-color", `"green"`))
	_, repaint, drawn = draped_map_frame_status(&map_)
	expect_drapes(t, drapes[:], drawn, "style edit redraws immediately even while zooming")
	testing.expect(t, !repaint)

	zoom_to(&map_, 2.55)
	_, repaint, drawn = draped_map_frame_status(&map_)
	expect_none(t, drawn)
	testing.expect(t, repaint)

	map_.still_image = still(1)
	zoom_to(&map_, 2.50)
	_, repaint, drawn = draped_map_frame_status(&map_)
	expect_drapes(t, drapes[:], drawn, "still image request redraws immediately even while zooming")
	testing.expect(t, !repaint)
	map_.still_image = 0

	// A held gesture whose zoom stops changing refines (2/frame) instead of looping.
	zoom_to(&map_, 2.45)
	_, repaint, drawn = draped_map_frame_status(&map_)
	expect_none(t, drawn)
	testing.expect(t, repaint)

	g1, g2: Tile_Stacks
	_, repaint, g1 = draped_map_frame_status(&map_)
	testing.expect_value(t, len(g1), 2)
	testing.expect(t, repaint)
	_, repaint, g2 = draped_map_frame_status(&map_)
	expect_drapes(t, drapes[:], tile_stacks_union(g1, g2[:]), "held gesture refines once zoom pauses")
	testing.expect(t, !repaint)
}

// A zoom step on `hillshade-illumination-anchor` that switches a standalone
// hillshade between viewport lighting (slopes) and map lighting (shaded
// colors) redraws immediately even while actively zooming.
@(test)
render__tests__drape_redraws__a_hillshade_lighting_mode_switch_redraws_while_zooming :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	// Isolate hillshade in its own stack (stack 1) regardless of whether it is
	// viewport-lit or map-lit, by bracketing it with non-draped circle layers.
	draped_map_add_layer(&map_, CIRCLE, "fill")
	draped_map_add_layer(&map_, VIEWPORT_LIT_HILLSHADE, "fill")
	draped_map_add_layer(&map_, SECOND_CIRCLE, "fill")
	draped_map_edit(
		&map_,
		set_layer_property(
			"hillshade",
			"hillshade-illumination-anchor",
			`["step", ["zoom"], "viewport", 2.15, "map"]`,
		),
	)
	draped_map_settle(&map_)
	hillshade := in_stack(drapes, 1)
	expect_none(t, draped_map_frame_drawn(&map_))

	// Crossing the step while actively zooming (within ZOOM_DRAPE_STEP)
	// switches stack 1 from lit (slopes) to unlit (colors) and must redraw.
	map_.camera_moving = true
	zoom_to(&map_, 2.20)
	_, _, drawn := draped_map_frame_status(&map_)
	expect_drapes(t, hillshade[:], drawn, "standalone hillshade stack must redraw when lighting mode flips")
}

// Under a memory limit that leaves every drape the same side, a hillshade that
// switches between slopes and colors draws into a texture of the format of what
// it then holds, not into the one it had, or one that a drape of the other kind
// let go of.
@(test)
render__tests__drape_redraws__a_hillshade_lighting_mode_switch_draws_at_an_unchanged_side :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	draped_map_add_layer(&map_, CIRCLE, "fill")
	draped_map_add_layer(&map_, VIEWPORT_LIT_HILLSHADE, "fill")
	draped_map_add_layer(&map_, SECOND_CIRCLE, "fill")
	map_.terrain.drape_memory_limit = DRAPE_BYTES
	// While it moves, the map keeps the textures that its drapes let go of.
	map_.camera_moving = true
	draped_map_settle(&map_)
	sides := draped_map_texture_sides(&map_)
	for drape in sides {
		testing.expectf(t, drape.side == sides[0].side, "one side: %v", sides)
	}
	hillshade := in_stack(drapes, 1)
	for anchor in ([?]string{`"map"`, `"viewport"`, `"map"`}) {
		draped_map_edit(&map_, set_layer_property("hillshade", "hillshade-illumination-anchor", anchor))
		expect_drapes(t, hillshade[:], draped_map_settle(&map_), anchor)
		now := draped_map_texture_sides(&map_)
		testing.expectf(t, slice.equal(now, sides), "%s: %v, not %v", anchor, now, sides)
	}
}

// A paint transition that finishes on the same frame as a zoom move redraws
// immediately so the drape does not stay stuck on a mid-transition sample.
@(test)
render__tests__drape_redraws__a_finishing_paint_transition_redraws_even_while_zooming :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	start := start_time()
	map_.time_point = start
	draped_map_edit(&map_, mln_style.Property_Transition{duration = 100 * time.Millisecond})
	draped_map_frame(&map_)

	// Start a 100ms paint transition on line-opacity at `start`.
	draped_map_edit(&map_, set_layer_property("line", "line-opacity", "0.2"))
	_, repaint, drawn := draped_map_frame_status(&map_)
	expect_drapes(t, drapes[:], drawn)
	testing.expect(t, repaint)

	// Mid-transition while zooming: redraws (transition active).
	map_.camera_moving = true
	map_.time_point = after(start, 50)
	zoom_to(&map_, 2.05)
	_, repaint, drawn = draped_map_frame_status(&map_)
	expect_drapes(t, drapes[:], drawn, "active transition redraws while zooming")
	testing.expect(t, repaint)

	// On the completion frame, `has_transition` becomes false; moving zoom
	// on that frame must still draw the final transitioned value.
	map_.time_point = after(start, 100)
	zoom_to(&map_, 2.10)
	_, repaint, drawn = draped_map_frame_status(&map_)
	expect_drapes(t, drapes[:], drawn, "transition completion frame redraws even while zooming")
	testing.expect(t, !repaint)

	// Once the completed frame is drawn, subsequent zoom frames defer again
	// and schedule a settle repaint via `repaint_at`.
	deferred_at := after(start, 150)
	map_.time_point = deferred_at
	zoom_to(&map_, 2.15)
	repaint_at: Maybe(time.Tick)
	_, repaint, repaint_at, drawn = draped_map_frame_info(&map_)
	expect_none(t, drawn, "post-transition zoom frame defers")
	testing.expect(t, !repaint, "zoom-only deferral waits for settle timer rather than immediate repaint")
	testing.expect_value(t, repaint_at, after(deferred_at, 100))
}

// With a frame clock, zoom-only deferral schedules a settle repaint via
// `repaint_at` so brief gaps between camera updates do not flush deferred
// drapes mid-motion, while ending motion or reaching the settle deadline
// refines drapes progressively (2/frame) and goes idle.
@(test)
render__tests__drape_redraws__zoom_deferral_debounces_settle_with_repaint_at :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	start := start_time()
	map_.time_point = start
	draped_map_frame(&map_)

	// Zoom moves while camera_moving: defers and schedules settle at +100ms.
	map_.camera_moving = true
	map_.time_point = after(start, 16)
	zoom_to(&map_, 2.05)
	_, repaint, repaint_at, drawn := draped_map_frame_info(&map_)
	expect_none(t, drawn)
	testing.expect(t, !repaint)
	testing.expect_value(t, repaint_at, after(start, 116))

	// An inter-event frame 16ms later with unchanged zoom stays deferred.
	map_.time_point = after(start, 32)
	_, repaint, repaint_at, drawn = draped_map_frame_info(&map_)
	expect_none(t, drawn, "inter-event frame must not prematurely flush deferred drapes")
	testing.expect(t, !repaint)
	testing.expect_value(t, repaint_at, after(start, 116))

	// Once the 100ms settle deadline passes (even with camera_moving still true),
	// drapes refine progressively (2/frame) with immediate repaint until exact.
	map_.time_point = after(start, 116)
	r1, r2: Tile_Stacks
	_, repaint, repaint_at, r1 = draped_map_frame_info(&map_)
	testing.expect_value(t, len(r1), 2)
	testing.expect(t, repaint)
	testing.expect(t, repaint_at == nil)

	map_.time_point = after(start, 132)
	_, repaint, repaint_at, r2 = draped_map_frame_info(&map_)
	expect_drapes(t, drapes[:], tile_stacks_union(r1, r2[:]))
	testing.expect(t, !repaint)
	testing.expect(t, repaint_at == nil)

	// Ending camera_moving on the same frame that zoom reaches its final value
	// starts refining immediately without waiting for the 100ms settle timer.
	map_.camera_moving = true
	map_.time_point = after(start, 200)
	zoom_to(&map_, 2.10)
	_, _, _, drawn = draped_map_frame_info(&map_)
	expect_none(t, drawn)

	map_.camera_moving = false
	map_.time_point = after(start, 216)
	zoom_to(&map_, 2.12)
	e1, e2: Tile_Stacks
	_, repaint, repaint_at, e1 = draped_map_frame_info(&map_)
	testing.expectf(t, len(e1) == 2, "ending camera motion on final zoom frame begins refine immediately: %v", e1)
	testing.expect(t, repaint)
	testing.expect(t, repaint_at == nil)
	map_.time_point = after(start, 232)
	_, repaint, repaint_at, e2 = draped_map_frame_info(&map_)
	expect_drapes(t, drapes[:], tile_stacks_union(e1, e2[:]))
	testing.expect(t, !repaint)
	testing.expect(t, repaint_at == nil)
}

// When zooming across a terrain tile boundary, brand-new child tiles render
// progressively (2/frame) while the remaining children sample their retired
// parent's drape texture at the child's UV sub-rect; once all children finish
// rendering, the retired parent goes.
@(test)
render__tests__drape_redraws__new_child_drapes_sample_retired_ancestor_while_rendering_progressively :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	map_ := draped_map_make(tiles_default())
	defer draped_map_destroy(&map_)
	// Center on (0, 0), the seam of 4 tiles at every zoom level z >= 1.
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(0.0, 0.0), zoom = 2.0})
	draped_map_settle(&map_)
	testing.expect_value(t, len(draped_map_textured(&map_)), 4)

	// Zoom into z=3.5 so 4 brand-new z=3 child tiles replace the 4 settled z=2 tiles.
	zoom_to(&map_, 3.5)
	_, repaint, drawn1 := draped_map_frame_status(&map_)
	drapes := draped_map_drapes(&map_)
	stand_ins := drapes_stand_ins(drapes)
	defer delete(stand_ins, context.allocator)
	testing.expectf(t, len(drawn1) == 2, "caps brand-new child drapes to 2 on the split frame: %v", drawn1)
	testing.expectf(t, len(stand_ins) == 2, "remaining 2 child drapes sample their retired z=2 parents: %v", stand_ins)
	testing.expectf(
		t,
		drapes_retired_count(drapes) == 2,
		"only the 2 referenced retired parents are held: %d",
		drapes_retired_count(drapes),
	)
	testing.expect(t, repaint, "immediate repaint requested to finish remaining child drapes")
	for stand_in in stand_ins {
		tile, coords := stand_in.tile_id, stand_in.uv_transform
		testing.expect_value(t, tile.canonical.z, 3)
		testing.expectf(
			t,
			coords[0] == 0.5,
			"z=3 child samples a 0.5x0.5 sub-rect of its z=2 parent: %s",
			float_text(f64(coords[0])),
		)
		testing.expectf(t, coords[1] == 0.0 || coords[1] == 0.5, "offset_x=%s", float_text(f64(coords[1])))
		testing.expectf(t, coords[2] == 0.0 || coords[2] == 0.5, "offset_y=%s", float_text(f64(coords[2])))
	}

	// Next frame renders the remaining 2 child drapes and releases all retired
	// parents.
	drawn2: Tile_Stacks
	_, repaint, drawn2 = draped_map_frame_status(&map_)
	testing.expect_value(t, len(drawn2), 2)
	testing.expect(t, !repaint)
	drapes = draped_map_drapes(&map_)
	stand_ins_left := drapes_stand_ins(drapes)
	defer delete(stand_ins_left, context.allocator)
	testing.expect(t, len(stand_ins_left) == 0, "no stand-ins remain after draining")
	testing.expectf(
		t,
		drapes_retired_count(drapes) == 0,
		"retired parents are dropped once all children render: %d",
		drapes_retired_count(drapes),
	)

	// Under a memory cap sized for 4 drapes, 2 new children + 2 retired parents
	// coexist within the cap on frame 1 (keeping the 2-drape budget), and frame 2
	// finishes the remaining 2 children without exceeding the cap.
	limit := 4 * DRAPE_BYTES + DEPTH_STENCIL_BYTES
	map_.terrain.drape_memory_limit = limit
	zoom_to(&map_, 4.5)
	capped1, capped2: Tile_Stacks
	_, repaint, capped1 = draped_map_frame_status(&map_)
	terrain1 := draped_map_stats(&map_)
	testing.expectf(
		t,
		len(capped1) == 2,
		"keeps 2-drape budget when coexisting children + parents fit cap: %v",
		capped1,
	)
	testing.expect(t, repaint)
	testing.expectf(t, u64(terrain1.mem_drapes) <= limit, "frame 1 within cap: %v", terrain1)
	testing.expect_value(t, drapes_retired_count(draped_map_drapes(&map_)), 2)

	_, repaint, capped2 = draped_map_frame_status(&map_)
	terrain2 := draped_map_stats(&map_)
	testing.expectf(t, len(capped2) == 2, "finishes remaining 2 children on frame 2: %v", capped2)
	testing.expect(t, !repaint)
	testing.expectf(t, u64(terrain2.mem_drapes) <= limit, "frame 2 within cap: %v", terrain2)
	testing.expect_value(t, drapes_retired_count(draped_map_drapes(&map_)), 0)
}

// How long the overlay's repaint request waits.
DELAY :: 2 * time.Second

// Both the `Dynamic_Layer_Handler` of its layer type, reference counted, and,
// as a copy in a box, the `Dynamic_Layer_Instance` of its layers.
Overlay :: struct {
	using arc:              support.Arc, // Zero in an instance.
	dynamic_layer_handler:  Dynamic_Layer_Handler, // Zero in an instance.
	dynamic_layer_instance: Dynamic_Layer_Instance, // Zero in a handler.
	split:                  time.Tick,
	contents_allocator:     runtime.Allocator, // An instance's box is from it.
}

@(rodata)
overlay_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = overlay_create_instance,
}

@(rodata)
overlay_instance_vtable := Dynamic_Layer_Instance_VTable {
	prepare = overlay_prepare,
	destroy = overlay_instance_destroy,
}

// Returns one strong reference.
@(require_results)
overlay_create :: proc(split: time.Tick) -> ^Dynamic_Layer_Handler {
	self := support.arc_create(Overlay{split = split})
	self.dynamic_layer_handler = {
		owner  = &self.arc,
		vtable = &overlay_handler_vtable,
	}
	return &self.dynamic_layer_handler
}

overlay_create_instance :: proc(
	handler: ^Dynamic_Layer_Handler,
	_values: ^Dynamic_Layer_Values,
	allocator: runtime.Allocator,
) -> ^Dynamic_Layer_Instance {
	self := container_of(handler, Overlay, "dynamic_layer_handler")
	instance := new(Overlay, allocator)
	instance.dynamic_layer_instance.vtable = &overlay_instance_vtable
	instance.split = self.split
	instance.contents_allocator = allocator
	return &instance.dynamic_layer_instance
}

overlay_instance_destroy :: proc(instance: ^Dynamic_Layer_Instance) {
	self := container_of(instance, Overlay, "dynamic_layer_instance")
	free(self, self.contents_allocator)
}

overlay_prepare :: proc(
	instance: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Prepare_Cx,
	_tiles: []Dynamic_Frame_Tile,
	_out: ^Draws,
) {
	self := container_of(instance, Overlay, "dynamic_layer_instance")
	if cx.frame.time_point == self.split {
		dynamic_prepare_cx_request_repaint_after(cx, DELAY)
	}
}

@(test)
render__tests__drape_redraws__a_repaint_requested_during_prepare_preserves_coverage_and_refines_on_time :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	start := start_time()
	split := after(start, 16)
	overlay, overlay_err := mln_style.dynamic_style_layer_type_create(
		mln_style.Dynamic_Layer_Desc {
			info = mln_style.Layer_Type_Info{name = "test:overlay", source = .None, from_json = true},
			properties = make([dynamic]mln_style.Dynamic_Property_Desc),
			reports_content_elevation = false,
		},
	)
	testing.expectf(t, overlay_err == nil, "the overlay's type: %v", overlay_err)
	config := Dynamic_Layer_Config {
		style = overlay,
	}
	config.terrain = On_Terrain_Drapes{}
	builder := registry_builder()
	add_err := registry_builder_add_dynamic_layer_type(
		&builder,
		dynamic_layer_type_create(config, overlay_create(split)),
	)
	testing.expectf(t, add_err == nil, "the overlay registers: %v", add_err)
	style_ := `{
        "version": 8,
        "terrain": {"source": "dem"},
        "sources": {"dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "tileSize": 256}},
        "layers": [{"id": "background", "type": "background"}, {"id": "overlay", "type": "test:overlay"}]
    }`
	map_ := draped_map_with_style(tiles_default(), registry_builder_build(builder), style_)
	defer draped_map_destroy(&map_)
	map_.time_point = start
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(0.0, 0.0)})
	draped_map_settle(&map_)

	// Four children replace the four parents. The overlay asks for a later
	// frame while the first children draw.
	map_.time_point = split
	zoom_to(&map_, 3.5)
	_, repaint, _, drawn := draped_map_frame_info(&map_)
	drapes := draped_map_drapes(&map_)
	tiles := drapes_sizes(drapes)
	defer delete(tiles, context.allocator)
	testing.expect_value(t, len(tiles), 4)
	testing.expect_value(t, len(drawn), 2)
	for tile in tiles {
		_, _, ok := drapes_texture(drapes, 0, tile.tile_id)
		testing.expectf(t, ok, "missing coverage for %v", tile.tile_id)
	}
	testing.expect(t, repaint, "the waiting children need the next frame")

	map_.time_point = after(split, 16)
	_, _, deadline, _ := draped_map_frame_info(&map_)
	testing.expect_value(t, len(draped_map_textured(&map_)), 4)
	testing.expect_value(t, deadline, time.tick_add(split, DELAY))

	// Even during a small zoom, every tile must show the overlay's new
	// evaluation when the deadline arrives.
	map_.time_point = deadline
	map_.camera_moving = true
	zoom_to(&map_, 3.55)
	_, _, _, drawn = draped_map_frame_info(&map_)
	testing.expect_value(t, len(drawn), 4)
}

expect_repaint :: proc(
	t: ^testing.T,
	expected: Repaint,
	map_: ^Draped_Map,
	message := "the drapes' repaint",
	loc := #caller_location,
) {
	repaint := draped_map_drapes(map_).repaint
	testing.expectf(t, repaint == expected, "%s: expected %v, found %v", message, expected, repaint, loc = loc)
}

// Brand-new terrain drapes that have no retired ancestor stand-in (such as
// parent tiles entering while zooming out rapidly, or new tiles entering on a
// fast pan) must draw immediately even when `camera_moving` is true so tiles
// never flash blank.
@(test)
render__tests__drape_redraws__brand_new_drapes_without_stand_in_render_immediately_during_motion :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	map_ := draped_map_make(tiles_default())
	defer draped_map_destroy(&map_)
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(0.0, 0.0), zoom = 3.0})
	draped_map_settle(&map_)
	testing.expect_value(t, len(draped_map_textured(&map_)), 4)

	// Fling zoom out across a tile-zoom boundary (z=3 -> z=2): the retired
	// tiles are children of the new parent tiles, so no ancestor stand-in
	// exists. All 4 parent drapes must draw on this frame with no blank tiles.
	map_.camera_moving = true
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(0.0, 0.0), zoom = 2.0})
	_, repaint_zoom_out, drawn_zoom_out := draped_map_frame_status(&map_)
	testing.expectf(t, len(drawn_zoom_out) == 4, "all parent drapes draw immediately on zoom out: %v", drawn_zoom_out)
	testing.expect(t, len(draped_map_textured(&map_)) == 4, "no parent tile left blank")
	testing.expect(t, !repaint_zoom_out)
	expect_repaint(t, Repaint_Idle{}, &map_)

	// Fast pan at the same zoom onto unrelated tiles during active motion
	// (no retired ancestor): likewise all 4 draw immediately without flashing blank.
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(0.0, 180.0), zoom = 2.0})
	_, _, drawn_pan := draped_map_frame_status(&map_)
	testing.expectf(t, len(drawn_pan) == 4, "all brand-new drapes draw immediately on pan: %v", drawn_pan)
	testing.expect(t, len(draped_map_textured(&map_)) == 4, "no panned tile left blank")
	expect_repaint(t, Repaint_Idle{}, &map_)
}

// A standalone viewport-lit hillshade stack renders into a tile-size drape
// (half the side, 4x fewer texels than plain vector drapes).
@(test)
render__tests__drape_redraws__surface_lit_hillshade_drapes_use_tile_resolution :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, _ := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	draped_map_add_layer(&map_, VIEWPORT_LIT_HILLSHADE, "fill")
	draped_map_settle(&map_)
	stats := draped_map_stats(&map_)
	// Stack 0 (background + raster): 4 plain 1024 drapes.
	// Stack 1 (viewport-lit hillshade): 4 lit 512 drapes.
	// Stack 2 (fill + line in north-west): 1 plain 1024 drape.
	// Plus depth/stencil attachments for sides 1024 and 512.
	plain_bytes := 5 * DRAPE_BYTES
	lit_bytes := u64(4 * (512 * 512 * 4 * 4 / 3))
	ds_bytes := DEPTH_STENCIL_BYTES + 512 * 512 * 4
	testing.expect_value(t, u64(stats.mem_drapes), plain_bytes + lit_bytes + ds_bytes)
}

// The drapes of tiles out of view are counted in `mem_drapes`, shown again
// without a draw when their tiles come back, and released once the map was idle
// until their deadline; the pool, which takes the textures of drapes that
// changed or were evicted, has a shorter one.
@(test)
render__tests__drape_redraws__pooled_drape_textures_are_counted_and_released_when_idle :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := draped_map_make(tiles_default())
	defer draped_map_destroy(&map_)
	start := start_time()
	map_.time_point = start
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(0.0, 90.0), zoom = 3.0})
	draped_map_settle(&map_)
	testing.expect_value(t, drapes_pooled_count(draped_map_drapes(&map_)), 0)
	testing.expect_value(t, drapes_cached_count(draped_map_drapes(&map_)), 0)

	// Pan onto the interior of one of those 4 tiles while `camera_moving` stays
	// true: the drapes of 3 tiles leave the viewport, remain counted in
	// `mem_drapes`, and schedule the deadline of an idle map.
	map_.camera_moving = true
	pause_at := time.tick_add(start, 1 * time.Second)
	map_.time_point = pause_at
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(21.0, 67.5), zoom = 3.0})
	_, _, _, drawn_after_drop := draped_map_frame_info(&map_)
	expect_none(t, drawn_after_drop)
	cached_now := drapes_cached_count(draped_map_drapes(&map_))
	testing.expectf(t, cached_now == 3, "the drapes of tiles out of view are kept: %d", cached_now)
	expected_deadline := time.tick_add(pause_at, 5 * time.Second)
	expect_repaint(
		t,
		Repaint_At(expected_deadline),
		&map_,
		"kept drapes schedule idle cleanup rather than immediate repaint",
	)
	stats_cached := draped_map_stats(&map_)
	testing.expect_value(t, stats_cached.drapes, 1)
	counted := u64(stats_cached.drapes + cached_now) * DRAPE_BYTES + DEPTH_STENCIL_BYTES
	testing.expectf(
		t,
		u64(stats_cached.mem_drapes) == counted,
		"mem_drapes includes the kept GPU textures: %d, not %d",
		stats_cached.mem_drapes,
		counted,
	)

	// Moving back over all 4 tiles before the deadline shows the 3 kept drapes without
	// a draw.
	map_.time_point = after(pause_at, 16)
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(0.0, 90.0), zoom = 3.0})
	_, _, _, drawn_reuse := draped_map_frame_info(&map_)
	expect_none(t, drawn_reuse, "tiles that come back draw again")
	testing.expect_value(t, drapes_cached_count(draped_map_drapes(&map_)), 0)

	// Dropping 3 tiles again schedules the deadline: once immediate repaints
	// settle, `Renderer_Event_Render_Frame_Finished` carries it, and advancing to it
	// releases the textures.
	second_pause := after(pause_at, 32)
	map_.time_point = second_pause
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(21.0, 67.5), zoom = 3.0})
	draped_map_frame_info(&map_)
	second_deadline := time.tick_add(second_pause, 5 * time.Second)
	expect_repaint(t, Repaint_At(second_deadline), &map_)
	testing.expect_value(t, drapes_cached_count(draped_map_drapes(&map_)), 3)

	now := second_pause
	repaint_at_settled: Maybe(time.Tick)
	for {
		now = after(now, 16)
		if !testing.expect(
			t,
			time.tick_diff(now, second_deadline) > 0,
			"immediate repaints did not settle before cleanup deadline",
		) {
			return
		}
		map_.time_point = now
		_, repaint_now, repaint_at, _ := draped_map_frame_info(&map_)
		if !repaint_now {
			repaint_at_settled = repaint_at
			break
		}
	}
	testing.expect_value(t, repaint_at_settled, second_deadline)
	testing.expect_value(t, drapes_cached_count(draped_map_drapes(&map_)), 3)

	map_.time_point = second_deadline
	_, repaint_done, repaint_at_done, _ := draped_map_frame_info(&map_)
	testing.expect(t, !repaint_done)
	expect_repaint(t, Repaint_Idle{}, &map_)
	testing.expect(t, repaint_at_done == nil)
	cached := drapes_cached_count(draped_map_drapes(&map_))
	testing.expectf(t, cached == 0, "the kept drapes are released at the deadline: %d", cached)
	testing.expect_value(t, drapes_pooled_count(draped_map_drapes(&map_)), 0)
}

// Under a memory limit the drapes of tiles out of view go before those of the
// view shrink, and `mem_drapes` stays within the limit.
@(test)
render__tests__drape_redraws__off_screen_drape_cache_respects_byte_cap :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := draped_map_make(tiles_default())
	defer draped_map_destroy(&map_)
	start := start_time()
	map_.time_point = start
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(0.0, 90.0), zoom = 3.0})
	draped_map_settle(&map_)

	// The limit fits 2 drapes of the full side with their depth and stencil: when
	// 3 of the 4 tiles leave the view, the drapes of one at most are kept, and the
	// tile that stays keeps its 1024 texels.
	limit := 2 * DRAPE_BYTES + DEPTH_STENCIL_BYTES
	map_.terrain.drape_memory_limit = limit
	map_.camera_moving = true
	map_.time_point = time.tick_add(start, 1 * time.Second)
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(21.0, 67.5), zoom = 3.0})
	draped_map_frame_info(&map_)
	stats := draped_map_stats(&map_)
	testing.expect_value(t, stats.drapes, 1)
	testing.expect(t, drapes_cached_count(draped_map_drapes(&map_)) <= 1)
	testing.expectf(t, u64(stats.mem_drapes) <= limit, "mem_drapes exceeded the limit: %v > %d", stats, limit)
	expect_side(t, &map_, 1024, "the tile in view keeps its full resolution")
}

// Every drape's texture, one for each of the map's four tiles, has a side of
// `side` texels.
expect_texture_sides :: proc(t: ^testing.T, map_: ^Draped_Map, side: u32, loc := #caller_location) {
	sides := draped_map_texture_sides(map_)
	testing.expect_value(t, len(sides), 4, loc = loc)
	for drape in sides {
		testing.expectf(t, drape.side == side, "%v, not %v", drape, side, loc = loc)
	}
}

// On a screen of ratio 2, a drape doesn't grow from 1024 to 2048 texels while the
// camera moves, and every one does once it rests.
@(test)
render__tests__drape_redraws__mid_motion_hidpi_drape_resize_defers_until_settled :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := draped_map_make(tiles_default())
	defer draped_map_destroy(&map_)
	start := start_time()
	map_.time_point = start
	draped_map_set_pixel_ratio(&map_, 2.0)
	draped_map_settle(&map_)
	expect_texture_sides(t, &map_, 1024)

	// Past a span of 1280 px the drapes keep their textures while the camera
	// moves, and schedule a frame for when it rests.
	mem_1024 := draped_map_stats(&map_).mem_drapes
	map_.camera_moving = true
	move_at := after(start, 16)
	map_.time_point = move_at
	zoom_to(&map_, 2.40)
	_, _, _, drawn_moving := draped_map_frame_info(&map_)
	expect_none(t, drawn_moving, "a larger side waits while the camera moves")
	expect_texture_sides(t, &map_, 1024)
	testing.expect_value(t, draped_map_stats(&map_).mem_drapes, mem_1024)
	testing.expect(t, draped_map_drapes(&map_).repaint != Repaint(Repaint_Idle{}))

	map_.camera_moving = false
	now := after(move_at, 150)
	refined := tile_stacks_from(nil, mem.dynamic_arena_allocator(map_.sets))
	for _ in 0 ..< 8 {
		map_.time_point = now
		_, repaint_now, _, drawn := draped_map_frame_info(&map_)
		refined = tile_stacks_union(refined, drawn[:])
		if !repaint_now && draped_map_drapes(&map_).repaint == Repaint(Repaint_Idle{}) {
			break
		}
		now = after(now, 16)
	}
	expect_repaint(t, Repaint_Idle{}, &map_)
	testing.expectf(t, len(refined) == 4, "all 4 drapes refine: %v", refined)
	testing.expect(t, draped_map_stats(&map_).mem_drapes > mem_1024)
	expect_texture_sides(t, &map_, 2048)
}


draped_map_set_pixel_ratio :: proc(self: ^Draped_Map, pixel_ratio: f32) {
	self.pixel_ratio = pixel_ratio
	renderer_set_pixel_ratio(&self.renderer.renderer, pixel_ratio)
}

// Every drape has a side of `side` texels.
expect_side :: proc(t: ^testing.T, map_: ^Draped_Map, side: u32, what := "", loc := #caller_location) {
	for drape in draped_map_sides(map_) {
		testing.expectf(t, drape.size == side, "%s: %v, not %v", what, drape, side, loc = loc)
	}
}

// Another pixel ratio of the screen draws again only the drapes whose side
// changes with it: a drape derives its own pixel ratio from its texels per logical
// pixel.
@(test)
render__tests__drape_redraws__changing_screen_pixel_ratio_only_redraws_drapes_when_side_changes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	map_, drapes := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	expect_side(t, &map_, 1024, "a ratio of 1")

	// At zoom 2 a tile of 512 px spans 1024 physical pixels at a ratio of 2: not
	// past 1280.
	draped_map_set_pixel_ratio(&map_, 2.0)
	expect_none(t, draped_map_frame_drawn(&map_))
	expect_side(t, &map_, 1024, "a ratio of 2")

	// At a ratio of 3 it spans 1536.
	draped_map_set_pixel_ratio(&map_, 3.0)
	expect_drapes(t, drapes[:], draped_map_frame_drawn(&map_))
	expect_side(t, &map_, 2048, "a ratio of 3")

	// There is no more than 2048.
	draped_map_set_pixel_ratio(&map_, 3.5)
	expect_none(t, draped_map_frame_drawn(&map_))
	expect_side(t, &map_, 2048, "a ratio of 3.5")
}

// On a screen of ratio 2, drapes grow from 1024 to 2048 texels once their tile
// spans more than 1280 physical pixels, keep that down to 1126, and take the side of
// their own tile's span in a pitched view.
@(test)
render__tests__drape_redraws__hidpi_drape_sizes_track_per_tile_screen_span_and_hysteresis :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, _ := settled(t, tiles_default())
	defer draped_map_destroy(&map_)
	draped_map_set_pixel_ratio(&map_, 2.0)
	draped_map_frame(&map_)
	expect_side(t, &map_, 1024, "a span of 1024 px")

	Case :: struct {
		zoom: f64,
		side: u32,
		what: string,
	}
	cases := [?]Case{{2.40, 2048, "a span of 1351 px"}, {2.20, 2048, "of 1176 px"}, {2.05, 1024, "of 1060 px"}}
	for case_ in cases {
		transform_jump_to(&map_.transform, &Camera_Options{zoom = case_.zoom})
		draped_map_frame(&map_)
		expect_side(t, &map_, case_.side, case_.what)
	}

	// Near tiles have more texels than those at the horizon.
	transform_jump_to(&map_.transform, &Camera_Options{zoom = 8.4, pitch = 75.0})
	draped_map_settle(&map_)
	near, far := false, false
	for drape in draped_map_sides(&map_) {
		near ||= drape.size == 2048
		far ||= drape.size == 1024
	}
	testing.expectf(t, near && far, "%v", draped_map_sides(&map_))
}

// The renderer waits for a tile until it is answered and parsed.
@(test)
port__render__tests__drape_redraws__tile_work_ends_with_its_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	work := tile_work_make()
	defer tile_work_destroy(&work)
	id := overscaled_tile_id_with_zxy(1, 0, 1, 0, 0)
	testing.expect(t, tile_work_idle(&work, 0))
	testing.expect(t, !tile_work_idle(&work, 1))
	tile_work_record(&work, .Requested_From_Network, "source", id)
	testing.expect(t, !tile_work_idle(&work, 0) && tile_work_idle(&work, 1))
	tile_work_record(&work, .Load_From_Network, "source", id)
	tile_work_record(&work, .Start_Parse, "source", id)
	testing.expect(t, !tile_work_idle(&work, 0))
	tile_work_record(&work, .End_Parse, "other", id)
	testing.expect(t, !tile_work_idle(&work, 0), "another source's tile")
	tile_work_record(&work, .End_Parse, "source", id)
	testing.expect(t, tile_work_idle(&work, 0))
}

// `renderer_reduce_memory_use` frees the drapes of tiles out of view at once, with
// the repaint that their cleanup asked for. Those of the view stay, and the ancestors
// that stand in for some.
@(test)
render__tests__drape_redraws__reduce_memory_use_drops_offscreen_drape_cache_and_keeps_active_and_stand_ins :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	map_ := draped_map_make(tiles_default())
	defer draped_map_destroy(&map_)
	start := start_time()
	map_.time_point = start
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(0.0, 90.0), zoom = 3.0})
	draped_map_settle(&map_)
	renderer := &map_.renderer.renderer
	gpu := &map_.renderer.gpu.gpu

	// Onto one of the 4 tiles: those of the others go out of view.
	map_.camera_moving = true
	map_.time_point = time.tick_add(start, 1 * time.Second)
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(21.0, 67.5), zoom = 3.0})
	draped_map_frame_info(&map_)
	testing.expect_value(t, drapes_cached_count(draped_map_drapes(&map_)), 3)
	before := renderer_rendering_stats(renderer)
	testing.expect_value(t, u64(before.terrain.mem_drapes), 4 * DRAPE_BYTES + DEPTH_STENCIL_BYTES)

	renderer_reduce_memory_use(renderer, gpu)
	testing.expect_value(t, drapes_cached_count(draped_map_drapes(&map_)), 0)
	testing.expect_value(t, drapes_pooled_count(draped_map_drapes(&map_)), 0)
	expect_repaint(t, Repaint_Idle{}, &map_, "nothing is left to clean up")
	after_ := renderer_rendering_stats(renderer)
	testing.expect_value(t, after_.terrain.drapes, 1)
	testing.expect_value(t, u64(after_.terrain.mem_drapes), DRAPE_BYTES + DEPTH_STENCIL_BYTES)
	testing.expectf(
		t,
		u64(before.mem_textures - after_.mem_textures) >= 3 * DRAPE_BYTES,
		"the textures of 3 drapes: %d, then %d",
		before.mem_textures,
		after_.mem_textures,
	)

	// The same view draws nothing again.
	map_.camera_moving = false
	map_.time_point = time.tick_add(start, 2 * time.Second)
	_, _, _, drawn := draped_map_frame_info(&map_)
	expect_none(t, drawn)

	// While the drapes of a zoom's tiles wait for their turn, the ancestors that stand
	// in for them stay, and those out of view go.
	transform_jump_to(&map_.transform, &Camera_Options{center = lat_lng(0.0, 0.0), zoom = 2.0})
	draped_map_settle(&map_)
	transform_jump_to(&map_.transform, &Camera_Options{zoom = 3.5})
	draped_map_frame_status(&map_)
	testing.expect_value(t, drapes_retired_count(draped_map_drapes(&map_)), 2)
	testing.expect(t, drapes_cached_count(draped_map_drapes(&map_)) >= 2)
	expect_repaint(t, Repaint_Now{}, &map_)
	renderer_reduce_memory_use(renderer, gpu)
	testing.expect_value(t, drapes_cached_count(draped_map_drapes(&map_)), 0)
	testing.expect_value(t, drapes_pooled_count(draped_map_drapes(&map_)), 0)
	testing.expect_value(t, drapes_retired_count(draped_map_drapes(&map_)), 2)
	stand_ins := drapes_stand_ins(draped_map_drapes(&map_), context.temp_allocator)
	testing.expect_value(t, len(stand_ins), 2)
	expect_repaint(t, Repaint_Now{}, &map_)
	_, repaint, drawn_finish := draped_map_frame_status(&map_)
	testing.expect_value(t, len(drawn_finish), 2)
	testing.expect(t, !repaint)
	testing.expect_value(t, drapes_retired_count(draped_map_drapes(&map_)), 0)
}
