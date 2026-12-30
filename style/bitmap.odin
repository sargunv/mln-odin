package mln_style

import "base:intrinsics"
import "core:fmt"
import "core:slice"
import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// Decoding images and encoding PNGs are mln_engine's, so that this package
// needs no image library.

// derive(Debug)
Image_Alpha_Mode :: enum u8 {
	Unassociated,
	Premultiplied,
	// Alpha-channel only.
	Exclusive,
}

// The alpha mode of a `Bitmap_Image` is its type parameter, one of
// `Unassociated`, `Premultiplied` and `Exclusive`. `alpha_mode_mode($M)` is
// its `Image_Alpha_Mode`, and `alpha_mode_channels($M)` the bytes per pixel:
// 1 for `Exclusive`, 4 otherwise.

Unassociated :: struct {}
Premultiplied :: struct {}
Exclusive :: struct {}

// impl(AlphaMode)
unassociated_mode :: proc($T: typeid) -> Image_Alpha_Mode where T == Unassociated {
	return .Unassociated
}

// impl(AlphaMode)
unassociated_channels :: proc($T: typeid) -> int where T == Unassociated {
	return 4
}

// impl(AlphaMode)
premultiplied_mode :: proc($T: typeid) -> Image_Alpha_Mode where T == Premultiplied {
	return .Premultiplied
}

// impl(AlphaMode)
premultiplied_channels :: proc($T: typeid) -> int where T == Premultiplied {
	return 4
}

// impl(AlphaMode)
exclusive_mode :: proc($T: typeid) -> Image_Alpha_Mode where T == Exclusive {
	return .Exclusive
}

// impl(AlphaMode)
exclusive_channels :: proc($T: typeid) -> int where T == Exclusive {
	return 1
}

// Why an image operation failed; `.None` is success.
Image_Error :: enum u8 {
	None,
	// The pixel buffer's length doesn't match the image's size.
	Wrong_Length,
	// The source or destination image has no pixels.
	No_Pixels,
	// The rectangle doesn't fit inside the source or destination image.
	Outside_Image,
}

// Writes what went wrong; nothing for `.None`.
image_error_format :: proc(b: ^strings.Builder, err: Image_Error) {
	switch err {
	case .None:
	case .Wrong_Length:
		strings.write_string(b, "the pixels don't match the image's size")
	case .No_Pixels:
		strings.write_string(b, "the image has no pixels")
	case .Outside_Image:
		strings.write_string(b, "the rectangle is outside the image")
	}
}

// An image: `size` plus `channels * width * height` bytes, its alpha mode
// `M` one of `Unassociated`, `Premultiplied` or `Exclusive`.
//
// An empty `data` is an image without pixels, such as the default image.
//
// An image crosses the wire with its pixels as a payload, and only images
// whose pixels fill their size read back. Free an image with
// `bitmap_image_destroy`.
Bitmap_Image :: struct($M: typeid) {
	size: Size,
	data: [dynamic]u8, // Owned.
}

// impl(Wire)
bitmap_image_write :: proc(self: ^Bitmap_Image($M), w: ^mln_wire.Writer) {
	size_write(&self.size, w)
	mln_wire.bytes_write(&self.data, w)
}

// The image read, from `context.allocator`; it fails (`ok = false`) for
// pixels that don't fill their image.
// impl(Wire)
bitmap_image_read :: proc($T: typeid/Bitmap_Image($M), r: ^mln_wire.Reader) -> (value: T, ok: bool) {
	size := size_read(Size, r) or_return
	data := mln_wire.bytes_read([dynamic]u8, r) or_return
	if bytes_, fits := bitmap_image_checked_bytes(M, size); !fits || bytes_ != len(data) {
		delete(data)
		mln_wire.reader_fail(r, "pixels that don't fill their image")
		return
	}
	return {size = size, data = data}, true
}

Unassociated_Image :: Bitmap_Image(Unassociated)
Premultiplied_Image :: Bitmap_Image(Premultiplied)
Alpha_Image :: Bitmap_Image(Exclusive)

// A refcounted image. Make one with `shared_premultiplied_image_create`; the
// last `support.arc_release` destroys the image. Crosses threads.
Shared_Premultiplied_Image :: struct {
	using arc:           support.Arc,
	premultiplied_image: Premultiplied_Image, // Owned.
}

// One strong reference to `image`, which it takes ownership of. Returns memory
// from `allocator`; release it with `support.arc_release`.
@(require_results)
shared_premultiplied_image_create :: proc(
	image: Premultiplied_Image,
	allocator := context.allocator,
) -> ^Shared_Premultiplied_Image {
	return support.arc_create(
		Shared_Premultiplied_Image{premultiplied_image = image},
		proc(self: ^Shared_Premultiplied_Image) {
			bitmap_image_destroy(&self.premultiplied_image)
		},
		allocator,
	)
}

