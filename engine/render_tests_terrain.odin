#+test
#+private file
package mln_engine

// Whether terrain draws, the tiles that cover the view while it does, the DEM
// tiles it loads and falls back on, the ranges it culls by, and the ground it
// tells the map.

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"
import mln_wire "mln:wire"

@(require_results)
location :: proc(lat, lng: f64) -> mln_style.Lat_Lng {
	lat_lng, err := mln_style.lat_lng_make(lat, lng)
	fmt.assertf(err == nil, "%v, %v is no location", lat, lng)
	return lat_lng
}

// Where `location_` is in the world square of Mercator.
@(require_results)
mercator_world :: proc(location_: mln_style.Lat_Lng) -> [2]f64 {
	location_ := location_
	return mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, &location_)
}

// Adds `value` if `set` lacks it. Nothing reads the order.
set_insert :: proc(set: ^[dynamic]$T, value: T) {
	if !slice.contains(set[:], value) {
		append(set, value)
	}
}

// Whether two sets are equal, each a list from `set_insert` or a literal of
// values that differ.
@(require_results)
set_equal :: proc(a, b: []$T) -> bool {
	if len(a) != len(b) {
		return false
	}
	for value in a {
		if !slice.contains(b, value) {
			return false
		}
	}
	return true
}

// An error ends the test. Takes ownership of `edit`.
apply :: proc(style: ^mln_style.Style, edit: mln_style.Edit) {
	err := mln_style.style_apply(style, edit)
	fmt.assertf(err == nil, "the style takes the edit: %v", err)
}

// The edit that sets a terrain of the source "dem" with `exaggeration`.
@(require_results)
set_exaggerated :: proc(exaggeration: f32) -> mln_style.Edit {
	terrain := mln_style.terrain_make("dem")
	terrain.exaggeration = exaggeration
	return mln_style.Edit_Set_Terrain{terrain}
}

// Free it with `partial_tileset_destroy`.
@(require_results)
tiles :: proc() -> mln_style.Partial_Tileset {
	return {tiles = slice.clone_to_dynamic([]string{strings.clone("tiles")}), allocator = context.allocator}
}

// A style with `source` and a terrain on the source "dem". Takes ownership of
// `source`. Free it with `style_destroy`.
@(require_results)
style_with :: proc(source: mln_style.Source) -> mln_style.Style {
	registry_ := registry()
	defer support.arc_release(registry_)
	style := mln_style.style_make(support.arc_clone(registry_.style))
	apply(&style, mln_style.Edit_Add_Source(source))
	apply(&style, mln_style.Edit_Set_Terrain{mln_style.terrain_make("dem")})
	return style
}

// A camera at zoom 10.5 over a 512 px view. Free it with `transform_destroy`.
@(require_results)
transform :: proc() -> Transform {
	transform_ := transform_make(.Height_Only)
	resize_view(&transform_, 512, 512)
	transform_jump_to(&transform_, &Camera_Options{center = location(45.0, 10.0), zoom = 10.5})
	return transform_
}

resize_view :: proc(transform_: ^Transform, width, height: u32) {
	err := transform_resize(transform_, {width, height})
	fmt.assertf(err == nil, "resizes: %v", err)
}

// Takes ownership of `style`. Free it with `update_parameters_destroy`.
@(require_results)
update_parameters :: proc(style: mln_style.Style, transform_: ^Transform, mode: Map_Mode) -> Update_Parameters {
	return render_tests_update_parameters(
		mln_style.shared_style_create(style),
		view_clone(&transform_.state.view),
		mode,
	)
}

// Updates `terrain` for `parameters`, whose terrain's source has tiles in
// a store of their own, whose origin took in the source as the style has
// it, as the renderer's update does first. Returns the cover while terrain
// draws, else nil. Borrowed: valid until `terrain` next updates.
update_terrain :: proc(terrain: ^Render_Terrain, parameters: ^Update_Parameters) -> ^Terrain_Cover {
	threads := pool()
	defer pool_destroy(&threads)
	group := task_group_make(&threads)
	defer task_group_destroy(&group)
	Captures :: struct {
		store:         Tile_Store,
		render_source: Maybe(Render_Source),
	}
	captures := Captures {
		store = tile_store(&group, inline_workers_create()),
	}
	defer tile_store_destroy(&captures.store)
	defer if render_source, ok := &captures.render_source.?; ok {
		render_source_destroy(render_source)
	}
	style := &parameters.style.style
	if style_terrain := style.terrain; style_terrain != nil {
		if source := mln_style.style_source(style, style_terrain.source); source != nil {
			captures.render_source = create_render_source(source, &captures.store)
			render_source := &captures.render_source.?
			render_source_update_origin(render_source, &captures.store, source, parameters)
		}
	}
	return render_terrain_update(terrain, parameters, proc(source_id: string, env: ^Captures) -> ^Source_Tiles {
			render_source, ok := &env.render_source.?
			if !ok || mln_style.source_id(&render_source_base(render_source).style_source) != source_id {
				return nil
			}
			key, has_tiles := render_source_tiles(render_source)
			if !has_tiles {
				return nil
			}
			return &env.store.sources[key]
		}, &captures)
}

// The zoom levels of the terrain's tiles for `style`, or `ok` false where
// terrain doesn't draw. Takes ownership of `style`. Returns temp memory.
@(require_results)
terrain_zooms :: proc(style: mln_style.Style, transform_: ^Transform, mode: Map_Mode) -> (zooms: []u8, ok: bool) {
	terrain := render_terrain_default()
	defer render_terrain_destroy(&terrain)
	parameters := update_parameters(style, transform_, mode)
	defer update_parameters_destroy(&parameters)
	cover := update_terrain(&terrain, &parameters)
	if cover == nil {
		return nil, false
	}
	// Runs of one zoom are one.
	deduped := make([dynamic]u8, context.temp_allocator)
	for tile in cover.tiles {
		if len(deduped) == 0 || deduped[len(deduped) - 1] != tile.id.canonical.z {
			append(&deduped, tile.id.canonical.z)
		}
	}
	return deduped[:], true
}

@(test)
render__tests__terrain__terrain_tiles_cap_at_512_px_while_preserving_dem_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform_ := transform()
	defer transform_destroy(&transform_)
	dem :: proc(tile_size: u16) -> mln_style.Source {
		return ready(mln_style.raster_dem_source("dem", nil, tiles(), tile_size))
	}
	expect_zoom :: proc(
		t: ^testing.T,
		transform_: ^Transform,
		tile_size: u16,
		mode: Map_Mode,
		zoom: u8,
		loc := #caller_location,
	) {
		zooms, ok := terrain_zooms(style_with(dem(tile_size)), transform_, mode)
		testing.expectf(t, ok && slice.equal(zooms, []u8{zoom}), "%v px: %v", tile_size, zooms, loc = loc)
	}
	// Terrain tiles of 128 px cover zoom 10.5 at zoom 12, and of 512 px, the
	// widest, at 10.
	expect_zoom(t, &transform_, 64, .Static, 12)
	expect_zoom(t, &transform_, 256, .Static, 10)
	expect_zoom(t, &transform_, 512, .Continuous, 10)
	expect_zoom(t, &transform_, 1024, .Continuous, 10)

	// Over tiles of 512 px they read the DEM two zooms coarser.
	terrain := render_terrain_default()
	defer render_terrain_destroy(&terrain)
	parameters := update_parameters(style_with(dem(512)), &transform_, .Static)
	defer update_parameters_destroy(&parameters)
	cover := update_terrain(&terrain, &parameters)
	if !testing.expect(t, cover != nil, "terrain") {
		return
	}
	testing.expect_value(t, cover.tile_size, 512)
	dem_zooms := make([dynamic]u8, context.temp_allocator)
	for id in cover.dem_tiles {
		set_insert(&dem_zooms, id.canonical.z)
	}
	testing.expectf(t, set_equal(dem_zooms[:], []u8{5, 8}), "%v", dem_zooms)
}

@(test)
render__tests__terrain__terrain_draws_from_a_raster_dem_source_whose_tileset_has_loaded :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform_ := transform()
	defer transform_destroy(&transform_)
	ready_ := ready(mln_style.raster_dem_source("dem", nil, tiles(), 256))
	defer mln_style.source_destroy(&ready_)
	zooms, ok := terrain_zooms(style_with(mln_style.source_clone(&ready_)), &transform_, .Static)
	testing.expect(t, ok)

	// Not before its tileset loads, nor without the source.
	loading := mln_style.raster_dem_source(
		"dem",
		strings.clone("https://example.com/tiles.json"),
		{allocator = context.allocator},
		256,
	)
	zooms, ok = terrain_zooms(style_with(loading), &transform_, .Static)
	testing.expectf(t, !ok, "%v", zooms)
	missing := style_with(mln_style.source_clone(&ready_))
	apply(&missing, mln_style.Edit_Set_Terrain{mln_style.terrain_make("elsewhere")})
	zooms, ok = terrain_zooms(missing, &transform_, .Static)
	testing.expectf(t, !ok, "%v", zooms)

	// Tile mode draws it flat; the globe draws it.
	zooms, ok = terrain_zooms(style_with(mln_style.source_clone(&ready_)), &transform_, .Tile)
	testing.expectf(t, !ok, "%v", zooms)
	globe := transform()
	defer transform_destroy(&globe)
	transform_set_projection(&globe, view_projection_vertical_perspective())
	testing.expect(t, view_is_globe(&globe.state.view))
	zooms, ok = terrain_zooms(style_with(mln_style.source_clone(&ready_)), &globe, .Static)
	testing.expect(t, ok)
}

// The response to the request of a tile, which the call gives away, or nil for
// none. Borrowed by the procs that take one.
Dem_Answer :: support.Closure(proc(env: rawptr, tile: mln_style.Canonical_Tile_ID) -> Maybe(Response))

// Answers every tile with a flat DEM of `HEIGHT`.
@(require_results)
every_at :: proc($HEIGHT: u16) -> Dem_Answer {
	return {call = proc(env: rawptr, tile: mln_style.Canonical_Tile_ID) -> Maybe(Response) {
			return terrarium_png(HEIGHT)
		}}
}

// Answers the tiles of zoom 5 with a flat DEM of `HEIGHT`.
@(require_results)
coarse_at :: proc($HEIGHT: u16) -> Dem_Answer {
	return {call = proc(env: rawptr, tile: mln_style.Canonical_Tile_ID) -> Maybe(Response) {
			if tile.z != 5 {
				return nil
			}
			return terrarium_png(HEIGHT)
		}}
}

// Answers `tile` alone, with a flat DEM of `HEIGHT`. Borrows `tile` for as long
// as the result is used.
@(require_results)
only_at :: proc($HEIGHT: u16, tile: ^mln_style.Canonical_Tile_ID) -> Dem_Answer {
	return {call = proc(env: rawptr, tile: mln_style.Canonical_Tile_ID) -> Maybe(Response) {
			if tile != (^mln_style.Canonical_Tile_ID)(env)^ {
				return nil
			}
			return terrarium_png(HEIGHT)
		}, env = tile}
}

// Answers every tile with a DEM that slopes.
@(require_results)
every_slope :: proc() -> Dem_Answer {
	return {call = proc(env: rawptr, tile: mln_style.Canonical_Tile_ID) -> Maybe(Response) {
			return terrarium_slope()
		}}
}

