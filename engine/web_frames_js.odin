package mln_engine// lint: os-token (only a browser has Web Workers)

import "mln:support"
import web "mln:sys/web"
import mln_wire "mln:wire"

// Frames as they cross between modules, each in its Web Worker: the map side's requests
// to its tile workers, and their replies. web_tile_workers.js says what they look like
// there, and rejects those of another shape.
//
// The receiving module copies only a frame's bytes into its memory, and keeps the
// payloads as they arrived (`mln_wire.Host_Bytes`, `mln_wire.Host_Bitmap`).

foreign import mln_js_frames "mln_web"

@(private = "file", default_calling_convention = "contextless")
foreign mln_js_frames {
	// Adds a frame to the next message (`tile_requests_post`, `tile_replies_post`), and
	// frees its payloads' numbers.
	tile_frame_add :: proc(bytes: [^]u8, size: i32, payloads: [^]web.Object, count: i32) ---
}

// A payload of a frame that arrived.
@(private)
Web_Frame_Payload :: struct {
	bitmap: b32, // Else an array.
	object: web.Object, // Owned.
}

// The frame that arrived as its bytes and payloads, memory that the function `put` of
// web_tile_workers.js made, which it takes ownership of. Returns memory from
// `support.process_allocator()`; free it with `encoded_destroy`.
@(private, require_results)
web_frame_take :: proc(bytes_: [^]u8, size: i32, payloads: [^]Web_Frame_Payload, count: i32) -> Encoded {
	allocator := support.process_allocator()
	frame := Encoded {
		bytes    = support.js_bytes_take(bytes_, size),
		payloads = make([dynamic]mln_wire.Payload, 0, int(count), allocator),
	}
	for payload in payloads[:count] {
		if payload.bitmap {
			append(&frame.payloads, mln_wire.host_bitmap_create(payload.object, allocator))
		} else {
			append(&frame.payloads, mln_wire.host_bytes_make(payload.object))
		}
	}
	support.mln_js_free(payloads)
	return frame
}

// Adds `frame` to the next message, whose post transfers the payloads: they leave this
// module, and those in its memory are copied out once. Takes ownership of `frame`.
@(private)
web_frame_add :: proc(frame: Encoded) {
	frame := frame
	defer encoded_destroy(&frame)
	payloads := make([]web.Object, len(frame.payloads), context.temp_allocator)
	for &payload, i in frame.payloads {
		switch &held in payload {
		case [dynamic]u8:
			payloads[i] = web.bytes_make(held[:])
		case ^mln_wire.Shared_Bytes:
			payloads[i] = web.bytes_make(held.bytes[:])
		case mln_wire.Host_Bytes:
			payloads[i] = held.array
			held = {}
		case ^mln_wire.Host_Bitmap:
			payloads[i] = mln_wire.host_bitmap_take(held)
			if payloads[i] == {} {
				// One that is gone fails to read on the other side.
				payloads[i] = web.bytes_make(nil)
			}
		}
	}
	tile_frame_add(raw_data(frame.bytes), i32(len(frame.bytes)), raw_data(payloads), i32(len(payloads)))
}
