package mln_tools_bench

// The installed fixture snapshot, as scenarios read it: what
// `mln_bench_workload.Snapshot` reads, single tiles, and a file source that
// resolves the style's `asset://` URLs in it.
//
// A failure crashes, which fails the scenario's process (`Scenario`).

import "base:runtime"

import "core:fmt"
import "core:strings"

import mln_engine "mln:engine"
import "mln:support"
import pmtiles "mln:third_party/pmtiles"
import mln_bench_workload "mln:tools/bench/workload"

// The installed snapshot, which scenarios read through `Snapshot`'s procs: a
// `^Fixtures` is a `^mln_bench_workload.Snapshot` too. Free it with
// `fixtures_destroy`.
@(private)
Fixtures :: struct {
	using snapshot: mln_bench_workload.Snapshot, // Owned.
}

@(private)
fixtures_destroy :: proc(self: ^Fixtures) {
	mln_bench_workload.snapshot_destroy(&self.snapshot)
}

// The snapshot this harness's manifest names, which `bench`'s environment then
// records, so that runs on other fixtures get no comparison with this one.
// Crashes, failing the scenario, when the snapshot isn't installed. Returns
// memory from `allocator`; free it with `fixtures_destroy`.
@(private, require_results)
fixtures_open :: proc(bench: ^Bench, allocator := context.allocator) -> Fixtures {
	snapshot, err := mln_bench_workload.snapshot_find(allocator)
	if message, failed := err.?; failed {
		panic(message)
	}
	delete(bench.fixtures.? or_else "", bench.allocator)
	bench.fixtures = strings.clone(snapshot.manifest.hash, bench.allocator)
	return {snapshot}
}

// The tile `z`/`x`/`y` of `tiles`, decompressed: MVT or MLT bytes as a tile
// worker receives them. `ok` is false for a tile the set lacks. Crashes for an
// archive that can't be read, and a tile outside the world. Returns memory from
// `allocator`.
@(private, require_results)
fixtures_tile :: proc(
	self: ^Fixtures,
	tiles: mln_bench_workload.Tiles,
	z: u8,
	x, y: u32,
	allocator := context.allocator,
) -> (
	tile: [dynamic]u8,
	ok: bool,
) {
	archive := mln_bench_workload.snapshot_tile_set(self, tiles).archive
	path := mln_bench_workload.snapshot_path(self, archive, context.temp_allocator)
	reader, open_err := pmtiles.pm_tiles_reader_make_with_path(path, allocator)
	expect_archive(path, open_err)
	defer pmtiles.pm_tiles_reader_destroy(&reader)
	coord, coord_err := pmtiles.tile_coord_make(z, x, y)
	ensure(coord_err == nil, "a tile in the world")
	bytes_, err := pmtiles.pm_tiles_reader_get_tile_decompressed(
		&reader,
		pmtiles.tile_id_from_tile_coord(coord),
		allocator,
	)
	expect_archive(path, err)
	data := bytes_.? or_return
	return bytes_to_dynamic(data, allocator), true
}

// Crashes with the text of `err`, unless it is nil: what the reader of the
// archive at `path` returned.
@(private)
expect_archive :: proc(path: string, err: pmtiles.Pmt_Error) {
	if err == nil {
		return
	}
	b := strings.builder_make(context.temp_allocator)
	pmtiles.pmt_error_format(&b, err)
	fmt.panicf("%s: %s", path, strings.to_string(b))
}

// `data`, from `allocator`, as a full array of it. Takes ownership of `data`.
@(private, require_results)
bytes_to_dynamic :: proc(data: []u8, allocator: runtime.Allocator) -> [dynamic]u8 {
	array := runtime.Raw_Dynamic_Array {
		data      = raw_data(data),
		len       = len(data),
		cap       = len(data),
		allocator = allocator,
	}
	return transmute([dynamic]u8)array
}

// A file source that loads `asset://` URLs from the snapshot and local
// files on `pool`, and nothing from the network.
//
// Takes a handle of its own to `pool`. Returns a strong reference to memory
// from `allocator`; release it with `mln_engine.file_source_release`.
@(private, require_results)
fixtures_file_source :: proc(
	self: ^Fixtures,
	pool: ^mln_engine.Pool,
	allocator := context.allocator,
) -> ^mln_engine.File_Source {
	dir := self.dir
	_, ok := support.utf8_validate(transmute([]u8)dir)
	ensure(ok, "the fixtures' directory is UTF-8")
	builder_ := mln_engine.loader_builder(pool, allocator)
	builder_ = mln_engine.loader_builder_asset_path(builder_, dir)
	return &mln_engine.loader_builder_build(builder_).file_source
}
