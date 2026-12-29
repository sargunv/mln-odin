// Port of crates/core/style/src/image.rs's Wire types (and size.rs's Size), derive_gen's
// fixture of `derive(Wire)` on real types.
package mln_style

import mln_wire "../wire"

// Rust `size::Size`.
// derive(Wire)
Size :: struct {
	width:  u32,
	height: u32,
}

Image_Stretch :: [2]f32
Image_Stretches :: [dynamic]Image_Stretch

// derive(Debug, Wire)
Text_Fit :: enum u8 {
	Stretch_Or_Shrink,
	Stretch_Only,
	Proportional,
}

// derive(Wire)
Image_Content :: struct {
	left:   f32,
	top:    f32,
	right:  f32,
	bottom: f32,
}

// Rust `bitmap::PremultipliedImage`, whose Wire impl is hand-written: its size, then its
// pixels (here as a byte sequence; mln_wire sends them as a payload).
Premultiplied_Image :: struct {
	size: Size,
	data: [dynamic]u8, // Owned.
}

premultiplied_image_destroy :: proc(image: ^Premultiplied_Image) {
	delete(image.data)
}

// impl(Wire)
premultiplied_image_write :: proc(self: ^Premultiplied_Image, w: ^mln_wire.Writer) {
	size_write(&self.size, w)
	mln_wire.pod_write(&self.data, w)
}

// impl(Wire)
premultiplied_image_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Premultiplied_Image {
	value.size = size_read(Size, r) or_return
	value.data = mln_wire.pod_read([dynamic]u8, r) or_return
	if len(value.data) != int(value.size.width * value.size.height * 4) {
		premultiplied_image_destroy(&value)
		mln_wire.reader_fail(r, "pixels that don't fill their image")
		return {}, false
	}
	return value, true
}

// Where the pixels of a style image come from.
// derive(Wire)
Style_Image_Source :: union #no_nil {
	Premultiplied_Image,
	// Frames supplied to the map after registration, in physical pixels.
	Size,
}

style_image_source_destroy :: proc(source: ^Style_Image_Source) {
	if image, is := &source.(Premultiplied_Image); is {
		premultiplied_image_destroy(image)
	}
}

// An image in a style, by the ID that layers name it with.
// derive(Wire)
Style_Image :: struct {
	id:              string, // Owned.
	source:          Style_Image_Source,
	// Pixel ratio of the sprite image.
	pixel_ratio:     f32,
	// Whether this image should be interpreted as a signed distance field icon.
	sdf:             bool,
	// Stretch areas of this image.
	stretch_x:       Image_Stretches, // Owned.
	stretch_y:       Image_Stretches, // Owned.
	// The space where text can be fit into this image.
	content:         Maybe(Image_Content),
	text_fit_width:  Maybe(Text_Fit),
	text_fit_height: Maybe(Text_Fit),
	keep_unused:     bool,
}

style_image_destroy :: proc(image: ^Style_Image) {
	delete(image.id)
	style_image_source_destroy(&image.source)
	delete(image.stretch_x)
	delete(image.stretch_y)
}
