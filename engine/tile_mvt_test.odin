#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import fast_mvt "mln:third_party/fast_mvt"
import mln_wire "mln:wire"

@(test)
tile__mvt__tests__layers_decode_each_layer_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	decoded :: proc(layer: ^Mvt_Layer) -> ^fast_mvt.Mvt_Lazy_Layer {
		return decoded_layer(&layer.layer)
	}
	tile := mvt_tile_create(mln_wire.shared_bytes_create(slice.clone_to_dynamic(mvt_bytes())))
	defer support.arc_release(tile)
	layers := mvt_layers_make(tile)
	defer mvt_layers_destroy(&layers)
	found: [3]Mvt_Layer
	defer for &layer in found {
		mvt_layer_destroy(&layer)
	}
	for name, i in ([3]string{"admin", "admin", "water"}) {
		ok: bool
		err: Tile_Error
		found[i], ok, err = mvt_layers_layer(&layers, name)
		if !testing.expect(t, err == nil && ok, name) {
			return
		}
	}
	admin, again, water := &found[0], &found[1], &found[2]
	testing.expect(t, decoded(admin) == decoded(again))
	testing.expect(t, decoded(admin) != decoded(water))
	missing, ok, err := mvt_layers_layer(&layers, "missing")
	defer mvt_layer_destroy(&missing)
	testing.expect(t, err == nil)
	testing.expect(t, !ok)
}

// The commands left, as `decode_geometry`'s cursor.
Commands :: struct {
	items: []u32,
}

commands_next :: proc(commands: ^Commands) -> (value: u32, ok: bool) {
	if len(commands.items) == 0 {
		return 0, false
	}
	value = commands.items[0]
	commands.items = commands.items[1:]
	return value, true
}

// Each ring's `(x, y)` pairs, in temp memory.
rings :: proc(t: ^testing.T, commands: []u32, scale: f32, loc := #caller_location) -> [][][2]i16 {
	decoded, err := decode_geometry(Commands{commands}, commands_next, scale, context.temp_allocator)
	testing.expect(t, err == nil, loc = loc)
	pairs := make([][][2]i16, len(decoded), context.temp_allocator)
	for ring, i in decoded {
		pairs[i] = make([][2]i16, len(ring), context.temp_allocator)
		for p, j in ring {
			pairs[i][j] = p
		}
	}
	return pairs
}

expect_rings :: proc(t: ^testing.T, got, want: [][][2]i16, loc := #caller_location) {
	equal := len(got) == len(want)
	for i in 0 ..< min(len(got), len(want)) {
		equal = equal && slice.equal(got[i], want[i])
	}
	testing.expectf(t, equal, "%v != %v", got, want, loc = loc)
}

@(test)
tile__mvt__tests__decodes_rings :: proc(t: ^testing.T) {
	testkit.begin(t)
	// No commands: one empty ring.
	expect_rings(t, rings(t, {}, 1.0), {{}})
	// MoveTo(2): each point is a ring.
	expect_rings(t, rings(t, {17, 2, 4, 2, 2}, 1.0), {{{1, 2}}, {{2, 3}}})
	// MoveTo, LineTo(2), MoveTo, LineTo(1): two lines.
	expect_rings(
		t,
		rings(t, {9, 0, 0, 18, 2, 0, 0, 2, 9, 2, 2, 10, 1, 1}, 1.0),
		{{{0, 0}, {1, 0}, {1, 1}}, {{2, 2}, {1, 1}}},
	)
	// ClosePath repeats the first point; the scale rounds.
	expect_rings(t, rings(t, {9, 2, 2, 18, 2, 0, 0, 2, 15}, 2.5), {{{3, 3}, {5, 3}, {5, 5}, {3, 3}}})
}

@(test)
tile__mvt__tests__rejects_malformed_commands :: proc(t: ^testing.T) {
	testkit.begin(t)
	error :: proc(commands: []u32, scale: f32) -> string {
		decoded: [dynamic]mln_style.Geometry_Coordinates
		err: Maybe(string)
		decoded, err = decode_geometry(Commands{commands}, commands_next, scale, context.temp_allocator)
		return err.? or_else "no error"
	}
	testing.expect_value(t, error({3}, 1.0), "unknown command")
	testing.expect_value(t, error({17, 2, 4, 2}, 1.0), "geometry command parameters past the end")
	testing.expect_value(t, error({9, 2, 0}, 40000.0), "geometry coordinates outside the i16 range")
}

