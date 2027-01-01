package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_style "mln:style"
import "mln:support"
import geo_index "mln:third_party/geo_index"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

// The index of a tile's features by their bounding boxes, which
// `queryRenderedFeatures` searches. A tile worker fills a
// `Feature_Index_Builder` as it lays the tile out and finishes it into a
// `Query_Feature_Index`, which is only read after. Most tiles are never
// queried, so the index builds its R-tree at its first query.

// The render layers a query looks at, by id.
//
// Borrowed: the ids and the layers are valid for the query. Free the map with
// `delete`.
@(private)
Query_Layers :: map[string]^Render_Layer

// What a query reads of a tile's features: those of its layers that its
// filter accepts, with their state.
@(private)
Feature_Selection :: struct {
	layers:        ^Query_Layers, // Borrowed: valid until the query returns.
	options:       ^Rendered_Query_Options, // Borrowed: valid until the query returns.
	global_state:  ^mln_style.Global_State_Map, // Borrowed: valid until the query returns. Nil for none.
	tile_id:       Overscaled_Tile_ID,
	feature_state: ^Source_Feature_State, // Borrowed: valid until the query returns. Nil for none.
	// How the map's lng/lat maps to its world square, which the features'
	// tile coordinates are in.
	world:         ^mln_style.World_Mapping, // Borrowed: valid until the query returns.
}

// The ground a frame drew of the terrain, which a query finds the features
// of some layers on.
@(private)
Query_Ground :: struct {
	elevation: ^Terrain_Elevation, // Borrowed: valid until the query returns.
	// Whether the layers' points stand on the ground, rather than their
	// features lying on it. A point that stands shows raised, where the
	// query's lines of sight can meet the ground far beyond it, or not at
	// all, so every feature of a rendered tile is a candidate, and the
	// layer's hit test decides.
	standing:  bool,
}

// Where a query looks in a tile: its geometry in tile units, seen through
// the camera. Stack-built; never stored.
Query_Region :: struct {
	// Distance to the near plane in camera pixels, including the depth remap for
	// Mercator volumes.
	near_distance:        f64,
	// The parts of this tile that finer tiles have not replaced.
	mask:                 ^Tile_Mask, // Borrowed: valid until the query returns.
	// What the tile holds; nil for a region that isn't of a tile's contents.
	contents:             ^Geometry_Contents, // Borrowed: valid until the query returns.
	// The query's geometry. For a layer that draws 3D geometry
	// (`VOLUME` of its `Layer_Type`), it reaches along
	// the lines of sight to where the view starts drawing, so that it holds
	// the footprints of what they meet; the layer's hit test follows the
	// lines of sight from `screen`.
	geometry:             []mln_style.Geometry_Coordinate, // Borrowed: valid until the query returns.
	// The screen points of `geometry`, from the view's top left: where the
	// query's lines of sight start.
	screen:               []Screen_Coordinate, // Borrowed: valid until the query returns.
	// Over terrain, the ground the frame drew under the tile, where the
	// lines of sight meet it at `geometry`, for the layers that stand on it.
	ground:               Maybe(Tile_Ground),
	// Whether every feature of the tile is a candidate, rather than those
	// around `geometry` (`Query_Ground.standing`).
	whole_tile:           bool,
	view:                 ^View, // Borrowed: valid until the query returns.
	projector:            ^Tile_Projector, // Borrowed: valid until the query returns.
	// The tile's overscaled ID (whose `overscaled_z` is the zoom at which its
	// layout properties were evaluated).
	tile_id:              Overscaled_Tile_ID,
	pixels_to_tile_units: f32,
	// Style global state for evaluating `global-state` expressions during hit tests.
	global_state:         ^mln_style.Global_State_Map, // Borrowed: valid until the query returns. Nil for none.
	// How far around the geometry the layers' features may reach, in
	// pixels.
	padding:              f32,
}

// What the hit tests of layers whose features stand at points share
// (`hit` of a `Layer_Type`), as circles do:

// The layout that produced the candidate geometry, including its tile's
// evaluated layout properties and subdivision settings, for the layer
// `layer_id`, whose type reads tiles as an `I`. Borrows the region's tile.
@(require_results)
query_region_data :: proc(
	self: ^Query_Region,
	$I: typeid,
	layer_id: string,
) -> (
	data: intrinsics.type_field_type(I, "data"),
	ok: bool,
) {
	if self.contents == nil {
		return
	}
	return input_find_laid(I, self.contents, layer_id)
}

// The height of the ground under `point` of the tile, in meters; 0
// without ground.
@(require_results)
query_region_ground_height :: proc(self: ^Query_Region, point: mln_style.Geometry_Coordinate) -> f64 {
	if ground, ok := &self.ground.?; ok {
		return f64(tile_ground_height(ground, ([2]f32)(point)))
	}
	return 0
}

// Where the query's lines of sight meet the plane `elevation` meters
// up, in tile units, moved back by a layer's `translate` along the axes
// of `anchor` (`translate_query_geometry`): the query of what lies in
// that plane, aligned with the map. Returns memory from `allocator`; free it
// with `delete`.
@(require_results)
query_region_plane_geometry :: proc(
	self: ^Query_Region,
	elevation: f64,
	translate: [2]f32,
	anchor: mln_style.Translate_Anchor_Type,
	allocator := context.allocator,
) -> mln_style.Geometry_Coordinates {
	plane := make(mln_style.Geometry_Coordinates, 0, len(self.screen), allocator)
	for &p in self.screen {
		world: [2]f64
		if view_is_globe(self.view) {
			// On the globe, the line of sight meets the sphere at a
			// location, whose place in Web Mercator's square the
			// tiles are in.
			location, err := view_screen_coordinate_to_lat_lng_at(self.view, &p, elevation, .Unwrapped)
			if err != nil {
				continue
			}
			world = mln_style.world_mapping_world_from_lat_lng(view_world(self.view), &location)
		} else {
			world = view_screen_coordinate_to_world_at(self.view, &p, elevation)
			if !support.is_finite(world) {
				continue
			}
		}
		append(&plane, tile_coordinate_to_geometry_coordinate(self.projector.tile_id, &world))
	}
	bearing := f32(-view_bearing_rad(self.view))
	translated, ok := translate_query_geometry(
		plane[:],
		translate,
		anchor,
		bearing,
		self.pixels_to_tile_units,
		allocator,
	)
	if !ok {
		return plane
	}
	delete(plane)
	return translated
}

// Where `point`, in tile units, `elevation` meters up, shows in the
// view, in pixels from its bottom left.
@(require_results)
query_region_viewport_point :: proc(self: ^Query_Region, point: [2]f64, elevation: f64) -> [2]f32 {
	point := point
	clip := tile_projector_project(self.projector, &point, elevation).point
	size := view_size(self.view)
	return {(f32(clip.x) + 1) * f32(size.width) * 0.5, (f32(clip.y) + 1) * f32(size.height) * 0.5}
}

