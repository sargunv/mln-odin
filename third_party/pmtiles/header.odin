package mln_third_party_pmtiles

import "base:runtime"

import "core:compress"
import "core:compress/deflate"
import "core:encoding/endian"
import "core:hash"
import "core:io"
import "core:strings"
import "mln:support"

@(private)
MAX_INITIAL_BYTES :: 16_384
@(private)
HEADER_SIZE :: 127

// The header of a `PMTiles` file, containing metadata about the tiles. A count
// of 0 is unknown.
Header :: struct {
	version:              u8,
	root_offset:          u64,
	root_length:          u64,
	metadata_offset:      u64,
	metadata_length:      u64,
	leaf_offset:          u64,
	leaf_length:          u64,
	data_offset:          u64,
	data_length:          u64,
	n_addressed_tiles:    u64,
	n_tile_entries:       u64,
	n_tile_contents:      u64,
	clustered:            bool,
	internal_compression: Compression,
	// The compression used for tile data.
	tile_compression:     Compression,
	// The type of tiles.
	tile_type:            Tile_Type,
	// The minimum zoom level.
	min_zoom:             u8,
	// The maximum zoom level.
	max_zoom:             u8,
	// The minimum longitude.
	min_longitude:        f64,
	// The minimum latitude.
	min_latitude:         f64,
	// The maximum longitude.
	max_longitude:        f64,
	// The maximum latitude.
	max_latitude:         f64,
	// The zoom level for the center point.
	center_zoom:          u8,
	// The longitude of the center point.
	center_longitude:     f64,
	// The latitude of the center point.
	center_latitude:      f64,
}

// A parsed header with several owners. Retain it with `support.arc_clone`,
// release it with `support.arc_release`. Crosses threads: nobody changes the
// header while it is shared.
Shared_Header :: struct {
	using arc: support.Arc,
	header:    Header,
}

// Returns memory from `allocator` with one strong reference; release it with
// `support.arc_release`.
@(require_results)
shared_header_create :: proc(header: Header, allocator := context.allocator) -> ^Shared_Header {
	return support.arc_create(Shared_Header{header = header}, allocator)
}

// The header the writer starts from.
@(private)
header_make :: proc(tile_compression: Compression, tile_type: Tile_Type) -> Header {
	return {
		version = 3,
		root_offset = u64(HEADER_SIZE),
		metadata_offset = u64(MAX_INITIAL_BYTES),
		clustered = true,
		internal_compression = .Gzip,
		tile_compression = tile_compression,
		tile_type = tile_type,
		max_zoom = 22,
		min_longitude = -180.0,
		min_latitude = -85.051_129,
		max_longitude = 180.0,
		max_latitude = 85.051_129,
	}
}

// Supported compression types for `PMTiles` data.
// derive(Debug)
Compression :: enum {
	// Unknown compression.
	Unknown,
	// No compression.
	None,
	// Gzip compression.
	Gzip,
	// Brotli compression.
	Brotli,
	// Zstandard compression.
	Zstd,
}

// Returns the content encoding string for this compression type, if applicable.
@(require_results)
compression_content_encoding :: proc(compression: Compression) -> (name: string, ok: bool) {
	switch compression {
	case .Gzip:
		return "gzip", true
	case .Brotli:
		return "br", true
	case .Zstd:
		return "zstd", true
	case .Unknown, .None:
	}
	return "", false
}

// Decompresses bytes that are already in memory, so there is no I/O to wait for.
//
// Takes ownership of `bytes`, which `allocator` allocated: `.None` returns
// them as they are, any other compression frees them. Returns memory from
// `allocator`.
@(private)
compression_decompress :: proc(
	compression: Compression,
	bytes_: []u8,
	allocator := context.allocator,
) -> (
	decompressed: []u8,
	err: Pmt_Error,
) {
	if compression == .None {
		return bytes_, nil
	}
	defer delete(bytes_, allocator)
	if compression != .Gzip {
		return nil, Pmt_Error_Unsupported_Compression(compression)
	}

	data, message := gz_decoder_read_to_end(bytes_, allocator)
	if message != "" {
		return nil, Pmt_Error_Reading{message = message}
	}
	return data[:], nil
}

compression_try_from_u8 :: proc(value: u8) -> (compression: Compression, err: Pmt_Error) {
	switch value {
	case 0:
		return .Unknown, nil
	case 1:
		return .None, nil
	case 2:
		return .Gzip, nil
	case 3:
		return .Brotli, nil
	case 4:
		return .Zstd, nil
	case:
		return .Unknown, Pmt_Error_Invalid_Compression{}
	}
}

