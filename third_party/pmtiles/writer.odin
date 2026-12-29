package mln_third_party_pmtiles

import "base:runtime"

import "core:bytes"
import "core:hash/xxhash"
import "core:io"
import "core:slice"
import "core:strings"
import "mln:support"

// Maximum size of the root directory in bytes.
@(private = "file")
MAX_ROOT_DIR_BYTES :: u64(MAX_INITIAL_BYTES - HEADER_SIZE)

// Builder for creating a new writer.
//
// Its writer finds identical tiles by hashing their content, see
// writer_dedup.odin.
//
// ```
// write :: proc(out: io.Stream, coord: Tile_Coord, tile: []u8) -> Pmt_Error {
// 	builder := pm_tiles_writer_make(.Mvt)
// 	builder = pm_tiles_writer_max_zoom(builder, 14)
// 	writer := pm_tiles_stream_writer_make(builder, out) or_return
// 	if err := pm_tiles_stream_writer_add_tile(&writer, coord, tile); err != nil {
// 		pm_tiles_stream_writer_destroy(&writer)
// 		return err
// 	}
// 	return pm_tiles_stream_writer_finalize(writer)
// }
// ```
Pm_Tiles_Writer :: struct {
	header:              Header,
	metadata:            string, // Owned.
	tile_compressor:     Compressor,
	internal_compressor: Compressor,
	allocator:           runtime.Allocator,
}

@(private)
Tile_Content_Location :: struct {
	offset: u64,
	length: u32,
}

// `PMTiles` streaming writer.
//
// Its `pm_tiles_stream_writer_add_tile` takes the tile and finds identical
// ones by hashing their content.
//
// Crosses threads.
Pm_Tiles_Stream_Writer :: struct {
	state:               Writer_State,
	tile_compressor:     Compressor,
	internal_compressor: Compressor,
	// Metadata known only after the tiles, written at the end instead of the
	// builder's. Nothing sets it yet.
	late_metadata:       Maybe(string), // Owned.
	allocator:           runtime.Allocator,
}

// Separated from `Pm_Tiles_Stream_Writer` so that internal procs can take
// this state while `pm_tiles_stream_writer_finalize` reads the compressors.
@(private)
Writer_State :: struct {
	out:                      Counting_Writer,
	header:                   Header,
	entries:                  [dynamic]Dir_Entry, // Owned.

	// The number of addressable tiles in this archive.
	n_addressed_tiles:        u64,

	// Locations of the tile contents that may repeat. Tiles added without a key are not remembered.
	// Owned.
	tile_content_map:         map[Content_Hash_Key]Tile_Content_Location,

	// The number of distinct tile contents written.
	n_tile_contents:          u64,
	prev_content:             Maybe(Content_Hash_Key),
	prev_written_tile_offset: u64,
	allocator:                runtime.Allocator,
}

// Frees the state's memory. Destroying `out` writes what it still buffers,
// ignoring errors.
@(private)
writer_state_destroy :: proc(state: ^Writer_State) {
	counting_writer_destroy(&state.out)
	delete(state.entries)
	delete(state.tile_content_map)
	state^ = {}
}

// Counts the bytes written. Seeking does not change the count.
@(private)
Counting_Writer :: struct {
	// Owned: `counting_writer_destroy` runs its `.Destroy` mode.
	inner:   io.Stream,
	written: u64,
}

// Destroys the inner stream through its `.Destroy` mode, without flushing or
// closing it first, as `io.destroy` would.
@(private)
counting_writer_destroy :: proc(w: ^Counting_Writer) {
	if w.inner.procedure != nil {
		_, _ = w.inner.procedure(w.inner.data, .Destroy, nil, 0, nil)
	}
	w^ = {}
}

@(private)
counting_writer_write :: proc(w: ^Counting_Writer, buf: []u8) -> (n: int, err: io.Error) {
	n = io.write(w.inner, buf) or_return
	w.written += u64(n)
	return n, nil
}

// The writer as an `io.Stream` that writes, flushes and seeks. Borrows `w`.
@(private)
counting_writer_to_stream :: proc(w: ^Counting_Writer) -> io.Stream {
	return {procedure = counting_writer_stream_proc, data = w}
}

