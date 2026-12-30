package mln_style

import "base:runtime"
import "core:slice"
import "core:strings"
import "mln:support"

// A style's images: an icon or pattern with its pixels, pixel ratio,
// stretch areas and content box, from a sprite or added by the app.

// A stretch area's start and end, in the image's pixels.
// derive(Wire)
Image_Stretch :: struct {
	start: f32,
	end:   f32,
}

Image_Stretches :: [dynamic]Image_Stretch

// derive(Wire)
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

// Where the pixels of a style image come from. Free one with
// `style_image_source_destroy`.
// derive(Wire)
Style_Image_Source :: union #no_nil {
	Premultiplied_Image,
	// Frames supplied to the map after registration, in physical pixels.
	Size,
}

// Returns memory from `allocator`; free it with `style_image_source_destroy`.
@(require_results)
style_image_source_clone :: proc(self: ^Style_Image_Source, allocator := context.allocator) -> Style_Image_Source {
	switch &source in self {
	case Premultiplied_Image:
		return bitmap_image_clone(&source, allocator)
	case Size:
		return source
	}
	return {}
}

// Frees the pixels of a `Premultiplied_Image`.
style_image_source_destroy :: proc(self: ^Style_Image_Source) {
	switch &source in self {
	case Premultiplied_Image:
		bitmap_image_destroy(&source)
	case Size:
	}
	self^ = {}
}

// An image in a style, by the ID that layers name it with. Free one with
// `style_image_destroy`.
//
// A style's image list and the edits and diffs that name an image share a
// `^Style_Image` through `arc`, which is zero in an image held by value.
// derive(Wire)
Style_Image :: struct {
	using arc:          support.Arc `wire:"skip"`,
	id:                 string, // Owned.
	source:             Style_Image_Source, // Owned.
	// Pixel ratio of the sprite image.
	pixel_ratio:        f32,
	// Whether this image should be interpreted as a signed distance field
	// icon.
	sdf:                bool,
	// Stretch areas of this image.
	stretch_x:          Image_Stretches, // Owned.
	stretch_y:          Image_Stretches, // Owned.
	// The space where text can be fit into this image.
	content:            Maybe(Image_Content),
	// If `icon-text-fit` is used in a layer with this image, this option
	// defines constraints on the horizontal scaling of the image.
	text_fit_width:     Maybe(Text_Fit),
	// If `icon-text-fit` is used in a layer with this image, this option
	// defines constraints on the vertical scaling of the image.
	text_fit_height:    Maybe(Text_Fit),
	// Whether the image stays in its style once no layer uses it, whatever
	// the map's policy for unused images says.
	keep_unused:        bool,
	// What `id`, `source` and the stretches are from; a read image's is
	// `context.allocator`.
	contents_allocator: runtime.Allocator,
}

@(private = "file")
validate_stretch :: proc(stretches: []Image_Stretch, size: f32) -> bool {
	if len(stretches) == 0 {
		return true
	}
	last := f32(0.0)
	for part in stretches {
		if part.start < last || part.end < part.start || size < part.end {
			return false
		}
		last = part.end
	}
	return true
}

@(private = "file")
validate_content :: proc(content: Image_Content, size: Size) -> bool {
	width, height := f32(size.width), f32(size.height)
	if content.left < 0.0 || width < content.left {
		return false
	}
	if content.top < 0.0 || height < content.top {
		return false
	}
	if content.right < 0.0 || width < content.right {
		return false
	}
	if content.bottom < 0.0 || height < content.bottom {
		return false
	}
	if content.right < content.left {
		return false
	}
	if content.bottom < content.top {
		return false
	}
	return true
}

// The physical dimensions of the image.
@(require_results)
style_image_size :: proc(self: ^Style_Image) -> Size {
	switch &source in self.source {
	case Premultiplied_Image:
		return source.size
	case Size:
		return source
	}
	return {}
}

