#+test
#+private file
package mln_third_party_pmtiles

// Differential tests of the writer against the oracle's results in
// testdata/writer (testdata/writer/README.md): the XXH3-128 hashes the writer
// deduplicates by, and archives written from the same tile sets. An archive
// that no deflate stream reaches must equal the oracle's byte for byte; the
// others are read back through this package's reader and compared in what gzip
// leaves alone: the header's settings and counts, the metadata, the tile
// entries (their ids and runs, which share content) and the tiles.

import "core:bytes"
import "core:container/queue"
import "core:encoding/endian"
import "core:fmt"
import "core:hash/xxhash"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import "mln:sys/platform"

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

Mismatches :: struct {
	count: int,
}

// Fails the test when `got` differs from `want`, reporting the first
// `MAX_REPORTED` mismatches.
expect_line :: proc(t: ^testing.T, m: ^Mismatches, what: string, got, want: string, loc := #caller_location) {
	if got == want {
		return
	}
	m.count += 1
	if m.count <= MAX_REPORTED {
		testing.expectf(t, false, "%s:\n  got  %s\n  want %s", what, got, want, loc = loc)
	} else {
		testing.fail(t, loc)
	}
}

read_golden :: proc(t: ^testing.T, name: string, loc := #caller_location) -> (text: string, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/writer/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return "", false
	}
	return string(data), true
}

// The lines of a golden, without the empty one after the last newline.
lines_of :: proc(text: string) -> []string {
	lines := strings.split(text, "\n", context.temp_allocator)
	if len(lines) > 0 && lines[len(lines) - 1] == "" {
		lines = lines[:len(lines) - 1]
	}
	return lines
}

parse_u64 :: proc(t: ^testing.T, field: string) -> u64 {
	v, ok := strconv.parse_u64_of_base(field, 10)
	testing.expectf(t, ok, "bad number %q", field)
	return v
}

error_text :: proc(err: Pmt_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	pmt_error_format(&b, err)
	return strings.to_string(b)
}

// SplitMix64: the generator's random numbers, as the oracle's.
splitmix64 :: proc(state: ^u64) -> u64 {
	state^ += 0x9E37_79B9_7F4A_7C15
	z := state^
	z = (z ~ (z >> 30)) * 0xBF58_476D_1CE4_E5B9
	z = (z ~ (z >> 27)) * 0x94D0_49BB_1331_11EB
	return z ~ (z >> 31)
}

FNV_OFFSET :: u64(0xCBF2_9CE4_8422_2325)

fnv1a64 :: proc(hash_: ^u64, data: []u8) {
	for b in data {
		hash_^ ~= u64(b)
		hash_^ *= 0x0000_0100_0000_01B3
	}
}

// The bytes of a hash input of length `length`, as the oracle's
// `hash_input`. Returns memory from the temp allocator.
hash_input :: proc(length: int) -> []u8 {
	state := u64(length) * 0x100 + 0xABC
	data := make([]u8, length, context.temp_allocator)
	for &b in data {
		b = u8(splitmix64(&state) & 0xff)
	}
	return data
}

@(test)
port__golden_writer__hashes_match_twox_hash :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, ok := read_golden(t, "hashes.tsv")
	if !ok {
		return
	}
	m: Mismatches
	lines := lines_of(text)
	testing.expect(t, len(lines) > 0)
	for line in lines {
		fields := strings.split(line, "\t", context.temp_allocator)
		if len(fields) != 2 {
			testing.expectf(t, false, "bad line %q", line)
			continue
		}
		length := int(parse_u64(t, fields[0]))
		hash := xxhash.XXH3_128_default(hash_input(length))
		expect_line(t, &m, fields[0], fmt.tprintf("%032x", hash), fields[1])
	}
}

// A tile set's parameters, as the oracle's `Set`.
Set :: struct {
	seed:        u64,
	n:           u64,
	order:       u64,
	stride:      u64,
	pool:        u64,
	empty_every: u64,
	filler_max:  u64,
}

Tile :: struct {
	id:   u64,
	data: []u8,
}

