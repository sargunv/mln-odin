#+test
package mln_engine

// Reading MVT and MLT tiles: the fixtures' layers and features, and the errors
// of malformed tiles, which never panic. The protobuf encoding and the
// mutations here also make the tiles of the tile store's tests of malformed
// tiles.

import "base:runtime"
import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// The bytes of a file of the engine's testdata, for the process.
@(private = "file")
read_file :: proc(path: string) -> []u8 {
	file := testkit.crate_file("crates/core/engine", fmt.tprintf("testdata/%s", path))
	data, err := os.read_entire_file(file, support.process_allocator())
	fmt.assertf(err == nil, "could not read the fixture %s: %v", file, err)
	return data
}

// A fixture that the first test to ask for it reads.
@(private = "file")
Fixture :: struct {
	once: sync.Once,
	data: []u8,
}

@(private = "file")
mvt_fixture: Fixture

// Borrowed: valid for the process.
@(private)
mvt_bytes :: proc() -> []u8 {
	sync.once_do(&mvt_fixture.once, proc() {
		mvt_fixture.data = read_file("test/fixtures/map/issue12432/0-0-0.mvt")
	})
	return mvt_fixture.data
}

when FEATURE_MLT {
	@(private = "file")
	mlt_fixture: Fixture

	// Borrowed: valid for the process.
	@(private = "file")
	mlt_bytes :: proc() -> []u8 {
		sync.once_do(&mlt_fixture.once, proc() {
			mlt_fixture.data = read_file("test/fixtures/map/issue12432/0-0-0.mlt")
		})
		return mlt_fixture.data
	}

	@(private = "file")
	mlt_fast_pfor_fixture: Fixture

	// Borrowed: valid for the process.
	@(private = "file")
	mlt_fast_pfor_bytes :: proc() -> []u8 {
		sync.once_do(&mlt_fast_pfor_fixture.once, proc() {
			mlt_fast_pfor_fixture.data = read_file("test/fixtures/map/issue12432/0-0-0-fastpfor.mlt")
		})
		return mlt_fast_pfor_fixture.data
	}
}

// The fixtures' layers.
@(private = "file")
LAYERS :: [2]string{"admin", "water"}

// In temp memory.
@(private = "file")
error_text :: proc(err: Tile_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	tile_error_format(&b, err)
	return strings.to_string(b)
}

@(private = "file")
shared_copy :: proc(bytes_: []u8) -> ^mln_wire.Shared_Bytes {
	return mln_wire.shared_bytes_create(slice.clone_to_dynamic(bytes_))
}

// Takes ownership of `bytes_`.
@(private = "file")
mvt_data :: proc(bytes_: [dynamic]u8) -> Tile_Tile_Data {
	return mvt_tile_create(mln_wire.shared_bytes_create(bytes_))
}

// Calls every accessor of every feature of the layers, as the tile worker
// and the queries do, and returns the first error, from `allocator` (not the
// temp allocator, whose memory each feature gives back).
@(private = "file")
read_all :: proc(data: ^Tile_Tile_Data, allocator := context.allocator) -> Maybe(string) {
	first: Maybe(string)
	keep :: proc(first: ^Maybe(string), err: Tile_Error, allocator: runtime.Allocator) {
		if first^ == nil {
			first^ = strings.clone(error_text(err), allocator)
		}
	}
	for name in LAYERS {
		layer, ok, err := tile_tile_data_layer(data, name)
		defer tile_layer_destroy(&layer)
		if err != nil {
			keep(&first, err, allocator)
			continue
		}
		if !ok {
			continue
		}
		_ = tile_layer_name(&layer)
		for i in 0 ..< tile_layer_len(&layer) {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			feature, feature_err := tile_layer_feature(&layer, i)
			defer tile_data_feature_destroy(&feature)
			if feature_err != nil {
				keep(&first, feature_err, allocator)
				continue
			}
			view := &feature.geometry_tile_feature
			_ = mln_style.geometry_tile_feature_feature_type(view)
			_ = mln_style.geometry_tile_feature_id(view, context.temp_allocator)
			_, _ = mln_style.geometry_tile_feature_value(view, "name", context.temp_allocator)
			_ = mln_style.geometry_tile_feature_properties(view)
			if _, geometry_err := tile_data_feature_geometry(&feature); geometry_err != nil {
				keep(&first, geometry_err, allocator)
			}
		}
	}
	return first
}