// A file source whose DEM tile requests wait until the test answers them,
// and that can answer a request that stays open again, as the online file
// source does to retry an error or revalidate expired data. Free it with
// `dem_tiles_destroy`.
Dem_Tiles :: struct {
	source: ^Stub_File_Source, // Strong.
}

@(require_results)
dem_tiles_make :: proc() -> Dem_Tiles {
	return {stub_file_source_create(.Manual)}
}

dem_tiles_destroy :: proc(self: ^Dem_Tiles) {
	support.arc_release(self.source)
	self^ = {}
}

@(require_results)
dem_tiles_tile_id :: proc(resource: ^Resource) -> mln_style.Canonical_Tile_ID {
	data, ok := resource.tile_data.?
	fmt.assertf(ok, "only tiles are requested")
	return mln_style.canonical_tile_id_make(data.z, data.x, data.y)
}

// A new strong reference; release it with `file_source_release`.
@(require_results)
dem_tiles_file_source :: proc(self: ^Dem_Tiles) -> ^File_Source {
	return file_source_retain(&self.source.file_source)
}

// The answer that `answer_` has for the tile of `resource`.
by_resource :: proc(resource: ^Resource, answer_: Dem_Answer) -> (response: Response, ok: bool) {
	return answer_.call(answer_.env, dem_tiles_tile_id(resource)).?
}

// Answers the waiting requests for which `answer_` has a response.
dem_tiles_answer :: proc(self: ^Dem_Tiles, answer_: Dem_Answer) {
	stub_file_source_respond_held(self.source, by_resource, answer_)
}

// Answers again the answered requests that are still open and for which
// `answer_` has a response.
dem_tiles_answer_again :: proc(self: ^Dem_Tiles, answer_: Dem_Answer) {
	stub_file_source_respond_again(self.source, by_resource, answer_)
}

// Each tile once, in no order (`set_equal`). Returns temp memory.
@(require_results)
dem_tiles_requested :: proc(self: ^Dem_Tiles) -> []mln_style.Canonical_Tile_ID {
	requests := stub_file_source_requests(self.source)
	defer stub_file_source_resources_destroy(&requests)
	requested := make([dynamic]mln_style.Canonical_Tile_ID, context.temp_allocator)
	for &resource in requests {
		set_insert(&requested, dem_tiles_tile_id(&resource))
	}
	return requested[:]
}

// How many requests `tile` got.
@(require_results)
dem_tiles_requests_of :: proc(self: ^Dem_Tiles, tile: mln_style.Canonical_Tile_ID) -> int {
	requests := stub_file_source_requests(self.source)
	defer stub_file_source_resources_destroy(&requests)
	count := 0
	for &resource in requests {
		if dem_tiles_tile_id(&resource) == tile {
			count += 1
		}
	}
	return count
}

// A DEM tile of 16 pixels a side, `height(x, y)` m at each pixel, in Terrarium.
// Free it with `response_destroy`.
@(require_results)
terrarium :: proc(height: proc(x, y, base: u16) -> u16, base: u16 = 0) -> Response {
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {16, 16})
	defer mln_style.bitmap_image_destroy(&image)
	for i in 0 ..< len(image.data) / 4 {
		raised := height(u16(i % 16), u16(i / 16), base) + 32768
		copy(image.data[i * 4:][:4], []u8{u8(raised >> 8), u8(raised & 0xff), 0, 255})
	}
	return response_ok(mln_wire.shared_bytes_create(encode_png(&image)))
}

// A DEM tile: 16 pixels a side, each `height` m in Terrarium. Free it with
// `response_destroy`.
@(require_results)
terrarium_png :: proc(height: u16) -> Response {
	return terrarium(proc(x, y, base: u16) -> u16 {return base}, height)
}

// A DEM tile: 16 pixels a side, rising 7 m a pixel eastward and 3 m
// southward from 100 m, in Terrarium. Free it with `response_destroy`.
@(require_results)
terrarium_slope :: proc() -> Response {
	return terrarium(proc(x, y, base: u16) -> u16 {return 100 + 7 * x + 3 * y})
}

// Free it with `response_destroy`.
@(require_results)
not_found :: proc() -> Response {
	return response_not_found("no such tile")
}

// Free it with `response_destroy`.
@(require_results)
connection_error :: proc() -> Response {
	return response_error(resource_error_make(.Connection, "offline"))
}

// The terrain of a style whose only source is the raster-dem source
// "dem", which no layer draws, driven as the renderer drives it.
//
// A movable value, made by `terrain_load_make`; free it with
// `terrain_load_destroy`.
Terrain_Load :: struct {
	transform:     Transform, // Owned.
	style:         mln_style.Style, // Owned.
	source:        mln_style.Source, // Owned.
	tiles:         Dem_Tiles, // Owned.
	pool:          Task_Group, // Owned.
	store:         Tile_Store, // Owned.
	render_source: Render_Source, // Owned.
	terrain:       Render_Terrain, // Owned.
	relayout:      bool,
	errors:        int,
	// What the terrain told the map.
	events:        [dynamic]Renderer_Event, // Each owned.
	// The ground that the updates' camera stands on; may be nil.
	seen:          ^Elevation, // Strong.
	// Whether the last update's camera stood on the terrain's current
	// ground.
	grounded:      bool,
}

// A terrain exaggerated by `exaggeration`, over a Terrarium DEM of tiles of
// `tile_size` pixels, of the zoom levels `zooms`.
@(require_results)
terrain_load_make :: proc(zooms: [2]u8, exaggeration: f32, tile_size := u16(256)) -> Terrain_Load {
	tileset := tiles()
	tileset.min_zoom = zooms[0]
	tileset.max_zoom = zooms[1]
	tileset.raster_encoding = mln_style.Raster_Encoding(mln_style.Raster_Encoding_Terrarium{})
	source := ready(mln_style.raster_dem_source("dem", nil, tileset, tile_size))
	style := style_with(mln_style.source_clone(&source))
	apply(&style, set_exaggerated(exaggeration))
	threads := pool()
	defer pool_destroy(&threads)
	group := task_group_make(&threads)
	store := tile_store(&group, inline_workers_create())
	render_source := create_render_source(&source, &store)
	transform_ := transform()
	resize_view(&transform_, 1024, 1024)
	return {
		transform = transform_,
		style = style,
		source = source,
		tiles = dem_tiles_make(),
		pool = group,
		store = store,
		render_source = render_source,
		terrain = render_terrain_default(),
		relayout = true,
		errors = 0,
		events = make([dynamic]Renderer_Event),
		seen = nil,
		grounded = false,
	}
}

terrain_load_destroy :: proc(self: ^Terrain_Load) {
	transform_destroy(&self.transform)
	mln_style.style_destroy(&self.style)
	mln_style.source_destroy(&self.source)
	dem_tiles_destroy(&self.tiles)
	task_group_destroy(&self.pool)
	tile_store_destroy(&self.store)
	render_source_destroy(&self.render_source)
	render_terrain_destroy(&self.terrain)
	support.destroy_list(&self.events, renderer_event_destroy)
	elevation_release(self.seen)
	self^ = {}
}

// Replaces the ground that the updates' camera stands on. Takes ownership of
// `ground`, which can be nil.
terrain_load_see :: proc(self: ^Terrain_Load, ground: ^Elevation) {
	seen := self.seen
	self.seen = ground
	elevation_release(seen)
}

// The tiles of the terrain's source, or nil without one. Borrowed: valid until
// the store changes.
@(require_results)
terrain_load_dem :: proc(self: ^Terrain_Load) -> ^Source_Tiles {
	key, ok := render_source_tiles(&self.render_source)
	if !ok {
		return nil
	}
	return &self.store.sources[key]
}

// The terrain's cover; the terrain must draw. Borrowed: valid until the next
// update.
@(require_results)
terrain_load_cover :: proc(self: ^Terrain_Load) -> ^Terrain_Cover {
	cover := render_terrain_cover(&self.terrain)
	fmt.assertf(cover != nil, "terrain draws")
	return cover
}

// One update, as a frame's, which draws terrain: the terrain's cover,
// the source's tiles and the terrain's bindings. The cover is borrowed: valid
// until the next update.
terrain_load_frame :: proc(self: ^Terrain_Load) -> ^Terrain_Cover {
	terrain_load_update(self)
	return terrain_load_cover(self)
}

// One update, as a frame's.
terrain_load_update :: proc(self: ^Terrain_Load) {
	update(&self.store)
	file_source := dem_tiles_file_source(&self.tiles)
	parameters := update_parameters(mln_style.style_clone(&self.style), &self.transform, .Static)
	defer update_parameters_destroy(&parameters)
	parameters.elevation = elevation_retain(self.seen)
	parameters.file_source = file_source_retain(file_source)
	// The terrain's cover is made of its DEM's, which the DEM's origin
	// makes of its source as the style has it.
	render_source_update_origin(&self.render_source, &self.store, &self.source, &parameters)
	dem :: proc(source_id: string, self: ^Terrain_Load) -> ^Source_Tiles {
		return terrain_load_dem(self)
	}
	render_terrain_update(&self.terrain, &parameters, dem, self)
	tile_parameters := Tile_Parameters {
		pixel_ratio             = 1.0,
		view                    = &parameters.view,
		min_zoom                = 0.0,
		max_zoom                = 22.0,
		file_source             = file_source,
		mode                    = .Static,
		time                    = nil,
		prefetch_zoom_delta     = 0,
		tile_lod_zoom_tolerance = DEFAULT_ZOOM_TOLERANCE,
		tile_lod_zoom_shift     = 0.0,
		subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		global_state            = nil,
		font_faces              = nil,
		glyph_url               = "",
		placement_commits       = 0,
		terrain                 = render_terrain_cover(&self.terrain),
	}
	defer tile_parameters_destroy(&tile_parameters)
	relayout := self.relayout
	self.relayout = false
	render_source_update(
		&self.render_source,
		&self.store,
		mln_style.source_clone(&self.source),
		nil,
		false,
		relayout,
		&tile_parameters,
	)
	self.grounded = render_terrain_bind(&self.terrain, dem, self, &parameters, &self.events)
	tile_store_drive(&self.store)
	events := tile_store_take_events(&self.store)
	defer delete(events)
	for &event in events {
		if _, ok := event.(Store_Event_Error); ok {
			self.errors += 1
		}
		store_event_destroy(&event)
	}
}

// What the terrain told the map of its ground since the last call, nil where
// the ground is gone. The caller owns the list and its references: free both
// with `elevations_destroy`.
@(require_results)
terrain_load_ground_events :: proc(self: ^Terrain_Load) -> []^Elevation {
	grounds := make([dynamic]^Elevation)
	for &event in self.events {
		if ground, ok := event.(Renderer_Event_Terrain_Elevation); ok {
			append(&grounds, elevation_retain((^Elevation)(ground)))
		}
		renderer_event_destroy(&event)
	}
	clear(&self.events)
	return grounds[:]
}

elevations_destroy :: proc(grounds: []^Elevation) {
	for ground in grounds {
		elevation_release(ground)
	}
	delete(grounds, context.allocator)
}