// `size`, of what stands at `point`, `elevation` meters up, scaled by
// how far that is from the camera as `pitch_scale` says for
// `pitch_alignment`: aligned with the map, a size kept in the
// viewport's pixels grows with the distance in the map's plane; aligned
// with the viewport, a size kept in the map's pixels shrinks with it.
@(require_results)
query_region_pitch_scaled_size :: proc(
	self: ^Query_Region,
	size: f32,
	point: mln_style.Geometry_Coordinate,
	elevation: f64,
	pitch_scale: mln_style.Circle_Pitch_Scale_Type,
	pitch_alignment: mln_style.Alignment_Type,
) -> f32 {
	point := ([2]f64)(point)
	distance := tile_projector_project(self.projector, &point, elevation).signed_distance_from_camera
	camera_distance := view_camera_to_center_distance(self.view)
	switch {
	case pitch_scale == .Viewport && pitch_alignment == .Map:
		return size * f32(distance / camera_distance)
	case pitch_scale == .Map && pitch_alignment == .Viewport:
		return size * f32(camera_distance / distance)
	}
	return size
}

// Whether what stands at `drawn`, where its layer draws it in tile
// units (translated), `elevation` meters up, and hides behind the
// ground, shows as the shaders draw it: in front of the globe's
// horizon, through the projection as blended, and over terrain where
// the ground in front of it fades it less than halfway
// (`tile_ground_visibility`).
@(require_results)
query_region_shows :: proc(self: ^Query_Region, drawn: [2]f64, elevation: f64) -> bool {
	drawn := drawn
	if view_is_globe(self.view) && tile_projector_project_as_drawn(self.projector, &drawn, elevation).occluded {
		return false
	}
	ground, ok := &self.ground.?
	return !ok || tile_ground_visibility(ground, self.view, drawn, elevation) >= 0.5
}

// How many times its padding a query reaches past its geometry in `tile`
// for the features aligned with the map: on the globe, which draws them
// the same size everywhere, they span more of the tile's units away from
// the equator, the most at the tile's edge nearest a pole. Where that scale
// exceeds 1, lines grow at least as much as symbols during the transition
// because the center's pixel scale is at least 1.
@(private)
map_aligned_padding_scale :: proc(view: ^View, tile: Unwrapped_Tile_ID) -> f64 {
	scale := f64(1)
	for y in ([2]f64{0, f64(mln_style.EXTENT)}) {
		point := [2]f64{0, y}
		scale = support.max_num(scale, projection_line_scale_at(view_projection(view), view, &point, tile))
	}
	return scale
}

// The screen points, from the top left of `view`, that a query of
// `geometry` tests. A geometry's edges are followed in steps where its
// corners alone would cut off part of what it covers: past the globe's
// limb, where a point stands for the nearest horizon point, and over
// terrain (`over_terrain`), where the ground an edge passes over doesn't
// lie between the ground under its ends.
//
// The result aliases `geometry` or is in temp memory.
@(private)
query_screen_geometry :: proc(view: ^View, geometry: []Screen_Coordinate, over_terrain: bool) -> []Screen_Coordinate {
	STEPS :: 32
	past_limb :: proc(view: ^View, geometry: []Screen_Coordinate) -> bool {
		if !view_is_globe(view) {
			return false
		}
		for &p in geometry {
			if !vertical_perspective_projection_screen_coordinate_hits_globe(view, &p, 0) {
				return true
			}
		}
		return false
	}
	if len(geometry) < 2 || !(over_terrain || past_limb(view, geometry)) {
		return geometry
	}
	traced := make([dynamic]Screen_Coordinate, 0, (len(geometry) - 1) * STEPS + 1, context.temp_allocator)
	for i in 0 ..< len(geometry) - 1 {
		from, to := geometry[i], geometry[i + 1]
		for k in 0 ..< STEPS {
			t := f64(k) / f64(STEPS)
			append(&traced, from + (to - from) * t)
		}
	}
	append(&traced, geometry[len(geometry) - 1])
	return traced[:]
}

// The features a query found, by layer id. Owns its ids, its arrays and the
// features, all from one allocator: free it with `query_results_destroy`.
@(private)
Query_Results :: map[string][dynamic]Found

// Frees what the results own, which came from `allocator`.
@(private)
query_results_destroy :: proc(results: ^Query_Results, allocator := context.allocator) {
	for layer_id, &found in results {
		delete(layer_id, allocator)
		support.destroy_list(&found, found_destroy)
	}
	delete(results^)
	results^ = nil
}

// A feature a query found, and how far from the camera where it hits
// what a layer draws in 3D (the `f64` of a `Hit`).
//
// Free it with `found_destroy`.
@(private)
Found :: struct {
	feature:  Tile_Feature, // Owned.
	distance: Maybe(f64),
}

@(private)
found_destroy :: proc(self: ^Found) {
	tile_feature_destroy(&self.feature)
	self^ = {}
}

// `feature`, at no distance. Takes ownership of `feature`.
@(private, require_results)
found_from_feature :: proc(feature: Tile_Feature) -> Found {
	return {feature = feature}
}

// Whether and where a query hits a feature (`hit` of a `Layer_Type`).
Hit :: union #no_nil {
	Hit_Miss,
	Hit_In_Place,
	// The query hits what a layer draws of the feature in 3D (`VOLUME` of its
	// `Layer_Type`) this far from the camera, as
	// `Projected_Tile_Point.signed_distance_from_camera` measures it: the
	// results of such layers' features go nearest first, none above its layer's
	// place.
	f64,
}

// The query misses the feature.
Hit_Miss :: struct {}

// The query hits the feature, which takes its layer's place in the
// results.
Hit_In_Place :: struct {}

// `Hit_In_Place` for a hit, else `Hit_Miss`.
@(require_results)
hit_from_bool :: proc(hit: bool) -> Hit {
	if hit {
		return Hit_In_Place{}
	}
	return Hit_Miss{}
}

// The deepest tile, down to zoom 13, that holds all of `geometry`: where a
// query's filter places a feature that has no tile, as `within` and
// `distance` need. The geometry's coordinates in the zoom-0 tile, 2^13
// units wide, choose the tile exactly down to there, where a unit of the
// tile is under a metre. A geometry that reaches past the Mercator world,
// as past 85.05° or across the antimeridian, is in the zoom-0 tile, the
// only one whose units hold it.
@(private)
tile_holding :: proc(geometry: ^geo_types.Geometry(f64)) -> mln_style.Canonical_Tile_ID {
	DEEPEST :: u8(13)
	world := mln_style.canonical_tile_id_make(0, 0, 0)
	points := mln_style.convert_geometry_to_tile(geometry, world)
	defer mln_style.tile_feature_geometry_collection_destroy(&points)
	min_, max_ := [2]u32{max(u32), max(u32)}, [2]u32{0, 0}
	for ring in points.rings {
		for point in ring {
			if point.x < 0 || i32(point.x) >= mln_style.EXTENT || point.y < 0 || i32(point.y) >= mln_style.EXTENT {
				return world
			}
			min_ = linalg.min(min_, ([2]u32)(point))
			max_ = linalg.max(max_, ([2]u32)(point))
		}
	}
	if min_.x > max_.x {
		return world
	}
	// The zoom-0 tile holds them all.
	z := u8(0)
	for deep := DEEPEST; deep > 0; deep -= 1 {
		shift := u32(DEEPEST - deep)
		if min_.x >> shift == max_.x >> shift && min_.y >> shift == max_.y >> shift {
			z = deep
			break
		}
	}
	shift := u32(DEEPEST - z)
	return mln_style.canonical_tile_id_make(z, min_.x >> shift, min_.y >> shift)
}

