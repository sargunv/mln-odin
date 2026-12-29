package mln_engine

import "base:runtime"
import mln_style "mln:style"
import "mln:support"

// The image formats `decode_image` recognizes, by their magic bytes.
@(private)
Image_Image_Type :: enum u8 {
	Png,
	Webp,
	Jpeg,
}

// The type of the image in `data` by its magic bytes, if it is one of the
// three.
@(private, require_results)
image_type :: proc(data: []u8) -> (kind: Image_Image_Type, ok: bool) {
	read_uint :: proc(data: []u8, offset: int) -> u32 {
		ptr := data[offset:][:4]
		return u32(ptr[0]) << 24 | u32(ptr[1]) << 16 | u32(ptr[2]) << 8 | u32(ptr[3])
	}

	size := len(data)

	if size >= 16 {
		magic1 := read_uint(data, 0x0)
		magic2 := read_uint(data, 0x8)
		// RIFF <xxxx = file size> WEBP
		if magic1 == 0x5249_4646 && magic2 == 0x5745_4250 {
			return .Webp, true
		}
	}

	if size >= 4 {
		magic := read_uint(data, 0x0)
		if magic == 0x8950_4E47 {
			return .Png, true
		}
	}

	if size >= 2 {
		magic := u16(data[0]) << 8 | u16(data[1])
		if magic == 0xFFD8 {
			return .Jpeg, true
		}
	}

	return
}

// The message of the error for data of no type `decode_image` recognizes.
@(private)
UNSUPPORTED :: "unsupported image type"

// Decodes `data`, choosing the format by its magic bytes. Data of no type
// it recognizes fails with `mln_style.Error_Kind.Unsupported`, and an image
// that doesn't decode with `mln_style.Error_Kind.Invalid_Argument`.
// PNG and WebP images may occupy at most 64 MiB as RGBA8 pixels.
// Failure to reserve their pixel buffer returns `mln_style.Error_Kind.Failed`.
//
// Returns memory from `allocator`; free it with
// `mln_style.bitmap_image_destroy`.
decode_image :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	kind, ok := image_type(data)
	if !ok {
		return {}, mln_style.error_unsupported(UNSUPPORTED)
	}
	switch kind {
	case .Webp:
		return decode_webp(data, allocator)
	case .Png:
		return decode_png(data, allocator)
	case .Jpeg:
		return decode_jpeg(data, allocator)
	}
	return
}

// Decodes `data` into straight (unpremultiplied) RGBA8 pixels. Returns memory
// from `allocator`; free it with `mln_style.bitmap_image_destroy`.
@(private)
decode_image_straight :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	image: mln_style.Unassociated_Image,
	err: mln_style.Error,
) {
	kind, ok := image_type(data)
	if !ok {
		return {}, mln_style.error_unsupported(UNSUPPORTED)
	}
	switch kind {
	case .Webp:
		return decode_webp_straight(data, allocator)
	case .Png:
		return decode_png_straight(data, allocator)
	case .Jpeg:
		return decode_jpeg_straight(data, allocator)
	}
	return
}

// The output buffer belongs to us, outside the codecs' own memory limits.
// Count the final RGBA pixels even when the decoder writes fewer channels.
//
// The bytes are zero. Returns memory from `allocator`; free it with `delete`.
@(private)
rgba_buffer :: proc(
	size: mln_style.Size,
	format: string,
	allocator := context.allocator,
) -> (
	data: [dynamic]u8,
	err: mln_style.Error,
) {
	MAX_PIXELS :: u64(4096 * 4096)
	if mln_style.size_area(size) > MAX_PIXELS {
		return nil, mln_style.error_invalid_argumentf("invalid %s: image too large", format)
	}
	bytes_ := int(mln_style.size_area(size)) * 4
	{
		// The caller gets the failure of this allocation.
		support.fallible_scope()
		alloc_err: runtime.Allocator_Error
		data, alloc_err = make([dynamic]u8, bytes_, allocator)
		if alloc_err != nil {
			return nil, mln_style.error_failedf(
				"allocating %s pixels: memory allocation failed because the memory allocator returned an error",
				format,
			)
		}
	}
	return data, nil
}

// Widens the pixels of `N` bytes packed at the front of `data` to the
// four-byte pixels that fill it, each by `to_rgba`, in place.
@(private)
expand_to_rgba :: proc($N: int, data: []u8, $to_rgba: proc(pixel: [N]u8) -> [4]u8) {
	// Back to front: a pixel's wider copy lands at or past where it was, so
	// it overwrites only pixels already widened.
	#reverse for _, i in data[:len(data) / 4] {
		pixel: [N]u8
		copy(pixel[:], data[i * N:][:N])
		widened := to_rgba(pixel)
		copy(data[i * 4:][:4], widened[:])
	}
}