// The bytes of content number `c`, in temp memory.
content :: proc(c_: u64, filler_max: u64) -> []u8 {
	data := make([dynamic]u8, 8, context.temp_allocator)
	endian.put_u64(data[:], .Little, c_)
	filler := (c_ * 37) % (filler_max + 1)
	for j in u64(0) ..< filler {
		append(&data, u8((c_ * 131 + j * 7) & 0xff))
	}
	return data[:]
}

// The tiles of `set`, in the order they are added, in temp memory.
tiles_of :: proc(set: Set) -> []Tile {
	state := set.seed
	out := make([dynamic]Tile, 0, int(set.n), context.temp_allocator)
	last_content := set.pool
	prev_id: u64 = 0
	for i in u64(0) ..< set.n {
		r := splitmix64(&state)
		id := i * set.stride if set.order == 0 else (i ~ 1) * set.stride
		if set.order == 2 && i > 0 && r % 97 == 0 {
			id = prev_id
		}
		prev_id = id
		data: []u8
		if set.empty_every > 0 && i % set.empty_every == set.empty_every - 1 {
			data = nil
		} else {
			c: u64
			if i > 0 && (r >> 16) % 4 == 0 {
				c = last_content
			} else if set.pool > 0 && (r >> 24) % 3 != 0 {
				c = (r >> 32) % set.pool
			} else {
				c = set.pool + i
			}
			last_content = c
			data = content(c, set.filler_max)
		}
		append(&out, Tile{id, data})
	}
	return out[:]
}

sequence_hash :: proc(tiles: []Tile) -> u64 {
	hash := FNV_OFFSET
	buf: [8]u8
	for tile in tiles {
		endian.put_u64(buf[:], .Little, tile.id)
		fnv1a64(&hash, buf[:])
		endian.put_u64(buf[:], .Little, u64(len(tile.data)))
		fnv1a64(&hash, buf[:])
		fnv1a64(&hash, tile.data)
	}
	return hash
}

METADATA :: `{"name":"golden","vector_layers":[{"id":"water","fields":{}}]}`

// A writer case of cases.tsv.
Case :: struct {
	name:                 string,
	tile_type:            Tile_Type,
	// `pm_tiles_writer_tile_compression(..)`, if called.
	tile_compression:     Maybe(Compression),
	// `pm_tiles_writer_internal_compression(..)`, if called.
	internal_compression: Maybe(Compression),
	// Whether the zooms, bounds, center and metadata are set.
	builder:              bool,
	set:                  Set,
}

parse_compression :: proc(t: ^testing.T, field: string) -> Maybe(Compression) {
	if field == "-" {
		return nil
	}
	for name, compression in compression_debug_names {
		if name == field {
			return compression
		}
	}
	testing.expectf(t, false, "bad compression %q", field)
	return nil
}

parse_tile_type :: proc(t: ^testing.T, field: string) -> Tile_Type {
	for name, tile_type in tile_type_debug_names {
		if name == field {
			return tile_type
		}
	}
	testing.expectf(t, false, "bad tile type %q", field)
	return .Unknown
}

// Runs `c` as the oracle's `run` does, writing its archive to `path`: `ok`,
// or `err`, the failed step and the error's text.
run_case :: proc(t: ^testing.T, c_: ^Case, tiles: []Tile, path: string) -> string {
	builder := pm_tiles_writer_make(c_.tile_type)
	if compression, ok := c_.tile_compression.?; ok {
		builder = pm_tiles_writer_tile_compression(builder, compression)
	}
	if compression, ok := c_.internal_compression.?; ok {
		builder = pm_tiles_writer_internal_compression(builder, compression)
	}
	if c_.builder {
		builder = pm_tiles_writer_min_zoom(builder, 1)
		builder = pm_tiles_writer_max_zoom(builder, 7)
		builder = pm_tiles_writer_bounds(builder, -10.5, -20.25, 30.125, 40.0625)
		builder = pm_tiles_writer_center_zoom(builder, 3)
		builder = pm_tiles_writer_center(builder, 1.5, 2.25)
		builder = pm_tiles_writer_metadata(builder, METADATA)
	}
	file, file_err := os.create(path)
	if file_err != nil {
		pm_tiles_writer_destroy(&builder)
		testing.fail_now(t, os.error_string(file_err))
	}
	defer os.close(file)
	writer, err := pm_tiles_stream_writer_make(builder, os.to_stream(file))
	if err != nil {
		return fmt.tprintf("err\tcreate\t%s", error_text(err))
	}
	for tile, i in tiles {
		id, id_err := tile_id_make(tile.id)
		if id_err != nil {
			pm_tiles_stream_writer_destroy(&writer)
			testing.fail_now(t, error_text(id_err))
		}
		if add_err := pm_tiles_stream_writer_add_tile(&writer, tile_coord_from_tile_id(id), tile.data);
		   add_err != nil {
			pm_tiles_stream_writer_destroy(&writer)
			return fmt.tprintf("err\tadd_tile %d\t%s", i, error_text(add_err))
		}
	}
	if finalize_err := pm_tiles_stream_writer_finalize(writer); finalize_err != nil {
		return fmt.tprintf("err\tfinalize\t%s", error_text(finalize_err))
	}
	return "ok"
}