// The ground of the last ground event, which must have one. A strong reference;
// release it with `elevation_release`.
@(require_results)
terrain_load_newest_ground :: proc(self: ^Terrain_Load, what: string) -> ^Elevation {
	grounds := terrain_load_ground_events(self)
	defer elevations_destroy(grounds)
	fmt.assertf(len(grounds) > 0 && grounds[len(grounds) - 1] != nil, "%s", what)
	return elevation_retain(grounds[len(grounds) - 1])
}

expect_no_ground_events :: proc(t: ^testing.T, load: ^Terrain_Load, what := "", loc := #caller_location) {
	grounds := terrain_load_ground_events(load)
	defer elevations_destroy(grounds)
	testing.expectf(t, len(grounds) == 0, "%s: %v", what, grounds, loc = loc)
}

// Expects one ground event, of `ground` itself, or of no ground where it is
// nil.
expect_ground_event :: proc(t: ^testing.T, load: ^Terrain_Load, ground: ^Elevation, loc := #caller_location) {
	grounds := terrain_load_ground_events(load)
	defer elevations_destroy(grounds)
	testing.expectf(t, len(grounds) == 1 && grounds[0] == ground, "%v", grounds, loc = loc)
}

// Answers the DEM requests `answer_` has a response for, then runs
// frames until the tiles that arrived are in: one takes in the data,
// which decodes as the store drives it, and the next takes in the
// DEM.
terrain_load_answer :: proc(self: ^Terrain_Load, answer_: Dem_Answer) {
	dem_tiles_answer(&self.tiles, answer_)
	terrain_load_settle(self)
}

// Three frames, each after the pool's work.
terrain_load_settle :: proc(self: ^Terrain_Load) {
	for _ in 0 ..< 3 {
		task_group_wait(&self.pool)
		terrain_load_frame(self)
	}
}

@(require_results)
terrain_load_is_loaded :: proc(self: ^Terrain_Load) -> bool {
	return render_source_is_loaded(&self.render_source, &self.store)
}

// A DEM tile's zoom and where a terrain tile reads it. Compared with `==`, it
// is always written as a whole literal.
Terrain_Load_Bindings_Result :: struct {
	zoom:   u8,
	coords: Dem_Coords,
}

// The DEM that `tile` binds, or nil.
@(require_results)
binding_of :: proc(tile: Terrain_Tile) -> Maybe(Terrain_Load_Bindings_Result) {
	dem, ok := tile.dem.?
	if !ok {
		return nil
	}
	return Terrain_Load_Bindings_Result{dem.tile_id.canonical.z, dem.coords}
}

// The DEM zoom and coords each terrain tile draws with. Returns temp memory.
@(require_results)
terrain_load_bindings :: proc(self: ^Terrain_Load) -> []Maybe(Terrain_Load_Bindings_Result) {
	cover := terrain_load_cover(self)
	bindings := make([]Maybe(Terrain_Load_Bindings_Result), len(cover.tiles), context.temp_allocator)
	for tile, i in cover.tiles {
		bindings[i] = binding_of(tile)
	}
	return bindings
}

// Whether no tile binds a DEM.
@(require_results)
draws_flat :: proc(load: ^Terrain_Load) -> bool {
	for binding in terrain_load_bindings(load) {
		if binding != nil {
			return false
		}
	}
	return true
}

// The ids of the tiles of `load`'s cover, in its order. Returns temp memory.
@(require_results)
ids_of :: proc(cover: ^Terrain_Cover) -> []Overscaled_Tile_ID {
	ids := make([]Overscaled_Tile_ID, len(cover.tiles), context.temp_allocator)
	for tile, i in cover.tiles {
		ids[i] = tile.id
	}
	return ids
}

// The zooms of the tiles of `cover`, each once. Returns temp memory.
@(require_results)
zooms_of :: proc(cover: ^Terrain_Cover) -> []u8 {
	zooms := make([dynamic]u8, context.temp_allocator)
	for tile in cover.tiles {
		set_insert(&zooms, tile.id.canonical.z)
	}
	return zooms[:]
}

// The world copies of the tiles of `cover`, each once. Returns temp memory.
@(require_results)
wraps_of :: proc(cover: ^Terrain_Cover) -> []i16 {
	wraps := make([dynamic]i16, context.temp_allocator)
	for tile in cover.tiles {
		set_insert(&wraps, tile.id.wrap)
	}
	return wraps[:]
}

// `elevation_ranges_range` as one value, nil where there is no range.
@(require_results)
range_of :: proc(ranges: ^Elevation_Ranges, tile: mln_style.Canonical_Tile_ID) -> Maybe([2]f64) {
	low, high, ok := elevation_ranges_range(ranges, tile)
	return [2]f64{low, high} if ok else nil
}

// Where tile (z, x, y) is in its ancestor `dz` zooms up.
@(require_results)
sub_rect :: proc(tile: Overscaled_Tile_ID, dz: u8) -> Dem_Coords {
	tiles_ := f32(u16(1) << dz)
	mask := (u32(1) << dz) - 1
	x, y := tile.canonical.x, tile.canonical.y
	return {scale = 1.0 / tiles_, offset = {f32(x & mask) / tiles_, f32(y & mask) / tiles_}}
}

// A raster-dem source that only the terrain reads requests the DEM tiles
// the terrain's tiles read, at zoom − 1, and a coarse one at zoom 5 for
// culling, and no others; it is loaded once they are.
@(test)
render__tests__terrain__a_terrain_only_dem_source_loads_the_dem_tiles_the_terrain_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 1.0)
	defer terrain_load_destroy(&load)
	cover := terrain_load_frame(&load)
	zooms := zooms_of(cover)
	testing.expectf(t, set_equal([]u8{10}, zooms), "%v", zooms)
	dem_tiles := make([dynamic]mln_style.Canonical_Tile_ID, context.temp_allocator)
	for id in cover.dem_tiles {
		set_insert(&dem_tiles, id.canonical)
	}
	expected := make([dynamic]mln_style.Canonical_Tile_ID, context.temp_allocator)
	for tile in cover.tiles {
		set_insert(&expected, overscaled_tile_id_scaled_to(tile.id, 9).canonical)
		set_insert(&expected, overscaled_tile_id_scaled_to(tile.id, 5).canonical)
	}
	testing.expectf(t, set_equal(expected[:], dem_tiles[:]), "expected %v, got %v", expected, dem_tiles)
	requested := dem_tiles_requested(&load.tiles)
	testing.expectf(t, set_equal(dem_tiles[:], requested), "expected %v, got %v", dem_tiles, requested)
	testing.expect(t, !terrain_load_is_loaded(&load), "the DEM tiles are loading")
	testing.expect(t, draws_flat(&load))
	testing.expect(t, !render_source_base(&load.render_source).enabled, "nothing renders the source")

	terrain_load_answer(&load, every_at(100))
	testing.expect(t, terrain_load_is_loaded(&load))
	requested = dem_tiles_requested(&load.tiles)
	testing.expectf(
		t,
		set_equal(dem_tiles[:], requested),
		"nothing else is requested: expected %v, got %v",
		dem_tiles,
		requested,
	)
	testing.expect_value(t, load.errors, 0)
}

// Over a DEM of 512 px tiles, terrain tiles of 512 px at zoom 10 each read a
// sixteenth of a DEM tile at zoom 8.
@(test)
render__tests__terrain__a_512px_dem_binds_sub_rects_two_zooms_coarser :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 1.0, tile_size = 512)
	defer terrain_load_destroy(&load)
	cover := terrain_load_frame(&load)
	testing.expect_value(t, cover.tile_size, 512)
	tiles_ := make([dynamic]Overscaled_Tile_ID, context.temp_allocator)
	expected_dems := make([dynamic]mln_style.Canonical_Tile_ID, context.temp_allocator)
	for tile in cover.tiles {
		testing.expect_value(t, tile.id.canonical.z, 10)
		append(&tiles_, tile.id)
		set_insert(&expected_dems, overscaled_tile_id_scaled_to(tile.id, 8).canonical)
		set_insert(&expected_dems, overscaled_tile_id_scaled_to(tile.id, 5).canonical)
	}
	requested := dem_tiles_requested(&load.tiles)
	testing.expectf(t, set_equal(expected_dems[:], requested), "expected %v, got %v", expected_dems, requested)

	terrain_load_answer(&load, every_at(200))
	testing.expect(t, terrain_load_is_loaded(&load))
	bindings := terrain_load_bindings(&load)
	testing.expect_value(t, len(bindings), len(tiles_))
	for binding, i in bindings {
		testing.expect_value(t, binding, Terrain_Load_Bindings_Result{8, sub_rect(tiles_[i], 2)})
	}
	low, high, ok := elevation_ranges_range(&terrain_load_frame(&load).ranges, tiles_[0].canonical)
	testing.expect(t, ok && low == 200.0 && high == 200.0)
}

// A DEM tile the tileset doesn't have settles: the terrain loads, and the
// tile draws with an ancestor's DEM, so a still image is drawn without
// failing.
@(test)
render__tests__terrain__a_missing_dem_tile_settles :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 1.0)
	defer terrain_load_destroy(&load)
	terrain_load_frame(&load)
	missing := overscaled_tile_id_scaled_to(terrain_load_cover(&load).tiles[0].id, 9).canonical
	for _ in 0 ..< 10 {
		terrain_load_answer(&load, {
			call = proc(env: rawptr, tile: mln_style.Canonical_Tile_ID) -> Maybe(Response) {
				if tile == (^mln_style.Canonical_Tile_ID)(env)^ {
					return not_found()
				}
				return terrarium_png(100)
			},
			env = &missing,
		})
		if terrain_load_is_loaded(&load) {
			break
		}
	}
	testing.expect(t, terrain_load_is_loaded(&load))
	testing.expect_value(t, load.errors, 0)
	first := terrain_load_cover(&load).tiles[0]
	dem, ok := first.dem.?
	if !testing.expect(t, ok, "an ancestor's DEM") {
		return
	}
	testing.expectf(t, dem.tile_id.canonical.z < 9, "%v", dem.tile_id)
	testing.expect_value(t, dem.coords, sub_rect(first.id, 10 - dem.tile_id.canonical.z))
}

// The tile of `load`'s cover that holds `world`, a point of the world square,
// in the world copy 0, and where the point is across the tile, from 0 up to but
// not including 1; `ok` false where none does.
@(require_results)
tile_holding :: proc(load: ^Terrain_Load, world: [2]f64) -> (tile: Terrain_Tile, uv: [2]f64, ok: bool) {
	for candidate in terrain_load_cover(load).tiles {
		across := f64(u32(1) << candidate.id.canonical.z)
		u := world.x * across - f64(candidate.id.canonical.x)
		v := world.y * across - f64(candidate.id.canonical.y)
		if 0.0 <= u && u < 1.0 && 0.0 <= v && v < 1.0 {
			return candidate, {u, v}, true
		}
	}
	return {}, {}, false
}

// The view's center, with its longitude wrapped.
@(require_results)
center_of :: proc(load: ^Terrain_Load) -> mln_style.Lat_Lng {
	return view_center(&load.transform.state.view, .Wrapped)
}

