#+test
#+private file
package mln_engine

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import buffa "mln:third_party/buffa"
import fast_mvt "mln:third_party/fast_mvt"
import geo_types "mln:third_party/geo_types"

ring :: proc(points: [][2]i16) -> mln_style.Geometry_Coordinates {
	coordinates := make(mln_style.Geometry_Coordinates, 0, len(points))
	append(&coordinates, ..points)
	return coordinates
}

// Free it with `mln_style.tile_feature_geometry_collection_destroy`.
collection :: proc(rings: [][][2]i16) -> mln_style.Tile_Feature_Geometry_Collection {
	all := make([dynamic]mln_style.Geometry_Coordinates, 0, len(rings))
	for r in rings {
		append(&all, ring(r))
	}
	return {rings = all}
}

// A polygon's outer ring and hole count. The ring lives in temp memory.
Fixed_Polygons_Result :: struct {
	ring:       [][2]i16,
	hole_count: int,
}

// The (outer ring, hole count) of each polygon, with every ring
// closed and wound as `fixup_polygons` promises. In temp memory.
fixed_polygons :: proc(t: ^testing.T, rings: [][][2]i16, loc := #caller_location) -> []Fixed_Polygons_Result {
	unfixed := collection(rings)
	defer mln_style.tile_feature_geometry_collection_destroy(&unfixed)
	fixed := fixup_polygons(&unfixed)
	defer mln_style.tile_feature_geometry_collection_destroy(&fixed)
	polygons := mln_style.classify_rings(&fixed)
	defer {
		support.destroy_all(polygons[:], mln_style.tile_feature_geometry_collection_destroy)
		delete(polygons, context.allocator)
	}
	result := make([dynamic]Fixed_Polygons_Result, 0, len(polygons), context.temp_allocator)
	for polygon in polygons {
		for r, i in polygon.rings {
			closed := len(r) == 0 || r[0] == r[len(r) - 1]
			testing.expectf(t, closed, "%v", r, loc = loc)
			testing.expectf(t, (mln_style.signed_area(r[:]) > 0.0) == (i == 0), "%v", r, loc = loc)
		}
		append(
			&result,
			Fixed_Polygons_Result {
				ring = slice.clone(polygon.rings[0][:], context.temp_allocator),
				hole_count = len(polygon.rings) - 1,
			},
		)
	}
	return result[:]
}

@(test)
tile__geometry_tile_data__tests__fixup_polygons_rewinds_rings :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Two outer rings wound opposite ways, and a hole wound as its
	// outer ring is.
	polygons := fixed_polygons(
		t,
		{
			{{0, 0}, {0, 40}, {40, 40}, {40, 0}, {0, 0}},
			{{10, 10}, {10, 20}, {20, 20}, {20, 10}, {10, 10}},
			{{50, 0}, {90, 0}, {90, 40}, {50, 40}, {50, 0}},
		},
	)
	testing.expect_value(t, len(polygons), 2)
	holes := make([dynamic]int, context.temp_allocator)
	for polygon in polygons {
		append(&holes, polygon.hole_count)
	}
	support.sort_unstable(holes[:])
	testing.expectf(t, slice.equal(holes[:], []int{0, 1}), "%v", holes)
}

@(test)
tile__geometry_tile_data__tests__fixup_polygons_splits_a_self_intersecting_ring :: proc(t: ^testing.T) {
	testkit.begin(t)
	polygons := fixed_polygons(t, {{{0, 0}, {20, 20}, {20, 0}, {0, 20}, {0, 0}}})
	testing.expect_value(t, len(polygons), 2)
	for polygon in polygons {
		outer, holes := polygon.ring, polygon.hole_count
		testing.expect_value(t, holes, 0)
		testing.expectf(t, len(outer) == 4, "a closed triangle: %v", outer)
		// Twice the triangle's area.
		testing.expect_value(t, mln_style.signed_area(outer), 200.0)
	}
}

