#+build darwin
package mln_engine

import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import "mln:support"
import "mln:sys/darwin"
import image_webp "mln:third_party/image_webp"

@(private = "file")
CORRUPT :: "Corrupt bitstream"

// Decodes a bitstream through ImageIO, which gets it as a file of its own,
// whose sizes are right whatever the file around it says.
//
// ImageIO refuses data that breaks off, but decodes some damaged bitstreams to
// pixels that make no sense.
@(private)
platform_decode_webp :: proc(
	bitstream: image_webp.Bitstream,
	rgba: []u8,
	allocator := context.allocator,
) -> image_webp.Decoding_Error {
	if bitstream.cut_off {
		// ImageIO would decode a part of the image.
		return CORRUPT
	}
	file := make_webp_file(bitstream, allocator)
	defer delete(file)
	return decode_webp_file(file[:], bitstream.width, bitstream.height, rgba)
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file")
make_webp_file :: proc(bitstream: image_webp.Bitstream, allocator := context.allocator) -> (file: [dynamic]u8) {
	append_uint :: proc(file: ^[dynamic]u8, value: u32, count: uint) {
		for i in 0 ..< count {
			append(file, u8(value >> (i * 8)))
		}
	}
	append_chunk :: proc(file: ^[dynamic]u8, type: string, body: []u8) {
		append(file, type)
		append_uint(file, u32(len(body)), 4)
		append(file, ..body)
		if len(body) % 2 != 0 {
			append(file, 0)
		}
	}

	alpha, has_alpha := bitstream.alpha.?
	file = make([dynamic]u8, 0, 48 + len(bitstream.data) + len(alpha), allocator)
	append(&file, "RIFF\x00\x00\x00\x00WEBP")
	if has_alpha {
		append(&file, "VP8X\x0a\x00\x00\x00\x10\x00\x00\x00")
		append_uint(&file, u32(bitstream.width) - 1, 3)
		append_uint(&file, u32(bitstream.height) - 1, 3)
		append_chunk(&file, "ALPH", alpha)
	}
	append_chunk(&file, "VP8L" if bitstream.lossless else "VP8 ", bitstream.data)
	riff_size := u32(len(file) - 8)
	file[4], file[5], file[6], file[7] = u8(riff_size), u8(riff_size >> 8), u8(riff_size >> 16), u8(riff_size >> 24)
	return file
}

// Decodes the file `data`, whose image must be `width` by `height`, into
// `rgba`; an image without alpha gets opaque alpha.
@(private = "file")
decode_webp_file :: proc(data: []u8, width, height: int, rgba: []u8) -> image_webp.Decoding_Error {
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