// The terrain tile under the view's center, which the camera stands on.
@(require_results)
center_tile :: proc(load: ^Terrain_Load) -> Overscaled_Tile_ID {
	tile, _, ok := tile_holding(load, mercator_world(center_of(load)))
	fmt.assertf(ok, "a tile at the center")
	return tile.id
}

// How `load`'s cover binds the DEM of its tile `id`, which it must have; nil
// while it binds none.
@(require_results)
binding_at :: proc(load: ^Terrain_Load, id: Overscaled_Tile_ID) -> Maybe(Terrain_Load_Bindings_Result) {
	for bound in terrain_load_cover(load).tiles {
		if bound.id == id {
			return binding_of(bound)
		}
	}
	fmt.assertf(false, "the cover has the tile %v", id)
	return nil
}

// A DEM tile whose request fails has done what it can: the terrain loads,
// so a still finishes, with the error, and the terrain tile that reads it
// draws, and the camera stands, on an ancestor's DEM rather than wait for
// its own. Its request stays open, and the file source's retry brings its
// DEM without a new request: the tile draws it, the map stands on it, and
// the cover culls by its range.
@(test)
render__tests__terrain__a_failed_dem_tile_draws_an_ancestor_until_the_file_source_retries :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 1.0)
	defer terrain_load_destroy(&load)
	terrain_load_frame(&load)
	tile := center_tile(&load)
	failing := overscaled_tile_id_scaled_to(tile, 9).canonical
	for _ in 0 ..< 10 {
		terrain_load_answer(&load, {
			call = proc(env: rawptr, dem: mln_style.Canonical_Tile_ID) -> Maybe(Response) {
				if dem == (^mln_style.Canonical_Tile_ID)(env)^ {
					return connection_error()
				}
				return terrarium_png(100)
			},
			env = &failing,
		})
		if terrain_load_is_loaded(&load) {
			break
		}
	}
	testing.expect(t, terrain_load_is_loaded(&load), "a failed DEM tile has done what it can")
	testing.expect_value(t, load.errors, 1)
	binding, bound := binding_at(&load, tile).?
	if !testing.expect(t, bound, "the tile binds a DEM") {
		return
	}
	testing.expectf(t, binding.zoom < 9, "an ancestor's DEM: %v", binding.zoom)
	testing.expect_value(t, binding.coords, sub_rect(tile, 10 - binding.zoom))
	center := center_of(&load)
	ground := terrain_load_newest_ground(&load, "the ground")
	defer elevation_release(ground)
	height, over_ground := elevation_at(ground, center)
	testing.expectf(t, over_ground && height == 100.0, "the ancestor's ground: %v", height)
	requests := dem_tiles_requests_of(&load.tiles, failing)

	// The file source retries, after its backoff.
	dem_tiles_answer_again(&load.tiles, only_at(300, &failing))
	terrain_load_settle(&load)
	testing.expect(t, terrain_load_is_loaded(&load))
	testing.expect_value(t, load.errors, 1)
	testing.expect_value(t, binding_at(&load, tile), Terrain_Load_Bindings_Result{9, sub_rect(tile, 1)})
	new_ground := terrain_load_newest_ground(&load, "the new ground")
	defer elevation_release(new_ground)
	expect_present(t, elevation_at(new_ground, center), 300.0)
	testing.expect_value(t, range_of(&terrain_load_cover(&load).ranges, tile.canonical), [2]f64{300.0, 300.0})
	testing.expect(t, dem_tiles_requests_of(&load.tiles, failing) == requests, "the retry made no new request")
}

// A DEM tile whose data expires reloads in place when the file source
// revalidates it: the terrain tile that reads it draws its DEM throughout,
// never waiting on it nor standing on an ancestor's, and then the new DEM,
// which the map stands on and the cover culls by.
@(test)
render__tests__terrain__a_dem_tile_that_reloads_draws_its_new_dem :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 1.0)
	defer terrain_load_destroy(&load)
	terrain_load_frame(&load)
	terrain_load_answer(&load, every_at(100))
	testing.expect(t, terrain_load_is_loaded(&load))
	tile := center_tile(&load)
	reloaded := overscaled_tile_id_scaled_to(tile, 9).canonical
	center := center_of(&load)
	ground := terrain_load_newest_ground(&load, "the ground")
	defer elevation_release(ground)
	expect_present(t, elevation_at(ground, center), 100.0)

	dem_tiles_answer_again(&load.tiles, only_at(300, &reloaded))
	for _ in 0 ..< 3 {
		task_group_wait(&load.pool)
		terrain_load_frame(&load)
		testing.expect_value(t, binding_at(&load, tile), Terrain_Load_Bindings_Result{9, sub_rect(tile, 1)})
	}
	testing.expect(t, terrain_load_is_loaded(&load))
	new_ground := terrain_load_newest_ground(&load, "the new ground")
	defer elevation_release(new_ground)
	expect_present(t, elevation_at(new_ground, center), 300.0)
	testing.expect_value(t, range_of(&terrain_load_cover(&load).ranges, tile.canonical), [2]f64{300.0, 300.0})
	testing.expect_value(t, load.errors, 0)
}

// Expects each tile of `ids` to bind its part of the DEM `dz` zooms up, at zoom
// `10 - dz`, or no tile to bind a DEM where `dz` is nil.
expect_bindings :: proc(
	t: ^testing.T,
	load: ^Terrain_Load,
	ids: []Overscaled_Tile_ID,
	z: u8,
	dz: Maybe(u8),
	what := "",
	loc := #caller_location,
) {
	expected := make([]Maybe(Terrain_Load_Bindings_Result), len(ids), context.temp_allocator)
	if up, ok := dz.?; ok {
		for id, i in ids {
			expected[i] = Terrain_Load_Bindings_Result{z, sub_rect(id, up)}
		}
	}
	bindings := terrain_load_bindings(load)
	same := len(expected) == len(bindings)
	for i := 0; same && i < len(expected); i += 1 {
		same = expected[i] == bindings[i]
	}
	testing.expectf(t, same, "%s: expected %v, got %v", what, expected, bindings, loc = loc)
}

// A terrain tile draws with its own DEM tile, a quadrant of it; while that
// loads, with the sub-rect of the deepest ancestor that has loaded; before
// any has, flat. The coarse DEM tile a terrain tile reads for culling loads
// though frames went by while its own, finer DEM tile was loading: the
// finer tile's search for a loaded ancestor doesn't make the coarse tile a
// fallback that waits.
@(test)
render__tests__terrain__a_terrain_tile_falls_back_to_the_deepest_loaded_ancestor :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 1.0)
	defer terrain_load_destroy(&load)
	for _ in 0 ..< 3 {
		terrain_load_frame(&load)
	}
	testing.expect(t, draws_flat(&load))

	terrain_load_answer(&load, coarse_at(100))
	ids := ids_of(terrain_load_cover(&load))
	expect_bindings(t, &load, ids, 5, 5, "ancestors")
	testing.expect(t, !terrain_load_is_loaded(&load))

	terrain_load_answer(&load, every_at(100))
	expect_bindings(t, &load, ids, 9, 1, "own")
	another := false
	for id in ids {
		another ||= sub_rect(id, 1).offset != [2]f32{0.0, 0.0}
	}
	testing.expect(t, another, "quadrants other than the first")
}

// A DEM retained independently for culling can serve a missing read
// only within its reach. An empty tile ends the search at any level.
terrain_and_camera_use_the_same_eligible_dem :: proc(t: ^testing.T, zoom: u8, empty: Maybe(u8), height: f64) {
	load := terrain_load_make({0, 16}, 1.0)
	defer terrain_load_destroy(&load)
	transform_jump_to(&load.transform, &Camera_Options{zoom = f64(zoom) + 1.5})
	terrain_load_frame(&load)
	center := center_of(&load)
	point := mercator_world(center)
	// The coarse tile arrives first. While the finer tile loads it is eligible.
	terrain_load_answer(&load, coarse_at(10))
	expect_present(t, elevation_surface_at(terrain_load_ground(&load), point), 10.0)
	empty := empty
	for _ in 0 ..= int(zoom) {
		terrain_load_answer(&load, {
			call = proc(env: rawptr, id: mln_style.Canonical_Tile_ID) -> Maybe(Response) {
				if (^Maybe(u8))(env)^ == id.z {
					return response_no_content()
				}
				return not_found()
			},
			env = &empty,
		})
		if terrain_load_is_loaded(&load) {
			break
		}
	}
	testing.expect(t, terrain_load_is_loaded(&load))
	ground := terrain_load_ground(&load)
	expect_present(t, elevation_surface_at(ground, point), height)
	expect_present(t, elevation_ground_at(ground, center), height)
	expect_present(t, elevation_clearance_at(ground, point), height)
	tile := center_tile(&load)
	testing.expect_value(t, range_of(&terrain_load_cover(&load).ranges, tile.canonical), [2]f64{height, height})
}

// The terrain's ground, which it must have. Borrowed: valid until the next
// update.
@(require_results)
terrain_load_ground :: proc(self: ^Terrain_Load) -> ^Elevation {
	ground := self.terrain.elevation
	fmt.assertf(ground != nil, "the terrain has ground")
	return &ground.elevation
}

@(test)
render__tests__terrain__terrain_and_camera_use_the_same_eligible_dem__case_1_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	terrain_and_camera_use_the_same_eligible_dem(t, 9, 9, 0.0)
}

@(test)
render__tests__terrain__terrain_and_camera_use_the_same_eligible_dem__case_2_empty_parent :: proc(t: ^testing.T) {
	testkit.begin(t)
	terrain_and_camera_use_the_same_eligible_dem(t, 9, 8, 0.0)
}

@(test)
render__tests__terrain__terrain_and_camera_use_the_same_eligible_dem__case_3_at_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	terrain_and_camera_use_the_same_eligible_dem(t, 15, nil, 10.0)
}

@(test)
render__tests__terrain__terrain_and_camera_use_the_same_eligible_dem__case_4_past_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	terrain_and_camera_use_the_same_eligible_dem(t, 16, nil, 0.0)
}

a_coarse_dem_above_the_camera_cannot_hide_visible_ground :: proc(t: ^testing.T, fine: Maybe(u16)) {
	load := terrain_load_make({0, 16}, 1.0)
	defer terrain_load_destroy(&load)
	transform_jump_to(&load.transform, &Camera_Options{zoom = 14.5, pitch = 60.0})
	terrain_load_frame(&load)
	center := center_of(&load)
	world := mercator_world(center)
	terrain_load_answer(&load, coarse_at(3000))
	fine := fine
	terrain_load_answer(&load, {
		call = proc(env: rawptr, id: mln_style.Canonical_Tile_ID) -> Maybe(Response) {
			if height, ok := (^Maybe(u16))(env)^.?; ok {
				return terrarium_png(height)
			}
			return response_no_content()
		},
		env = &fine,
	})
	ground := terrain_load_ground(&load)
	height := f64(fine.? or_else 0)
	expect_present(t, elevation_surface_at(ground, world), height)
	expect_present(t, elevation_ground_at(ground, center), height)
}

@(test)
render__tests__terrain__a_coarse_dem_above_the_camera_cannot_hide_visible_ground__case_1_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_coarse_dem_above_the_camera_cannot_hide_visible_ground(t, nil)
}

