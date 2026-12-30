#+test
#+private file
package mln_engine

@(require) import "core:fmt" // feature: mlt
@(require) import "core:os" // feature: mlt
@(require) import "core:slice" // feature: mlt
@(require) import "core:strings" // feature: mlt
@(require) import "core:sync" // feature: mlt
@(require) import "core:testing" // feature: mlt
@(require) import "core:thread" // feature: mlt
@(require) import mln_style "mln:style" // feature: mlt
@(require) import "mln:support" // feature: mlt
@(require) import "mln:support/testkit" // feature: mlt
@(require) import geo_types "mln:third_party/geo_types" // feature: mlt
@(require) import mlt_core "mln:third_party/mlt_core" // feature: mlt
@(require) import mln_wire "mln:wire" // feature: mlt

when FEATURE_MLT {
	// A layer "l" with a multi-point, a polygon and a line, an 8-bit
	// integer column, and a string column the line lacks. Returns memory from
	// `allocator`; free it with `delete`.
	tile :: proc(allocator := context.allocator) -> (bytes_: [dynamic]u8, err: mlt_core.Mlt_Error) {
		layer := mlt_core.layer_writer_make("l", 2 * u32(mln_style.EXTENT), allocator) or_return
		defer mlt_core.layer_writer_destroy(&layer)
		small := mlt_core.layer_writer_add_property(&layer, "small", .I8) or_return
		name := mlt_core.layer_writer_add_property(&layer, "name", .Str) or_return
		points := [2][2]i32{{2, 4}, {6, 8}}
		ring := [3][2]i32{{0, 0}, {100, 0}, {100, 100}}
		for geometry_type, i in ([3]mlt_core.Geometry_Type{.Multi_Point, .Polygon, .Line_String}) {
			feature := mlt_core.layer_writer_feature(&layer, geometry_type)
			defer mlt_core.feature_writer_destroy(&feature)
			#partial switch geometry_type {
			case .Multi_Point:
				mlt_core.feature_writer_points(&feature, points[:]) or_return
			case .Polygon:
				mlt_core.feature_writer_exterior_ring(&feature, ring[:]) or_return
			case:
				mlt_core.feature_writer_line(&feature, points[:]) or_return
			}
			mlt_core.feature_writer_id(&feature, u64(i) + 10)
			mlt_core.feature_writer_property(&feature, small, -i8(i)) or_return
			if geometry_type != .Line_String {
				mlt_core.feature_writer_property(&feature, name, "n") or_return
			}
			mlt_core.feature_writer_finish(&feature) or_return
		}
		return mlt_core.layer_writer_encode(
			&layer,
			mlt_core.encoder_config_from_profile(mlt_core.Profile_Web(.Offline)),
			allocator,
		)
	}

	// The layer "places" that
	// `tile__mlt__tests__shared_dict_children_share_one_corpus_and_group`
	// encodes. Returns memory from `allocator`; free it with `delete`.
	places :: proc(allocator := context.allocator) -> (bytes_: [dynamic]u8, err: mlt_core.Mlt_Error) {
		layer := mlt_core.layer_writer_make("places", 4096, allocator) or_return
		defer mlt_core.layer_writer_destroy(&layer)
		name_en := mlt_core.layer_writer_add_property(&layer, "name:en", .Str) or_return
		name_fr := mlt_core.layer_writer_add_property(&layer, "name:fr", .Str) or_return
		names := [4][2]string{{"London", "Londres"}, {"Paris", "Paris"}, {"London", "Londres"}, {"Rome", "Rome"}}
		for name, i in names {
			f := mlt_core.layer_writer_feature(&layer, .Point)
			defer mlt_core.feature_writer_destroy(&f)
			mlt_core.feature_writer_points(&f, {{i32(i) * 10, 0}}) or_return
			mlt_core.feature_writer_property(&f, name_en, name[0]) or_return
			if i != 1 {
				mlt_core.feature_writer_property(&f, name_fr, name[1]) or_return
			}
			mlt_core.feature_writer_finish(&f) or_return
		}
		return mlt_core.layer_writer_encode(
			&layer,
			mlt_core.encoder_config_from_profile(mlt_core.Profile_Native(.Cellular4_G)),
			allocator,
		)
	}

	// The tile that `encode` makes; free it with `support.arc_release`. Not ok
	// after a failed check.
	encoded :: proc(
		t: ^testing.T,
		encode: proc(allocator := context.allocator) -> ([dynamic]u8, mlt_core.Mlt_Error),
		loc := #caller_location,
	) -> (
		mlt: ^Mlt_Tile,
		ok: bool,
	) {
		bytes_, err := encode()
		if !testing.expectf(t, err == nil, "encode: %v", err, loc = loc) {
			delete(bytes_)
			return
		}
		return mlt_tile_create(mln_wire.shared_bytes_create(bytes_)), true
	}

	// The fixture's tile; free it with `support.arc_release`. Not ok after a
	// failed check.
	mlt_fixture :: proc(t: ^testing.T, loc := #caller_location) -> (mlt: ^Mlt_Tile, ok: bool) {
		data := testkit.read_crate_file(
			t,
			"crates/core/engine",
			"testdata/test/fixtures/map/issue12432/0-0-0.mlt",
			loc = loc,
		) or_return
		defer delete(data)
		return mlt_tile_create(mln_wire.shared_bytes_create(slice.clone_to_dynamic(data))), true
	}

	// Checks that the feature's geometry is `line` alone.
	expect_one_line :: proc(
		t: ^testing.T,
		feature: ^Mlt_Feature,
		line: []mln_style.Geometry_Coordinate,
		loc := #caller_location,
	) {
		geometry, err := mlt_feature_geometry(feature)
		defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
		testing.expectf(t, err == nil, "geometry: %v", err, loc = loc)
		equal := len(geometry.rings) == 1 && slice.equal(geometry.rings[0][:], line)
		testing.expectf(t, equal, "%v != [%v]", geometry.rings, line, loc = loc)
	}

	// Checks the feature's value of `key`, and that it is of `want`'s type.
	expect_value :: proc(t: ^testing.T, feature: ^Mlt_Feature, key: string, want: $T, loc := #caller_location) {
		value, ok := mlt_feature_value_ref(feature, key)
		got, same_type := value.(T)
		testing.expectf(t, ok && same_type && got == want, "%s: %v != %v", key, value, want, loc = loc)
	}

	// Checks that the feature has no value of `key`.
	expect_no_value :: proc(t: ^testing.T, feature: ^Mlt_Feature, key: string, loc := #caller_location) {
		value, ok := mlt_feature_value_ref(feature, key)
		testing.expectf(t, !ok, "%s: %v", key, value, loc = loc)
	}

	// Whether the slot's layer was decoded, or failed to be.
	is_decoded :: proc(slot: ^Layer_Slot) -> bool {
		return sync.atomic_load_explicit(&slot.decoded_once.done, .Acquire)
	}

	@(test)
	tile__mlt__tests__features_read_their_columns :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The MLT encoder and decoder keep their codecs per thread.
		defer support.run_thread_destructors()
		mlt, made := encoded(t, tile)
		defer support.arc_release(mlt)
		if !made {
			return
		}
		layer, ok := mlt_tile_layer(mlt, "l")
		if !testing.expect(t, ok, "no layer l") {
			return
		}
		testing.expect_value(t, mlt_layer_name(layer), "l")
		testing.expect_value(t, mlt_layer_len(layer), 3)
		features: [3]Mlt_Feature
		for &feature, i in features {
			err: Tile_Error
			feature, err = mlt_layer_feature(layer, i)
			if !testing.expectf(t, err == nil, "feature %d: %v", i, err) {
				return
			}
		}
		multi_point, polygon, line := &features[0], &features[1], &features[2]
		_, past_the_end := mlt_layer_feature(layer, 3)
		testing.expect(t, past_the_end != nil)

		// A multi-point is a point feature, its points one line; an extent
		// of twice `mln_style.EXTENT` halves the coordinates.
		testing.expect_value(t, mlt_feature_feature_type(multi_point), mln_style.Feature_Type.Point)
		expect_one_line(t, multi_point, {{1, 2}, {3, 4}})
		id, ten := mlt_feature_id(multi_point), mln_style.Identifier(u64(10))
		testing.expectf(t, mln_style.identifier_equal(&id, &ten), "%v != 10", id)
		// Decoding closes a polygon's rings.
		testing.expect_value(t, mlt_feature_feature_type(polygon), mln_style.Feature_Type.Polygon)
		expect_one_line(t, polygon, {{0, 0}, {50, 0}, {50, 50}, {0, 0}})
		testing.expect_value(t, mlt_feature_feature_type(line), mln_style.Feature_Type.Line_String)

		// 8-bit integers read as integers. An absent value reads as none and is
		// left out of the properties.
		expect_value(t, polygon, "small", i64(-1))
		expect_value(t, polygon, "name", string("n"))
		expect_no_value(t, line, "name")
		properties := mlt_feature_properties(line)
		defer mln_style.sorted_map_destroy(&properties)
		testing.expect_value(t, len(properties.keys), 1)
		if small, has_small := mln_style.sorted_map_get(&properties, "small"); testing.expect(t, has_small) {
			value, is_int := small.(i64)
			testing.expectf(t, is_int && value == -2, "%v != -2", small^)
		}
		expect_no_value(t, line, "nothing")
	}

	// The point has an empty run in the triangle offsets, and the polygon's run comes after it.
	@(test)
	tile__mlt__tests__a_polygon_after_a_point_carries_its_triangles :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		point_then_polygon :: proc(allocator := context.allocator) -> (bytes_: [dynamic]u8, err: mlt_core.Mlt_Error) {
			layer := mlt_core.layer_writer_make("l", u32(mln_style.EXTENT), allocator) or_return
			defer mlt_core.layer_writer_destroy(&layer)
			point := mlt_core.layer_writer_feature(&layer, .Point)
			defer mlt_core.feature_writer_destroy(&point)
			mlt_core.feature_writer_points(&point, {{5, 5}}) or_return
			mlt_core.feature_writer_finish(&point) or_return
			polygon := mlt_core.layer_writer_feature(&layer, .Polygon)
			defer mlt_core.feature_writer_destroy(&polygon)
			mlt_core.feature_writer_exterior_ring(&polygon, {{0, 0}, {100, 0}, {100, 100}}) or_return
			mlt_core.feature_writer_finish(&polygon) or_return
			config := mlt_core.encoder_config_from_profile(mlt_core.Profile_Web(.Offline))
			config = mlt_core.encoder_config_with_tessellation(config, mlt_core.Tessellation_Always{})
			return mlt_core.layer_writer_encode(&layer, config, allocator)
		}
		mlt, made := encoded(t, point_then_polygon)
		defer support.arc_release(mlt)
		if !made {
			return
		}
		layer, ok := mlt_tile_layer(mlt, "l")
		if !testing.expect(t, ok, "no layer l") {
			return
		}
		polygon, err := mlt_layer_feature(layer, 1)
		testing.expectf(t, err == nil, "feature 1: %v", err)
		testing.expect_value(t, mlt_feature_feature_type(&polygon), mln_style.Feature_Type.Polygon)
		geometry, geometry_err := mlt_feature_geometry(&polygon)
		defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
		testing.expectf(t, geometry_err == nil, "geometry: %v", geometry_err)
		triangles := mln_style.tile_feature_geometry_collection_triangles(&geometry)
		testing.expectf(t, slice.equal(triangles, []u32{1, 2, 0}), "%v", triangles)
	}

	// Clones share one decoding, which threads may race to make.
	@(test)
	tile__mlt__tests__clones_share_the_decoded_layers :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		mlt, made := mlt_fixture(t)
		defer support.arc_release(mlt)
		if !made {
			return
		}
		Reader :: struct {
			tile:  ^Mlt_Tile, // Strong: the thread frees it.
			layer: ^Mlt_Layer, // Borrowed: the test's tile outlives the thread. nil: no layer.
		}
		readers: [4]Reader
		threads: [4]^thread.Thread
		for &reader, i in readers {
			reader.tile = support.arc_clone(mlt)
			threads[i] = thread.create_and_start_with_poly_data(&reader, proc(reader: ^Reader) {
				defer support.run_thread_destructors()
				defer support.arc_release(reader.tile)
				layer, _ := mlt_tile_layer(reader.tile, "admin")
				reader.layer = layer
			})
		}
		for running in threads {
			thread.join(running)
			thread.destroy(running)
		}
		here, ok := mlt_tile_layer(mlt, "admin")
		testing.expect(t, ok, "no layer admin")
		for reader in readers {
			testing.expect(t, reader.layer != nil, "no layer admin on a thread")
			testing.expect(t, reader.layer == here)
		}
	}

	// Checks what `rebase_triangles` makes of `corners`.
	expect_rebased :: proc(
		t: ^testing.T,
		corners: []u32,
		rings: []support.Range(int),
		want: []u32,
		loc := #caller_location,
	) {
		rebased, ok := rebase_triangles(corners, rings)
		defer delete(rebased)
		testing.expectf(t, ok && slice.equal(rebased[:], want), "%v (%v) != %v", rebased, ok, want, loc = loc)
	}

	// Checks that `rebase_triangles` rejects `corners`.
	expect_rejected :: proc(t: ^testing.T, corners: []u32, rings: []support.Range(int), loc := #caller_location) {
		rebased, ok := rebase_triangles(corners, rings)
		defer delete(rebased)
		testing.expectf(t, !ok, "%v in %v", corners, rings, loc = loc)
	}

	@(test)
	tile__mlt__tests__rebases_corners_past_closing_vertices :: proc(t: ^testing.T) {
		testkit.begin(t)
		// Rings of 4, 0, 3 and 3 vertices, starting at vertex 10.
		// Decoding adds a closing vertex to each ring that isn't empty.
		rings := []support.Range(int){{10, 14}, {14, 14}, {14, 17}, {17, 20}}
		expect_rebased(t, {10, 13, 14, 16, 17, 19}, rings, {0, 3, 5, 7, 9, 11})
		// One ring: its closing vertex moves nothing.
		expect_rebased(t, {2, 3, 5}, {{2, 6}}, {0, 1, 3})
	}

	// A varint holds a `u32` in at most five bytes, the fifth with its top
	// four bits.
	@(test)
	tile__mlt__tests__a_varint_past_u32_max_is_rejected :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			bytes: []u8,
			value: u32,
			read:  int,
			ok:    bool,
		}
		cases := [?]Case {
			{{0x00}, 0, 1, true},
			{{0x96, 0x01}, 150, 2, true},
			{{0xff, 0xff, 0xff, 0xff, 0x0f}, max(u32), 5, true},
			{bytes = {0x80, 0x80, 0x80, 0x80, 0x10}},
			{bytes = {0xff, 0xff, 0xff, 0xff, 0x7f}},
			{bytes = {0x80, 0x80}},
		}
		for c in cases {
			value, read, ok := read_varint_u32(c.bytes)
			testing.expectf(t, ok == c.ok, "%2x: %v", c.bytes, ok)
			if ok {
				testing.expectf(t, value == c.value && read == c.read, "%2x: %d in %d bytes", c.bytes, value, read)
			}
		}
	}

	@(test)
	tile__mlt__tests__rejects_corners_outside_the_feature :: proc(t: ^testing.T) {
		testkit.begin(t)
		// Past the feature's last vertex.
		expect_rejected(t, {2, 3, 6}, {{2, 6}})
		expect_rejected(t, {0, 1, 7}, {{0, 4}, {4, 7}})
		// Before its first.
		expect_rejected(t, {1, 2, 3}, {{2, 6}})
		expect_rejected(t, {5, 6, 4}, {{5, 9}, {9, 12}})
		// Without rings.
		expect_rejected(t, {0, 1, 2}, {})
	}

	@(test)
	tile__mlt__tests__has_layer_and_layer_decode_lazily_per_layer :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		mlt, made := mlt_fixture(t)
		defer support.arc_release(mlt)
		if !made {
			return
		}
		testing.expect(t, mlt_tile_has_layer(mlt, "admin"))
		testing.expect(t, mlt_tile_has_layer(mlt, "water"))
		testing.expect(t, !mlt_tile_has_layer(mlt, "nonexistent"))
		for &slot in mlt_tile_slots(mlt) {
			testing.expectf(t, !is_decoded(&slot), "%s is decoded", slot.name)
		}

		admin, ok := mlt_tile_layer(mlt, "admin")
		if !testing.expect(t, ok, "no layer admin") {
			return
		}
		testing.expect(t, mlt_layer_len(admin) > 0)
		decoded_names := make([dynamic]string, context.temp_allocator)
		for &slot in mlt_tile_slots(mlt) {
			if is_decoded(&slot) {
				append(&decoded_names, slot.name)
			}
		}
		testing.expectf(t, slice.equal(decoded_names[:], []string{"admin"}), "%v", decoded_names)
	}

	@(test)
	tile__mlt__tests__shared_dict_children_share_one_corpus_and_group :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		mlt, made := encoded(t, places)
		defer support.arc_release(mlt)
		if !made {
			return
		}
		decoded, ok := mlt_tile_layer(mlt, "places")
		if !testing.expect(t, ok, "no layer places") {
			return
		}
		first, first_err := mlt_layer_feature(decoded, 0)
		second, second_err := mlt_layer_feature(decoded, 1)
		if !testing.expect(t, first_err == nil && second_err == nil) {
			return
		}
		expect_value(t, &first, "name:en", string("London"))
		expect_value(t, &first, "name:fr", string("Londres"))
		expect_no_value(t, &second, "name:fr")
		en, fr := layer_column(decoded, "name:en"), layer_column(decoded, "name:fr")
		if en != nil && fr != nil {
			a, a_is_str := en.values.(Values_Str)
			b, b_is_str := fr.values.(Values_Str)
			if a_is_str && a.shared_dict && b_is_str && b.shared_dict {
				testing.expect(t, a.data == b.data)
			}
		}
		groups, grouped := mlt_layer_group_features(decoded, {"name:en", "name:fr"})
		if !testing.expect(t, grouped, "not grouped") {
			return
		}
		defer feature_groups_destroy(&groups)
		testing.expect_value(t, len(groups.first), 3)
	}

	// The tiles that the tests above encode are the oracle's, byte for byte
	// (testdata/tile_mlt/README.md).
	@(test)
	port__tile__mlt__the_tests_tiles_encode_as_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		expect_golden :: proc(t: ^testing.T, bytes_: [dynamic]u8, err: mlt_core.Mlt_Error, path: string) {
			defer delete(bytes_)
			golden, read_err := os.read_entire_file(path, context.temp_allocator)
			testing.expectf(t, read_err == nil, "%s: %v", path, read_err)
			testing.expectf(t, err == nil && slice.equal(bytes_[:], golden), "%s: %v %2x", path, err, bytes_)
		}
		l, l_err := tile()
		expect_golden(t, l, l_err, testkit.package_file("testdata/tile_mlt/l.mlt"))
		cities, cities_err := places()
		expect_golden(t, cities, cities_err, testkit.package_file("testdata/tile_mlt/places.mlt"))
	}

	write_value :: proc(b: ^strings.Builder, value: mln_style.Value_Ref) {
		switch v in value {
		case bool:
			fmt.sbprintf(b, "b%d", int(v))
		case u64:
			fmt.sbprintf(b, "u%d", v)
		case i64:
			fmt.sbprintf(b, "i%d", v)
		case f64:
			fmt.sbprintf(b, "d%016x", transmute(u64)v)
		case string:
			fmt.sbprintf(b, "s%d:%s", len(v), v)
		case mln_style.Value_Ref_Null:
			strings.write_byte(b, '-')
		case []mln_style.Feature_Value, ^mln_style.Value_Object:
			strings.write_byte(b, '?')
		}
	}

	write_groups :: proc(b: ^strings.Builder, layer: ^Mlt_Layer, keys: []string) {
		groups, ok := mlt_layer_group_features(layer, keys)
		if !ok {
			strings.write_string(b, "groups none\n")
			return
		}
		defer feature_groups_destroy(&groups)
		fmt.sbprintf(b, "groups %d", groups.len)
		for first in groups.first {
			fmt.sbprintf(b, " %d", first)
		}
		strings.write_string(b, " |")
		for offset in groups.offsets {
			fmt.sbprintf(b, " %d", offset)
		}
		strings.write_string(b, " |")
		for member in support.shared_slice_items(groups.members) {
			fmt.sbprintf(b, " %d", member)
		}
		strings.write_byte(b, '\n')
	}

	write_feature :: proc(b: ^strings.Builder, feature: ^Mlt_Feature, keys: []string) {
		fmt.sbprintf(b, "f %d ", int(mlt_feature_feature_type(feature)))
		if id, ok := mlt_feature_id(feature).(u64); ok {
			fmt.sbprintf(b, "%d", id)
		} else {
			strings.write_byte(b, '-')
		}
		for key in keys {
			fmt.sbprintf(b, " %s=", key)
			value, ok := mlt_feature_value_ref(feature, key)
			write_value(b, value if ok else mln_style.Value_Ref_Null{})
		}
		strings.write_byte(b, '\n')
		properties := mlt_feature_properties(feature)
		defer mln_style.sorted_map_destroy(&properties)
		for key, i in properties.keys {
			fmt.sbprintf(b, " %s~", key)
			write_value(b, mln_style.value_ref_from_value(&properties.values[i]))
		}
		strings.write_byte(b, '\n')
		geometry, err := mlt_feature_geometry(feature)
		defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
		if malformed, ok := err.(Maybe(Tile_Error_Geometry)); ok {
			fmt.sbprintf(b, "geometry: %s\n", string(malformed.?))
			return
		}
		for ring in geometry.rings {
			strings.write_byte(b, '(')
			for point in ring {
				fmt.sbprintf(b, "%d,%d ", point.x, point.y)
			}
			strings.write_byte(b, ')')
		}
		strings.write_byte(b, '\n')
		for corner in mln_style.tile_feature_geometry_collection_triangles(&geometry) {
			fmt.sbprintf(b, "%d ", corner)
		}
		strings.write_byte(b, '\n')
	}

	// The `error` of the one event in `logs`, which it takes out.
	take_error :: proc(t: ^testing.T, logs: ^support.Capture, b: ^strings.Builder) {
		if !testing.expect_value(t, len(logs.events), 1) {
			return
		}
		event := logs.events[0]
		testing.expect_value(t, event.level, support.Level.Warn)
		testing.expect_value(t, event.target, LOG_TARGET_PARSE_TILE)
		testing.expect_value(t, event.message, "MLT parse failed")
		for field in event.fields {
			fmt.sbprintf(b, "%v", field.value)
		}
		support.capture_destroy(logs)
		logs^ = support.capture_make()
	}

	// What the oracle prints of a tile of `bytes_`.
	write_tile :: proc(t: ^testing.T, b: ^strings.Builder, bytes_: []u8) {
		logs := support.capture_make()
		defer support.capture_destroy(&logs)
		subscriber := support.capture_subscriber(&logs)
		context.logger = support.subscriber_logger(&subscriber)
		mlt := mlt_tile_create(mln_wire.shared_bytes_create(slice.clone_to_dynamic(bytes_)))
		defer support.arc_release(mlt)
		slots := mlt_tile_slots(mlt)
		if len(logs.events) > 0 {
			strings.write_string(b, "tile: ")
			take_error(t, &logs, b)
			strings.write_byte(b, '\n')
			testing.expect_value(t, len(slots), 0)
			return
		}
		for &slot in slots {
			fmt.sbprintf(b, "slot %s %d %d\n", slot.name, slot.bytes.start, slot.bytes.end)
		}
		each_slot: for &slot, i in slots {
			for &before in slots[:i] {
				if before.name == slot.name {
					continue each_slot
				}
			}
			layer, ok := mlt_tile_layer(mlt, slot.name)
			if !ok {
				strings.write_string(b, "layer: ")
				take_error(t, &logs, b)
				strings.write_byte(b, '\n')
				continue
			}
			count := mlt_layer_len(layer)
			fmt.sbprintf(b, "layer %s %d %d\n", mlt_layer_name(layer), mlt_layer_extent(layer), count)
			keys := make([dynamic]string)
			defer delete(keys)
			for &column in layer.columns {
				append(&keys, column.name)
			}
			for index in 0 ..< count {
				feature, _ := mlt_layer_feature(layer, index)
				write_feature(b, &feature, keys[:])
			}
			write_groups(b, layer, {})
			write_groups(b, layer, keys[:])
			for key in keys {
				write_groups(b, layer, {key, "no such key"})
			}
		}
	}

	// Layers, errors, types, ids, values, geometry, triangles and groups are
	// the oracle's, for tiles as they are and with a byte changed
	// (testdata/tile_mlt/README.md).
	@(test)
	port__tile__mlt__tiles_read_as_rust_reads_them :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		path := testkit.package_file("testdata/tile_mlt/digests.txt")
		golden, golden_err := os.read_entire_file(path, context.allocator)
		if !testing.expectf(t, golden_err == nil, "%s: %v", path, golden_err) {
			return
		}
		defer delete(golden)
		bytes_: []u8
		defer delete(bytes_)
		file: string
		state: u64
		next :: proc(state: ^u64) -> u64 {
			state^ = state^ * 6364136223846793005 + 1442695040888963407
			return state^ >> 33
		}
		rest := string(golden)
		for line in support.lines_next(&rest) {
			fields := strings.split(line, " ")
			defer delete(fields)
			if fields[0] != file {
				file = fields[0]
				state = 1
				delete(bytes_)
				ok: bool
				if strings.has_prefix(file, "testdata/tile_mlt/") {
					bytes_, ok = testkit.read_package_file(t, file)
				} else {
					bytes_, ok = testkit.read_crate_file(t, "", file)
				}
				if !ok {
					return
				}
			}
			changed := slice.clone(bytes_)
			defer delete(changed)
			if fields[1] != "0" {
				at := next(&state) % u64(len(bytes_))
				changed[at] = u8(next(&state) & 0xff)
			}
			b := strings.builder_make()
			defer strings.builder_destroy(&b)
			write_tile(t, &b, changed)
			hash := u64(0xcbf29ce484222325)
			for c in b.buf {
				hash = (hash ~ u64(c)) * 0x100000001b3
			}
			testing.expectf(t, fmt.tprintf("%016x", hash) == fields[2], "%s case %s: %016x", file, fields[1], hash)
		}
	}

	// The text of each error in a tile's layer headers, which are read before
	// any layer.
	@(test)
	port__tile__mlt__malformed_headers_read_as_no_layers :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			bytes: []u8,
			text:  string,
		}
		cases := [?]Case {
			{{}, ""},
			{{0x80}, "tile: truncated or overlong MLT layer size\n"},
			{{0x00}, "tile: zero MLT layer size\n"},
			{{0x03, 0x01, 0x01}, "tile: MLT layer size out of bounds\n"},
			{{0x01, 0x80}, "tile: invalid MLT layer tag\n"},
			// A layer of another tag is skipped, and what follows it is read.
			{{0x03, 0x03, 0xff, 0xff}, ""},
			{{0x01, 0x7f, 0x00}, "tile: zero MLT layer size\n"},
			{{0x02, 0x01, 0x80}, "tile: truncated or overlong MLT layer name length\n"},
			{{0x03, 0x01, 0x02, 'a'}, "tile: truncated MLT layer name\n"},
			{{0x02, 0x01, 0x00}, "tile: missing MLT layer name\n"},
			{{0x03, 0x01, 0x01, 0xff}, "tile: invalid utf-8 sequence of 1 bytes from index 0\n"},
		}
		for c in cases {
			b := strings.builder_make()
			defer strings.builder_destroy(&b)
			write_tile(t, &b, c.bytes)
			testing.expectf(t, strings.to_string(b) == c.text, "%2x: %q", c.bytes, strings.to_string(b))
		}
	}

	// A layer that names two columns alike does not decode, so the tile has no such layer to read.
	@(test)
	port__tile__mlt__a_repeated_column_name_rejects_the_layer :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		two_columns :: proc(allocator := context.allocator) -> (bytes_: [dynamic]u8, err: mlt_core.Mlt_Error) {
			layer := mlt_core.layer_writer_make("l", 4096, allocator) or_return
			defer mlt_core.layer_writer_destroy(&layer)
			first := mlt_core.layer_writer_add_property(&layer, "col_a", .I64) or_return
			second := mlt_core.layer_writer_add_property(&layer, "col_b", .I64) or_return
			feature := mlt_core.layer_writer_feature(&layer, .Point)
			defer mlt_core.feature_writer_destroy(&feature)
			mlt_core.feature_writer_points(&feature, {{1, 2}}) or_return
			mlt_core.feature_writer_property(&feature, first, i64(-1)) or_return
			mlt_core.feature_writer_property(&feature, second, i64(-2)) or_return
			mlt_core.feature_writer_finish(&feature) or_return
			config := mlt_core.encoder_config_from_profile(mlt_core.Profile_Web(.Offline))
			bytes_ = mlt_core.layer_writer_encode(&layer, config, allocator) or_return
			// A writer takes each name once: rename the second in its header.
			at := strings.index(string(bytes_[:]), "col_b")
			bytes_[at + 4] = 'a'
			return bytes_, nil
		}
		mlt, made := encoded(t, two_columns)
		defer support.arc_release(mlt)
		if !made {
			return
		}
		_, ok := mlt_tile_layer(mlt, "l")
		testing.expect(t, !ok, "layer l decoded")
	}

	// A layer "l" of `count` points, with an id each and the column "sign",
	// whose values are -1, 0 and 1 in turn.
	points_layer :: proc(
		count: int,
		allocator := context.allocator,
	) -> (
		bytes_: [dynamic]u8,
		err: mlt_core.Mlt_Error,
	) {
		layer := mlt_core.layer_writer_make("l", 4096, allocator) or_return
		defer mlt_core.layer_writer_destroy(&layer)
		sign := mlt_core.layer_writer_add_property(&layer, "sign", .I8) or_return
		for i in 0 ..< count {
			feature := mlt_core.layer_writer_feature(&layer, .Point)
			defer mlt_core.feature_writer_destroy(&feature)
			mlt_core.feature_writer_points(&feature, {{i32(i % 4096), 1}}) or_return
			mlt_core.feature_writer_id(&feature, u64(i))
			mlt_core.feature_writer_property(&feature, sign, i8(i % 3) - 1) or_return
			mlt_core.feature_writer_finish(&feature) or_return
		}
		config := mlt_core.encoder_config_from_profile(mlt_core.Profile_Fast_Encoding{})
		return mlt_core.layer_writer_encode(&layer, config, allocator)
	}

	// Each value of a signed column has a group of its own.
	@(test)
	port__tile__mlt__signed_values_group_apart :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		mlt, made := encoded(t, proc(allocator := context.allocator) -> ([dynamic]u8, mlt_core.Mlt_Error) {
			return points_layer(30, allocator)
		})
		defer support.arc_release(mlt)
		layer, ok := mlt_tile_layer(mlt, "l")
		if !testing.expect(t, made && ok, "no layer l") {
			return
		}
		groups, grouped := mlt_layer_group_features(layer, {"sign"})
		if !testing.expect(t, grouped, "not grouped") {
			return
		}
		defer feature_groups_destroy(&groups)
		testing.expectf(t, slice.equal(groups.first[:], []int{0, 1, 2}), "%v", groups.first)
		testing.expectf(t, slice.equal(groups.offsets[:], []u32{0, 10, 20, 30}), "%v", groups.offsets)
	}

	// A thread decodes any number of layers: each has the decoder's whole
	// budget, 64 MiB, of which these take more together.
	@(test)
	port__tile__mlt__each_layer_has_the_decoders_whole_budget :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		COUNT :: 10_000
		bytes_, err := points_layer(COUNT)
		defer delete(bytes_)
		testing.expectf(t, err == nil, "encode: %v", err)
		// Each layer decodes to at least an id and two coordinates per feature.
		for round in 0 ..= (64 << 20) / (COUNT * 16) {
			mlt := mlt_tile_create(mln_wire.shared_bytes_create(slice.clone_to_dynamic(bytes_[:])))
			defer support.arc_release(mlt)
			layer, ok := mlt_tile_layer(mlt, "l")
			if !testing.expectf(t, ok && mlt_layer_len(layer) == COUNT, "round %d", round) {
				return
			}
		}
	}

	// `layers` back to back, as one tile; free it with `support.arc_release`.
	tile_of_layers :: proc(layers: ..[]u8) -> ^Mlt_Tile {
		bytes_ := make([dynamic]u8)
		for layer in layers {
			append(&bytes_, ..layer)
		}
		return mlt_tile_create(mln_wire.shared_bytes_create(bytes_))
	}
}

