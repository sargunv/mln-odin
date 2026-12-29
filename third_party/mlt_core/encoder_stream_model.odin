package mln_third_party_mlt_core

when ODIN_TEST {
	// Owned variant of `Raw_Stream`.
	//
	// Owns `data`; free it with `encoded_stream_destroy`.
	@(private)
	Encoded_Stream :: struct {
		meta: Stream_Meta,
		data: [dynamic]u8, // Owned.
	}

	@(private)
	encoded_stream_write_to :: proc(self: ^Encoded_Stream, writer: ^[dynamic]u8) {
		append(writer, ..self.data[:])
	}

	@(private)
	encoded_stream_destroy :: proc(self: ^Encoded_Stream) {
		delete(self.data)
		self^ = {}
	}
}
