#+test
#+private file
package mln_engine

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

// The `(x, y)` pairs of `rings` clipped to 0 to 10 on both axes, in temp
// memory.
clip :: proc(kind: mln_style.Feature_Type, rings: [][][2]i32) -> [][][2]i32 {
	a, b: Clip_Plane(2)
	for plane in ([2]^Clip_Plane(2){&a, &b}) {
		plane.points = make([dynamic][2]f64, context.temp_allocator)
		plane.ring_ends = make([dynamic]int, context.temp_allocator)
	}
	for ring in rings {
		for p in ring {
			append(&a.points, ([2]f64)(p))
		}
		append(&a.ring_ends, len(a.points))
	}
	clip_on_axis(&a, &b, kind, 0, 10, 0)
	clip_on_axis(&b, &a, kind, 0, 10, 1)
	pairs := make([][][2]i32, len(a.ring_ends), context.temp_allocator)
	from := 0
	for to, i in a.ring_ends {
		pairs[i] = make([][2]i32, to - from, context.temp_allocator)
		for p, j in a.points[from:to] {
			pairs[i][j] = {support.saturating_cast(i32, p[0]), support.saturating_cast(i32, p[1])}
		}
		from = to
	}
	return pairs
}

expect_rings :: proc(t: ^testing.T, got, want: [][][2]i32, loc := #caller_location) {
	equal := len(got) == len(want)
	for i in 0 ..< min(len(got), len(want)) {
		equal = equal && slice.equal(got[i], want[i])
	}
	testing.expectf(t, equal, "%v != %v", got, want, loc = loc)
}

// Checks a ring's points.
expect_ring :: proc(t: ^testing.T, got: [][2]i16, want: [][2]i16, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, want), "%v != %v", got, want, loc = loc)
}

// One ring of `points`.
one_ring :: proc(points: [][2]i16) -> mln_style.Tile_Feature_Geometry_Collection {
	rings := make([dynamic]mln_style.Geometry_Coordinates)
	append(&rings, slice.clone_to_dynamic(points))
	return {rings = rings}
}

// A feature of a line of `coords` without properties.
line_feature :: proc(coords: [][2]i16, id: mln_style.Identifier) -> Geo_Json_Feature {
	return {
		geometry = geo_types.Geometry(i16)(geo_types.line_string_from_iter(coords)),
		properties = mln_style.shared_property_map_create({}),
		id = id,
		destroy_p = mln_style.shared_property_map_release,
	}
}

// An ancestor of tile data that are `features`. Takes ownership of what
// `features` own.
ancestor_of :: proc(features: []Geo_Json_Feature) -> ^Ancestor {
	shared := shared_geo_json_features_create(slice.clone_to_dynamic(features))
	return support.arc_create(ancestor_make(shared), ancestor_destroy)
}

// The layer `name` that `cut` takes from `ancestor`: a new strong reference, or
// nil after a failed check.
cut_layer_of :: proc(
	t: ^testing.T,
	ancestor: ^Ancestor,
	cut: Cut,
	name: string,
	loc := #caller_location,
) -> ^Cut_Layer {
	data := cut_data_make(support.arc_clone(ancestor), cut)
	defer cut_data_destroy(&data)
	layer, err := cut_data_layer(&data, name)
	testing.expect(t, err == nil && layer != nil, loc = loc)
	return layer
}

@(test)
tile__cut__tests__a_tile_finds_its_place_in_an_ancestor :: proc(t: ^testing.T) {
	testkit.begin(t)
	cut, deeper := cut_of(mln_style.canonical_tile_id_make(16, 4 * 10 + 3, 4 * 20 + 1), 14)
	testing.expect(t, deeper && cut == Cut{dz = 2, x = 3, y = 1})
	_, deeper = cut_of(mln_style.canonical_tile_id_make(14, 10, 20), 14)
	testing.expect(t, !deeper)
}

