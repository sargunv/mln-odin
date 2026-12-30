#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_index "mln:third_party/geo_index"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Fails the test unless `translate_query_geometry` gives `expected`.
expect_translated :: proc(
	t: ^testing.T,
	query: []mln_style.Geometry_Coordinate,
	translate: [2]f32,
	anchor_type: mln_style.Translate_Anchor_Type,
	bearing: f32,
	pixels_to_tile_units: f32,
	expected: []mln_style.Geometry_Coordinate,
	loc := #caller_location,
) {
	translated, ok := translate_query_geometry(query, translate, anchor_type, bearing, pixels_to_tile_units)
	defer delete(translated)
	testing.expect(t, ok, "translate_query_geometry is None", loc = loc)
	testing.expectf(t, slice.equal(translated[:], expected), "expected %v, got %v", expected, translated, loc = loc)
}

// A geometry of copies of `rings`. Free it with
// `tile_feature_geometry_collection_destroy`.
geometry_collection :: proc(rings: ..[]mln_style.Geometry_Coordinate) -> mln_style.Tile_Feature_Geometry_Collection {
	copies := make([dynamic]mln_style.Geometry_Coordinates, 0, len(rings))
	for ring in rings {
		append(&copies, slice.clone_to_dynamic(ring))
	}
	return {rings = copies}
}

// Adds a feature of `rings` to `builder`.
insert_rings :: proc(
	builder: ^Feature_Index_Builder,
	index: int,
	source_layer_name: string,
	bucket_leader_id: string,
	rings: ..[]mln_style.Geometry_Coordinate,
) {
	geometries := geometry_collection(..rings)
	defer mln_style.tile_feature_geometry_collection_destroy(&geometries)
	feature_index_builder_insert(builder, &geometries, index, source_layer_name, bucket_leader_id)
}

@(test)
query__feature_index__tests__translating_a_query_does_not_flip_it_across_the_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	query := []mln_style.Geometry_Coordinate{{min(i16), max(i16)}}
	expect_translated(t, query, {1.0, -1.0}, .Map, 0.0, 8.0, query)
}

@(test)
query__feature_index__tests__a_translated_layer_queries_the_geometry_moved_against_its_translation :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	query := []mln_style.Geometry_Coordinate{{10, 10}, {20, 20}}
	none, ok := translate_query_geometry(query, {0.0, 0.0}, .Map, 0.0, 8.0)
	defer delete(none)
	testing.expect(t, !ok)
	expect_translated(t, query, {1.0, -2.0}, .Map, 1.0, 8.0, {{2, 26}, {12, 36}})
	// Viewport anchor: the translation is rotated by -bearing.
	expect_translated(t, query, {1.0, 0.0}, .Viewport, f32(math.PI / 2), 8.0, {{10, 18}, {20, 28}})
}

// A feature is indexed by the box of each of its rings that reaches
// into the tile; a ring outside the tile or without points adds none.
@(test)
query__feature_index__tests__insert_indexes_the_rings_that_reach_into_the_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := feature_index_builder_make(nil)
	feature_index_builder_set_bucket_layer_ids(&builder, "a", {"a", "b"})
	inside := []mln_style.Geometry_Coordinate{{10, 10}, {20, 30}}
	outside := []mln_style.Geometry_Coordinate{{9000, 10}}
	insert_rings(&builder, 0, "layer", "a", inside)
	insert_rings(&builder, 1, "layer", "a", outside)
	insert_rings(&builder, 2, "layer", "a", {})
	insert_rings(&builder, 3, "layer", "a", {}, inside)
	index := feature_index_feature_index_builder_finish(builder)
	defer query_feature_index_destroy(&index)
	bucket_layer_ids := query_feature_index_bucket_layer_ids(&index)
	defer mln_style.sorted_map_destroy(&bucket_layer_ids)
	layer_ids, found := mln_style.sorted_map_get(&bucket_layer_ids, "a")
	if testing.expect(t, found) {
		testing.expectf(t, slice.equal(layer_ids[:], []string{"a", "b"}), "got %v", layer_ids)
	}
	leaders := query_feature_index_leaders(&index)
	defer delete(leaders, context.allocator)
	testing.expectf(t, slice.equal(leaders, []string{"a", "a"}), "got %v", leaders)
	indexes := make([dynamic]u32)
	defer delete(indexes)
	for entry in index.entries {
		append(&indexes, entry.index)
	}
	testing.expectf(t, slice.equal(indexes[:], []u32{0, 3}), "got %v", indexes)
	testing.expectf(
		t,
		slice.equal(index.boxes[:], []Feature_Index_Bounds{{10, 10, 20, 30}, {10, 10, 20, 30}}),
		"got %v",
		index.boxes,
	)
}

@(test)
query__feature_index__tests__only_point_picks_retain_large_multipart_geometry_until_tile_data_changes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	tile :: proc() -> Maybe(Tile_Tile_Data) {
		return Tile_Tile_Data(mvt_tile_create(mln_wire.shared_bytes_create({})))
	}
	ring := []mln_style.Geometry_Coordinate{{10, 10}, {20, 30}}
	rings: [16][]mln_style.Geometry_Coordinate
	slice.fill(rings[:], ring)
	builder := feature_index_builder_make(tile())
	insert_rings(&builder, 0, "layer", "a", ..rings[:15])
	large := geometry_collection(..rings[:])
	defer mln_style.tile_feature_geometry_collection_destroy(&large)
	feature_index_builder_insert(&builder, &large, 1, "layer", "a")
	index := feature_index_feature_index_builder_finish(builder)
	defer query_feature_index_destroy(&index)
	point := []Screen_Coordinate{{1.0, 2.0}}
	testing.expect(t, query_feature_index_multipart_for_query(&index, {point[0], point[0]}) == nil)
	cache := query_feature_index_multipart_for_query(&index, point)
	if !testing.expect(t, cache != nil) {
		return
	}
	testing.expect(t, 0 not_in cache)
	if !testing.expect(t, 1 in cache) {
		return
	}
	// A cell that nothing filled, which takes a copy.
	testing.expect(t, query_feature_index_multipart_get(&cache[1]) == nil)
	query_feature_index_multipart_get_or_init(&cache[1], mln_style.tile_feature_geometry_collection_clone(&large))
	again := query_feature_index_multipart_for_query(&index, point)
	if !testing.expect(t, again != nil && 1 in again) {
		return
	}
	kept := query_feature_index_multipart_get(&again[1])
	testing.expect(t, kept != nil && mln_style.tile_feature_geometry_collection_equal(kept, &large))
	query_feature_index_set_data(&index, tile())
	after := query_feature_index_multipart_for_query(&index, point)
	if !testing.expect(t, after != nil && 1 in after) {
		return
	}
	testing.expect(t, query_feature_index_multipart_get(&after[1]) == nil)
}

