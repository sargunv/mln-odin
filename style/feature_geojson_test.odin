#+test
#+private file
package mln_style

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Fails the test unless `p` has `key` with the value `want`.
expect_property :: proc(t: ^testing.T, p: ^Property_Map, key: string, want: Feature_Value, loc := #caller_location) {
	want := want
	got, ok := sorted_map_index(p, key)
	testing.expectf(t, ok && feature_value_equal(got, &want), "%s: %v != %v", key, got, want, loc = loc)
}

// The destroy procs of a `Property_Map`'s keys and values.
destroy_string :: proc(s: ^string) {
	delete(s^)
}

destroy_feature_value :: proc(v: ^Feature_Value) {
	feature_value_destroy(v)
}

// The JSON of `feature`, written and read back.
feature_to_value :: proc(feature: ^geojson.Feature) -> (value: serde_json.Value, err: serde_json.Error) {
	b := strings.builder_make(context.temp_allocator)
	s := serde_json.Serializer {
		b = &b,
	}
	geojson.feature_to_json(&s, feature)
	return serde_json.from_str(strings.to_string(b))
}

@(test)
feature__geojson__tests__properties_keep_unsigned_signed_and_double_numbers_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	json := serde_json.json_object(
		{"type", "Feature"},
		{"geometry", nil},
		{
			"properties",
			serde_json.json_object(
				{"u", u64(10)},
				{"i", i64(-10)},
				{"d", f64(2.5)},
				{"s", "a"},
				{"b", true},
				{"n", nil},
				{"nested", serde_json.json_array(u64(5), serde_json.json_object({"k", "v"}))},
			),
		},
	)
	defer serde_json.value_destroy(&json)
	parsed, parse_err := geojson.feature_from_json(json)
	if !testing.expect(t, parse_err == nil) {
		return
	}
	feature, err := feature_try_from_feature(parsed)
	if !testing.expect(t, err == nil) {
		return
	}
	defer feature_destroy(&feature)
	testing.expect(t, feature.geometry == nil)
	p := &feature.properties
	expect_property(t, p, "u", u64(10))
	expect_property(t, p, "i", i64(-10))
	expect_property(t, p, "d", f64(2.5))
	expect_property(t, p, "s", "a")
	expect_property(t, p, "b", true)
	expect_property(t, p, "n", Feature_Value_Null{})
	object := sorted_map_from_slices(
		[]string{strings.clone("k")},
		[]Feature_Value{strings.clone("v")},
		destroy_string,
		destroy_feature_value,
	)
	nested := Feature_Value(slice.clone_to_dynamic([]Feature_Value{u64(5), feature_value_from_object(object)}))
	defer feature_value_destroy(&nested)
	expect_property(t, p, "nested", nested)
}

@(test)
feature__geojson__tests__ids_map_to_identifiers_and_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		id:         serde_json.Value,
		identifier: Identifier,
	}
	for c in ([]Case{{u64(1234), u64(1234)}, {i64(-5), i64(-5)}, {f64(1.5), f64(1.5)}, {"abcd", "abcd"}, {nil, Identifier_Null{}}}) {
		id, identifier := c.id, c.identifier
		json := serde_json.json_object(
			{"type", "Feature"},
			{"id", id},
			{
				"geometry",
				serde_json.json_object({"type", "Point"}, {"coordinates", serde_json.json_array(u64(1), u64(2))}),
			},
		)
		defer serde_json.value_destroy(&json)
		parsed, parse_err := geojson.feature_from_json(json)
		if !testing.expect(t, parse_err == nil) {
			return
		}
		feature, err := feature_try_from_feature(parsed)
		if !testing.expect(t, err == nil) {
			return
		}
		defer feature_destroy(&feature)
		testing.expectf(t, identifier_equal(&feature.id, &identifier), "%v != %v", feature.id, identifier)
		back_feature := feature_from_feature(&feature)
		defer geojson.feature_destroy(&back_feature)
		back, back_err := feature_to_value(&back_feature)
		if !testing.expect(t, back_err == nil) {
			return
		}
		defer serde_json.value_destroy(&back)
		null := Identifier(Identifier_Null{})
		back_id, has_id := serde_json.value_get(back, "id")
		if identifier_equal(&identifier, &null) {
			testing.expectf(t, !has_id, "%v", back_id)
		} else {
			testing.expectf(t, has_id && serde_json.value_equal(back_id, id), "%v != %v", back_id, id)
		}
		want_geometry := serde_json.json_object(
			{"type", "Point"},
			{"coordinates", serde_json.json_array(f64(1.0), f64(2.0))},
		)
		defer serde_json.value_destroy(&want_geometry)
		back_geometry := serde_json.value_index(back, "geometry")
		testing.expectf(
			t,
			serde_json.value_equal(back_geometry, want_geometry),
			"%v != %v",
			back_geometry,
			want_geometry,
		)
	}
}

