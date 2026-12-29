#+test
#+private file
package mln_third_party_mlt_core

// The golden tests in encoder_test.odin write every feature of a decoded tile
// through a `Layer_Writer`.

import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// Returns memory from `context.allocator`; free it with `delete`.
encode :: proc(t: ^testing.T, writer: ^Layer_Writer, loc := #caller_location) -> []u8 {
	bytes_, err := layer_writer_encode(writer, encoder_config_from_profile(Profile_Native(.Cellular4_G)))
	testing.expectf(t, err == nil, "encode: %v", err, loc = loc)
	return bytes_[:]
}

two_points :: proc(writer: ^Layer_Writer) -> Mlt_Error {
	layer_writer_reset(writer, "points", 4096) or_return
	name := layer_writer_add_property(writer, "name", .Str) or_return
	rank := layer_writer_add_property(writer, "rank", .U32) or_return
	{
		feature := layer_writer_feature(writer, .Point)
		defer feature_writer_destroy(&feature)
		feature_writer_id(&feature, 1)
		feature_writer_points(&feature, {{1, 2}}) or_return
		feature_writer_property(&feature, name, "a") or_return
		feature_writer_property(&feature, rank, u32(7)) or_return
		feature_writer_finish(&feature) or_return
	}
	feature := layer_writer_feature(writer, .Point)
	defer feature_writer_destroy(&feature)
	feature_writer_points(&feature, {{3, 4}}) or_return
	feature_writer_property(&feature, name, "b") or_return
	return feature_writer_finish(&feature)
}

new_writer :: proc(t: ^testing.T, name: string, extent: u32, loc := #caller_location) -> Layer_Writer {
	writer, err := layer_writer_make(name, extent)
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	return writer
}

// Compares the error's message.
expect_error :: proc(t: ^testing.T, err: Mlt_Error, expected: string, loc := #caller_location) {
	testing.expect(t, err != nil, "expected an error", loc = loc)
	b := strings.builder_make(context.temp_allocator)
	mlt_error_format(&b, err)
	testing.expect_value(t, strings.to_string(b), expected, loc = loc)
}

expect_ok :: proc(t: ^testing.T, err: Mlt_Error, loc := #caller_location) {
	testing.expectf(t, err == nil, "%v", err, loc = loc)
}

@(test)
port__layer_writer__tests__rejects_extra_points_in_a_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	writer := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&writer)
	feature := layer_writer_feature(&writer, .Point)
	defer feature_writer_destroy(&feature)
	expect_ok(t, feature_writer_points(&feature, {{1, 1}, {2, 2}}))
	expect_error(t, feature_writer_finish(&feature), "a Point feature needs exactly one point")
	testing.expect_value(t, len(writer.ids), 0)
}

@(test)
port__layer_writer__tests__rejects_empty_line_string :: proc(t: ^testing.T) {
	testkit.begin(t)
	writer := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&writer)
	feature := layer_writer_feature(&writer, .Line_String)
	defer feature_writer_destroy(&feature)
	expect_error(t, feature_writer_finish(&feature), "a LineString feature needs exactly one line")
	testing.expect_value(t, len(writer.ids), 0)
}

@(test)
port__layer_writer__tests__rejects_hole_before_exterior_ring :: proc(t: ^testing.T) {
	testkit.begin(t)
	writer := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&writer)
	feature := layer_writer_feature(&writer, .Polygon)
	defer feature_writer_destroy(&feature)
	err := feature_writer_hole(&feature, {{0, 0}})
	expect_error(t, err, "a Polygon feature starts with a hole instead of an exterior ring")
}

@(test)
port__layer_writer__tests__rejects_line_in_polygon :: proc(t: ^testing.T) {
	testkit.begin(t)
	writer := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&writer)
	feature := layer_writer_feature(&writer, .Polygon)
	defer feature_writer_destroy(&feature)
	err := feature_writer_line(&feature, {{0, 0}})
	expect_error(t, err, "a Polygon feature lines")
}