// One strong reference to a clone of `src`'s image, from the allocator of
// `src`'s block: the copy that `support.arc_make_unique` makes of an image
// that is shared.
@(require_results)
shared_premultiplied_image_clone :: proc(src: ^Shared_Premultiplied_Image) -> ^Shared_Premultiplied_Image {
	return shared_premultiplied_image_create(
		bitmap_image_clone(&src.premultiplied_image, src.arc.allocator),
		src.arc.allocator,
	)
}

// An image of zeroed pixels. Returns memory from `allocator`; free with
// `bitmap_image_destroy`.
@(require_results)
bitmap_image_make :: proc($M: typeid, size: Size, allocator := context.allocator) -> Bitmap_Image(M) {
	// `make` panics for a size whose bytes are past the address space.
	bytes_ := alpha_mode_channels(M) * int(size.width) * int(size.height)
	return {size = size, data = make([dynamic]u8, bytes_, allocator)}
}

// A copy of `src` as an image of `size`, or `.Wrong_Length` when `src`
// doesn't fill it. Returns memory from `allocator`; free with
// `bitmap_image_destroy`.
bitmap_image_from_slice :: proc(
	$M: typeid,
	size: Size,
	src: []u8,
	allocator := context.allocator,
) -> (
	image: Bitmap_Image(M),
	err: Image_Error,
) {
	if bytes_, ok := bitmap_image_checked_bytes(M, size); !ok || bytes_ != len(src) {
		return {}, .Wrong_Length
	}
	return {size = size, data = slice.clone_to_dynamic(src, allocator)}, .None
}

// Splits the image into its size and pixel buffer, which can make an
// image of another alpha mode. Takes ownership of `self`.
@(require_results)
bitmap_image_into_parts :: proc(self: Bitmap_Image($M)) -> (size: Size, data: [dynamic]u8) {
	return self.size, self.data
}

// Whether the image has pixels, and `data` holds all that `size` needs.
@(require_results)
bitmap_image_valid :: proc(self: ^Bitmap_Image($M)) -> bool {
	return bitmap_image_check(self) == .None
}

@(private = "file", require_results)
bitmap_image_check :: proc(self: ^Bitmap_Image($M)) -> Image_Error {
	if size_is_empty(self.size) || len(self.data) == 0 {
		return .No_Pixels
	}
	if bytes_, ok := bitmap_image_checked_bytes(M, self.size); !ok || bytes_ > len(self.data) {
		return .Wrong_Length
	}
	return .None
}

// The bytes an image of `size` needs; `ok = false` past `int`.
@(private = "file", require_results)
bitmap_image_checked_bytes :: proc($M: typeid, size: Size) -> (bytes_: int, ok: bool) {
	area, area_overflow := intrinsics.overflow_mul(u64(size.width), u64(size.height))
	needed, overflow := intrinsics.overflow_mul(area, u64(alpha_mode_channels(M)))
	if area_overflow || overflow || needed > u64(max(int)) {
		return 0, false
	}
	return int(needed), true
}

@(require_results)
bitmap_image_stride :: proc(self: ^Bitmap_Image($M)) -> int {
	return alpha_mode_channels(M) * int(self.size.width)
}

@(require_results)
bitmap_image_bytes :: proc(self: ^Bitmap_Image($M)) -> int {
	return bitmap_image_stride(self) * int(self.size.height)
}

bitmap_image_fill :: proc(self: ^Bitmap_Image($M), value: u8) {
	if bitmap_image_valid(self) {
		slice.fill(self.data[:bitmap_image_bytes(self)], value)
	}
}

// Resizes the image, keeping the pixels both sizes cover and zeroing the
// rest. The new buffer comes from the old one's allocator.
bitmap_image_resize :: proc(self: ^Bitmap_Image($M), size: Size) {
	if self.size == size {
		return
	}
	allocator := self.data.allocator
	if allocator.procedure == nil {
		// The zero value, whose buffer has none yet.
		allocator = context.allocator
	}
	new_image := bitmap_image_make(M, size, allocator)
	if !size_is_empty(size) && bitmap_image_valid(self) {
		bitmap_image_fill(&new_image, 0)
		copy_size := Size{min(self.size.width, size.width), min(self.size.height, size.height)}
		// Both rectangles are in bounds by construction.
		bitmap_image_copy_rows(self, &new_image, {}, {}, copy_size)
	}
	bitmap_image_destroy(self)
	self^ = new_image
}