@(test)
feature__geojson__tests__a_bare_geometry_is_one_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	parsed, parse_err := geojson.geo_json_from_str(`{"type": "LineString", "coordinates": [[0, 0], [1, 1]]}`)
	if !testing.expect(t, parse_err == nil) {
		return
	}
	fs, err := features(parsed)
	if !testing.expect(t, err == nil) {
		return
	}
	defer {
		for &f in fs {
			feature_destroy(&f)
		}
		delete(fs)
	}
	if !testing.expect_value(t, len(fs), 1) {
		return
	}
	g, has_geometry := fs[0].geometry.?
	_, is_line_string := g.(geo_types.Line_String(f64))
	testing.expect(t, has_geometry && is_line_string)
	testing.expect(t, sorted_map_is_empty(&fs[0].properties))
}

// The package reads `[1]` as a position, and its conversion would index
// its missing second number.
@(test)
feature__geojson__tests__a_short_position_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	for json in ([]string{`{"type": "LineString", "coordinates": [[1], [2, 3]]}`, `{"type": "Polygon", "coordinates": [[[0, 0], [1], [1, 1], [0, 0]]]}`}) {
		parsed, parse_err := geojson.geo_json_from_str(json)
		if !testing.expect(t, parse_err == nil) {
			return
		}
		fs, err := features(parsed)
		for &f in fs {
			feature_destroy(&f)
		}
		delete(fs)
		if !testing.expectf(t, err != nil, "%s: expected an error", json) {
			continue
		}
		b := strings.builder_make(context.temp_allocator)
		geojson.error_format(&b, err)
		_, ok := err.(geojson.Error_Position_Too_Short)
		testing.expectf(t, ok, "%s: %s", json, strings.to_string(b))
	}
}

// Copies own what they hold, equal their original and free all of it; the
// `Geo_JSON_Feature` view reads the feature and its geometry in a tile.
@(test)
port__feature__geojson__a_feature_copies_and_reads_as_a_tile_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	parsed, parse_err := geojson.geo_json_from_str(
		`{"type": "FeatureCollection", "bbox": [0, 0, 1, 1], "extra": [1], "features": [{"type": "Feature", "id": "a", "bbox": [0, 0, 1, 1], "extra": {"b": "c"}, "geometry": {"type": "Point", "coordinates": [0, 0]}, "properties": {"z": {"y": [null, -1, 0.5, "s", true]}, "a": "text", "n": null}}, {"type": "Feature", "geometry": null, "properties": null}]}`,
	)
	if !testing.expect(t, parse_err == nil) {
		return
	}
	fs, err := features(parsed)
	if !testing.expect(t, err == nil && len(fs) == 2) {
		return
	}
	defer {
		for &f in fs {
			feature_destroy(&f)
		}
		delete(fs)
	}
	clone_properties :: proc(m: ^Property_Map, allocator: runtime.Allocator) -> Property_Map {
		return sorted_map_clone(m, value_object_clone_key, value_object_clone_value, allocator)
	}
	equal_properties :: proc(a, b: ^Property_Map) -> bool {
		return sorted_map_equal(a, b, feature_value_equal)
	}
	for &f in fs {
		copied := feature_clone(&f, clone_properties)
		testing.expect(t, feature_equal(&f, &copied, equal_properties))
		feature_destroy(&copied)
		feature_destroy(&copied)
	}
	testing.expect(t, !feature_equal(&fs[0], &fs[1], equal_properties))

	view := geo_json_feature_with_canonical(&fs[0], {1, 0, 0})
	defer geo_json_feature_destroy(&view)
	f := &view.geometry_tile_feature
	testing.expect_value(t, geometry_tile_feature_feature_type(f), Feature_Type.Point)
	testing.expect_value(t, sorted_map_len(geometry_tile_feature_properties(f)), 3)
	id := geometry_tile_feature_id(f)
	defer identifier_destroy(&id)
	testing.expect(t, identifier_equal(&id, &fs[0].id))
	geometries, geometries_err := geometry_tile_feature_geometries(f)
	testing.expect(t, geometries_err == nil && len(geometries.rings) == 1)
	testing.expect_value(t, geometries.rings[0][0], {8192, 8192})
	testing.expect(t, geometry_tile_feature_whole_polygons(f) == nil)
	null, has_null := geometry_tile_feature_value_ref(f, "n")
	_, is_null := null.(Value_Ref_Null)
	testing.expect(t, has_null && is_null)
	_, has_missing := geometry_tile_feature_value(f, "missing")
	testing.expect(t, !has_missing)
	for key in ([]string{"z", "a", "n"}) {
		value, has_value := geometry_tile_feature_value(f, key)
		defer feature_value_destroy(&value)
		expect_property(t, &fs[0].properties, key, value)
		testing.expect(t, has_value)
	}

	bare := geo_json_feature_make(&fs[1])
	defer geo_json_feature_destroy(&bare)
	testing.expect_value(t, geometry_tile_feature_feature_type(&bare.geometry_tile_feature), Feature_Type.Unknown)
	none, none_err := geometry_tile_feature_geometries(&bare.geometry_tile_feature)
	testing.expect(t, none_err == nil && len(none.rings) == 0)
}