@(test)
query__feature_index__tests__crosses_with_its_boxes :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := feature_index_builder_make(nil)
	feature_index_builder_set_bucket_layer_ids(&builder, "leader", {"leader"})
	for i in 0 ..< 100 {
		x := i16(i * 80)
		ring := []mln_style.Geometry_Coordinate{{x, 10}, {x + 5, 4000}}
		insert_rings(&builder, i, "layer", "leader", ring, ring)
	}
	index := feature_index_feature_index_builder_finish(builder)
	defer query_feature_index_destroy(&index)
	encoded := query_feature_index_encode_grid(&index)
	defer delete(encoded)
	w := mln_wire.writer_make()
	wire_write(&index, &w)
	message, write_err := mln_wire.writer_finish(w)
	defer delete(message)
	testing.expect_value(t, write_err, nil)
	r := mln_wire.Reader {
		bytes = message[:],
	}
	decoded, ok := wire_read(Query_Feature_Index, &r)
	if !testing.expect(t, ok, "reading the index failed") {
		return
	}
	defer query_feature_index_destroy(&decoded)
	testing.expect_value(t, len(r.bytes), 0)
	testing.expect(t, slice.equal(decoded.entries[:], index.entries[:]))
	testing.expect(t, slice.equal(decoded.boxes[:], index.boxes[:]))
	decoded_encoded := query_feature_index_encode_grid(&decoded)
	defer delete(decoded_encoded)
	testing.expect(t, slice.equal(decoded_encoded[:], encoded[:]))
	testing.expect_value(t, index.boxes[14], Feature_Index_Bounds{560, 10, 565, 4000})
}

// A point geometry, which owns nothing.
point_geometry :: proc(lon, lat: f64) -> geo_types.Geometry(f64) {
	return geo_types.point_make(lon, lat)
}

// Fails the test unless `tile_holding` gives the tile `z`, `x`, `y`. Takes
// ownership of `geometry`.
expect_tile_holding :: proc(
	t: ^testing.T,
	geometry: geo_types.Geometry(f64),
	z: u8,
	x, y: u32,
	loc := #caller_location,
) {
	geometry := geometry
	defer geo_types.geometry_destroy(&geometry)
	testing.expect_value(t, tile_holding(&geometry), mln_style.canonical_tile_id_make(z, x, y), loc = loc)
}

@(test)
query__feature_index__tests__the_tile_holding_a_geometry_is_the_deepest_down_to_zoom_13 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A point a little east and north of 0, 0 is in the zoom-13 tile
	// southeast of the center.
	expect_tile_holding(t, point_geometry(0.01, 0.01), 13, 4096, 4095)
	// A line across the prime meridian holds only in the world's tile,
	// and one in the northwest quarter in that quarter's.
	line :: proc(a, b: [2]f64) -> geo_types.Geometry(f64) {
		return geo_types.line_string_from_iter([][2]f64{a, b})
	}
	expect_tile_holding(t, line({-1.0, 1.0}, {1.0, 1.0}), 0, 0, 0)
	expect_tile_holding(t, line({-170.0, 80.0}, {-100.0, 10.0}), 1, 0, 0)
	// Past the Mercator world, near a pole or a world copy away, only the
	// world's tile holds the coordinates.
	expect_tile_holding(t, point_geometry(0.0, 86.0), 0, 0, 0)
	expect_tile_holding(t, point_geometry(190.0, 10.0), 0, 0, 0)
	// An empty geometry is placed in the world's tile.
	empty := geo_types.Multi_Point(f64){make([dynamic]geo_types.Point(f64))}
	expect_tile_holding(t, empty, 0, 0, 0)
}

@(test)
query__feature_index__tests__indexes_boxes_whose_extent_or_center_overflows_i16 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Wider than i16 holds, and with an x sum past it.
	for x in ([][2]i16{{-2000, 31000}, {2000, 31000}}) {
		boxes: [20]Feature_Index_Bounds
		for &box, i in boxes {
			box = {x[0], i16(i * 10), x[1], i16(i * 10 + 5)}
		}
		tree, ok := build_tree(boxes[:])
		defer geo_index.r_tree_destroy(&tree)
		testing.expect(t, ok, "boxes")
		found := geo_index.r_tree_search(&tree, 3000, 0, 3010, 10)
		defer delete(found, context.allocator)
		testing.expect_value(t, len(found), 2)
	}
}

// The clone, the equality and the destroy of the query options and of an
// extension's value: what a clone holds is its own.
@(test)
port__query__options_and_extension_values_clone_deeply :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids := make([dynamic]string)
	append(&ids, strings.clone("a"), strings.clone("b"))
	options := rendered_query_options_make(ids, mln_style.Filter{})
	options_copy := rendered_query_options_clone(&options)
	rendered_query_options_destroy(&options)
	rendered_query_options_destroy(&options)
	testing.expect(t, options.layer_ids == nil && options.filter == nil)
	copied_ids, has_ids := options_copy.layer_ids.?
	testing.expectf(t, has_ids && slice.equal(copied_ids[:], []string{"a", "b"}), "got %v", copied_ids)
	testing.expect(t, options_copy.filter != nil)
	rendered_query_options_destroy(&options_copy)

	null: Feature_Extension_Value
	text: Feature_Extension_Value = Feature_Extension_Value_Value{strings.clone("5")}
	defer feature_extension_value_destroy(&text)
	features := make([dynamic]mln_style.Feature(f64, mln_style.Property_Map))
	feature_ := mln_style.feature_make(
		geo_types.Geometry(f64)(geo_types.point_make(1.0, 2.0)),
		nil,
		feature_properties_destroy,
	)
	feature_.id = strings.clone("id")
	_, _ = mln_style.sorted_map_insert(&feature_.properties, strings.clone("name"), strings.clone("value"))
	append(&features, feature_)
	collection: Feature_Extension_Value = features
	defer feature_extension_value_destroy(&collection)
	values := [?]^Feature_Extension_Value{&null, &text, &collection}
	for a, i in values {
		copied := feature_extension_value_clone(a)
		defer feature_extension_value_destroy(&copied)
		for b, j in values {
			testing.expect_value(t, feature_extension_value_equal(&copied, b), i == j)
		}
	}
}

