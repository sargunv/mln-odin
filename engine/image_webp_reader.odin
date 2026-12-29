package mln_engine

import mln_style "mln:style"
import image_webp "mln:third_party/image_webp"

// `image_webp` reads a file's chunks, and `platform_decode_webp` decodes the
// bitstreams in them: ImageIO on macOS, `image_webp` itself elsewhere. Lossy
// (VP8) images use bilinear ("fancy") chroma upsampling.

// Returns memory from `allocator`; free it with
// `mln_style.bitmap_image_destroy`.
@(private)
decode_webp :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	straight := decode_webp_straight(data, allocator) or_return
	return premultiply(straight), nil
}

// Returns memory from `allocator`; free it with
// `mln_style.bitmap_image_destroy`.
@(private)
decode_webp_straight :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	image: mln_style.Unassociated_Image,
	err: mln_style.Error,
) {
	invalid :: proc(e: image_webp.Decoding_Error) -> mln_style.Error {
		text, ok := e.?
		return mln_style.error_invalid_argumentf("invalid WebP: %s", text) if ok else nil
	}

	decoder, header_err := image_webp.decoder_make(data)
	invalid(header_err) or_return

	size := mln_style.Size{decoder.width, decoder.height}
	// RGBA, with opaque alpha for images without alpha.
	rgba := rgba_buffer(size, "WebP", allocator) or_return
	decode_err := invalid(image_webp.decoder_read_image(decoder, rgba[:], platform_decode_webp, allocator))
	if decode_err != nil {
		delete(rgba)
		return {}, decode_err
	}

	return {size = size, data = rgba}, nil
}
