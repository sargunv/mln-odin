package mln_third_party_pmtiles

import "core:compress/deflate"
import "core:io"

// How a writer compresses.
//
// Crosses threads, so a writer can be moved to the thread that feeds it.
Compressor :: union #no_nil {
	No_Compression,
	Gzip_Compressor,
	Unsupported_Compressor,
}

// Returns the compression type for the `PMTiles` header.
@(require_results)
compressor_compression :: proc(compressor: ^Compressor) -> Compression {
	switch c in compressor {
	case No_Compression:
		return .None
	case Gzip_Compressor:
		return .Gzip
	case Unsupported_Compressor:
		return Compression(c)
	}
	return .Unknown
}

// Invoke `f` to write uncompressed data into an encoder wrapping `writer`, then
// finalize the encoder. `f` gets `data` back.
compressor_compress :: proc(
	compressor: ^Compressor,
	f: proc(encoder: io.Writer, data: $D) -> io.Error,
	writer: io.Writer,
	data: D,
) -> Pmt_Error {
	switch c in compressor {
	case No_Compression:
		return pmt_error_from_io_error(f(writer, data))
	case Gzip_Compressor:
		return gzip_compressor_compress(c, f, writer, data)
	case Unsupported_Compressor:
		return Pmt_Error_Unsupported_Compression(c)
	}
	return nil
}

// Passthrough (no compression).
@(private)
No_Compression :: struct {}

// Gzip compression at a level.
@(private)
Gzip_Compressor :: distinct deflate.Deflate_Level

@(private)
GZIP_COMPRESSOR_DEFAULT :: Gzip_Compressor.Level_6

@(private = "file")
gzip_compressor_compress :: proc(
	compressor: Gzip_Compressor,
	f: proc(encoder: io.Writer, data: $D) -> io.Error,
	writer: io.Writer,
	data: D,
) -> Pmt_Error {
	encoder: deflate.Writer
	if err := deflate.writer_init(&encoder, writer, .Gzip, deflate.Deflate_Level(compressor)); err != nil {
		return pmt_error_from_compress_error(err)
	}
	defer deflate.writer_destroy(&encoder)
	if err := f(deflate.writer_to_stream(&encoder), data); err != nil {
		// What was written stays a finished stream
		_ = deflate.writer_finish(&encoder)
		return pmt_error_from_io_error(err)
	}
	return pmt_error_from_compress_error(deflate.writer_finish(&encoder))
}

// The default compressor of `compression`, or one that fails for a compression
// this package cannot write.
@(require_results)
compressor_from_compression :: proc(compression: Compression) -> Compressor {
	switch compression {
	case .None:
		return No_Compression{}
	case .Gzip:
		return GZIP_COMPRESSOR_DEFAULT
	case .Unknown, .Brotli, .Zstd:
	}
	return Unsupported_Compressor(compression)
}

// Stands for a compression this package cannot write: compressing returns an
// error.
@(private)
Unsupported_Compressor :: distinct Compression

// The error of a failed gzip stream: an I/O error as it is, anything else as
// `.Unknown`.
@(private = "file")
pmt_error_from_compress_error :: proc(err: deflate.Error) -> Pmt_Error {
	if err == nil {
		return nil
	}
	return pmt_error_from_io_error(err.(io.Error) or_else .Unknown)
}
