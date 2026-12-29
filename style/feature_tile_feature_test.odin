#+test
#+private file
package mln_style

import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

Feature :: struct {
	geometry_tile_feature: Geometry_Tile_Feature,
}

@(rodata)
feature_vtable := Geometry_Tile_Feature_VTable {
	feature_type = feature_feature_type,
	value_ref    = feature_value_ref,
}

feature_feature_type :: proc(f: ^Geometry_Tile_Feature) -> Feature_Type {
	return .Point
}

feature_value_ref :: proc(f: ^Geometry_Tile_Feature, key: string) -> (value: Value_Ref, ok: bool) {
	return
}

@(test)
feature__tile_feature__tests__a_feature_has_no_properties_id_or_geometry_by_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature := Feature {
		geometry_tile_feature = {vtable = &feature_vtable},
	}
	testing.expect(t, sorted_map_is_empty(geometry_tile_feature_properties(&feature.geometry_tile_feature)))
	id := geometry_tile_feature_id(&feature.geometry_tile_feature)
	defer identifier_destroy(&id)
	null := Identifier(Identifier_Null{})
	testing.expect(t, identifier_equal(&id, &null))
	geometries, err := geometry_tile_feature_geometries(&feature.geometry_tile_feature)
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect(t, len(geometries.rings) == 0)
}

// Triangles are a slice of their owner, which clones keep and equality
// ignores.
@(test)
feature__tile_feature__tests__triangles_are_the_owner_s_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	rings := make([dynamic]Geometry_Coordinates)
	append(&rings, slice.clone_to_dynamic([][2]i16{{0, 0}, {1, 0}, {0, 1}}))
	c := Tile_Feature_Geometry_Collection {
		rings = rings,
	}
	defer tile_feature_geometry_collection_destroy(&c)
	testing.expect(t, slice.equal(tile_feature_geometry_collection_triangles(&c), []u32{}))
	owner := support.shared_slice_create([]u32{9, 9, 0, 1, 2, 9})
	tile_feature_geometry_collection_set_triangles(&c, owner, support.Range(int){2, 5})
	testing.expect(t, slice.equal(tile_feature_geometry_collection_triangles(&c), []u32{0, 1, 2}))
	clone := tile_feature_geometry_collection_clone(&c)
	testing.expect(t, slice.equal(tile_feature_geometry_collection_triangles(&clone), []u32{0, 1, 2}))
	tile_feature_geometry_collection_destroy(&clone)
	// `c.to_vec()`: a copy of the rings alone.
	copied := make([dynamic]Geometry_Coordinates, 0, len(c.rings))
	for ring in c.rings {
		append(&copied, slice.clone_to_dynamic(ring[:]))
	}
	rings_only := Tile_Feature_Geometry_Collection {
		rings = copied,
	}
	defer tile_feature_geometry_collection_destroy(&rings_only)
	testing.expect(t, tile_feature_geometry_collection_equal(&c, &rings_only))
}

// A collection releases the owner it is given once: when the range is out of
// bounds, when another owner replaces it, and when it is destroyed.
@(test)
port__feature__tile_feature__the_triangles_owner_is_released_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	owner := support.shared_slice_create([]u32{0, 1, 2, 3})
	defer support.arc_release(owner)
	c := tile_feature_geometry_collection_make()
	defer tile_feature_geometry_collection_destroy(&c)
	tile_feature_geometry_collection_set_triangles(&c, support.arc_clone(owner), support.Range(int){1, 4})
	testing.expect_value(t, support.arc_strong_count(owner), 2)
	// The same owner again: the new reference replaces the old one.
	tile_feature_geometry_collection_set_triangles(&c, support.arc_clone(owner), support.Range(int){0, 3})
	testing.expect_value(t, support.arc_strong_count(owner), 2)
	clone := tile_feature_geometry_collection_clone(&c)
	testing.expect_value(t, support.arc_strong_count(owner), 3)
	tile_feature_geometry_collection_destroy(&clone)
	tile_feature_geometry_collection_destroy(&clone)
	testing.expect_value(t, support.arc_strong_count(owner), 2)
	for range in ([]support.Range(int){{2, 5}, {3, 2}, {-1, 2}}) {
		tile_feature_geometry_collection_set_triangles(&c, support.arc_clone(owner), range)
		testing.expect_value(t, support.arc_strong_count(owner), 1)
		testing.expect(t, len(tile_feature_geometry_collection_triangles(&c)) == 0)
	}
}