@(test)
tile__geometry_tile_data__tests__limit_holes_keeps_the_largest_holes_in_any_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	outer := [][2]i16{{0, 0}, {0, 40}, {40, 40}, {40, 0}, {0, 0}}
	small := [][2]i16{{30, 30}, {32, 30}, {32, 32}, {30, 30}}
	large := [][2]i16{{10, 10}, {20, 10}, {20, 20}, {10, 10}}
	for rings in ([][][][2]i16{{outer, small, large}, {outer, large, small}}) {
		polygon := collection(rings)
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		limit_holes(&polygon, 1)
		testing.expect_value(t, len(polygon.rings), 2)
		testing.expect_value(t, [2]i16{polygon.rings[0][0].x, polygon.rings[1][0].x}, [2]i16{0, 10})
	}
}

@(test)
tile__geometry_tile_data__tests__limit_holes_compares_the_areas_of_holes_wound_either_way :: proc(t: ^testing.T) {
	testkit.begin(t)
	// real world polygon with interior rings with negative areas
	// that need to be sorted in `limit_holes` by comparing absolute
	// area not signed
	polygon := collection(
		{
			{
				{7336, -248},
				{7304, -248},
				{7272, -168},
				{7176, -200},
				{7080, -136},
				{7048, -56},
				{7128, -8},
				{7176, -56},
				{7288, -56},
				{7316, 0},
				{6918, 0},
				{6904, -40},
				{6984, -72},
				{6952, -88},
				{6952, -168},
				{6888, -88},
				{6856, -88},
				{6856, -8},
				{6872, 0},
				{6170, 0},
				{6184, -40},
				{6136, -72},
				{6104, -56},
				{6132, 0},
				{6028, 0},
				{6104, -152},
				{6184, -200},
				{6206, -256},
				{6272, -256},
				{6264, -248},
				{6248, -120},
				{6280, -136},
				{6280, -232},
				{6288, -256},
				{6790, -256},
				{6792, -248},
				{6800, -256},
				{7058, -256},
				{7064, -248},
				{7096, -256},
				{7338, -256},
				{7336, -248},
			},
			{{6344, -104}, {6264, -8}, {6392, -72}, {6360, -200}, {6344, -104}},
			{{6744, -24}, {6760, -72}, {6728, -104}, {6744, -24}},
			{{6616, -104}, {6648, -88}, {6632, -72}, {6664, -56}, {6664, -120}, {6616, -104}},
		},
	)
	defer mln_style.tile_feature_geometry_collection_destroy(&polygon)

	// make a copy for later testing
	original := mln_style.tile_feature_geometry_collection_clone(&polygon)
	defer mln_style.tile_feature_geometry_collection_destroy(&original)

	testing.expect_value(t, len(polygon.rings), 4)
	testing.expect_value(t, mln_style.signed_area(polygon.rings[0][:]), 515_360.0) // exterior
	testing.expect_value(t, mln_style.signed_area(polygon.rings[1][:]), -12288.0) // biggest interior ring
	testing.expect_value(t, mln_style.signed_area(polygon.rings[2][:]), -2048.0) // smallest interior ring
	testing.expect_value(t, mln_style.signed_area(polygon.rings[3][:]), -3072.0) // second largest interior ring

	limit_holes(&polygon, 2)

	// output: polygon 1 has 1 exterior, 2 interior
	testing.expect_value(t, len(polygon.rings), 3)

	// ensure we've kept the exterior ring
	testing.expect(t, slice.equal(original.rings[0][:], polygon.rings[0][:]))

	// ensure we've kept the two largest interior rings, in either order
	contains :: proc(rings: []mln_style.Geometry_Coordinates, wanted: mln_style.Geometry_Coordinates) -> bool {
		for r in rings {
			if slice.equal(r[:], wanted[:]) {
				return true
			}
		}
		return false
	}
	testing.expect(t, contains(polygon.rings[1:], original.rings[1]))
	testing.expect(t, contains(polygon.rings[1:], original.rings[3]))
}

// The tests below cover `convert_feature` and the feature and error types it
// deals in (tile_feature.odin, tile_error.odin).