// The text of an index, with the leaders in order.
@(test)
port__query__feature_index__debug_names_the_buckets_and_counts_the_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := feature_index_builder_make(nil)
	feature_index_builder_set_bucket_layer_ids(&builder, "z", {"z"})
	feature_index_builder_set_bucket_layer_ids(&builder, "a", {"replaced"})
	feature_index_builder_set_bucket_layer_ids(&builder, "a", {"a", "b"})
	insert_rings(&builder, 0, "layer", "a", {{10, 10}})
	index := feature_index_feature_index_builder_finish(builder)
	defer query_feature_index_destroy(&index)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	query_feature_index_debug_format(&b, &index)
	testing.expect_value(
		t,
		strings.to_string(b),
		`FeatureIndex { entries: 1, bucket_layer_ids: {"a": ["a", "b"], "z": ["z"]}, .. }`,
	)
}

// A message that ends early, or that names what the index lacks, is an error
// that frees what was read.
@(test)
port__query__feature_index__a_malformed_index_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := feature_index_builder_make(nil)
	defer feature_index_builder_destroy(&builder)
	feature_index_builder_set_bucket_layer_ids(&builder, "a", {"a"})
	insert_rings(&builder, 0, "layer", "a", {{10, 10}, {20, 30}})
	// The message of an index that borrows the builder's fields.
	encode :: proc(builder: Feature_Index_Builder) -> [dynamic]u8 {
		index := feature_index_feature_index_builder_finish(builder)
		return query_feature_index_encode_grid(&index)
	}
	expect_error :: proc(t: ^testing.T, message: []u8, expected: mln_wire.Error, loc := #caller_location) {
		r := mln_wire.Reader {
			bytes = message,
		}
		_, ok := wire_read(Query_Feature_Index, &r)
		testing.expect(t, !ok, loc = loc)
		testing.expect_value(t, mln_wire.reader_error(&r), expected, loc = loc)
	}

	whole := encode(builder)
	defer delete(whole)
	for end in 0 ..< len(whole) {
		r := mln_wire.Reader {
			bytes = whole[:end],
		}
		_, ok := wire_read(Query_Feature_Index, &r)
		testing.expectf(t, !ok, "the first %d bytes are read as an index", end)
	}
	expect_error(t, whole[:3], "length too large")
	expect_error(t, whole[:9], "unexpected end of input")
	expect_error(t, whole[:len(whole) - 5], "length too large")
	expect_error(t, whole[:len(whole) - 1], "unexpected end of input")

	builder.entries[0].origin = 1
	out_of_range := encode(builder)
	defer delete(out_of_range)
	expect_error(t, out_of_range[:], "feature index origin out of range")
	builder.entries[0].origin = 0

	append(&builder.boxes, Feature_Index_Bounds{0, 0, 1, 1})
	differing := encode(builder)
	defer delete(differing)
	expect_error(t, differing[:], "feature index entries and boxes differ in number")
	pop(&builder.boxes)

	insert_rings(&builder, 1, "layer", "unknown", {{10, 10}})
	unknown := encode(builder)
	defer delete(unknown)
	expect_error(t, unknown[:], "feature index bucket leader unknown")
}

// Queries

// A layer that a query looks at: its hit test tells a feature by the x of its
// first point, which it hits at that distance where `volume` says so. A
// feature at `MISSED_X` is a miss.
Fake_Layer :: struct {
	render_layer:         Render_Layer,
	style:                mln_style.Erased_Layer_Style,
	evaluated_properties: Erased_Evaluated_Layer,
	entry:                Erased_Layer_Type,
	base:                 Render_Layer_Base,
	layer_base:           mln_style.Layer_Base,
	places:               bool,
	volume:               bool,
	hits:                 int,
	// How many of the features it was asked about have a state.
	states:               int,
}

MISSED_X :: 500

@(rodata)
fake_render_layer_vtable := Render_Layer_VTable {
	base = proc(self: ^Render_Layer) -> ^Render_Layer_Base {
		return &container_of(self, Fake_Layer, "render_layer").base
	},
	hit = proc(
		self: ^Render_Layer,
		region: ^Query_Region,
		feature: ^mln_style.Geometry_Tile_Feature,
		geometry: ^mln_style.Tile_Feature_Geometry_Collection,
		feature_state: ^mln_style.Feature_State,
	) -> Hit {
		fake := container_of(self, Fake_Layer, "render_layer")
		fake.hits += 1
		if !mln_style.sorted_map_is_empty(feature_state) {
			fake.states += 1
		}
		x := geometry.rings[0][0].x
		if x == MISSED_X {
			return hit_from_bool(false)
		}
		return f64(x) if fake.volume else hit_from_bool(true)
	},
}

@(rodata)
fake_style_vtable := mln_style.Erased_Layer_Style_VTable {
	base = proc(self: ^mln_style.Erased_Layer_Style) -> ^mln_style.Layer_Base {
		return &container_of(self, Fake_Layer, "style").layer_base
	},
}

@(rodata)
fake_evaluated_layer_vtable := Erased_Evaluated_Layer_VTable {
	entry = proc(self: ^Erased_Evaluated_Layer) -> ^Erased_Layer_Type {
		return &container_of(self, Fake_Layer, "evaluated_properties").entry
	},
}

@(rodata)
fake_layer_type_vtable := Erased_Layer_Type_VTable {
	places = proc(self: ^Erased_Layer_Type) -> bool {
		return container_of(self, Fake_Layer, "entry").places
	},
}

// Sets `fake` up where it is, which it must not leave.
fake_layer_init :: proc(fake: ^Fake_Layer) {
	fake.render_layer.vtable = &fake_render_layer_vtable
	fake.style.vtable = &fake_style_vtable
	fake.evaluated_properties.vtable = &fake_evaluated_layer_vtable
	fake.entry.vtable = &fake_layer_type_vtable
	fake.base.style = &fake.style
	fake.base.evaluated_properties = &fake.evaluated_properties
	fake.layer_base.source = "s"
}

