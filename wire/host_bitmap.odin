package mln_wire

import "mln:support"
import web "mln:sys/web"

// A decoded image that stays in a JavaScript `ImageBitmap`, outside a WebAssembly
// module's memory.
//
// The browser decodes a raster tile into an `ImageBitmap`, which a tile worker
// transfers to the map's module as a payload (payload.odin), and a texture uploads
// from there (`GPUQueue.copyExternalImageToTexture`) without its texels ever being in
// the module's memory.
//
// Its strong references share the bitmap, which the last of them closes. Only a
// browser's module has any.
Host_Bitmap :: struct {
	using arc: support.Arc,
	// The zero value once it was taken (`host_bitmap_take`).
	bitmap:    web.Object, // Owned.
	width:     u32,
	height:    u32,
}

// Takes ownership of `bitmap`, an `ImageBitmap`. Returns memory from `allocator` with
// one strong reference; release it with `support.arc_release`.
@(require_results)
host_bitmap_create :: proc(bitmap: web.Object, allocator := context.allocator) -> ^Host_Bitmap {
	size := web.bitmap_size(bitmap)
	return support.arc_create(
		Host_Bitmap{bitmap = bitmap, width = size.x, height = size.y},
		host_bitmap_destroy,
		allocator,
	)
}

@(private = "file")
host_bitmap_destroy :: proc(self: ^Host_Bitmap) {
	if self.bitmap != {} {
		web.bitmap_close(self.bitmap)
		web.object_destroy(&self.bitmap)
	}
}

// Takes the bitmap out, to transfer it to another module: every reference then has
// none, and none closes it. The zero value if it was taken before. The caller owns it.
@(require_results)
host_bitmap_take :: proc(self: ^Host_Bitmap) -> web.Object {
	bitmap := self.bitmap
	self.bitmap = {}
	return bitmap
}
