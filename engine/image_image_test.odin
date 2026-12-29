#+test
#+private file
package mln_engine

import "core:encoding/base64"
import "core:fmt"
import "core:hash"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// The fixture at `path` of the crate's testdata; fails the test when it can't
// be read. Free it with `delete`.
read_file :: proc(t: ^testing.T, path: string) -> []u8 {
	data, ok := testkit.read_crate_file(t, "crates/core/engine", fmt.tprintf("testdata/%s", path))
	if !ok {
		testing.fail_now(t)
	}
	return data
}

@(test)
image__image__tests__pngs_decode_premultiplied_whatever_their_color_profile :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		fixture: string,
		pixel:   [4]u8, // The first pixel.
	}
	cases := [?]Case {
		{"no_profile.png", {128, 0, 0, 255}},
		{"no_profile_alpha.png", {64, 0, 0, 128}},
		{"profile.png", {128, 0, 0, 255}},
		{"profile_alpha.png", {64, 0, 0, 128}},
	}
	for &c in cases {
		data := read_file(t, fmt.tprintf("test/fixtures/image/%s", c.fixture))
		defer delete(data)
		image, err := decode_image(data)
		defer mln_style.bitmap_image_destroy(&image)
		if !testing.expectf(t, err == nil, "%s decodes", c.fixture) {
			continue
		}
		testing.expectf(t, slice.equal(image.data[:4], c.pixel[:]), "%s: %v", c.fixture, image.data[:4])
	}
}

@(test)
image__image__tests__png_jpeg_and_webp_tiles_decode_at_their_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		fixture: string,
		size:    u32,
	}
	cases := [?]Case {
		{"test/fixtures/image/tile.png", 256},
		{"test/fixtures/image/tile.jpeg", 256},
		{"test/fixtures/image/tile.webp", 256},
		// Lossless (VP8L) and opaque.
		{"metrics/integration/tiles/1-0-0.ocean.webp", 512},
	}
	for c in cases {
		data := read_file(t, c.fixture)
		defer delete(data)
		image, err := decode_image(data)
		defer mln_style.bitmap_image_destroy(&image)
		if !testing.expectf(t, err == nil, "%s decodes", c.fixture) {
			continue
		}
		testing.expectf(t, image.size == {c.size, c.size}, "%s: %v", c.fixture, image.size)
		if strings.has_suffix(c.fixture, "ocean.webp") {
			opaque := true
			for i in 0 ..< len(image.data) / 4 {
				opaque &= image.data[i * 4 + 3] == 255
			}
			testing.expect(t, opaque)
		}
	}
}

@(test)
image__image__tests__unsupported_and_corrupt_images_fail_to_decode :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		_, err := decode_image(nil)
		testing.expect(t, mln_style.error_equal(err, mln_style.error_unsupported("unsupported image type")))
	}
	{
		_, err := decode_image(transmute([]u8)string("GIF89a"))
		testing.expect(t, mln_style.error_equal(err, mln_style.error_unsupported("unsupported image type")))
	}

	webp := make([dynamic]u8)
	defer delete(webp)
	append(&webp, "RIFF\x10\x00\x00\x00WEBPVP8L")
	append(&webp, 0, 0, 0, 0, 0, 0, 0, 0)
	_, err := decode_image(webp[:])
	if !testing.expect(t, err != nil) {
		return
	}
	testing.expect_value(t, err.kind, mln_style.Error_Kind.Invalid_Argument)
	testing.expect(t, strings.has_prefix(err.message, "invalid WebP: "), err.message)
}

// Small files of every kind that the codecs tell apart, broken ones included,
// decode as the crates mln-rs decodes with do: to the same pixels, or to the
// same error. testdata/image/README.md tells how corpus.tsv was made and what
// it leaves out.
@(test)
port__image__image__a_corpus_decodes_as_the_crates_decode_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	corpus, read := testkit.read_package_file(t, "testdata/image/corpus.tsv")
	if !read {
		return
	}
	defer delete(corpus)
	rest := string(corpus)
	files := 0
	for line in support.lines_next(&rest) {
		columns := strings.split(line, "\t", context.temp_allocator)
		if !testing.expect_value(t, len(columns), 4) {
			return
		}
		name, state, expected := columns[0], columns[1], columns[2]
		if ODIN_OS != .Darwin && strings.has_suffix(name, ".webp") {
			continue
		}
		data, decode_err := base64.decode(columns[3])
		defer delete(data)
		testing.expect(t, decode_err == nil)
		image, err := decode_image_straight(data)
		defer mln_style.bitmap_image_destroy(&image)
		got: string
		if err != nil {
			got, _ = strings.replace_all(err.message, "\n", "\\n", context.temp_allocator)
			testing.expectf(t, state == "err", "%s: %s", name, got)
		} else {
			got = fmt.tprintf("%dx%d", image.size.width, image.size.height)
			if !strings.has_suffix(name, ".jpg") {
				// `core:image/jpeg` rounds otherwise than zune-jpeg.
				got = fmt.tprintf("%s 0x%016x", got, hash.fnv64a(image.data[:]))
			}
			testing.expectf(t, state == "ok", "%s decodes", name)
		}
		testing.expectf(t, got == expected, "%s: %s, not %s", name, got, expected)
		files += 1
		free_all(context.temp_allocator)
	}
	testing.expect(t, files > 150)
}

// 4096 by 4096 pixels fit, and one more row doesn't. An empty size
// has no bytes.
@(test)
port__image__image__the_cap_is_inclusive :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		pixels, err := rgba_buffer({4096, 4096}, "PNG")
		defer delete(pixels)
		testing.expect(t, err == nil)
		testing.expect_value(t, len(pixels), 64 * 1024 * 1024)
	}
	{
		pixels, err := rgba_buffer({1, 4096 * 4096 + 1}, "WebP")
		defer delete(pixels)
		testing.expect(
			t,
			mln_style.error_equal(err, mln_style.error_invalid_argument("invalid WebP: image too large")),
		)
		testing.expect_value(t, len(pixels), 0)
	}
	{
		pixels, err := rgba_buffer({0, max(u32)}, "PNG")
		defer delete(pixels)
		testing.expect(t, err == nil && len(pixels) == 0)
	}
}