// Number ids print as the C API compares them: shortest digits, and no `+` in
// an exponent.
@(test)
port__tile__feature__ids_as_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		id:   mln_style.Identifier,
		text: string,
	}
	cases := []Case {
		{"a", "a"},
		{"1e+21", "1e+21"},
		{max(u64), "18446744073709551615"},
		{min(i64), "-9223372036854775808"},
		{f64(1.5), "1.5"},
		{f64(-3), "-3"},
		{f64(1e21), "1e21"},
		{f64(-1.5e300), "-1.5e300"},
		{f64(1.5e-7), "1.5e-7"},
		{math.nan_f64(), "NaN"},
	}
	for &c in cases {
		text, ok := feature_id_to_string(&c.id)
		defer delete(text)
		testing.expectf(t, ok && text == c.text, "got %q, want %q", text, c.text)
	}
	none: mln_style.Identifier = mln_style.Identifier_Null{}
	_, ok := feature_id_to_string(&none)
	testing.expect(t, !ok)
}

@(test)
port__tile__feature__numbers_as_f64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	numbers := []mln_style.Feature_Value{u64(3), i64(-3), f64(0.5)}
	want := []f64{3, -3, 0.5}
	for &number, i in numbers {
		f, ok := numeric_value_f64(&number)
		testing.expect(t, ok && f == want[i])
	}
	others := []mln_style.Feature_Value{true, "3", mln_style.Feature_Value_Null{}}
	for &other in others {
		_, ok := numeric_value_f64(&other)
		testing.expect(t, !ok)
	}
}

// A `Property_Map` of one string member.
properties_of :: proc(key, value: string) -> mln_style.Property_Map {
	properties := mln_style.value_object_make()
	mln_style.sorted_map_insert(&properties, strings.clone(key), mln_style.Feature_Value(strings.clone(value)))
	return properties
}

// A copy owns all it holds and equals its original until a field differs, and
// the GeoJSON base keeps the geometry, properties and id.
@(test)
port__tile__feature__copies_and_compares_every_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := make([dynamic]geo_types.Point(f64))
	append(&points, geo_types.point_make(f64(1), 2))
	feature_ := tile_feature_from_feature(
		{
			geometry = geo_types.Geometry(f64)(geo_types.Multi_Point(f64){points}),
			properties = properties_of("name", "x"),
			id = strings.clone("id"),
		},
	)
	defer tile_feature_destroy(&feature_)
	feature_.source = strings.clone("source")
	feature_.source_layer = strings.clone("source layer")
	feature_.layer = strings.clone("layer")
	mln_style.sorted_map_insert(&feature_.state, strings.clone("hover"), mln_style.Feature_Value(true))

	copied := tile_feature_clone(&feature_)
	defer tile_feature_destroy(&copied)
	testing.expect(t, tile_feature_equal(&feature_, &copied))
	delete(copied.layer)
	copied.layer = strings.clone("other")
	testing.expect(t, !tile_feature_equal(&feature_, &copied))

	base := tile_feature_to_geojson_feature(&feature_)
	defer mln_style.feature_destroy(&base)
	back := tile_feature_from_feature(
		mln_style.feature_clone(
			&base,
			proc(properties: ^mln_style.Property_Map, allocator: runtime.Allocator) -> mln_style.Property_Map {
				return mln_style.value_object_clone(properties, allocator)
			},
		),
	)
	defer tile_feature_destroy(&back)
	testing.expect(t, !tile_feature_equal(&feature_, &back))
	testing.expect_value(t, back.source, "")
	bare := tile_feature_clone(&feature_)
	defer tile_feature_destroy(&bare)
	delete(bare.source)
	delete(bare.source_layer)
	delete(bare.layer)
	bare.source, bare.source_layer, bare.layer = "", "", ""
	mln_style.sorted_map_clear(&bare.state)
	testing.expect(t, tile_feature_equal(&bare, &back))

	// A second destroy does nothing.
	tile_feature_destroy(&bare)
}

@(test)
port__tile__error__texts :: proc(t: ^testing.T) {
	testkit.begin(t)
	text :: proc(err: Tile_Error) -> string {
		b := strings.builder_make(context.temp_allocator)
		tile_error_format(&b, err)
		return strings.to_string(b)
	}
	testing.expect_value(t, text(tile_error_out_of_range(3, 2)), "index 3 is out of range for 2 elements")
	testing.expect_value(t, text(tile_error_geometry("bad ring")), "bad ring")
	mvt := Tile_Error(fast_mvt.Mvt_Error(fast_mvt.Mvt_Error_Invalid_Extent{}))
	testing.expect_value(t, text(mvt), "invalid extent 0")
	testing.expect(t, Tile_Error(fast_mvt.Mvt_Error(nil)) == nil)
	testing.expect(t, Tile_Error(mln_style.Out_Of_Range(nil)) == nil)
	testing.expect(t, error_from_tile_error(nil) == nil)
	err := error_from_tile_error(mvt)
	testing.expect_value(t, err.kind, mln_style.Error_Kind.Failed)
	testing.expect_value(t, err.message, "invalid extent 0")
	tile_error_destroy(&mvt)
	testing.expect(t, mvt == nil)
}