// Protobuf encoding for hand-made tiles.
@(private)
varint :: proc(out: ^[dynamic]u8, value: u64) {
	value := value
	for value >= 0x80 {
		append(out, u8(value & 0xff) | 0x80)
		value >>= 7
	}
	append(out, u8(value))
}

@(private)
varint_field :: proc(out: ^[dynamic]u8, tag: u64, value: u64) {
	varint(out, tag << 3)
	varint(out, value)
}

@(private)
bytes_field :: proc(out: ^[dynamic]u8, tag: u64, bytes_: []u8) {
	varint(out, (tag << 3) | 2)
	varint(out, u64(len(bytes_)))
	append(out, ..bytes_)
}

// A tile with one layer "l" (key "k", values "v" and "w") holding one
// point feature with the given packed tags. Returns memory from `allocator`.
@(private = "file")
tile_with_tags :: proc(tags: []u64, allocator := context.allocator) -> [dynamic]u8 {
	return tile_with_keys_and_tags({"k"}, tags, allocator)
}

// A tile with one layer "l" (`keys`, values "v" and "w") holding one point
// feature with the given packed tags. Returns memory from `allocator`.
@(private = "file")
tile_with_keys_and_tags :: proc(keys: []string, tags: []u64, allocator := context.allocator) -> [dynamic]u8 {
	packed_tags := make([dynamic]u8, context.temp_allocator)
	for tag in tags {
		varint(&packed_tags, tag)
	}
	feature := make([dynamic]u8, context.temp_allocator)
	varint_field(&feature, 1, 1) // id
	bytes_field(&feature, 2, packed_tags[:])
	varint_field(&feature, 3, 1) // POINT
	bytes_field(&feature, 4, {9, 0, 0}) // MoveTo(0, 0)
	value := make([dynamic]u8, context.temp_allocator)
	bytes_field(&value, 1, {'v'})
	other_value := make([dynamic]u8, context.temp_allocator)
	bytes_field(&other_value, 1, {'w'})
	layer := make([dynamic]u8, context.temp_allocator)
	varint_field(&layer, 15, 2) // version
	bytes_field(&layer, 1, {'l'})
	bytes_field(&layer, 2, feature[:])
	for key in keys {
		bytes_field(&layer, 3, transmute([]u8)key)
	}
	bytes_field(&layer, 4, value[:])
	bytes_field(&layer, 4, other_value[:])
	varint_field(&layer, 5, 4096) // extent
	tile := make([dynamic]u8, allocator)
	bytes_field(&tile, 3, layer[:])
	return tile
}

@(test)
tile__vector_tile_test__corrupt_mvt_tile_is_a_layer_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	corrupted := "CORRUPTED"
	tile := mvt_tile_create(shared_copy(transmute([]u8)corrupted))
	message := "protobuf decode error: invalid wire type: 7"
	names, names_err := mvt_tile_layer_names(tile)
	defer delete(names, context.allocator)
	testing.expect_value(t, error_text(names_err), message)
	data := Tile_Tile_Data(tile)
	defer tile_tile_data_destroy(&data)
	layer, _, layer_err := tile_tile_data_layer(&data, "water")
	defer tile_layer_destroy(&layer)
	testing.expect_value(t, error_text(layer_err), message)
	_, has_err := tile_tile_data_has_layer(&data, "water")
	testing.expect_value(t, error_text(has_err), message)
}

@(test)
tile__vector_tile_test__truncated_mvt_tile_is_a_layer_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := mvt_data(slice.clone_to_dynamic(mvt_bytes()[:len(mvt_bytes()) / 2]))
	defer tile_tile_data_destroy(&data)
	layer, _, err := tile_tile_data_layer(&data, "water")
	defer tile_layer_destroy(&layer)
	testing.expect_value(t, error_text(err), "protobuf decode error: unexpected end of buffer")
}

// `want` nil: the feature has no such property.
@(private = "file")
expect_property :: proc(
	t: ^testing.T,
	feature: ^Tile_Data_Feature,
	key: string,
	want: Maybe(string),
	message := "",
	loc := #caller_location,
) {
	value, ok := mln_style.geometry_tile_feature_value(&feature.geometry_tile_feature, key, context.temp_allocator)
	text, wanted := want.?
	testing.expectf(t, ok == wanted, "%q: %v != %v %s", key, value, want, message, loc = loc)
	if ok && wanted {
		want_value := mln_style.Feature_Value(text)
		testing.expectf(
			t,
			mln_style.feature_value_equal(&value, &want_value),
			"%q: %v != %v %s",
			key,
			value,
			want,
			message,
			loc = loc,
		)
	}
}