@(test)
tile__cut__tests__the_buffer_is_128_units_of_the_layer_or_a_32nd_of_the_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	extent := i64(mln_style.EXTENT)
	testing.expect_value(t, buffer(4096), extent / 32)
	testing.expect_value(t, buffer(8192), extent / 32)
	testing.expect_value(t, buffer(1024), extent / 8)
}

@(test)
tile__cut__tests__a_cut_reaches_its_buffer_in_the_ancestor :: proc(t: ^testing.T) {
	testkit.begin(t)
	quarter := i64(mln_style.EXTENT) / 4
	reach := cut_reach(Cut{dz = 2, x = 1, y = 0}, 256)
	testing.expect_value(t, reach, Cut_Bounds{min = {quarter - 64, -64}, max = {2 * quarter + 64, quarter + 64}})
}

@(test)
tile__cut__tests__a_line_through_the_tile_keeps_its_middle :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rings(t, clip(.Line_String, {{{-5, 5}, {15, 5}}}), {{{0, 5}, {10, 5}}})
}

@(test)
tile__cut__tests__a_line_leaving_and_coming_back_splits :: proc(t: ^testing.T) {
	testkit.begin(t)
	parts := clip(.Line_String, {{{2, 2}, {2, 20}, {8, 20}, {8, 2}}})
	expect_rings(t, parts, {{{2, 2}, {2, 10}}, {{8, 10}, {8, 2}}})
}

@(test)
tile__cut__tests__a_ring_around_the_tile_becomes_its_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	ring := clip(.Polygon, {{{-5, -5}, {15, -5}, {15, 15}, {-5, 15}, {-5, -5}}})
	expect_rings(t, ring, {{{10, 0}, {10, 10}, {0, 10}, {0, 0}, {10, 0}}})
}

@(test)
tile__cut__tests__each_point_inside_is_a_geometry_of_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := clip(.Point, {{{1, 1}, {20, 1}, {9, 9}}})
	expect_rings(t, points, {{{1, 1}}, {{9, 9}}})
}

@(test)
tile__cut__tests__a_cut_scales_and_moves_its_part_of_the_ancestor :: proc(t: ^testing.T) {
	testkit.begin(t)
	half := i16(mln_style.EXTENT / 2)
	cut := Cut {
		dz = 1,
		x  = 1,
		y  = 1,
	}
	line := one_ring({{half + 10, half + 20}, {half + 30, half + 20}})
	defer mln_style.tile_feature_geometry_collection_destroy(&line)
	geometry, err := cut_geometry(cut, .Line_String, &line, 4096)
	if !testing.expect(t, err == nil && len(geometry.rings) > 0) {
		return
	}
	expect_ring(t, geometry.rings[0][:], {{20, 40}, {60, 40}})
	elsewhere := one_ring({{10, 10}, {30, 10}})
	defer mln_style.tile_feature_geometry_collection_destroy(&elsewhere)
	outside, outside_err := cut_geometry(cut, .Line_String, &elsewhere, 4096)
	testing.expect(t, outside_err == nil && len(outside.rings) == 0)
}

@(test)
tile__cut__tests__cutting_a_line_interpolates_heights_at_the_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	line := one_ring({{4000, 100}, {4448, 100}})
	defer mln_style.tile_feature_geometry_collection_destroy(&line)
	err := mln_style.tile_feature_geometry_collection_set_heights(
		&line,
		{mode = .Ground, meters = slice.clone_to_dynamic([]f32{-5, 15})},
	)
	testing.expect(t, err == nil)
	cut := Cut {
		dz = 1,
		x  = 0,
		y  = 0,
	}
	part, part_err := cut_geometry(cut, .Line_String, &line, 4096)
	if !testing.expect(t, part_err == nil && len(part.rings) == 1 && part.heights != nil) {
		return
	}
	expect_ring(t, part.rings[0][:], {{8000, 200}, {8448, 200}})
	testing.expect_value(t, part.heights.mode, mln_style.Height_Mode.Ground)
	testing.expectf(t, slice.equal(part.heights.meters[:], []f32{-5, 5}), "%v", part.heights.meters)
}