// Supported tile types for `PMTiles`.
// derive(Debug)
Tile_Type :: enum {
	// Unknown tile type.
	Unknown,
	// Mapbox Vector Tile.
	Mvt,
	// PNG image tile.
	Png,
	// JPEG image tile.
	Jpeg,
	// WebP image tile.
	Webp,
	// AVIF image tile.
	Avif,
	// `MapLibre Vector Tile`.
	Mlt,
}

// Returns the MIME content type for this tile type.
@(require_results)
tile_type_content_type :: proc(tile_type: Tile_Type) -> string {
	@(static, rodata)
	types := [Tile_Type]string {
		.Mvt     = "application/vnd.mapbox-vector-tile",
		.Png     = "image/png",
		.Webp    = "image/webp",
		.Jpeg    = "image/jpeg",
		.Avif    = "image/avif",
		.Mlt     = "application/vnd.maplibre-vector-tile",
		.Unknown = "application/octet-stream",
	}
	return types[tile_type]
}

tile_type_try_from_u8 :: proc(value: u8) -> (tile_type: Tile_Type, err: Pmt_Error) {
	switch value {
	case 0:
		return .Unknown, nil
	case 1:
		return .Mvt, nil
	case 2:
		return .Png, nil
	case 3:
		return .Jpeg, nil
	case 4:
		return .Webp, nil
	case 5:
		return .Avif, nil
	case 6:
		return .Mlt, nil
	case:
		return .Unknown, Pmt_Error_Invalid_Tile_Type{}
	}
}

@(private = "file")
V3_MAGIC :: "PMTiles"
@(private = "file")
V2_MAGIC :: "PM"

@(private = "file")
header_read_coordinate_part :: proc(buf: ^[]u8) -> f64 {
	return f64(buf_get_i32_le(buf)) / 10_000_000.
}

// Attempts to parse a Header from a byte buffer.
//
// Fails if the byte buffer is shorter than a header, or contains invalid
// `PMTiles` header data.
header_try_from_bytes :: proc(bytes_: []u8) -> (header: Header, err: Pmt_Error) {
	bytes_ := bytes_
	// The magic number identifies the version, whatever the length of the data
	if !strings.has_prefix(string(bytes_), V3_MAGIC) {
		if strings.has_prefix(V3_MAGIC, string(bytes_)) {
			// A truncated v3 header
			return {}, Pmt_Error_Invalid_Header{}
		}
		if strings.has_prefix(string(bytes_), V2_MAGIC) {
			return {}, Pmt_Error_Unsupported_Pm_Tiles_Version{}
		}
		return {}, Pmt_Error_Invalid_Magic_Number{}
	}

	// Every read below then has enough bytes
	if len(bytes_) < HEADER_SIZE {
		return {}, Pmt_Error_Invalid_Header{}
	}

	bytes_ = bytes_[len(V3_MAGIC):] // "PMTiles" = 7

	h: Header
	h.version = buf_get_u8(&bytes_) // 8
	h.root_offset = buf_get_u64_le(&bytes_) // 16
	h.root_length = buf_get_u64_le(&bytes_) // 24
	h.metadata_offset = buf_get_u64_le(&bytes_) // 32
	h.metadata_length = buf_get_u64_le(&bytes_) // 40
	h.leaf_offset = buf_get_u64_le(&bytes_) // 48
	h.leaf_length = buf_get_u64_le(&bytes_) // 56
	h.data_offset = buf_get_u64_le(&bytes_) // 64
	h.data_length = buf_get_u64_le(&bytes_) // 72
	h.n_addressed_tiles = buf_get_u64_le(&bytes_) // 80
	h.n_tile_entries = buf_get_u64_le(&bytes_) // 88
	h.n_tile_contents = buf_get_u64_le(&bytes_) // 96
	h.clustered = buf_get_u8(&bytes_) == 1 // 97
	h.internal_compression = compression_try_from_u8(buf_get_u8(&bytes_)) or_return // 98
	h.tile_compression = compression_try_from_u8(buf_get_u8(&bytes_)) or_return // 99
	h.tile_type = tile_type_try_from_u8(buf_get_u8(&bytes_)) or_return // 100
	h.min_zoom = buf_get_u8(&bytes_) // 101
	h.max_zoom = buf_get_u8(&bytes_) // 102
	h.min_longitude = header_read_coordinate_part(&bytes_) // 106
	h.min_latitude = header_read_coordinate_part(&bytes_) // 110
	h.max_longitude = header_read_coordinate_part(&bytes_) // 114
	h.max_latitude = header_read_coordinate_part(&bytes_) // 118
	h.center_zoom = buf_get_u8(&bytes_) // 119
	h.center_longitude = header_read_coordinate_part(&bytes_) // 123
	h.center_latitude = header_read_coordinate_part(&bytes_) // 127
	return h, nil
}

