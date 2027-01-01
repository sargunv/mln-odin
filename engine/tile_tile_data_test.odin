#+test
#+private file
package mln_engine

@(require) import "base:runtime" // feature: !mvt or !mlt
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

// A fixture's bytes: a strong reference, nil after a failed read.
fixture :: proc(t: ^testing.T, name: string) -> ^mln_wire.Shared_Bytes {
	data, ok := testkit.read_crate_file(
		t,
		"crates/core/engine",
		fmt.tprintf("testdata/test/fixtures/map/issue12432/%s", name),
	)
	defer delete(data)
	if !ok {
		return nil
	}
	return mln_wire.shared_bytes_create(slice.clone_to_dynamic(data))
}

bool_property :: proc(key: string, value: bool) -> mln_style.Property_Map {
	properties := mln_style.sorted_map_make(string, mln_style.Feature_Value, proc(key: ^string) {
		delete(key^)
	}, proc(value: ^mln_style.Feature_Value) {
		mln_style.feature_value_destroy(value)
	})
	mln_style.sorted_map_insert(&properties, strings.clone(key), mln_style.Feature_Value(value))
	return properties
}

// The features of `features` and of the first two of `parts`.
two_features :: proc() -> [2]Geo_Json_Feature {
	point := Geo_Json_Feature {
		geometry   = geo_types.Geometry(i16)(geo_types.point_make(i16(1), 2)),
		properties = mln_style.shared_property_map_create(bool_property("k", true)),
		id         = u64(7),
		destroy_p  = mln_style.shared_property_map_release,
	}
	return {point, geo_json_feature_default()}
}

// One strong reference.
features :: proc() -> ^Shared_Geo_Json_Features {
	two := two_features()
	return shared_geo_json_features_create(slice.clone_to_dynamic(two[:]))
}

expect_geometry :: proc(
	t: ^testing.T,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	want: [][][2]i16,
	loc := #caller_location,
) {
	if !testing.expect(t, geometry != nil, loc = loc) {
		return
	}
	equal := len(geometry.rings) == len(want)
	for i in 0 ..< min(len(geometry.rings), len(want)) {
		equal = equal && slice.equal(geometry.rings[i][:], want[i])
	}
	testing.expectf(t, equal, "%v != %v", geometry.rings, want, loc = loc)
}

// Not ok after a failed check.
expect_layer :: proc(
	t: ^testing.T,
	data: ^Tile_Tile_Data,
	name: string,
	loc := #caller_location,
) -> (
	layer: Tile_Layer,
	ok: bool,
) {
	err: Tile_Error
	layer, ok, err = tile_tile_data_layer(data, name)
	return layer, testing.expect(t, err == nil && ok, name, loc = loc)
}

@(test)
tile__tile_data__tests__features_are_one_layer_under_every_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := Tile_Tile_Data(features())
	defer tile_tile_data_destroy(&data)
	has, has_err := tile_tile_data_has_layer(&data, "any")
	testing.expect(t, has_err == nil && has)
	layer, ok := expect_layer(t, &data, "any")
	defer tile_layer_destroy(&layer)
	if !ok {
		return
	}
	testing.expect_value(t, tile_layer_name(&layer), "")
	testing.expect_value(t, tile_layer_len(&layer), 2)
	past, past_err := tile_layer_feature(&layer, 2)
	defer tile_data_feature_destroy(&past)
	_, out_of_range := past_err.(mln_style.Out_Of_Range)
	testing.expect(t, out_of_range)
	groups, grouped := tile_layer_group_features(&layer, {"k"})
	defer feature_groups_destroy(&groups)
	testing.expect(t, !grouped)

	point, point_err := tile_layer_feature(&layer, 0)
	defer tile_data_feature_destroy(&point)
	if !testing.expect(t, point_err == nil) {
		return
	}
	view := &point.geometry_tile_feature
	testing.expect_value(t, mln_style.geometry_tile_feature_feature_type(view), mln_style.Feature_Type.Point)
	id := mln_style.geometry_tile_feature_id(view)
	defer mln_style.identifier_destroy(&id)
	seven := mln_style.Identifier(u64(7))
	testing.expect(t, mln_style.identifier_equal(&id, &seven))
	value, has_value := mln_style.geometry_tile_feature_value(view, "k")
	defer mln_style.feature_value_destroy(&value)
	is_true := mln_style.Feature_Value(true)
	testing.expect(t, has_value && mln_style.feature_value_equal(&value, &is_true))
	// The feature's own map.
	properties := mln_style.geometry_tile_feature_properties(view)
	shared := data.(^Shared_Geo_Json_Features) or_else nil
	if !testing.expect(t, shared != nil) {
		return
	}
	testing.expect(t, properties == &shared.geo_json_features[0].properties.property_map)
	testing.expect_value(t, mln_style.sorted_map_len(properties), 1)
	geometry, geometry_err := tile_data_feature_geometry(&point)
	testing.expect(t, geometry_err == nil)
	expect_geometry(t, geometry, {{{1, 2}}})
	// A feature without geometry has none.
	empty, empty_err := tile_layer_feature(&layer, 1)
	defer tile_data_feature_destroy(&empty)
	if !testing.expect(t, empty_err == nil) {
		return
	}
	empty_geometry, empty_geometry_err := tile_data_feature_geometry(&empty)
	testing.expect(t, empty_geometry_err == nil)
	expect_geometry(t, empty_geometry, {})
	none, has_none := mln_style.geometry_tile_feature_value(&empty.geometry_tile_feature, "k")
	defer mln_style.feature_value_destroy(&none)
	testing.expect(t, !has_none)
}

triangle :: proc(size: i16) -> geo_types.Polygon(i16) {
	return geo_types.polygon_make(geo_types.line_string_from_iter([][2]i16{{0, 0}, {size, 0}, {0, size}, {0, 0}}), nil)
}

// A point, and two triangles of one feature, the second of them the
// tile's part of a larger one that the tile holds too.
parts :: proc() -> Feature_Parts {
	triangles := geo_json_feature_default()
	triangles.geometry = geo_types.Geometry(i16)(
	geo_types.Multi_Polygon(i16){slice.clone_to_dynamic([]geo_types.Polygon(i16){triangle(100), triangle(8400)})},
	)
	two := features()
	defer support.arc_release(two)
	all := make([dynamic]Geo_Json_Feature, 0, len(two.geo_json_features) + 1)
	for &feature in two.geo_json_features {
		append(&all, geo_json_feature_clone(&feature))
	}
	append(&all, triangles)
	whole := Whole_Polygon {
		feature = 2,
		part    = 1,
		polygon = triangle(9000),
	}
	heights := make([dynamic]mln_style.Heights)
	for meters in ([?][]f32{{3.0}, {}, {1.0, 2.0, 3.0, 1.0, 4.0, 5.0, 6.0, 4.0}}) {
		append(&heights, mln_style.Heights{mode = .Ground, meters = slice.clone_to_dynamic(meters)})
	}
	return {
		features = shared_geo_json_features_create(all),
		whole_polygons = slice.clone_to_dynamic([]Whole_Polygon{whole}),
		heights = heights,
	}
}

