#+build darwin
package mln_engine

import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/darwin"

// Decodes the WebP file `data`, of one image of `size`, into `rgba`, the bytes
// of its straight RGBA8 pixels, through ImageIO; an image without alpha gets
// opaque alpha. Fails for data that ImageIO doesn't decode, or decodes at
// another size.
//
// ImageIO refuses data that breaks off, but decodes some damaged bitstreams to
// pixels that make no sense.
@(private)
platform_decode_webp :: proc(data: []u8, size: mln_style.Size, rgba: []u8) -> (err: Maybe(string)) {
	CORRUPT :: "Corrupt bitstream"
	support.autorelease_scope()

	// Without a copy: the pixels are copied out before this returns.
	encoded := CF.DataCreateWithBytesNoCopy(nil, raw_data(data), CF.Index(len(data)), CF.kAllocatorNull)
	if encoded == nil {
		return CORRUPT
	}
	defer CF.Release(CF.TypeRef(encoded))
	source := darwin.CGImageSourceCreateWithData(encoded, nil)
	if source == nil {
		return CORRUPT
	}
	defer CF.Release(CF.TypeRef(source))
	image := darwin.CGImageSourceCreateImageAtIndex(source, 0, nil)
	if image == nil {
		return CORRUPT
	}
	defer CG.ImageRelease(image)

	width, height := int(size.width), int(size.height)
	if int(CG.ImageGetWidth(image)) != width || int(CG.ImageGetHeight(image)) != height {
		return "Inconsistent image sizes"
	}
	channels := int(CG.ImageGetBitsPerPixel(image)) / 8
	row_bytes := int(CG.ImageGetBytesPerRow(image))
	alpha_info := CG.ImageGetAlphaInfo(image)
	// ImageIO's layouts for a WebP: RGBA with straight alpha, or RGB with or
	// without padding.
	straight := channels == 4 && alpha_info == .Last
	opaque := channels == 4 && alpha_info == .NoneSkipLast || channels == 3 && alpha_info == .None
	if int(CG.ImageGetBitsPerComponent(image)) != 8 || !straight && !opaque {
		return "Unsupported feature: pixel layout"
	}

	// Copied without color conversion.
	copied := CG.DataProviderCopyData(CG.ImageGetDataProvider(image))
	if copied == nil {
		return CORRUPT
	}
	defer CF.Release(CF.TypeRef(copied))
	pixels := ([^]u8)(CF.DataGetBytePtr(copied))[:int(CF.DataGetLength(copied))]
	if height > 0 && len(pixels) < (height - 1) * row_bytes + width * channels {
		return CORRUPT
	}
	for y in 0 ..< height {
		src := pixels[y * row_bytes:][:width * channels]
		dst := rgba[y * width * 4:][:width * 4]
		if channels == 4 {
			copy(dst, src)
			if !straight {
				for x in 0 ..< width {
					dst[x * 4 + 3] = 0xff
				}
			}
			continue
		}
		for x in 0 ..< width {
			dst[x * 4], dst[x * 4 + 1], dst[x * 4 + 2] = src[x * 3], src[x * 3 + 1], src[x * 3 + 2]
			dst[x * 4 + 3] = 0xff
		}
	}
	return nil
}