@(test)
port__layer_writer__tests__rejects_empty_polygon :: proc(t: ^testing.T) {
	testkit.begin(t)
	writer := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&writer)
	feature := layer_writer_feature(&writer, .Polygon)
	defer feature_writer_destroy(&feature)
	expect_error(t, feature_writer_finish(&feature), "a Polygon feature needs exactly one polygon")
	testing.expect_value(t, len(writer.ids), 0)
}

@(test)
port__layer_writer__tests__accepts_empty_multi_polygon :: proc(t: ^testing.T) {
	testkit.begin(t)
	writer := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&writer)
	feature := layer_writer_feature(&writer, .Multi_Polygon)
	defer feature_writer_destroy(&feature)
	testing.expect_value(t, feature_writer_finish(&feature), nil)
	testing.expect_value(t, len(writer.ids), 1)
}

@(test)
port__layer_writer__tests__rejects_value_of_another_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	writer := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&writer)
	rank, rank_err := layer_writer_add_property(&writer, "rank", .U32)
	testing.expect_value(t, rank_err, nil)
	feature := layer_writer_feature(&writer, .Point)
	defer feature_writer_destroy(&feature)
	err := feature_writer_property(&feature, rank, i32(7))
	expect_error(t, err, "property 0 kind mismatch: expected U32, got I32")
}

@(test)
port__layer_writer__tests__rejects_unknown_property_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	writer := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&writer)
	_, rank_err := layer_writer_add_property(&writer, "rank", .U32)
	testing.expect_value(t, rank_err, nil)
	feature := layer_writer_feature(&writer, .Point)
	defer feature_writer_destroy(&feature)
	err := feature_writer_property(&feature, Property_Key(1), u32(7))
	expect_error(t, err, "property 1 does not exist: the layer has 1")
}

@(test)
port__layer_writer__tests__discards_unfinished_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	expected := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&expected)
	testing.expect_value(t, two_points(&expected), nil)
	writer := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&writer)
	testing.expect_value(t, two_points(&writer), nil)
	feature := layer_writer_feature(&writer, .Multi_Point)
	expect_ok(t, feature_writer_points(&feature, {{9, 9}}))
	expect_ok(t, feature_writer_property(&feature, Property_Key(0), "gone"))
	feature_writer_destroy(&feature)
	got := encode(t, &writer)
	defer delete(got, context.allocator)
	want := encode(t, &expected)
	defer delete(want, context.allocator)
	testing.expectf(t, slice.equal(got, want), "%v != %v", got, want)
}

@(test)
port__layer_writer__tests__reset_writer_encodes_like_a_new_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	fresh := new_writer(t, "x", 4096)
	defer layer_writer_destroy(&fresh)
	testing.expect_value(t, two_points(&fresh), nil)
	reused := new_writer(t, "other", 512)
	defer layer_writer_destroy(&reused)
	_, unrelated_err := layer_writer_add_property(&reused, "unrelated", .F64)
	testing.expect_value(t, unrelated_err, nil)
	_, text_err := layer_writer_add_property(&reused, "text", .Str)
	testing.expect_value(t, text_err, nil)
	feature := layer_writer_feature(&reused, .Line_String)
	defer feature_writer_destroy(&feature)
	expect_ok(t, feature_writer_line(&feature, {{0, 0}, {5, 5}}))
	expect_ok(t, feature_writer_property(&feature, Property_Key(1), "longer text"))
	testing.expect_value(t, feature_writer_finish(&feature), nil)
	testing.expect_value(t, two_points(&reused), nil)
	got := encode(t, &reused)
	defer delete(got, context.allocator)
	want := encode(t, &fresh)
	defer delete(want, context.allocator)
	testing.expectf(t, slice.equal(got, want), "%v != %v", got, want)
}

point :: proc(x: i32, y: i32) -> geo_types.Geometry(i32) {
	return geo_types.Point(i32){{x, y}}
}

// `writer` encodes as `layer` does.
expect_encodes_like :: proc(t: ^testing.T, writer: ^Layer_Writer, layer: ^Tile_Layer, loc := #caller_location) {
	got := encode(t, writer, loc)
	defer delete(got, context.allocator)
	want, err := tile_layer_encode(layer, encoder_config_from_profile(Profile_Native(.Cellular4_G)))
	defer delete(want)
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	testing.expectf(t, slice.equal(got, want[:]), "%v != %v", got, want, loc = loc)
}

