#+test
#+private file
package mln_plugins_vector_sprites

import "core:fmt"
import "core:image/png"
import "core:os"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support/testkit"

// The documents of testdata.
DOCUMENTS :: [?]string{"shapes", "strokes", "paths", "gradients", "groups", "clips", "styles", "aspect"}

SQUARE :: `<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"><rect width="4" height="4" fill="#102030"/></svg>`

// The sprite is in temp memory.
prepare :: proc(
	options: string,
	file: Maybe(string) = nil,
	density: f32 = 1,
) -> (
	sprite: mln_plugin.Prepared_Sprite_Pixels,
	err: mln_plugin.Error,
) {
	request := mln_plugin.Sprite_Request {
		name    = "test",
		options = options,
		data    = transmute([]u8)file.? if file != nil else nil,
		density = density,
	}
	prepared := svg_type.prepare(&Svg{}, &request, context.temp_allocator) or_return
	return prepared.(mln_plugin.Prepared_Sprite_Pixels), nil
}

document :: proc(t: ^testing.T, name: string) -> string {
	return string(read_testdata(t, name, ".svg"))
}

read_testdata :: proc(t: ^testing.T, name, end: string) -> []u8 {
	path := testkit.package_file(fmt.tprintf("testdata/%s%s", name, end))
	file, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.fail_now(t, path)
	}
	return file
}

expect_pixel :: proc(
	t: ^testing.T,
	sprite: mln_plugin.Prepared_Sprite_Pixels,
	x, y: int,
	expected: [4]u8,
	loc := #caller_location,
) {
	pixel: [4]u8
	copy(pixel[:], sprite.rgba[4 * (y * int(sprite.info.width) + x):])
	testing.expect_value(t, pixel, expected, loc = loc)
}

expect_error :: proc(t: ^testing.T, options: string, file: Maybe(string), text: string, loc := #caller_location) {
	_, err := prepare(options, file)
	b := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&b, err)
	testing.expectf(
		t,
		err != nil && strings.contains(strings.to_string(b), text),
		"%q isn't in %q",
		text,
		strings.to_string(b),
		loc = loc,
	)
}

// resvg samples a pixel four times a side and the port covers it exactly, so the
// pixels at an edge differ, by less than the third of a pixel.
@(test)
port__vector_sprites__documents_draw_as_resvg_draws_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The PNG decoder's too.
	context.allocator = context.temp_allocator
	for name in DOCUMENTS {
		expect_drawing(t, name, "{}", name)
	}
	expect_drawing(t, "shapes", `{"size":33}`, "shapes-sized")
	expect_drawing(t, "aspect", `{"size":47.5}`, "aspect-sized")
}

// Expects the document `name` to draw, at twice its size, almost as `<image>.png`.
// Uses temp memory alone if `context.allocator` is that.
expect_drawing :: proc(t: ^testing.T, name, options, image: string, loc := #caller_location) {
	sprite, err := prepare(options, document(t, name), 2)
	if !testing.expectf(t, err == nil, "%s: %v", image, err, loc = loc) {
		return
	}
	expected, png_err := png.load_from_bytes(
		read_testdata(t, image, ".png"),
		{.alpha_premultiply},
		context.temp_allocator,
	)
	if !testing.expectf(t, png_err == nil, "%s: %v", image, png_err, loc = loc) {
		return
	}
	info := mln_plugin.Style_Image_Info {
		width       = u32(expected.width),
		height      = u32(expected.height),
		pixel_ratio = 2,
	}
	if !testing.expectf(t, sprite.info == info, "%s: %v, not %v", image, sprite.info, info, loc = loc) {
		return
	}
	worst, sum := 0, 0
	for value, i in expected.pixels {
		difference := abs(int(value) - int(sprite.rgba[i]))
		worst = max(worst, difference)
		sum += difference
	}
	mean := f64(sum) / f64(len(sprite.rgba))
	testing.expectf(
		t,
		worst <= 80 && mean <= 0.6,
		"%s: %d at worst and %.3f on average",
		image,
		worst,
		mean,
		loc = loc,
	)
}

