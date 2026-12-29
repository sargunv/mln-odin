#+test
#+private file
package mln_tools_bench

import "base:runtime"

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:thread"

import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_bench_workload "mln:tools/bench/workload"
import common "mln:tools/common"

// A path and its file's contents.
Snapshot_File :: struct {
	path:     string,
	contents: string,
}

// A manifest of `files`, which the caller frees with `manifest_destroy`, and a
// directory that holds them until the test ends.
snapshot :: proc(t: ^testing.T, files: []Snapshot_File) -> (manifest: mln_bench_workload.Manifest, dir: string) {
	dir = testkit.temp_dir(t)
	entries := serde_json.json_array()
	for entry in files {
		path, data := entry.path, entry.contents
		file := support.path_join(dir, path, context.temp_allocator)
		testing.expect_value(t, common.make_parent_directory(file), nil)
		testing.expect_value(t, os.write_entire_file(file, data), nil)
		hash: sha2.Context_256
		sha2.init_256(&hash)
		sha2.update(&hash, transmute([]u8)data)
		digest: [sha2.DIGEST_SIZE_256]u8
		sha2.final(&hash, digest[:])
		append(
			&entries.(serde_json.Array),
			serde_json.json_object(
				{"path", path},
				{"size", u64(len(data))},
				{"sha256", string(hex.encode(digest[:], context.temp_allocator))},
			),
		)
	}
	text := serde_json.json_object(
		{"snapshot", "test"},
		{"base_url", "https://example.com/test/"},
		{"tile_sets", serde_json.json_object()},
		{"files", entries},
	)
	defer serde_json.value_destroy(&text)
	err: Maybe(string)
	manifest, err = mln_bench_workload.manifest_parse(
		transmute([]u8)serde_json.to_string(text, context.temp_allocator),
	)
	testing.expect_value(t, err, nil)
	return manifest, dir
}

// The names in `dir`, sorted, in temp memory.
entries :: proc(t: ^testing.T, dir: string) -> []string {
	infos, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	testing.expect_value(t, err, nil)
	names := make([]string, len(infos), context.temp_allocator)
	for info, i in infos {
		names[i] = info.name
	}
	slice.sort(names)
	return names
}

@(rodata)
snapshot_files := [2]Snapshot_File{{"a.json", "{}"}, {"glyphs/Noto Sans Regular/0-255.pbf", "\x01\x02\x03"}}

// The file at `path` in `dir`, in temp memory.
read :: proc(t: ^testing.T, dir, path: string, loc := #caller_location) -> string {
	data, err := os.read_entire_file(support.path_join(dir, path, context.temp_allocator), context.temp_allocator)
	testing.expect_value(t, err, nil, loc = loc)
	return string(data)
}

@(test)
fixtures__tests__installs_a_snapshot_once_complete_and_then_leaves_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	manifest, source := snapshot(t, snapshot_files[:])
	defer mln_bench_workload.manifest_destroy(&manifest)
	root := testkit.temp_dir(t)
	origin := Fixtures_Origin(Fixtures_Origin_Directory(source))
	installed, err := install(&manifest, root, &origin)
	defer delete(installed)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, installed, support.path_join(root, manifest.hash, context.temp_allocator))
	testing.expect_value(t, read(t, installed, "glyphs/Noto Sans Regular/0-255.pbf"), "\x01\x02\x03")
	// No temporary directory stays behind.
	testing.expect(t, slice.equal(entries(t, root), []string{manifest.hash}))

	// An installed snapshot is never read from its origin again.
	testing.expect_value(t, os.remove(support.path_join(source, "a.json", context.temp_allocator)), nil)
	again, again_err := install(&manifest, root, &origin)
	defer delete(again)
	testing.expect_value(t, again_err, nil)
	testing.expect_value(t, again, installed)
}

@(test)
fixtures__tests__a_file_that_fails_its_checksum_installs_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	manifest, source := snapshot(t, snapshot_files[:])
	defer mln_bench_workload.manifest_destroy(&manifest)
	path := support.path_join(source, "a.json", context.temp_allocator)
	testing.expect_value(t, os.write_entire_file(path, "[]"), nil)
	root := testkit.temp_dir(t)
	origin := Fixtures_Origin(Fixtures_Origin_Directory(source))
	installed, err := install(&manifest, root, &origin)
	defer delete(installed)
	error, failed := err.?
	testing.expect(t, failed)
	testing.expect(t, strings.has_prefix(error, "a.json has 2 bytes with SHA-256 "), error)
	testing.expect_value(t, len(entries(t, root)), 0)
}