@(test)
port__layer_writer__tests__column_added_after_features_encodes_like_tile_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	writer := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&writer)
	{
		feature := layer_writer_feature(&writer, .Point)
		defer feature_writer_destroy(&feature)
		expect_ok(t, feature_writer_points(&feature, {{1, 1}}))
		testing.expect_value(t, feature_writer_finish(&feature), nil)
	}
	flag, flag_err := layer_writer_add_property(&writer, "flag", .Bool)
	testing.expect_value(t, flag_err, nil)
	{
		feature := layer_writer_feature(&writer, .Point)
		defer feature_writer_destroy(&feature)
		expect_ok(t, feature_writer_points(&feature, {{2, 2}}))
		expect_ok(t, feature_writer_property(&feature, flag, true))
		testing.expect_value(t, feature_writer_finish(&feature), nil)
	}

	builder, builder_err := tile_layer_builder("l", 4096)
	defer tile_layer_builder_destroy(&builder)
	testing.expect_value(t, builder_err, nil)
	{
		feature := tile_layer_builder_feature(&builder, point(1, 1))
		defer tile_feature_builder_destroy(&feature)
		testing.expect_value(t, tile_feature_builder_finish(&feature), nil)
	}
	layer_flag, layer_flag_err := tile_layer_builder_add_property(&builder, "flag", .Bool)
	testing.expect_value(t, layer_flag_err, nil)
	{
		feature := tile_layer_builder_feature(&builder, point(2, 2))
		defer tile_feature_builder_destroy(&feature)
		_, property_err := tile_feature_builder_property(&feature, layer_flag, Prop_Value_Bool(true))
		testing.expect_value(t, property_err, nil)
		testing.expect_value(t, tile_feature_builder_finish(&feature), nil)
	}
	layer := tile_layer_builder_finish(&builder)
	defer tile_layer_destroy(&layer)
	expect_encodes_like(t, &writer, &layer)
}

@(test)
port__layer_writer__tests__repeated_property_keeps_the_last_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	writer := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&writer)
	flag, flag_err := layer_writer_add_property(&writer, "flag", .Bool)
	testing.expect_value(t, flag_err, nil)
	feature := layer_writer_feature(&writer, .Point)
	defer feature_writer_destroy(&feature)
	expect_ok(t, feature_writer_points(&feature, {{2, 2}}))
	expect_ok(t, feature_writer_property(&feature, flag, false))
	expect_ok(t, feature_writer_property(&feature, flag, true))
	testing.expect_value(t, feature_writer_finish(&feature), nil)

	builder, builder_err := tile_layer_builder("l", 4096)
	defer tile_layer_builder_destroy(&builder)
	testing.expect_value(t, builder_err, nil)
	layer_flag, layer_flag_err := tile_layer_builder_add_property(&builder, "flag", .Bool)
	testing.expect_value(t, layer_flag_err, nil)
	row := tile_layer_builder_feature(&builder, point(2, 2))
	defer tile_feature_builder_destroy(&row)
	_, property_err := tile_feature_builder_property(&row, layer_flag, Prop_Value_Bool(true))
	testing.expect_value(t, property_err, nil)
	testing.expect_value(t, tile_feature_builder_finish(&row), nil)
	layer := tile_layer_builder_finish(&builder)
	defer tile_layer_destroy(&layer)
	expect_encodes_like(t, &writer, &layer)
}

