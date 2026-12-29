package mln_engine

import "core:compress"
import "core:compress/deflate"
import pmtiles "mln:third_party/pmtiles"

// Compresses `raw` into a zlib stream (`windowBits = MAX_WBITS`) at
// `Z_DEFAULT_COMPRESSION` (level 6), `memLevel` 8, `Z_DEFAULT_STRATEGY`.
//
// The compressed bytes (and so their length) can differ from those of
// another zlib implementation at the same settings.
//
// Returns memory from `allocator`.
@(require_results)
compress :: proc(raw: []u8, allocator := context.allocator) -> (compressed: [dynamic]u8, err: Maybe(string)) {
	compressed = make([dynamic]u8, allocator)
	if deflate_err := deflate.compress_zlib(&compressed, raw, .Level_6, allocator = allocator); deflate_err != nil {
		delete(compressed)
		return nil, "failed to deflate"
	}
	return compressed, nil
}

// Whether `v` is longer than two bytes and starts with a gzip or zlib header
// (with one of the four usual zlib compression levels).
@(private, require_results)
is_compressed :: proc(v: []u8) -> bool {
	if len(v) <= 2 {
		return false
	}
	switch v[0] {
	case 0x1f:
		// gzip (RFC 1952)
		return v[1] == 0x8b
	case 0x78:
		// zlib (RFC 1950), whose second byte holds the level: none, fast,
		// default or best.
		return v[1] == 0x01 || v[1] == 0x5E || v[1] == 0x9C || v[1] == 0xDA
	}
	return false
}

// Inflates a zlib or gzip stream (zlib's header auto-detection,
// `MAX_WBITS + 32`). Bytes after the end of the stream are ignored, and a
// stream that ends early is an error. Returns memory from `allocator`.
@(private, require_results)
decompress :: proc(raw: []u8, allocator := context.allocator) -> (decompressed: [dynamic]u8, err: Maybe(string)) {
	if len(raw) >= 2 && raw[0] == 0x1f && raw[1] == 0x8b {
		// gzip (rfc1952): one member; the decoder checks the CRC-32 and size trailer.
		result, message := pmtiles.gz_decoder_read_to_end(raw, allocator)
		if message != "" {
			return nil, message
		}
		return result, nil
	}

	decompressed = make([dynamic]u8, allocator)
	if inflate_err := deflate.decompress_zlib(&decompressed, raw, allocator = allocator); inflate_err != nil {
		delete(decompressed)
		return nil, inflate_error_message(raw, inflate_err)
	}
	// Tiles keep their data, and inflating starts with four times the
	// compressed size.
	shrink(&decompressed)
	return decompressed, nil
}

// Why core:compress/deflate failed with `err` to inflate `raw`, a zlib stream,
// in zlib's words. Where `err` stands for several of zlib's messages, it is the
// start that they share. A constant.
@(private = "file", require_results)
inflate_error_message :: proc(raw: []u8, err: compress.Error) -> string {
	UNKNOWN :: "deflate decompression error"
	// The header's checks, in zlib's order.
	if len(raw) >= 2 {
		cmf, flg := raw[0], raw[1]
		if (u32(cmf) << 8 | u32(flg)) % 31 != 0 {
			return UNKNOWN + ": incorrect header check"
		} else if cmf & 0x0f != 8 {
			return UNKNOWN + ": unknown compression method"
		} else if cmf >> 4 > 7 {
			return UNKNOWN + ": invalid window size"
		} else if flg & 0x20 != 0 && len(raw) >= 6 {
			return UNKNOWN + ": requires a dictionary"
		} else if flg & 0x20 != 0 {
			return "decompression error"
		}
	}
	#partial switch e in err {
	case compress.General_Error:
		#partial switch e {
		case .Stream_Too_Short:
			// The input ended early.
			return "decompression error"
		case .Checksum_Failed:
			return UNKNOWN + ": incorrect data check"
		}
	case compress.Deflate_Error:
		#partial switch e {
		case .Huffman_Bad_Sizes:
			return UNKNOWN + ": too many length or distance symbols"
		case .Bad_Distance:
			return UNKNOWN + ": invalid distance too far back"
		case .Len_Nlen_Mismatch:
			return UNKNOWN + ": invalid stored block lengths"
		case .BType_3:
			return UNKNOWN + ": invalid block type"
		}
	}
	return UNKNOWN
}