@(test)
render__tests__terrain__a_coarse_dem_above_the_camera_cannot_hide_visible_ground__case_2_lower_ground :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_coarse_dem_above_the_camera_cannot_hide_visible_ground(t, 25)
}

@(test)
render__tests__terrain__a_released_missing_read_takes_a_newly_loaded_parents_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 16}, 1.0)
	defer terrain_load_destroy(&load)
	tile_store_set_cache_enabled(&load.store, false)
	transform_jump_to(&load.transform, &Camera_Options{zoom = 17.5})
	terrain_load_frame(&load)
	tile := center_tile(&load).canonical
	for _ in 0 ..= 16 {
		terrain_load_answer(&load, {
			call = proc(env: rawptr, id: mln_style.Canonical_Tile_ID) -> Maybe(Response) {
				return terrarium_png(10) if id.z == 5 else not_found()
			},
		})
		if terrain_load_is_loaded(&load) {
			break
		}
	}
	testing.expect(t, terrain_load_is_loaded(&load))
	testing.expect_value(t, range_of(&terrain_load_frame(&load).ranges, tile), [2]f64{0.0, 0.0})

	// Leave the view to release both the read and its missing parents.
	center := center_of(&load)
	transform_jump_to(&load.transform, &Camera_Options{center = location(-30.0, -100.0)})
	terrain_load_frame(&load)
	transform_jump_to(&load.transform, &Camera_Options{center = center, zoom = 10.5})
	terrain_load_frame(&load)
	terrain_load_answer(&load, every_at(25))
	testing.expect_value(t, range_of(&terrain_load_frame(&load).ranges, tile), [2]f64{25.0, 25.0})
}

// Past the DEM's highest zoom, a terrain tile reads that zoom's tile; at
// its lowest, that zoom's own tile, not the zoom below, which the DEM
// doesn't have; below it, no DEM.
@(test)
render__tests__terrain__the_dem_zoom_stays_within_the_dem_zoom_levels :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		zooms: [2]u8,
		dz:    Maybe(u8),
		reads: []u8,
	}
	for c_ in ([]Case{{{0, 7}, 3, {5, 7}}, {{10, 14}, 0, {10}}, {{11, 14}, nil, {}}}) {
		load := terrain_load_make(c_.zooms, 1.0)
		defer terrain_load_destroy(&load)
		terrain_load_frame(&load)
		requested := make([dynamic]u8, context.temp_allocator)
		for tile in dem_tiles_requested(&load.tiles) {
			set_insert(&requested, tile.z)
		}
		terrain_load_answer(&load, every_at(100))
		testing.expectf(t, terrain_load_is_loaded(&load), "%v", c_.zooms)
		ids := ids_of(terrain_load_cover(&load))
		expect_bindings(t, &load, ids, 10 - (c_.dz.? or_else 0), c_.dz, fmt.tprint(c_.zooms))
		testing.expectf(t, set_equal(c_.reads, requested[:]), "%v: expected %v, got %v", c_.zooms, c_.reads, requested)
	}
}

// The ranges come from the DEM tiles that have loaded, with the
// exaggeration: a tile under a known DEM takes its range, and the cover
// keeps raised tiles that flat ground would cull; elsewhere, the range is
// unknown, and the cover culls as over flat ground.
@(test)
render__tests__terrain__ranges_come_from_the_loaded_dem_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 2.0)
	defer terrain_load_destroy(&load)
	limits_err := transform_set_limits(&load.transform, camera_limits_fixed())
	testing.expectf(t, limits_err == nil, "takes the limits: %v", limits_err)
	resize_view(&load.transform, 512, 512)
	transform_jump_to(&load.transform, &Camera_Options{zoom = 14.0, pitch = 60.0})
	flat := ids_of(terrain_load_frame(&load))
	if !testing.expect(t, len(flat) > 0, "terrain has tiles") {
		return
	}
	read := overscaled_tile_id_scaled_to(flat[0], flat[0].canonical.z - 1).canonical
	terrain_load_answer(&load, coarse_at(450))
	terrain_load_answer(&load, only_at(425, &read))

	cover := terrain_load_frame(&load)
	testing.expect_value(t, range_of(&cover.ranges, flat[0].canonical), [2]f64{850.0, 850.0})
	// A tile whose own DEM tile hasn't loaded takes the zoom-5 tile's.
	other: Maybe(Overscaled_Tile_ID)
	for id in flat {
		if overscaled_tile_id_scaled_to(id, read.z).canonical != read {
			other = id
			break
		}
	}
	other_, ok := other.?
	if !testing.expect(t, ok, "another DEM tile") {
		return
	}
	testing.expect_value(t, range_of(&cover.ranges, other_.canonical), [2]f64{900.0, 900.0})
	// Ground under no DEM tile that has loaded.
	testing.expect_value(t, range_of(&cover.ranges, mln_style.canonical_tile_id_make(10, 0, 0)), nil)

	// Raised ground in front of the camera, below the bottom edge of the
	// view, rises into it.
	center_y := mercator_world(location(45.0, 10.0)).y
	added := 0
	for tile in cover.tiles {
		if slice.contains(flat, tile.id) {
			continue
		}
		added += 1
		top := f64(tile.id.canonical.y) / f64(u32(1) << tile.id.canonical.z)
		testing.expectf(t, top > center_y, "%v is south of the center", tile.id)
	}
	testing.expect(t, added != 0, "raised ground adds tiles")
}

// A DEM tile's range outlives the tile: once its source lets go of it,
// without the cache to keep it, the cover still culls by it, with the
// terrain's exaggeration of the moment. A DEM of another tileset has none
// of the ranges of the one before.
@(test)
render__tests__terrain__the_ranges_outlive_the_dem_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 2.0)
	defer terrain_load_destroy(&load)
	tile_store_set_cache_enabled(&load.store, false)
	terrain_load_frame(&load)
	terrain_load_answer(&load, every_at(425))
	tile := terrain_load_cover(&load).tiles[0].id
	testing.expect_value(t, range_of(&terrain_load_frame(&load).ranges, tile.canonical), [2]f64{850.0, 850.0})

	// Far away, the source lets go of the DEM tiles of the tile.
	transform_jump_to(&load.transform, &Camera_Options{center = location(-30.0, -100.0)})
	terrain_load_frame(&load)
	source := terrain_load_dem(&load)
	if !testing.expect(t, source != nil, "the source has tiles") {
		return
	}
	data_id := overscaled_tile_id_data_id(tile)
	testing.expect(
		t,
		source_tiles_tile(source, data_tile_id_scaled_to(data_id, 9)) == nil,
		"the source holds the DEM tile",
	)
	testing.expect(
		t,
		source_tiles_tile(source, data_tile_id_scaled_to(data_id, 5)) == nil,
		"the source holds the coarse DEM tile",
	)
	testing.expect_value(t, range_of(&terrain_load_frame(&load).ranges, tile.canonical), [2]f64{850.0, 850.0})

	apply(&load.style, set_exaggerated(3.0))
	testing.expect_value(t, range_of(&terrain_load_frame(&load).ranges, tile.canonical), [2]f64{1275.0, 1275.0})

	// The source, replaced by one of other tiles, has no ranges until they
	// load: not those of the tiles before, which it still holds as the
	// terrain covers the view, before the source updates.
	terrain_load_answer(&load, every_at(425))
	tileset := mln_style.Partial_Tileset {
		tiles           = slice.clone_to_dynamic([]string{strings.clone("other tiles")}),
		min_zoom        = 0,
		max_zoom        = 14,
		raster_encoding = mln_style.Raster_Encoding(mln_style.Raster_Encoding_Terrarium{}),
		allocator       = context.allocator,
	}
	mln_style.source_destroy(&load.source)
	load.source = ready(mln_style.raster_dem_source("dem", nil, tileset, 256))
	mln_style.style_destroy(&load.style)
	load.style = style_with(mln_style.source_clone(&load.source))
	apply(&load.style, set_exaggerated(3.0))
	here := terrain_load_frame(&load).tiles[0].id.canonical
	testing.expect_value(t, range_of(&terrain_load_frame(&load).ranges, here), nil)
	terrain_load_answer(&load, every_at(100))
	testing.expect_value(t, range_of(&terrain_load_frame(&load).ranges, here), [2]f64{300.0, 300.0})
	testing.expect_value(t, range_of(&terrain_load_frame(&load).ranges, tile.canonical), nil)
}

// Past their bound, the ranges forget those of the DEM tiles that their
// source no longer holds, and keep those of the tiles it does.
@(test)
render__tests__terrain__the_ranges_forget_the_dem_tiles_let_go_past_their_bound :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 1.0)
	defer terrain_load_destroy(&load)
	terrain_load_frame(&load)
	terrain_load_answer(&load, every_at(425))
	tile := terrain_load_frame(&load).tiles[0].id.canonical
	source := terrain_load_dem(&load)
	data := mln_style.source_data_recover(mln_style.Raster_Dem_Source_Type, &load.source)
	if !testing.expect(t, source != nil && data != nil, "the source is a raster-dem source with tiles") {
		return
	}
	tileset := mln_style.source_data_description(data, mln_style.Tileset)
	if !testing.expect(t, tileset != nil, "the source has its tileset") {
		return
	}
	dem_zooms := tileset.zoom_range

	ranges := elevation_ranges_default()
	defer elevation_ranges_destroy(&ranges)
	elevation_ranges_update(&ranges, source, dem_zooms, 1, nil, 1.0)
	held := elevation_ranges_len(&ranges)
	let_go :: proc(i: int) -> mln_style.Canonical_Tile_ID {
		return mln_style.canonical_tile_id_make(14, u32(i), 0)
	}
	for i in held ..< REMEMBERED_RANGES {
		elevation_ranges_insert(&ranges, let_go(i), 0.0, 1.0)
	}
	elevation_ranges_update(&ranges, source, dem_zooms, 1, nil, 1.0)
	testing.expect(t, elevation_ranges_len(&ranges) == REMEMBERED_RANGES, "the ranges within their bound")
	elevation_ranges_insert(&ranges, let_go(REMEMBERED_RANGES), 0.0, 1.0)
	elevation_ranges_update(&ranges, source, dem_zooms, 1, nil, 1.0)
	testing.expect_value(t, elevation_ranges_len(&ranges), held)
	testing.expect_value(t, range_of(&ranges, tile), [2]f64{425.0, 425.0})
	testing.expect_value(t, range_of(&ranges, mln_style.canonical_tile_id_make(15, 0, 0)), nil)
}

// The DEM of the tile `dem` of `load`'s source, which must show one. Borrowed:
// valid until the store changes.
@(require_results)
dem_at :: proc(load: ^Terrain_Load, dem: Data_Tile_ID) -> ^DEM_Data {
	source := terrain_load_dem(load)
	fmt.assertf(source != nil, "the source has tiles")
	tile := source_tiles_tile(source, dem)
	fmt.assertf(tile != nil, "the DEM tile %v", dem)
	contents, ok := &tile_contents(tile).(Dem_Contents)
	fmt.assertf(ok, "the DEM tile %v", dem)
	return &contents.dem
}