@(test)
tile__tile_data__tests__a_feature_has_whole_the_polygons_that_its_tile_holds_so :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		data := Tile_Tile_Data(support.arc_create(parts(), feature_parts_destroy))
		defer tile_tile_data_destroy(&data)
		layer, ok := expect_layer(t, &data, "any")
		defer tile_layer_destroy(&layer)
		if !ok {
			return
		}
		testing.expect_value(t, tile_layer_len(&layer), 3)
		point, point_err := tile_layer_feature(&layer, 0)
		defer tile_data_feature_destroy(&point)
		testing.expect(t, point_err == nil)
		testing.expect(t, mln_style.geometry_tile_feature_whole_polygons(&point.geometry_tile_feature) == nil)
		triangles, triangles_err := tile_layer_feature(&layer, 2)
		defer tile_data_feature_destroy(&triangles)
		if !testing.expect(t, triangles_err == nil) {
			return
		}
		ring :: proc(size: i16) -> [4][2]i16 {
			return {{0, 0}, {size, 0}, {0, size}, {0, 0}}
		}
		small, cut_, whole := ring(100), ring(8400), ring(9000)
		geometry, geometry_err := tile_data_feature_geometry(&triangles)
		testing.expect(t, geometry_err == nil)
		expect_geometry(t, geometry, {small[:], cut_[:]})
		if testing.expect(t, geometry.heights != nil) {
			meters := [?]f32{1.0, 2.0, 3.0, 1.0, 4.0, 5.0, 6.0, 4.0}
			testing.expect(t, slice.equal(geometry.heights.meters[:], meters[:]))
		}
		expect_geometry(
			t,
			mln_style.geometry_tile_feature_whole_polygons(&triangles.geometry_tile_feature),
			{small[:], whole[:]},
		)
	}

	// Features alone are as their source gave them.
	data := Tile_Tile_Data(features())
	defer tile_tile_data_destroy(&data)
	layer, ok := expect_layer(t, &data, "any")
	defer tile_layer_destroy(&layer)
	if !ok {
		return
	}
	feature, err := tile_layer_feature(&layer, 1)
	defer tile_data_feature_destroy(&feature)
	testing.expect(t, err == nil)
	testing.expect(t, mln_style.geometry_tile_feature_whole_polygons(&feature.geometry_tile_feature) == nil)
}

// What `data` reads as once it was written. Free the result with
// `tile_tile_data_destroy`.
round_trip :: proc(t: ^testing.T, data: ^Tile_Tile_Data, loc := #caller_location) -> Tile_Tile_Data {
	w := mln_wire.writer_make()
	tile_tile_data_write(data, &w)
	bytes_, err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	read, ok := tile_tile_data_read(Tile_Tile_Data, &r)
	testing.expectf(t, ok && len(r.bytes) == 0, "%v", mln_wire.reader_error(&r), loc = loc)
	return read
}

expect_same_bytes :: proc(t: ^testing.T, a, b: ^mln_wire.Shared_Bytes, loc := #caller_location) {
	testing.expect(t, slice.equal(a.bytes[:], b.bytes[:]), loc = loc)
}

expect_same_promote_id :: proc(t: ^testing.T, a, b: ^mln_style.Shared_Promote_Id, loc := #caller_location) {
	if !testing.expect(t, a != nil && b != nil, loc = loc) {
		return
	}
	testing.expect(t, mln_style.promote_id_equal(&a.promote_id, &b.promote_id), loc = loc)
}

// Takes ownership of `promote_id`.
shared_promote_id :: proc(promote_id: mln_style.Promote_Id) -> ^mln_style.Shared_Promote_Id {
	return support.arc_create(
		mln_style.Shared_Promote_Id{promote_id = promote_id},
		proc(self: ^mln_style.Shared_Promote_Id) {
			mln_style.promote_id_destroy(&self.promote_id, self.allocator)
		},
	)
}

// Outside a codec with tables, data is written as what it is made from.
@(test)
tile__tile_data__tests__data_crosses_as_what_it_is_made_from :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The MLT decoder keeps a codec per thread.
	defer support.run_thread_destructors()
	promote_id := shared_promote_id(mln_style.Promote_Id(strings.clone("disputed")))
	defer support.arc_release(promote_id)

	when FEATURE_MVT {
		mvt := fixture(t, "0-0-0.mvt")
		defer support.arc_release(mvt)
		if mvt == nil {
			return
		}

		{
			data := Tile_Tile_Data(mvt_tile_create(support.arc_clone(mvt)))
			defer tile_tile_data_destroy(&data)
			read := round_trip(t, &data)
			defer tile_tile_data_destroy(&read)
			tile, is_mvt := read.(^Mvt_Tile)
			if !testing.expect(t, is_mvt, "not MVT") {
				return
			}
			expect_same_bytes(t, tile.bytes, mvt)
		}

		{
			promoted := Tile_Tile_Data(mvt_tile_with_promote_id(support.arc_clone(mvt), support.arc_clone(promote_id)))
			defer tile_tile_data_destroy(&promoted)
			read := round_trip(t, &promoted)
			defer tile_tile_data_destroy(&read)
			tile, is_mvt := read.(^Mvt_Tile)
			if !testing.expect(t, is_mvt, "not MVT") {
				return
			}
			expect_same_promote_id(t, tile.promote_id, promote_id)
		}
	}

	when FEATURE_MLT {
		mlt := fixture(t, "0-0-0-fastpfor.mlt")
		defer support.arc_release(mlt)
		if mlt == nil {
			return
		}

		{
			data := Tile_Tile_Data(mlt_tile_create(support.arc_clone(mlt)))
			defer tile_tile_data_destroy(&data)
			read := round_trip(t, &data)
			defer tile_tile_data_destroy(&read)
			tile, is_mlt := read.(^Mlt_Tile)
			if !testing.expect(t, is_mlt, "not MLT") {
				return
			}
			expect_same_bytes(t, tile.bytes, mlt)
			_, has_admin := mlt_tile_layer(tile, "admin")
			testing.expect(t, has_admin)
		}

		{
			promoted := Tile_Tile_Data(mlt_tile_with_promote_id(support.arc_clone(mlt), support.arc_clone(promote_id)))
			defer tile_tile_data_destroy(&promoted)
			read := round_trip(t, &promoted)
			defer tile_tile_data_destroy(&read)
			tile, is_mlt := read.(^Mlt_Tile)
			if !testing.expect(t, is_mlt, "not MLT") {
				return
			}
			expect_same_promote_id(t, tile.promote_id, promote_id)
		}
	}

	{
		data := Tile_Tile_Data(features())
		defer tile_tile_data_destroy(&data)
		read := round_trip(t, &data)
		defer tile_tile_data_destroy(&read)
		read_features, is_features := read.(^Shared_Geo_Json_Features)
		if !testing.expect(t, is_features, "not features") {
			return
		}
		want := features()
		defer support.arc_release(want)
		testing.expect(t, shared_geo_json_features_equal(read_features, want))
	}

	{
		want := support.arc_create(parts(), feature_parts_destroy)
		defer support.arc_release(want)
		data := Tile_Tile_Data(support.arc_clone(want))
		defer tile_tile_data_destroy(&data)
		read := round_trip(t, &data)
		defer tile_tile_data_destroy(&read)
		read_parts, is_parts := read.(^Feature_Parts)
		if !testing.expect(t, is_parts, "not parts") {
			return
		}
		testing.expect(t, feature_parts_equal(read_parts, want))
	}
}

