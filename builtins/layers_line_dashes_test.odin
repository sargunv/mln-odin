#+test
#+private file
package mln_builtins

import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Whether every byte of `alphas` is 255.
all_solid :: proc(alphas: []u8) -> bool {
	for alpha in alphas {
		if alpha != 255 {
			return false
		}
	}
	return true
}

@(test)
layers__line__dashes__tests__a_dash_array_of_fewer_than_two_parts_or_no_length_is_solid :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		cap:  Line_Pattern_Cap,
		rows: u32,
	}
	for dasharray in ([][]f32{{}, {3.0}, {0.0, 0.0}, {-2.0, 1.0}, {math.nan_f32(), 1.0}}) {
		for c in ([]Case{{.Square, 1}, {.Round, 15}}) {
			texture := dash_pattern_texture_make({2.0, 1.0}, dasharray, c.cap)
			defer dash_pattern_texture_destroy(&texture)
			testing.expect_value(t, texture.from.width, 3.0)
			testing.expectf(t, texture.to.width == 256.0, "%v", dasharray)
			image, has_image := &texture.image.?
			if !testing.expect(t, has_image) {
				return
			}
			start := int(c.rows * image.size.width)
			end := int(2 * c.rows * image.size.width)
			testing.expectf(t, all_solid(image.data[start:end]), "%v", dasharray)
			atlas := dash_atlas_default()
			defer dash_atlas_destroy(&atlas)
			testing.expectf(t, dash_atlas_add(&atlas, dasharray, c.cap) == SOLID_DASH, "%v", dasharray)
		}
	}
}

@(test)
layers__line__dashes__tests__any_dash_array_makes_a_pattern :: proc(t: ^testing.T) {
	testkit.begin(t)
	many: [100]f32
	for i in 0 ..< len(many) {
		many[i] = f32(i % 7) - 2.0
	}
	for dasharray in ([][]f32{{1.0, -0.5}, {-1.0, 3.0, 2.0}, {0.0, 2.0}, {2.0, 0.0}, {0.0, 1.0, 0.0}, {math.INF_F32, 1.0}, {1e-30, 1e30}, {max(f32), max(f32)}, many[:]}) {
		for cap_ in ([]Line_Pattern_Cap{.Square, .Round}) {
			texture := dash_pattern_texture_make(dasharray, dasharray, cap_)
			defer dash_pattern_texture_destroy(&texture)
			testing.expectf(t, texture.size.width == 256, "%v", dasharray)
			testing.expect_value(t, texture.from, texture.to)
			dash_atlas := dash_atlas_default()
			defer dash_atlas_destroy(&dash_atlas)
			dash_atlas_add(&dash_atlas, dasharray, cap_)
			line_atlas := line_atlas_default()
			defer line_atlas_destroy(&line_atlas)
			line_atlas_add(&line_atlas, dasharray, dasharray, cap_)
		}
	}
}

@(test)
layers__line__dashes__tests__a_dash_atlas_adds_each_pattern_once_below_its_solid_row :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas := dash_atlas_default()
	defer dash_atlas_destroy(&atlas)
	square := dash_atlas_add(&atlas, {2.0, 1.0}, .Square)
	testing.expect_value(t, square, Dash_Entry{y = 1.0, height = 0.0, width = 3.0})
	// A round pattern takes 15 rows, and its entry is its middle one.
	round := dash_atlas_add(&atlas, {2.0, 1.0}, .Round)
	testing.expect_value(t, round, Dash_Entry{y = 9.0, height = 14.0, width = 3.0})
	testing.expect_value(t, dash_atlas_add(&atlas, {2.0, 1.0}, .Square), square)
	testing.expect_value(t, dash_atlas_add(&atlas, {2.0, 1.0}, .Round), round)
	testing.expect_value(t, dash_atlas_add(&atlas, {1.0, 1.0}, .Square).y, 17.0)

	image := &atlas.image
	testing.expect_value(t, [2]u32{image.size.width, image.size.height}, [2]u32{256, 32})
	testing.expect(t, all_solid(image.data[:256]), "the solid row")
}

@(test)
layers__line__dashes__tests__a_full_dash_atlas_makes_further_patterns_solid :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas := dash_atlas_default()
	defer dash_atlas_destroy(&atlas)
	patterns := (MAX_DASH_ATLAS_HEIGHT - 1) / 15
	for i in 0 ..< patterns {
		testing.expectf(t, dash_atlas_add(&atlas, {1.0, f32(i) + 1.0}, .Round) != SOLID_DASH, "pattern %d", i)
	}
	testing.expect_value(t, dash_atlas_add(&atlas, {1.0, 0.5}, .Round), SOLID_DASH)
	testing.expect_value(t, dash_atlas_add(&atlas, {1.0, 0.5}, .Square), SOLID_DASH)
	testing.expect_value(t, atlas.image.size.height, MAX_DASH_ATLAS_HEIGHT)
}

