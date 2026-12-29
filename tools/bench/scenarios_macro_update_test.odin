#+test
#+private file
package mln_tools_bench

import "core:fmt"
import "core:strings"
import "core:testing"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
scenarios__macro__update__tests__markers_are_round_and_ringed :: proc(t: ^testing.T) {
	testkit.begin(t)
	random := Random(5)
	image := marker(0, &random)
	defer mln_style.style_image_destroy(&image)
	pixels := mln_style.style_image_pixels(&image)
	if !testing.expect(t, pixels != nil) do return
	if !testing.expect(t, len(pixels.data) >= (12 * 24 + 12 + 1) * 4) do return
	pixel :: proc(pixels: ^mln_style.Premultiplied_Image, x, y: int) -> [4]u8 {
		at := (y * 24 + x) * 4
		return {pixels.data[at], pixels.data[at + 1], pixels.data[at + 2], pixels.data[at + 3]}
	}
	testing.expect_value(t, pixel(pixels, 0, 0), [4]u8{0, 0, 0, 0})
	testing.expect_value(t, pixel(pixels, 12, 2), [4]u8{255, 255, 255, 255})
	testing.expect_value(t, pixel(pixels, 12, 12)[3], 255)
}

@(test)
scenarios__macro__update__tests__the_overlay_has_each_kind_of_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	random := Random(2)
	expected := [4]string{"line", "fill", "circle", "symbol"}
	for kind, index in expected {
		layer := overlay_layer(index, &random)
		defer serde_json.value_destroy(&layer)
		actual, ok := serde_json.value_as_str(serde_json.value_index(layer, "type"))
		testing.expect(t, ok)
		testing.expect_value(t, actual, kind)
	}
}

// The golden update.txt of testdata/macro-01: the layers and the images that
// the scenarios draw from `Random`, in the oracle's order.
@(test)
port__scenarios__macro__update__the_layers_and_markers_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := support.path_join(testkit.package_file("testdata/macro-01"), "update.txt", context.temp_allocator)
	contents, err := read(path, context.temp_allocator)
	testing.expect_value(t, err, nil)
	lines := string(contents)
	next :: proc(lines: ^string) -> string {
		line, _ := strings.split_lines_iterator(lines)
		return line
	}
	random := Random(2)
	for index in 0 ..< 20 {
		layer := overlay_layer(index, &random)
		defer serde_json.value_destroy(&layer)
		text := serde_json.to_string(layer)
		defer delete(text)
		testing.expect_value(t, text, next(&lines))
	}
	random = Random(5)
	for index in 0 ..< 3 {
		image := marker(index, &random)
		defer mln_style.style_image_destroy(&image)
		testing.expect_value(t, image.id, next(&lines))
		pixels := mln_style.style_image_pixels(&image)
		if !testing.expect(t, pixels != nil) do return
		if !testing.expect_value(t, len(pixels.data), 24 * 24 * 4) do return
		for y in 0 ..< 24 {
			row := strings.builder_make(context.temp_allocator)
			for x in 0 ..< 24 {
				if x > 0 {
					strings.write_byte(&row, ' ')
				}
				for byte_ in pixels.data[(y * 24 + x) * 4:][:4] {
					fmt.sbprintf(&row, "%02x", byte_)
				}
			}
			testing.expect_value(t, strings.to_string(row), next(&lines))
		}
	}
	testing.expect_value(t, lines, "")
}