@(test)
port__vector_sprites__assets_are_files_or_inline_documents :: proc(t: ^testing.T) {
	testkit.begin(t)
	quoted, _ := strings.replace_all(SQUARE, `"`, `'`, context.temp_allocator)
	encoded, _ := strings.replace_all(quoted, "#", "%23", context.temp_allocator)
	BASE64 :: "data:image/svg+xml;base64,PHN2ZyB4bWxucz0naHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmcnIHdpZHRoPSc0JyBoZWlnaHQ9JzQnPjxyZWN0IHdpZHRoPSc0JyBoZWlnaHQ9JzQnIGZpbGw9JyMxMDIwMzAnLz48L3N2Zz4"
	for asset in ([?]struct {
			options: string,
			file:    Maybe(string),
		}{{"{}", SQUARE}, {`{"inline":null}`, SQUARE}, {fmt.tprintf(`{{"inline":"%s"}}`, quoted), nil}, {fmt.tprintf(`{{"inline":"data:image/svg+xml;charset=utf-8,%s"}}`, encoded), nil}, {"{}", fmt.tprintf("DATA:image/svg+xml,%s#fragment", encoded)}, {"{}", BASE64}, {"{}", BASE64 + "="}}) {
		sprite, err := prepare(asset.options, asset.file, 3)
		if !testing.expectf(t, err == nil, "%v: %v", asset, err) {
			continue
		}
		testing.expect_value(t, sprite.info, mln_plugin.Style_Image_Info{width = 12, height = 12, pixel_ratio = 3})
		expect_pixel(t, sprite, 0, 0, {0x10, 0x20, 0x30, 255})
		expect_pixel(t, sprite, 11, 11, {0x10, 0x20, 0x30, 255})
	}

	expect_error(t, "{}", nil, "expected one SVG URL or inline document")
	expect_error(t, `{"inline":""}`, SQUARE, "expected one SVG URL or inline document")
	expect_error(t, `{"inline":3}`, nil, "expected a string")
	expect_error(t, "{}", "data:image/png;base64,Zg==", "expected image/svg+xml")
	expect_error(t, "{}", "data:image/svg+xml", "invalid SVG data URI")
	expect_error(t, "{}", "data:image/svg+xml;base64,*", "invalid SVG data")
	expect_error(t, "{}", strings.repeat(" ", 1024 * 1024 + 1, context.temp_allocator), "SVG exceeds 1 MiB")
	expect_error(t, "{}", "\xff", "UTF-8")
}

// The density goes up to eight pixels, and no further than 1024 of them a side.
@(test)
port__vector_sprites__density_and_size_have_limits :: proc(t: ^testing.T) {
	testkit.begin(t)
	sized :: proc(attributes: string) -> string {
		return fmt.tprintf(
			`<svg xmlns="http://www.w3.org/2000/svg" %s><rect width="9999" height="9999"/></svg>`,
			attributes,
		)
	}
	for c in ([?]struct {
			attributes: string,
			density:    f32,
			info:       mln_plugin.Style_Image_Info,
		}{{`width="10" height="5"`, 0.5, {10, 5, 1, false}}, {`width="10" height="5"`, 1.25, {20, 10, 2, false}}, {`width="10" height="5"`, 100, {80, 40, 8, false}}, {`width="9.5" height="1e1"`, 1, {10, 10, 1, false}}, {`width="300" height="100"`, 4, {900, 300, 3, false}}, {`width="1024" height="1"`, 4, {1024, 1, 1, false}}, {`viewBox="0 0 24 12"`, 1, {24, 12, 1, false}}, {`viewBox="0 0 24 12" width="12"`, 1, {12, 6, 1, false}}, {`viewBox="0 0 24 12" width="100%" height="50%"`, 1, {24, 6, 1, false}}, {`width="1in" height="1pc"`, 1, {96, 16, 1, false}}, {``, 1, {100, 100, 1, false}}}) {
		sprite, err := prepare("{}", sized(c.attributes), c.density)
		if testing.expectf(t, err == nil, "%s: %v", c.attributes, err) {
			testing.expectf(t, sprite.info == c.info, "%s: %v, not %v", c.attributes, sprite.info, c.info)
		}
	}
	expect_error(t, "{}", sized(`width="1025" height="1"`), "SVG dimensions outside 1..=1024 pixels")
}

RECTANGLE :: `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 480"><rect width="640" height="480" fill="#2563eb"/></svg>`
LARGE :: `<svg xmlns="http://www.w3.org/2000/svg" width="2048" height="2048"><circle cx="1024" cy="1024" r="1024" fill="#16a34a"/></svg>`

// The sprite of `file`, which it expects to show something.
prepare_visible :: proc(
	t: ^testing.T,
	file, options: string,
	density: f32,
	loc := #caller_location,
) -> mln_plugin.Prepared_Sprite_Pixels {
	sprite, err := prepare(options, file, density)
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	testing.expect_value(t, len(sprite.rgba), int(sprite.info.width * sprite.info.height * 4), loc = loc)
	visible := false
	for at := 3; at < len(sprite.rgba); at += 4 {
		visible ||= sprite.rgba[at] > 0
	}
	testing.expect(t, visible, "expected visible ink", loc = loc)
	return sprite
}

@(test)
tests__size_option_preserves_aspect_ratio_and_logical_dimensions_across_densities :: proc(t: ^testing.T) {
	testkit.begin(t)
	for density in ([?]u32{1, 2, 4, 8}) {
		info := prepare_visible(t, RECTANGLE, `{"size":36}`, f32(density)).info
		testing.expect_value(
			t,
			info,
			mln_plugin.Style_Image_Info{width = 36 * density, height = 27 * density, pixel_ratio = f32(density)},
		)
	}
}

