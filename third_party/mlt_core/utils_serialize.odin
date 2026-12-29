package mln_third_party_mlt_core

// Writers of the wire's parts. Each returns its error as the `Io_Error` variant of
// `Mlt_Error`.

@(private)
dynamic_write_string :: proc(self: ^[dynamic]u8, value: string) -> Mlt_Error {
	size, err := try_from_int(u32(len(value)), len(value) <= int(max(u32)))
	if err != nil {
		return io_error_from_mlt_error(err)
	}
	dynamic_write_varint(self, size)
	append(self, value)
	return nil
}

when ODIN_TEST {
	// Reverses `parse_stream` - writes a stream header then the stream data bytes.
	@(private)
	dynamic_write_stream :: proc(self: ^[dynamic]u8, stream: ^Encoded_Stream) -> Mlt_Error {
		byte_length, err := try_from_int(u32(len(stream.data)), len(stream.data) <= int(max(u32)))
		if err != nil {
			return io_error_from_mlt_error(err)
		}
		if meta_err := write_stream_meta(&stream.meta, self, false, byte_length); meta_err != nil {
			return io_error_from_mlt_error(meta_err)
		}
		encoded_stream_write_to(stream, self)
		return nil
	}

	// Reverses `parse_bool_stream` - writes a boolean stream header then the stream data bytes.
	@(private)
	dynamic_write_boolean_stream :: proc(self: ^[dynamic]u8, stream: ^Encoded_Stream) -> Mlt_Error {
		byte_length, err := try_from_int(u32(len(stream.data)), len(stream.data) <= int(max(u32)))
		if err != nil {
			return io_error_from_mlt_error(err)
		}
		if meta_err := write_stream_meta(&stream.meta, self, true, byte_length); meta_err != nil {
			return io_error_from_mlt_error(meta_err)
		}
		encoded_stream_write_to(stream, self)
		return nil
	}
}

// Each string's byte length as a `u32`. Returns memory from `allocator`; free it
// with `delete`.
@(private)
strings_to_lengths :: proc(
	values: []string,
	allocator := context.allocator,
) -> (
	lengths: [dynamic]u32,
	err: Mlt_Error,
) {
	lengths = make([dynamic]u32, 0, len(values), allocator)
	for s in values {
		n: u32
		n, err = try_from_int(u32(len(s)), len(s) <= int(max(u32)))
		if err != nil {
			delete(lengths)
			return nil, err
		}
		append(&lengths, n)
	}
	return lengths, nil
}