@(private = "file")
counting_writer_stream_proc :: proc(
	stream_data: rawptr,
	mode: io.Stream_Mode,
	p: []byte,
	offset: i64,
	whence: io.Seek_From,
) -> (
	n: i64,
	err: io.Error,
) {
	w := (^Counting_Writer)(stream_data)
	#partial switch mode {
	case .Write:
		written, write_err := counting_writer_write(w, p)
		return i64(written), write_err
	case .Flush:
		return 0, io.flush(w.inner)
	case .Seek:
		return io.seek(w.inner, offset, whence)
	case .Query:
		return io.query_utility({.Write, .Flush, .Seek, .Query})
	}
	return 0, .Unsupported
}

// A writer that takes every byte and keeps none.
@(private)
IO_SINK :: io.Stream {
	procedure = sink_stream_proc,
}

@(private = "file")
sink_stream_proc :: proc(
	stream_data: rawptr,
	mode: io.Stream_Mode,
	p: []byte,
	offset: i64,
	whence: io.Seek_From,
) -> (
	n: i64,
	err: io.Error,
) {
	#partial switch mode {
	case .Write:
		return i64(len(p)), nil
	case .Flush:
		return 0, nil
	case .Query:
		return io.query_utility({.Write, .Flush, .Query})
	}
	return 0, .Unsupported
}

@(private = "file")
BUF_WRITER_CAPACITY :: 8 * 1024

// Buffers small writes to `inner`, writing them out when the buffer fills,
// before a seek, on a flush and when destroyed.
@(private)
Buf_Writer :: struct {
	inner:     io.Stream, // Borrowed: valid until the writer is destroyed.
	buf:       [dynamic]u8, // Owned.
	allocator: runtime.Allocator,
}

// A `Buf_Writer` as a stream: it writes, flushes and seeks, and its `.Destroy`
// mode writes out the buffer, ignoring errors, and frees it. The memory comes
// from `allocator`.
@(private)
buf_writer_make :: proc(inner: io.Stream, allocator := context.allocator) -> io.Stream {
	b := new(Buf_Writer, allocator)
	b.inner = inner
	b.buf = make([dynamic]u8, 0, BUF_WRITER_CAPACITY, allocator)
	b.allocator = allocator
	return {procedure = buf_writer_stream_proc, data = b}
}

@(private = "file")
buf_writer_stream_proc :: proc(
	stream_data: rawptr,
	mode: io.Stream_Mode,
	p: []byte,
	offset: i64,
	whence: io.Seek_From,
) -> (
	n: i64,
	err: io.Error,
) {
	b := (^Buf_Writer)(stream_data)
	#partial switch mode {
	case .Write:
		written, write_err := buf_writer_write(b, p)
		return i64(written), write_err
	case .Flush:
		return 0, buf_writer_flush(b)
	case .Seek:
		return buf_writer_seek(b, offset, whence)
	case .Destroy:
		_ = buf_writer_flush_buf(b)
		allocator := b.allocator
		delete(b.buf)
		free(b, allocator)
		return 0, nil
	case .Query:
		return io.query_utility({.Write, .Flush, .Seek, .Destroy, .Query})
	}
	return 0, .Unsupported
}

// Buffers `data` when it fits, else writes out the buffer, and writes data as
// large as the buffer directly.
@(private = "file")
buf_writer_write :: proc(b: ^Buf_Writer, data: []u8) -> (n: int, err: io.Error) {
	spare_capacity := BUF_WRITER_CAPACITY - len(b.buf)
	if len(data) < spare_capacity {
		append(&b.buf, ..data)
		return len(data), nil
	}
	if len(data) > spare_capacity {
		buf_writer_flush_buf(b) or_return
	}
	if len(data) >= BUF_WRITER_CAPACITY {
		return io.write(b.inner, data)
	}
	append(&b.buf, ..data)
	return len(data), nil
}