// A value read from the wire frees all it holds, also a cut-off one, and
// numbers of different kinds are unequal.
@(test)
port__feature__value__a_value_crosses_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	object := sorted_map_from_slices(
		[]string{strings.clone("k"), strings.clone("a")},
		[]Feature_Value{strings.clone("v"), f64(1)},
		destroy_string,
		destroy_feature_value,
	)
	value := Feature_Value(
		slice.clone_to_dynamic([]Feature_Value{u64(1), i64(1), f64(1), true, feature_value_from_object(object)}),
	)
	defer feature_value_destroy(&value)
	w := mln_wire.writer_make()
	defer mln_wire.writer_destroy(&w)
	feature_value_write(&value, &w)
	bytes_, err := mln_wire.writer_finish(w)
	w = {}
	defer delete(bytes_)
	testing.expect(t, err == nil)
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	read, ok := feature_value_read(Feature_Value, &r)
	testing.expect(t, ok && feature_value_equal(&value, &read))
	copied := feature_value_clone(&read)
	testing.expect(t, feature_value_equal(&copied, &read))
	feature_value_destroy(&read)
	feature_value_destroy(&copied)
	numbers := []Feature_Value{u64(1), i64(1), f64(1), true}
	for &a, i in numbers {
		for &b, j in numbers {
			testing.expect_value(t, feature_value_equal(&a, &b), i == j)
		}
	}
}

// `promoteId`'s value as an id.
@(test)
port__feature__item__an_id_is_promoted_from_a_property :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		value: Feature_Value,
		id:    Identifier,
	}
	for c in ([]Case{{"a", "a"}, {u64(3), u64(3)}, {i64(-3), i64(-3)}, {f64(0.5), f64(0.5)}, {true, u64(1)}, {false, u64(0)}, {Feature_Value_Null{}, Identifier_Null{}}, {[dynamic]Feature_Value{}, Identifier_Null{}}, {&Value_Object{}, Identifier_Null{}}}) {
		value, want := c.value, c.id
		id := identifier_promoted(&value)
		defer identifier_destroy(&id)
		testing.expectf(t, identifier_equal(&id, &want), "%v", c.value)
	}
	id := identifier_promoted(nil)
	testing.expect(t, id == Identifier(Identifier_Null{}))
}

// A failed conversion frees the features before and after the bad one.
@(test)
port__feature__geojson__a_failed_collection_frees_its_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	parsed, parse_err := geojson.geo_json_from_str(
		`{"type": "FeatureCollection", "features": [{"type": "Feature", "id": "a", "geometry": null, "properties": {"a": "b"}}, {"type": "Feature", "id": "b", "geometry": {"type": "MultiPoint", "coordinates": [[1]]}, "properties": {"a": "b"}}, {"type": "Feature", "id": "c", "geometry": {"type": "Point", "coordinates": [1, 2]}, "properties": {"a": "b"}}]}`,
	)
	if !testing.expect(t, parse_err == nil) {
		return
	}
	fs, err := features(parsed)
	testing.expect(t, fs == nil)
	count, is_too_short := err.(geojson.Error_Position_Too_Short)
	testing.expect(t, is_too_short && count == 1)
}

