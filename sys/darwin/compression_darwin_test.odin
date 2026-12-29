#+build darwin
#+test
#+private file
package mln_sys_darwin

import "core:testing"
import "mln:support/testkit"

// khmer.woff2's Brotli stream: after its 16-entry table directory, at byte
// 91, 1655 bytes (the header's totalCompressedSize) that decode to the 3330
// bytes the directory declares.
STREAM_OFFSET :: 91
STREAM_SIZE :: 1655
DECODED_SIZE :: 3330
// The FNV-1a of what the oracle, brotli-decompressor 6.4.2, decodes the stream
// to.
DECODED_FNV :: 0x58da17027d0c1cee

fnv :: proc(data: []u8) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for b in data {
		h = (h ~ u64(b)) * 0x100000001b3
	}
	return h
}

// Decodes `src` into `out`; returns the bytes written, or 0 when `src` does not
// hold a whole stream that ends within `out`.
decode :: proc(src: []u8, out: []u8) -> int {
	stream: compression_stream
	if compression_stream_init(&stream, .DECODE, .BROTLI) != .OK {
		return 0
	}
	defer compression_stream_destroy(&stream)
	stream.dst_ptr, stream.dst_size = raw_data(out), len(out)
	stream.src_ptr, stream.src_size = raw_data(src), len(src)
	if compression_stream_process(&stream, {.FINALIZE}) != .END {
		return 0
	}
	return len(out) - int(stream.dst_size)
}

@(test)
port__compression__a_woff2_brotli_stream_decodes_as_brotli_decompressor_decodes_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := testkit.read_crate_file(t, "crates/core/engine", "tests/fixtures/khmer.woff2")
	if !ok {
		return
	}
	defer delete(font)
	if !testing.expect(t, len(font) >= STREAM_OFFSET + STREAM_SIZE) {
		return
	}
	total_compressed := int(font[20]) << 24 | int(font[21]) << 16 | int(font[22]) << 8 | int(font[23])
	testing.expect_value(t, total_compressed, STREAM_SIZE)
	stream := font[STREAM_OFFSET:][:STREAM_SIZE]

	out := make([]u8, DECODED_SIZE + 1)
	defer delete(out)
	n := decode(stream, out)
	testing.expect_value(t, n, DECODED_SIZE)
	testing.expect_value(t, fnv(out[:n]), DECODED_FNV)

	// A truncated stream is an error only at the end of the input.
	stream_: compression_stream
	testing.expect_value(t, compression_stream_init(&stream_, .DECODE, .BROTLI), compression_status.OK)
	defer compression_stream_destroy(&stream_)
	stream_.dst_ptr, stream_.dst_size = raw_data(out), len(out)
	stream_.src_ptr, stream_.src_size = raw_data(stream), STREAM_SIZE / 2
	testing.expect_value(t, compression_stream_process(&stream_, {}), compression_status.OK)
	testing.expect_value(t, compression_stream_process(&stream_, {.FINALIZE}), compression_status.ERROR)

	// A truncated or corrupted stream doesn't decode to the declared size.
	testing.expect(t, decode(stream[:STREAM_SIZE / 2], out) != DECODED_SIZE, "a truncated stream")
	bad := make([]u8, STREAM_SIZE)
	defer delete(bad)
	copy(bad, stream)
	bad[STREAM_SIZE / 2] ~= 0x5a
	testing.expect(t, decode(bad, out) != DECODED_SIZE, "a corrupted stream")
	testing.expect_value(t, decode({}, out), 0)
}
