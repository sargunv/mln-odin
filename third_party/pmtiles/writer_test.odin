#+test
#+private file
package mln_third_party_pmtiles

// Tests of the writer, whose archives are read back with `Pm_Tiles_Reader`.

import "core:bytes"
import "core:container/queue"
import "core:encoding/endian"
import "core:os"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"

error_text :: proc(err: Pmt_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	pmt_error_format(&b, err)
	return strings.to_string(b)
}

// Ends the test on an error.
unwrap :: proc(t: ^testing.T, err: Pmt_Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, error_text(err), loc)
	}
}

// A path for a new file whose name ends in `suffix`, in a directory that lives
// until the test ends.
get_temp_file_path :: proc(t: ^testing.T, suffix: string) -> string {
	dir := testkit.temp_dir(t)
	path, _ := os.join_path(
		{dir, strings.concatenate({"archive.", suffix}, context.temp_allocator)},
		context.temp_allocator,
	)
	return path
}

create_file :: proc(t: ^testing.T, path: string, loc := #caller_location) -> ^os.File {
	file, err := os.create(path)
	if err != nil {
		testing.fail_now(t, os.error_string(err), loc)
	}
	return file
}

open_reader :: proc(t: ^testing.T, path: string, loc := #caller_location) -> Pm_Tiles_Reader {
	reader, err := pm_tiles_reader_make_with_path(path)
	unwrap(t, err, loc)
	return reader
}

// The archive's tile entries, leaf directories traversed breadth first and not
// included. Returns memory from the temp allocator.
reader_entries :: proc(reader: ^Pm_Tiles_Reader) -> (entries: []Dir_Entry, err: Pmt_Error) {
	list := make([dynamic]Dir_Entry, context.temp_allocator)
	pending: queue.Queue(Dir_Entry)
	queue.init(&pending, allocator = context.temp_allocator)
	// A valid archive lists each leaf directory once, so a repeat is a cycle
	leaf_offsets := make(map[u64]struct{}, context.temp_allocator)

	for entry in reader.root_directory.entries {
		queue.push_back(&pending, entry)
	}

	for queue.len(pending) > 0 {
		entry := queue.pop_front(&pending)
		if dir_entry_is_leaf(&entry) {
			if entry.offset in leaf_offsets {
				return nil, Pmt_Error_Invalid_Entry{}
			}
			leaf_offsets[entry.offset] = {}
			offset := reader.header.leaf_offset + entry.offset
			data := file_read(
				reader.backend.? or_else platform.FILE_HANDLE_NONE,
				offset,
				int(entry.length),
				context.temp_allocator,
			) or_return
			decompressed := compression_decompress(
				reader.header.internal_compression,
				data,
				context.temp_allocator,
			) or_return
			leaf_dir := directory_try_from_bytes(decompressed, context.temp_allocator) or_return
			// enqueue all entries in the leaf directory
			for leaf_entry in leaf_dir.entries {
				queue.push_back(&pending, leaf_entry)
			}
		} else {
			append(&list, entry)
		}
	}
	return list[:], nil
}

// The archive's metadata, or `Pmt_Error_Invalid_Header` when it has none.
// Returns memory from the temp allocator.
reader_get_metadata :: proc(reader: ^Pm_Tiles_Reader) -> (metadata: string, err: Pmt_Error) {
	if reader.header.metadata_length == 0 {
		return "", Pmt_Error_Invalid_Header{}
	}
	data := file_read(
		reader.backend.? or_else platform.FILE_HANDLE_NONE,
		reader.header.metadata_offset,
		int(reader.header.metadata_length),
		context.temp_allocator,
	) or_return
	decompressed := compression_decompress(reader.header.internal_compression, data, context.temp_allocator) or_return
	return string(decompressed), nil
}

// `id.to_le_bytes()`, in temp memory.
le_bytes :: proc(id: u64) -> []u8 {
	data := make([]u8, 8, context.temp_allocator)
	endian.put_u64(data, .Little, id)
	return data
}

coord_of :: proc(t: ^testing.T, id: u64, loc := #caller_location) -> Tile_Coord {
	tile_id, err := tile_id_make(id)
	unwrap(t, err, loc)
	return tile_coord_from_tile_id(tile_id)
}