// Writes out the buffer, dropping what was written even when a write fails. A
// write that takes nothing is `.Short_Write`.
@(private = "file")
buf_writer_flush_buf :: proc(b: ^Buf_Writer) -> (err: io.Error) {
	written := 0
	defer remove_range(&b.buf, 0, written)
	for written < len(b.buf) {
		n, write_err := io.write(b.inner, b.buf[written:])
		written += n
		if write_err != nil {
			return write_err
		}
		if n == 0 {
			return .Short_Write
		}
	}
	return nil
}

// Writes out the buffer, then flushes the inner stream. A stream that cannot
// flush has nothing to flush.
@(private = "file")
buf_writer_flush :: proc(b: ^Buf_Writer) -> io.Error {
	buf_writer_flush_buf(b) or_return
	if err := io.flush(b.inner); err != .Unsupported {
		return err
	}
	return nil
}

// Writes out the buffer, then seeks the inner stream.
@(private = "file")
buf_writer_seek :: proc(b: ^Buf_Writer, offset: i64, whence: io.Seek_From) -> (position: i64, err: io.Error) {
	buf_writer_flush_buf(b) or_return
	return io.seek(b.inner, offset, whence)
}

// Writes the bytes to `writer`.
// impl(WriteTo, write_to)
@(private)
slice_u8_write_to :: proc(self: []u8, writer: io.Writer) -> (err: io.Error) {
	return write_all(writer, self)
}

// Writes `self`, which a member of `write_to` takes, through `compressor` to
// `writer`.
@(private)
write_to_write_compressed_to :: proc(self: $T, writer: io.Writer, compressor: ^Compressor) -> Pmt_Error {
	self := self
	return compressor_compress(compressor, proc(encoder: io.Writer, env: ^T) -> io.Error {
			return write_to(env^, encoder)
		}, writer, &self)
}

// As `write_to_write_compressed_to`, returning the number of bytes written.
@(private)
write_to_write_compressed_to_counted :: proc(
	self: $T,
	writer: ^Counting_Writer,
	compressor: ^Compressor,
) -> (
	length: u64,
	err: Pmt_Error,
) {
	pos := writer.written
	write_to_write_compressed_to(self, counting_writer_to_stream(writer), compressor) or_return
	return writer.written - pos, nil
}

// The number of bytes `write_to_write_compressed_to` writes.
@(private)
write_to_compressed_size :: proc(self: $T, compressor: ^Compressor) -> (size: u64, err: Pmt_Error) {
	devnull := Counting_Writer {
		inner = IO_SINK,
	}
	defer counting_writer_destroy(&devnull)
	write_to_write_compressed_to(self, counting_writer_to_stream(&devnull), compressor) or_return
	return devnull.written, nil
}

// Create a new `PMTiles` writer with default values.
//
// Identical tiles are found by hashing their content.
//
// Returns memory from `allocator`; free with `pm_tiles_writer_destroy`, unless
// `pm_tiles_stream_writer_make` takes it.
@(require_results)
pm_tiles_writer_make :: proc(tile_type: Tile_Type, allocator := context.allocator) -> Pm_Tiles_Writer {
	tile_compression: Compression = .Gzip if tile_type == .Mvt else .None
	return {
		header = header_make(tile_compression, tile_type),
		metadata = strings.clone("{}", allocator),
		tile_compressor = compressor_from_compression(tile_compression),
		internal_compressor = GZIP_COMPRESSOR_DEFAULT,
		allocator = allocator,
	}
}

// Frees the builder's metadata.
pm_tiles_writer_destroy :: proc(writer: ^Pm_Tiles_Writer) {
	delete(writer.metadata, writer.allocator)
	writer^ = {}
}

// Set the compression for metadata and directories using a default compressor.
//
// Takes ownership of `writer`, and returns it.
@(require_results)
pm_tiles_writer_internal_compression :: proc(writer: Pm_Tiles_Writer, compression: Compression) -> Pm_Tiles_Writer {
	writer := writer
	writer.header.internal_compression = compression
	writer.internal_compressor = compressor_from_compression(compression)
	return writer
}

