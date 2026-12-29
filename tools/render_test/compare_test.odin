#+test
#+private file
package mln_tools_render_test

import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

solid :: proc(rgba: [4]u8) -> mln_style.Premultiplied_Image {
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 4})
	for &channel, i in image.data {
		channel = rgba[i % 4]
	}
	return image
}

// Takes ownership of `image`. The path is in temp memory.
write_png :: proc(t: ^testing.T, dir, name: string, image: mln_style.Premultiplied_Image) -> string {
	image := image
	defer mln_style.bitmap_image_destroy(&image)
	path := support.path_join(dir, name, context.temp_allocator)
	png_ := mln_engine.encode_png(&image)
	defer delete(png_)
	testing.expect_value(t, os.write_entire_file(path, png_[:]), nil)
	return path
}

@(test)
compare__tests__the_closest_expected_image_wins :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	red := write_png(t, dir, "expected.png", solid({255, 0, 0, 255}))
	blue := write_png(t, dir, "expected-other.png", solid({0, 0, 255, 255}))
	small := write_png(t, dir, "expected-small.png", mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 2}))
	files := expected_files(dir, ".png")
	defer strings_destroy(&files)
	testing.expect(t, slice.equal(files[:], []string{blue, small, red}))

	actual := solid({0, 0, 255, 255})
	defer mln_style.bitmap_image_destroy(&actual)
	{
		compared, err := compare_image(&actual, {red, blue}, 0.1)
		defer image_comparison_destroy(&compared)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, compared.difference, 0.0)
		png_, read_err := os.read_entire_file(blue, context.temp_allocator)
		testing.expect_value(t, read_err, nil)
		testing.expect(t, slice.equal(compared.expected[:], png_))
	}

	{
		green := solid({0, 255, 0, 255})
		defer mln_style.bitmap_image_destroy(&green)
		compared, err := compare_image(&green, {small, red}, 0.1)
		defer image_comparison_destroy(&compared)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, compared.difference, 1.0)
	}
	{
		compared, err := compare_image(&actual, {}, 0.1)
		defer image_comparison_destroy(&compared)
		testing.expect(t, err != nil)
	}
}

@(test)
compare__tests__json_compares_to_six_significant_digits :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The JSON of `text`, in temp memory.
	json_ :: proc(t: ^testing.T, text: string) -> serde_json.Value {
		value, err := serde_json.from_str(text, context.temp_allocator)
		testing.expectf(t, err == nil, "%s parses", text)
		return value
	}
	// `json_equal` of two texts.
	equal :: proc(t: ^testing.T, actual, expected: string) -> bool {
		actual_, expected_ := json_(t, actual), json_(t, expected)
		return json_equal(&actual_, &expected_)
	}
	testing.expect(t, equal(t, `[{"a": 1.0000001, "b": "2.0000001px"}]`, `[{"b": "2px", "a": 1}]`))
	testing.expect(t, !equal(t, `{"a": 1.00001}`, `{"a": 1}`))
	testing.expect(t, !equal(t, `{"a": 1}`, `{"a": 1, "b": 2}`))
	testing.expect(t, !equal(t, `"a"`, `"b"`))
	actual, expected := json_(t, "[1, 2]"), json_(t, "[1, 3]")
	diff := json_diff(&actual, &expected)
	defer delete(diff)
	testing.expect(t, strings.contains(diff, "<b>-  3</b>\n<b>+  2</b>"))
}