// Writes the header's 127 bytes to `writer`.
// impl(WriteTo)
@(private)
header_write_to :: proc(header: ^Header, writer: io.Writer) -> (err: io.Error) {
	// Write a magic number
	write_all(writer, transmute([]u8)string(V3_MAGIC)) or_return

	// Write header fields
	write_all(writer, []u8{header.version}) or_return
	write_u64_le(writer, header.root_offset) or_return
	write_u64_le(writer, header.root_length) or_return
	write_u64_le(writer, header.metadata_offset) or_return
	write_u64_le(writer, header.metadata_length) or_return
	write_u64_le(writer, header.leaf_offset) or_return
	write_u64_le(writer, header.leaf_length) or_return
	write_u64_le(writer, header.data_offset) or_return
	write_u64_le(writer, header.data_length) or_return
	write_u64_le(writer, header.n_addressed_tiles) or_return
	write_u64_le(writer, header.n_tile_entries) or_return
	write_u64_le(writer, header.n_tile_contents) or_return
	write_all(writer, []u8{u8(header.clustered)}) or_return
	write_all(writer, []u8{u8(header.internal_compression)}) or_return
	write_all(writer, []u8{u8(header.tile_compression)}) or_return
	write_all(writer, []u8{u8(header.tile_type)}) or_return
	write_all(writer, []u8{header.min_zoom}) or_return
	write_all(writer, []u8{header.max_zoom}) or_return
	header_write_coordinate_part(writer, header.min_longitude) or_return
	header_write_coordinate_part(writer, header.min_latitude) or_return
	header_write_coordinate_part(writer, header.max_longitude) or_return
	header_write_coordinate_part(writer, header.max_latitude) or_return
	write_all(writer, []u8{header.center_zoom}) or_return
	header_write_coordinate_part(writer, header.center_longitude) or_return
	header_write_coordinate_part(writer, header.center_latitude) or_return

	return nil
}

@(private = "file")
header_write_coordinate_part :: proc(writer: io.Writer, value: f64) -> io.Error {
	bytes: [4]u8
	endian.put_i32(bytes[:], .Little, support.saturating_cast(i32, support.round(value * 10_000_000.0)))
	return write_all(writer, bytes[:])
}

@(private)
write_all :: proc(writer: io.Writer, bytes_: []u8) -> io.Error {
	_, err := io.write_full(writer, bytes_)
	return err
}

@(private = "file")
write_u64_le :: proc(writer: io.Writer, value: u64) -> io.Error {
	bytes: [8]u8
	endian.put_u64(bytes[:], .Little, value)
	return write_all(writer, bytes[:])
}

// Takes a value off `buf`, which the caller has checked is long enough.
@(private = "file")
buf_get_u8 :: proc(buf: ^[]u8) -> u8 {
	value := buf[0]
	buf^ = buf[1:]
	return value
}

// Takes a value off `buf`, which the caller has checked is long enough.
@(private = "file")
buf_get_u64_le :: proc(buf: ^[]u8) -> u64 {
	value, _ := endian.get_u64(buf[:8], .Little)
	buf^ = buf[8:]
	return value
}

// Takes a value off `buf`, which the caller has checked is long enough.
@(private = "file")
buf_get_i32_le :: proc(buf: ^[]u8) -> i32 {
	value, _ := endian.get_i32(buf[:4], .Little)
	buf^ = buf[4:]
	return value
}

// The flags of a gzip member's header.
@(private = "file")
GZ_FHCRC :: u8(1 << 1)
@(private = "file")
GZ_FEXTRA :: u8(1 << 2)
@(private = "file")
GZ_FNAME :: u8(1 << 3)
@(private = "file")
GZ_FCOMMENT :: u8(1 << 4)
@(private = "file")
GZ_FRESERVED :: u8(1 << 5 | 1 << 6 | 1 << 7)

// The maximum length of the header filename and comment fields. More than
// enough for these fields in reasonable use, but prevents possible attacks.
@(private = "file")
GZ_MAX_HEADER_BUF :: 65535

// The messages of a failed gzip read are flate2's.
@(private = "file")
GZ_BAD_HEADER :: "invalid gzip header"
@(private = "file")
GZ_CORRUPT :: "corrupt gzip stream does not have a matching checksum"
@(private = "file")
GZ_FIELD_TOO_LONG :: "gzip header field too long"
@(private = "file")
DEFLATE_CORRUPT :: "corrupt deflate stream"
@(private = "file")
DEFLATE_INCOMPLETE :: "incomplete deflate stream"

