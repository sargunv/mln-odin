package mln_backends_glsl

import "mln:sys/darwin"

// `content` as one Brotli stream. Returns memory from `allocator`; the error is
// static.
@(private)
compress :: proc(content: []u8, allocator := context.allocator) -> (compressed: []u8, err: Maybe(string)) {
	stream: darwin.compression_stream
	if darwin.compression_stream_init(&stream, .ENCODE, .BROTLI) != .OK {
		return nil, "the system has no Brotli encoder"
	}
	defer darwin.compression_stream_destroy(&stream)
	out := make([dynamic]u8, allocator)
	buffer: [16 * 1024]u8
	stream.src_ptr = raw_data(content)
	stream.src_size = uint(len(content))
	for {
		stream.dst_ptr = raw_data(buffer[:])
		stream.dst_size = len(buffer)
		status := darwin.compression_stream_process(&stream, {.FINALIZE})
		append(&out, ..buffer[:len(buffer) - int(stream.dst_size)])
		switch status {
		case .END:
			return out[:], nil
		case .OK:
		case .ERROR:
			delete(out)
			return nil, "the system's Brotli encoder failed"
		}
	}
}