// Clears the rect area specified by `pt` and `size` from `dst_img`.
bitmap_image_clear :: proc(dst_img: ^Bitmap_Image($M), pt: [2]u32, size: Size) -> Image_Error {
	if size_is_empty(size) {
		return .None
	}

	if err := bitmap_image_check(dst_img); err != .None {
		return err
	}

	if size.width > dst_img.size.width ||
	   size.height > dst_img.size.height ||
	   pt.x > dst_img.size.width - size.width ||
	   pt.y > dst_img.size.height - size.height {
		return .Outside_Image
	}

	stride := bitmap_image_stride(dst_img)
	for y in 0 ..< size.height {
		dst_offset := int(pt.y + y) * stride + int(pt.x) * alpha_mode_channels(M)
		slice.zero(dst_img.data[dst_offset:dst_offset + int(size.width) * alpha_mode_channels(M)])
	}
	return .None
}

// Copy image data within `rect` from `src` to the rectangle of the same
// size at `pt` in `dst`. If the specified bounds exceed the bounds of the
// source or destination, return `.Outside_Image`. `src_img` and `dst_img`
// must be different images.
bitmap_image_copy :: proc(
	src_img: ^Bitmap_Image($M),
	dst_img: ^Bitmap_Image(M),
	src_pt: [2]u32,
	dst_pt: [2]u32,
	size: Size,
) -> Image_Error {
	if size_is_empty(size) {
		return .None
	}

	if err := bitmap_image_check(src_img); err != .None {
		return err
	}
	if err := bitmap_image_check(dst_img); err != .None {
		return err
	}

	if size.width > src_img.size.width ||
	   size.height > src_img.size.height ||
	   src_pt.x > src_img.size.width - size.width ||
	   src_pt.y > src_img.size.height - size.height {
		return .Outside_Image
	}

	if size.width > dst_img.size.width ||
	   size.height > dst_img.size.height ||
	   dst_pt.x > dst_img.size.width - size.width ||
	   dst_pt.y > dst_img.size.height - size.height {
		return .Outside_Image
	}

	bitmap_image_copy_rows(src_img, dst_img, src_pt, dst_pt, size)
	return .None
}

@(private = "file")
bitmap_image_copy_rows :: proc(
	src_img: ^Bitmap_Image($M),
	dst_img: ^Bitmap_Image(M),
	src_pt: [2]u32,
	dst_pt: [2]u32,
	size: Size,
) {
	src_stride := bitmap_image_stride(src_img)
	dst_stride := bitmap_image_stride(dst_img)
	row := int(size.width) * alpha_mode_channels(M)
	for y in 0 ..< size.height {
		src_offset := int(src_pt.y + y) * src_stride + int(src_pt.x) * alpha_mode_channels(M)
		dst_offset := int(dst_pt.y + y) * dst_stride + int(dst_pt.x) * alpha_mode_channels(M)
		copy(dst_img.data[dst_offset:dst_offset + row], src_img.data[src_offset:src_offset + row])
	}
}

// The pixels: the first `bitmap_image_bytes` bytes of `data`, or all of
// `data` when it is shorter. Borrowed from `self`.
@(private = "file")
bitmap_image_pixels :: proc(self: ^Bitmap_Image($M)) -> []u8 {
	bytes_ := bitmap_image_bytes(self)
	if 0 <= bytes_ && bytes_ <= len(self.data) {
		return self.data[:bytes_]
	}
	return self.data[:]
}

// An image of no size and no pixels, whose buffer grows from `allocator`.
@(require_results)
bitmap_image_default :: proc($M: typeid, allocator := context.allocator) -> Bitmap_Image(M) {
	return {data = make([dynamic]u8, allocator)}
}

// Returns memory from `allocator`; free with `bitmap_image_destroy`.
@(require_results)
bitmap_image_clone :: proc(self: ^Bitmap_Image($M), allocator := context.allocator) -> Bitmap_Image(M) {
	return {size = self.size, data = slice.clone_to_dynamic(self.data[:], allocator)}
}

// Images are equal when their sizes and pixels are; bytes of `data` past the
// pixels don't count.
@(require_results)
bitmap_image_equal :: proc(a, b: ^Bitmap_Image($M)) -> bool {
	return a.size == b.size && slice.equal(bitmap_image_pixels(a), bitmap_image_pixels(b))
}

// Writes `Image { mode: .., size: .., data.len(): .. }`.
bitmap_image_debug_format :: proc(b: ^strings.Builder, self: ^Bitmap_Image($M)) {
	strings.write_string(b, "Image { mode: ")
	strings.write_string(b, image_alpha_mode_debug_names[alpha_mode_mode(M)])
	fmt.sbprintf(b, ", size: Size {{ width: %d, height: %d }}", self.size.width, self.size.height)
	fmt.sbprintf(b, ", data.len(): %d }}", len(self.data))
}

// Frees the pixels.
bitmap_image_destroy :: proc(self: ^Bitmap_Image($M)) {
	delete(self.data)
	self^ = {}
}