promoted_by_layer :: proc(layer, property: string) -> ^mln_style.Shared_Promote_Id {
	by_layer := mln_style.sorted_map_make(string, string, proc(key: ^string) {
		delete(key^)
	}, proc(value: ^string) {
		delete(value^)
	})
	mln_style.sorted_map_insert(&by_layer, strings.clone(layer), strings.clone(property))
	return shared_promote_id(mln_style.Promote_Id_By_Layer(by_layer))
}

// A promoted property's value is the feature's id, in the layers that
// `promoteId` names; the features of the others keep their ids.
@(test)
tile__tile_data__tests__features_take_their_promoted_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The MLT decoder keeps a codec per thread.
	defer support.run_thread_destructors()
	// The id of the first feature of `layer`, in temp memory.
	first_id :: proc(
		t: ^testing.T,
		data: ^Tile_Tile_Data,
		name: string,
		loc := #caller_location,
	) -> mln_style.Identifier {
		layer, ok := expect_layer(t, data, name, loc)
		defer tile_layer_destroy(&layer)
		if !ok {
			return mln_style.Identifier_Null{}
		}
		feature, err := tile_layer_feature(&layer, 0)
		defer tile_data_feature_destroy(&feature)
		if !testing.expect(t, err == nil, loc = loc) {
			return mln_style.Identifier_Null{}
		}
		return mln_style.geometry_tile_feature_id(&feature.geometry_tile_feature, context.temp_allocator)
	}
	promote_id := promoted_by_layer("admin", "admin_level")
	defer support.arc_release(promote_id)
	Case :: struct {
		data:  Tile_Tile_Data,
		plain: Tile_Tile_Data,
	}
	cases := make([dynamic]Case)
	defer delete(cases)
	defer for &c in cases {
		tile_tile_data_destroy(&c.data)
		tile_tile_data_destroy(&c.plain)
	}
	when FEATURE_MLT {
		mlt := fixture(t, "0-0-0-fastpfor.mlt")
		defer support.arc_release(mlt)
		if mlt == nil {
			return
		}
		append(
			&cases,
			Case {
				data = mlt_tile_with_promote_id(support.arc_clone(mlt), support.arc_clone(promote_id)),
				plain = mlt_tile_create(support.arc_clone(mlt)),
			},
		)
	}
	when FEATURE_MVT {
		mvt := fixture(t, "0-0-0.mvt")
		defer support.arc_release(mvt)
		if mvt == nil {
			return
		}
		append(
			&cases,
			Case {
				data = mvt_tile_with_promote_id(support.arc_clone(mvt), support.arc_clone(promote_id)),
				plain = mvt_tile_create(support.arc_clone(mvt)),
			},
		)
	}
	for &c in cases {
		admin, ok := expect_layer(t, &c.data, "admin")
		defer tile_layer_destroy(&admin)
		if !ok {
			return
		}
		feature, err := tile_layer_feature(&admin, 0)
		defer tile_data_feature_destroy(&feature)
		if !testing.expect(t, err == nil) {
			return
		}
		level, has_level := mln_style.geometry_tile_feature_value(
			&feature.geometry_tile_feature,
			"admin_level",
			context.temp_allocator,
		)
		if !testing.expect(t, has_level, "an admin level") {
			return
		}
		promoted := mln_style.identifier_promoted(&level, context.temp_allocator)
		admin_id := first_id(t, &c.data, "admin")
		testing.expect(t, mln_style.identifier_equal(&admin_id, &promoted))
		plain_admin_id := first_id(t, &c.plain, "admin")
		testing.expect(t, !mln_style.identifier_equal(&admin_id, &plain_admin_id))
		water_id, plain_water_id := first_id(t, &c.data, "water"), first_id(t, &c.plain, "water")
		testing.expect(t, mln_style.identifier_equal(&water_id, &plain_water_id))
	}
}

// What a message cut short frees, layers under edits, and grouping by extracted
// key codes.

// A polygon with an id, and a line with a property: one of each thing that a
// feature owns.
owning_features :: proc() -> ^Shared_Geo_Json_Features {
	building := geo_json_feature_default()
	building.geometry = geo_types.Geometry(i16)(
		geo_types.polygon_make(
			geo_types.line_string_from_iter([][2]i16{{0, 0}, {4096, 0}, {4096, 4096}, {0, 4096}, {0, 0}}),
			nil,
		),
	)
	building.id = strings.clone("building")
	road := geo_json_feature_default()
	road.geometry = geo_types.Geometry(i16)(geo_types.line_string_from_iter([][2]i16{{0, 10}, {8000, 10}}))
	mln_style.sorted_map_insert(
		&road.properties.property_map,
		strings.clone("kind"),
		mln_style.feature_value_from_string("main"),
	)
	return shared_geo_json_features_create(slice.clone_to_dynamic([]Geo_Json_Feature{building, road}))
}