// A feature of a feature index or a collision index, which a query looks
// up in its tile's data.
//
// Holds strong references to its names; copy it with
// `indexed_subfeature_clone` and free it with `indexed_subfeature_destroy`.
// derive(Wire)
Indexed_Subfeature :: struct {
	// The feature's index in its source layer.
	index:              int,
	// The feature's source layer.
	source_layer_name:  ^support.Shared_String `wire:"with=shared_string"`, // Strong.
	// The id of the layer that leads the bucket the feature is in.
	bucket_leader_id:   ^support.Shared_String `wire:"with=shared_string"`, // Strong.
	// Where the feature is among those the bucket indexed, which results
	// sort by.
	sort_index:         int,
	// The record of the bucket of a feature in a collision index
	// (`Item.record`); 0 elsewhere.
	bucket_instance_id: u32,
	// The id of the collision group a collision index placed the feature
	// in; 0 elsewhere.
	collision_group_id: u16,
	// How a collision index placed the feature's shapes. Only a collision
	// index sets it, so the worker codec doesn't carry it.
	overlap_mode:       Overlap `wire:"skip"`,
	// Where a collision index's shape of the feature stands, if it hides
	// behind the ground (`Item.stands_at`).
	// Only a collision index sets it.
	stands_at:          Maybe(Indexed_Subfeature_Stands_At) `wire:"skip"`,
}

// A point of the tile, in tile units, and a height in meters.
Indexed_Subfeature_Stands_At :: struct {
	point:  [2]f64,
	height: f64,
}

// Shares both names.
@(require_results)
indexed_subfeature_clone :: proc(self: ^Indexed_Subfeature) -> Indexed_Subfeature {
	copied := self^
	copied.source_layer_name = support.arc_clone(self.source_layer_name)
	copied.bucket_leader_id = support.arc_clone(self.bucket_leader_id)
	return copied
}

// Releases both names.
indexed_subfeature_destroy :: proc(self: ^Indexed_Subfeature) {
	support.arc_release(self.source_layer_name)
	support.arc_release(self.bucket_leader_id)
	self^ = {}
}

// Writes the text, as a string crosses. With `shared_string_read`, what the
// `wire:"with=shared_string"` tag names: a pointer type can't be in the
// `wire_write` group.
@(private)
shared_string_write :: proc(self: ^^support.Shared_String, w: ^mln_wire.Writer) {
	text := support.shared_string_text(self^)
	mln_wire.string_write(&text, w)
}

// Reads what `shared_string_write` wrote: a new strong reference, from
// `context.allocator`.
@(private)
shared_string_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == ^support.Shared_String {
	text := mln_wire.string_read(string, r) or_return
	defer delete(text)
	return support.shared_string_create(text), true
}

// A box of a feature index: one ring of a feature.
// derive(Wire)
@(private)
Entry :: struct {
	// The feature's index in its source layer.
	index:      u32,
	// The order the feature was inserted in; a query returns later features
	// first.
	sort_index: u32,
	// The feature's `Origin`, by its index in the feature index's.
	origin:     u32,
}

// The source layer of features, and the leader of the bucket they are in.
//
// Owns its strings, both from the feature index's allocator: free it with
// `origin_destroy`.
// derive(Wire)
@(private)
Origin :: struct {
	source_layer_name: string, // Owned.
	bucket_leader_id:  string, // Owned.
}

// Returns memory from `allocator`; free it with `origin_destroy`.
@(private, require_results)
origin_clone :: proc(self: ^Origin, allocator := context.allocator) -> Origin {
	return {
		source_layer_name = strings.clone(self.source_layer_name, allocator),
		bucket_leader_id = strings.clone(self.bucket_leader_id, allocator),
	}
}

// Frees the strings, which came from `allocator`.
@(private)
origin_destroy :: proc(self: ^Origin, allocator := context.allocator) {
	delete(self.source_layer_name, allocator)
	delete(self.bucket_leader_id, allocator)
	self^ = {}
}

// A box's min x, min y, max x and max y, in tile units.
@(private)
Feature_Index_Bounds :: [4]i16

// A feature index as a tile's layout fills it. Finish it with
// `feature_index_feature_index_builder_finish`, or free it with
// `feature_index_builder_destroy`.
@(private)
Feature_Index_Builder :: struct {
	// The rings' entries and boxes, in insertion order.
	entries:            [dynamic]Entry, // Owned.
	boxes:              [dynamic]Feature_Index_Bounds, // Owned.
	origins:            [dynamic]Origin, // Owned.
	sort_index:         u32,
	bucket_layer_ids:   map[string][dynamic]string, // Owned, with its strings.
	// Sparse feature-transform edits per bucket leader ID, for buckets whose
	// features were modified during layout.
	transformed_layers: map[string]^Transformed_Features, // Owned; each value Strong.
	tile_data:          Maybe(Tile_Tile_Data), // Owned.
	// What the containers and their strings are from.
	allocator:          runtime.Allocator,
}

// A copy of a bucket's layer ids. Returns memory from `allocator`; free it with
// `layer_ids_destroy`.
@(private = "file")
layer_ids_clone :: proc(layer_ids: []string, allocator: runtime.Allocator) -> [dynamic]string {
	copied := make([dynamic]string, 0, len(layer_ids), allocator)
	for layer_id in layer_ids {
		append(&copied, strings.clone(layer_id, allocator))
	}
	return copied
}

// Frees a bucket's layer ids, which came from `allocator`.
@(private = "file")
layer_ids_destroy :: proc(layer_ids: ^[dynamic]string, allocator: runtime.Allocator) {
	for layer_id in layer_ids {
		delete(layer_id, allocator)
	}
	delete(layer_ids^)
	layer_ids^ = nil
}

// Frees `origins`, whose strings came from `allocator`.
@(private = "file")
origins_destroy :: proc(origins: ^[dynamic]Origin, allocator: runtime.Allocator) {
	for &origin in origins {
		origin_destroy(&origin, allocator)
	}
	delete(origins^)
	origins^ = nil
}

