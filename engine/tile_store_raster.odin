package mln_engine

import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// What a raster tile holds on the render thread: its decoded image. The
// layers that draw it make their textures and quads of it.

// A decoded raster image, as a texture uploads it. Its clones share it.
//
// A strong reference to premultiplied RGBA8 texels in memory. Crosses threads.
Raster_Image :: ^mln_style.Shared_Premultiplied_Image

// Another strong reference to the texels.
@(require_results)
raster_image_clone :: proc(self: ^Raster_Image) -> Raster_Image {
	return support.arc_clone(self^)
}

raster_image_destroy :: proc(self: ^Raster_Image) {
	support.arc_release(self^)
	self^ = nil
}

// Whether the images have the same size and texels.
@(require_results)
raster_image_equal :: proc(a, b: ^Raster_Image) -> bool {
	return a^ == b^ || mln_style.bitmap_image_equal(&a^.premultiplied_image, &b^.premultiplied_image)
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

// The tag 0, then the image.
// impl(Wire)
raster_image_write :: proc(self: ^Raster_Image, w: ^mln_wire.Writer) {
	mln_wire.writer_push(w, 0)
	mln_style.bitmap_image_write(&self^.premultiplied_image, w)
}

// impl(Wire)
raster_image_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Raster_Image {
	tag := mln_wire.reader_byte(r) or_return
	switch tag {
	case 0:
		image := mln_style.bitmap_image_read(mln_style.Premultiplied_Image, r) or_return
		return raster_image_from_premultiplied_image(image), true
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