@(test)
layers__line__dashes__tests__a_line_atlas_keeps_only_the_patterns_asked_for_since_it_last_dropped_the_unused :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	cap_ := Line_Pattern_Cap.Square
	steady, fading := []f32{2.0, 1.0}, []f32{4.0, 1.0}
	atlas := line_atlas_default()
	defer line_atlas_destroy(&atlas)
	line_atlas_add(&atlas, steady, steady, cap_)
	line_atlas_add(&atlas, steady, fading, cap_)
	line_atlas_drop_unused(&atlas)
	testing.expect(t, line_atlas_get(&atlas, steady, steady, cap_) != nil)
	testing.expect(t, line_atlas_get(&atlas, steady, fading, cap_) != nil)

	line_atlas_add(&atlas, steady, fading, cap_)
	line_atlas_drop_unused(&atlas)
	testing.expect(t, line_atlas_get(&atlas, steady, steady, cap_) == nil)
	testing.expect(t, line_atlas_get(&atlas, steady, fading, cap_) != nil)

	line_atlas_drop_unused(&atlas)
	testing.expect(t, line_atlas_get(&atlas, steady, fading, cap_) == nil)
}

// Generated dash arrays make the texels and the positions that the oracle's
// make (testdata/layers_line/README.md).
@(test)
port__layers__line__dashes__generated_patterns_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/layers_line/dashes.jsonl")
	text, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(read_err))
		return
	}
	defer delete(text)
	rest := string(text)
	line_number := 0
	for line in strings.split_lines_iterator(&rest) {
		line_number += 1
		doc: serde_json.Document
		defer serde_json.document_destroy(&doc)
		if err := serde_json.document_parse(&doc, line); err != nil {
			testing.expectf(t, false, "line %d is not JSON", line_number)
			return
		}
		dasharray, other := golden_numbers(doc.root, "dashes"), golden_numbers(doc.root, "other")
		round, _ := serde_json.value_as_bool(golden_member(doc.root, "round"))
		cap_: Line_Pattern_Cap = .Round if round else .Square

		atlas := dash_atlas_default()
		defer dash_atlas_destroy(&atlas)
		entry := dash_atlas_add(&atlas, floats(dasharray), cap_)
		expect_numbers(t, line_number, doc.root, "entry", {entry.y, entry.height, entry.width})
		image := &atlas.image
		expect_size(t, line_number, doc.root, "size", image.size.width, image.size.height)
		hash := u64(0xcbf29ce484222325)
		for alpha in image.data {
			hash = (hash ~ u64(alpha)) * 0x100000001b3
		}
		fnv, _ := serde_json.value_as_str(golden_member(doc.root, "fnv"))
		expected_hash, _ := strconv.parse_u64_of_base(fnv, 16)
		testing.expectf(t, hash == expected_hash, "line %d: the texels of %v", line_number, floats(dasharray))

		texture := dash_pattern_texture_make(floats(dasharray), floats(other), cap_)
		defer dash_pattern_texture_destroy(&texture)
		from, to := &texture.from, &texture.to
		expect_numbers(t, line_number, doc.root, "from", {from.width, from.height, from.y})
		expect_numbers(t, line_number, doc.root, "to", {to.width, to.height, to.y})
		size := texture.size
		expect_size(t, line_number, doc.root, "texture", size.width, size.height)
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, line_number, 256)
}

// The member `key` of `v`, or null.
golden_member :: proc(v: serde_json.Value, key: string) -> serde_json.Value {
	member, _ := serde_json.value_get(v, key)
	return member
}

// The integers of the list that is the member `key` of `v`. In temp memory.
golden_numbers :: proc(v: serde_json.Value, key: string) -> []u32 {
	numbers := make([dynamic]u32, context.temp_allocator)
	list, _ := golden_member(v, key).(serde_json.Array)
	for item in list {
		number, _ := serde_json.value_as_i64(item)
		append(&numbers, u32(number))
	}
	return numbers[:]
}

// The floats of these bits. In temp memory.
floats :: proc(bits_: []u32) -> []f32 {
	values := make([dynamic]f32, context.temp_allocator)
	for b in bits_ {
		append(&values, transmute(f32)b)
	}
	return values[:]
}

// Compares floats by their bits.
expect_numbers :: proc(t: ^testing.T, line_number: int, v: serde_json.Value, key: string, got: [3]f32) {
	expected := golden_numbers(v, key)
	testing.expectf(
		t,
		len(expected) == 3 && transmute([3]u32)got == {expected[0], expected[1], expected[2]},
		"line %d, %s: %v, not %v",
		line_number,
		key,
		got,
		floats(expected),
	)
}

expect_size :: proc(t: ^testing.T, line_number: int, v: serde_json.Value, key: string, width, height: u32) {
	expected := golden_numbers(v, key)
	testing.expectf(
		t,
		len(expected) == 2 && width == expected[0] && height == expected[1],
		"line %d, %s: %d by %d, not %v",
		line_number,
		key,
		width,
		height,
		expected,
	)
}
