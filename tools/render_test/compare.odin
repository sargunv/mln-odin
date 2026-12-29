package mln_tools_render_test

// The comparison of a test's render with its expected images, and of a query
// test's features with its expected features.

import "base:runtime"
import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"
import image_diff "mln:tools/image_diff"

// The files in `dir` whose names start with "expected" and end with
// `extension`, sorted by name. Returns memory from `allocator`; free it with
// `strings_destroy`.
@(private, require_results)
expected_files :: proc(dir, extension: string, allocator := context.allocator) -> [dynamic]string {
	files := make([dynamic]string, allocator)
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		return files
	}
	for entry in entries {
		_, ok := support.utf8_validate(transmute([]u8)entry.name)
		if ok && strings.has_prefix(entry.name, "expected") && strings.has_suffix(entry.name, extension) {
			append(&files, support.path_join(dir, entry.name, allocator))
		}
	}
	slice.sort(files[:])
	return files
}

// How a render compares with the closest of its expected images. Free it with
// `image_comparison_destroy`.
@(private)
Image_Comparison :: struct {
	// The fraction of the pixels that differ.
	difference: f64,
	// The expected image's PNG.
	expected:   [dynamic]u8, // Owned.
	// The differing pixels, drawn over a faded copy of the render.
	diff:       mln_style.Premultiplied_Image, // Owned.
}

@(private)
image_comparison_destroy :: proc(self: ^Image_Comparison) {
	delete(self.expected)
	mln_style.bitmap_image_destroy(&self.diff)
	self^ = {}
}

// Compares `actual` with each of `expected`, PNG files, and returns the closest:
// the one with the fewest differing pixels. An expected image of another size
// differs in every pixel.
//
// Fails when there is no expected image, or one doesn't read or decode; the text
// lives in temp memory. Returns memory from `allocator`; free it with
// `image_comparison_destroy`.
@(private, require_results)
compare_image :: proc(
	actual: ^mln_style.Premultiplied_Image,
	expected: []string,
	threshold: f64,
	allocator := context.allocator,
) -> (
	comparison: Image_Comparison,
	err: Maybe(string),
) {
	closest: Maybe(Image_Comparison)
	kept := false
	defer if best, ok := &closest.?; ok && !kept {
		image_comparison_destroy(best)
	}
	for file in expected {
		png, read_err := os.read_entire_file(file, allocator)
		if read_err != nil {
			return {}, fmt.tprintf("Failed to read %s: %s", file, common.io_error_text(read_err))
		}
		defer delete(png, allocator)
		image, decode_err := mln_engine.decode_image(png, allocator)
		if decode_err != nil {
			return {}, fmt.tprintf("Failed to decode %s: %s", file, decode_err.message)
		}
		defer mln_style.bitmap_image_destroy(&image)
		diff := mln_style.bitmap_image_make(mln_style.Premultiplied, actual.size, allocator)
		defer mln_style.bitmap_image_destroy(&diff)
		difference := 1.0
		if image.size == actual.size {
			pixels, diff_err := image_diff.differing_pixels(
				actual.data[:],
				image.data[:],
				actual.size.width,
				actual.size.height,
				threshold,
				diff.data[:],
			)
			if diff_err != nil {
				return {}, fmt.tprintf("Failed to compare with %s: an image's data isn't its size's", file)
			}
			difference = f64(pixels) / f64(mln_style.size_area(actual.size))
		}
		best, ok := &closest.?
		if !ok || difference < best.difference {
			if ok {
				image_comparison_destroy(best)
			}
			closest = Image_Comparison{difference, slice.clone_to_dynamic(png, allocator), diff}
			diff = {}
		}
		if difference == 0.0 {
			break
		}
	}
	best, ok := closest.?
	if !ok {
		return {}, "The test has no expected image"
	}
	kept = true
	return best, nil
}

// The JSON of query results, as `expected.json` holds them: each feature's
// GeoJSON with its `source`, its `sourceLayer` if it has one, and its `state`.
// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private, require_results)
features_json :: proc(features: []mln_engine.Tile_Feature, allocator := context.allocator) -> serde_json.Value {
	// Inserts `value`, which it takes over.
	insert :: proc(json_: ^serde_json.Object, key: string, value: serde_json.Value, allocator: runtime.Allocator) {
		if old, replaced := serde_json.object_insert(json_, strings.clone(key, allocator), value); replaced {
			serde_json.value_destroy(&old, allocator)
		}
	}
	array := make(serde_json.Array, 0, len(features), allocator)
	for &feature in features {
		base := mln_engine.tile_feature_to_geojson_feature(&feature)
		defer mln_style.feature_destroy(&base)
		geojson_feature := mln_style.feature_from_feature(&base)
		defer geojson.feature_destroy(&geojson_feature)
		json_ := geojson.json_object_from_feature(&geojson_feature, allocator)
		insert(&json_, "source", serde_json.value_from_str(feature.source, allocator), allocator)
		if feature.source_layer != "" {
			insert(&json_, "sourceLayer", serde_json.value_from_str(feature.source_layer, allocator), allocator)
		}
		state := mln_style.Feature_Value(&feature.state) // Borrowed.
		insert(&json_, "state", mln_style.json_from_value(&state, allocator), allocator)
		append(&array, json_)
	}
	return array
}