@(test)
tests__size_option_scales_down_large_viewboxes :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := prepare("{}", LARGE)
	testing.expect(t, err != nil)
	info := prepare_visible(t, LARGE, `{"size":32}`, 3).info
	testing.expect_value(t, info, mln_plugin.Style_Image_Info{width = 96, height = 96, pixel_ratio = 3})
}

@(test)
tests__size_option_preserves_requested_scale_for_thin_aspect_ratios :: proc(t: ^testing.T) {
	testkit.begin(t)
	THIN :: `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 4"><rect width="100" height="4" fill="#ef4444"/></svg>`
	sprite, err := prepare(`{"size":36}`, THIN)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, sprite.info, mln_plugin.Style_Image_Info{width = 36, height = 2, pixel_ratio = 1})
	// The leftmost and the rightmost column have ink: the drawing is 36 pixels wide.
	alpha :: proc(sprite: mln_plugin.Prepared_Sprite_Pixels, x, y: int) -> u8 {
		return sprite.rgba[(y * 36 + x) * 4 + 3]
	}
	testing.expect(t, alpha(sprite, 0, 0) > 0 || alpha(sprite, 0, 1) > 0)
	testing.expect(t, alpha(sprite, 35, 0) > 0 || alpha(sprite, 35, 1) > 0)
}

@(test)
tests__invalid_size_option_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	for options in ([?]string{`{"size":0}`, `{"size":-4}`, `{"size":1025}`}) {
		expect_error(t, options, RECTANGLE, "SVG size outside 1..=1024 pixels")
	}
	expect_error(t, `{"size":"36"}`, RECTANGLE, "expected a number")
}

// None of these draws, but each ends, and frees what it took.
@(test)
port__vector_sprites__malformed_documents_are_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	for text in ([?]string{"", "plain", "<svg/>", `<svg xmlns="http://www.w3.org/2000/svg" width="0" height="4"/>`, `<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4">`, `<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"><g></svg>`, `<svg xmlns="http://www.w3.org/2000/svg" width="4" width="4"/>`, `<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4">&missing;</svg>`, `<html xmlns="http://www.w3.org/1999/xhtml"/>`}) {
		_, err := prepare("{}", text)
		testing.expectf(t, err != nil, "%q draws", text)
	}
	replacements := "0<\"> -"
	// Cut off anywhere, a document is an error, and with a byte changed it is one or
	// an image.
	for name in DOCUMENTS {
		text := strings.trim_right_space(document(t, name))
		for end := 0; end < len(text); end += 7 {
			free_all(context.temp_allocator)
			text = strings.trim_right_space(document(t, name))
			_, err := prepare("{}", text[:end])
			testing.expectf(t, err != nil, "%s draws up to %d", name, end)
		}
		for at := 0; at < len(text); at += 5 {
			free_all(context.temp_allocator)
			changed := transmute([]u8)document(t, name)
			changed[at] = replacements[at % 6]
			_, _ = prepare("{}", string(changed))
		}
	}
}

// References that lead back to themselves, and ones that multiply.
@(test)
port__vector_sprites__references_have_limits :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><defs>`)
	strings.write_string(&b, `<g id="u0"><rect width="8" height="8" fill="blue" opacity=".5"/></g>`)
	for i in 1 ..= 30 {
		fmt.sbprintf(&b, `<g id="u%d" opacity=".9"><use href="#u%d"/><use href="#u%d"/></g>`, i, i - 1, i - 1)
	}
	strings.write_string(&b, `</defs><use href="#u30"/></svg>`)
	_, err := prepare("{}", strings.to_string(b))
	testing.expectf(t, err == nil, "%v", err)

	sprite: mln_plugin.Prepared_Sprite_Pixels
	sprite, err = prepare(
		"{}",
		`<svg xmlns="http://www.w3.org/2000/svg" id="s" width="8" height="8">
			<linearGradient id="a" href="#b"/><linearGradient id="b" href="#a"/>
			<clipPath id="c" clip-path="url(#c)"><rect width="8" height="8"/></clipPath>
			<mask id="m"><rect width="8" height="8" fill="white" mask="url(#m)"/></mask>
			<g id="g"><use href="#g"/><use href="#s"/></g>
			<rect width="2" height="8" fill="url(#a)"/>
			<rect width="8" height="2" clip-path="url(#c)"/>
			<rect width="8" height="2" y="2" mask="url(#m)"/>
			<rect width="2" height="2" x="6" y="6" fill="red"/>
		</svg>`,
	)
	if testing.expectf(t, err == nil, "%v", err) {
		expect_pixel(t, sprite, 7, 7, {255, 0, 0, 255})
	}
}