// The height rule's height at `uv` of a tile that reads `data`, a Terrarium
// DEM, through `coords`, not exaggerated.
@(require_results)
sampled :: proc(data: ^DEM_Data, coords: Dem_Coords, uv: [2]f64) -> f32 {
	Captures :: struct {
		pixels: []u8,
		stride: int,
		unpack: Dem_Unpack,
	}
	captures := Captures {
		pixels = data.image.premultiplied_image.data[:],
		stride = int(data.stride),
		unpack = dem_unpack_of(mln_style.Raster_Encoding_Terrarium{}),
	}
	texel :: proc(x, y: u32, env: ^Captures) -> f32 {
		start := (int(y) * env.stride + int(x)) * 4
		pixel := env.pixels[start:start + 4]
		return dem_unpack_decode(&env.unpack, {pixel[0], pixel[1], pixel[2], pixel[3]})
	}
	return sample(u32(data.dim), coords, ([2]f32)(uv), texel, &captures)
}

// The ground the terrain tells the map is the height rule on the DEM that
// each tile drew: at the center, the rule's height on the DEM of the tile
// drawn there, exaggerated. The terrain tells the map once per change of
// its ground, and once when terrain stops.
@(test)
render__tests__terrain__the_ground_the_map_stands_on_is_the_height_rule_on_the_drawn_dem :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 1.5)
	defer terrain_load_destroy(&load)
	terrain_load_frame(&load)
	terrain_load_answer(&load, every_slope())
	testing.expect(t, terrain_load_is_loaded(&load))
	ground := terrain_load_newest_ground(&load, "the ground")
	defer elevation_release(ground)

	center := location(45.0, 10.0)
	world := mercator_world(center)
	tile, uv, held := tile_holding(&load, world)
	if !testing.expect(t, held, "a tile at the center") {
		return
	}
	dem, bound := tile.dem.?
	if !testing.expect(t, bound, "its DEM") {
		return
	}
	data := dem_at(&load, dem.tile_id)
	height := sampled(data, dem.coords, uv) * 1.5
	expect_present(t, elevation_at(ground, center), f64(height))
	testing.expectf(t, height - support.trunc(height) != 0.0, "%v reads between pixels", height)
	low, _ := dem_data_range(data)
	expect_present(t, elevation_min_at(ground, center), f64(low * 1.5))
	// The surface drawn there, and none in a world copy the frame didn't draw.
	expect_present(t, elevation_surface_at(ground, world), f64(height))
	expect_absent(t, elevation_surface_at(ground, {world.x - 2.0, world.y}))
	// Ground far from the view, where no tile drew.
	far := location(-45.0, -170.0)
	expect_absent(t, elevation_at(ground, far))
	expect_absent(t, elevation_surface_at(ground, mercator_world(far)))

	terrain_load_see(&load, elevation_retain(ground))
	terrain_load_frame(&load)
	expect_no_ground_events(t, &load, "no change, nothing to tell")

	apply(&load.style, mln_style.Edit_Set_Terrain{})
	terrain_load_update(&load)
	terrain_load_see(&load, nil)
	terrain_load_update(&load)
	expect_ground_event(t, &load, nil)
}

// An update is grounded only when it carries the terrain's current ground
// itself, which a still image waits for: not one that came before the DEM
// loaded, not other ground of the same height everywhere, and not none
// while terrain draws. For an update that carries other ground, the
// terrain tells the map of its current ground again, though it didn't
// change. Without terrain, an update that carries none is grounded.
@(test)
render__tests__terrain__an_update_is_grounded_when_it_carries_the_current_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 1.0)
	defer terrain_load_destroy(&load)
	terrain_load_frame(&load)
	testing.expect(t, !load.grounded, "the update carries no ground")
	loading := terrain_load_newest_ground(&load, "the ground while it loads")
	defer elevation_release(loading)
	// The tiles draw flat while their DEM loads, and the center stands on
	// what they draw.
	center := center_of(&load)
	expect_present(t, elevation_at(loading, center), 0.0)
	expect_present(t, elevation_surface_at(loading, mercator_world(center)), 0.0)
	terrain_load_see(&load, elevation_retain(loading))
	terrain_load_frame(&load)
	testing.expect(t, load.grounded)
	expect_no_ground_events(t, &load)

	terrain_load_answer(&load, every_at(100))
	testing.expect(t, terrain_load_is_loaded(&load))
	testing.expect(t, !load.grounded, "the ground changed as the DEM loaded")
	loaded := terrain_load_newest_ground(&load, "the loaded ground")
	defer elevation_release(loaded)
	terrain_load_frame(&load)
	testing.expect(t, !load.grounded, "the update carries the ground from before")
	expect_ground_event(t, &load, loaded)
	terrain_load_see(&load, elevation_retain(loaded))
	terrain_load_frame(&load)
	testing.expect(t, load.grounded)
	expect_no_ground_events(t, &load)

	terrain_load_see(&load, uniform_create(100.0, 100.0))
	terrain_load_frame(&load)
	testing.expect(t, !load.grounded, "other ground of the same height")
	expect_ground_event(t, &load, loaded)

	apply(&load.style, mln_style.Edit_Set_Terrain{})
	terrain_load_update(&load)
	testing.expect(t, !load.grounded, "the update carries a ground that is gone")
	terrain_load_see(&load, nil)
	terrain_load_update(&load)
	testing.expect(t, load.grounded)
}

// A camera far below raised ground looks over it, which culls every tile;
// the tile under the center still loads its DEM, which the camera stands
// on, though it draws no surface.
@(test)
render__tests__terrain__a_camera_below_the_ground_stands_on_the_dem_under_its_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 100.0)
	defer terrain_load_destroy(&load)
	transform_jump_to(&load.transform, &Camera_Options{pitch = 60.0})
	terrain_load_frame(&load)
	terrain_load_answer(&load, every_at(30_000))
	cover := terrain_load_cover(&load)
	testing.expectf(t, len(cover.tiles) == 0, "%v", cover.tiles)
	center_tile_, ok := cover.center.?
	if !testing.expect(t, ok, "the tile under the center") {
		return
	}
	read := data_tile_id_scaled_to(overscaled_tile_id_data_id(center_tile_.id), center_tile_.id.canonical.z - 1)
	testing.expect(t, slice.contains(cover.dem_tiles[:], read))
	ground := terrain_load_newest_ground(&load, "the ground")
	defer elevation_release(ground)
	center := location(45.0, 10.0)
	expect_present(t, elevation_at(ground, center), 3_000_000.0)
	// No surface drew there.
	expect_absent(t, elevation_surface_at(ground, mercator_world(center)))
}

// The snapshot of the ground that `load`'s last frame drew, of a Terrarium
// DEM exaggerated by `exaggeration`. A strong reference; release it with
// `support.arc_release`.
@(require_results)
snapshot :: proc(load: ^Terrain_Load, exaggeration: f32) -> ^Terrain_Elevation {
	cover := terrain_load_cover(load)
	dem := terrain_load_dem(load)
	return terrain_elevation_create(cover, dem, dem_unpack_of(mln_style.Raster_Encoding_Terrarium{}), exaggeration)
}

// The location of `world`, a Web Mercator point at zoom 0.
@(require_results)
location_of :: proc(world: [2]f64) -> mln_style.Lat_Lng {
	world := world
	location_, err := mln_style.world_mapping_lat_lng_from_world(&mln_style.mercator, &world)
	fmt.assertf(err == nil, "%v has a location", world)
	return location_
}

// The tiles of `load`'s cover, then the one under its center where none of them
// is. Returns temp memory.
@(require_results)
tiles_and_center :: proc(load: ^Terrain_Load) -> []Terrain_Tile {
	cover := terrain_load_cover(load)
	result := slice.clone_to_dynamic(cover.tiles[:], context.temp_allocator)
	if center, ok := cover.center.?; ok {
		append(&result, center)
	}
	return result[:]
}

// Points over the tiles of `load`'s cover and the tile under its center,
// and some way around them, off the tiles' edges, in the world copy each
// tile is in. Returns temp memory.
@(require_results)
points_over :: proc(load: ^Terrain_Load) -> [][2]f64 {
	bounds :: proc(tile: Terrain_Tile) -> (low, high: [2]f64) {
		across := f64(u32(1) << tile.id.canonical.z)
		x, y := f64(tile.id.canonical.x), f64(tile.id.canonical.y)
		wrap := f64(tile.id.wrap)
		return {x / across + wrap, y / across}, {(x + 1.0) / across + wrap, (y + 1.0) / across}
	}
	covering := tiles_and_center(load)
	fmt.assertf(len(covering) > 0, "tiles")
	min_, max_ := bounds(covering[0])
	for tile in covering[1:] {
		low, high := bounds(tile)
		min_, max_ = glam.d_vec2_min(min_, low), glam.d_vec2_max(max_, high)
	}
	min_, max_ = min_ - (max_ - min_) * 0.1, max_ + (max_ - min_) * 0.1
	// Steps of irrational fractions keep the points off the edges.
	points := make([dynamic][2]f64, context.temp_allocator)
	for row in 0 ..< 120 {
		for column in 0 ..< 120 {
			f := [2]f64{(f64(column) + 0.5) / 120.0, (f64(row) + 0.5) / 120.0}
			f = glam.d_vec2_min(f + f64(math.SQRT_TWO) * f64(1e-4), {1, 1})
			world := min_ + (max_ - min_) * f
			if 0.0 <= world.y && world.y <= 1.0 {
				append(&points, world)
			}
		}
	}
	return points[:]
}

// The corners and the middles of the edges of the tiles of `load`'s cover
// and of the tile under its center, in the world copy each tile is in:
// points exactly on the edges between tiles. Returns temp memory.
@(require_results)
edges_over :: proc(load: ^Terrain_Load) -> [][2]f64 {
	points := make([dynamic][2]f64, context.temp_allocator)
	for tile in tiles_and_center(load) {
		across := f64(u32(1) << tile.id.canonical.z)
		x, y := f64(tile.id.canonical.x), f64(tile.id.canonical.y)
		wrap := f64(tile.id.wrap)
		for at in ([8][2]f64{{0.0, 0.0}, {0.5, 0.0}, {1.0, 0.0}, {0.0, 0.5}, {1.0, 0.5}, {0.0, 1.0}, {0.5, 1.0}, {1.0, 1.0}}) {
			append(&points, [2]f64{(x + at.x) / across + wrap, (y + at.y) / across})
		}
	}
	return points[:]
}

// Checks that `ground`'s index gives the height and the floor at `location_`
// that the scan of its tiles gives. Returns whether a tile is there.
index_agrees :: proc(
	t: ^testing.T,
	ground: ^Terrain_Elevation,
	location_: mln_style.Lat_Lng,
	what: string,
	world: [2]f64,
	loc := #caller_location,
) -> bool {
	scanned_at, scanned_min_at := terrain_elevation_scanned(ground, location_)
	height, drawn := elevation_at(&ground.elevation, location_)
	lowest, has_lowest := elevation_min_at(&ground.elevation, location_)
	at, min_at: Maybe(f64) = height if drawn else nil, lowest if has_lowest else nil
	testing.expectf(
		t,
		scanned_at == at && scanned_min_at == min_at,
		"%s %v: expected %v and %v, got %v and %v",
		what,
		world,
		scanned_at,
		scanned_min_at,
		at,
		min_at,
		loc = loc,
	)
	return has_lowest
}

