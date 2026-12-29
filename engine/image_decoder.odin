package mln_engine

import "base:runtime"

import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The map's image decoding. Where an image arrives, the map calls
// `decode_source`, which hands the bytes to the platform's decoder:
// `decode_image` on the calling thread, or in the browser the browser's, which
// answers later from the event loop. A tile's job decodes its image from the
// payload it arrived in (`decode_payload`), and a raster tile's image into what
// its texture uploads (`decode_raster`). Each runs the task it is given, `done`,
// once: before it returns or, in the browser, later on the same thread.

// An image's encoded bytes. Borrowed: valid
// until the call that takes it returns.
@(private)
Decoder_Source :: []u8

// The bytes of `payload`.
// Borrowed from `payload`.
@(private = "file")
decoder_source_of :: proc(payload: ^mln_wire.Payload) -> Decoder_Source {
	switch &bytes_ in payload {
	case [dynamic]u8:
		return bytes_[:]
	case ^mln_wire.Shared_Bytes:
		return bytes_.bytes[:]
	}
	return nil
}

// What `decode_source` hands its `done`: the task owns `value`, from the
// decode's allocator, and `err` lives in temp memory.
@(private)
Decode_Result :: struct {
	value: mln_style.Premultiplied_Image, // Owned.
	err:   mln_style.Error, // nil is success.
}

// What `platform_decode_straight` hands its `done`: the task owns `value`, from the
// decode's allocator, and `err` lives in temp memory.
@(private)
Decode_Straight_Result :: struct {
	value: mln_style.Unassociated_Image, // Owned.
	err:   mln_style.Error, // nil is success.
}

// What `decode_raster` hands its `done`: the task owns `value`, and `err` lives
// in temp memory.
@(private)
Raster_Image_Result :: struct {
	value: Raster_Image, // Owned.
	err:   mln_style.Error, // nil is success.
}

// The size and the RGBA8 pixels that `decode_rgba` hands its `done`.
@(private)
Decode_Rgba_Done :: struct {
	size:   mln_style.Size,
	pixels: [dynamic]u8, // Owned.
}

// What `decode_rgba` hands its `done`: the task owns `value`, from the decode's
// allocator, and `err` lives in temp memory.
@(private)
Decode_Rgba_Done_Result :: struct {
	value: Decode_Rgba_Done, // Owned.
	err:   mln_style.Error, // nil is success.
}

// Decodes the bytes of `data` as `decode_source` does. Takes ownership of
// `done`; the image's memory comes from `allocator`.
@(private)
decode_payload :: proc(data: ^mln_wire.Payload, done: support.Task(Decode_Result), allocator := context.allocator) {
	decode_source(decoder_source_of(data), done, allocator)
}

// Decodes `data` as `decode_image` does. Data of no type that it recognizes fails
// before this returns. Takes ownership of `done`; the image's memory comes from
// `allocator`.
@(private)
decode_source :: proc(data: Decoder_Source, done: support.Task(Decode_Result), allocator := context.allocator) {
	when ODIN_OS == .JS {
		straight := support.task_make(done, proc(done: ^support.Task(Decode_Result), decoded: Decode_Straight_Result) {
				result := Decode_Result {
					err = decoded.err,
				}
				if decoded.err == nil {
					result.value = premultiply(decoded.value)
				}
				support.task_run(done, result)
			}, allocator)
		platform_decode_straight(data, straight, allocator)
	} else {
		done := done
		image, err := decode_image(data, allocator)
		support.task_run(&done, Decode_Result{image, err})
	}
}

// Decodes a raster tile's image, the bytes of `data`, as `decode_payload`
// does, into what its texture uploads: the texels, with or without `pixels`, as
// every image is decoded into the library's memory. Takes ownership of `done`;
// the image's memory comes from `allocator`.
@(private)
decode_raster :: proc(
	data: ^mln_wire.Payload,
	pixels: bool,
	done: support.Task(Raster_Image_Result),
	allocator := context.allocator,
) {
	Captures :: struct {
		done:      support.Task(Raster_Image_Result), // Owned.
		allocator: runtime.Allocator,
	}
	decode_source(
		decoder_source_of(data),
		support.task_make(Captures{done, allocator}, proc(captured: ^Captures, decoded: Decode_Result) {
				result := Raster_Image_Result {
					err = decoded.err,
				}
				if decoded.err == nil {
					result.value = raster_image_from_premultiplied_image(decoded.value, captured.allocator)
				}
				support.task_run(&captured.done, result)
			}, allocator),
		allocator,
	)
}

// Decodes `data` into RGBA8 pixels, either premultiplied or straight alpha.
// Takes ownership of `done`; the pixels' memory comes from `allocator`.
@(private)
decode_rgba :: proc(
	data: []u8,
	premultiplied: bool,
	done: support.Task(Decode_Rgba_Done_Result),
	allocator := context.allocator,
) {
	Captures :: struct {
		done:          support.Task(Decode_Rgba_Done_Result), // Owned.
		premultiplied: bool,
	}
	platform_decode_straight(
		data,
		support.task_make(Captures{done, premultiplied}, proc(captured: ^Captures, straight: Decode_Straight_Result) {
				result := Decode_Rgba_Done_Result {
					err = straight.err,
				}
				if straight.err == nil {
					if captured.premultiplied {
						image := premultiply(straight.value)
						result.value = {image.size, image.data}
					} else {
						result.value = {straight.value.size, straight.value.data}
					}
				}
				support.task_run(&captured.done, result)
			}, allocator),
		allocator,
	)
}

// Decodes `data` as `decode_image_straight` does. Takes ownership of `done`; the
// image's memory comes from `allocator`.
@(private = "file")
platform_decode_straight :: proc(
	data: []u8,
	done: support.Task(Decode_Straight_Result),
	allocator := context.allocator,
) {
	done := done
	when ODIN_OS == .JS {
		if kind, ok := image_type(data); ok {
			browser_decode_straight(data, kind, done, allocator)
		} else {
			support.task_run(&done, Decode_Straight_Result{err = mln_style.error_unsupported(UNSUPPORTED)})
		}
	} else {
		image, err := decode_image_straight(data, allocator)
		support.task_run(&done, Decode_Straight_Result{image, err})
	}
}
