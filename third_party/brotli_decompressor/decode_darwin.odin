#+build darwin
package mln_third_party_brotli_decompressor

import "base:runtime"
import "mln:sys/darwin"

// One `compression_stream_process` call over all of `input` into `output`.
//
// libcompression reports a stream that wants more as one status, so the buffers
// left over say which it wants: output space left means the input ran out,
// input left means the output filled. When both ran out together, one more call
// with one spare byte of output and no input tells them apart: a byte comes out
// only when the output filled first.
@(private)
decompress_stream_platform :: proc(
	input: []u8,
	output: []u8,
	_: runtime.Allocator,
) -> (
	result: Brotli_Result,
	total_out: int,
) {
	stream: darwin.compression_stream
	if darwin.compression_stream_init(&stream, .DECODE, .BROTLI) != .OK {
		return .Result_Failure, 0
	}
	defer darwin.compression_stream_destroy(&stream)
	stream.dst_ptr = raw_data(output)
	stream.dst_size = uint(len(output))
	stream.src_ptr = raw_data(input)
	stream.src_size = uint(len(input))
	// No `.FINALIZE`, so that a stream cut short wants more input rather than
	// failing.
	status := darwin.compression_stream_process(&stream, {})
	total_out = len(output) - int(stream.dst_size)
	switch status {
	case .END:
		return .Result_Success, total_out
	case .ERROR:
		return .Result_Failure, total_out
	case .OK:
	}
	if stream.dst_size > 0 {
		return .Needs_More_Input, total_out
	}
	if stream.src_size > 0 {
		return .Needs_More_Output, total_out
	}
	spare: [1]u8
	stream.dst_ptr = raw_data(spare[:])
	stream.dst_size = len(spare)
	probe := darwin.compression_stream_process(&stream, {})
	if stream.dst_size == 0 {
		return .Needs_More_Output, total_out
	}
	switch probe {
	case .END:
		return .Result_Success, total_out
	case .OK:
		return .Needs_More_Input, total_out
	case .ERROR:
		return .Result_Failure, total_out
	}
	return .Result_Failure, total_out
}