// A feature's properties and id come back as they were, a non-negative signed
// id as an unsigned one, and an id or a property that JSON can't hold as none
// or null.
@(test)
port__feature__geojson__a_feature_comes_back_from_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	document :: `{"type":"Feature","id":7,"geometry":null,"properties":{"a":[1,-2,2.5,"s",true,null,{"k":[]}],"b":{"c":"d"},"n":18446744073709551615}}`
	parsed, parse_err := geojson.geo_json_from_str(document)
	if !testing.expect(t, parse_err == nil) {
		return
	}
	list, err := features(parsed)
	defer {
		for &feature in list {
			feature_destroy(&feature)
		}
		delete(list)
	}
	if !testing.expect(t, err == nil && len(list) == 1) {
		return
	}
	feature := &list[0]
	want, _ := serde_json.from_str(document)
	defer serde_json.value_destroy(&want)
	expect_back :: proc(
		t: ^testing.T,
		feature: ^Feature(f64, Property_Map),
		want: serde_json.Value,
		loc := #caller_location,
	) {
		back_feature := feature_from_feature(feature)
		defer geojson.feature_destroy(&back_feature)
		back, back_err := feature_to_value(&back_feature)
		defer serde_json.value_destroy(&back)
		testing.expectf(t, back_err == nil && serde_json.value_equal(back, want), "%v != %v", back, want, loc = loc)
	}
	expect_back(t, feature, want)
	feature.id = i64(7)
	expect_back(t, feature, want)
	{
		line := make([dynamic][2]f64, 2)
		line[0], line[1] = {1, 2}, {3, 4}
		drawn := Feature(f64, struct {}) {
			geometry = geo_types.Geometry(f64)(geo_types.Line_String(f64){line}),
			id       = strings.clone("a"),
		}
		copied := feature_clone(&drawn)
		defer feature_destroy(&copied)
		line[1] = {5, 6}
		feature_destroy(&drawn)
		copied_line, is_line := copied.geometry.?.(geo_types.Line_String(f64))
		testing.expect(t, is_line && len(copied_line.coords) == 2 && copied_line.coords[1] == {3, 4})
		testing.expect(t, copied.id == Identifier("a"))
	}

	object, _ := &want.(serde_json.Object)
	dropped, _ := serde_json.object_shift_remove(object, "id")
	serde_json.value_destroy(&dropped)
	for id in ([]f64{math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}) {
		feature.id = id
		expect_back(t, feature, want)
	}
	old, replaced := sorted_map_insert(&feature.properties, strings.clone("n"), Feature_Value(math.nan_f64()))
	testing.expect(t, replaced)
	feature_value_destroy(&old)
	serde_json.value_member(serde_json.object_member(object, "properties"), "n")^ = nil
	expect_back(t, feature, want)
}

// Each feature of a collection converts, and one that doesn't frees those
// before it.
@(test)
port__feature__geojson__a_collection_converts_whole_or_not_at_all :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		last: string,
		ok:   bool,
	}
	for c in ([]Case{{`{"type":"MultiPolygon","coordinates":[[[[0,0],[1,0],[1,1],[0,0]]]]}`, true}, {`{"type":"MultiPolygon","coordinates":[[[[0,0],[1,0],[1],[0,0]]]]}`, false}, {`{"type":"MultiPoint","coordinates":[[0,0],[]]}`, false}, {`{"type":"LineString","coordinates":[[1]]}`, false}, {`{"type":"MultiLineString","coordinates":[[[0,0],[1]]]}`, false}, {`{"type":"GeometryCollection","geometries":[{"type":"Point","coordinates":[1,2]},{"type":"Polygon","coordinates":[[[1]]]}]}`, false}}) {
		text := strings.concatenate(
			{
				`{"type":"FeatureCollection","features":[{"type":"Feature","id":"a","geometry":{"type":"Point","coordinates":[1,2]},"properties":{"k":["v"]}},{"type":"Feature","bbox":[0,0,1,1],"geometry":`,
				c.last,
				`,"properties":null,"extra":{"m":"n"}}]}`,
			},
			context.temp_allocator,
		)
		parsed, parse_err := geojson.geo_json_from_str(text)
		if !testing.expectf(t, parse_err == nil, "%s", text) {
			continue
		}
		list, err := features(parsed)
		_, too_short := err.(geojson.Error_Position_Too_Short)
		testing.expectf(t, (err == nil) == c.ok && too_short == !c.ok, "%s: %v", text, err)
		testing.expectf(t, len(list) == (2 if c.ok else 0), "%s", text)
		if c.ok {
			first := Identifier("a")
			testing.expect(t, identifier_equal(&list[0].id, &first))
			polygons, is_polygons := list[1].geometry.?.(geo_types.Multi_Polygon(f64))
			testing.expect(t, is_polygons && len(polygons.polygons) == 1 && sorted_map_is_empty(&list[1].properties))
		}
		for &feature in list {
			feature_destroy(&feature)
		}
		delete(list)
	}
}
