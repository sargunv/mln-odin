package mln_engine

import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// What a raster tile holds on the render thread: its decoded image. The
// layers that draw it make their textures and quads of it.

// A decoded raster image, as a texture uploads it. Its clones share it. The zero
// value has none. Free it with `raster_image_destroy`. Crosses threads.
Raster_Image :: union {
	// Premultiplied RGBA8 texels in memory.
	^mln_style.Shared_Premultiplied_Image, // Strong.
	// In the browser, the `ImageBitmap` of a raster tile, with premultiplied texels,
	// that the browser decoded: its texels are never in the module's memory, and a
	// texture uploads them straight to the GPU.
	^mln_wire.Host_Bitmap, // Strong.
}

// Another strong reference to the image.
@(require_results)
raster_image_clone :: proc(self: ^Raster_Image) -> Raster_Image {
	switch image in self {
	case ^mln_style.Shared_Premultiplied_Image:
		return support.arc_clone(image)
	case ^mln_wire.Host_Bitmap:
		return support.arc_clone(image)
	}
	return nil
}

raster_image_destroy :: proc(self: ^Raster_Image) {
	switch image in self {
	case ^mln_style.Shared_Premultiplied_Image:
		support.arc_release(image)
	case ^mln_wire.Host_Bitmap:
		support.arc_release(image)
	}
	self^ = nil
}

// Whether the images have the same size and texels, or are one bitmap.
@(require_results)
raster_image_equal :: proc(a, b: ^Raster_Image) -> bool {
	if a^ == b^ {
		return true
	}
	x, y := raster_image_pixels(a), raster_image_pixels(b)
	return x != nil && y != nil && mln_style.bitmap_image_equal(x, y)
}

// The image's size, in texels.
@(require_results)
raster_image_size :: proc(self: ^Raster_Image) -> mln_style.Size {
	switch image in self {
	case ^mln_style.Shared_Premultiplied_Image:
		return image.premultiplied_image.size
	case ^mln_wire.Host_Bitmap:
		return {image.width, image.height}
	}
	return {}
}

// The image's texels, where they are in memory: nil for a bitmap. Borrowed: valid
// while the image is.
@(require_results)
raster_image_pixels :: proc(self: ^Raster_Image) -> ^mln_style.Premultiplied_Image {
	image, in_memory := self.(^mln_style.Shared_Premultiplied_Image)
	return &image.premultiplied_image if in_memory else nil
}

// Takes ownership of `image`. Returns memory from `allocator`; free it with
// `raster_image_destroy`.
@(require_results)
raster_image_from_premultiplied_image :: proc(
	image: mln_style.Premultiplied_Image,
	allocator := context.allocator,
) -> Raster_Image {
	return mln_style.shared_premultiplied_image_create(image, allocator)
}

// The tag 0, then the image, or the tag 1, then a bitmap, which travels only as a
// payload (`mln_wire.bitmap_write`).
// impl(Wire)
raster_image_write :: proc(self: ^Raster_Image, w: ^mln_wire.Writer) {
	switch image in self {
	case ^mln_style.Shared_Premultiplied_Image:
		mln_wire.writer_push(w, 0)
		mln_style.bitmap_image_write(&image.premultiplied_image, w)
	case ^mln_wire.Host_Bitmap:
		mln_wire.writer_push(w, 1)
		mln_wire.bitmap_write(image, w)
	}
}

// impl(Wire)
raster_image_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Raster_Image {
	tag := mln_wire.reader_byte(r) or_return
	switch tag {
	case 0:
		image := mln_style.bitmap_image_read(mln_style.Premultiplied_Image, r) or_return
		return raster_image_from_premultiplied_image(image), true
	case 1:
		return mln_wire.bitmap_read(r) or_return, true
	case:
		mln_wire.reader_fail_tag(r)
		return
	}
}

// A raster tile's image. Free it with `raster_contents_destroy`.
@(private)
Raster_Contents :: struct {
	id:    Simple_Identity,
	image: Raster_Image, // Strong.
}

// Contents of `image`, which they share, with an identity of their own. Takes
// ownership of `image`, a strong reference.
@(private, require_results)
raster_contents_make :: proc(image: Raster_Image) -> Raster_Contents {
	return {id = simple_identity_make(), image = image}
}

@(private)
raster_contents_destroy :: proc(self: ^Raster_Contents) {
	raster_image_destroy(&self.image)
	self^ = {}
}

// What a layer's value of a tile of these contents is made from: their
// identity and the active tile mask's stamp.
@(private, require_results)
raster_contents_stamp :: proc(self: ^Raster_Contents, mask: ^Tile_Mask) -> Made_From {
	return {self.id, {tile_mask_stamp(mask), 0}}
}