@(test)
tile__cut__tests__the_tiles_cut_from_an_ancestor_share_its_decoded_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	half, quarter := i16(mln_style.EXTENT / 2), i16(mln_style.EXTENT / 4)
	road := line_feature({{half - 100, quarter}, {half + 100, quarter}}, u64(1))
	ancestor := ancestor_of({road})
	defer support.arc_release(ancestor)
	decoded, decoded_err := ancestor_layer(ancestor, "roads")
	defer support.arc_release(decoded)
	if !testing.expect(t, decoded_err == nil && decoded != nil) {
		return
	}
	west := cut_layer_of(t, ancestor, Cut{dz = 1, x = 0, y = 0}, "roads")
	defer support.arc_release(west)
	east := cut_layer_of(t, ancestor, Cut{dz = 1, x = 1, y = 0}, "roads")
	defer support.arc_release(east)
	if west == nil || east == nil {
		return
	}

	again, again_err := ancestor_layer(ancestor, "roads")
	defer support.arc_release(again)
	testing.expect(t, again_err == nil)
	testing.expect(t, decoded == again, "decoded once")
	testing.expect(t, west.ancestor == east.ancestor)
	if !testing.expect(t, len(west.ancestor_indices) > 0) {
		return
	}
	extent := i16(mln_style.EXTENT)
	geometry := cut_layer_geometry(west, 0)
	if !testing.expect(t, len(geometry.rings) > 0) {
		return
	}
	expect_ring(t, geometry.rings[0][:], {{extent - 200, half}, {extent + 200, half}})
}

@(test)
tile__cut__tests__a_cut_layer_holds_its_features_whole_and_finds_those_near_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	half := i16(mln_style.EXTENT / 2)
	road :: proc(id: u64, x: i16) -> Geo_Json_Feature {
		return line_feature({{x, 100}, {x + 100, 100}}, id)
	}
	// In the cut tile; past its buffer but within 500 units; further.
	ancestor := ancestor_of({road(0, 100), road(1, half + 300), road(2, half + 1000)})
	defer support.arc_release(ancestor)
	layer := cut_layer_of(t, ancestor, Cut{dz = 1, x = 0, y = 0}, "roads")
	defer support.arc_release(layer)
	if layer == nil {
		return
	}
	uncut := Uncut {
		layer = layer,
	}

	geometry := uncut_geometry(uncut, 0)
	if !testing.expect(t, geometry != nil && len(geometry.rings) > 0) {
		return
	}
	expect_ring(t, geometry.rings[0][:], {{100, 100}, {200, 100}})
	ends, has_ends := uncut_first_ring_ends(uncut, 0)
	testing.expect(t, has_ends)
	testing.expect_value(t, ends, [2][2]i16{{100, 100}, {200, 100}})
	near := make([dynamic]mln_style.Identifier, context.temp_allocator)
	it := uncut_nearby(uncut, 1000)
	for feature_ in uncut_nearby_next(&it) {
		feature := feature_
		append(&near, mln_style.geometry_tile_feature_id(&feature.geometry_tile_feature, context.temp_allocator))
	}
	one := mln_style.Identifier(u64(1))
	testing.expectf(t, len(near) == 1 && mln_style.identifier_equal(&near[0], &one), "%v", near)
	testing.expect_value(t, uncut_to_cut(uncut, {f64(half), 10.0}), [2]f64{f64(mln_style.EXTENT), 20.0})
}