// Frees `bucket_layer_ids`, whose strings came from `allocator`.
@(private = "file")
bucket_layer_ids_destroy :: proc(bucket_layer_ids: ^map[string][dynamic]string, allocator: runtime.Allocator) {
	for leader, &layer_ids in bucket_layer_ids {
		delete(leader, allocator)
		layer_ids_destroy(&layer_ids, allocator)
	}
	delete(bucket_layer_ids^)
	bucket_layer_ids^ = nil
}

// Frees `transformed_layers`, whose keys came from `allocator`, and releases
// the edits.
@(private = "file")
transformed_layers_destroy :: proc(
	transformed_layers: ^map[string]^Transformed_Features,
	allocator: runtime.Allocator,
) {
	for leader, edits in transformed_layers {
		delete(leader, allocator)
		support.arc_release(edits)
	}
	delete(transformed_layers^)
	transformed_layers^ = nil
}

// Destroys the tile data, and leaves nil.
@(private = "file")
tile_data_destroy :: proc(tile_data: ^Maybe(Tile_Tile_Data)) {
	if data, ok := &tile_data.?; ok {
		tile_tile_data_destroy(data)
	}
	tile_data^ = nil
}

// An empty index of `tile_data`'s features, sharing the tile data. Takes
// ownership of `tile_data`. Returns memory from `allocator`; free it with
// `feature_index_builder_destroy`.
@(private, require_results)
feature_index_builder_make :: proc(
	tile_data: Maybe(Tile_Tile_Data),
	allocator := context.allocator,
) -> Feature_Index_Builder {
	return {
		entries = make([dynamic]Entry, allocator),
		boxes = make([dynamic]Feature_Index_Bounds, allocator),
		origins = make([dynamic]Origin, allocator),
		bucket_layer_ids = make(map[string][dynamic]string, allocator),
		transformed_layers = make(map[string]^Transformed_Features, allocator),
		tile_data = tile_data,
		allocator = allocator,
	}
}

@(private)
feature_index_builder_destroy :: proc(self: ^Feature_Index_Builder) {
	delete(self.entries)
	delete(self.boxes)
	origins_destroy(&self.origins, self.allocator)
	bucket_layer_ids_destroy(&self.bucket_layer_ids, self.allocator)
	transformed_layers_destroy(&self.transformed_layers, self.allocator)
	tile_data_destroy(&self.tile_data)
	self^ = {}
}

// Records the layers of the bucket whose leader is `bucket_leader_id`,
// which a query of the bucket's features looks at. Copies the ids.
@(private)
feature_index_builder_set_bucket_layer_ids :: proc(
	self: ^Feature_Index_Builder,
	bucket_leader_id: string,
	layer_ids: []string,
) {
	copied := layer_ids_clone(layer_ids, self.allocator)
	if held, found := &self.bucket_layer_ids[bucket_leader_id]; found {
		layer_ids_destroy(held, self.allocator)
		held^ = copied
		return
	}
	self.bucket_layer_ids[strings.clone(bucket_leader_id, self.allocator)] = copied
}

// Records sparse feature-transform edits for the bucket whose leader is
// `bucket_leader_id`, so queries hit-test and return transformed geometry
// (and suppress `whole_polygons` consistently across tile seams). Copies the
// id; takes ownership of `edits`' strong reference.
@(private)
feature_index_builder_set_transformed_layer :: proc(
	self: ^Feature_Index_Builder,
	bucket_leader_id: string,
	edits: ^Transformed_Features,
) {
	if held, found := &self.transformed_layers[bucket_leader_id]; found {
		support.arc_release(held^)
		held^ = edits
		return
	}
	self.transformed_layers[strings.clone(bucket_leader_id, self.allocator)] = edits
}

// The index of the origin of features of `source_layer_name` in the
// bucket of `bucket_leader_id`, added if new.
@(private = "file")
feature_index_builder_origin :: proc(
	self: ^Feature_Index_Builder,
	source_layer_name: string,
	bucket_leader_id: string,
) -> u32 {
	// A layout inserts a bucket's features together, so the origin is
	// most often the last one.
	#reverse for origin, i in self.origins {
		if origin.source_layer_name == source_layer_name && origin.bucket_leader_id == bucket_leader_id {
			return u32(i)
		}
	}
	append(
		&self.origins,
		Origin {
			source_layer_name = strings.clone(source_layer_name, self.allocator),
			bucket_leader_id = strings.clone(bucket_leader_id, self.allocator),
		},
	)
	return u32(len(self.origins) - 1)
}

// Adds the feature at `index` of `source_layer_name`, with the box of
// each of its rings that reaches into the tile, to the bucket of
// `bucket_leader_id`, whose layers `feature_index_builder_set_bucket_layer_ids`
// recorded.
@(private)
feature_index_builder_insert :: proc(
	self: ^Feature_Index_Builder,
	geometries: ^mln_style.Tile_Feature_Geometry_Collection,
	index: int,
	source_layer_name: string,
	bucket_leader_id: string,
) {
	// No source layer holds more features than a u32 counts.
	index, fits := support.try_int_cast(u32, index)
	if !fits {
		return
	}
	origin := feature_index_builder_origin(self, source_layer_name, bucket_leader_id)
	sort_index := self.sort_index
	self.sort_index += 1
	for ring in geometries.rings {
		min_, max_ := envelope(ring[:]) or_continue
		extent := mln_style.EXTENT
		if i32(min_.x) < extent && i32(min_.y) < extent && max_.x >= 0 && max_.y >= 0 {
			append(&self.entries, Entry{index = index, sort_index = sort_index, origin = origin})
			append(&self.boxes, Feature_Index_Bounds{min_.x, min_.y, max_.x, max_.y})
		}
	}
}

// The index of the features inserted. Takes ownership of `self`: the caller
// zeroes its builder or stops using it. Free the index with
// `query_feature_index_destroy`; it keeps the builder's allocator.
@(private, require_results)
feature_index_feature_index_builder_finish :: proc(self: Feature_Index_Builder) -> Query_Feature_Index {
	return {
		entries = self.entries,
		boxes = self.boxes,
		origins = self.origins,
		bucket_layer_ids = self.bucket_layer_ids,
		transformed_layers = self.transformed_layers,
		tile_data = self.tile_data,
		contents_allocator = self.allocator,
	}
}

// An R-tree of `boxes`, whose items are their indices; `ok` false if there are
// none. It holds the coordinates as `i32`, as sorting sums them. Returns
// memory from `allocator`; free it with `geo_index.r_tree_destroy`.
@(private)
build_tree :: proc(
	boxes: []Feature_Index_Bounds,
	allocator := context.allocator,
) -> (
	tree: geo_index.R_Tree(i32),
	ok: bool,
) {
	if len(boxes) == 0 {
		return {}, false
	}
	builder := geo_index.r_tree_builder_make(i32, u32(len(boxes)), allocator)
	for bounds in boxes {
		_ = geo_index.r_tree_builder_add(&builder, i32(bounds[0]), i32(bounds[1]), i32(bounds[2]), i32(bounds[3]))
	}
	// It fails only for another number of boxes than the builder was made for.
	finished, err := geo_index.r_tree_builder_finish(builder)
	return finished, err == nil
}