// Not ok after a failed check.
@(private = "file")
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
tile__vector_tile_test__malformed_tags_are_the_feature_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		data := mvt_data(tile_with_tags({0, 0}))
		defer tile_tile_data_destroy(&data)
		layer, ok := expect_layer(t, &data, "l")
		defer tile_layer_destroy(&layer)
		if !ok {
			return
		}
		feature, err := tile_layer_feature(&layer, 0)
		defer tile_data_feature_destroy(&feature)
		if !testing.expect(t, err == nil) {
			return
		}
		expect_property(t, &feature, "k", "v")
	}

	// A value index past the end of the layer's values, and a key without a
	// value: the feature can't be read, whatever reads it.
	Case :: struct {
		tags:    []u64,
		message: string,
	}
	cases := [2]Case{{{0, 7}, "invalid value index 7"}, {{0}, "invalid feature tags length: 1"}}
	for c in cases {
		data := mvt_data(tile_with_tags(c.tags))
		defer tile_tile_data_destroy(&data)
		layer, ok := expect_layer(t, &data, "l")
		defer tile_layer_destroy(&layer)
		if !ok {
			return
		}
		feature, err := tile_layer_feature(&layer, 0)
		defer tile_data_feature_destroy(&feature)
		testing.expect_value(t, error_text(err), c.message)
	}
}

@(test)
tile__vector_tile_test__a_cut_feature_keeps_the_first_tag_even_when_the_key_table_repeats_a_name :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	data := mvt_data(tile_with_keys_and_tags({"k", "k"}, {1, 1, 0, 0}))
	cut, is_deeper := cut_of({1, 0, 0}, 0)
	testing.expect(t, is_deeper)
	ancestor := support.arc_create(ancestor_make(data), ancestor_destroy)
	tile := Tile_Tile_Data(support.arc_create(cut_data_make(ancestor, cut), cut_data_destroy))
	defer tile_tile_data_destroy(&tile)
	layer, ok := expect_layer(t, &tile, "l")
	defer tile_layer_destroy(&layer)
	if !ok {
		return
	}
	feature, err := tile_layer_feature(&layer, 0)
	defer tile_data_feature_destroy(&feature)
	if !testing.expect(t, err == nil) {
		return
	}
	first := mln_style.Feature_Value("w")
	expect_property(t, &feature, "k", "w")
	view := &feature.geometry_tile_feature
	value, found := mln_style.sorted_map_get(mln_style.geometry_tile_feature_properties(view), "k")
	testing.expect(t, found && mln_style.feature_value_equal(value, &first))
	owned := mln_style.geometry_tile_feature_own_properties(view)
	defer mln_style.sorted_map_destroy(&owned)
	testing.expect_value(t, mln_style.sorted_map_len(&owned), 1)
	value, found = mln_style.sorted_map_get(&owned, "k")
	testing.expect(t, found && mln_style.feature_value_equal(value, &first))
}

@(test)
tile__vector_tile_test__repeated_key_keeps_its_first_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := mvt_data(tile_with_tags({0, 1, 0, 0}))
	defer tile_tile_data_destroy(&data)
	layer, ok := expect_layer(t, &data, "l")
	defer tile_layer_destroy(&layer)
	if !ok {
		return
	}
	feature, err := tile_layer_feature(&layer, 0)
	defer tile_data_feature_destroy(&feature)
	if !testing.expect(t, err == nil) {
		return
	}
	first := mln_style.Feature_Value("w")
	properties := mln_style.geometry_tile_feature_properties(&feature.geometry_tile_feature)
	if !testing.expect_value(t, mln_style.sorted_map_len(properties), 1) {
		return
	}
	key, value, _ := mln_style.sorted_map_get_index(properties, 0)
	testing.expect_value(t, key, "k")
	testing.expect(t, mln_style.feature_value_equal(value, &first))
	expect_property(t, &feature, "k", "w")
}