// The per-zoom index finds, at every point, the tile the scan of the tiles
// in order found, so the height and floor under the camera are as they
// were: while the DEM loads, with ancestors in place, once it has loaded,
// over tiles of several zooms, across world copies, on the tile the cover
// keeps under the center, and on the edges between tiles.
@(test)
render__tests__terrain__the_index_finds_the_tiles_the_scan_found :: proc(t: ^testing.T) {
	testkit.begin(t)
	check :: proc(t: ^testing.T, load: ^Terrain_Load, exaggeration: f32, what: string, loc := #caller_location) {
		ground := snapshot(load, exaggeration)
		defer support.arc_release(ground)
		points := points_over(load)
		found := 0
		for world in points {
			if index_agrees(t, ground, location_of(world), what, world, loc) {
				found += 1
			}
		}
		testing.expectf(
			t,
			found > len(points) / 2,
			"%s: %d of %d points on tiles",
			what,
			found,
			len(points),
			loc = loc,
		)
		edge := fmt.tprintf("%s: on an edge at", what)
		for world in edges_over(load) {
			index_agrees(t, ground, location_of(world), edge, world, loc)
		}
	}

	load := terrain_load_make({0, 14}, 1.5)
	defer terrain_load_destroy(&load)
	terrain_load_frame(&load)
	check(t, &load, 1.5, "loading")
	terrain_load_answer(&load, {
		call = proc(env: rawptr, tile: mln_style.Canonical_Tile_ID) -> Maybe(Response) {
			if tile.z != 5 {
				return nil
			}
			return terrarium_slope()
		},
	})
	check(t, &load, 1.5, "ancestors")
	terrain_load_answer(&load, every_slope())
	check(t, &load, 1.5, "loaded")

	transform_jump_to(&load.transform, &Camera_Options{zoom = 14.0, pitch = 70.0, bearing = 30.0})
	terrain_load_frame(&load)
	terrain_load_answer(&load, every_slope())
	zooms := zooms_of(terrain_load_cover(&load))
	testing.expectf(t, len(zooms) > 2, "%v", zooms)
	check(t, &load, 1.5, "pitched")

	transform_jump_to(&load.transform, &Camera_Options{center = location(45.0, 179.99), zoom = 10.5, pitch = 0.0})
	terrain_load_frame(&load)
	terrain_load_answer(&load, every_slope())
	wraps := wraps_of(terrain_load_cover(&load))
	testing.expectf(t, len(wraps) > 1, "%v", wraps)
	check(t, &load, 1.5, "across the antimeridian")

	below := terrain_load_make({0, 14}, 100.0)
	defer terrain_load_destroy(&below)
	transform_jump_to(&below.transform, &Camera_Options{pitch = 60.0})
	terrain_load_frame(&below)
	terrain_load_answer(&below, every_at(30_000))
	cover := terrain_load_cover(&below)
	testing.expectf(t, len(cover.tiles) == 0, "%v", cover.tiles)
	ground := snapshot(&below, 100.0)
	defer support.arc_release(ground)
	center := location(45.0, 10.0)
	at, min_at := terrain_elevation_scanned(ground, center)
	testing.expect_value(t, at, 3_000_000.0)
	testing.expect_value(t, min_at, 3_000_000.0)
	index_agrees(t, ground, center, "below", mercator_world(center))
}

// The surface is that of the tiles drawn in the world copy of the point:
// none in a copy the frame didn't draw, and where copies draw the same
// place at different zooms, each copy's own. Seen from a low zoom, the
// view shows more than one copy.
@(test)
render__tests__terrain__the_surface_is_the_one_drawn_in_the_points_world_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 1.0)
	defer terrain_load_destroy(&load)
	transform_jump_to(
		&load.transform,
		&Camera_Options{center = location(30.0, 150.0), zoom = 0.7, pitch = 60.0, bearing = 80.0},
	)
	terrain_load_frame(&load)
	terrain_load_answer(&load, every_slope())
	wraps := wraps_of(terrain_load_cover(&load))
	testing.expectf(t, len(wraps) > 1, "%v", wraps)
	ground := snapshot(&load, 1.0)
	defer support.arc_release(ground)
	drawn, undrawn := 0, 0
	for row in 0 ..< 60 {
		for column in 0 ..< 300 {
			f :: proc(at, of: int) -> f64 {
				return (f64(at) + 0.5) / f64(of) + f64(math.SQRT_TWO) * f64(1e-4)
			}
			world := [2]f64{-2.0 + 5.0 * f(column, 300), support.min_num(f(row, 60), 1.0)}
			height, on_surface := elevation_surface_at(&ground.elevation, world)
			surface: Maybe(f64) = height if on_surface else nil
			scanned := testkit.maybe(terrain_elevation_scanned_surface(ground, world))
			testing.expectf(t, scanned == surface, "%v: expected %v, got %v", world, scanned, surface)
			if on_surface {
				drawn += 1
			} else if _, elsewhere := elevation_at(&ground.elevation, location_of(world)); elsewhere {
				// A copy of a tile the frame drew elsewhere.
				undrawn += 1
			}
		}
	}
	testing.expectf(
		t,
		drawn > 0 && undrawn > 0,
		"%d points on drawn tiles, %d on tiles drawn in another copy",
		drawn,
		undrawn,
	)
}

// Every tile drawn flat while its DEM loads draws at sea level, which the
// ground gives, under the camera too; one drawn with an ancestor's DEM in
// its place draws that DEM's height.
@(test)
render__tests__terrain__the_ground_is_at_sea_level_on_loading_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 1.0)
	defer terrain_load_destroy(&load)
	terrain_load_frame(&load)
	// Returns temp memory.
	middles :: proc(t: ^testing.T, load: ^Terrain_Load) -> [][2]f64 {
		cover := terrain_load_cover(load)
		testing.expect(t, len(cover.tiles) > 4)
		points := make([dynamic][2]f64, context.temp_allocator)
		for tile in cover.tiles {
			across := f64(u32(1) << tile.id.canonical.z)
			append(
				&points,
				[2]f64 {
					(f64(tile.id.canonical.x) + 0.5) / across + f64(tile.id.wrap),
					(f64(tile.id.canonical.y) + 0.5) / across,
				},
			)
		}
		return points[:]
	}
	expect_height :: proc(
		t: ^testing.T,
		ground: ^Terrain_Elevation,
		world: [2]f64,
		height: f64,
		loc := #caller_location,
	) {
		surface, on_surface := elevation_surface_at(&ground.elevation, world)
		at, drawn := elevation_at(&ground.elevation, location_of(world))
		testing.expectf(
			t,
			on_surface && surface == height,
			"%v: expected %v, got %v",
			world,
			height,
			surface,
			loc = loc,
		)
		testing.expectf(t, drawn && at == height, "%v: expected %v, got %v", world, height, at, loc = loc)
	}
	loading := snapshot(&load, 1.0)
	defer support.arc_release(loading)
	for world in middles(t, &load) {
		expect_height(t, loading, world, 0.0)
	}

	terrain_load_answer(&load, coarse_at(100))
	ancestors := snapshot(&load, 1.0)
	defer support.arc_release(ancestors)
	for world in middles(t, &load) {
		expect_height(t, ancestors, world, 100.0)
	}
}

// The range of the ground that `snapshot` makes, or nil.
@(require_results)
snapshot_range :: proc(load: ^Terrain_Load, exaggeration: f32) -> Maybe([2]f64) {
	ground := snapshot(load, exaggeration)
	defer support.arc_release(ground)
	low, high, ok := elevation_range(&ground.elevation)
	return [2]f64{low, high} if ok else nil
}

// The range spans the drawn tiles' DEM data with the exaggeration, each
// tile's own pixels, and sea level for tiles drawn flat; no tiles drawn,
// no range. The surface stays within it.
@(test)
render__tests__terrain__range_spans_the_drawn_dems_exaggerated :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		load := terrain_load_make({0, 14}, 1.5)
		defer terrain_load_destroy(&load)
		terrain_load_frame(&load)
		range := snapshot_range(&load, 1.5)
		testing.expectf(t, range == [2]f64{0.0, 0.0}, "drawn flat while the DEM loads: %v", range)

		// One DEM tile in, under some of the tiles: the others draw flat.
		first := terrain_load_cover(&load).tiles[0].id
		read := overscaled_tile_id_scaled_to(first, first.canonical.z - 1).canonical
		terrain_load_answer(&load, only_at(400, &read))
		testing.expect_value(t, snapshot_range(&load, 1.5), [2]f64{0.0, 600.0})
	}

	// The slope rises from 100 m to 100 + 7·15 + 3·15 m.
	load := terrain_load_make({0, 14}, 1.5)
	defer terrain_load_destroy(&load)
	terrain_load_frame(&load)
	terrain_load_answer(&load, every_slope())
	testing.expect_value(t, snapshot_range(&load, 1.5), [2]f64{150.0, 375.0})
	ground := snapshot(&load, 1.5)
	defer support.arc_release(ground)
	for world in points_over(&load) {
		if height, ok := elevation_surface_at(&ground.elevation, world); ok {
			testing.expectf(t, 150.0 <= height && height <= 375.0, "%v at %v", height, world)
		}
	}

	below := terrain_load_make({0, 14}, 100.0)
	defer terrain_load_destroy(&below)
	transform_jump_to(&below.transform, &Camera_Options{pitch = 60.0})
	terrain_load_frame(&below)
	terrain_load_answer(&below, every_at(30_000))
	below_range := snapshot_range(&below, 100.0)
	testing.expectf(t, below_range == nil, "no tile drew: %v", below_range)
}

// A DEM whose lowest zoom is above its highest, as a TileJSON can say,
// has no zoom a terrain tile can read: the terrain draws flat and loads
// nothing, below its lowest zoom and at or above it.
@(test)
render__tests__terrain__a_dem_whose_zoom_levels_are_empty_draws_flat :: proc(t: ^testing.T) {
	testkit.begin(t)
	for zoom in ([2]f64{10.5, 13.5}) {
		load := terrain_load_make({12, 10}, 1.0)
		defer terrain_load_destroy(&load)
		transform_jump_to(&load.transform, &Camera_Options{zoom = zoom})
		cover := terrain_load_frame(&load)
		deep := false
		for tile in cover.tiles {
			deep ||= tile.id.canonical.z >= 12
		}
		testing.expectf(t, deep == (zoom > 12.0), "%v", zoom)
		terrain_load_frame(&load)
		testing.expectf(t, draws_flat(&load), "%v", zoom)
		requested := dem_tiles_requested(&load.tiles)
		testing.expectf(t, len(requested) == 0, "%v: %v", zoom, requested)
	}
}

// For each event of `events` that tells of the ground, whether there is one,
// and frees `events`, which it takes ownership of. Returns temp memory.
@(require_results)
grounds_told :: proc(events: [dynamic]Renderer_Event) -> []bool {
	told := make([dynamic]bool, context.temp_allocator)
	for &event in events {
		if ground, ok := event.(Renderer_Event_Terrain_Elevation); ok {
			append(&told, ground != nil)
		}
		renderer_event_destroy(&event)
	}
	delete(events)
	return told[:]
}