// Tile data cut from features and their whole polygon.
cut_data :: proc() -> Tile_Tile_Data {
	shared := owning_features()
	whole := Whole_Polygon {
		feature = 0,
		part    = 0,
	}
	if geometry, has_geometry := &shared.geo_json_features[0].geometry.?; has_geometry {
		if polygon, ok := &geometry.(geo_types.Polygon(i16)); ok {
			whole.polygon = geo_types.polygon_clone(polygon)
		}
	}
	parts := Feature_Parts {
		features       = shared,
		whole_polygons = slice.clone_to_dynamic([]Whole_Polygon{whole}),
	}
	ancestor := support.arc_create(ancestor_make(support.arc_create(parts, feature_parts_destroy)), ancestor_destroy)
	return support.arc_create(cut_data_make(ancestor, Cut{dz = 1, x = 1, y = 0}), cut_data_destroy)
}

written :: proc(data: ^Tile_Tile_Data) -> []u8 {
	w := mln_wire.writer_make()
	tile_tile_data_write(data, &w)
	bytes_, _ := mln_wire.writer_finish(w)
	return bytes_[:]
}

// The source distances of clipped lines cross beside their features, which give
// them; the features after the last of them have none, and more of them than
// features read as an error.
@(test)
port__tile__tile_data__features_have_the_line_distances_of_their_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	distances := mln_style.Line_Distances {
		start  = 65530.25,
		end    = 70000.5,
		offset = -1.75,
	}
	{
		clipped := parts()
		clipped.line_distances = slice.clone_to_dynamic([]Maybe(mln_style.Line_Distances){nil, distances})
		data := Tile_Tile_Data(support.arc_create(clipped, feature_parts_destroy))
		defer tile_tile_data_destroy(&data)
		read := round_trip(t, &data)
		defer tile_tile_data_destroy(&read)
		read_parts, is_parts := read.(^Feature_Parts)
		if !testing.expect(t, is_parts, "not parts") {
			return
		}
		testing.expect(t, feature_parts_equal(read_parts, data.(^Feature_Parts)))
		layer, ok := expect_layer(t, &read, "any")
		defer tile_layer_destroy(&layer)
		if !ok {
			return
		}
		for want, i in ([]Maybe(mln_style.Line_Distances){nil, distances, nil}) {
			feature, err := tile_layer_feature(&layer, i)
			defer tile_data_feature_destroy(&feature)
			testing.expect(t, err == nil)
			testing.expect_value(
				t,
				mln_style.geometry_tile_feature_line_distances(&feature.geometry_tile_feature),
				want,
			)
		}
	}

	too_many := parts()
	too_many.line_distances = slice.clone_to_dynamic(
		[]Maybe(mln_style.Line_Distances){distances, distances, distances, distances},
	)
	data := Tile_Tile_Data(support.arc_create(too_many, feature_parts_destroy))
	defer tile_tile_data_destroy(&data)
	bytes_ := written(&data)
	defer delete(bytes_, context.allocator)
	r := mln_wire.Reader {
		bytes = bytes_,
	}
	_, ok := tile_tile_data_read(Tile_Tile_Data, &r)
	testing.expect(t, !ok)
}

// Cut data crosses as its ancestor and its place; a message cut short, or one
// with a place outside the ancestor, reads as an error that frees what was
// read.
@(test)
port__tile__tile_data__a_message_cut_short_drops_what_it_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := cut_data()
	defer tile_tile_data_destroy(&data)
	bytes_ := written(&data)
	defer delete(bytes_, context.allocator)
	{
		r := mln_wire.Reader {
			bytes = bytes_,
		}
		read, ok := tile_tile_data_read(Tile_Tile_Data, &r)
		defer tile_tile_data_destroy(&read)
		testing.expect(t, ok && len(r.bytes) == 0)
		again := written(&read)
		defer delete(again, context.allocator)
		testing.expect(t, slice.equal(bytes_, again))
		cut_, is_cut := read.(^Cut_Data)
		testing.expect(t, is_cut && cut_.cut == Cut{dz = 1, x = 1, y = 0})
	}
	for length in 0 ..< len(bytes_) {
		r := mln_wire.Reader {
			bytes = bytes_[:length],
		}
		_, ok := tile_tile_data_read(Tile_Tile_Data, &r)
		testing.expectf(t, !ok, "%d bytes", length)
	}
	// `dz`, `x` and `y` are the last three bytes.
	places := [4][3]u8{{0, 0, 0}, {33, 0, 0}, {1, 2, 0}, {1, 0, 2}}
	for place in places {
		place := place
		copy(bytes_[len(bytes_) - 3:], place[:])
		r := mln_wire.Reader {
			bytes = bytes_,
		}
		_, ok := tile_tile_data_read(Tile_Tile_Data, &r)
		testing.expectf(t, !ok, "%v", place)
	}
}

// A cut layer reads through `Tile_Layers`, edited too: a dropped feature has no
// geometry or type, one with new geometry has that, and neither whole polygons.
@(test)
port__tile__tile_data__edits_overlay_a_cut_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := cut_data()
	defer tile_tile_data_destroy(&data)
	layers := tile_layers_make(&data)
	defer tile_layers_destroy(&layers)
	{
		layer, ok, err := tile_layers_layer(&layers, "any")
		defer tile_layer_destroy(&layer)
		if !testing.expect(t, ok && err == nil && tile_layer_len(&layer) == 2) {
			return
		}
		feature, feature_err := tile_layer_feature(&layer, 0)
		defer tile_data_feature_destroy(&feature)
		testing.expect(t, feature_err == nil)
		view := &feature.geometry_tile_feature
		testing.expect(t, mln_style.geometry_tile_feature_whole_polygons(view) != nil)
		id := mln_style.geometry_tile_feature_id(view)
		defer mln_style.identifier_destroy(&id)
		building := mln_style.Identifier(string("building"))
		testing.expect(t, mln_style.identifier_equal(&id, &building))
	}

	rings := make([dynamic]mln_style.Geometry_Coordinates)
	append(&rings, slice.clone_to_dynamic([]mln_style.Geometry_Coordinate{{1, 2}}))
	edited := slice.clone_to_dynamic(
		[]Transformed_Features_Edit {
			{0, Feature_Edit_Dropped{}},
			{1, Feature_Edit_Geometry{.Point, mln_style.Tile_Feature_Geometry_Collection{rings = rings}}},
		},
	)
	edits := support.arc_create(transformed_features_from_edits(edited), transformed_features_destroy)
	view_ := tile_layers_with_edits(&layers, edits)
	defer tile_layers_destroy(&view_)
	testing.expect(t, tile_layers_data(&view_) == &data)
	layer, ok, err := tile_layers_layer(&view_, "any")
	defer tile_layer_destroy(&layer)
	if !testing.expect(t, ok && err == nil) {
		return
	}
	testing.expect(t, tile_layer_is_transformed(&layer) && tile_layer_edits(&layer) == edits)
	testing.expect(t, tile_layer_is_dropped(&layer, 0) && !tile_layer_is_dropped(&layer, 1))
	testing.expect(t, tile_layer_is_feature_edited(&layer, 1) && !tile_layer_is_feature_edited(&layer, 2))
	_, is_cut := tile_layer_uncut(&layer)
	testing.expect(t, is_cut)
	types := [2]mln_style.Feature_Type{.Unknown, .Point}
	for type, i in types {
		feature, feature_err := tile_layer_feature(&layer, i)
		defer tile_data_feature_destroy(&feature)
		testing.expect(t, feature_err == nil)
		view := &feature.geometry_tile_feature
		testing.expect_value(t, mln_style.geometry_tile_feature_feature_type(view), type)
		testing.expect(t, mln_style.geometry_tile_feature_whole_polygons(view) == nil)
		geometry, geometry_err := mln_style.geometry_tile_feature_geometries(view)
		testing.expect(t, geometry_err == nil)
		testing.expect_value(t, len(geometry.rings), i)
	}
}