// What the query tests share: an index of points of a tile, layers `a`, `b`
// (3D) and `symbols`, and a selection of them. Set up in place, which it must
// not leave; free it with `query_fixture_destroy`.
Query_Fixture :: struct {
	index:     Query_Feature_Index, // Owned.
	a:         Fake_Layer,
	b:         Fake_Layer,
	symbols:   Fake_Layer,
	layers:    Query_Layers, // Owned.
	options:   Rendered_Query_Options, // Owned.
	states:    Source_Feature_State, // Owned.
	selection: Feature_Selection,
}

// The x of the fixture's features, by index; their y is 100.
POINT_XS :: [5]i16{100, 200, MISSED_X, 4000, 100}

// The features have their index as the property "i" and 10 more as the id.
// All but 4 are of the bucket of `a` and `b`; 4 is of the bucket of `symbols`,
// `hidden`, which no selection has, and `a`.
query_fixture_init :: proc(f: ^Query_Fixture) {
	features := make([dynamic]Geo_Json_Feature)
	for x, i in POINT_XS {
		properties := mln_style.value_object_make()
		_, _ = mln_style.sorted_map_insert(&properties, strings.clone("i"), mln_style.Feature_Value(f64(i)))
		append(
			&features,
			Geo_Json_Feature {
				geometry = geo_types.Geometry(i16)(geo_types.point_make(x, i16(100))),
				properties = mln_style.shared_property_map_create(properties),
				id = u64(10 + i),
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	builder := feature_index_builder_make(Tile_Tile_Data(shared_geo_json_features_create(features)))
	feature_index_builder_set_bucket_layer_ids(&builder, "a", {"a", "b"})
	feature_index_builder_set_bucket_layer_ids(&builder, "symbols", {"symbols", "hidden", "a"})
	for x, i in POINT_XS {
		at := []mln_style.Geometry_Coordinate{{x, 100}}
		// A feature of two rings is found once.
		insert_rings(&builder, i, "", "symbols" if i == 4 else "a", at, at)
	}
	f.index = feature_index_feature_index_builder_finish(builder)

	f.b.volume = true
	f.symbols.places = true
	f.layers = make(Query_Layers)
	fake_layer_init(&f.a)
	fake_layer_init(&f.b)
	fake_layer_init(&f.symbols)
	f.layers["a"] = &f.a.render_layer
	f.layers["b"] = &f.b.render_layer
	f.layers["symbols"] = &f.symbols.render_layer

	f.states = source_feature_state_make()
	state := feature_state_make()
	defer mln_style.sorted_map_destroy(&state)
	_, _ = mln_style.sorted_map_insert(&state, strings.clone("hover"), mln_style.Feature_Value(true))
	source_feature_state_update_state(&f.states, "", "11", &state)

	f.selection = {
		layers        = &f.layers,
		options       = &f.options,
		tile_id       = overscaled_tile_id_from_zxy(1, 1, 0),
		feature_state = &f.states,
		world         = &mln_style.mercator,
	}
}

query_fixture_destroy :: proc(f: ^Query_Fixture) {
	query_feature_index_destroy(&f.index)
	delete(f.layers)
	rendered_query_options_destroy(&f.options)
	source_feature_state_destroy(&f.states)
}

// A feature that a query is expected to find: its index, and its distance.
Expected_Found :: struct {
	index:    int,
	distance: Maybe(f64),
}

// Whether the layer `layer_id` found `expected`, in order, each with its id,
// property, place, source and state.
expect_found :: proc(
	t: ^testing.T,
	results: ^Query_Results,
	layer_id: string,
	expected: []Expected_Found,
	loc := #caller_location,
) {
	found := results[layer_id]
	if !testing.expectf(t, len(found) == len(expected), "%s found %d", layer_id, len(found), loc = loc) {
		return
	}
	for &hit, i in found {
		index := expected[i].index
		testing.expect_value(t, hit.distance, expected[i].distance, loc = loc)
		id, is_number := hit.feature.id.(u64)
		testing.expectf(t, is_number && id == u64(10 + index), "%s: %v", layer_id, hit.feature.id, loc = loc)
		if value, has := mln_style.sorted_map_get(&hit.feature.properties, "i"); testing.expect(t, has, loc = loc) {
			testing.expect_value(t, value.(f64) or_else -1.0, f64(index), loc = loc)
		}
		testing.expect_value(t, hit.feature.source, "s", loc = loc)
		testing.expect_value(t, hit.feature.source_layer, "", loc = loc)
		testing.expect_value(t, hit.feature.layer, "", loc = loc)
		testing.expect_value(t, mln_style.sorted_map_contains_key(&hit.feature.state, "hover"), index == 1, loc = loc)
		if geometry, ok := &hit.feature.geometry.?; testing.expect(t, ok, loc = loc) {
			point, is_point := geometry.(geo_types.Point(f64))
			// The tile is the northeast quarter of the world.
			xs := POINT_XS
			longitude := f64(xs[index]) / f64(mln_style.EXTENT) * 180.0
			testing.expectf(t, is_point && abs(point.coord.x - longitude) < 1e-9, "%v", geometry, loc = loc)
		}
	}
}

// A query finds the features whose boxes its padded geometry touches and the
// layers' hit tests accept, each once, later ones first, for each layer of the
// bucket that the selection has but those that the collision index places.
@(test)
port__query__feature_index__a_query_finds_later_features_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Query_Fixture
	query_fixture_init(&f)
	defer query_fixture_destroy(&f)
	state := transform_state_default()
	defer transform_state_destroy(&state)
	transform_state_set_size(&state, {512, 512})
	view := &state.view
	projector := tile_projector_make(view, overscaled_tile_id_to_unwrapped(f.selection.tile_id))
	geometry := []mln_style.Geometry_Coordinate{{90, 100}, {180, 100}}
	screen := []Screen_Coordinate{{1.0, 1.0}, {2.0, 1.0}}
	region := Query_Region {
		geometry             = geometry,
		screen               = screen,
		view                 = view,
		projector            = &projector,
		tile_id              = f.selection.tile_id,
		pixels_to_tile_units = 8.0,
	}
	query :: proc(t: ^testing.T, f: ^Query_Fixture, region: ^Query_Region) -> Query_Results {
		results := make(Query_Results)
		err := query_feature_index_query(&f.index, &results, &f.selection, region)
		testing.expect(t, err == nil)
		return results
	}

	// 200 is past the geometry's box.
	near := query(t, &f, &region)
	defer query_results_destroy(&near)
	testing.expect_value(t, len(near), 2)
	expect_found(t, &near, "a", {{4, nil}, {0, nil}})
	expect_found(t, &near, "b", {{0, 100.0}})
	testing.expect_value(t, f.a.hits, 2)
	testing.expect_value(t, f.symbols.hits, 0)

	// Three pixels of 8 units reach it.
	region.padding = 3.0
	padded := query(t, &f, &region)
	defer query_results_destroy(&padded)
	expect_found(t, &padded, "a", {{4, nil}, {1, nil}, {0, nil}})
	expect_found(t, &padded, "b", {{1, 200.0}, {0, 100.0}})
	testing.expect_value(t, f.a.states, 1)

	// The whole tile holds the others, one of which the layers miss.
	region.whole_tile = true
	region.geometry = nil
	f.a.hits = 0
	whole := query(t, &f, &region)
	defer query_results_destroy(&whole)
	expect_found(t, &whole, "a", {{4, nil}, {3, nil}, {1, nil}, {0, nil}})
	expect_found(t, &whole, "b", {{3, 4000.0}, {1, 200.0}, {0, 100.0}})
	testing.expect_value(t, f.a.hits, 5)

	// A filter keeps the features that it accepts.
	json, json_err := serde_json.from_str(`[">", ["get", "i"], 2]`)
	testing.expect(t, json_err == nil)
	defer serde_json.value_destroy(&json)
	convertible := mln_style.convertible_from_t(&json)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	filter_err: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&filter_err)
	filter, converts := mln_style.convert_filter(&convertible, functions, &filter_err)
	testing.expect(t, converts)
	f.options.filter = filter
	filtered := query(t, &f, &region)
	defer query_results_destroy(&filtered)
	expect_found(t, &filtered, "a", {{4, nil}, {3, nil}})
	expect_found(t, &filtered, "b", {{3, 4000.0}})

	// Nothing: no geometry, a box outside the tile, or no layer of the bucket.
	region.whole_tile = false
	empty := query(t, &f, &region)
	defer query_results_destroy(&empty)
	testing.expect_value(t, len(empty), 0)
	outside := []mln_style.Geometry_Coordinate{{max(i16), 100}, {8300, 100}}
	region.geometry = outside
	past := query(t, &f, &region)
	defer query_results_destroy(&past)
	testing.expect_value(t, len(past), 0)
	region.whole_tile = true
	clear(&f.layers)
	unselected := query(t, &f, &region)
	defer query_results_destroy(&unselected)
	testing.expect_value(t, len(unselected), 0)
}

// The features that a collision index found are looked up for the layers that
// it places alone, later ones first: by their first place in the bucket's
// current order, one without a place first, or else by the source's order.
@(test)
port__query__feature_index__symbols_are_looked_up_in_the_order_they_draw_in :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Query_Fixture
	query_fixture_init(&f)
	defer query_fixture_destroy(&f)
	// A bucket that the collision index places, of the features at 0, 1 and 3.
	source_layer_name := support.shared_string_create("")
	defer support.arc_release(source_layer_name)
	bucket_leader_id := support.shared_string_create("symbols")
	defer support.arc_release(bucket_leader_id)
	symbol :: proc(name, leader: ^support.Shared_String, index, sort_index: int) -> Indexed_Subfeature {
		return {index = index, source_layer_name = name, bucket_leader_id = leader, sort_index = sort_index}
	}
	symbols := []Indexed_Subfeature {
		symbol(source_layer_name, bucket_leader_id, 0, 5),
		symbol(source_layer_name, bucket_leader_id, 1, 7),
		symbol(source_layer_name, bucket_leader_id, 3, 6),
	}
	look_up :: proc(
		t: ^testing.T,
		f: ^Query_Fixture,
		symbols: []Indexed_Subfeature,
		order: Maybe([]int),
		expected: []Expected_Found,
		loc := #caller_location,
	) {
		results, err := query_feature_index_lookup_symbol_features(&f.index, symbols, &f.selection, order)
		defer query_results_destroy(&results)
		testing.expect(t, err == nil, loc = loc)
		testing.expect_value(t, len(results), 1 if len(expected) > 0 else 0, loc = loc)
		expect_found(t, &results, "symbols", expected, loc)
	}
	look_up(t, &f, symbols, nil, {{1, nil}, {3, nil}, {0, nil}})
	order := [?]int{1, 3, 0, 1}
	look_up(t, &f, symbols, order[:], {{0, nil}, {3, nil}, {1, nil}})
	look_up(t, &f, symbols, order[:2], {{0, nil}, {3, nil}, {1, nil}})
	// Symbols of one place keep the order that they were found in.
	look_up(t, &f, symbols, order[:0], {{0, nil}, {1, nil}, {3, nil}})
	look_up(t, &f, symbols[1:2], order[:], {{1, nil}})
	look_up(t, &f, nil, order[:], {})
	testing.expect_value(t, f.symbols.hits, 0)
	testing.expect_value(t, f.a.hits, 0)

	query_feature_index_set_data(&f.index, nil)
	look_up(t, &f, symbols, nil, {})
}

