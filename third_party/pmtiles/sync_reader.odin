// Package pmtiles reads and writes PMTiles archives, single files that hold a
// pyramid of tiles. It follows the pmtiles crate 0.28.1 (MIT OR Apache-2.0).
//
// `Pm_Tiles_Reader` finds and reads the tiles of a local file, without a
// directory cache. `Pm_Tiles_Writer` sets up a `Pm_Tiles_Stream_Writer`, which
// takes the tiles one by one. `Header` and `Directory` are the parts of the
// format, for callers that read archives in their own way.
package mln_third_party_pmtiles

import "base:runtime"

import "core:strings"
import "core:sys/posix"

// A reader for `PMTiles` archives in local files.
//
// Its procs that find and read tiles are in async_reader.odin.
//
// ```
// get_tile :: proc(z: u8, x, y: u32) -> (tile: Maybe([]u8), err: Pmt_Error) {
// 	reader := pm_tiles_reader_make_with_path("example.pmtiles") or_return
// 	defer pm_tiles_reader_destroy(&reader)
// 	coord := tile_coord_make(z, x, y) or_return
// 	return pm_tiles_reader_get_tile(&reader, tile_id_from_tile_coord(coord))
// }
// ```
//
// Crosses threads: its reads are positioned, so concurrent reads need no
// locking.
Pm_Tiles_Reader :: struct {
	// The archive's file, which the reader closes. Owned.
	backend:        Maybe(posix.FD),
	header:         Header,
	root_directory: Directory, // Owned.
	allocator:      runtime.Allocator,
}

// Closes the archive's file and frees the root directory.
pm_tiles_reader_destroy :: proc(reader: ^Pm_Tiles_Reader) {
	if file, ok := reader.backend.?; ok {
		posix.close(file)
	}
	directory_destroy(&reader.root_directory)
	reader^ = {}
}

// Reads up to `length` bytes starting at
// `offset`, with positioned reads, so that concurrent reads need no locking.
//
// A read from past the end of the file is empty rather than an error, because the file's length
// is not known without another system call.
//
// Returns memory from `allocator`.
@(private)
file_read :: proc(
	file: posix.FD,
	offset: u64,
	length: int,
	allocator := context.allocator,
) -> (
	bytes_: []u8,
	err: Pmt_Error,
) {
	buf := make([dynamic]u8, length, allocator)
	defer if err != nil {
		delete(buf)
	}
	resize(&buf, read_full_at(file, buf[:], offset) or_return)
	shrink(&buf)
	return buf[:], nil
}

// Creates a new reader from a file path.
//
// Fails if the file cannot be opened, or its header or root directory cannot be
// read or is malformed.
//
// Returns a reader whose memory comes from `allocator`; free it with
// `pm_tiles_reader_destroy`.
pm_tiles_reader_make_with_path :: proc(
	path: string,
	allocator := context.allocator,
) -> (
	reader: Pm_Tiles_Reader,
	err: Pmt_Error,
) {
	file := file_open(path) or_return
	return pm_tiles_reader_try_from_source(file, allocator)
}

// Opens the file for reading only (`O_RDONLY` is no flag), and again when a
// signal interrupts it. Unix cannot prevent writes to the file: its file locks
// are advisory, and tools that overwrite files, such as `cp`, do not take them.
@(private = "file")
file_open :: proc(path: string) -> (file: posix.FD, err: Pmt_Error) {
	if strings.contains_rune(path, 0) {
		return -1, Pmt_Error_Reading{message = "file name contained an unexpected NUL byte"}
	}
	cpath := strings.clone_to_cstring(path)
	defer delete(cpath)
	for {
		fd := posix.open(cpath, {.CLOEXEC})
		if fd >= 0 {
			return fd, nil
		}
		errno := posix.errno()
		if errno != .EINTR {
			return -1, Pmt_Error_Reading{errno = errno}
		}
	}
}