// Extracted key codes group a layer's features as the layer itself does.
@(test)
port__tile__mvt__key_codes_group_as_the_layer_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile := mvt_tile_create(mln_wire.shared_bytes_create(slice.clone_to_dynamic(mvt_bytes())))
	defer support.arc_release(tile)
	layer, ok, err := mvt_tile_layer(tile, "admin")
	defer mvt_layer_destroy(&layer)
	if !testing.expect(t, ok && err == nil) {
		return
	}
	codes := Mvt_Key_Codes {
		columns   = make(map[string]Maybe([]Value_Code)),
		allocator = context.allocator,
	}
	defer mvt_key_codes_destroy(&codes)
	keys := [3]string{"admin_level", "missing", "disputed"}
	testing.expect(t, mvt_layer_extract_key_codes(&layer, keys[:1], &codes))
	testing.expect(t, mvt_layer_extract_key_codes(&layer, keys[:], &codes))
	testing.expect_value(t, len(codes.columns), 3)
	testing.expect(t, codes.columns["missing"] == nil)
	groups, grouped := mvt_layer_group_features(&layer, keys[:])
	defer feature_groups_destroy(&groups)
	from_codes, codes_grouped := group_from_mvt_codes(&codes, keys[:], mvt_layer_len(&layer))
	defer feature_groups_destroy(&from_codes)
	testing.expect(t, grouped && codes_grouped && feature_groups_equal(&groups, &from_codes))
	copied := feature_groups_clone(&groups)
	defer feature_groups_destroy(&copied)
	testing.expect(t, feature_groups_equal(&groups, &copied))
	// Every feature is in one group, whose features have its first one's value.
	members := support.shared_slice_items(groups.members)
	testing.expect_value(t, len(members), mvt_layer_len(&layer))
	levels, _ := codes.columns["admin_level"].?
	for first, g in groups.first {
		of_group := members[groups.offsets[g]:groups.offsets[g + 1]]
		testing.expect(t, len(of_group) > 0 && int(of_group[0]) == first)
		for member in of_group {
			testing.expect(t, levels[member] == levels[first])
		}
	}
	// Without keys the features group by geometry type: these are all lines.
	by_type, some_types := mvt_layer_group_features(&layer, {})
	defer feature_groups_destroy(&by_type)
	testing.expect(t, some_types && len(by_type.first) == 1)
}

// The layers of an MVT tile take its promoted ids through `Tile_Layers` too, and
// an edited view of them keeps their name, extent and features' properties. Data
// without features, or of no bytes, is known to be empty, and so is what is cut
// from it.
@(test)
port__tile__tile_data__layers_keep_what_they_are_over :: proc(t: ^testing.T) {
	testkit.begin(t)
	mvt := mln_wire.shared_bytes_create(slice.clone_to_dynamic(mvt_bytes()))
	data := Tile_Tile_Data(mvt_tile_with_promote_id(mvt, promoted_by_layer("admin", "admin_level")))
	defer tile_tile_data_destroy(&data)
	layers := tile_layers_make(&data)
	defer tile_layers_destroy(&layers)
	edits := support.arc_create(
		transformed_features_from_edits(
			slice.clone_to_dynamic([]Transformed_Features_Edit{{1, Feature_Edit_Dropped{}}}),
		),
		transformed_features_destroy,
	)
	view_ := tile_layers_with_edits(&layers, edits)
	defer tile_layers_destroy(&view_)
	for source in ([2]^Tile_Layers{&layers, &view_}) {
		_, missing, missing_err := tile_layers_layer(source, "missing")
		testing.expect(t, !missing && missing_err == nil)
		layer, ok, err := tile_layers_layer(source, "admin")
		defer tile_layer_destroy(&layer)
		if !testing.expect(t, ok && err == nil) {
			return
		}
		testing.expect_value(t, tile_layer_is_transformed(&layer), source == &view_)
		testing.expect_value(t, tile_layer_name(&layer), "admin")
		testing.expect_value(t, tile_layer_extent(&layer), 4096)
		testing.expect_value(t, tile_layer_len(&layer), 17154)
		_, is_cut := tile_layer_uncut(&layer)
		testing.expect(t, !tile_layer_is_empty(&layer) && !is_cut)
		feature, feature_err := tile_layer_feature(&layer, 1)
		defer tile_data_feature_destroy(&feature)
		testing.expect(t, feature_err == nil)
		view := &feature.geometry_tile_feature
		level, _ := mln_style.geometry_tile_feature_value(view, "admin_level", context.temp_allocator)
		promoted := mln_style.identifier_promoted(&level, context.temp_allocator)
		id := mln_style.geometry_tile_feature_id(view, context.temp_allocator)
		testing.expect(t, mln_style.identifier_equal(&id, &promoted))
		testing.expect_value(t, mln_style.sorted_map_len(mln_style.geometry_tile_feature_properties(view)), 3)
	}

	testing.expect(t, !tile_tile_data_is_known_empty(&data))
	cut_ := cut_data()
	defer tile_tile_data_destroy(&cut_)
	testing.expect(t, !tile_tile_data_is_known_empty(&cut_))
	no_features := shared_geo_json_features_create(make([dynamic]Geo_Json_Feature))
	empty := [?]Tile_Tile_Data {
		support.arc_clone(no_features),
		support.arc_create(Feature_Parts{features = support.arc_clone(no_features)}, feature_parts_destroy),
		mvt_tile_create(mln_wire.shared_bytes_create({})),
		support.arc_create(
			cut_data_make(support.arc_create(ancestor_make(no_features), ancestor_destroy), Cut{dz = 1}),
			cut_data_destroy,
		),
	}
	for &none in empty {
		testing.expect(t, tile_tile_data_is_known_empty(&none))
		tile_tile_data_destroy(&none)
	}
	when FEATURE_MLT {
		mlt: Tile_Tile_Data = mlt_tile_create(mln_wire.shared_bytes_create({}))
		testing.expect(t, tile_tile_data_is_known_empty(&mlt))
		tile_tile_data_destroy(&mlt)
	}
}

