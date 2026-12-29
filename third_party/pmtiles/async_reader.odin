package mln_third_party_pmtiles

// How a `Pm_Tiles_Reader` finds and reads tiles.

import "base:intrinsics"

import "core:slice"
import "core:sys/posix"

// The deepest leaf directory a tile lookup reads, counting one listed in the root directory as 0.
@(private = "file")
MAX_LEAF_DEPTH :: u8(5)

// macOS cannot read more bytes than this in one `pread`.
@(private = "file")
READ_LIMIT :: int(max(i32))

// Reads from `file` at `offset` until `buf` is full or the file ends, returning the number of
// bytes read. Positioned reads leave the file's cursor alone, so threads can share the file.
// The only error is `Pmt_Error_Reading`.
@(private)
read_full_at :: proc(file: posix.FD, buf: []u8, offset: u64) -> (filled: int, err: Pmt_Error) {
	for filled < len(buf) {
		rest := buf[filled:]
		at := offset + u64(filled)
		// An offset past `i64` wraps to a negative one, which is `EINVAL`.
		result := posix.pread(file, raw_data(rest), uint(min(len(rest), READ_LIMIT)), posix.off_t(at))
		if result < 0 {
			errno := posix.errno()
			if errno == .EINTR {
				continue
			}
			return filled, Pmt_Error_Reading{errno = errno}
		}
		if result == 0 {
			// The end of the file
			break
		}
		filled += int(result)
	}
	return filled, nil
}

// Creates a new reader of the open file `backend`, whose header and root
// directory it reads and checks.
//
// Takes ownership of `backend`, which the reader closes, or this proc on an
// error.
//
// Returns a reader whose memory comes from `allocator`; free it with
// `pm_tiles_reader_destroy`.
pm_tiles_reader_try_from_source :: proc(
	backend: posix.FD,
	allocator := context.allocator,
) -> (
	reader: Pm_Tiles_Reader,
	err: Pmt_Error,
) {
	defer if err != nil {
		posix.close(backend)
	}
	// Read the first 127 and up to 16,384 bytes to ensure we can initialize the header and root directory.
	initial_bytes := file_read(backend, 0, MAX_INITIAL_BYTES, allocator) or_return
	defer delete(initial_bytes, allocator)
	// `read_exact` returns the same error for any other length
	if len(initial_bytes) > MAX_INITIAL_BYTES {
		return {}, Pmt_Error_Unexpected_Number_Of_Bytes_Returned{MAX_INITIAL_BYTES, len(initial_bytes)}
	}

	// Fewer bytes than a header are still parsed, to report the version they are for
	header_len := min(len(initial_bytes), HEADER_SIZE)
	header := header_try_from_bytes(initial_bytes[:header_len]) or_return
	rest := initial_bytes[header_len:]
	if !sections_fit_in_u64(&header) {
		return {}, Pmt_Error_Invalid_Header{}
	}

	start, end, ok := root_directory_range(&header, len(rest))
	if !ok {
		return {}, Pmt_Error_Invalid_Header{}
	}
	directory_bytes := slice.clone(rest[start:end], allocator)

	// The root directory is at most 16 KiB, and is decoded only once
	root_directory := read_compressed_directory(header.internal_compression, directory_bytes, allocator) or_return

	return {backend = backend, header = header, root_directory = root_directory, allocator = allocator}, nil
}

// Fetches the data of a tile, as it is stored; a `Tile_Coord` converts with
// `tile_id_from_tile_coord`. nil when the archive has no such tile.
//
// Fails if the directories or the tile data cannot be read, or are malformed.
//
// Returns memory from `allocator`.
pm_tiles_reader_get_tile :: proc(
	reader: ^Pm_Tiles_Reader,
	tile_id: Tile_Id,
	allocator := context.allocator,
) -> (
	tile: Maybe([]u8),
	err: Pmt_Error,
) {
	found := pm_tiles_reader_find_tile_entry(reader, tile_id) or_return
	entry, ok := found.?
	if !ok {
		return nil, nil
	}

	offset := entry_offset(reader.header.data_offset, reader.header.data_length, entry) or_return
	data := read_exact(reader.backend.? or_else -1, offset, int(entry.length), allocator) or_return
	return data, nil
}

// Fetches tile bytes from the archive, decompressing them if the tile is
// compressed. nil when the archive has no such tile.
//
// Returns memory from `allocator`.
pm_tiles_reader_get_tile_decompressed :: proc(
	reader: ^Pm_Tiles_Reader,
	tile_id: Tile_Id,
	allocator := context.allocator,
) -> (
	tile: Maybe([]u8),
	err: Pmt_Error,
) {
	found := pm_tiles_reader_get_tile(reader, tile_id, allocator) or_return
	data, ok := found.?
	if !ok {
		return nil, nil
	}
	decompressed := compression_decompress(reader.header.tile_compression, data, allocator) or_return
	return decompressed, nil
}