@(test)
port__writer__tests__builder_sets_header_fields :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := get_temp_file_path(t, "pmtiles")
	file := create_file(t, path)
	builder := pm_tiles_writer_make(.Mvt)
	builder = pm_tiles_writer_min_zoom(builder, 1)
	builder = pm_tiles_writer_max_zoom(builder, 7)
	builder = pm_tiles_writer_bounds(builder, -10.0, -20.0, 30.0, 40.0)
	builder = pm_tiles_writer_center_zoom(builder, 3)
	builder = pm_tiles_writer_center(builder, 1.0, 2.0)
	writer, err := pm_tiles_stream_writer_make(builder, os.to_stream(file))
	unwrap(t, err)
	coord, coord_err := tile_coord_make(1, 0, 0)
	unwrap(t, coord_err)
	unwrap(t, pm_tiles_stream_writer_add_tile(&writer, coord, transmute([]u8)string("tile")))
	unwrap(t, pm_tiles_stream_writer_finalize(writer))
	os.close(file)

	reader := open_reader(t, path)
	defer pm_tiles_reader_destroy(&reader)
	header := &reader.header
	testing.expect_value(t, [3]u8{header.min_zoom, header.max_zoom, header.center_zoom}, [3]u8{1, 7, 3})
	testing.expect_value(
		t,
		[4]f64{header.min_longitude, header.min_latitude, header.max_longitude, header.max_latitude},
		[4]f64{-10.0, -20.0, 30.0, 40.0},
	)
	testing.expect_value(t, [2]f64{header.center_longitude, header.center_latitude}, [2]f64{1.0, 2.0})
}

// Returns the path of an archive of `num_tiles` tiles, each its id's bytes.
gen_entries :: proc(t: ^testing.T, num_tiles: u64) -> string {
	path := get_temp_file_path(t, "pmtiles")
	file := create_file(t, path)
	defer os.close(file)
	builder := pm_tiles_writer_make(.Png)
	// Gzip is extremely slow in debug mode
	builder = pm_tiles_writer_internal_compression(builder, .None)
	writer, err := pm_tiles_stream_writer_make(builder, os.to_stream(file))
	unwrap(t, err)
	for tile_id in u64(0) ..< num_tiles {
		data := le_bytes(tile_id)
		unwrap(t, pm_tiles_stream_writer_add_tile(&writer, coord_of(t, tile_id), data))
	}
	unwrap(t, pm_tiles_stream_writer_finalize(writer))

	return path
}

verify_entries :: proc(t: ^testing.T, file_path: string, num_tiles: u64) {
	tiles_out := open_reader(t, file_path)
	defer pm_tiles_reader_destroy(&tiles_out)
	header_out := &tiles_out.header
	testing.expect_value(t, header_out.n_addressed_tiles, num_tiles)
	testing.expect_value(t, header_out.n_tile_entries, num_tiles)
	testing.expect_value(t, header_out.n_tile_contents, num_tiles)
	entries, err := reader_entries(&tiles_out)
	unwrap(t, err)
	coords := make([dynamic]Tile_Id, context.temp_allocator)
	for &e in entries {
		for current in u32(0) ..< e.run_length {
			id, id_err := tile_id_make(e.tile_id + u64(current))
			unwrap(t, id_err)
			append(&coords, id)
		}
	}

	testing.expect_value(t, u64(len(coords)), num_tiles)
	if len(coords) == 0 {
		testing.fail_now(t, "no coordinates")
	}
	for tile_id in ([]Tile_Id{coords[0], coords[len(coords) - 1]}) {
		data := le_bytes(u64(tile_id))
		tile, tile_err := pm_tiles_reader_get_tile(&tiles_out, tile_id, context.temp_allocator)
		unwrap(t, tile_err)
		tile_out, has_tile := tile.?
		testing.expect(t, has_tile)
		testing.expect(t, bytes.equal(tile_out, data))
	}
}

@(test)
port__writer__tests__no_leaves :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := gen_entries(t, 100)
	verify_entries(t, path, 100)
}