// The comparison with the oracle, which makes the same cases.

// The oracle's splitmix64.
Rng :: distinct u64

rng_next :: proc(rng: ^Rng) -> u64 {
	rng^ += 0x9e37_79b9_7f4a_7c15
	z := u64(rng^)
	z = (z ~ (z >> 30)) * 0xbf58_476d_1ce4_e5b9
	z = (z ~ (z >> 27)) * 0x94d0_49bb_1331_11eb
	return z ~ (z >> 31)
}

// In `low..<high`.
rng_range :: proc(rng: ^Rng, low, high: i64) -> i64 {
	return low + i64(rng_next(rng) % u64(high - low))
}

hash_geometry :: proc(h: ^support.Hasher, geometry: ^mln_style.Tile_Feature_Geometry_Collection) {
	support.hasher_write_u64(h, u64(len(geometry.rings)))
	for ring in geometry.rings {
		support.hasher_write_u64(h, u64(len(ring)))
		for p in ring {
			support.hasher_write_u32(h, (u32(u16(p.x)) << 16) | u32(u16(p.y)))
		}
	}
}

hash_id :: proc(h: ^support.Hasher, feature: ^mln_style.Geometry_Tile_Feature) {
	id := mln_style.geometry_tile_feature_id(feature, context.temp_allocator)
	#partial switch v in id {
	case u64:
		support.hasher_write_u64(h, v)
	case string:
		support.hasher_write_bytes(h, transmute([]u8)v)
	case mln_style.Identifier_Null:
		support.hasher_write_u8(h, 0)
	}
}

// The error's text after "error ", in temp memory.
error_line :: proc(err: Tile_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "error ")
	tile_error_format(&b, err)
	return strings.to_string(b)
}

// Everything that a layer's features read as: their number and the hash of it,
// or the first error. In temp memory.
layer_line :: proc(data: ^Tile_Tile_Data, name: string) -> string {
	layer, ok, err := tile_tile_data_layer(data, name)
	defer tile_layer_destroy(&layer)
	if err != nil {
		return error_line(err)
	}
	if !ok {
		return "none"
	}
	h := support.hasher_make()
	for index in 0 ..< tile_layer_len(&layer) {
		feature, feature_err := tile_layer_feature(&layer, index)
		defer tile_data_feature_destroy(&feature)
		if feature_err != nil {
			return error_line(feature_err)
		}
		view := &feature.geometry_tile_feature
		support.hasher_write_u8(&h, u8(mln_style.geometry_tile_feature_feature_type(view)))
		hash_id(&h, view)
		w := mln_wire.writer_make(context.temp_allocator)
		mln_style.sorted_map_write(mln_style.geometry_tile_feature_properties(view), &w)
		bytes_, _ := mln_wire.writer_finish(w)
		support.hasher_write_bytes(&h, bytes_[:])
		geometry, geometry_err := tile_data_feature_geometry(&feature)
		if geometry_err != nil {
			return error_line(geometry_err)
		}
		hash_geometry(&h, geometry)
		if whole := mln_style.geometry_tile_feature_whole_polygons(view); whole != nil {
			hash_geometry(&h, whole)
		} else {
			support.hasher_write_u8(&h, 1)
		}
	}
	if uncut, is_cut := tile_layer_uncut(&layer); is_cut {
		for index in 0 ..< tile_layer_len(&layer) {
			support.hasher_write_u64(&h, u64(len(uncut_geometry(uncut, index).rings)))
		}
		it := uncut_nearby(uncut, 500)
		for feature_ in uncut_nearby_next(&it) {
			feature := feature_
			hash_id(&h, &feature.geometry_tile_feature)
		}
	}
	return fmt.tprintf("%d %016x", tile_layer_len(&layer), support.hasher_finish(&h))
}

// The oracle's lines, checked in its order.
Golden :: struct {
	t:    ^testing.T,
	rest: string,
}

golden_check :: proc(golden: ^Golden, name, got: string) {
	line, _ := support.lines_next(&golden.rest)
	want_name, want, _ := support.split_once(line, "\t")
	testing.expect_value(golden.t, name, want_name)
	testing.expectf(golden.t, got == want, "%s: %s != %s", name, got, want)
}

golden_check_layer :: proc(golden: ^Golden, name: string, data: ^Tile_Tile_Data, layer: string) {
	golden_check(golden, name, layer_line(data, layer))
	free_all(context.temp_allocator)
}

// Checks the layer as cut to the tile `x`, `y` of zoom `dz` from `ancestor`'s,
// which is the tile of zoom 0.
golden_check_cut :: proc(golden: ^Golden, name: string, ancestor: ^Ancestor, dz: u8, x, y: u32, layer: string) {
	data := cut_to(ancestor, dz, x, y)
	defer tile_tile_data_destroy(&data)
	golden_check_layer(golden, fmt.tprintf("%s %d/%d/%d", name, dz, x, y), &data, layer)
}

cut_to :: proc(ancestor: ^Ancestor, dz: u8, x, y: u32) -> Tile_Tile_Data {
	cut_ := cut_of({z = dz, x = x, y = y}, 0) or_else {}
	return support.arc_create(cut_data_make(support.arc_clone(ancestor), cut_), cut_data_destroy)
}

random_ring :: proc(rng: ^Rng, sides: int) -> geo_types.Line_String(i16) {
	cx := rng_range(rng, -1000, 9200)
	cy := rng_range(rng, -1000, 9200)
	sizes := [3]i64{40, 600, 5000}
	size := sizes[rng_range(rng, 0, 3)]
	points := make([dynamic][2]i16, context.temp_allocator)
	for _ in 0 ..< sides {
		x := cx + rng_range(rng, -size, size)
		y := cy + rng_range(rng, -size, size)
		append(&points, [2]i16{i16(x), i16(y)})
	}
	first := points[0]
	append(&points, first)
	return geo_types.line_string_from_iter(points[:])
}

random_polygon :: proc(rng: ^Rng) -> geo_types.Polygon(i16) {
	sides := int(rng_range(rng, 3, 9))
	count := rng_range(rng, 0, 3)
	exterior := random_ring(rng, sides)
	interiors := make([dynamic]geo_types.Line_String(i16))
	for _ in 0 ..< count {
		append(&interiors, random_ring(rng, 3))
	}
	return geo_types.polygon_make(exterior, interiors)
}