// Updates the orchestrator. Takes ownership of `parameters`.
update_orchestrator :: proc(orchestrator_: ^Render_Orchestrator, parameters: Update_Parameters) {
	shared := support.arc_create(parameters, update_parameters_destroy)
	defer support.arc_release(shared)
	frame, drawn := render_orchestrator_update(orchestrator_, shared)
	if drawn {
		render_frame_destroy(&frame)
	}
}

// Nothing of the terrain outlives the data it was made from: once the
// renderer lets go of the map's data, the terrain has no cover, and it
// tells the map once that the ground is gone.
@(test)
render__tests__terrain__the_terrain_lets_go_of_the_map_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	threads := pool()
	defer pool_destroy(&threads)
	orchestrator_ := orchestrator(&threads)
	defer render_orchestrator_destroy(&orchestrator_)
	style := style_with(ready(mln_style.raster_dem_source("dem", nil, tiles(), 256)))
	transform_ := transform()
	defer transform_destroy(&transform_)
	update_orchestrator(&orchestrator_, update_parameters(style, &transform_, .Static))
	testing.expect(t, render_terrain_cover(&orchestrator_.terrain) != nil)
	told := grounds_told(take_all(&orchestrator_.events))
	testing.expectf(t, slice.equal(told, []bool{true}), "%v", told)

	render_orchestrator_clear_data(&orchestrator_)
	testing.expect(t, render_terrain_cover(&orchestrator_.terrain) == nil)
	told = grounds_told(take_all(&orchestrator_.events))
	testing.expectf(t, slice.equal(told, []bool{false}), "%v", told)
}

// A renderer that doesn't draw terrain tells the map that there is no
// ground for each update that carries one, though it never drew any:
// another renderer may have.
@(test)
render__tests__terrain__a_renderer_without_terrain_tells_a_grounded_map_there_is_no_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	threads := pool()
	defer pool_destroy(&threads)
	orchestrator_ := orchestrator(&threads)
	defer render_orchestrator_destroy(&orchestrator_)
	// Takes ownership of `elevation`, which can be nil. Returns temp memory.
	ground :: proc(orchestrator_: ^Render_Orchestrator, elevation: ^Elevation) -> []bool {
		style := style_with(ready(mln_style.raster_dem_source("dem", nil, tiles(), 256)))
		transform_ := transform()
		defer transform_destroy(&transform_)
		parameters := update_parameters(style, &transform_, .Tile)
		parameters.elevation = elevation
		update_orchestrator(orchestrator_, parameters)
		return grounds_told(take_all(&orchestrator_.events))
	}
	told := ground(&orchestrator_, nil)
	testing.expectf(t, len(told) == 0, "%v", told)
	elsewhere := uniform_create(nil, nil)
	defer elevation_release(elsewhere)
	told = ground(&orchestrator_, elevation_retain(elsewhere))
	testing.expectf(t, slice.equal(told, []bool{false}), "%v", told)
	told = ground(&orchestrator_, elevation_retain(elsewhere))
	testing.expectf(t, slice.equal(told, []bool{false}), "%v", told)
}

// Ground of one height and floor everywhere, as another renderer may
// have drawn.
Uniform :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	at:        Maybe(f64),
	min_at:    Maybe(f64),
}

@(rodata)
uniform_vtable := Elevation_VTable {
	at         = uniform_at,
	min_at     = uniform_min_at,
	surface_at = uniform_surface_at,
	range      = uniform_range,
}

// A new strong reference; release it with `elevation_release`.
@(require_results)
uniform_create :: proc(at, min_at: Maybe(f64)) -> ^Elevation {
	self := support.arc_create(Uniform{at = at, min_at = min_at})
	self.elevation = {
		owner  = &self.arc,
		vtable = &uniform_vtable,
	}
	return &self.elevation
}

uniform_at :: proc(self: ^Elevation, _: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return container_of(self, Uniform, "elevation").at.?
}

uniform_min_at :: proc(self: ^Elevation, _: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return container_of(self, Uniform, "elevation").min_at.?
}

uniform_surface_at :: proc(self: ^Elevation, _: [2]f64) -> (meters: f64, ok: bool) {
	return container_of(self, Uniform, "elevation").at.?
}

uniform_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	at := container_of(self, Uniform, "elevation").at.? or_return
	return at, at, true
}

// In a registered projection the skirts are a fifth of a tile's width in
// the projection's meters per world unit: 36 at zoom 0 of the identity's
// 180-unit world and 18 at zoom 1.
@(test)
render__tests__terrain__the_skirts_of_a_registered_projection_are_in_its_meters_per_world_unit :: proc(t: ^testing.T) {
	testkit.begin(t)
	tileset := tiles()
	tileset.raster_encoding = mln_style.Raster_Encoding(mln_style.Raster_Encoding_Terrarium{})
	style := style_with(ready(mln_style.raster_dem_source("dem", nil, tileset, 256)))
	defer mln_style.style_destroy(&style)
	Case :: struct {
		zoom:  f64,
		skirt: f32,
	}
	for c_ in ([2]Case{{0.0, 36.0}, {1.0, 18.0}}) {
		transform_ := transform()
		defer transform_destroy(&transform_)
		transform_set_projection(&transform_, view_projection_planar(identity()))
		transform_jump_to(&transform_, &Camera_Options{zoom = c_.zoom})
		terrain := render_terrain_default()
		defer render_terrain_destroy(&terrain)
		parameters := update_parameters(mln_style.style_clone(&style), &transform_, .Static)
		defer update_parameters_destroy(&parameters)
		testing.expect(t, update_terrain(&terrain, &parameters) != nil, "terrain")
		length := terrain.surface.props.skirt_length
		testing.expectf(t, length == c_.skirt, "zoom %v: expected %v, got %v", c_.zoom, c_.skirt, length)
	}
}

// A DEM tile: 16 pixels a side, rising a meter a pixel eastward from sea
// level, in Terrarium. Free it with `response_destroy`.
@(require_results)
terrarium_ramp :: proc() -> Response {
	return terrarium(proc(x, y, base: u16) -> u16 {return x})
}

// In a registered projection, a location's height is read from the DEM at
// its place in the projection's world square, and there is no ground
// outside the square, nor in copies of it. The DEM's ramp is low, below the
// eye in the identity's world, 180 m wide.
@(test)
render__tests__terrain__the_ground_of_a_registered_projection_is_read_at_its_place_in_the_projections_world :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 1.0)
	defer terrain_load_destroy(&load)
	transform_set_projection(&load.transform, view_projection_planar(identity()))
	transform_jump_to(&load.transform, &Camera_Options{center = location(45.0, 45.0), zoom = 2.0})
	terrain_load_frame(&load)
	terrain_load_answer(&load, {
		call = proc(env: rawptr, tile: mln_style.Canonical_Tile_ID) -> Maybe(Response) {
			return terrarium_ramp()
		},
	})
	ground := terrain_load_newest_ground(&load, "the ground")
	defer elevation_release(ground)

	at := location(50.0, 50.0)
	world := mln_style.world_mapping_world_from_lat_lng(view_world(&load.transform.state.view), &at)
	tile, uv, held := tile_holding(&load, world)
	if !testing.expect(t, held, "a tile at the location") {
		return
	}
	dem, bound := tile.dem.?
	if !testing.expect(t, bound, "its DEM") {
		return
	}
	height := f64(sampled(dem_at(&load, dem.tile_id), dem.coords, uv))
	expect_present(t, elevation_at(ground, at), height)
	expect_present(t, elevation_surface_at(ground, world), height)

	// Past the square's east edge, and in a copy of the square beside it.
	expect_absent(t, elevation_at(ground, location(50.0, 120.0)))
	expect_absent(t, elevation_surface_at(ground, {world.x - 1.0, world.y}))
}

// On the full globe, every terrain tile lives at wrap 0, so surface and
// ray-cast ground lookups across the antimeridian or after spinning into
// another world copy still resolve against the drawn terrain.
@(test)
render__tests__terrain__full_globe_terrain_surface_lookup_normalizes_world_copies :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := terrain_load_make({0, 14}, 1.0)
	defer terrain_load_destroy(&load)
	transform_set_projection(&load.transform, view_projection_vertical_perspective())
	transform_jump_to(&load.transform, &Camera_Options{center = location(0.0, 179.0), zoom = 2.0})
	terrain_load_frame(&load)
	terrain_load_answer(&load, every_at(500))
	cover := terrain_load_cover(&load)
	testing.expect(t, cover.full_globe)
	for tile in cover.tiles {
		testing.expect_value(t, tile.id.wrap, 0)
	}

	snapshot_ := snapshot(&load, 1.0)
	defer support.arc_release(snapshot_)
	ground := &snapshot_.elevation
	height, drawn := elevation_surface_at(ground, {1.01, 0.5})
	testing.expectf(t, drawn && height == 500.0, "east across antimeridian (copy +1): %v", height)
	height, drawn = elevation_surface_at(ground, {-0.01, 0.5})
	testing.expectf(t, drawn && height == 500.0, "west across antimeridian (copy -1): %v", height)
	testing.expect_value(t, testkit.maybe(terrain_elevation_scanned_surface(snapshot_, {1.01, 0.5})), 500.0)

	view := &load.transform.state.view
	across_seam := location(0.0, -179.0)
	height, drawn = view_drawn_height_at(view, &across_seam, ground)
	testing.expectf(t, drawn && height == 500.0, "drawn height across the antimeridian: %v", height)
	east_screen := pixel_for_lat_lng(view, ground, &across_seam).point
	east_hit, east := view_ground_at_pixel(view, &east_screen, ground)
	if !testing.expect(t, east, "ground hit east of antimeridian") {
		return
	}
	testing.expectf(
		t,
		east_hit.world.x > 1.0,
		"expected world.x in copy +1 across antimeridian, got %v",
		east_hit.world.x,
	)
	testing.expectf(
		t,
		abs(east_hit.height - 500.0) < 1.0,
		"expected 500m hit across antimeridian, got %v",
		east_hit.height,
	)

	// After spinning into another world copy, center and seam queries still resolve.
	for step in 1 ..= 3 {
		center, err := mln_style.lat_lng_with_mode(0.0, 179.0 + 120.0 * f64(step), .Unwrapped)
		testing.expectf(t, err == nil, "a location: %v", err)
		transform_jump_to(&load.transform, &Camera_Options{center = center, zoom = 2.0})
	}
	spun_view := &load.transform.state.view
	testing.expect(t, view_center(spun_view, .Unwrapped).lon > 500.0)
	height, drawn = view_drawn_height_at(spun_view, &across_seam, ground)
	testing.expectf(t, drawn && height == 500.0, "drawn height after spinning to wrap +1: %v", height)
	spun_center := Screen_Coordinate{512.0, 512.0}
	center_hit, hit := view_ground_at_pixel(spun_view, &spun_center, ground)
	if !testing.expect(t, hit, "ground hit after spinning into wrap +1") {
		return
	}
	testing.expectf(t, center_hit.world.x > 1.0, "expected world.x in copy +1 after spin, got %v", center_hit.world.x)
	testing.expectf(t, abs(center_hit.height - 500.0) < 1.0, "expected 500m hit after spin, got %v", center_hit.height)
}