// Recursively locates a tile in the archive.
@(private = "file")
pm_tiles_reader_find_tile_entry :: proc(
	reader: ^Pm_Tiles_Reader,
	tile_id: Tile_Id,
) -> (
	found: Maybe(Dir_Entry),
	err: Pmt_Error,
) {
	entry := directory_find_tile_id(&reader.root_directory, tile_id)
	if entry == nil {
		return nil, nil
	}
	if dir_entry_is_leaf(entry) {
		return pm_tiles_reader_find_entry_rec(reader, tile_id, entry^, 0)
	}
	return entry^, nil
}

@(private = "file")
pm_tiles_reader_find_entry_rec :: proc(
	reader: ^Pm_Tiles_Reader,
	tile_id: Tile_Id,
	entry: Dir_Entry,
	depth: u8,
) -> (
	found: Maybe(Dir_Entry),
	err: Pmt_Error,
) {
	if depth > MAX_LEAF_DEPTH {
		return nil, Pmt_Error_Invalid_Entry{}
	}
	offset := entry_offset(reader.header.leaf_offset, reader.header.leaf_length, entry) or_return

	directory := pm_tiles_reader_read_directory(reader, offset, int(entry.length)) or_return
	next: Maybe(Dir_Entry)
	if next_entry := directory_find_tile_id(&directory, tile_id); next_entry != nil {
		next = next_entry^
	}
	directory_destroy(&directory)

	if next_entry, ok := next.?; ok && dir_entry_is_leaf(&next_entry) {
		return pm_tiles_reader_find_entry_rec(reader, tile_id, next_entry, depth + 1)
	}

	return next, nil
}

// Returns memory from the reader's allocator; free with `directory_destroy`.
@(private = "file")
pm_tiles_reader_read_directory :: proc(
	reader: ^Pm_Tiles_Reader,
	offset: u64,
	length: int,
) -> (
	directory: Directory,
	err: Pmt_Error,
) {
	data := read_exact(reader.backend.? or_else -1, offset, length, reader.allocator) or_return
	return read_compressed_directory(reader.header.internal_compression, data, reader.allocator)
}

// Takes ownership of `bytes`, which `allocator` allocated. Returns memory
// from `allocator`; free with `directory_destroy`.
@(private = "file")
read_compressed_directory :: proc(
	compression: Compression,
	bytes_: []u8,
	allocator := context.allocator,
) -> (
	directory: Directory,
	err: Pmt_Error,
) {
	decompressed := compression_decompress(compression, bytes_, allocator) or_return
	defer delete(decompressed, allocator)
	return directory_try_from_bytes(decompressed, allocator)
}

// Returns where the root directory is within the `available` bytes read after
// the header, as `start` and `end`, or false if the header places it anywhere
// else.
@(private = "file")
root_directory_range :: proc(header: ^Header, available: int) -> (start, end: int, ok: bool) {
	if header.root_offset > u64(max(int)) || header.root_length > u64(max(int)) {
		return 0, 0, false
	}
	// The header's offsets count from the start of the archive, which includes the header.
	start = int(header.root_offset) - HEADER_SIZE
	if start < 0 {
		return 0, 0, false
	}
	overflow: bool
	end, overflow = intrinsics.overflow_add(start, int(header.root_length))
	if overflow || end > available {
		return 0, 0, false
	}
	return start, end, true
}

// Returns whether the end of each section fits in `u64`, so that no read within a section
// overflows when computing its end.
@(private = "file")
sections_fit_in_u64 :: proc(header: ^Header) -> bool {
	sections := [3][2]u64 {
		{header.metadata_offset, header.metadata_length},
		{header.leaf_offset, header.leaf_length},
		{header.data_offset, header.data_length},
	}
	for section in sections {
		if _, overflow := intrinsics.overflow_add(section[0], section[1]); overflow {
			return false
		}
	}
	return true
}

// Returns the offset of an entry in the archive, failing if a malformed directory points it
// outside of its section, so that it is never read.
@(private = "file")
entry_offset :: proc(section_offset: u64, section_length: u64, entry: Dir_Entry) -> (offset: u64, err: Pmt_Error) {
	end, end_overflow := intrinsics.overflow_add(entry.offset, u64(entry.length))
	if end_overflow || end > section_length {
		return 0, Pmt_Error_Invalid_Entry{}
	}
	sum, overflow := intrinsics.overflow_add(section_offset, entry.offset)
	if overflow {
		return 0, Pmt_Error_Invalid_Entry{}
	}
	return sum, nil
}

// Reads exactly `length` bytes starting at `offset`. Returns memory from `allocator`.
@(private = "file")
read_exact :: proc(
	file: posix.FD,
	offset: u64,
	length: int,
	allocator := context.allocator,
) -> (
	bytes_: []u8,
	err: Pmt_Error,
) {
	response := file_read(file, offset, length, allocator) or_return

	if len(response) != length {
		received := len(response)
		delete(response, allocator)
		return nil, Pmt_Error_Unexpected_Number_Of_Bytes_Returned{length, received}
	}

	return response, nil
}