random_features :: proc(rng: ^Rng) -> Feature_Parts {
	features := make([dynamic]Geo_Json_Feature)
	whole_polygons := make([dynamic]Whole_Polygon)
	for index in 0 ..< u32(40) {
		feature := geo_json_feature_default()
		feature.id = u64(index)
		parts := u32(0)
		switch rng_range(rng, 0, 7) {
		case 0:
		case 1:
			x := i16(rng_range(rng, -300, 8500))
			y := i16(rng_range(rng, -300, 8500))
			feature.geometry = geo_types.Geometry(i16)(geo_types.point_make(x, y))
		case 2:
			ring := random_ring(rng, 6)
			defer delete(ring.coords)
			points := make([dynamic]geo_types.Point(i16))
			for c in ring.coords {
				append(&points, geo_types.Point(i16){c})
			}
			feature.geometry = geo_types.Geometry(i16)(geo_types.Multi_Point(i16){points})
		case 3:
			feature.geometry = geo_types.Geometry(i16)(random_ring(rng, 12))
		case 4:
			lines := make([dynamic]geo_types.Line_String(i16))
			append(&lines, random_ring(rng, 5))
			append(&lines, random_ring(rng, 7))
			feature.geometry = geo_types.Geometry(i16)(geo_types.Multi_Line_String(i16){lines})
		case 5:
			feature.geometry = geo_types.Geometry(i16)(random_polygon(rng))
			parts = 1
		case:
			polygons := make([dynamic]geo_types.Polygon(i16))
			for _ in 0 ..< 3 {
				append(&polygons, random_polygon(rng))
			}
			feature.geometry = geo_types.Geometry(i16)(geo_types.Multi_Polygon(i16){polygons})
			parts = 3
		}
		for part in 0 ..< parts {
			if rng_range(rng, 0, 3) == 0 {
				append(&whole_polygons, Whole_Polygon{feature = index, part = part, polygon = random_polygon(rng)})
			}
		}
		append(&features, feature)
	}
	return {features = shared_geo_json_features_create(features), whole_polygons = whole_polygons}
}

// A tile of a layer "l" of `extent` and `version`: features of each type
// (4 is none that MVT knows), with rings as wide as `extent`.
random_mvt :: proc(rng: ^Rng, extent, version: u64) -> [dynamic]u8 {
	step :: proc(rng: ^Rng, at: ^[2]i64, reach: i64, commands: ^[dynamic]u8) {
		for &axis in at {
			to := rng_range(rng, -reach / 8, reach + reach / 8)
			delta := to - axis
			varint(commands, u64((delta << 1) ~ (delta >> 63)))
			axis = to
		}
	}
	layer := make([dynamic]u8, context.temp_allocator)
	varint_field(&layer, 15, version)
	bytes_field(&layer, 1, {'l'})
	reach := clamp(i64(extent), 4, 9000)
	for kind in ([7]u64{1, 2, 3, 3, 3, 0, 4}) {
		commands := make([dynamic]u8, context.temp_allocator)
		at: [2]i64
		lines := rng_range(rng, 0, 4)
		for _ in 0 ..< lines {
			varint(&commands, (1 << 3) | 1)
			step(rng, &at, reach, &commands)
			points := rng_range(rng, 1, 6)
			varint(&commands, (u64(points) << 3) | 2)
			for _ in 0 ..< points {
				step(rng, &at, reach, &commands)
			}
			if kind == 3 {
				varint(&commands, (1 << 3) | 7)
			}
		}
		feature := make([dynamic]u8, context.temp_allocator)
		varint_field(&feature, 1, rng_next(rng) >> 1)
		if kind != 0 {
			varint_field(&feature, 3, kind)
		}
		bytes_field(&feature, 4, commands[:])
		bytes_field(&layer, 2, feature[:])
	}
	varint_field(&layer, 5, extent)
	tile := make([dynamic]u8)
	bytes_field(&tile, 3, layer[:])
	return tile
}

// The data's encoding, in hexadecimal; it reads back to data that encodes
// alike.
golden_check_wire :: proc(golden: ^Golden, name: string, data: ^Tile_Tile_Data) {
	written :: proc(data: ^Tile_Tile_Data) -> string {
		w := mln_wire.writer_make(context.temp_allocator)
		tile_tile_data_write(data, &w)
		bytes_, _ := mln_wire.writer_finish(w)
		b := strings.builder_make(context.temp_allocator)
		for byte_ in bytes_ {
			fmt.sbprintf(&b, "%02x", byte_)
		}
		r := mln_wire.Reader {
			bytes = bytes_[:],
		}
		read, ok := tile_tile_data_read(Tile_Tile_Data, &r)
		defer tile_tile_data_destroy(&read)
		if !ok || len(r.bytes) != 0 {
			return "unreadable"
		}
		again := mln_wire.writer_make(context.temp_allocator)
		tile_tile_data_write(&read, &again)
		again_bytes, _ := mln_wire.writer_finish(again)
		return strings.to_string(b) if slice.equal(bytes_[:], again_bytes[:]) else "changed"
	}
	golden_check(golden, name, written(data))
}

