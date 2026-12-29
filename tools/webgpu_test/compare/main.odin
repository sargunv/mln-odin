// `compare <style.json> <width> <height> <scale> <frame.rgba>...`: draws the still
// image of a style on this system's backend, `width * height` logical pixels at
// `scale`, and compares each frame, a browser's, with it as the render tests compare
// images. A frame's file is its premultiplied RGBA texels. Exits with status 0 when
// every frame is within the render tests' default tolerance, 1 when one isn't or
// nothing was drawn, and 2 on a usage error.
package mln_tools_webgpu_test_compare

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_style "mln:style"
import "mln:support"
import image_diff "mln:tools/image_diff"
import render_test "mln:tools/render_test"

// The process exits with its memory.
@(private)
main :: proc() {
	context.allocator = support.process_allocator()
	if len(os.args) < 6 {
		usage()
	}
	width, width_ok := strconv.parse_uint(os.args[2])
	height, height_ok := strconv.parse_uint(os.args[3])
	scale, scale_ok := strconv.parse_f64(os.args[4])
	style, style_err := os.read_entire_file(os.args[1], context.allocator)
	if !width_ok || !height_ok || !scale_ok || style_err != nil {
		usage()
	}
	expected, err := still_image(string(style), {u32(width), u32(height)}, scale)
	if err != nil {
		fmt.eprintfln("%s: %s", os.args[1], err.message)
		os.exit(1)
	}
	failed := false
	for path in os.args[5:] {
		actual, read_err := os.read_entire_file(path, context.allocator)
		if read_err != nil {
			fmt.eprintfln("cannot read %s", path)
			os.exit(1)
		}
		size := expected.size
		differing, diff_err := image_diff.differing_pixels(
			actual,
			expected.data[:],
			size.width,
			size.height,
			render_test.DEFAULT_THRESHOLD,
		)
		name := os.stem(path)
		if diff_err != nil {
			fmt.printfln("FAIL %s: its data isn't of %d x %d pixels", name, size.width, size.height)
			failed = true
			continue
		}
		equal := 0
		for i := 0; i < len(actual); i += 4 {
			equal += int((^[4]u8)(&actual[i])^ == (^[4]u8)(&expected.data[i])^)
		}
		pixels := int(size.width) * int(size.height)
		difference := f64(differing) / f64(pixels)
		ok := difference <= render_test.DEFAULT_ALLOWED
		fmt.printfln(
			"%s %s: %d of %d pixels differ (%d are equal byte for byte)",
			"PASS" if ok else "FAIL",
			name,
			differing,
			pixels,
			equal,
		)
		failed ||= !ok
	}
	os.exit(1 if failed else 0)
}

// The error lives in temp memory.
@(private = "file")
still_image :: proc(
	style: string,
	size: mln_style.Size,
	scale: f64,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	context_options: mln_engine.Context_Options
	context_ := mln_rs.context_(&context_options) or_return
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.map_mode = .Static
	options.size = size
	options.scale_factor = scale
	map_ := mln_engine.context_create_map(&context_, options) or_return
	mln_engine.map_set_target(&map_, mln_engine.Map_Target_Offscreen{size = size}) or_return
	if style_err := mln_engine.map_set_style_json(&map_, style); style_err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_style.style_load_error_format(&text, style_err)
		return {}, mln_style.error_failed(strings.to_string(text))
	}
	return mln_engine.map_render_still(&map_)
}

@(private = "file")
usage :: proc() -> ! {
	fmt.eprintln("Usage: compare <style.json> <width> <height> <scale> <frame.rgba>...")
	os.exit(2)
}