// A tile's features by their bounding boxes, and the tile data they are in.
//
// Free it with `query_feature_index_destroy`. Share it with
// `support.arc_create(index, query_feature_index_destroy)`. Crosses threads: it
// is only read once shared, and each cache is filled once, by the first query
// that needs it, under its `sync.Once`. Move it only before it is shared.
Query_Feature_Index :: struct {
	using arc:          support.Arc,
	// Indexes `boxes`, once a query has built it; nil when there are
	// none.
	tree_once:          sync.Once,
	tree:               Maybe(geo_index.R_Tree(i32)), // Owned. Set once, under `tree_once`.
	// Decoded geometry of large multipart features picked by point
	// queries, by sort index. All the rings of one insertion share it.
	// The map doesn't change once built, so its values keep their addresses.
	multipart_once:     sync.Once,
	multipart:          map[u32]Query_Feature_Index_Multipart, // Owned. Set once, under `multipart_once`.
	// The rings' entries and boxes, in insertion order.
	entries:            [dynamic]Entry, // Owned.
	boxes:              [dynamic]Feature_Index_Bounds, // Owned.
	origins:            [dynamic]Origin, // Owned.
	bucket_layer_ids:   map[string][dynamic]string, // Owned, with its strings.
	transformed_layers: map[string]^Transformed_Features, // Owned; each value Strong.
	tile_data:          Maybe(Tile_Tile_Data), // Owned.
	// What the containers, their strings and the caches are from.
	contents_allocator: runtime.Allocator,
}

// One feature's geometry, once a query has decoded it.
@(private)
Query_Feature_Index_Multipart :: struct {
	once:     sync.Once,
	geometry: mln_style.Tile_Feature_Geometry_Collection, // Owned. Set once, under `once`.
}

// The geometry, or nil before one is set. Borrowed: valid until the index's
// tile data changes.
@(private, require_results)
query_feature_index_multipart_get :: proc(
	self: ^Query_Feature_Index_Multipart,
) -> ^mln_style.Tile_Feature_Geometry_Collection {
	if !sync.atomic_load_explicit(&self.once.done, .Acquire) {
		return nil
	}
	return &self.geometry
}

// Sets the geometry unless another thread set one first, and returns the one
// that is set. Takes ownership of `geometry`, which it frees when it isn't
// used. Borrowed: valid until the index's tile data changes.
@(private)
query_feature_index_multipart_get_or_init :: proc(
	self: ^Query_Feature_Index_Multipart,
	geometry: mln_style.Tile_Feature_Geometry_Collection,
) -> ^mln_style.Tile_Feature_Geometry_Collection {
	Set :: struct {
		cell:     ^Query_Feature_Index_Multipart,
		geometry: mln_style.Tile_Feature_Geometry_Collection, // Owned, until the cell takes it.
	}
	set := Set{self, geometry}
	sync.once_do(&self.once, proc(data: rawptr) {
			set := (^Set)(data)
			set.cell.geometry = set.geometry
			set.geometry = {}
		}, &set)
	mln_style.tile_feature_geometry_collection_destroy(&set.geometry)
	return &self.geometry
}

// Destroys the decoded geometry and leaves the cache empty and unbuilt.
@(private = "file")
query_feature_index_multipart_take :: proc(self: ^Query_Feature_Index) {
	for _, &cell in self.multipart {
		mln_style.tile_feature_geometry_collection_destroy(&cell.geometry)
	}
	delete(self.multipart)
	self.multipart = nil
	self.multipart_once = {}
}