// `Tile_Error` shares its nil with what it wraps: every error of theirs, however
// small its payload, is still one.
@(test)
port__tile__error__every_wrapped_error_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	mvt_errors := [?]fast_mvt.Mvt_Error {
		fast_mvt.Mvt_Error_Decode(buffa.Decode_Error_Unexpected_Eof{}),
		fast_mvt.Mvt_Error_Missing_Layer_Name{},
		fast_mvt.Mvt_Error_Invalid_Extent{},
		fast_mvt.Mvt_Error_Unsupported_Version{},
		fast_mvt.Mvt_Error_Invalid_Tags_Length(0),
		fast_mvt.Mvt_Error_Invalid_Key_Index(0),
		fast_mvt.Mvt_Error_Invalid_Value_Index(0),
		fast_mvt.Mvt_Error_Invalid_Geometry{},
	}
	for mvt_error, i in mvt_errors {
		err: Tile_Error = mvt_error
		testing.expectf(t, err != nil, "the MVT error %d", i)
	}
	testing.expect(t, tile_error_geometry("") != nil)
	testing.expect(t, tile_error_out_of_range(0, 0) != nil)
}

// A feature with no properties and no id, whose rings are the caller's.
Bare_Feature :: struct {
	geometry_tile_feature: mln_style.Geometry_Tile_Feature,
	properties:            mln_style.Property_Map, // Owned.
}

@(rodata)
bare_feature_vtable := mln_style.Geometry_Tile_Feature_VTable {
	feature_type = proc(f: ^mln_style.Geometry_Tile_Feature) -> mln_style.Feature_Type {return .Point},
	value_ref = proc(f: ^mln_style.Geometry_Tile_Feature, key: string) -> (value: mln_style.Value_Ref, ok: bool) {
		return {}, false
	},
	properties = proc(f: ^mln_style.Geometry_Tile_Feature) -> ^mln_style.Property_Map {
		return &container_of(f, Bare_Feature, "geometry_tile_feature").properties
	},
	id = proc(f: ^mln_style.Geometry_Tile_Feature, allocator: runtime.Allocator) -> mln_style.Identifier {
		return strings.clone("id", allocator)
	},
}

@(test)
port__tile__geometry_tile_data__convert_feature_keeps_properties_and_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_feature := Bare_Feature {
		geometry_tile_feature = {vtable = &bare_feature_vtable},
		properties = properties_of("name", "x"),
	}
	defer mln_style.sorted_map_destroy(&tile_feature.properties)
	rings := mln_style.tile_feature_geometry_collection_make()
	defer mln_style.tile_feature_geometry_collection_destroy(&rings)
	tile := mln_style.canonical_tile_id_make(0, 0, 0)

	// A point feature without rings.
	_, err := convert_feature(&tile_feature.geometry_tile_feature, &rings, tile, &mln_style.mercator)
	_, out_of_range := err.(mln_style.Out_Of_Range)
	testing.expect(t, out_of_range)

	ring := make(mln_style.Geometry_Coordinates)
	append(&ring, [2]i16{4096, 4096})
	append(&rings.rings, ring)
	converted, ok_err := convert_feature(&tile_feature.geometry_tile_feature, &rings, tile, &mln_style.mercator)
	defer mln_style.feature_destroy(&converted)
	testing.expect(t, ok_err == nil)
	point, ok := converted.geometry.?.(geo_types.Point(f64))
	testing.expect(t, ok)
	testkit.expect_abs_diff_eq(t, point.coord.x, 0.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, point.coord.y, 0.0, epsilon = 1e-9)
	testing.expect(
		t,
		mln_style.sorted_map_equal(&converted.properties, &tile_feature.properties, mln_style.feature_value_equal),
	)
	testing.expect_value(t, converted.id.(string), "id")
}