// On every path a feature that did not finish takes its values and geometry back
// out of the layer, and destroying one that did, or twice, changes nothing.
@(test)
port__layer_writer__a_dropped_feature_leaves_the_layer_as_it_was :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	name, rank := Property_Key(0), Property_Key(1)

	Path :: struct {
		what:          string,
		geometry_type: Geometry_Type,
		run:           proc(t: ^testing.T, feature: ^Feature_Writer, name, rank: Property_Key),
	}
	paths := [?]Path {
		{"nothing written", .Point, proc(t: ^testing.T, feature: ^Feature_Writer, name, rank: Property_Key) {}},
		{"points written", .Multi_Point, proc(t: ^testing.T, feature: ^Feature_Writer, name, rank: Property_Key) {
				expect_ok(t, feature_writer_points(feature, {{9, 9}}))
				expect_ok(t, feature_writer_points(feature, {{8, 8}, {7, 7}}))
				expect_ok(t, feature_writer_property(feature, rank, u32(3)))
			}},
		{"lines written", .Multi_Line_String, proc(t: ^testing.T, feature: ^Feature_Writer, name, rank: Property_Key) {
				expect_ok(t, feature_writer_property(feature, name, "gone"))
				expect_ok(t, feature_writer_line(feature, {{9, 9}, {8, 8}}))
				expect_ok(t, feature_writer_line(feature, {{1, 1}}))
			}},
		{"rings written", .Multi_Polygon, proc(t: ^testing.T, feature: ^Feature_Writer, name, rank: Property_Key) {
				expect_ok(t, feature_writer_exterior_ring(feature, {{0, 0}, {9, 0}, {9, 9}}))
				expect_ok(t, feature_writer_hole(feature, {{1, 1}, {2, 1}, {2, 2}}))
				expect_ok(t, feature_writer_exterior_ring(feature, {{20, 0}, {29, 0}, {29, 9}}))
			}},
		{"a value rejected", .Point, proc(t: ^testing.T, feature: ^Feature_Writer, name, rank: Property_Key) {
				expect_ok(t, feature_writer_points(feature, {{9, 9}}))
				expect_ok(t, feature_writer_property(feature, name, "gone"))
				err := feature_writer_property(feature, rank, "not a number")
				testing.expect(t, err != nil)
			}},
		{"a part rejected", .Polygon, proc(t: ^testing.T, feature: ^Feature_Writer, name, rank: Property_Key) {
				err := feature_writer_hole(feature, {{0, 0}})
				testing.expect(t, err != nil)
				expect_ok(t, feature_writer_property(feature, name, "gone"))
			}},
		{"finish rejected", .Line_String, proc(t: ^testing.T, feature: ^Feature_Writer, name, rank: Property_Key) {
				expect_ok(t, feature_writer_line(feature, {{9, 9}, {8, 8}}))
				expect_ok(t, feature_writer_line(feature, {{7, 7}, {6, 6}}))
				expect_ok(t, feature_writer_property(feature, name, "gone"))
				testing.expect(t, feature_writer_finish(feature) != nil)
			}},
	}

	writer := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&writer)
	testing.expect_value(t, two_points(&writer), nil)
	want := encode(t, &writer)
	defer delete(want, context.allocator)
	for path in paths {
		feature := layer_writer_feature(&writer, path.geometry_type)
		path.run(t, &feature, name, rank)
		feature_writer_destroy(&feature)
		feature_writer_destroy(&feature)
		testing.expectf(t, len(writer.ids) == 2, "%s", path.what)
		got := encode(t, &writer)
		defer delete(got, context.allocator)
		testing.expectf(t, slice.equal(got, want), "%s: %v != %v", path.what, got, want)
	}

	// A finished feature stays, whatever is destroyed after it, and the
	// layer takes the next one as if none had been dropped.
	feature := layer_writer_feature(&writer, .Point)
	expect_ok(t, feature_writer_points(&feature, {{5, 6}}))
	testing.expect_value(t, feature_writer_finish(&feature), nil)
	feature_writer_destroy(&feature)
	feature_writer_destroy(&feature)
	testing.expect_value(t, len(writer.ids), 3)
	fresh := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&fresh)
	testing.expect_value(t, two_points(&fresh), nil)
	third := layer_writer_feature(&fresh, .Point)
	defer feature_writer_destroy(&third)
	expect_ok(t, feature_writer_points(&third, {{5, 6}}))
	testing.expect_value(t, feature_writer_finish(&third), nil)
	got := encode(t, &writer)
	defer delete(got, context.allocator)
	fresh_bytes := encode(t, &fresh)
	defer delete(fresh_bytes, context.allocator)
	testing.expectf(t, slice.equal(got, fresh_bytes), "%v != %v", got, fresh_bytes)

	feature_writer_destroy(nil)
	zero: Feature_Writer
	feature_writer_destroy(&zero)
}