// Decompresses the first gzip member of `bytes_` and checks it against its
// trailer. What follows the member is left unread. On failure, `message` is a
// constant that says why, and nothing is returned. Returns memory from
// `allocator`.
//
// Public because the engine's storage reads its gzip data through the same
// decoder.
gz_decoder_read_to_end :: proc(
	bytes_: []u8,
	allocator: runtime.Allocator,
) -> (
	decompressed: [dynamic]u8,
	message: string,
) {
	r := bytes_
	if header_message := gz_header_parse(&r); header_message != "" {
		return nil, header_message
	}

	data := make([dynamic]u8, allocator)
	defer if message != "" {
		delete(data)
	}
	input: []u8
	ctx: compress.Context
	err: compress.Error
	// The last four bytes are the data's size, if nothing follows the member:
	// then the data takes no more memory than it needs. Otherwise it's
	// inflated again without a size.
	size, _ := endian.get_u32(bytes_[len(bytes_) - 4:], .Little)
	for expected in ([?]int{int(size), -1}) {
		clear(&data)
		input = r
		ctx = compress.init_context_from_slice(&input, output = &data)
		err = deflate.decompress_raw_from_context(&ctx, expected, allocator = allocator)
		if err == nil {
			break
		}
	}
	if err != nil {
		return nil, deflate_error_message(err)
	}

	// The trailer: the CRC-32 and the size of the data, modulo 2^32
	trailer: [8]u8
	if compress.read_slice(&ctx, trailer[:]) != nil {
		return nil, IO_ERROR_UNEXPECTED_EOF
	}
	crc, _ := endian.get_u32(trailer[0:4], .Little)
	amt, _ := endian.get_u32(trailer[4:8], .Little)
	if crc != hash.crc32(data[:]) || amt != u32(len(data)) {
		return nil, GZ_CORRUPT
	}
	return data, ""
}

// The message of an inflate failure: the input ended before the stream did, or
// the stream is corrupt.
@(private = "file")
deflate_error_message :: proc(err: compress.Error) -> string {
	#partial switch e in err {
	case compress.General_Error:
		if e == .Stream_Too_Short {
			return DEFLATE_INCOMPLETE
		}
	case io.Error:
		if e == .EOF || e == .Unexpected_EOF || e == .Short_Buffer {
			return DEFLATE_INCOMPLETE
		}
	}
	return DEFLATE_CORRUPT
}

// Skips a gzip member's header, checking it. Returns a message on failure.
@(private = "file")
gz_header_parse :: proc(r: ^[]u8) -> (message: string) {
	// Start
	if len(r) < 10 {
		return IO_ERROR_UNEXPECTED_EOF
	}
	buffer := r[:10]
	r^ = r[10:]
	// Gzip identification bytes
	if buffer[0] != 0x1f || buffer[1] != 0x8b {
		return GZ_BAD_HEADER
	}
	// Gzip compression method (8 = deflate)
	if buffer[2] != 8 {
		return GZ_BAD_HEADER
	}
	flags := buffer[3]
	// RFC1952: "must give an error indication if any reserved bit is non-zero"
	if flags & GZ_FRESERVED != 0 {
		return GZ_BAD_HEADER
	}
	has_crc := flags & GZ_FHCRC != 0
	crc: u32
	if has_crc {
		crc = hash.crc32(buffer)
	}

	// Xlen and Extra
	if flags & GZ_FEXTRA != 0 {
		if len(r) < 2 {
			return IO_ERROR_UNEXPECTED_EOF
		}
		xlen_bytes := r[:2]
		r^ = r[2:]
		if has_crc {
			crc = hash.crc32(xlen_bytes, crc)
		}
		xlen, _ := endian.get_u16(xlen_bytes, .Little)
		if len(r) < int(xlen) {
			return IO_ERROR_UNEXPECTED_EOF
		}
		extra := r[:xlen]
		r^ = r[xlen:]
		if has_crc {
			crc = hash.crc32(extra, crc)
		}
	}

	// Filename and Comment
	for flag in ([2]u8{GZ_FNAME, GZ_FCOMMENT}) {
		if flags & flag == 0 {
			continue
		}
		field, field_message := gz_read_to_nul(r)
		if field_message != "" {
			return field_message
		}
		if has_crc {
			crc = hash.crc32(field, crc)
		}
	}

	// Crc
	if has_crc {
		if len(r) < 2 {
			return IO_ERROR_UNEXPECTED_EOF
		}
		stored_crc, _ := endian.get_u16(r[:2], .Little)
		r^ = r[2:]
		if stored_crc != u16(crc) {
			return GZ_CORRUPT
		}
	}
	return ""
}

// Reads `r` up to and including the first nul byte, returning those bytes (the
// field and its nul), or a message on failure.
@(private = "file")
gz_read_to_nul :: proc(r: ^[]u8) -> (field: []u8, message: string) {
	src := r^
	for b, i in src {
		if b == 0 {
			r^ = src[i + 1:]
			return src[:i + 1], ""
		}
		if i == GZ_MAX_HEADER_BUF {
			return nil, GZ_FIELD_TOO_LONG
		}
	}
	return nil, IO_ERROR_UNEXPECTED_EOF
}