// A tile of a layer "l" with the keys "a" and "b", the values "0" to "99" and,
// for each of `tags`, a feature of the type its first number gives (0: none)
// with the rest as its tags.
tile_of_tags :: proc(tags: [][]u64) -> ^Mvt_Tile {
	layer := make([dynamic]u8, context.temp_allocator)
	varint_field(&layer, 15, 2)
	bytes_field(&layer, 1, {'l'})
	for numbers in tags {
		packed := make([dynamic]u8, context.temp_allocator)
		for tag in numbers[1:] {
			varint(&packed, tag)
		}
		feature := make([dynamic]u8, context.temp_allocator)
		bytes_field(&feature, 2, packed[:])
		if numbers[0] != 0 {
			varint_field(&feature, 3, numbers[0])
		}
		bytes_field(&layer, 2, feature[:])
	}
	bytes_field(&layer, 3, {'a'})
	bytes_field(&layer, 3, {'b'})
	for i in 0 ..< 100 {
		value := make([dynamic]u8, context.temp_allocator)
		text := fmt.tprintf("%d", i)
		bytes_field(&value, 1, transmute([]u8)text)
		bytes_field(&layer, 4, value[:])
	}
	tile := make([dynamic]u8)
	bytes_field(&tile, 3, layer[:])
	return mvt_tile_create(mln_wire.shared_bytes_create(tile))
}

// The groups of the features of `tags` by "a", as the layer finds them and as
// its extracted codes give them, which are the same. Free them with
// `feature_groups_destroy`.
groups_by_a :: proc(t: ^testing.T, tags: [][]u64, loc := #caller_location) -> (groups: Feature_Groups, ok: bool) {
	tile := tile_of_tags(tags)
	defer support.arc_release(tile)
	layer, _, err := mvt_tile_layer(tile, "l")
	defer mvt_layer_destroy(&layer)
	testing.expect(t, err == nil, loc = loc)
	codes := Mvt_Key_Codes {
		columns   = make(map[string]Maybe([]Value_Code)),
		allocator = context.allocator,
	}
	defer mvt_key_codes_destroy(&codes)
	groups, ok = mvt_layer_group_features(&layer, {"a"})
	if mvt_layer_extract_key_codes(&layer, {"a"}, &codes) {
		same, same_ok := group_from_mvt_codes(&codes, {"a"}, len(tags))
		defer feature_groups_destroy(&same)
		testing.expect(t, ok == same_ok && feature_groups_equal(&groups, &same), loc = loc)
	} else {
		testing.expect(t, !ok, loc = loc)
		// Nothing is kept of a layer that can't be read whole.
		testing.expect(t, len(codes.geom_types) == 0 && len(codes.columns) == 0, loc = loc)
	}
	return groups, ok
}

// Groups are numbered in the order of their first features, however many there
// are up to a quarter of the features and 8; more give none. A repeated key
// counts by its first tag, a feature without the key or of another type is in
// a group of its own, and a malformed feature leaves none.
@(test)
port__tile__mvt__features_group_by_type_and_first_tag :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		// 400 features in 90 groups, past the cursors kept on the stack.
		tags := make([][]u64, 400, context.temp_allocator)
		for &numbers, i in tags {
			numbers = slice.clone([]u64{1, 1, u64(i % 7), 0, u64((i * 7) % 90)}, context.temp_allocator)
		}
		groups, ok := groups_by_a(t, tags)
		defer feature_groups_destroy(&groups)
		testing.expect(t, ok)
		testing.expect_value(t, len(groups.first), 90)
		testing.expect_value(t, groups.len, 400)
		members := support.shared_slice_items(groups.members)
		for first, g in groups.first {
			testing.expect_value(t, first, g)
			want := make([dynamic]u32, context.temp_allocator)
			for i := g; i < 400; i += 90 {
				append(&want, u32(i))
			}
			testing.expect(t, slice.equal(members[groups.offsets[g]:groups.offsets[g + 1]], want[:]))
		}
	}
	for groups_wanted in 15 ..= 17 {
		tags := make([][]u64, 32, context.temp_allocator)
		for &numbers, i in tags {
			numbers = slice.clone([]u64{1, 0, u64(i % groups_wanted)}, context.temp_allocator)
		}
		groups, ok := groups_by_a(t, tags)
		defer feature_groups_destroy(&groups)
		testing.expect_value(t, ok, groups_wanted <= 16)
	}
	{
		groups, ok := groups_by_a(t, {{1, 0, 5}, {2, 0, 5}, {1, 1, 5}, {1, 0, 5, 0, 6}, {0}, {1}, {1, 0, 6, 0, 5}})
		defer feature_groups_destroy(&groups)
		testing.expect(t, ok)
		testing.expect(t, slice.equal(groups.first[:], []int{0, 1, 2, 4, 6}))
		testing.expect(t, slice.equal(groups.offsets[:], []u32{0, 2, 3, 5, 6, 7}))
		testing.expect(t, slice.equal(support.shared_slice_items(groups.members), []u32{0, 3, 1, 2, 5, 4, 6}))
	}
	// A key without a value, and a key and a value past the tables' ends.
	for malformed in ([3][]u64{{1, 0}, {1, 2, 0}, {1, 1, 100}}) {
		_, ok := groups_by_a(t, {{1, 0, 5}, malformed})
		testing.expect(t, !ok)
	}
}