// A square of `size` at (`x`, 0), open.
square_ring :: proc(x: i32, size: i32) -> [4][2]i32 {
	return {{x, 0}, {x + size, 0}, {x + size, size}, {x, size}}
}

// Two features, a column added between them that only the second has a value in.
late_column :: proc(writer: ^Layer_Writer, late: Prop_Kind, value: Prop_Value_Ref) -> Mlt_Error {
	for i in 0 ..< 2 {
		key: Property_Key
		if i == 1 {
			key = layer_writer_add_property(writer, "late", late) or_return
		}
		feature := layer_writer_feature(writer, .Point)
		defer feature_writer_destroy(&feature)
		feature_writer_points(&feature, {{i32(i), 1}}) or_return
		if i == 1 {
			feature_writer_property(&feature, key, value) or_return
		}
		feature_writer_finish(&feature) or_return
	}
	return nil
}

// A writer keeps its columns for the next layer, whose columns hold none of
// the values of the ones they were, nor their kind.
@(test)
port__layer_writer__a_reused_column_keeps_nothing_of_its_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	Case :: struct {
		before: Prop_Kind,
		value:  Prop_Value_Ref,
		late:   Prop_Kind,
		second: Prop_Value_Ref,
	}
	cases := []Case {
		{.Str, "stale", .Str, "fresh"},
		{.U64, u64(77), .I32, i32(-3)},
		{.Str, "stale", .I32, i32(-3)},
		{.F64, f64(0.5), .Str, "fresh"},
	}
	for c in cases {
		reused := new_writer(t, "first", 512)
		defer layer_writer_destroy(&reused)
		key, err := layer_writer_add_property(&reused, "before", c.before)
		expect_ok(t, err)
		for i in 0 ..< i32(3) {
			feature := layer_writer_feature(&reused, .Point)
			defer feature_writer_destroy(&feature)
			expect_ok(t, feature_writer_points(&feature, {{i, i}}))
			expect_ok(t, feature_writer_property(&feature, key, c.value))
			expect_ok(t, feature_writer_finish(&feature))
		}
		expect_ok(t, layer_writer_reset(&reused, "second", 4096))
		expect_ok(t, late_column(&reused, c.late, c.second))
		fresh := new_writer(t, "second", 4096)
		defer layer_writer_destroy(&fresh)
		expect_ok(t, late_column(&fresh, c.late, c.second))
		got, want := encode(t, &reused), encode(t, &fresh)
		defer delete(got, context.allocator)
		defer delete(want, context.allocator)
		testing.expectf(t, slice.equal(got, want), "%v then %v", c.before, c.late)
	}
}