// Leaves the zero value but for `arc`.
query_feature_index_destroy :: proc(self: ^Query_Feature_Index) {
	if tree, ok := &self.tree.?; ok {
		geo_index.r_tree_destroy(tree)
	}
	query_feature_index_multipart_take(self)
	delete(self.entries)
	delete(self.boxes)
	origins_destroy(&self.origins, self.contents_allocator)
	bucket_layer_ids_destroy(&self.bucket_layer_ids, self.contents_allocator)
	transformed_layers_destroy(&self.transformed_layers, self.contents_allocator)
	tile_data_destroy(&self.tile_data)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Prints `FeatureIndex { entries: <their number>, bucket_layer_ids: {..}, ..
// }`.
query_feature_index_debug_format :: proc(b: ^strings.Builder, self: ^Query_Feature_Index) {
	fmt.sbprintf(b, "FeatureIndex {{ entries: %d, bucket_layer_ids: {{", len(self.entries))
	// In the order of the leaders, so that the text is always the same.
	bucket_layer_ids := query_feature_index_bucket_layer_ids(self)
	defer mln_style.sorted_map_destroy(&bucket_layer_ids)
	it := mln_style.sorted_map_iter(&bucket_layer_ids)
	for leader, layer_ids in mln_style.sorted_map_iter_next(&it) {
		if it.index > 1 {
			strings.write_string(b, ", ")
		}
		support.write_rust_debug_str(b, leader)
		strings.write_string(b, ": [")
		for layer_id, i in layer_ids {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			support.write_rust_debug_str(b, layer_id)
		}
		strings.write_byte(b, ']')
	}
	strings.write_string(b, "}, .. }")
}

// The bounding box (min, max) of int16 points; `ok` false if there are none.
@(private = "file")
envelope :: proc(
	points: []mln_style.Geometry_Coordinate,
) -> (
	min_: mln_style.Geometry_Coordinate,
	max_: mln_style.Geometry_Coordinate,
	ok: bool,
) {
	if len(points) == 0 {
		return {}, {}, false
	}
	first := points[0]
	min_, max_ = first, first
	for p in points[1:] {
		min_ = linalg.min(min_, p)
		max_ = linalg.max(max_, p)
	}
	return min_, max_, true
}

// The tile data the index's features are in; nil for a tile without
// data. Borrowed: valid until the index's tile data changes.
@(require_results)
query_feature_index_data :: proc(self: ^Query_Feature_Index) -> ^Tile_Tile_Data {
	tile_data, _ := &self.tile_data.?
	return tile_data
}

// Sets the tile data the index's features are in, which it takes ownership of,
// and forgets the geometry decoded from the data it had. The index must not be
// shared.
@(private)
query_feature_index_set_data :: proc(self: ^Query_Feature_Index, tile_data: Maybe(Tile_Tile_Data)) {
	query_feature_index_multipart_take(self)
	tile_data_destroy(&self.tile_data)
	self.tile_data = tile_data
}

// The cache of decoded multipart geometry for a query of `screen`; nil for a
// query that doesn't use one.
//
// Large multipart features can recur at almost every pointer position.
// Area queries may visit a whole tile, so don't retain what they decode.
@(private)
query_feature_index_multipart_for_query :: proc(
	self: ^Query_Feature_Index,
	screen: []Screen_Coordinate,
) -> ^map[u32]Query_Feature_Index_Multipart {
	if len(screen) != 1 {
		return nil
	}
	tile_data, ok := &self.tile_data.?
	if !ok {
		return nil
	}
	if _, encoded := tile_tile_data_encoded_bytes(tile_data); !encoded {
		return nil
	}
	sync.once_do(
		&self.multipart_once,
		proc(data: rawptr) {
			MIN_RINGS :: 16
			self := (^Query_Feature_Index)(data)
			self.multipart = make(map[u32]Query_Feature_Index_Multipart, self.contents_allocator)
			start := 0
			for entry, i in self.entries {
				// The rings of one insertion follow each other.
				if i + 1 < len(self.entries) && self.entries[i + 1].sort_index == entry.sort_index {
					continue
				}
				if i + 1 - start >= MIN_RINGS {
					self.multipart[entry.sort_index] = {}
				}
				start = i + 1
			}
		},
		self,
	)
	return &self.multipart
}

// Adds the features of `selection` that `region` touches to `result`,
// later features first. What it adds is from `allocator`, which `result` must
// be from. The error lives in temp memory.
@(private)
query_feature_index_query :: proc(
	self: ^Query_Feature_Index,
	result: ^Query_Results,
	selection: ^Feature_Selection,
	region: ^Query_Region,
	allocator := context.allocator,
) -> (
	err: mln_style.Error,
) {
	tile_data := query_feature_index_data(self)
	if tile_data == nil {
		return nil
	}
	sync.once_do(&self.tree_once, proc(data: rawptr) {
			self := (^Query_Feature_Index)(data)
			if tree, ok := build_tree(self.boxes[:], self.contents_allocator); ok {
				self.tree = tree
			}
		}, self)
	tree, ok := &self.tree.?
	if !ok {
		return nil
	}

	globe_scale := f32(map_aligned_padding_scale(region.view, region.projector.tile_id))
	additional_padding := support.saturating_cast(
		i16,
		support.min_num(region.padding * region.pixels_to_tile_units * globe_scale, f32(mln_style.EXTENT)),
	)
	min_, max_: mln_style.Geometry_Coordinate
	if region.whole_tile {
		min_, max_ = {0, 0}, {i16(mln_style.EXTENT), i16(mln_style.EXTENT)}
	} else {
		has_points: bool
		min_, max_, has_points = envelope(region.geometry)
		if !has_points {
			return nil
		}
	}
	// The padded box's corners are tile coordinates, clamped to i16 as the
	// query's are.
	min_x := intrinsics.saturating_sub(min_.x, additional_padding)
	min_y := intrinsics.saturating_sub(min_.y, additional_padding)
	max_x := intrinsics.saturating_add(max_.x, additional_padding)
	max_y := intrinsics.saturating_add(max_.y, additional_padding)
	// Only a box that reaches into the tile finds features.
	extent := mln_style.EXTENT
	if min_x > max_x || min_y > max_y || max_x < 0 || max_y < 0 || i32(min_x) >= extent || i32(min_y) >= extent {
		return nil
	}
	found := geo_index.r_tree_search(tree, i32(min_x), i32(min_y), i32(max_x), i32(max_y), context.temp_allocator)
	features := make([dynamic]Entry, 0, len(found), context.temp_allocator)
	for i in found {
		if int(i) < len(self.entries) {
			append(&features, self.entries[i])
		}
	}
	// Later features first, each once. Entries that tie are one feature's, and
	// alike.
	support.sort_unstable_by(features[:], proc(a, b: Entry) -> bool {return a.sort_index > b.sort_index})
	tile_layers := tile_layers_make(tile_data, allocator)
	defer tile_layers_destroy(&tile_layers)
	multipart := query_feature_index_multipart_for_query(self, region.screen)
	for feature, i in features {
		if i > 0 && features[i - 1].sort_index == feature.sort_index {
			continue
		}
		origin := &self.origins[feature.origin]
		cached: ^Query_Feature_Index_Multipart
		if multipart != nil {
			if cell, exists := &multipart[feature.sort_index]; exists {
				cached = cell
			}
		}
		temp := runtime.default_temp_allocator_temp_begin()
		err = query_feature_index_add_feature(
			self,
			result,
			&tile_layers,
			int(feature.index),
			origin.source_layer_name,
			origin.bucket_leader_id,
			selection,
			region,
			cached,
			allocator,
		)
		add_feature_temp_end(temp, err, allocator)
		if err != nil {
			return err
		}
	}
	return nil
}

// The features of `symbol_features`, which the collision index found,
// that `selection` selects, in the order their bucket last drew them:
// `feature_sort_order`, by index in the source layer; nil keeps the order of
// the source data. Returns memory from `allocator`; free it with
// `query_results_destroy`. The error lives in temp memory.
@(private)
query_feature_index_lookup_symbol_features :: proc(
	self: ^Query_Feature_Index,
	symbol_features: []Indexed_Subfeature,
	selection: ^Feature_Selection,
	feature_sort_order: Maybe([]int),
	allocator := context.allocator,
) -> (
	result: Query_Results,
	err: mln_style.Error,
) {
	result = make(Query_Results, allocator)
	tile_data := query_feature_index_data(self)
	if tile_data == nil {
		return result, nil
	}
	tile_layers := tile_layers_make(tile_data, allocator)
	defer tile_layers_destroy(&tile_layers)

	// Later features first, as elsewhere. Symbols can move in their
	// bucket's order after the collision index finds them, so a bucket
	// that sorts its symbols by their place on screen gives its current
	// order; the others keep the order of the source data. One feature
	// needs no order.
	Sorted_Feature :: struct {
		feature: ^Indexed_Subfeature, // Borrowed: valid until the lookup returns.
		place:   int,
	}
	sorted_features := make([dynamic]Sorted_Feature, 0, len(symbol_features), context.temp_allocator)
	if order, ok := feature_sort_order.?; ok && len(symbol_features) > 1 {
		// A feature can have many symbols: it sorts by its first one, which
		// a pass from the end of the order leaves.
		first := make(map[int]int, context.temp_allocator)
		for feature in symbol_features {
			first[feature.index] = len(order)
		}
		#reverse for index, position in order {
			if slot, found := &first[index]; found {
				slot^ = position
			}
		}
		for &feature in symbol_features {
			append(&sorted_features, Sorted_Feature{&feature, first[feature.index]})
		}
	} else {
		for &feature in symbol_features {
			append(&sorted_features, Sorted_Feature{&feature, feature.sort_index})
		}
	}
	slice.sort_by(sorted_features[:], proc(a, b: Sorted_Feature) -> bool {return a.place > b.place})

	for sorted in sorted_features {
		feature := sorted.feature
		temp := runtime.default_temp_allocator_temp_begin()
		err = query_feature_index_add_feature(
			self,
			&result,
			&tile_layers,
			feature.index,
			support.shared_string_text(feature.source_layer_name),
			support.shared_string_text(feature.bucket_leader_id),
			selection,
			nil,
			nil,
			allocator,
		)
		add_feature_temp_end(temp, err, allocator)
		if err != nil {
			query_results_destroy(&result, allocator)
			return nil, err
		}
	}
	return result, nil
}