// A value is the first tag's whose key is the name, whatever place in a
// key table that repeats the name the tag points to; a name the table
// lacks has none.
@(test)
tile__vector_tile_test__values_are_found_by_key_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		keys:     []string,
		tags:     []u64,
		key:      string,
		expected: Maybe(string),
	}
	cases := [7]Case {
		{{"k", "j"}, {1, 0, 0, 1}, "k", "w"},
		{{"k", "j"}, {1, 0, 0, 1}, "j", "v"},
		{{"k", "j"}, {1, 0}, "k", nil},
		{{"k", "j"}, {1, 0}, "missing", nil},
		{{"k", "k"}, {1, 1, 0, 0}, "k", "w"},
		{{"k", "k"}, {0, 0, 1, 1}, "k", "v"},
		{{"k", "k"}, {0, 0}, "missing", nil},
	}
	for c in cases {
		data := mvt_data(tile_with_keys_and_tags(c.keys, c.tags))
		defer tile_tile_data_destroy(&data)
		layer, ok := expect_layer(t, &data, "l")
		defer tile_layer_destroy(&layer)
		if !ok {
			return
		}
		feature, err := tile_layer_feature(&layer, 0)
		defer tile_data_feature_destroy(&feature)
		if !testing.expect(t, err == nil) {
			return
		}
		expect_property(t, &feature, c.key, c.expected, fmt.tprintf("%v %v %s", c.keys, c.tags, c.key))
	}
}

// The fixtures read without errors, with their layers in the order they
// come in (MVT's sorted), and their features' ids and properties.
@(test)
tile__vector_tile_test__fixtures_read_their_layers_and_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The MLT decoder keeps a codec per thread.
	defer support.run_thread_destructors()
	Case :: struct {
		data:        Tile_Tile_Data,
		layer_names: [2]string,
	}
	cases := make([dynamic]Case)
	defer delete(cases)
	defer for &c in cases {
		tile_tile_data_destroy(&c.data)
	}
	append(&cases, Case{mvt_data(slice.clone_to_dynamic(mvt_bytes())), {"admin", "water"}})
	when FEATURE_MLT {
		append(&cases, Case{mlt_tile_create(shared_copy(mlt_bytes())), {"water", "admin"}})
		append(&cases, Case{mlt_tile_create(shared_copy(mlt_fast_pfor_bytes())), {"water", "admin"}})
	}
	for &c, i in cases {
		names: []string
		defer {
			for name in names {
				delete(name)
			}
			delete(names, context.allocator)
		}
		#partial switch &tile in c.data {
		case ^Mvt_Tile:
			names_err: Tile_Error
			names, names_err = mvt_tile_layer_names(tile)
			testing.expectf(t, names_err == nil, "case %d", i)
		case ^Mlt_Tile:
			when FEATURE_MLT {
				names = mlt_tile_layer_names(tile)
			}
		case:
			testing.fail(t)
		}
		testing.expectf(t, slice.equal(names, c.layer_names[:]), "case %d: %v", i, names)
		first := read_all(&c.data)
		defer delete(first.? or_else "")
		testing.expectf(t, first == nil, "case %d: %v", i, first)
		invalid, invalid_some, invalid_err := tile_tile_data_layer(&c.data, "invalid")
		defer tile_layer_destroy(&invalid)
		testing.expectf(t, invalid_err == nil && !invalid_some, "case %d", i)

		layer, ok := expect_layer(t, &c.data, "admin")
		defer tile_layer_destroy(&layer)
		if !ok {
			return
		}
		testing.expectf(t, tile_layer_len(&layer) == 17154, "case %d", i)
		past, error := tile_layer_feature(&layer, 17154)
		defer tile_data_feature_destroy(&past)
		_, out_of_range := error.(mln_style.Out_Of_Range)
		testing.expectf(t, out_of_range, "case %d", i)
		testing.expect_value(t, error_text(error), "index 17154 is out of range for 17154 elements")

		feature, feature_err := tile_layer_feature(&layer, 0)
		defer tile_data_feature_destroy(&feature)
		if !testing.expectf(t, feature_err == nil, "case %d", i) {
			return
		}
		view := &feature.geometry_tile_feature
		testing.expectf(t, mln_style.geometry_tile_feature_feature_type(view) == .Line_String, "case %d", i)
		id := mln_style.geometry_tile_feature_id(view, context.temp_allocator)
		one := mln_style.Identifier(u64(1))
		testing.expectf(t, mln_style.identifier_equal(&id, &one), "case %d: %v", i, id)
		properties := mln_style.geometry_tile_feature_properties(view)
		testing.expectf(t, mln_style.sorted_map_len(properties) == 3, "case %d", i)
		property, has_property := mln_style.sorted_map_get(properties, "disputed")
		value, has_value := mln_style.geometry_tile_feature_value(view, "disputed", context.temp_allocator)
		testing.expectf(t, has_property == has_value, "case %d", i)
		if has_property && has_value {
			testing.expectf(t, mln_style.feature_value_equal(property, &value), "case %d", i)
		}
		_, has_invalid := mln_style.geometry_tile_feature_value(view, "invalid", context.temp_allocator)
		testing.expectf(t, !has_invalid, "case %d", i)
	}
}