// Set the compression for tile data using a default compressor.
//
// Takes ownership of `writer`, and returns it.
@(require_results)
pm_tiles_writer_tile_compression :: proc(writer: Pm_Tiles_Writer, compression: Compression) -> Pm_Tiles_Writer {
	writer := writer
	writer.header.tile_compression = compression
	writer.tile_compressor = compressor_from_compression(compression)
	return writer
}

// Set the minimum zoom level of the tiles
//
// Takes ownership of `writer`, and returns it.
@(require_results)
pm_tiles_writer_min_zoom :: proc(writer: Pm_Tiles_Writer, level: u8) -> Pm_Tiles_Writer {
	writer := writer
	writer.header.min_zoom = level
	return writer
}

// Set the maximum zoom level of the tiles
//
// Takes ownership of `writer`, and returns it.
@(require_results)
pm_tiles_writer_max_zoom :: proc(writer: Pm_Tiles_Writer, level: u8) -> Pm_Tiles_Writer {
	writer := writer
	writer.header.max_zoom = level
	return writer
}

// Set the bounds of the tiles
//
// Takes ownership of `writer`, and returns it.
@(require_results)
pm_tiles_writer_bounds :: proc(writer: Pm_Tiles_Writer, min_lon, min_lat, max_lon, max_lat: f64) -> Pm_Tiles_Writer {
	writer := writer
	writer.header.min_longitude = min_lon
	writer.header.min_latitude = min_lat
	writer.header.max_longitude = max_lon
	writer.header.max_latitude = max_lat
	return writer
}

// Set the center zoom level.
//
// Takes ownership of `writer`, and returns it.
@(require_results)
pm_tiles_writer_center_zoom :: proc(writer: Pm_Tiles_Writer, level: u8) -> Pm_Tiles_Writer {
	writer := writer
	writer.header.center_zoom = level
	return writer
}

// Set the center position.
//
// Takes ownership of `writer`, and returns it.
@(require_results)
pm_tiles_writer_center :: proc(writer: Pm_Tiles_Writer, lon, lat: f64) -> Pm_Tiles_Writer {
	writer := writer
	writer.header.center_longitude = lon
	writer.header.center_latitude = lat
	return writer
}

// Set the metadata, which must contain a valid JSON object.
//
// If the tile type has a value of MVT Vector Tile, the object must contain a key of `vector_layers` as described in the `TileJSON` 3.0 specification.
//
// Takes ownership of `writer`, and returns it; `metadata` is copied.
@(require_results)
pm_tiles_writer_metadata :: proc(writer: Pm_Tiles_Writer, metadata: string) -> Pm_Tiles_Writer {
	writer := writer
	copied := strings.clone(metadata, writer.allocator)
	delete(writer.metadata, writer.allocator)
	writer.metadata = copied
	return writer
}

// Create a new `PMTiles` writer that writes to `writer`, which must write and
// seek (a file's `io.Stream`, say).
//
// Takes ownership of `builder`. `writer` is borrowed: valid until the stream
// writer is finalized or destroyed; the caller closes it afterwards. The stream
// writer's memory comes from the builder's allocator; free it with
// `pm_tiles_stream_writer_finalize` or `pm_tiles_stream_writer_destroy`.
//
// Fails if writing to the output stream does.
pm_tiles_stream_writer_make :: proc(
	builder: Pm_Tiles_Writer,
	writer: io.Stream,
) -> (
	stream_writer: Pm_Tiles_Stream_Writer,
	err: Pmt_Error,
) {
	builder := builder
	defer pm_tiles_writer_destroy(&builder)
	out := Counting_Writer {
		inner = buf_writer_make(writer, builder.allocator),
	}
	defer if err != nil {
		counting_writer_destroy(&out)
	}

	// We use the following layout:
	// +--------+----------------+----------+-----------+------------------+
	// |        |                |          |           |                  |
	// | Header | Root Directory | Metadata | Tile Data | Leaf Directories |
	// |        |                |          |           |                  |
	// +--------+----------------+----------+-----------+------------------+
	// This allows writing without temporary files. But it requires Seek support.

	// Reserve space for the header and root directory
	reserved: [MAX_INITIAL_BYTES]u8
	pmt_error_from_io_error(write_all(counting_writer_to_stream(&out), reserved[:])) or_return

	metadata_length := write_to_write_compressed_to_counted(
		transmute([]u8)builder.metadata,
		&out,
		&builder.internal_compressor,
	) or_return

	state := Writer_State {
		out              = out,
		header           = builder.header,
		entries          = make([dynamic]Dir_Entry, builder.allocator),
		tile_content_map = make(map[Content_Hash_Key]Tile_Content_Location, builder.allocator),
		allocator        = builder.allocator,
	}
	state.header.metadata_length = metadata_length
	state.header.data_offset = u64(MAX_INITIAL_BYTES) + metadata_length

	return {
			state = state,
			tile_compressor = builder.tile_compressor,
			internal_compressor = builder.internal_compressor,
			allocator = builder.allocator,
		},
		nil
}