// Edits of a bucket's features hide what they drop and stand in for the
// geometry of what they change.
@(test)
port__query__feature_index__a_query_reads_a_bucket_s_edits :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Query_Fixture
	query_fixture_init(&f)
	defer query_fixture_destroy(&f)
	edits := make([dynamic]Transformed_Features_Edit)
	moved := geometry_collection({{4000, 100}})
	append(&edits, Transformed_Features_Edit{1, Feature_Edit_Dropped{}})
	append(&edits, Transformed_Features_Edit{0, Feature_Edit_Geometry{feature_type = .Point, rings = moved}})
	f.index.transformed_layers[strings.clone("a")] = support.arc_create(
		transformed_features_from_edits(edits),
		transformed_features_destroy,
	)
	state := transform_state_default()
	defer transform_state_destroy(&state)
	transform_state_set_size(&state, {512, 512})
	view := &state.view
	projector := tile_projector_make(view, overscaled_tile_id_to_unwrapped(f.selection.tile_id))
	region := Query_Region {
		whole_tile = true,
		view       = view,
		projector  = &projector,
		tile_id    = f.selection.tile_id,
	}
	results := make(Query_Results)
	defer query_results_destroy(&results)
	testing.expect(t, query_feature_index_query(&f.index, &results, &f.selection, &region) == nil)
	distances: [dynamic]Maybe(f64)
	defer delete(distances)
	for hit in results["b"] {
		append(&distances, hit.distance)
	}
	testing.expectf(t, slice.equal(distances[:], []Maybe(f64){4000.0, 4000.0}), "got %v", distances)
}