@(test)
port__writer__tests__with_leaves :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := gen_entries(t, 20000)
	verify_entries(t, path, 20000)
}

@(test)
port__writer__tests__counting_writer_passes_4_gib :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := Counting_Writer {
		inner   = IO_SINK,
		written = u64(max(u32)) - 1,
	}
	testing.expect_value(t, write_all(counting_writer_to_stream(&out), transmute([]u8)string("four")), nil)
	testing.expect_value(t, out.written, u64(max(u32)) + 3)
}

@(test)
port__writer__tests__unclustered :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := get_temp_file_path(t, "pmtiles")
	file := create_file(t, path)
	defer os.close(file)
	writer, err := pm_tiles_stream_writer_make(pm_tiles_writer_make(.Png), os.to_stream(file))
	unwrap(t, err)
	testing.expect_value(t, writer.state.header.tile_compression, Compression.None)

	id, id_err := tile_id_make(2)
	unwrap(t, id_err)
	unwrap(t, pm_tiles_stream_writer_add_tile(&writer, tile_coord_from_tile_id(id), {0, 1, 2, 3}))
	testing.expect(t, writer.state.header.clustered)

	id, id_err = tile_id_make(0)
	unwrap(t, id_err)
	unwrap(t, pm_tiles_stream_writer_add_tile(&writer, tile_coord_from_tile_id(id), {0, 1, 2, 3}))
	testing.expect(t, !writer.state.header.clustered)

	unwrap(t, pm_tiles_stream_writer_finalize(writer))
}

// Tests that internal compression (for directories/metadata) roundtrips correctly
// with all supported codecs.
internal_compression_roundtrip :: proc(t: ^testing.T, compression: Compression) {
	path := get_temp_file_path(t, "pmtiles")
	file := create_file(t, path)
	defer os.close(file)

	test_metadata := `{"name":"test","description":"internal compression test"}`

	builder := pm_tiles_writer_make(.Mvt)
	builder = pm_tiles_writer_internal_compression(builder, compression)
	builder = pm_tiles_writer_metadata(builder, test_metadata)
	writer, err := pm_tiles_stream_writer_make(builder, os.to_stream(file))
	unwrap(t, err)

	// Add enough tiles to exercise directory compression
	for tile_id in u64(0) ..< 100 {
		data := le_bytes(tile_id)
		unwrap(t, pm_tiles_stream_writer_add_tile(&writer, coord_of(t, tile_id), data))
	}
	unwrap(t, pm_tiles_stream_writer_finalize(writer))

	// Read it back and verify internal compression was used
	tiles_out := open_reader(t, path)
	defer pm_tiles_reader_destroy(&tiles_out)

	header := &tiles_out.header
	testing.expect_value(t, header.internal_compression, compression)

	// Verify metadata can be decompressed and read
	metadata_out, metadata_err := reader_get_metadata(&tiles_out)
	unwrap(t, metadata_err)
	testing.expect_value(t, metadata_out, test_metadata)

	// Verify directory entries can be read (exercises directory decompression)
	entries, entries_err := reader_entries(&tiles_out)
	unwrap(t, entries_err)
	testing.expect_value(t, len(entries), 100)

	// Verify tiles can be decompressed
	id_0, id_0_err := tile_id_make(0)
	unwrap(t, id_0_err)
	tile_0, tile_0_err := pm_tiles_reader_get_tile_decompressed(&tiles_out, id_0, context.temp_allocator)
	unwrap(t, tile_0_err)
	tile_0_bytes, has_tile_0 := tile_0.?
	testing.expect(t, has_tile_0)
	testing.expect(t, bytes.equal(tile_0_bytes, le_bytes(0)))

	id_99, id_99_err := tile_id_make(99)
	unwrap(t, id_99_err)
	tile_99, tile_99_err := pm_tiles_reader_get_tile_decompressed(&tiles_out, id_99, context.temp_allocator)
	unwrap(t, tile_99_err)
	tile_99_bytes, has_tile_99 := tile_99.?
	testing.expect(t, has_tile_99)
	testing.expect(t, bytes.equal(tile_99_bytes, le_bytes(99)))
}