// Ends the temp memory of one feature of a query, so that a query of many
// features keeps none; an error, and results that `allocator` puts there, stay.
@(private = "file")
add_feature_temp_end :: proc(temp: runtime.Arena_Temp, err: mln_style.Error, allocator: runtime.Allocator) {
	if err == nil && allocator != context.temp_allocator {
		runtime.default_temp_allocator_temp_end(temp)
	} else if temp.arena != nil {
		runtime.arena_temp_ignore(temp)
	}
}

// Adds the feature `index` of the source layer `source_layer_name` of
// `tile_layers`, of the bucket of `bucket_leader_id`, to `result` under
// each layer of `selection` it is in, where it touches `region`. A
// symbol layer's features need no region (nil): the collision index found
// them. `cached` is the feature's place in the multipart cache; nil for none.
@(private = "file")
query_feature_index_add_feature :: proc(
	self: ^Query_Feature_Index,
	result: ^Query_Results,
	tile_layers: ^Tile_Layers,
	index: int,
	source_layer_name: string,
	bucket_leader_id: string,
	selection: ^Feature_Selection,
	region: ^Query_Region,
	cached: ^Query_Feature_Index_Multipart,
	allocator: runtime.Allocator,
) -> (
	err: mln_style.Error,
) {
	// Every leader the index holds has its bucket's layers.
	layer_ids, known := self.bucket_layer_ids[bucket_leader_id]
	assert(known, "unknown bucket leader") // The caller names a leader of the index.
	if !known {
		return nil
	}

	// The source layer, the feature and its state are the same for every
	// layer of the bucket: they are read once, where one of its layers
	// is queried.
	queried := false
	for layer_id in layer_ids {
		if layer_id in selection.layers {
			queried = true
			break
		}
	}
	if !queried {
		return nil
	}
	source_layer, has_layer, layer_err := tile_layers_layer(tile_layers, source_layer_name, allocator)
	error_from_tile_error(layer_err) or_return
	assert(has_layer, "source layer missing") // The tile's layout read the layer from this data.
	if !has_layer {
		return nil
	}
	if edits, transformed := self.transformed_layers[bucket_leader_id]; transformed {
		source_layer = tile_layer_with_edits(source_layer, support.arc_clone(edits), allocator)
	}
	defer tile_layer_destroy(&source_layer)
	if tile_layer_is_dropped(&source_layer, index) {
		return nil
	}
	feature, feature_err := tile_layer_feature(&source_layer, index, allocator)
	error_from_tile_error(feature_err) or_return
	defer tile_data_feature_destroy(&feature)
	geometry: ^mln_style.Tile_Feature_Geometry_Collection
	geometry_err: Tile_Error
	// Transformed geometry is already stored in the layer's edits.
	if cached != nil && !tile_layer_is_feature_edited(&source_layer, index) {
		geometry = query_feature_index_multipart_get(cached)
		if geometry == nil {
			geometry, geometry_err = tile_data_feature_geometry(&feature)
			error_from_tile_error(geometry_err) or_return
			geometry = query_feature_index_multipart_get_or_init(
				cached,
				mln_style.tile_feature_geometry_collection_clone(geometry, self.contents_allocator),
			)
		}
	} else {
		geometry, geometry_err = tile_data_feature_geometry(&feature)
		error_from_tile_error(geometry_err) or_return
	}
	source_layer_id := tile_layer_name(&source_layer)
	state := feature_state_make(allocator)
	defer mln_style.sorted_map_destroy(&state)
	if selection.feature_state != nil {
		id := mln_style.geometry_tile_feature_id(&feature.geometry_tile_feature, context.temp_allocator)
		if id_str, has_id := feature_id_to_string(&id, context.temp_allocator); has_id {
			mln_style.sorted_map_destroy(&state)
			state = source_feature_state_state(selection.feature_state, source_layer_id, id_str, allocator)
		}
	}

	for layer_id in layer_ids {
		render_layer, selected := selection.layers[layer_id]
		if !selected {
			continue
		}

		base := render_layer_base(render_layer)
		needs_cross_tile_index := erased_layer_type_places(erased_evaluated_layer_entry(base.evaluated_properties))
		// The camera's zoom, not the tile's whole one: a query goes by the size
		// the feature shows at.
		hit: Hit = Hit_Miss{}
		if region == nil && needs_cross_tile_index {
			hit = Hit_In_Place{}
		} else if region != nil && !needs_cross_tile_index {
			hit = render_layer_hit(render_layer, region, &feature.geometry_tile_feature, geometry, &state)
		}
		distance: Maybe(f64)
		switch at in hit {
		case Hit_Miss:
			continue
		case Hit_In_Place:
		case f64:
			distance = at
		}

		// Match layer filters and source queries, including overzoomed tiles.
		if filter, ok := &selection.options.filter.?; ok {
			context_ := mln_style.Evaluation_Context {
				zoom         = f64(selection.tile_id.overscaled_z),
				feature      = &feature.geometry_tile_feature,
				global_state = selection.global_state,
			}
			if !mln_style.filter_evaluate(filter, &context_) {
				continue
			}
		}

		geojson, convert_err := convert_feature(
			&feature.geometry_tile_feature,
			geometry,
			selection.tile_id.canonical,
			selection.world,
			allocator,
		)
		error_from_tile_error(convert_err) or_return
		converted := tile_feature_from_feature(geojson, allocator)
		converted.source = strings.clone(mln_style.erased_layer_style_base(base.style).source, allocator)
		converted.source_layer = strings.clone(source_layer_id, allocator)
		mln_style.sorted_map_destroy(&converted.state)
		converted.state = feature_state_clone(&state, allocator)
		if layer_id not_in result {
			result[strings.clone(layer_id, allocator)] = make([dynamic]Found, allocator)
		}
		append(&result[layer_id], Found{feature = converted, distance = distance})
	}
	return nil
}

// The bucket leaders and their layer ids (sorted, for inspection). Returns
// memory from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private, require_results)
query_feature_index_bucket_layer_ids :: proc(
	self: ^Query_Feature_Index,
	allocator := context.allocator,
) -> mln_style.Sorted_Map(string, [dynamic]string) {
	bucket_layer_ids := mln_style.sorted_map_make(
		string,
		[dynamic]string,
		proc(leader: ^string) {delete(leader^)},
		proc(layer_ids: ^[dynamic]string) {layer_ids_destroy(layer_ids, context.allocator)},
		allocator = allocator,
	)
	for leader, layer_ids in self.bucket_layer_ids {
		_, _ = mln_style.sorted_map_insert(
			&bucket_layer_ids,
			strings.clone(leader, allocator),
			layer_ids_clone(layer_ids[:], allocator),
		)
	}
	return bucket_layer_ids
}