// The MVT tile of a layer "l" with one feature, a point at (100, 100) with id 7.
@(rodata)
point_tile := [21]u8 {
	0x1a,
	19,
	// The name, and the feature: its id, its type and its geometry.
	0x0a,
	1,
	'l',
	0x12,
	9,
	0x08,
	7,
	0x18,
	1,
	0x22,
	3,
	9,
	100,
	100,
	// The extent, 4096, and the version, 2.
	0x28,
	0x80,
	0x20,
	0x78,
	2,
}

// A point query keeps the geometry that it decodes of a feature of many rings
// and reads it again, but an edit of the feature stands in for it.
@(test)
port__query__feature_index__a_point_query_keeps_large_geometry_and_reads_edits :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Query_Fixture
	query_fixture_init(&f)
	defer query_fixture_destroy(&f)
	builder := feature_index_builder_make(
		Tile_Tile_Data(mvt_tile_create(mln_wire.shared_bytes_create(slice.clone_to_dynamic(point_tile[:])))),
	)
	feature_index_builder_set_bucket_layer_ids(&builder, "b", {"b"})
	rings: [16][]mln_style.Geometry_Coordinate
	slice.fill(rings[:], []mln_style.Geometry_Coordinate{{100, 100}})
	insert_rings(&builder, 0, "l", "b", ..rings[:])
	index := feature_index_feature_index_builder_finish(builder)
	defer query_feature_index_destroy(&index)
	state := transform_state_default()
	defer transform_state_destroy(&state)
	transform_state_set_size(&state, {512, 512})
	view := &state.view
	projector := tile_projector_make(view, overscaled_tile_id_to_unwrapped(f.selection.tile_id))
	region := Query_Region {
		screen     = {{1.0, 1.0}},
		whole_tile = true,
		view       = view,
		projector  = &projector,
		tile_id    = f.selection.tile_id,
	}
	expect_distance :: proc(
		t: ^testing.T,
		index: ^Query_Feature_Index,
		selection: ^Feature_Selection,
		region: ^Query_Region,
		distance: f64,
		loc := #caller_location,
	) {
		results := make(Query_Results)
		defer query_results_destroy(&results)
		testing.expect(t, query_feature_index_query(index, &results, selection, region) == nil, loc = loc)
		found := results["b"]
		if testing.expect_value(t, len(found), 1, loc = loc) {
			testing.expect_value(t, found[0].distance, distance, loc = loc)
			testing.expect_value(t, found[0].feature.source_layer, "l", loc = loc)
		}
	}
	expect_distance(t, &index, &f.selection, &region, 100.0)
	kept := query_feature_index_multipart_get(&index.multipart[0])
	if testing.expect(t, kept != nil) {
		// What is kept answers the next query.
		kept.rings[0][0].x = 300
		expect_distance(t, &index, &f.selection, &region, 300.0)
	}
	edits := make([dynamic]Transformed_Features_Edit)
	moved := geometry_collection({{4000, 100}})
	append(&edits, Transformed_Features_Edit{0, Feature_Edit_Geometry{feature_type = .Point, rings = moved}})
	index.transformed_layers[strings.clone("b")] = support.arc_create(
		transformed_features_from_edits(edits),
		transformed_features_destroy,
	)
	expect_distance(t, &index, &f.selection, &region, 4000.0)
}

// A screen point whose line of sight meets a plane nowhere is no part of the
// geometry there.
@(test)
port__query__feature_index__a_plane_s_geometry_leaves_out_points_without_a_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := transform_state_default()
	defer transform_state_destroy(&state)
	transform_state_set_size(&state, {512, 512})
	view := &state.view
	projector := tile_projector_make(view, unwrapped_tile_id_make(0, 0, 0))
	region := Query_Region {
		screen               = {{256.0, 256.0}, {math.nan_f64(), 256.0}},
		view                 = view,
		projector            = &projector,
		pixels_to_tile_units = 1.0,
	}
	plane := query_region_plane_geometry(&region, 0.0, {3.0, 0.0}, .Map)
	defer delete(plane)
	testing.expectf(t, slice.equal(plane[:], []mln_style.Geometry_Coordinate{{4093, 4096}}), "got %v", plane)
}

// Differential tests against the oracle

// Each `_match_rust` test asks about pseudo-random views, tiles, points and
// indexes and compares, per function, the hash of the bits of the answers with
// the one that the oracle printed for them.

// The generator of the questions that the oracle draws too.
Rng :: distinct u64

rng_next :: proc(r: ^Rng) -> u64 {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return u64(r^)
}

rng_below :: proc(r: ^Rng, n: u64) -> int {
	return int((rng_next(r) >> 20) % n)
}

rng_f64 :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	unit := f64(rng_next(r) >> 11) / f64(u64(1) << 53)
	return lo + unit * (hi - lo)
}

// FNV-1a of a function's answers.
Hash :: distinct u64

HASH_START :: Hash(0xcbf29ce484222325)

hash_u64 :: proc(h: ^Hash, value: u64) {
	for i in uint(0) ..< 8 {
		h^ = (h^ ~ Hash(value >> (8 * i) & 0xff)) * 0x100000001b3
	}
}

