package mln_engine

import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The map's image decoding. Where an image arrives, the map calls
// `decode_source`, which decodes it on the calling thread. A tile's job decodes
// its image from the payload it arrived in (`decode_payload`), and a raster
// tile's image into what its texture uploads (`decode_raster`). Each runs the
// task it is given, `done`, before it returns.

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

// Decodes `data` as `decode_image` does. Takes ownership of `done`; the
// image's memory comes from `allocator`.
@(private)
decode_source :: proc(data: Decoder_Source, done: support.Task(Decode_Result), allocator := context.allocator) {
	done := done
	image, err := decode_image(data, allocator)
	support.task_run(&done, Decode_Result{image, err})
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
	done := done
	image, err := decode_image(decoder_source_of(data), allocator)
	result := Raster_Image_Result {
		err = err,
	}
	if err == nil {
		result.value = raster_image_from_premultiplied_image(image, allocator)
	}
	support.task_run(&done, result)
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
	done := done
	straight, err := decode_image_straight(data, allocator)
	result := Decode_Rgba_Done_Result {
		err = err,
	}
	if err == nil {
		if premultiplied {
			image := premultiply(straight)
			result.value = {image.size, image.data}
		} else {
			result.value = {straight.size, straight.data}
		}
	}
	support.task_run(&done, result)
}