// Frees the writer's memory without finishing the archive. What the writer
// still buffers is written out, ignoring errors.
pm_tiles_stream_writer_destroy :: proc(writer: ^Pm_Tiles_Stream_Writer) {
	writer_state_destroy(&writer.state)
	if metadata, ok := writer.late_metadata.?; ok {
		delete(metadata, writer.allocator)
	}
	writer^ = {}
}

// Add a tile to the writer.
//
// Tiles are deduplicated by a 128-bit hash of `data` and written to output.
// Empty tiles are skipped, because the spec does not allow zero-length tile
// entries. The tiles' ids (`tile_id_from_tile_coord`) should be increasing for
// best read performance.
//
// Fails if writing to the output stream does.
pm_tiles_stream_writer_add_tile :: proc(writer: ^Pm_Tiles_Stream_Writer, coord: Tile_Coord, data: []u8) -> Pmt_Error {
	key := xxhash.XXH3_128_default(data)
	return writer_state_add_tile(&writer.state, tile_id_from_tile_coord(coord), data, key, &writer.tile_compressor)
}

// Add a tile, deduplicated by `key` if given. Empty tiles are skipped.
// The `tile_id` should be increasing for best read performance.
@(private)
writer_state_add_tile :: proc(
	state: ^Writer_State,
	tile_id: Tile_Id,
	data: []u8,
	key: Maybe(Content_Hash_Key),
	compressor: ^Compressor,
) -> Pmt_Error {
	if len(data) == 0 {
		// Ignore empty tiles, since the spec does not allow storing them
		return nil
	}

	tile_id := u64(tile_id)
	state.n_addressed_tiles += 1
	key_value, has_key := key.?

	// If the tile is identical to the previous one and the tile_id is consecutive, increase run_length
	if len(state.entries) > 0 {
		last_entry := &state.entries[len(state.entries) - 1]
		next_id := last_entry.tile_id + u64(last_entry.run_length)
		if has_key && state.prev_content == key && tile_id == next_id {
			last_entry.run_length += 1
			return nil
		}

		// If the tile_id is not in order, mark as unclustered
		if tile_id < next_id {
			state.header.clustered = false
		}
	}

	// Either reuse the location of identical content, or write the tile data to the archive
	loc: Tile_Content_Location
	stored: bool
	if has_key {
		loc, stored = state.tile_content_map[key_value]
	}
	if !stored {
		offset := state.prev_written_tile_offset
		length := write_to_write_compressed_to_counted(data, &state.out, compressor) or_return
		state.prev_written_tile_offset += length
		state.n_tile_contents += 1
		loc = {
			offset = offset,
			length = into_u32(length) or_return,
		}
		if has_key {
			state.tile_content_map[key_value] = loc
		}
	}

	state.prev_content = key

	append(
		&state.entries,
		Dir_Entry {
			tile_id    = tile_id,
			run_length = 1, // Will be increased by following identical tiles
			offset     = loc.offset,
			length     = loc.length,
		},
	)

	return nil
}