// The value table answers for a code; a code that is absent or past its end has
// no value. A tile kept as layers finds none of a name that it lacks.
@(test)
port__tile__mvt__codes_name_the_values_of_the_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile := tile_of_tags({{1, 0, 42}})
	defer support.arc_release(tile)
	layer, _, err := mvt_tile_layer(tile, "l")
	defer mvt_layer_destroy(&layer)
	testing.expect(t, err == nil)
	value, ok := mvt_layer_value_at(&layer, 99)
	text, _ := value.(string)
	testing.expect(t, ok && text == "99")
	for past in ([2]u32{100, max(u32)}) {
		_, ok = mvt_layer_value_at(&layer, past)
		testing.expect(t, !ok)
	}
	index: u32
	index, ok = value_code_get(Value_Code(7))
	testing.expect(t, ok && index == 7)
	_, ok = value_code_get(VALUE_CODE_ABSENT)
	testing.expect(t, !ok)
	has, has_err := mvt_tile_has_layer(tile, "l")
	testing.expect(t, has && has_err == nil)
	has, has_err = mvt_tile_has_layer(tile, "m")
	testing.expect(t, !has && has_err == nil)
}

// A coordinate rounds to the nearest unit, halves away from zero, and may be
// any that an `i16` holds, but no other.
@(test)
port__tile__mvt__coordinates_round_and_fit_an_i16 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rings(t, rings(t, {9, 1, 5}, 2.5), {{{-3, -8}}})
	expect_rings(t, rings(t, {9, 65534, 65535}, 1), {{{32767, -32768}}})
	expect_rings(t, rings(t, {9, 65535, 65534}, 1), {{{-32768, 32767}}})
	for commands in ([4][3]u32{{9, 65536, 0}, {9, 65537, 0}, {9, 0, 65536}, {9, 0, 65537}}) {
		commands := commands
		_, err := decode_geometry(Commands{commands[:]}, commands_next, 1, context.temp_allocator)
		testing.expect_value(t, err, "geometry coordinates outside the i16 range")
	}
	// A scale that is no number puts a point at 0.
	expect_rings(t, rings(t, {9, 0, 0}, math.inf_f32(1)), {{{0, 0}}})
}

// A value of each type that a tile can hold reads as that type, by its key, by
// its code and among the properties; one without a type is null, which only the
// properties show.
@(test)
port__tile__mvt__values_keep_their_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	want := [8]mln_style.Feature_Value {
		"v",
		f64(1.5),
		f64(-0.1),
		i64(-3),
		u64(max(u64)),
		i64(-7),
		true,
		mln_style.Feature_Value_Null{},
	}
	messages := [8][]u8 {
		{0x0a, 1, 'v'},
		{0x15, 0, 0, 0xc0, 0x3f},
		{0x19, 0x9a, 0x99, 0x99, 0x99, 0x99, 0x99, 0xb9, 0xbf},
		{0x20, 0xfd, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 1},
		{0x28, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 1},
		{0x30, 13},
		{0x38, 1},
		{},
	}
	layer_bytes := make([dynamic]u8, context.temp_allocator)
	varint_field(&layer_bytes, 15, 2)
	bytes_field(&layer_bytes, 1, {'l'})
	tags := make([dynamic]u8, context.temp_allocator)
	for message, i in messages {
		bytes_field(&layer_bytes, 3, {'a' + u8(i)})
		bytes_field(&layer_bytes, 4, message)
		varint(&tags, u64(i))
		varint(&tags, u64(i))
	}
	feature_bytes := make([dynamic]u8, context.temp_allocator)
	bytes_field(&feature_bytes, 2, tags[:])
	bytes_field(&layer_bytes, 2, feature_bytes[:])
	tile_bytes := make([dynamic]u8)
	bytes_field(&tile_bytes, 3, layer_bytes[:])
	tile := mvt_tile_create(mln_wire.shared_bytes_create(tile_bytes))
	defer support.arc_release(tile)
	layer, ok, err := mvt_tile_layer(tile, "l")
	defer mvt_layer_destroy(&layer)
	if !testing.expect(t, ok && err == nil) {
		return
	}
	feature, feature_err := mvt_layer_feature(&layer, 0)
	defer mvt_feature_destroy(&feature)
	if !testing.expect(t, feature_err == nil) {
		return
	}
	properties := mvt_feature_properties(&feature)
	defer mln_style.sorted_map_destroy(&properties)
	testing.expect_value(t, mln_style.sorted_map_len(&properties), len(want))
	for &value, i in want {
		_, is_null := value.(mln_style.Feature_Value_Null)
		key := [1]u8{'a' + u8(i)}
		property, has_property := mln_style.sorted_map_get(&properties, string(key[:]))
		testing.expectf(t, has_property && mln_style.feature_value_equal(property, &value), "%v", value)
		by_key, has_key := mvt_feature_value_ref(&feature, string(key[:]))
		by_code, has_code := mvt_layer_value_at(&layer, u32(i))
		testing.expectf(t, has_key == !is_null && has_code == !is_null, "%v", value)
		for ref in ([2]mln_style.Value_Ref{by_key, by_code}) {
			if !is_null {
				owned := mln_style.feature_value_from_value_ref(ref, context.temp_allocator)
				testing.expectf(t, mln_style.feature_value_equal(&owned, &value), "%v != %v", ref, value)
			}
		}
	}
}