@(test)
port__writer__tests__internal_compression_roundtrip__case_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	internal_compression_roundtrip(t, .Gzip)
}

@(test)
port__writer__tests__dedup_nonconsecutive_tiles_no_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Create archive with tiles A, B, C where A == C and B differs.
	path := get_temp_file_path(t, "pmtiles")
	file := create_file(t, path)
	defer os.close(file)
	builder := pm_tiles_writer_make(.Png)
	builder = pm_tiles_writer_internal_compression(builder, .None)
	writer, err := pm_tiles_stream_writer_make(builder, os.to_stream(file))
	unwrap(t, err)

	// A == C, B differs.
	a := transmute([]u8)string("ABC")
	b := transmute([]u8)string("X")
	c := transmute([]u8)string("ABC")

	unwrap(t, pm_tiles_stream_writer_add_tile(&writer, coord_of(t, 0), a))
	unwrap(t, pm_tiles_stream_writer_add_tile(&writer, coord_of(t, 1), b))
	unwrap(t, pm_tiles_stream_writer_add_tile(&writer, coord_of(t, 2), c))
	unwrap(t, pm_tiles_stream_writer_finalize(writer))

	// Open and verify: 3 addressed/entries, 2 unique contents (A and C deduped), no RLE.
	tiles_out := open_reader(t, path)
	defer pm_tiles_reader_destroy(&tiles_out)
	header := &tiles_out.header
	testing.expect_value(t, header.n_addressed_tiles, 3)
	testing.expect_value(t, header.n_tile_entries, 3)
	testing.expect_value(t, header.n_tile_contents, 2)

	entries, entries_err := reader_entries(&tiles_out)
	unwrap(t, entries_err)
	testing.expect_value(t, len(entries), 3)

	find :: proc(t: ^testing.T, entries: []Dir_Entry, tile_id: u64) -> Dir_Entry {
		for e in entries {
			if e.tile_id == tile_id {
				return e
			}
		}
		testing.fail_now(t, "no such entry")
	}
	e0 := find(t, entries, 0)
	e1 := find(t, entries, 1)
	e2 := find(t, entries, 2)

	// No RLE should be used for non-consecutive identical tiles.
	testing.expect_value(t, e0.run_length, 1)
	testing.expect_value(t, e1.run_length, 1)
	testing.expect_value(t, e2.run_length, 1)

	// A and C should refer to the same bytes in the archive.
	testing.expect_value(t, e0.offset, e2.offset)
	testing.expect_value(t, e0.length, e2.length)

	// B should point to different bytes.
	testing.expect(t, e1.offset != e0.offset)
}

// A tile compression this build cannot write is an error when adding a tile.
@(test)
port__writer__tests__rejects_unsupported_tile_compression :: proc(t: ^testing.T) {
	testkit.begin(t)
	out: bytes.Buffer
	bytes.buffer_init_allocator(&out, 0, 0)
	defer bytes.buffer_destroy(&out)
	builder := pm_tiles_writer_tile_compression(pm_tiles_writer_make(.Png), .Unknown)
	writer, err := pm_tiles_stream_writer_make(builder, bytes.buffer_to_stream(&out))
	unwrap(t, err)
	defer pm_tiles_stream_writer_destroy(&writer)

	coord, coord_err := tile_coord_make(0, 0, 0)
	unwrap(t, coord_err)
	result := pm_tiles_stream_writer_add_tile(&writer, coord, transmute([]u8)string("tile"))
	compression, is_unsupported := result.(Pmt_Error_Unsupported_Compression)
	testing.expect(t, is_unsupported && compression == .Unknown)
}