// Build root and leaf directories from the state's entries, which are consumed.
// The leaf directories are written to the output, and where they are to the
// header. The root directory is returned.
//
// Returns memory from the state's allocator; free with `directory_destroy`.
@(private)
writer_state_build_directories :: proc(
	state: ^Writer_State,
	compressor: ^Compressor,
) -> (
	root: Directory,
	err: Pmt_Error,
) {
	if !state.header.clustered {
		// Spec does only say that leaf directories *should* be in ascending order,
		// but sorted directories are better for readers anyway.
		slice.sort_by_key(state.entries[:], proc(entry: Dir_Entry) -> u64 {return entry.tile_id})
	}
	root_dir, leaf_dirs := writer_state_optimize_directories(state, MAX_ROOT_DIR_BYTES, compressor) or_return
	defer {
		support.destroy_list(&leaf_dirs, directory_destroy)
	}
	defer if err != nil {
		directory_destroy(&root_dir)
	}

	// If we have leaf directories, record their starting offset before writing them.
	if len(leaf_dirs) > 0 {
		state.header.leaf_offset = state.out.written
	}

	leaves_bytes: u64
	for &leaf in leaf_dirs {
		leaves_bytes += write_to_write_compressed_to_counted(&leaf, &state.out, compressor) or_return
	}

	state.header.leaf_length = leaves_bytes
	return root_dir, nil
}

// Returns the root directory and the leaf directories, from the state's
// allocator; free each with `directory_destroy`, and `leaves` with `delete`.
@(private)
writer_state_optimize_directories :: proc(
	state: ^Writer_State,
	target_root_len: u64,
	compressor: ^Compressor,
) -> (
	root: Directory,
	leaves: [dynamic]Directory,
	err: Pmt_Error,
) {
	// Same logic as go-pmtiles (https://github.com/protomaps/go-pmtiles/blob/f1c24e6/pmtiles/directory.go#L368-L396)
	// and planetiler (https://github.com/onthegomap/planetiler/blob/6b3e152/planetiler-core/src/main/java/com/onthegomap/planetiler/pmtiles/WriteablePmtiles.java#L96-L118)

	// Case 1: let's see if the root directory fits without leaves
	if len(state.entries) < 16_384 {
		// we don't need state.entries anymore, so we'll put it in the root_dir directly
		root_dir := Directory {
			entries = state.entries,
		}
		state.entries = make([dynamic]Dir_Entry, state.allocator)
		defer if err != nil {
			directory_destroy(&root_dir)
		}
		if (write_to_compressed_size(&root_dir, compressor) or_return) <= target_root_len {
			return root_dir, make([dynamic]Directory, state.allocator), nil
		}
		// it didn't fit - go to the next case; put the entries back
		delete(state.entries)
		state.entries = root_dir.entries
	}

	// TODO: case 2: mixed tile entries/directory entries in root

	// case 3: root directory is leaf pointers only
	// use an iterative method, increasing the size of the leaf directory until the root fits

	leaf_size := max(len(state.entries) / 3500, 4096)
	for {
		root_dir, leaf_dirs := writer_state_build_roots_leaves(state, leaf_size, compressor) or_return
		defer if err != nil {
			directories_destroy(&root_dir, &leaf_dirs)
		}
		if (write_to_compressed_size(&root_dir, compressor) or_return) <= target_root_len {
			return root_dir, leaf_dirs, nil
		}
		directories_destroy(&root_dir, &leaf_dirs)
		leaf_size += leaf_size / 5 // go-pmtiles: leaf_size *= 1.2
	}
}

// Build root directory and leaf directories from entries, given a leaf size.
// The leaf directories are not written to output.
// The root directory is returned.
//
// Returns memory from the state's allocator; free each directory with
// `directory_destroy`, and `leaves` with `delete`.
@(private)
writer_state_build_roots_leaves :: proc(
	state: ^Writer_State,
	leaf_size: int,
	compressor: ^Compressor,
) -> (
	root: Directory,
	leaves: [dynamic]Directory,
	err: Pmt_Error,
) {
	root_dir := directory_with_capacity(len(state.entries) / leaf_size, state.allocator)
	leaf_dirs := make([dynamic]Directory, 0, len(state.entries) / leaf_size, state.allocator)
	defer if err != nil {
		directories_destroy(&root_dir, &leaf_dirs)
	}
	offset: u64
	for start := 0; start < len(state.entries); start += leaf_size {
		chunk := state.entries[start:min(start + leaf_size, len(state.entries))]
		append(&leaf_dirs, Directory{entries = slice.clone_to_dynamic(chunk, state.allocator)})
		compressed_leaf_size := write_to_compressed_size(&leaf_dirs[len(leaf_dirs) - 1], compressor) or_return

		// `chunk` is never empty
		append(
			&root_dir.entries,
			Dir_Entry{tile_id = chunk[0].tile_id, offset = offset, length = into_u32(compressed_leaf_size) or_return},
		)
		offset += compressed_leaf_size
	}

	return root_dir, leaf_dirs, nil
}