@(test)
tile__cut__tests__a_cut_layer_holds_whole_the_polygons_under_two_tiles_across :: proc(t: ^testing.T) {
	testkit.begin(t)
	square :: proc(x, y, width, depth: i16) -> geo_types.Polygon(i16) {
		return geo_types.polygon_make(
			geo_types.line_string_from_iter(
				[][2]i16{{x, y}, {x + width, y}, {x + width, y + depth}, {x, y + depth}, {x, y}},
			),
			nil,
		)
	}
	half, extent := i16(mln_style.EXTENT / 2), i16(mln_style.EXTENT)
	// Tiles half as wide as the ancestor: a square across the edge
	// between the two at the top, a band as wide as both, and a square
	// in the tile below them.
	across := square(half - 200, 1000, 700, 700)
	polygons := slice.clone_to_dynamic(
		[]geo_types.Polygon(i16){across, square(0, 3000, extent, 500), square(7000, 7000, 500, 500)},
	)
	buildings := Geo_Json_Feature {
		geometry   = geo_types.Geometry(i16)(geo_types.Multi_Polygon(i16){polygons}),
		properties = mln_style.shared_property_map_create({}),
		id         = mln_style.Identifier_Null{},
		destroy_p  = mln_style.shared_property_map_release,
	}
	river := Geo_Json_Feature {
		geometry   = geo_types.Geometry(i16)(
			geo_types.line_string_from_iter([][2]i16{{half - 200, 100}, {half + 500, 100}}),
		),
		properties = support.arc_clone(buildings.properties),
		id         = mln_style.Identifier_Null{},
		destroy_p  = mln_style.shared_property_map_release,
	}
	ancestor := ancestor_of({buildings, river})
	defer support.arc_release(ancestor)
	ring :: proc(x: i16) -> [5][2]i16 {
		return {{x, 2000}, {x + 1400, 2000}, {x + 1400, 3400}, {x, 3400}, {x, 2000}}
	}

	west := cut_layer_of(t, ancestor, Cut{dz = 1, x = 0, y = 0}, "any")
	defer support.arc_release(west)
	east := cut_layer_of(t, ancestor, Cut{dz = 1, x = 1, y = 0}, "any")
	defer support.arc_release(east)
	if west == nil || east == nil {
		return
	}
	if !testing.expect_value(t, len(west.ancestor_indices), 2) {
		return
	}
	buildings_, river_ := 0, 1
	whole_ := cut_layer_whole_polygons(west, buildings_)
	if !testing.expect(t, whole_ != nil) {
		return
	}
	whole := whole_.rings[:]
	own := cut_layer_geometry(west, buildings_).rings[:]
	// The square, all of it, where the tile's own part ends at its
	// buffer; the band, cut there; and nothing of the square below.
	if !testing.expect_value(t, len(whole), 2) || !testing.expect(t, len(own) >= 2) {
		return
	}
	west_ring := ring(extent - 400)
	expect_ring(t, whole[0][:], west_ring[:])
	testing.expect(t, !slice.equal(whole[0][:], own[0][:]))
	expect_ring(t, whole[1][:], own[1][:])
	// The same square in the tile beside it.
	east_whole := cut_layer_whole_polygons(east, 0)
	if !testing.expect(t, east_whole != nil && len(east_whole.rings) > 0) {
		return
	}
	east_ring := ring(-400)
	expect_ring(t, east_whole.rings[0][:], east_ring[:])
	testing.expect(t, cut_layer_whole_polygons(west, river_) == nil)
}

@(test)
tile__cut__tests__a_cut_mvt_layer_groups_features_by_geometry_type_and_tags :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := mln_wire.shared_bytes_create(slice.clone_to_dynamic(mvt_bytes()))
	ancestor := support.arc_create(ancestor_make(mvt_tile_create(shared)), ancestor_destroy)
	defer support.arc_release(ancestor)
	cut, _ := cut_of(mln_style.canonical_tile_id_make(1, 0, 0), 0)
	layer := Tile_Layer(cut_layer_of(t, ancestor, cut, "admin"))
	defer tile_layer_destroy(&layer)
	keys := []string{"admin_level", "disputed"}
	groups, ok := tile_layer_group_features(&layer, keys)
	defer feature_groups_destroy(&groups)
	if !testing.expect(t, ok, "admin cut layer groups") {
		return
	}
	testing.expect_value(t, groups.len, tile_layer_len(&layer))
	testing.expect(t, len(groups.first) < tile_layer_len(&layer))
	for first, group in groups.first {
		first_feature, first_err := tile_layer_feature(&layer, first)
		testing.expect(t, first_err == nil)
		a := &first_feature.geometry_tile_feature
		for member in groups.members.items[groups.offsets[group]:groups.offsets[group + 1]] {
			feature, err := tile_layer_feature(&layer, int(member))
			testing.expect(t, err == nil)
			b := &feature.geometry_tile_feature
			testing.expect_value(
				t,
				mln_style.geometry_tile_feature_feature_type(b),
				mln_style.geometry_tile_feature_feature_type(a),
			)
			for key in keys {
				a_value, a_ok := mln_style.geometry_tile_feature_value_ref(a, key)
				b_value, b_ok := mln_style.geometry_tile_feature_value_ref(b, key)
				testing.expect_value(t, b_ok, a_ok)
				testing.expect_value(t, fmt.tprint(b_value), fmt.tprint(a_value))
			}
		}
	}
}