// `query_geometry`, a query's geometry in tile units, moved back by a
// layer's `translate` (in pixels, at `pixels_to_tile_units`), turned by
// `-bearing` for a translation anchored to the viewport: what a layer that
// translates its features tests them against. `ok` false without a
// translation. Returns memory from `allocator`; free it with `delete`.
@(require_results)
translate_query_geometry :: proc(
	query_geometry: []mln_style.Geometry_Coordinate,
	translate: [2]f32,
	anchor_type: mln_style.Translate_Anchor_Type,
	bearing: f32,
	pixels_to_tile_units: f32,
	allocator := context.allocator,
) -> (
	translated: mln_style.Geometry_Coordinates,
	ok: bool,
) {
	if translate == {} {
		return nil, false
	}

	translate_vec := mln_style.Geometry_Coordinate {
		support.saturating_cast(i16, translate[0] * pixels_to_tile_units),
		support.saturating_cast(i16, translate[1] * pixels_to_tile_units),
	}
	if anchor_type == .Viewport {
		translate_vec = rotate_i16(translate_vec, -bearing)
	}

	translated = make(mln_style.Geometry_Coordinates, 0, len(query_geometry), allocator)
	for p in query_geometry {
		append(
			&translated,
			mln_style.Geometry_Coordinate {
				intrinsics.saturating_sub(p.x, translate_vec.x),
				intrinsics.saturating_sub(p.y, translate_vec.y),
			},
		)
	}
	return translated, true
}

when ODIN_TEST {
	// The bucket leader of each box, in the order they were inserted. Returns
	// memory from `allocator`; the strings borrow from the index.
	@(private)
	query_feature_index_leaders :: proc(self: ^Query_Feature_Index, allocator := context.allocator) -> []string {
		leaders := make([dynamic]string, 0, len(self.entries), allocator)
		for entry in self.entries {
			append(&leaders, self.origins[entry.origin].bucket_leader_id)
		}
		return leaders[:]
	}

	// The index as it crosses, without its tile data. Returns memory from
	// `allocator`.
	@(private)
	query_feature_index_encode_grid :: proc(
		self: ^Query_Feature_Index,
		allocator := context.allocator,
	) -> [dynamic]u8 {
		w := mln_wire.writer_make(allocator)
		query_feature_index_write(self, &w)
		encoded, err := mln_wire.writer_finish(w)
		fmt.assertf(err == nil, "%s", err.? or_else "")
		return encoded
	}

}

// An index crosses, for a tile worker in another wasm instance
// (`worker_worker_codec.odin`), without its tile data, which the side that
// reads it has (it sent it) and sets (`query_feature_index_set_data`).
// impl(Wire)
query_feature_index_write :: proc(self: ^Query_Feature_Index, w: ^mln_wire.Writer) {
	mln_wire.write_varint(w, u64(len(self.origins)))
	for &origin in self.origins {
		origin_write(&origin, w)
	}
	bucket_layer_ids := query_feature_index_bucket_layer_ids(self)
	defer mln_style.sorted_map_destroy(&bucket_layer_ids)
	mln_style.sorted_map_write(&bucket_layer_ids, w)
	mln_wire.write_varint(w, u64(len(self.entries)))
	for &entry in self.entries {
		entry_write(&entry, w)
	}
	mln_wire.dynamic_write(&self.boxes, w)
	// The edits cross in the order of the leaders.
	leaders := make([dynamic]string, 0, len(self.transformed_layers))
	defer delete(leaders)
	for leader in self.transformed_layers {
		append(&leaders, leader)
	}
	slice.sort(leaders[:])
	transformed_len := len(leaders)
	mln_wire.int_write(&transformed_len, w)
	for &leader in leaders {
		mln_wire.string_write(&leader, w)
		transformed_features_write(self.transformed_layers[leader], w)
	}
}

// Reads what `query_feature_index_write` wrote, with empty caches and no tile
// data, from `context.allocator`; free it with
// `query_feature_index_destroy`.
// impl(Wire)
query_feature_index_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	Query_Feature_Index {
	index := Query_Feature_Index {
		contents_allocator = context.allocator,
	}
	defer if !ok {
		query_feature_index_destroy(&index)
	}
	origins_len := mln_wire.reader_length_of(r, Origin) or_return
	index.origins = make([dynamic]Origin, 0, origins_len)
	for _ in 0 ..< origins_len {
		append(&index.origins, origin_read(Origin, r) or_return)
	}
	bucket_layer_ids := mln_style.sorted_map_read(mln_style.Sorted_Map(string, [dynamic]string), r) or_return
	index.bucket_layer_ids = make(map[string][dynamic]string)
	// The index takes the ids: the map read has no destroy procs, and frees
	// only its arrays.
	it := mln_style.sorted_map_iter(&bucket_layer_ids)
	for leader, layer_ids in mln_style.sorted_map_iter_next(&it) {
		index.bucket_layer_ids[leader] = layer_ids^
	}
	mln_style.sorted_map_destroy(&bucket_layer_ids)
	entries_len := mln_wire.reader_length_of(r, Entry) or_return
	index.entries = make([dynamic]Entry, 0, entries_len)
	for _ in 0 ..< entries_len {
		append(&index.entries, entry_read(Entry, r) or_return)
	}
	index.boxes = mln_wire.dynamic_read([dynamic]Feature_Index_Bounds, r) or_return
	transformed_len := mln_wire.reader_length(r) or_return
	index.transformed_layers = make(map[string]^Transformed_Features)
	for _ in 0 ..< transformed_len {
		leader := mln_wire.string_read(string, r) or_return
		edits, edits_ok := transformed_features_read(Transformed_Features, r)
		if !edits_ok {
			delete(leader)
			return {}, false
		}
		shared := support.arc_create(edits, transformed_features_destroy)
		if held, repeated := &index.transformed_layers[leader]; repeated {
			delete(leader)
			support.arc_release(held^)
			held^ = shared
		} else {
			index.transformed_layers[leader] = shared
		}
	}
	if len(index.entries) != len(index.boxes) {
		mln_wire.reader_fail(r, "feature index entries and boxes differ in number")
		return {}, false
	}
	for entry in index.entries {
		if int(entry.origin) >= len(index.origins) {
			mln_wire.reader_fail(r, "feature index origin out of range")
			return {}, false
		}
	}
	for origin in index.origins {
		if origin.bucket_leader_id not_in index.bucket_layer_ids {
			mln_wire.reader_fail(r, "feature index bucket leader unknown")
			return {}, false
		}
	}
	return index, true
}