// Static pixels, or nil for a dynamic image. Borrowed: valid until `self`
// changes or is destroyed.
@(require_results)
style_image_pixels :: proc(self: ^Style_Image) -> ^Premultiplied_Image {
	switch &source in self.source {
	case Premultiplied_Image:
		return &source
	case Size:
		return nil
	}
	return nil
}

// Whether frames can be published independently of the style.
@(require_results)
style_image_is_dynamic :: proc(self: ^Style_Image) -> bool {
	_, ok := self.source.(Size)
	return ok
}

// Creates an image. Fails with `.Invalid_Argument` for an empty image, pixels
// that don't fill its size, a pixel ratio that isn't positive, or stretches or
// a content area outside the image.
//
// Takes ownership of `id`, `source`, `stretch_x` and `stretch_y`, which come
// from `allocator`: the image keeps them, and a failure frees them. Free the
// image with `style_image_destroy`.
style_image_make :: proc(
	id: string,
	source: Style_Image_Source,
	pixel_ratio: f32,
	sdf: bool,
	stretch_x: Image_Stretches,
	stretch_y: Image_Stretches,
	content: Maybe(Image_Content),
	text_fit_width: Maybe(Text_Fit),
	text_fit_height: Maybe(Text_Fit),
	allocator := context.allocator,
) -> (
	image: Style_Image,
	err: Error,
) {
	return style_image_validated(
		Style_Image {
			id = id,
			source = source,
			pixel_ratio = pixel_ratio,
			sdf = sdf,
			stretch_x = stretch_x,
			stretch_y = stretch_y,
			content = content,
			text_fit_width = text_fit_width,
			text_fit_height = text_fit_height,
			contents_allocator = allocator,
		},
	)
}

// The image, when its fields describe one that can be drawn. Takes
// ownership of `self`, which a failure frees.
@(private = "file")
style_image_validated :: proc(self: Style_Image) -> (image: Style_Image, err: Error) {
	self := self
	size := style_image_size(&self)
	if size_is_empty(size) {
		err = error_invalid_argument("dimensions may not be zero")
	} else if pixels := style_image_pixels(&self); pixels != nil && !bitmap_image_valid(pixels) {
		err = error_invalid_argument("the pixels do not fill the image's dimensions")
	} else if !support.is_finite(self.pixel_ratio) || self.pixel_ratio <= 0.0 {
		err = error_invalid_argument("pixelRatio may not be <= 0")
	} else if !validate_stretch(self.stretch_x[:], f32(size.width)) {
		err = error_invalid_argument("stretchX is out of bounds or overlapping")
	} else if !validate_stretch(self.stretch_y[:], f32(size.height)) {
		err = error_invalid_argument("stretchY is out of bounds or overlapping")
	} else if content, ok := self.content.?; ok && !validate_content(content, size) {
		err = error_invalid_argument("content area is invalid")
	}
	if err != nil {
		style_image_destroy(&self)
		return {}, err
	}
	return self, nil
}

// A copy, held by value. Returns memory from `allocator`; free it with
// `style_image_destroy`.
@(require_results)
style_image_clone :: proc(self: ^Style_Image, allocator := context.allocator) -> Style_Image {
	image_ := self^
	image_.arc = {}
	image_.id = strings.clone(self.id, allocator)
	image_.source = style_image_source_clone(&self.source, allocator)
	image_.stretch_x = slice.clone_to_dynamic(self.stretch_x[:], allocator)
	image_.stretch_y = slice.clone_to_dynamic(self.stretch_y[:], allocator)
	image_.contents_allocator = allocator
	return image_
}

// Frees the ID, the source's pixels and the stretches. Leaves the zero value
// but for `arc`.
style_image_destroy :: proc(self: ^Style_Image) {
	delete(self.id, self.contents_allocator)
	style_image_source_destroy(&self.source)
	delete(self.stretch_x)
	delete(self.stretch_y)
	arc := self.arc
	self^ = {}
	self.arc = arc
}