// The buffer of a wide layer is a 32nd of it, rounded, and a layer of no units
// has the buffer of one. A point on the bounds is inside them.
@(test)
port__tile__cut__the_buffer_rounds_and_bounds_are_inside :: proc(t: ^testing.T) {
	testkit.begin(t)
	extent := i64(mln_style.EXTENT)
	testing.expect_value(t, buffer(4111), 128 * extent / 4111)
	testing.expect_value(t, buffer(4112), 129 * extent / 4112)
	testing.expect_value(t, buffer(1), 128 * extent)
	testing.expect_value(t, buffer(0), 128 * extent)
	points := clip(.Point, {{{0, 0}, {10, 10}, {0, 10}, {-1, 5}, {5, 11}}})
	expect_rings(t, points, {{{0, 0}}, {{10, 10}}, {{0, 10}}})
}

// A null property is no value to an expression where the tile is cut, though the
// properties hold it; an uncut feature has it, as its source gave it.
@(test)
port__tile__cut__a_null_property_has_no_value_once_cut :: proc(t: ^testing.T) {
	testkit.begin(t)
	road := line_feature({{100, 100}, {200, 100}}, u64(1))
	support.arc_release(road.properties)
	properties := mln_style.value_object_make()
	mln_style.sorted_map_insert(&properties, strings.clone("none"), mln_style.Feature_Value_Null{})
	mln_style.sorted_map_insert(&properties, strings.clone("lanes"), mln_style.Feature_Value(u64(2)))
	road.properties = mln_style.shared_property_map_create(properties)
	ancestor := ancestor_of({road})
	defer support.arc_release(ancestor)
	whole, _, whole_err := tile_tile_data_layer(&ancestor.data, "roads")
	defer tile_layer_destroy(&whole)
	testing.expect(t, whole_err == nil)
	testing.expect_value(t, tile_layer_extent(&whole), u32(mln_style.EXTENT))
	cut_ := Tile_Layer(cut_layer_of(t, ancestor, Cut{dz = 1, x = 0, y = 0}, "roads"))
	defer tile_layer_destroy(&cut_)
	testing.expect_value(t, tile_layer_extent(&cut_), u32(mln_style.EXTENT))
	for layer in ([2]^Tile_Layer{&whole, &cut_}) {
		feature, err := tile_layer_feature(layer, 0)
		defer tile_data_feature_destroy(&feature)
		if !testing.expect(t, err == nil) {
			return
		}
		view := &feature.geometry_tile_feature
		testing.expect_value(t, mln_style.sorted_map_len(mln_style.geometry_tile_feature_properties(view)), 2)
		lanes, _ := mln_style.geometry_tile_feature_value_ref(view, "lanes")
		testing.expect(t, (lanes.(u64) or_else 0) == 2)
		none, ok := mln_style.geometry_tile_feature_value_ref(view, "none")
		_, is_null := none.(mln_style.Value_Ref_Null)
		testing.expect_value(t, ok, layer == &whole)
		testing.expect(t, is_null)
	}
}
