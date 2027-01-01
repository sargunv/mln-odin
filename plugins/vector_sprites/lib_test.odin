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
		sprite, err := prepare("{}", document(t, name), 2)
		if !testing.expectf(t, err == nil, "%s: %v", name, err) {
			continue
		}
		expected, png_err := png.load_from_bytes(
			read_testdata(t, name, ".png"),
			{.alpha_premultiply},
			context.temp_allocator,
		)
		if !testing.expectf(t, png_err == nil, "%s: %v", name, png_err) {
			continue
		}
		info := mln_plugin.Style_Image_Info {
			width       = u32(expected.width),
			height      = u32(expected.height),
			pixel_ratio = 2,
		}
		if !testing.expectf(t, sprite.info == info, "%s: %v, not %v", name, sprite.info, info) {
			continue
		}
		worst, sum := 0, 0
		for value, i in expected.pixels {
			difference := abs(int(value) - int(sprite.rgba[i]))
			worst = max(worst, difference)
			sum += difference
		}
		mean := f64(sum) / f64(len(sprite.rgba))
		testing.expectf(t, worst <= 80 && mean <= 0.6, "%s: %d at worst and %.3f on average", name, worst, mean)
	}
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