// The tests below check tile ranges and ids, geometries and DEMs against the
// oracle, over the cases of testdata/engine-tile-01/tile.txt (README.md there).

// The words of a case's line, read in turn.
Words :: struct {
	t:    ^testing.T,
	line: string,
	rest: string,
}

next_word :: proc(w: ^Words) -> string {
	word, rest, _ := support.split_once(w.rest, " ")
	w.rest = rest
	return word
}

next_int :: proc(w: ^Words) -> i64 {
	value, ok := support.parse_int(i64, next_word(w))
	testing.expectf(w.t, ok, "a number in %q", w.line)
	return value
}

next_hex :: proc(w: ^Words) -> u64 {
	value, ok := support.parse_int_radix(u64, next_word(w), 16)
	testing.expectf(w.t, ok, "hexadecimal digits in %q", w.line)
	return value
}

next_f64 :: proc(w: ^Words) -> f64 {
	return transmute(f64)next_hex(w)
}

next_f32 :: proc(w: ^Words) -> f32 {
	return transmute(f32)u32(next_hex(w))
}

next_box :: proc(w: ^Words) -> mln_style.World_Box {
	min_x, min_y := next_f64(w), next_f64(w)
	max_x, max_y := next_f64(w), next_f64(w)
	return {min = {min_x, min_y}, max = {max_x, max_y}}
}

// Free it with `mln_style.tile_feature_geometry_collection_destroy`.
next_rings :: proc(w: ^Words) -> mln_style.Tile_Feature_Geometry_Collection {
	rings := mln_style.tile_feature_geometry_collection_make()
	count := next_int(w)
	for _ in 0 ..< count {
		ring := make(mln_style.Geometry_Coordinates)
		points := next_int(w)
		for _ in 0 ..< points {
			x, y := i16(next_int(w)), i16(next_int(w))
			append(&ring, [2]i16{x, y})
		}
		append(&rings.rings, ring)
	}
	return rings
}

// Calls `check` with each case of `kind`, after its kind, and expects `least`
// cases or more. `check` returns the results, in temp memory, as the file
// writes them.
each_case :: proc(t: ^testing.T, kind: string, least: int, check: proc(w: ^Words) -> string) {
	path := testkit.package_file("testdata/engine-tile-01/tile.txt")
	data, err := os.read_entire_file(path, context.allocator)
	defer delete(data)
	if err != nil {
		testing.fail_now(t, path)
	}
	count := 0
	rest := string(data)
	for line in support.lines_next(&rest) {
		word, inputs_and_results, _ := support.split_once(line, " ")
		if word != kind {
			continue
		}
		inputs, results, _ := support.split_once(inputs_and_results, " | ")
		w := Words{t, line, inputs}
		got := check(&w)
		testing.expectf(t, testkit.golden_text(got, results), "%s:\n  got %s", line, got)
		count += 1
	}
	testing.expectf(t, count >= least, "%d cases", count)
}

HASH_SEED :: u64(0xcbf2_9ce4_8422_2325)

// FNV-1a over the bytes of `v`, least first.
hash_ :: proc(h: ^u64, v: u64) {
	for i in uint(0) ..< 8 {
		h^ = (h^ ~ ((v >> (8 * i)) & 0xff)) * 0x0000_0100_0000_01b3
	}
}

// The oracle's worlds: Mercator, the identity, which doesn't wrap, and one
// that wraps and whose lower half isn't valid. Free it with
// `mln_style.world_mapping_destroy`.
world_of :: proc(index: i64) -> mln_style.World_Mapping {
	crs := mln_style.crs_identity()
	switch index {
	case 0:
		mln_style.crs_destroy(&crs)
		return {}
	case 1:
	case:
		delete(crs.name, crs.name_allocator)
		crs.name = strings.clone("test:wrap-half", crs.name_allocator)
		crs.wraps = true
		crs.valid_bounds = mln_style.Crs_Bounds{mln_style.Crs_Point{-90.0, 0.0}, mln_style.Crs_Point{90.0, 90.0}}
	}
	return mln_style.world_mapping_make(support.arc_create(crs, mln_style.crs_destroy))
}