// When the entries do not fit in the root directory, and neither do pointers to leaf
// directories of the starting size, the leaf directories grow until the root fits.
@(test)
port__writer__tests__optimize_directories_grows_leaves_until_root_fits :: proc(t: ^testing.T) {
	testkit.begin(t)
	out: bytes.Buffer
	bytes.buffer_init_allocator(&out, 0, 0)
	defer bytes.buffer_destroy(&out)
	entries := make([dynamic]Dir_Entry, 0, 10_000)
	for tile_id in u64(0) ..< 10_000 {
		append(&entries, Dir_Entry{tile_id = tile_id, offset = tile_id, length = 1, run_length = 1})
	}
	state := Writer_State {
		out = Counting_Writer{inner = buf_writer_make(bytes.buffer_to_stream(&out))},
		header = header_make(.None, .Png),
		entries = entries,
		n_addressed_tiles = 0,
		tile_content_map = make(map[Content_Hash_Key]Tile_Content_Location),
		n_tile_contents = 0,
		prev_content = nil,
		prev_written_tile_offset = 0,
		allocator = context.allocator,
	}
	defer writer_state_destroy(&state)

	// A root of 3 leaf directories of 4096 entries takes about 20 bytes, while a root
	// pointing to a single leaf directory takes 7.
	compressor: Compressor = No_Compression{}
	root, leaves, err := writer_state_optimize_directories(&state, 8, &compressor)
	unwrap(t, err)
	defer {
		directory_destroy(&root)
		support.destroy_list(&leaves, directory_destroy)
	}
	testing.expect_value(t, len(root.entries), 1)
	testing.expect_value(t, len(leaves), 1)
	testing.expect_value(t, len(leaves[0].entries), 10_000)
}

// A writer state over `n` consecutive one-tile entries, writing to `out`.
optimize_state :: proc(out: ^bytes.Buffer, n: u64) -> Writer_State {
	entries := make([dynamic]Dir_Entry, 0, n)
	for tile_id in u64(0) ..< n {
		append(&entries, Dir_Entry{tile_id = tile_id, offset = tile_id, length = 1, run_length = 1})
	}
	return Writer_State {
		out = Counting_Writer{inner = buf_writer_make(bytes.buffer_to_stream(out))},
		header = header_make(.None, .Png),
		entries = entries,
		tile_content_map = make(map[Content_Hash_Key]Tile_Content_Location),
		allocator = context.allocator,
	}
}

// Each try at a root of leaf pointers grows the leaf directories by a fifth
// (`leaf_size += leaf_size / 5`): over 10,000 entries the sizes are 4096
// (3 leaves, a root of about 20 bytes), 4915 (3 leaves, about 20 bytes), then
// 5898 (2 leaves, 14 bytes), which fits a 16-byte root.
@(test)
port__writer__optimize_directories_grows_leaves_by_a_fifth :: proc(t: ^testing.T) {
	testkit.begin(t)
	out: bytes.Buffer
	bytes.buffer_init_allocator(&out, 0, 0)
	defer bytes.buffer_destroy(&out)
	state := optimize_state(&out, 10_000)
	defer writer_state_destroy(&state)

	compressor: Compressor = No_Compression{}
	root, leaves, err := writer_state_optimize_directories(&state, 16, &compressor)
	unwrap(t, err)
	defer {
		directory_destroy(&root)
		support.destroy_list(&leaves, directory_destroy)
	}
	testing.expect_value(t, len(root.entries), 2)
	testing.expect_value(t, len(leaves), 2)
	if len(leaves) == 2 {
		testing.expect_value(t, len(leaves[0].entries), 5898)
		testing.expect_value(t, len(leaves[1].entries), 10_000 - 5898)
	}
}

// Only fewer than 16,384 entries may make the root directory on their own,
// however small it is: 16,384 go to leaf directories of 4096 entries.
@(test)
port__writer__optimize_directories_keeps_root_only_below_16384_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	for n in ([]u64{16_383, 16_384}) {
		out: bytes.Buffer
		bytes.buffer_init_allocator(&out, 0, 0)
		defer bytes.buffer_destroy(&out)
		state := optimize_state(&out, n)
		defer writer_state_destroy(&state)

		compressor: Compressor = No_Compression{}
		root, leaves, err := writer_state_optimize_directories(&state, max(u64), &compressor)
		unwrap(t, err)
		defer {
			directory_destroy(&root)
			support.destroy_list(&leaves, directory_destroy)
		}
		if n == 16_383 {
			testing.expect_value(t, len(root.entries), 16_383)
			testing.expect_value(t, len(leaves), 0)
		} else {
			testing.expect_value(t, len(root.entries), 4)
			testing.expect_value(t, len(leaves), 4)
		}
	}
}