// A truncation or some overwritten bytes of a tile. Free it with
// `mutation_destroy`.
@(private)
Mutation :: union #no_nil {
	testkit.Sample_Index, // A truncation.
	Mutation_Overwrite,
}

@(private)
Mutation_Overwrite :: distinct [dynamic]Mutation_Overwrite_Byte // Owned.

// Where, and the byte written there.
@(private)
Mutation_Overwrite_Byte :: struct {
	at:   testkit.Sample_Index,
	byte: u8,
}

@(private)
mutation_destroy :: proc(self: ^Mutation) {
	if overwrite, ok := self.(Mutation_Overwrite); ok {
		delete(overwrite)
	}
	self^ = testkit.Sample_Index(0)
}

// Truncations, and overwrites of at least one and fewer than `bytes_` bytes:
// one drawn from `context.random_generator`. Returns memory from `allocator`;
// free it with `mutation_destroy`.
@(private)
mutation :: proc(bytes_: int, allocator := context.allocator) -> Mutation {
	if rand.int_max(2) == 0 {
		return testkit.sample_index_any()
	}
	count := rand.int_range(1, bytes_)
	overwrite := make(Mutation_Overwrite, 0, count, allocator)
	for _ in 0 ..< count {
		index := testkit.sample_index_any()
		append(&overwrite, Mutation_Overwrite_Byte{index, u8(rand.uint32() & 0xff)})
	}
	return overwrite
}

// Returns memory from `allocator`.
@(private)
mutate :: proc(data: []u8, mutation: ^Mutation, allocator := context.allocator) -> [dynamic]u8 {
	mutated: [dynamic]u8
	switch &m in mutation {
	case testkit.Sample_Index:
		mutated = slice.clone_to_dynamic(data[:testkit.sample_index_index(m, len(data))], allocator)
	case Mutation_Overwrite:
		mutated = slice.clone_to_dynamic(data, allocator)
		for overwrite in m {
			index := testkit.sample_index_index(overwrite.at, len(mutated))
			mutated[index] = overwrite.byte
		}
	}
	return mutated
}

@(test)
tile__vector_tile_test__mutated_mvt_tiles_do_not_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, 64, proc(t: ^testing.T) {
		mutation_ := mutation(8)
		defer mutation_destroy(&mutation_)
		data := mvt_data(mutate(mvt_bytes(), &mutation_))
		defer tile_tile_data_destroy(&data)
		if tile, ok := data.(^Mvt_Tile); ok {
			names, _ := mvt_tile_layer_names(tile, context.temp_allocator)
			_ = names
		}
		first := read_all(&data)
		delete(first.? or_else "")
	})
}

when FEATURE_MLT {
	@(test)
	tile__vector_tile_test__mutated_mlt_tiles_do_not_panic :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The MLT decoder keeps a codec per thread.
		defer support.run_thread_destructors()
		testkit.proptest(t, 64, proc(t: ^testing.T) {
			mutation_ := mutation(8)
			defer mutation_destroy(&mutation_)
			fast_pfor := rand.int_max(2) == 1
			fixture := mlt_fast_pfor_bytes() if fast_pfor else mlt_bytes()
			tile := mlt_tile_create(mln_wire.shared_bytes_create(mutate(fixture, &mutation_)))
			names := mlt_tile_layer_names(tile, context.temp_allocator)
			_ = names
			data := Tile_Tile_Data(tile)
			defer tile_tile_data_destroy(&data)
			first := read_all(&data)
			delete(first.? or_else "")
		})
	}
}