@(test)
port__tile__golden__ranges_of_world_boxes :: proc(t: ^testing.T) {
	testkit.begin(t)
	each_case(t, "range", 350, proc(w: ^Words) -> string {
		world := world_of(next_int(w))
		defer mln_style.world_mapping_destroy(&world)
		inclusive := next_int(w) == 1
		a, b := u8(next_int(w)), u8(next_int(w))
		box := next_box(w)
		range :=
			tile_range_from_world_box_inclusive_for(&world, &box, a, b) if inclusive else tile_range_from_world_box_for(&world, &box, a, b)
		hash: u64 = HASH_SEED
		out := strings.builder_make(context.temp_allocator)
		for zoom in ([11]u8{0, 1, 2, 3, 4, 5, 6, 7, 8, a, b}) {
			count := tile_range_count_at_zoom(&range, zoom)
			fmt.sbprintf(&out, "%d ", count)
			if count > 5000 || zoom > 32 {
				continue
			}
			it := tile_range_iter_at_zoom(&range, zoom)
			for id in tile_range_iter_next(&it) {
				testing.expect(w.t, tile_range_contains(&range, id))
				hash_(&hash, u64(id.z))
				hash_(&hash, u64(id.x))
				hash_(&hash, u64(id.y))
			}
			few := u32(min(u64(1) << zoom, 5))
			for x in 0 ..< few {
				for y in 0 ..< few {
					hash_(&hash, u64(tile_range_contains(&range, mln_style.canonical_tile_id_make(zoom, x, y))))
				}
			}
		}
		fmt.sbprintf(&out, "%x %d", hash, int(tile_range_is_empty(&range)))
		return strings.to_string(out)
	})
}

// Their order too: nearest the box's center first, and row by row where two
// are as near.
@(test)
port__tile__golden__unwrapped_covers_of_world_boxes :: proc(t: ^testing.T) {
	testkit.begin(t)
	each_case(t, "cover", 350, proc(w: ^Words) -> string {
		world := world_of(next_int(w))
		defer mln_style.world_mapping_destroy(&world)
		zoom := u8(next_int(w))
		box := next_box(w)
		tiles := tile_range_unwrapped_for_world_box(&world, &box, zoom)
		defer delete(tiles)
		h := HASH_SEED
		for id in tiles {
			hash_(&h, u64(i64(id.wrap)))
			hash_(&h, u64(id.canonical.z))
			hash_(&h, u64(id.canonical.x))
			hash_(&h, u64(id.canonical.y))
		}
		return fmt.tprintf("%d %x", len(tiles), h)
	})
}

@(test)
port__tile__golden__pixels_to_tile_units :: proc(t: ^testing.T) {
	testkit.begin(t)
	each_case(t, "units", 600, proc(w: ^Words) -> string {
		id := unwrapped_tile_id_make(u8(next_int(w)), 0, 0)
		pixels, zoom := next_f32(w), next_f32(w)
		return fmt.tprintf("%x", transmute(u32)unwrapped_tile_id_pixels_to_tile_units(id, pixels, zoom))
	})
}