// The header's fields that do not depend on how large the compressed
// sections are, as text.
header_settings :: proc(h: ^Header) -> string {
	return fmt.tprintf(
		"version %d root_offset %d addressed %d entries %d contents %d clustered %v internal %s tile %s type %s zooms %d-%d bounds %x %x %x %x center %d %x %x",
		h.version,
		h.root_offset,
		h.n_addressed_tiles,
		h.n_tile_entries,
		h.n_tile_contents,
		h.clustered,
		compression_debug_names[h.internal_compression],
		compression_debug_names[h.tile_compression],
		tile_type_debug_names[h.tile_type],
		h.min_zoom,
		h.max_zoom,
		transmute(u64)h.min_longitude,
		transmute(u64)h.min_latitude,
		transmute(u64)h.max_longitude,
		transmute(u64)h.max_latitude,
		h.center_zoom,
		transmute(u64)h.center_longitude,
		transmute(u64)h.center_latitude,
	)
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

// The decompressed bytes of the metadata, or "-" when there are none.
// Returns memory from the temp allocator.
reader_metadata :: proc(reader: ^Pm_Tiles_Reader) -> (metadata: string, err: Pmt_Error) {
	if reader.header.metadata_length == 0 {
		return "-", nil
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

// The decompressed bytes of an entry's tile. Returns memory from the temp
// allocator.
entry_tile :: proc(reader: ^Pm_Tiles_Reader, entry: Dir_Entry) -> (tile: []u8, err: Pmt_Error) {
	data := file_read(
		reader.backend.? or_else platform.FILE_HANDLE_NONE,
		reader.header.data_offset + entry.offset,
		int(entry.length),
		context.temp_allocator,
	) or_return
	return compression_decompress(reader.header.tile_compression, data, context.temp_allocator)
}

// What an archive holds, as text lines to compare: its header's settings,
// its metadata, and each tile entry's id, run, the first entry sharing its
// content, and the FNV-1a 64 of its decompressed tile.
archive_lines :: proc(t: ^testing.T, path: string) -> (lines: []string, ok: bool) {
	list := make([dynamic]string, context.temp_allocator)
	reader, err := pm_tiles_reader_make_with_path(path)
	if err != nil {
		testing.expectf(t, false, "%s: %s", path, error_text(err))
		return list[:], false
	}
	defer pm_tiles_reader_destroy(&reader)
	header := &reader.header
	append(&list, header_settings(header))
	metadata, metadata_err := reader_metadata(&reader)
	if metadata_err != nil {
		testing.expectf(t, false, "%s: metadata: %s", path, error_text(metadata_err))
		return list[:], false
	}
	append(&list, fmt.tprintf("metadata %s", metadata))
	entries, entries_err := reader_entries(&reader)
	if entries_err != nil {
		testing.expectf(t, false, "%s: entries: %s", path, error_text(entries_err))
		return list[:], false
	}
	first_with_offset := make(map[u64]int, context.temp_allocator)
	for entry, i in entries {
		if entry.offset not_in first_with_offset {
			first_with_offset[entry.offset] = i
		}
		tile, tile_err := entry_tile(&reader, entry)
		if tile_err != nil {
			testing.expectf(t, false, "%s: tile of entry %d: %s", path, i, error_text(tile_err))
			return list[:], false
		}
		hash := FNV_OFFSET
		fnv1a64(&hash, tile)
		append(
			&list,
			fmt.tprintf(
				"entry %d id %d run %d shares %d tile %d:%016x",
				i,
				entry.tile_id,
				entry.run_length,
				first_with_offset[entry.offset],
				len(tile),
				hash,
			),
		)
	}
	return list[:], true
}

run_cases :: proc(t: ^testing.T, part: int, parts: int) {
	text, ok := read_golden(t, "cases.tsv")
	if !ok {
		return
	}
	dir := testkit.temp_dir(t)
	m: Mismatches
	lines := lines_of(text)
	testing.expect(t, len(lines) > 0)
	for line, line_index in lines {
		if line_index % parts != part {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		if len(fields) < 14 {
			testing.expectf(t, false, "bad line %q", line)
			continue
		}
		c := Case {
			name = fields[0],
			tile_type = parse_tile_type(t, fields[1]),
			tile_compression = parse_compression(t, fields[2]),
			internal_compression = parse_compression(t, fields[3]),
			builder = fields[4] == "1",
			set = Set {
				seed = parse_u64(t, fields[5]),
				n = parse_u64(t, fields[6]),
				order = parse_u64(t, fields[7]),
				stride = parse_u64(t, fields[8]),
				pool = parse_u64(t, fields[9]),
				empty_every = parse_u64(t, fields[10]),
				filler_max = parse_u64(t, fields[11]),
			},
		}
		tiles := tiles_of(c.set)
		expect_line(
			t,
			&m,
			fmt.tprintf("%s: tile sequence", c.name),
			fmt.tprintf("%016x", sequence_hash(tiles)),
			fields[12],
		)

		path, _ := os.join_path(
			{dir, strings.concatenate({c.name, ".pmtiles"}, context.temp_allocator)},
			context.temp_allocator,
		)
		result := run_case(t, &c, tiles, path)
		want := strings.join(fields[13:], "\t", context.temp_allocator)
		expect_line(t, &m, fmt.tprintf("%s: result", c.name), result, want)
		if result != "ok" || want != "ok" {
			continue
		}

		golden_path := testkit.package_file(
			strings.concatenate({"testdata/writer/archives/", c.name, ".pmtiles"}, context.temp_allocator),
		)
		want_lines, want_ok := archive_lines(t, golden_path)
		got_lines, got_ok := archive_lines(t, path)
		if !want_ok || !got_ok {
			continue
		}
		expect_line(
			t,
			&m,
			fmt.tprintf("%s: line count", c.name),
			fmt.tprintf("%d", len(got_lines)),
			fmt.tprintf("%d", len(want_lines)),
		)
		for i in 0 ..< min(len(got_lines), len(want_lines)) {
			expect_line(t, &m, c.name, got_lines[i], want_lines[i])
		}

		// No deflate stream: the same bytes as the oracle's
		want_bytes, want_err := os.read_entire_file(golden_path, context.temp_allocator)
		got_bytes, got_err := os.read_entire_file(path, context.temp_allocator)
		if want_err != nil || got_err != nil {
			testing.expectf(t, false, "%s: could not read the archives", c.name)
			continue
		}
		golden_header, header_err := header_try_from_bytes(want_bytes)
		if header_err != nil {
			testing.expectf(t, false, "%s: %s", c.name, error_text(header_err))
			continue
		}
		if golden_header.internal_compression == .None &&
		   (golden_header.tile_compression != .Gzip || golden_header.n_tile_contents == 0) {
			testing.expectf(t, bytes.equal(got_bytes, want_bytes), "%s: the archive differs from the crate's", c.name)
		}
	}
}

// The cases run in parts, each in its own test.
CASE_PARTS :: 3

@(test)
port__golden_writer__archives_match_pmtiles__part_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_cases(t, 0, CASE_PARTS)
}

@(test)
port__golden_writer__archives_match_pmtiles__part_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_cases(t, 1, CASE_PARTS)
}

@(test)
port__golden_writer__archives_match_pmtiles__part_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_cases(t, 2, CASE_PARTS)
}
