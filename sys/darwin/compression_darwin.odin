package mln_sys_darwin

// Brotli decoding through libcompression, which macOS has from version 12 on.
// Its stream API is bound, not `compression_decode_buffer`: a stream's status
// tells a finished one from one that wants more input or output.

import "core:c"

foreign import libcompression "system:compression"

// `compression_algorithm`, of the algorithms mln-rs decodes.
compression_algorithm :: enum c.int {
	BROTLI = 0xB02,
}

// `compression_stream`: the caller sets the four buffer fields before each
// `compression_stream_process` call, which advances them past what it read
// and wrote; `state` belongs to the library.
compression_stream :: struct {
	dst_ptr:  [^]u8,
	dst_size: c.size_t,
	src_ptr:  [^]u8,
	src_size: c.size_t,
	state:    rawptr,
}
#assert(size_of(compression_stream) == 40)
#assert(offset_of(compression_stream, src_ptr) == 16)
#assert(offset_of(compression_stream, state) == 32)

// `compression_stream_operation`.
compression_stream_operation :: enum c.int {
	ENCODE = 0,
	DECODE = 1,
}

// `compression_stream_flags`, as bit indices.
compression_stream_flag :: enum c.int {
	FINALIZE = 0, // 0x0001
}
compression_stream_flags :: bit_set[compression_stream_flag;c.int]

// `compression_status`.
compression_status :: enum c.int {
	OK    = 0,
	ERROR = -1,
	END   = 1,
}

@(default_calling_convention = "c")
foreign libcompression {
	// Zeroes `stream`'s buffer fields and allocates its `state`; once it
	// returns `.OK`, free that with `compression_stream_destroy`.
	compression_stream_init :: proc(stream: ^compression_stream, operation: compression_stream_operation, algorithm: compression_algorithm) -> compression_status ---

	// Decodes (or encodes) until the source is empty, the destination is
	// full, the stream ends (`.END`) or an error (`.ERROR`); `.OK` asks for
	// more input or more output space. Without `.FINALIZE` a truncated stream
	// is `.OK`, not an error.
	compression_stream_process :: proc(stream: ^compression_stream, flags: compression_stream_flags) -> compression_status ---

	// Frees `stream`'s `state`.
	compression_stream_destroy :: proc(stream: ^compression_stream) -> compression_status ---
}