// The procs of the three tile ids.
@(test)
port__tile__golden__tile_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	each_case(t, "ids", 200, proc(w: ^Words) -> string {
		add_canonical :: proc(h: ^u64, id: mln_style.Canonical_Tile_ID) {
			hash_(h, u64(id.z))
			hash_(h, u64(id.x))
			hash_(h, u64(id.y))
		}
		overscaled, z := u8(next_int(w)), u8(next_int(w))
		x, y := u32(next_int(w)), u32(next_int(w))
		to := u8(next_int(w))
		wrap, delta := i16(next_int(w)), i16(next_int(w))
		column, row := next_int(w), next_int(w)
		canonical := mln_style.canonical_tile_id_make(z, x, y)
		h := HASH_SEED
		data := data_tile_id_make(overscaled, canonical)
		hash_(&h, u64(data.overscaled_z))
		hash_(&h, u64(data_tile_id_overscale_factor(data)))
		hash_(&h, u64(data_tile_id_overscale_factor({overscaled_z = overscaled, canonical = canonical})))
		scaled := data_tile_id_scaled_to(data, to)
		hash_(&h, u64(scaled.overscaled_z))
		add_canonical(&h, scaled.canonical)
		hash_(&h, u64(data_tile_id_is_child_of(data, scaled)))
		hash_(&h, u64(data_tile_id_is_child_of(scaled, data)))
		id := data_tile_id_unwrap_to(data, wrap)
		shifted := overscaled_tile_id_shifted(id, delta)
		unwrapped := overscaled_tile_id_to_unwrapped(id)
		hash_(&h, u64(i64(shifted.wrap)))
		hash_(&h, u64(overscaled_tile_id_is_child_of(id, data_tile_id_unwrap_to(scaled, delta))))
		hash_(&h, u64(i64(unwrapped_tile_id_shifted(unwrapped, delta).wrap)))
		children: []Unwrapped_Tile_ID
		if z < 32 {
			all := unwrapped_tile_id_children(unwrapped)
			children = all[:]
		}
		for child in children {
			hash_(&h, u64(i64(child.wrap)))
			add_canonical(&h, child.canonical)
			hash_(&h, u64(unwrapped_tile_id_is_child_of(child, unwrapped)))
			hash_(&h, u64(unwrapped_tile_id_is_child_of(unwrapped, child)))
		}
		placed := unwrapped_tile_id_make(z, column, row)
		hash_(&h, u64(i64(placed.wrap)))
		add_canonical(&h, placed.canonical)
		others := [4]Overscaled_Tile_ID {
			data_tile_id_unwrap_to(scaled, delta),
			shifted,
			overscaled_tile_id_from_canonical_tile_id(canonical),
			id,
		}
		for other in others {
			hash_(&h, u64(i64(overscaled_tile_id_cmp(id, other))))
			hash_(&h, u64(i64(data_tile_id_cmp(overscaled_tile_id_data_id(id), overscaled_tile_id_data_id(other)))))
			hash_(&h, u64(i64(unwrapped_tile_id_cmp(unwrapped, overscaled_tile_id_to_unwrapped(other)))))
		}
		text := strings.builder_make(context.temp_allocator)
		overscaled_tile_id_format(&text, id)
		strings.write_byte(&text, ' ')
		overscaled_tile_id_format(&text, shifted)
		strings.write_byte(&text, ' ')
		data_tile_id_format(&text, data)
		strings.write_byte(&text, ' ')
		unwrapped_tile_id_format(&text, unwrapped)
		strings.write_byte(&text, ' ')
		unwrapped_tile_id_format(&text, overscaled_tile_id_to_unwrapped(shifted))
		for c in transmute([]u8)strings.to_string(text) {
			hash_(&h, u64(c))
		}
		return fmt.tprintf("%x", h)
	})
}

// The id of a valid zoom, column and row, or the error's text.
@(test)
port__tile__golden__tile_ids_from_outside :: proc(t: ^testing.T) {
	testkit.begin(t)
	each_case(t, "try", 80, proc(w: ^Words) -> string {
		overscaled, wrap := u8(next_int(w)), i16(next_int(w))
		canonical := mln_style.Canonical_Tile_ID {
			z = u8(next_int(w)),
			x = u32(next_int(w)),
			y = u32(next_int(w)),
		}
		out := strings.builder_make(context.temp_allocator)
		if made, err := overscaled_tile_id_try_make(overscaled, wrap, canonical); err != nil {
			mln_style.error_format(&out, err)
		} else {
			overscaled_tile_id_format(&out, made)
		}
		return strings.to_string(out)
	})
}

// The rings kept, in their order: those of one area stay in the order that the
// oracle's selection leaves them in.
@(test)
port__tile__golden__limit_holes :: proc(t: ^testing.T) {
	testkit.begin(t)
	each_case(t, "holes", 120, proc(w: ^Words) -> string {
		most := u32(next_int(w))
		polygon := next_rings(w)
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		limit_holes(&polygon, most)
		return text_of(&polygon)
	})
}

@(test)
port__tile__golden__fixup_polygons :: proc(t: ^testing.T) {
	testkit.begin(t)
	each_case(t, "fixup", 90, proc(w: ^Words) -> string {
		rings := next_rings(w)
		defer mln_style.tile_feature_geometry_collection_destroy(&rings)
		fixed := fixup_polygons(&rings)
		defer mln_style.tile_feature_geometry_collection_destroy(&fixed)
		return text_of(&fixed)
	})
}