// Features go on as if a discarded one had never started, whichever levels of
// geometry and columns it had filled.
@(test)
port__layer_writer__features_after_a_discarded_one_are_written_as_without_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	write :: proc(writer: ^Layer_Writer, discard: bool) -> Mlt_Error {
		names := [2]Property_Key {
			layer_writer_add_property(writer, "name", .Str) or_return,
			layer_writer_add_property(writer, "rank", .I32) or_return,
		}
		for i in 0 ..< i32(3) {
			if discard {
				feature := layer_writer_feature(writer, .Multi_Polygon)
				outer, inner := square_ring(i, 50), square_ring(i + 10, 5)
				feature_writer_exterior_ring(&feature, outer[:]) or_return
				feature_writer_exterior_ring(&feature, outer[:]) or_return
				feature_writer_hole(&feature, inner[:]) or_return
				feature_writer_property(&feature, names[0], "gone") or_return
				feature_writer_property(&feature, names[1], i32(9)) or_return
				feature_writer_destroy(&feature)
			}
			feature := layer_writer_feature(writer, .Multi_Polygon)
			defer feature_writer_destroy(&feature)
			ring := square_ring(100 * i, 20)
			feature_writer_exterior_ring(&feature, ring[:]) or_return
			if i == 1 {
				feature_writer_property(&feature, names[1], i) or_return
			}
			feature_writer_finish(&feature) or_return
		}
		return nil
	}
	plain, discarding := new_writer(t, "l", 4096), new_writer(t, "l", 4096)
	defer layer_writer_destroy(&plain)
	defer layer_writer_destroy(&discarding)
	expect_ok(t, write(&plain, false))
	expect_ok(t, write(&discarding, true))
	got, want := encode(t, &discarding), encode(t, &plain)
	defer delete(got, context.allocator)
	defer delete(want, context.allocator)
	testing.expect(t, slice.equal(got, want))

	// A feature `finish` rejects is discarded there, before it is destroyed.
	rejected := layer_writer_feature(&discarding, .Polygon)
	outer := square_ring(0, 50)
	expect_ok(t, feature_writer_exterior_ring(&rejected, outer[:]))
	expect_ok(t, feature_writer_exterior_ring(&rejected, outer[:]))
	expect_error(t, feature_writer_finish(&rejected), "a Polygon feature needs exactly one polygon")
	// A column no feature has a value in is not written.
	_, late_err := layer_writer_add_property(&discarding, "late", .Str)
	expect_ok(t, late_err)
	after := encode(t, &discarding)
	defer delete(after, context.allocator)
	testing.expect(t, slice.equal(after, want))
	next: [2][]u8
	for writer, i in ([2]^Layer_Writer{&discarding, &plain}) {
		feature := layer_writer_feature(writer, .Polygon)
		defer feature_writer_destroy(&feature)
		ring := square_ring(7, 8)
		expect_ok(t, feature_writer_exterior_ring(&feature, ring[:]))
		expect_ok(t, feature_writer_finish(&feature))
		next[i] = encode(t, writer)
	}
	defer delete(next[0], context.allocator)
	defer delete(next[1], context.allocator)
	testing.expect(t, slice.equal(next[0], next[1]))

	// A feature discarded twice takes nothing of the ones after it.
	first := layer_writer_feature(&plain, .Point)
	expect_ok(t, feature_writer_points(&first, {{1, 1}}))
	feature_writer_destroy(&first)
	second := layer_writer_feature(&plain, .Line_String)
	defer feature_writer_destroy(&second)
	expect_ok(t, feature_writer_line(&second, {{1, 1}, {2, 2}}))
	feature_writer_destroy(&first)
	expect_ok(t, feature_writer_finish(&second))
	testing.expect_value(t, len(plain.ids), 5)
}

@(test)
port__layer_writer__names_extents_and_families_are_checked :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	_, err := layer_writer_make("", 4096)
	expect_error(t, err, "missing layer name")
	_, err = layer_writer_make("l", 0)
	expect_error(t, err, "invalid extent: 0")
	writer := new_writer(t, "l", 4096)
	defer layer_writer_destroy(&writer)
	_, err = layer_writer_add_property(&writer, "rank", .U32)
	expect_ok(t, err)
	_, err = layer_writer_add_property(&writer, "rank", .Str)
	expect_error(t, err, "duplicate column name rank: the property column repeats the property column")
	{
		feature := layer_writer_feature(&writer, .Line_String)
		defer feature_writer_destroy(&feature)
		expect_error(t, feature_writer_points(&feature, {{0, 0}}), "a LineString feature points")
		expect_error(t, feature_writer_exterior_ring(&feature, {{0, 0}}), "a LineString feature rings")
		expect_error(t, feature_writer_hole(&feature, {{0, 0}}), "a LineString feature rings")
		expect_ok(t, feature_writer_line(&feature, {{0, 0}, {9, 9}}))
		expect_ok(t, feature_writer_finish(&feature))
	}
	// A rejected reset leaves the layer as it was.
	before := encode(t, &writer)
	defer delete(before, context.allocator)
	expect_error(t, layer_writer_reset(&writer, "", 1), "missing layer name")
	expect_error(t, layer_writer_reset(&writer, "other", 0), "invalid extent: 0")
	after := encode(t, &writer)
	defer delete(after, context.allocator)
	testing.expect(t, slice.equal(before, after))
}
