package mln_engine

import "base:runtime"

import mln_style "mln:style"
import "mln:support"

// The browser's image decoders.
//
// `createImageBitmap` decodes without premultiplying or converting colors, as the
// decoders of the other platforms do, and web_services.js reads the straight
// RGBA8 texels back through a `VideoFrame` or a canvas. They are premultiplied here,
// with the rounding of the others.

foreign import mln_web_image "mln_web"

@(private = "file", default_calling_convention = "contextless")
foreign mln_web_image {
	// Decodes the image in `data`, which it copies, and answers `decode` later:
	// with `mln_js_image_begin`, whose memory it fills, then `mln_js_image_decoded`,
	// or with `mln_js_image_failed`.
	image_decode :: proc(decode: ^Browser_Decode, data: []u8) ---
}

// An image that the browser decodes, from `support.process_allocator()`. The
// browser always answers, which frees it.
@(private = "file")
Browser_Decode :: struct {
	kind:      Image_Image_Type,
	done:      support.Task(Decode_Straight_Result), // Owned.
	image:     mln_style.Unassociated_Image, // Owned: from `allocator`.
	// The image's memory, and what `done` runs with.
	allocator: runtime.Allocator,
}

// Has the browser decode `data`, an image of type `kind`, to straight RGBA8, and
// runs `done` with it later, on the event loop. The image fails to decode with an
// invalid-argument error. Takes ownership of `done`; the image's memory comes from
// `allocator`.
@(private)
browser_decode_straight :: proc(
	data: []u8,
	kind: Image_Image_Type,
	done: support.Task(Decode_Straight_Result),
	allocator := context.allocator,
) {
	decode := new(Browser_Decode, support.process_allocator())
	decode^ = {
		kind      = kind,
		done      = done,
		allocator = allocator,
	}
	image_decode(decode, data)
}

// Frees the decode and runs its task with its image, or with `err`.
@(private = "file")
browser_decode_finish :: proc(self: ^Browser_Decode, err: mln_style.Error = nil) {
	context.allocator = self.allocator
	done, image := self.done, self.image
	free(self, support.process_allocator())
	if err != nil {
		mln_style.bitmap_image_destroy(&image)
	}
	support.task_run(&done, Decode_Straight_Result{image, err})
}

@(private = "file", require_results)
browser_decode_format :: proc(self: ^Browser_Decode) -> string {
	switch self.kind {
	case .Png:
		return "PNG"
	case .Webp:
		return "WebP"
	case .Jpeg:
		return "JPEG"
	}
	return "image"
}

// The memory for the texels of an image of `width` by `height` that the browser
// decoded. Nil where there isn't as much, which ends the decode.
@(export, private = "file")
mln_js_image_begin :: proc "c" (self: ^Browser_Decode, width, height: u32) -> [^]u8 {
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	size := mln_style.Size{width, height}
	bytes := mln_style.size_area(size) * 4
	{
		// The image fails, rather than the module.
		support.fallible_scope()
		texels, err := make([dynamic]u8, int(bytes), self.allocator)
		if err == nil {
			self.image = {
				size = size,
				data = texels,
			}
			return raw_data(texels)
		}
	}
	browser_decode_finish(self, mln_style.error_failedf("allocating the pixels of a %dx%d image", width, height))
	return nil
}

// The texels are in the memory of `mln_js_image_begin`.
@(export, private = "file")
mln_js_image_decoded :: proc "c" (self: ^Browser_Decode) {
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	browser_decode_finish(self)
}

// The browser didn't decode an image. Takes ownership of `message`, text from
// `mln_js_allocate`.
@(export, private = "file")
mln_js_image_failed :: proc "c" (self: ^Browser_Decode, message: cstring) {
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	message := support.js_text_take(message, context.temp_allocator) or_else ""
	browser_decode_finish(
		self,
		mln_style.error_invalid_argumentf("invalid %s: %s", browser_decode_format(self), message),
	)
}