@(test)
port__tile__golden__clip_polygon_to_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	each_case(t, "clip", 90, proc(w: ^Words) -> string {
		rings := next_rings(w)
		defer mln_style.tile_feature_geometry_collection_destroy(&rings)
		clipped := clip_polygon_to_tile(&rings)
		defer mln_style.tile_feature_geometry_collection_destroy(&clipped)
		return text_of(&clipped)
	})
}

// The text of `rings` as the file writes it, in temp memory.
text_of :: proc(rings: ^mln_style.Tile_Feature_Geometry_Collection) -> string {
	out := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&out, "%d", len(rings.rings))
	for ring in rings.rings {
		fmt.sbprintf(&out, " %d", len(ring))
		for p in ring {
			fmt.sbprintf(&out, " %d %d", p.x, p.y)
		}
	}
	return strings.to_string(out)
}

// The digits of a float's bits, every NaN's being those of the quiet NaN.
f32_digits :: proc(x: f32) -> string {
	return "7fc00000" if x != x else fmt.tprintf("%x", transmute(u32)x)
}

// Coordinates, scales and offsets that a style or an ancestor gives, and ones
// that no `i64` or finite float holds.
@(test)
port__tile__golden__samples :: proc(t: ^testing.T) {
	testkit.begin(t)
	each_case(t, "sample", 250, proc(w: ^Words) -> string {
		dim := u32(next_int(w))
		coords := Dem_Coords {
			scale  = next_f32(w),
			offset = {next_f32(w), next_f32(w)},
		}
		uv := [2]f32{next_f32(w), next_f32(w)}
		return f32_digits(sample(dim, coords, uv, proc(x, y: u32) -> f32 {
				return f32(u16((x * 2_654_435_761) ~ (y * 40_503))) * 0.1 - 1000.0
			}))
	})
}

// Which backfills of a DEM's border by two neighbours change it, and so its
// image's id, what each leaves, and the range.
@(test)
port__tile__golden__dem_backfills :: proc(t: ^testing.T) {
	testkit.begin(t)
	each_case(
		t,
		"dem",
		120,
		proc(w: ^Words) -> string {
			dim, kind := u32(next_int(w)), next_int(w)
			encoding: mln_style.Raster_Encoding
			switch kind {
			case 0:
				encoding = mln_style.Raster_Encoding_Mapbox{}
			case 1:
				encoding = mln_style.Raster_Encoding_Terrarium{}
			case:
				encoding = mln_style.Raster_Encoding_Custom {
					red_factor   = 0.3,
					green_factor = -1.7,
					blue_factor  = transmute(f32)u32(0x7f80_0000), // infinity
					base_shift   = 0.25,
				}
			}
			state := u32(next_int(w))
			// The DEM and its two neighbours.
			dems: [3]DEM_Data
			defer for &dem in dems {
				dem_data_destroy(&dem)
			}
			for &dem in dems {
				image := mln_style.bitmap_image_make(mln_style.Premultiplied, {dim, dim})
				defer mln_style.bitmap_image_destroy(&image)
				for &c in image.data {
					state = state * 1_103_515_245 + 12345
					c = u8(state >> 16) & 3
				}
				err: Maybe(string)
				dem, err = dem_data_make(&image, encoding)
				testing.expect(w.t, err == nil)
			}
			// The neighbours have borders of their own, which nothing reads.
			for d in ([4][2]i8{{-1, 0}, {0, -1}, {1, 0}, {0, 1}}) {
				dem_data_backfill_border(&dems[1], &dems[2], d.x, d.y)
				dem_data_backfill_border(&dems[2], &dems[1], d.x, d.y)
			}
			out := strings.builder_make(context.temp_allocator)
			for i in 0 ..< 3 {
				dx, dy := i8(next_int(w)), i8(next_int(w))
				before := dems[0].image_id
				changed := dem_data_backfill_border(&dems[0], &dems[1 + i / 2], dx, dy)
				testing.expect(w.t, changed == (dems[0].image_id != before))
				h := HASH_SEED
				for c in dems[0].image.premultiplied_image.data {
					hash_(&h, u64(c))
				}
				fmt.sbprintf(&out, "%d %x ", int(changed), h)
			}
			low, high := dem_data_range(&dems[0])
			fmt.sbprintf(&out, "%s %s", f32_digits(low), f32_digits(high))
			return strings.to_string(out)
		},
	)
}