// Whether `actual` and `expected` are equal JSON, with numbers, and strings that
// start with numbers, equal to six significant digits, as GL JS's harness
// compares them.
@(private, require_results)
json_equal :: proc(actual, expected: ^serde_json.Value) -> bool {
	value_of :: proc(json_: ^serde_json.Value) -> mln_style.Feature_Value {
		copied := serde_json.value_clone(json_^)
		return mln_style.feature_value_from_json(copied)
	}
	a, b := value_of(actual), value_of(expected)
	defer mln_style.feature_value_destroy(&a)
	defer mln_style.feature_value_destroy(&b)
	return deep_equal(&a, &b)
}

// A line diff of `actual`'s and `expected`'s pretty JSON, as HTML. Returns
// memory from `allocator`; free it with `delete`.
@(private, require_results)
json_diff :: proc(actual, expected: ^serde_json.Value, allocator := context.allocator) -> string {
	lines_of :: proc(json_: ^serde_json.Value) -> []string {
		lines := make([dynamic]string, context.temp_allocator)
		rest := serde_json.to_string_pretty(json_^, context.temp_allocator)
		for line in support.lines_next(&rest) {
			append(&lines, line)
		}
		return lines[:]
	}
	a, e := lines_of(actual), lines_of(expected)
	diff := strings.builder_make(allocator)
	strings.write_string(&diff, "<pre>\n")
	for i in 0 ..< max(len(a), len(e)) {
		switch {
		case i < len(a) && i < len(e) && a[i] == e[i]:
			strings.write_string(&diff, escape(a[i], context.temp_allocator))
			strings.write_byte(&diff, '\n')
		case i < len(a) && i < len(e):
			strings.write_string(&diff, "<b>-")
			strings.write_string(&diff, escape(e[i], context.temp_allocator))
			strings.write_string(&diff, "</b>\n<b>+")
			strings.write_string(&diff, escape(a[i], context.temp_allocator))
			strings.write_string(&diff, "</b>\n")
		case i < len(a):
			strings.write_byte(&diff, '+')
			strings.write_string(&diff, escape(a[i], context.temp_allocator))
			strings.write_byte(&diff, '\n')
		case:
			strings.write_byte(&diff, '-')
			strings.write_string(&diff, escape(e[i], context.temp_allocator))
			strings.write_byte(&diff, '\n')
		}
	}
	strings.write_string(&diff, "</pre>")
	return strings.to_string(diff)
}

// `text` with HTML's special characters escaped. Returns memory from
// `allocator`; free it with `delete`.
@(private, require_results)
escape :: proc(text: string, allocator := context.allocator) -> string {
	b := strings.builder_make(0, len(text), allocator)
	for i in 0 ..< len(text) {
		switch text[i] {
		case '&':
			strings.write_string(&b, "&amp;")
		case '<':
			strings.write_string(&b, "&lt;")
		case '>':
			strings.write_string(&b, "&gt;")
		case '"':
			strings.write_string(&b, "&quot;")
		case:
			strings.write_byte(&b, text[i])
		}
	}
	return strings.to_string(b)
}

@(private = "file", require_results)
number :: proc(value: ^mln_style.Feature_Value) -> (result: f64, ok: bool) {
	#partial switch n in value {
	case u64:
		return f64(n), true
	case i64:
		return f64(n), true
	case f64:
		return n, true
	}
	return 0, false
}

// `n` cut to six significant digits, twice, so that cutting a cut number doesn't
// change it (`floor(8.16598 * 100000) / 100000` is 8.16597).
@(private = "file", require_results)
strip_precision :: proc(n: f64) -> f64 {
	if n == 0.0 {
		return n
	}
	multiplier := math.pow(f64(10.0), support.max_num(6.0 - support.ceil(libc.log10(abs(n))), 0.0))
	once := support.floor(n * multiplier) / multiplier
	return support.floor(once * multiplier) / multiplier
}

@(private = "file", require_results)
deep_equal :: proc(a, b: ^mln_style.Feature_Value) -> bool {
	x_number, a_is_number := number(a)
	y_number, b_is_number := number(b)
	if a_is_number && b_is_number {
		return strip_precision(x_number) == strip_precision(y_number)
	}
	#partial switch &x in a {
	case [dynamic]mln_style.Feature_Value:
		if y, ok := &b.([dynamic]mln_style.Feature_Value); ok {
			if len(x) != len(y) {
				return false
			}
			for &element, i in x {
				deep_equal(&element, &y[i]) or_return
			}
			return true
		}
	case ^mln_style.Value_Object:
		if y, ok := b.(^mln_style.Value_Object); ok {
			if mln_style.sorted_map_len(x) != mln_style.sorted_map_len(y) {
				return false
			}
			it := mln_style.sorted_map_iter(x)
			for key, value in mln_style.sorted_map_iter_next(&it) {
				other := mln_style.sorted_map_get(y, key) or_return
				deep_equal(value, other) or_return
			}
			return true
		}
	case string:
		if y, ok := b.(string); ok && x != y {
			prefix_x, x_ok := support.parse_f64(mln_style.float_prefix(x))
			prefix_y, y_ok := support.parse_f64(mln_style.float_prefix(y))
			return x_ok && y_ok && strip_precision(prefix_x) == strip_precision(prefix_y)
		}
	}
	return mln_style.feature_value_equal(a, b)
}