// Every NaN hashes alike.
hash_f64s :: proc(h: ^Hash, values: ..f64) {
	for value in values {
		hash_u64(h, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
	}
}

hash_coordinates :: proc(h: ^Hash, points: []mln_style.Geometry_Coordinate) {
	hash_u64(h, u64(len(points)))
	for p in points {
		hash_u64(h, u64(u16(p.x)))
		hash_u64(h, u64(u16(p.y)))
	}
}

// What the oracle's `regions` asks of each view, as it names them.
Region_Question :: enum {
	Screen, // query_screen_geometry
	Plane, // query_region_plane_geometry
	Point, // query_region_viewport_point
	Size, // query_region_pitch_scaled_size
	Shows, // query_region_shows
	Padding, // map_aligned_padding_scale
	Translate, // translate_query_geometry
}

// Asks about one random view. Takes ownership of `projection`.
ask_region :: proc(r: ^Rng, h: ^[Region_Question]Hash, projection: View_Projection) {
	width := u32(100 + rng_below(r, 1500))
	height := u32(100 + rng_below(r, 1200))
	size := mln_style.Size{width, height}
	camera := CAMERA_DEFAULT
	latitude := rng_f64(r, -80.0, 80.0)
	longitude := rng_f64(r, -180.0, 180.0)
	center, center_err := mln_style.lat_lng_make(latitude, longitude)
	assert(center_err == nil)
	camera.center = center
	camera.fov = 40.0
	camera.zoom = rng_f64(r, 0.0, 6.0)
	camera.pitch = rng_f64(r, 0.0, 85.0)
	camera.bearing = rng_f64(r, -180.0, 180.0)
	map_view := Map_View {
		camera = camera,
		extent = Logical_Extent{size = size, scale_factor = 1.0},
		viewport = VIEWPORT_DEFAULT,
		projection = projection,
	}
	defer map_view_destroy(&map_view)
	state, state_err := map_view_to_state(&map_view)
	assert(state_err == nil)
	defer transform_state_destroy(&state)
	view := &state.view

	geometry := make([dynamic]Screen_Coordinate, context.temp_allocator)
	points := rng_below(r, 6)
	for _ in 0 ..< points {
		x := rng_f64(r, -0.1, 1.1) * f64(size.width)
		y := rng_f64(r, -0.1, 1.1) * f64(size.height)
		append(&geometry, Screen_Coordinate{x, y})
	}
	screen := query_screen_geometry(view, geometry[:], rng_below(r, 4) == 0)
	hash_u64(&h[.Screen], u64(len(screen)))
	for p in screen {
		hash_f64s(&h[.Screen], p.x, p.y)
	}

	z := u8(rng_below(r, 4))
	x := u32(rng_below(r, 1 << z))
	y := u32(rng_below(r, 1 << z))
	wrap := i16(rng_below(r, 3)) - 1
	id := Unwrapped_Tile_ID{wrap, mln_style.canonical_tile_id_make(z, x, y)}
	tile_id := unwrapped_tile_id_overscale_to(id, z + u8(rng_below(r, 2)))
	hash_f64s(&h[.Padding], map_aligned_padding_scale(view, id))
	projector := tile_projector_make(view, id)
	region := Query_Region {
		screen               = screen,
		view                 = view,
		projector            = &projector,
		tile_id              = tile_id,
		pixels_to_tile_units = f32(rng_f64(r, 0.1, 16.0)),
	}
	elevation := 0.0 if rng_below(r, 2) == 0 else rng_f64(r, -500.0, 5000.0)
	translate: [2]f32
	if rng_below(r, 3) != 0 {
		translate.x = f32(rng_f64(r, -300.0, 300.0))
		translate.y = f32(rng_f64(r, -300.0, 300.0))
	}
	anchor: mln_style.Translate_Anchor_Type = .Map if rng_below(r, 2) == 0 else .Viewport
	plane := query_region_plane_geometry(&region, elevation, translate, anchor)
	defer delete(plane)
	hash_coordinates(&h[.Plane], plane[:])

	at_x := rng_f64(r, -1000.0, 9000.0)
	at_y := rng_f64(r, -1000.0, 9000.0)
	at := [2]f64{at_x, at_y}
	shown := query_region_viewport_point(&region, at, elevation)
	hash_f64s(&h[.Point], f64(shown.x), f64(shown.y))
	grid := mln_style.Geometry_Coordinate{support.saturating_cast(i16, at.x), support.saturating_cast(i16, at.y)}
	scale: mln_style.Circle_Pitch_Scale_Type = .Map if rng_below(r, 2) == 0 else .Viewport
	alignment: mln_style.Alignment_Type = .Map if rng_below(r, 2) == 0 else .Viewport
	scaled := query_region_pitch_scaled_size(&region, f32(at.x), grid, elevation, scale, alignment)
	hash_f64s(&h[.Size], f64(scaled))
	hash_f64s(&h[.Size], query_region_ground_height(&region, grid))
	hash_u64(&h[.Shows], u64(query_region_shows(&region, at, elevation)))

	query: [3]mln_style.Geometry_Coordinate
	for &p in query {
		p.x = support.saturating_cast(i16, rng_f64(r, -40000.0, 40000.0))
		p.y = support.saturating_cast(i16, rng_f64(r, -40000.0, 40000.0))
	}
	bearing := f32(rng_f64(r, -7.0, 7.0))
	moved, ok := translate_query_geometry(query[:], translate, anchor, bearing, region.pixels_to_tile_units)
	defer delete(moved)
	hash_u64(&h[.Translate], u64(ok))
	hash_coordinates(&h[.Translate], moved[:])
}

expect_regions :: proc(
	t: ^testing.T,
	expected: [Region_Question]Hash,
	seed: u64,
	make_projection: proc(r: ^Rng) -> View_Projection,
) {
	r := Rng(seed)
	h: [Region_Question]Hash
	for &hash in h {
		hash = HASH_START
	}
	for _ in 0 ..< 4_000 {
		defer free_all(context.temp_allocator)
		ask_region(&r, &h, make_projection(&r))
	}
	for hash, question in h {
		testing.expectf(
			t,
			testkit.golden_hash(hash, expected[question]),
			"%v: got %#16x, not %#16x",
			question,
			hash,
			expected[question],
		)
	}
}

@(test)
port__query__feature_index__tiles_that_hold_lines_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := Rng(0x4234_5678_9abc_def1)
	h := HASH_START
	for _ in 0 ..< 20_000 {
		defer free_all(context.temp_allocator)
		longitude := rng_f64(&r, -181.0, 181.0)
		latitude := rng_f64(&r, -86.0, 86.0)
		reach := support.exp2(rng_f64(&r, -14.0, 7.0))
		points := make([dynamic][2]f64, context.temp_allocator)
		count := rng_below(&r, 4)
		for _ in 0 ..< count {
			x := longitude + rng_f64(&r, -1.0, 1.0) * reach
			y := latitude + rng_f64(&r, -1.0, 1.0) * reach
			append(&points, [2]f64{x, y})
		}
		line: geo_types.Geometry(f64) = geo_types.line_string_from_iter(points[:])
		defer geo_types.geometry_destroy(&line)
		id := tile_holding(&line)
		hash_u64(&h, u64(id.z))
		hash_u64(&h, u64(id.x))
		hash_u64(&h, u64(id.y))
	}
	testing.expectf(t, h == 0xf40fca4c34fffc93, "got %#16x", h)
}