when FEATURE_MLT && !FEATURE_MLT_V2 {
	@(test)
	tile__mlt__tests__skips_v2_layers_and_reads_the_v1_layers_that_follow :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		l, err := tile()
		defer delete(l)
		testing.expectf(t, err == nil, "encode: %v", err)
		mlt := tile_of_layers({3, 2, 1, 'x'}, l[:])
		defer support.arc_release(mlt)
		names := mlt_tile_layer_names(mlt, context.temp_allocator)
		testing.expectf(t, slice.equal(names, []string{"l"}), "%v", names)
		layer, ok := mlt_tile_layer(mlt, "l")
		testing.expect(t, ok && mlt_layer_len(layer) == 3)
	}
}

when FEATURE_MLT_V2 {
	// v2 layers that testdata/tile_mlt/README.md describes: two lines of an
	// extent of twice `mln_style.EXTENT`, with heights but for `FLAT`, and a
	// triangle.
	RELATIVE := #load("testdata/tile_mlt/v2/relative.mlt")
	FLAT := #load("testdata/tile_mlt/v2/flat.mlt")
	SEA := #load("testdata/tile_mlt/v2/sea.mlt")
	HIGH := #load("testdata/tile_mlt/v2/high.mlt")
	BROKEN := #load("testdata/tile_mlt/v2/broken.mlt")
	OUTLINE := #load("testdata/tile_mlt/v2/outline.mlt")

	// Checks the feature's heights: `meters` measured from `mode`, or none for nil.
	expect_heights :: proc(
		t: ^testing.T,
		feature: ^Mlt_Feature,
		mode: Maybe(mln_style.Height_Mode),
		meters: []f32,
		loc := #caller_location,
	) {
		geometry, err := mlt_feature_geometry(feature)
		defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
		testing.expectf(t, err == nil, "geometry: %v", err, loc = loc)
		if geometry.heights == nil {
			testing.expect(t, mode == nil, "no heights", loc = loc)
			return
		}
		same := geometry.heights.mode == mode && slice.equal(geometry.heights.meters[:], meters)
		testing.expectf(t, same, "%v != %v %v", geometry.heights^, mode, meters, loc = loc)
	}

	// The first feature of the tile's layer `name`. Borrows the tile.
	first_feature :: proc(
		t: ^testing.T,
		mlt: ^Mlt_Tile,
		name: string,
		loc := #caller_location,
	) -> (
		feature: Mlt_Feature,
		ok: bool,
	) {
		layer: ^Mlt_Layer
		layer, ok = mlt_tile_layer(mlt, name)
		if !testing.expectf(t, ok, "no layer %s", name, loc = loc) {
			return
		}
		err: Tile_Error
		feature, err = mlt_layer_feature(layer, 0)
		return feature, testing.expectf(t, err == nil, "%s: %v", name, err, loc = loc)
	}

	@(test)
	tile__mlt__tests__version_two__each_layer_reads_its_own_vertical_scale_and_reference :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		l, encode_err := tile()
		defer delete(l)
		testing.expectf(t, encode_err == nil, "encode: %v", encode_err)
		mlt := tile_of_layers(l[:], RELATIVE, FLAT, SEA)
		defer support.arc_release(mlt)
		names := mlt_tile_layer_names(mlt, context.temp_allocator)
		testing.expectf(t, slice.equal(names, []string{"l", "relative", "flat", "sea"}), "%v", names)
		v1, v1_ok := mlt_tile_layer(mlt, "l")
		if !testing.expect(t, v1_ok, "no layer l") {
			return
		}
		line, _ := mlt_layer_feature(v1, 2)
		expect_heights(t, &line, nil, {})

		for name in ([]string{"relative", "flat", "sea"}) {
			feature := first_feature(t, mlt, name) or_continue
			id, fifteen := mlt_feature_id(&feature), mln_style.Identifier(u64(15))
			testing.expectf(t, mln_style.identifier_equal(&id, &fifteen), "%s: %v != 15", name, id)
			expect_value(t, &feature, "kind", i64(7))
			geometry, err := mlt_feature_geometry(&feature)
			defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
			testing.expectf(t, err == nil, "%s: %v", name, err)
			rings := geometry.rings[:]
			same :=
				len(rings) == 2 &&
				slice.equal(rings[0][:], []mln_style.Geometry_Coordinate{{1, 2}, {3, 4}}) &&
				slice.equal(rings[1][:], []mln_style.Geometry_Coordinate{{5, 6}, {7, 8}})
			testing.expectf(t, same, "%s: %v", name, rings)
			switch name {
			case "relative":
				expect_heights(t, &feature, .Ground, {-2.5, 0, 1.3, 10})
			case "flat":
				expect_heights(t, &feature, nil, {})
			case "sea":
				expect_heights(t, &feature, .Absolute, {-250, 0, 130, 1000})
			}
		}
	}

	@(test)
	tile__mlt__tests__version_two__tile_layout_discovers_heights_only_for_the_source_layer_that_has_them :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		high := tile_test_layer(`{"id": "path", "type": "line", "source-layer": "high"}`)
		defer erased_evaluated_layer_release(high)
		flat := tile_test_layer(`{"id": "street", "type": "line", "source-layer": "flat"}`)
		defer erased_evaluated_layer_release(flat)
		dots := tile_test_layer(`{"id": "dots", "type": "circle", "source-layer": "high"}`)
		defer erased_evaluated_layer_release(dots)
		path := render_layer(erased_evaluated_layer_style(high))
		defer render_layer_destroy(path)
		threads := pool()
		defer pool_destroy(&threads)
		group := task_group_make(&threads)
		defer task_group_destroy(&group)
		id := data_tile_id_from_zxy(0, 0, 0)
		tiles := one_tile_make(pool_store(&group), .Geometry, id, .Continuous)
		defer one_tile_destroy(&tiles)
		style_ := style({high, flat, dots})
		defer support.arc_release(style_)
		one_tile_set_style(&tiles, style_)
		one_tile_set_data(&tiles, Tile_Tile_Data(tile_of_layers(HIGH, FLAT)))
		one_tile_settle(&tiles, {id})
		source, ok := &tiles.store.sources[tiles.key]
		if !testing.expect(t, ok, "the source") {
			return
		}
		testing.expect_value(t, source_tiles_height_range(source, high), mln_style.Range(f32){min = -2.5, max = 10})
		testing.expect_value(t, source_tiles_height_range(source, flat), nil)
		testing.expect_value(t, source_tiles_height_range(source, dots), nil)
		render_layer_set_height_range(path, source_tiles_height_range(source, high), false)
		testing.expect_value(t, render_layer_geometry(path), Scene_Geometry.Raised)
		testing.expect(t, on_terrain_stands(render_layer_terrain(path)))
		testing.expect(t, !render_layer_routes(path))

		source_tiles_clear_all(source, &tiles.store.ctx)
		render_layer_set_height_range(path, source_tiles_height_range(source, high), false)
		testing.expect_value(t, render_layer_geometry(path), Scene_Geometry.Planar)
		testing.expect(t, on_terrain_drapes(render_layer_terrain(path)))
		testing.expect(t, render_layer_routes(path))
	}

	@(test)
	tile__mlt__tests__version_two__polygon_closure_repeats_the_height_and_keeps_the_triangle_indices :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		mlt := tile_of_layers(OUTLINE)
		defer support.arc_release(mlt)
		feature, ok := first_feature(t, mlt, "outline")
		if !ok {
			return
		}
		expect_heights(t, &feature, .Absolute, {1, 2, 3, 1})
		geometry, err := mlt_feature_geometry(&feature)
		defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
		testing.expectf(t, err == nil, "geometry: %v", err)
		triangles := mln_style.tile_feature_geometry_collection_triangles(&geometry)
		testing.expectf(t, slice.equal(triangles, []u32{0, 1, 2}), "%v", triangles)
	}

	@(test)
	tile__mlt__tests__version_two__a_truncated_v2_stream_does_not_hide_other_layers :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		// Cut inside the last stream. The size stays right, so the next layer is
		// reachable.
		broken := slice.clone(BROKEN[:len(BROKEN) - 1], context.temp_allocator)
		_, prefix, _ := read_varint_u32(broken)
		testing.expect_value(t, prefix, 1)
		broken[0] -= 1
		l, err := tile()
		defer delete(l)
		testing.expectf(t, err == nil, "encode: %v", err)
		mlt := tile_of_layers(broken, l[:])
		defer support.arc_release(mlt)
		testing.expect(t, mlt_tile_has_layer(mlt, "broken"))
		_, decoded := mlt_tile_layer(mlt, "broken")
		testing.expect(t, !decoded)
		layer, ok := mlt_tile_layer(mlt, "l")
		testing.expect(t, ok && mlt_layer_len(layer) == 3)
	}
}