// Copies and views of a value are equal to it. Numbers of different kinds
// differ, and so do arrays and objects that differ in an item.
@(test)
port__feature__value__each_value_equals_only_itself :: proc(t: ^testing.T) {
	testkit.begin(t)
	object :: proc(key: string, value: Feature_Value) -> Feature_Value {
		object := value_object_make()
		sorted_map_insert(&object, strings.clone(key), value)
		return feature_value_from_object(object)
	}
	array :: proc(items: ..Feature_Value) -> Feature_Value {
		return slice.clone_to_dynamic(items)
	}
	values := [?]Feature_Value {
		Feature_Value_Null{},
		true,
		false,
		u64(1),
		u64(2),
		i64(1),
		f64(1),
		f64(2),
		strings.clone(""),
		strings.clone("a"),
		array(),
		array(u64(1), u64(2)),
		array(u64(1), u64(3)),
		array(u64(1)),
		feature_value_from_object(value_object_make()),
		object("a", u64(1)),
		object("a", u64(2)),
		object("b", u64(1)),
		object("b", object("a", array(strings.clone("x")))),
	}
	defer for &value in values {
		feature_value_destroy(&value)
	}
	for &a, i in values {
		copied := feature_value_clone(&a)
		defer feature_value_destroy(&copied)
		owned := feature_value_from_value_ref(value_ref_from_value(&a))
		defer feature_value_destroy(&owned)
		for &b, j in values {
			testing.expectf(t, feature_value_equal(&a, &b) == (i == j), "%d, %d", i, j)
			testing.expectf(t, feature_value_equal(&copied, &b) == (i == j), "the clone of %d, %d", i, j)
			testing.expectf(t, feature_value_equal(&owned, &b) == (i == j), "the owned view of %d, %d", i, j)
		}
	}
	text := feature_value_from_string("a")
	defer feature_value_destroy(&text)
	testing.expect(t, feature_value_equal(&text, &values[9]))
}

// The id that `promoteId` takes from each kind of value, and ids' equality and
// clones.
@(test)
port__feature__item__a_promoted_id_is_a_number_or_a_string :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids := [?]Identifier{Identifier_Null{}, u64(1), u64(0), i64(-1), i64(1), f64(1), f64(1.5), "", "a"}
	Case :: struct {
		value: Feature_Value,
		id:    int,
	}
	cases := [?]Case {
		{Feature_Value_Null{}, 0},
		{true, 1},
		{false, 2},
		{u64(1), 1},
		{i64(-1), 3},
		{f64(1.5), 6},
		{"a", 8},
		{[dynamic]Feature_Value{}, 0},
		{&Value_Object{}, 0},
	}
	for &c, i in cases {
		id := identifier_promoted(&c.value)
		defer identifier_destroy(&id)
		copied := identifier_clone(&id)
		defer identifier_destroy(&copied)
		for &other, j in ids {
			testing.expectf(t, identifier_equal(&id, &other) == (j == c.id), "case %d, id %d", i, j)
			testing.expectf(t, identifier_equal(&copied, &other) == (j == c.id), "the clone of case %d, id %d", i, j)
		}
	}
	none := identifier_promoted(nil)
	testing.expect(t, identifier_equal(&none, &ids[0]))
}

// Features that share their properties are equal by what the properties hold,
// and the last of them frees them.
@(test)
port__feature__item__features_share_a_property_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared :: proc(value: Maybe(string)) -> ^Shared_Property_Map {
		properties := value_object_make()
		if text, ok := value.?; ok {
			sorted_map_insert(&properties, strings.clone("k"), feature_value_from_string(text))
		}
		return shared_property_map_create(properties)
	}
	maps := [?]^Shared_Property_Map{shared("a"), shared("a"), shared("b"), shared(nil), nil}
	defer for &m in maps {
		shared_property_map_release(&m)
		testing.expect(t, m == nil)
	}
	for &a, i in maps {
		copied := shared_property_map_retain(&a, context.allocator)
		defer shared_property_map_release(&copied)
		testing.expect(t, copied == a)
		for &b, j in maps {
			same := i == j || (i < 2 && j < 2) || (i > 2 && j > 2)
			testing.expectf(t, shared_property_map_equal(&copied, &b) == same, "%d, %d", i, j)
		}
	}
}

@(test)
port__feature__tile_feature__collections_are_equal_by_their_rings :: proc(t: ^testing.T) {
	testkit.begin(t)
	none := to_geometry_collection(nil)
	defer tile_feature_geometry_collection_destroy(&none)
	testing.expect(t, len(none.rings) == 0)
	collection :: proc(rings: ..[][2]i16) -> Tile_Feature_Geometry_Collection {
		list := make([dynamic]Geometry_Coordinates, 0, len(rings))
		for ring in rings {
			append(&list, slice.clone_to_dynamic(ring))
		}
		return Tile_Feature_Geometry_Collection{rings = list}
	}
	collections := [?]Tile_Feature_Geometry_Collection {
		collection(),
		collection({}),
		collection({{1, 2}}),
		collection({{1, 3}}),
		collection({{1, 2}, {3, 4}}),
		collection({{1, 2}}, {{3, 4}}),
	}
	defer for &c in collections {
		tile_feature_geometry_collection_destroy(&c)
	}
	for &a, i in collections {
		copied := tile_feature_geometry_collection_clone(&a)
		defer tile_feature_geometry_collection_destroy(&copied)
		for &b, j in collections {
			testing.expectf(t, tile_feature_geometry_collection_equal(&copied, &b) == (i == j), "%d, %d", i, j)
		}
	}
}