// The bytes of indexes with several buckets, source layers and edits.
@(test)
port__query__feature_index__indexes_cross_as_rust_writes_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	random_ring :: proc(r: ^Rng) -> mln_style.Geometry_Coordinates {
		ring := make(mln_style.Geometry_Coordinates)
		count := rng_below(r, 5)
		for _ in 0 ..< count {
			x := support.saturating_cast(i16, rng_f64(r, -3000.0, 11000.0))
			y := support.saturating_cast(i16, rng_f64(r, -3000.0, 11000.0))
			append(&ring, mln_style.Geometry_Coordinate{x, y})
		}
		return ring
	}
	r := Rng(0x5234_5678_9abc_def1)
	h := HASH_START
	leaders := [4]string{"water", "a", "roads", ""}
	layers := [3]string{"", "land", "street"}
	for _ in 0 ..< 500 {
		defer free_all(context.temp_allocator)
		builder := feature_index_builder_make(nil)
		for leader in leaders {
			ids := make([dynamic]string, context.temp_allocator)
			count := rng_below(&r, 4)
			for i in 0 ..< count {
				append(&ids, fmt.tprintf("%s%d", leader, i))
			}
			feature_index_builder_set_bucket_layer_ids(&builder, leader, ids[:])
		}
		count := rng_below(&r, 30)
		for index in 0 ..< count {
			rings := make([dynamic]mln_style.Geometry_Coordinates)
			ring_count := rng_below(&r, 4)
			for _ in 0 ..< ring_count {
				append(&rings, random_ring(&r))
			}
			layer_name := layers[rng_below(&r, 3)]
			leader := leaders[rng_below(&r, 4)]
			geometries := mln_style.Tile_Feature_Geometry_Collection {
				rings = rings,
			}
			defer mln_style.tile_feature_geometry_collection_destroy(&geometries)
			feature_index_builder_insert(&builder, &geometries, index * 7, layer_name, leader)
		}
		edited := rng_below(&r, 3)
		for _ in 0 ..< edited {
			leader := leaders[rng_below(&r, 4)]
			edits := make([dynamic]Transformed_Features_Edit)
			edit_count := rng_below(&r, 4)
			for _ in 0 ..< edit_count {
				index := u32(rng_below(&r, 40))
				edit: Feature_Edit = Feature_Edit_Dropped{}
				if rng_below(&r, 2) != 0 {
					rings := make([dynamic]mln_style.Geometry_Coordinates)
					append(&rings, random_ring(&r))
					edit = Feature_Edit_Geometry {
						feature_type = .Line_String,
						rings = mln_style.Tile_Feature_Geometry_Collection{rings = rings},
					}
				}
				append(&edits, Transformed_Features_Edit{index, edit})
			}
			transformed := support.arc_create(transformed_features_from_edits(edits), transformed_features_destroy)
			feature_index_builder_set_transformed_layer(&builder, leader, transformed)
		}
		index := feature_index_feature_index_builder_finish(builder)
		defer query_feature_index_destroy(&index)
		encoded := query_feature_index_encode_grid(&index)
		defer delete(encoded)
		hash_u64(&h, u64(len(encoded)))
		for b in encoded {
			hash_u64(&h, u64(b))
		}
		// The index that is read writes the same bytes.
		reader := mln_wire.Reader {
			bytes = encoded[:],
		}
		decoded, ok := wire_read(Query_Feature_Index, &reader)
		defer query_feature_index_destroy(&decoded)
		testing.expect(t, ok)
		again := query_feature_index_encode_grid(&decoded)
		defer delete(again)
		testing.expect(t, slice.equal(again[:], encoded[:]))
	}
	testing.expectf(t, h == 0xbf9b5fd779bb3560, "got %#16x", h)
}

@(test)
port__query__feature_index__regions_of_mercator_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Region_Question]Hash {
		.Screen    = 0x308d0fb46b7e889c,
		.Plane     = 0x2a29404798d13832,
		.Point     = 0x3a49de0be4ccccc4,
		.Size      = 0xd2a41c56d2f0571e,
		.Shows     = 0x31eb491025d44d25,
		.Padding   = 0x6de4f9824c7a7d25,
		.Translate = 0x1d94c85e35bbfe64,
	}
	expect_regions(
		t,
		expected,
		0x1234_5678_9abc_def1,
		proc(_: ^Rng) -> View_Projection {return view_projection_mercator()},
	)
}

@(test)
port__query__feature_index__regions_of_globe_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Region_Question]Hash {
		.Screen    = 0x6988991d15239a9d,
		.Plane     = 0x21561299a886293f,
		.Point     = 0x32b5847bb16a0a31,
		.Size      = 0xad40618230bae3e7,
		.Shows     = 0x9ea907771170d6a4,
		.Padding   = 0x32823dc2bf08b0be,
		.Translate = 0x5e035036ffbaa623,
	}
	expect_regions(
		t,
		expected,
		0x2234_5678_9abc_def1,
		proc(_: ^Rng) -> View_Projection {return view_projection_vertical_perspective()},
	)
}

@(test)
port__query__feature_index__regions_of_transition_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Region_Question]Hash {
		.Screen    = 0xeae611843ac70c82,
		.Plane     = 0x7c03fda3113ce1fd,
		.Point     = 0x72a26e883226306c,
		.Size      = 0x929b6a07e69a09d2,
		.Shows     = 0xa4a75171cb7d53a4,
		.Padding   = 0x8578ec837db2905b,
		.Translate = 0xae60cffbcd90c862,
	}
	expect_regions(t, expected, 0x3234_5678_9abc_def1, proc(r: ^Rng) -> View_Projection {
		projection, err := view_projection_between(
			mln_style.map_projection_vertical_perspective(),
			mln_style.map_projection_mercator(),
			rng_f64(r, 0.0, 1.0),
		)
		assert(err == nil)
		return projection
	})
}