// Frees a root directory and its leaf directories.
@(private = "file")
directories_destroy :: proc(root: ^Directory, leaves: ^[dynamic]Directory) {
	directory_destroy(root)
	support.destroy_all(leaves[:], directory_destroy)
	delete(leaves^)
	leaves^ = nil
}

// Finish writing the `PMTiles` file.
//
// Takes ownership of `writer`, which it destroys whether it succeeds or not.
//
// Fails if writing to the output stream does, or an offset doesn't fit its
// field.
pm_tiles_stream_writer_finalize :: proc(writer: Pm_Tiles_Stream_Writer) -> (err: Pmt_Error) {
	writer := writer
	defer pm_tiles_stream_writer_destroy(&writer)
	state := &writer.state

	// Building the directories consumes the entries
	state.header.n_tile_entries = u64(len(state.entries))

	// We're done writing data, so we can set the data_length here.
	state.header.data_length = state.out.written - u64(MAX_INITIAL_BYTES) - state.header.metadata_length

	// Write leaf directories and get a root directory
	root_dir := writer_state_build_directories(state, &writer.internal_compressor) or_return
	defer directory_destroy(&root_dir)

	if metadata, ok := writer.late_metadata.?; ok {
		state.header.metadata_offset = state.out.written
		state.header.metadata_length = write_to_write_compressed_to_counted(
			transmute([]u8)metadata,
			&state.out,
			&writer.internal_compressor,
		) or_return
	}

	state.header.n_addressed_tiles = state.n_addressed_tiles
	state.header.n_tile_contents = state.n_tile_contents

	// Determine compressed root directory length
	root_dir_buf: bytes.Buffer
	bytes.buffer_init_allocator(&root_dir_buf, 0, 0, writer.allocator)
	defer bytes.buffer_destroy(&root_dir_buf)
	write_to_write_compressed_to(
		&root_dir,
		bytes.buffer_to_stream(&root_dir_buf),
		&writer.internal_compressor,
	) or_return
	state.header.root_length = u64(bytes.buffer_length(&root_dir_buf))

	// Write header and root directory
	out := counting_writer_to_stream(&state.out)
	_, seek_err := io.seek(out, 0, .Start)
	pmt_error_from_io_error(seek_err) or_return
	pmt_error_from_io_error(header_write_to(&state.header, out)) or_return
	pmt_error_from_io_error(write_all(out, bytes.buffer_to_bytes(&root_dir_buf))) or_return
	return pmt_error_from_io_error(io.flush(out))
}

@(private)
into_u32 :: proc(v: u64) -> (value: u32, err: Pmt_Error) {
	if v > u64(max(u32)) {
		return 0, Pmt_Error_Index_Entry_Overflow{}
	}
	return u32(v), nil
}

// `err` as a `Pmt_Error` with a message; nil stays nil.
@(private)
pmt_error_from_io_error :: proc(err: io.Error) -> Pmt_Error {
	message: string
	#partial switch err {
	case .None:
		return nil
	case .EOF, .Unexpected_EOF:
		message = IO_ERROR_UNEXPECTED_EOF
	case .Short_Write:
		message = "failed to write whole buffer"
	case .Invalid_Whence, .Invalid_Offset:
		message = "invalid seek to a negative or overflowing position"
	case .Permission_Denied:
		message = "permission denied"
	case .Unsupported:
		message = "unsupported"
	case:
		message = "other error"
	}
	return Pmt_Error_Reading{message = message}
}
