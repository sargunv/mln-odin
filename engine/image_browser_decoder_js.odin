package mln_engine

import "base:runtime"

import mln_style "mln:style"
import "mln:support"
import web "mln:sys/web"
import mln_wire "mln:wire"

// The browser's image decoders.
//
// `createImageBitmap` decodes without premultiplying or converting colors, as the
// decoders of the other platforms do, and web_services.js reads the straight
// RGBA8 texels back through a `VideoFrame` or a canvas. They are premultiplied here,
// with the rounding of the others.
//
// A raster tile's image skips the readback (`browser_decode_bitmap`): the browser
// premultiplies its texels as it decodes them, and the bitmap goes to the GPU as it is.

foreign import mln_web_image "mln_web"

@(private = "file", default_calling_convention = "contextless")
foreign mln_web_image {
	// Decodes the image in `array`, a `Uint8Array`, or for the zero value in `data`,
	// which it copies, and answers `decode` later: with `mln_js_image_begin`, whose
	// memory it fills, then `mln_js_image_decoded`, or with `mln_js_image_failed`.
	image_decode :: proc(decode: ^Browser_Decode, data: []u8, array: web.Object) ---
	// Decodes the image into an `ImageBitmap` of premultiplied texels, and answers with
	// `mln_js_image_bitmap` or `mln_js_image_failed`.
	image_decode_bitmap :: proc(decode: ^Browser_Decode, data: []u8, array: web.Object) ---
}

// What a decode runs once with its result.
@(private = "file")
Browser_Decode_Done :: union #no_nil {
	support.Task(Decode_Straight_Result),
	support.Task(Raster_Image_Result),
}

// An image that the browser decodes, from `support.process_allocator()`. The
// browser always answers, which frees it.
@(private = "file")
Browser_Decode :: struct {
	kind:      Image_Image_Type,
	done:      Browser_Decode_Done, // Owned.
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
	data: Decoder_Source,
	kind: Image_Image_Type,
	done: support.Task(Decode_Straight_Result),
	allocator := context.allocator,
) {
	decode := browser_decode_create(kind, done, allocator)
	bytes, array := browser_decode_parts(data)
	image_decode(decode, bytes, array)
}

// Has the browser decode `data`, a raster tile's image of type `kind`, to an
// `ImageBitmap` of premultiplied texels, and runs `done` with it later, as
// `browser_decode_straight` does.
@(private)
browser_decode_bitmap :: proc(
	data: Decoder_Source,
	kind: Image_Image_Type,
	done: support.Task(Raster_Image_Result),
	allocator := context.allocator,
) {
	decode := browser_decode_create(kind, done, allocator)
	bytes, array := browser_decode_parts(data)
	image_decode_bitmap(decode, bytes, array)
}

// Takes ownership of `done`.
@(private = "file", require_results)
browser_decode_create :: proc(
	kind: Image_Image_Type,
	done: Browser_Decode_Done,
	allocator: runtime.Allocator,
) -> ^Browser_Decode {
	decode := new(Browser_Decode, support.process_allocator())
	decode^ = {
		kind      = kind,
		done      = done,
		allocator = allocator,
	}
	return decode
}

@(private = "file", require_results)
browser_decode_parts :: proc(data: Decoder_Source) -> (bytes_: []u8, array: web.Object) {
	switch source in data {
	case []u8:
		return source, {}
	case ^mln_wire.Host_Bytes:
		return nil, source.array
	}
	return
}

// Frees the decode and runs its task with its image or `bitmap`, or with `err`.
@(private = "file")
browser_decode_finish :: proc(self: ^Browser_Decode, err: mln_style.Error = nil, bitmap: Raster_Image = nil) {
	context.allocator = self.allocator
	done, image := self.done, self.image
	free(self, support.process_allocator())
	if err != nil {
		mln_style.bitmap_image_destroy(&image)
	}
	switch &task in done {
	case support.Task(Decode_Straight_Result):
		support.task_run(&task, Decode_Straight_Result{image, err})
	case support.Task(Raster_Image_Result):
		support.task_run(&task, Raster_Image_Result{bitmap, err})
	}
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

// The image is `bitmap`, an `ImageBitmap` that this takes ownership of.
@(export, private = "file")
mln_js_image_bitmap :: proc "c" (self: ^Browser_Decode, bitmap: web.Object) {
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	browser_decode_finish(self, bitmap = mln_wire.host_bitmap_create(bitmap, self.allocator))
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