// Tile data reads as in the oracle, bit for bit: a real tile's layers and
// random ones, whole and cut to deeper tiles, features' types, ids, properties,
// geometries and whole polygons, layers of every extent and both versions,
// rings clipped to a box; and it is encoded as there. See
// testdata/tile_tile_data/README.md.
@(test)
port__tile__tile_data__reads_cuts_and_encodes_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, text_err := os.read_entire_file(
		testkit.package_file("testdata/tile_tile_data/golden.tsv"),
		context.allocator,
	)
	if !testing.expect(t, text_err == nil) {
		return
	}
	defer delete(text)
	golden := &Golden{t = t, rest = string(text)}

	fixture := Tile_Tile_Data(mvt_tile_create(mln_wire.shared_bytes_create(slice.clone_to_dynamic(mvt_bytes()))))
	{
		ancestor := support.arc_create(ancestor_make(tile_tile_data_clone(&fixture)), ancestor_destroy)
		defer support.arc_release(ancestor)
		defer tile_tile_data_destroy(&fixture)
		for layer in ([2]string{"admin", "water"}) {
			golden_check_layer(golden, fmt.tprintf("fixture %s", layer), &fixture, layer)
			for place in ([5][3]u32{{1, 0, 0}, {1, 1, 1}, {3, 4, 2}, {7, 66, 42}, {16, 33000, 22000}}) {
				name := fmt.tprintf("fixture %s", layer)
				golden_check_cut(golden, name, ancestor, u8(place[0]), place[1], place[2], layer)
			}
		}
	}

	rng := Rng(5)
	for index in 0 ..< 8 {
		data := Tile_Tile_Data(support.arc_create(random_features(&rng), feature_parts_destroy))
		golden_check_layer(golden, fmt.tprintf("random %d", index), &data, "any")
		ancestor := support.arc_create(ancestor_make(data), ancestor_destroy)
		defer support.arc_release(ancestor)
		for dz in ([5]u8{1, 2, 3, 4, 6}) {
			side := i64(1) << dz
			for _ in 0 ..< 3 {
				x := u32(rng_range(&rng, 0, side))
				y := u32(rng_range(&rng, 0, side))
				golden_check_cut(golden, fmt.tprintf("random %d", index), ancestor, dz, x, y, "any")
			}
		}
	}

	for extent in ([9]u64{0, 1, 7, 256, 1000, 4096, 8192, 100_000, u64(max(u32))}) {
		for version in u64(1) ..= 2 {
			data := Tile_Tile_Data(mvt_tile_create(mln_wire.shared_bytes_create(random_mvt(&rng, extent, version))))
			golden_check_layer(golden, fmt.tprintf("mvt %d v%d", extent, version), &data, "l")
			ancestor := support.arc_create(ancestor_make(data), ancestor_destroy)
			defer support.arc_release(ancestor)
			golden_check_cut(golden, fmt.tprintf("mvt %d v%d", extent, version), ancestor, 1, 1, 0, "l")
			golden_check_cut(golden, fmt.tprintf("mvt %d v%d", extent, version), ancestor, 3, 2, 5, "l")
		}
	}

	h := support.hasher_make()
	for _ in 0 ..< 2000 {
		ring := make([dynamic][2]f64)
		defer delete(ring)
		sides := rng_range(&rng, 0, 9)
		for _ in 0 ..< sides {
			// Quarters, so that rings touch the box and fractions divide unevenly.
			x := f64(rng_range(&rng, -60, 100)) / 4
			y := f64(rng_range(&rng, -60, 100)) / 4
			append(&ring, [2]f64{x, y})
		}
		if len(ring) > 0 {
			first := ring[0]
			append(&ring, first)
		}
		clipped := clip_ring(ring[:], {0, 0, 10, 7.25})
		defer delete(clipped)
		support.hasher_write_u64(&h, u64(len(clipped)))
		for p in clipped {
			support.hasher_write_u64(&h, transmute(u64)p[0])
			support.hasher_write_u64(&h, transmute(u64)p[1])
		}
	}
	golden_check(golden, "clip_ring", fmt.tprintf("%016x", support.hasher_finish(&h)))

	named := geo_json_feature_default()
	named.geometry = geo_types.Geometry(i16)(triangle(300))
	properties := &named.properties.property_map
	mln_style.sorted_map_insert(properties, strings.clone("a"), mln_style.Feature_Value(true))
	mln_style.sorted_map_insert(properties, strings.clone("b"), mln_style.Feature_Value(1.5))
	named.id = strings.clone("x")
	features := shared_geo_json_features_create(
		slice.clone_to_dynamic([]Geo_Json_Feature{named, geo_json_feature_default()}),
	)
	parts := Tile_Tile_Data(
		support.arc_create(
			Feature_Parts {
				features = support.arc_clone(features),
				whole_polygons = slice.clone_to_dynamic(
					[]Whole_Polygon{{feature = 300, part = 1, polygon = triangle(-7)}},
				),
			},
			feature_parts_destroy,
		),
	)
	bytes_ := mln_wire.shared_bytes_create(slice.clone_to_dynamic([]u8{1, 2, 3}))
	defer support.arc_release(bytes_)
	ancestor := support.arc_create(ancestor_make(tile_tile_data_clone(&parts)), ancestor_destroy)
	defer support.arc_release(ancestor)
	Case :: struct {
		name: string,
		data: Tile_Tile_Data,
	}
	cases := [5]Case {
		{"wire features", features},
		{"wire parts", parts},
		{"wire cut", cut_to(ancestor, 20, 300_000, 5)},
		{"wire mvt", mvt_tile_create(support.arc_clone(bytes_))},
		{
			"wire mvt property",
			mvt_tile_with_promote_id(
				support.arc_clone(bytes_),
				shared_promote_id(mln_style.Promote_Id(strings.clone("p"))),
			),
		},
	}
	for &c in cases {
		golden_check_wire(golden, c.name, &c.data)
		tile_tile_data_destroy(&c.data)
	}
	when FEATURE_MLT {
		mlt := Tile_Tile_Data(mlt_tile_with_promote_id(support.arc_clone(bytes_), promoted_by_layer("l", "q")))
		defer tile_tile_data_destroy(&mlt)
		golden_check_wire(golden, "wire mlt by layer", &mlt)
		testing.expect_value(t, golden.rest, "")
	}
}

when !FEATURE_MVT || !FEATURE_MLT {
	From_Encoded :: proc(
		bytes_: ^mln_wire.Shared_Bytes,
		promote_id: ^mln_style.Shared_Promote_Id,
		allocator: runtime.Allocator,
	) -> (
		data: Tile_Tile_Data,
		ok: bool,
	)

	// Nothing makes data of a codec that the build leaves out, which the first tile
	// logs, and nothing reads as it: `tag` is what it crosses as.
	expect_left_out :: proc(t: ^testing.T, from: From_Encoded, tag: u8, message: string) {
		logs := log_capture_make()
		defer log_capture_destroy(&logs)
		context.logger = logs.logger
		for _ in 0 ..< 2 {
			bytes_ := make([dynamic]u8, 3)
			promote_id := shared_promote_id(mln_style.Promote_Id(strings.clone("disputed")))
			_, ok := from(mln_wire.shared_bytes_create(bytes_), promote_id, context.allocator)
			testing.expect(t, !ok)
		}
		testing.expect_value(t, log_capture_count(&logs, .Warn, LOG_TARGET_PARSE_TILE, message), 1)
		r := mln_wire.Reader {
			bytes = {tag, 0, 0},
		}
		_, ok := tile_tile_data_read(Tile_Tile_Data, &r)
		testing.expect(t, !ok)
	}
}

when !FEATURE_MVT {
	@(test)
	port__tile_data__a_build_without_mvt_makes_no_mvt_data :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_left_out(t, tile_tile_data_from_mvt, 0, "MVT tiles draw nothing: built without the mvt feature")
	}
}

when !FEATURE_MLT {
	@(test)
	port__tile_data__a_build_without_mlt_makes_no_mlt_data :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_left_out(t, tile_tile_data_from_mlt, 1, "MLT tiles draw nothing: built without the mlt feature")
	}
}
