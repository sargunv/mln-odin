#+build darwin
#+test
#+private file
package mln_sys_darwin

import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import "core:testing"
import "mln:support/testkit"

Decoded :: struct {
	width, height: int,
	fnv:           u64, // FNV-1a 64 of the straight RGBA8 pixels
}

fnv64 :: proc(h: u64, b: u8) -> u64 {
	return (h ~ u64(b)) * 0x100000001b3
}

// Decodes `data` through ImageIO and copies the bitmap without drawing it,
// so no color conversion runs: 8-bit RGB(A)/(A)RGB, straight alpha.
decode :: proc(t: ^testing.T, data: []u8) -> (out: Decoded, ok: bool) {
	cfdata := CF.DataCreate(nil, raw_data(data), CF.Index(len(data)))
	defer CF.Release(CF.TypeRef(cfdata))
	source := CGImageSourceCreateWithData(cfdata, nil)
	if source == nil {
		return
	}
	defer CF.Release(CF.TypeRef(source))
	image := CGImageSourceCreateImageAtIndex(source, 0, nil)
	if image == nil {
		return
	}
	defer CG.ImageRelease(image)

	width, height := int(CG.ImageGetWidth(image)), int(CG.ImageGetHeight(image))
	bits := int(CG.ImageGetBitsPerPixel(image))
	row := int(CG.ImageGetBytesPerRow(image))
	alpha := CG.ImageGetAlphaInfo(image)
	if !testing.expectf(
		t,
		CG.ImageGetBitsPerComponent(image) == 8 && (bits == 32 || bits == 24),
		"layout %d bpp, %v",
		bits,
		alpha,
	) {
		return
	}
	copied := CG.DataProviderCopyData(CG.ImageGetDataProvider(image))
	defer CF.Release(CF.TypeRef(copied))
	src := ([^]u8)(CF.DataGetBytePtr(copied))
	channels := bits / 8
	h: u64 = 0xcbf29ce484222325
	for y in 0 ..< height {
		for x in 0 ..< width {
			p := src[y * row + x * channels:]
			px: [4]u8
			switch {
			case channels == 3:
				px = {p[0], p[1], p[2], 255}
			case alpha == .PremultipliedFirst || alpha == .First || alpha == .NoneSkipFirst:
				px = {p[1], p[2], p[3], p[0]}
			case:
				px = {p[0], p[1], p[2], p[3]}
			}
			if alpha == .NoneSkipFirst || alpha == .NoneSkipLast {
				px[3] = 255
			} else if (alpha == .PremultipliedFirst || alpha == .PremultipliedLast) && px[3] != 0 && px[3] != 255 {
				for c in 0 ..< 3 {
					px[c] = u8(min(255, (int(px[c]) * 255 + int(px[3]) / 2) / int(px[3])))
				}
			}
			for b in px {
				h = fnv64(h, b)
			}
		}
	}
	return {width, height, h}, true
}

// The expected values are the oracle's, image-webp 0.2.5.
@(test)
port__imageio__webp_tiles_decode_as_image_webp_decodes_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		rel:  string,
		want: Decoded,
	} {


		// VP8X with a lossy VP8 frame.
		{"testdata/test/fixtures/image/tile.webp", {256, 256, 0x11854c604c5deff4}},
		// Lossless VP8L.
		{"testdata/metrics/integration/tiles/1-0-0.ocean.webp", {512, 512, 0x31932d6c61035e5d}},
	}
	for c in cases {
		data := testkit.read_crate_file(t, "crates/core/engine", c.rel) or_continue
		defer delete(data)
		got, ok := decode(t, data)
		testing.expectf(t, ok, "%s decodes", c.rel)
		testing.expect_value(t, got, c.want)
	}
}

@(test)
port__imageio__a_corrupt_webp_makes_no_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	// mln_engine's corrupt-WebP case: a VP8L header with nothing after it.
	webp := [?]u8{'R', 'I', 'F', 'F', 0x10, 0, 0, 0, 'W', 'E', 'B', 'P', 'V', 'P', '8', 'L', 0, 0, 0, 0, 0, 0, 0, 0}
	_, ok := decode(t, webp[:])
	testing.expect(t, !ok, "a corrupt WebP decodes to no image")
	_, empty_ok := decode(t, {})
	testing.expect(t, !empty_ok, "no bytes decode to no image")
}
