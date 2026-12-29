#+test
#+private file
package mln_engine

import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

@(test)
image__webp_reader__tests__an_opaque_webp_canvas_must_fit_as_rgba_before_reading_pixels :: proc(t: ^testing.T) {
	testkit.begin(t)
	// What image-webp's `WebPEncoder` writes for a black RGB pixel with one
	// byte of EXIF metadata, which selects the extended container with a
	// separate canvas size (`engine_image_oracle webp-canvas`).
	data := make([dynamic]u8)
	defer delete(data)
	append(&data, "RIFF\x36\x00\x00\x00WEBP")
	append(&data, "VP8X\x0a\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x00\x00")
	append(&data, "VP8L\x0d\x00\x00\x00\x2f\x00\x00\x00\x00\xcd\x55\x20\x22\x02\x11\x11\x09\x00")
	append(&data, "EXIF\x01\x00\x00\x00\x00\x00")
	// The VP8X canvas stores width and height minus one as 24-bit integers.
	data[24], data[25], data[26] = 0x00, 0x10, 0x00 // 4096
	data[27], data[28], data[29] = 0xff, 0x0f, 0x00 // 4095
	_, err := decode_webp(data[:])
	testing.expect(t, mln_style.error_equal(err, mln_style.error_invalid_argument("invalid WebP: image too large")))
}

when ODIN_OS == .Darwin {
	// The FNV-1a 64 hash of `data`.
	fnv :: proc(data: []u8) -> u64 {
		h := u64(0xcbf2_9ce4_8422_2325)
		for b in data {
			h = (h ~ u64(b)) * 0x0100_0000_01b3
		}
		return h
	}

	// Decoding through ImageIO: the tiles that the engine's and the style-spec
	// suite's tests draw, and every (color, alpha) pair of a lossless image,
	// decode to the pixels that image-webp 0.2.4 decodes. The values are
	// `engine_image_oracle webp <file>`'s (testdata/image/README.md).
	@(test)
	port__image__webp_reader__webp_files_decode_as_image_webp_decodes_them :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			crate_dir: string,
			rel:       string,
			size:      mln_style.Size,
			hash:      u64, // Of the straight RGBA8 pixels.
		}
		cases := [?]Case {
			{"crates/core/engine", "testdata/test/fixtures/image/tile.webp", {256, 256}, 0x11854c604c5deff4},
			{
				"crates/core/engine",
				"testdata/metrics/integration/tiles/1-0-0.ocean.webp",
				{512, 512},
				0x31932d6c61035e5d,
			},
			{
				"tools/render-test",
				"testdata/style-spec/assets/tiles/gebco/1-0-0.terrain.webp",
				{512, 512},
				0x31932d6c61035e5d,
			},
			{
				"tools/render-test",
				"testdata/style-spec/assets/tiles/gebco/1-1-0.terrain.webp",
				{512, 512},
				0x028e0645647ea5f2,
			},
			{
				"tools/render-test",
				"testdata/style-spec/assets/tiles/jaxa/1-0-0.terrain.webp",
				{512, 512},
				0x6365ea0fbe85c4a1,
			},
			{
				"tools/render-test",
				"testdata/style-spec/assets/tiles/jaxa/1-0-1.terrain.webp",
				{512, 512},
				0x732d2484a6007cf9,
			},
			{
				"tools/render-test",
				"testdata/style-spec/assets/tiles/jaxa/1-1-0.terrain.webp",
				{512, 512},
				0x696b74b5d46f8111,
			},
			{
				"tools/render-test",
				"testdata/style-spec/assets/tiles/jaxa/1-1-1.terrain.webp",
				{512, 512},
				0x8dd540b0c4255f58,
			},
			{"", "testdata/image/alpha.webp", {256, 256}, 0x74df9b41b02f3b25},
		}
		for c in cases {
			data: []byte
			ok: bool
			if c.crate_dir == "" {
				data, ok = testkit.read_package_file(t, c.rel)
			} else {
				data, ok = testkit.read_crate_file(t, c.crate_dir, c.rel)
			}
			if !ok {
				continue
			}
			defer delete(data)
			image, err := decode_webp_straight(data)
			defer mln_style.bitmap_image_destroy(&image)
			testing.expectf(t, err == nil, "%s decodes", c.rel)
			testing.expectf(t, image.size == c.size, "%s: %v", c.rel, image.size)
			testing.expectf(t, fnv(image.data[:]) == c.hash, "%s: 0x%016x", c.rel, fnv(image.data[:]))
		}
	}
}