@(test)
fixtures__tests__a_missing_file_installs_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	manifest, source := snapshot(t, snapshot_files[:])
	defer mln_bench_workload.manifest_destroy(&manifest)
	testing.expect_value(t, os.remove(support.path_join(source, "a.json", context.temp_allocator)), nil)
	root := testkit.temp_dir(t)
	origin := Fixtures_Origin(Fixtures_Origin_Directory(source))
	installed, err := install(&manifest, root, &origin)
	defer delete(installed)
	testing.expect(t, err != nil)
	testing.expect_value(t, len(entries(t, root)), 0)
}

@(test)
fixtures__tests__installations_at_once_agree_on_one_directory :: proc(t: ^testing.T) {
	testkit.begin(t)
	// What each thread is given, and gives.
	Installation :: struct {
		manifest:  ^mln_bench_workload.Manifest,
		root:      string,
		source:    string,
		dir:       string, // Owned.
		err:       string, // Owned: "" for none.
		allocator: runtime.Allocator, // Of `dir` and `err`.
	}
	manifest, source := snapshot(t, snapshot_files[:])
	defer mln_bench_workload.manifest_destroy(&manifest)
	root := testkit.temp_dir(t)
	installations: [8]Installation
	threads: [8]^thread.Thread
	for &installation, i in installations {
		installation = {
			manifest  = &manifest,
			root      = root,
			source    = source,
			allocator = context.allocator,
		}
		threads[i] = thread.create_and_start_with_data(&installation, proc(data: rawptr) {
			installation := (^Installation)(data)
			context.allocator = installation.allocator
			origin := Fixtures_Origin(Fixtures_Origin_Directory(installation.source))
			err: Maybe(string)
			installation.dir, err = install(installation.manifest, installation.root, &origin)
			installation.err = strings.clone(err.? or_else "")
		})
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	defer for installation in installations {
		delete(installation.dir)
		delete(installation.err)
	}
	expected := support.path_join(root, manifest.hash, context.temp_allocator)
	for installation in installations {
		testing.expect_value(t, installation.err, "")
		testing.expect_value(t, installation.dir, expected)
	}
	testing.expect(t, slice.equal(entries(t, root), []string{manifest.hash}))
	testing.expect_value(t, read(t, installations[0].dir, "a.json"), "{}")
}

@(test)
fixtures__tests__urls_encode_each_segment :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	testing.expect_value(t, encode_segment("Noto Sans Regular"), "Noto%20Sans%20Regular")
	testing.expect_value(t, encode_segment("ofm@2x.png"), "ofm@2x.png")
}

// curl reads each URL and path from a quoted string of its configuration.
@(test)
port__fixtures__a_snapshot_installs_from_its_url :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Windows' file names have no `"` or `?`.
	QUOTED :: "a 'quoted' name.json" when ODIN_OS == .Windows else "a \"quoted\" name.json"
	ESCAPED :: "b/c d%20#.pbf" when ODIN_OS == .Windows else "b/c d%20#?.pbf"
	manifest, source := snapshot(t, {{QUOTED, "{}"}, {ESCAPED, "\x01\x02\x03"}})
	defer mln_bench_workload.manifest_destroy(&manifest)
	delete(manifest.base_url, manifest.allocator)
	manifest.base_url = strings.concatenate(
		{"file:///" when ODIN_OS == .Windows else "file://", source, "/"},
		manifest.allocator,
	)
	root := support.path_join(testkit.temp_dir(t), "a\\b", context.temp_allocator)
	context.allocator = context.temp_allocator
	origin := Fixtures_Origin(Fixtures_Origin_Url{})
	{
		installed, err := install(&manifest, root, &origin)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, read(t, installed, QUOTED), "{}")
		testing.expect_value(t, read(t, installed, ESCAPED), "\x01\x02\x03")
		testing.expect_value(t, os.remove_all(installed), nil)
	}
	testing.expect_value(t, os.remove(support.path_join(source, ESCAPED, context.temp_allocator)), nil)
	_, err := install(&manifest, root, &origin)
	error, failed := err.?
	testing.expect(t, failed)
	testing.expect(
		t,
		strings.has_prefix(error, fmt.tprintf("downloading the snapshot from %s failed (exit ", manifest.base_url)),
		error,
	)
	testing.expect_value(t, len(entries(t, root)), 0)
}
