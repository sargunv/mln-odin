#+test
#+private file
package mln_tools_bench_workload

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
snapshot__tests__a_missing_snapshot_names_the_command_that_installs_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	temp_dir, temp_dir_err := os.temp_directory(context.temp_allocator)
	if !testing.expect_value(t, temp_dir_err, nil) {
		return
	}
	root, root_err := os.join_path(
		{temp_dir, fmt.tprintf("mln-bench-workload-test-%d", os.get_pid())},
		context.temp_allocator,
	)
	if !testing.expect_value(t, root_err, nil) {
		return
	}
	snapshot, err := snapshot_find_in(manifest_current(), root)
	defer snapshot_destroy(&snapshot)
	error, failed := err.?
	if !testing.expect(t, failed, "an empty directory holds no snapshot") {
		return
	}
	testing.expect(t, strings.contains(error, "run `mise run bench:fixtures`"), error)
	testing.expect(t, strings.contains(error, root), error)
}

// A snapshot of `manifest_current` that is installed in a temporary directory
// and holds no file yet, and the path of its `styles/liberty.json`, in temp
// memory. Free the snapshot with `snapshot_destroy`.
installed :: proc(t: ^testing.T) -> (snapshot: Snapshot, liberty: string) {
	root := testkit.temp_dir(t)
	manifest := manifest_current()
	dir := support.path_join(root, manifest.hash, context.temp_allocator)
	styles := support.path_join(dir, "styles", context.temp_allocator)
	testing.expect_value(t, os.make_directory_all(styles), nil)
	err: Maybe(string)
	snapshot, err = snapshot_find_in(manifest, root)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, snapshot.dir, dir)
	testing.expect(t, snapshot.manifest == manifest)
	return snapshot, support.path_join(styles, "liberty.json", context.temp_allocator)
}

// The style of every path over each `liberty.json` is the oracle's, or fails
// with the oracle's text.
@(test)
port__snapshot__styles_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_text, read_err := os.read_entire_file(
		testkit.package_file("testdata/tool-bench-workload-01/styles.json"),
		context.temp_allocator,
	)
	if !testing.expect_value(t, read_err, nil) {
		return
	}
	golden, json_err := serde_json.from_slice(golden_text, context.temp_allocator)
	testing.expect(t, json_err == nil)
	snapshot, liberty := installed(t)
	defer snapshot_destroy(&snapshot)

	cases, _ := serde_json.value_index(golden, "cases").(serde_json.Array)
	testing.expect(t, len(cases) > 0)
	for case_ in cases {
		text, _ := serde_json.value_index(case_, "liberty").(string)
		testing.expect_value(t, os.write_entire_file(liberty, text), nil)
		for path in Path {
			expected := serde_json.value_index(serde_json.value_index(case_, "styles"), path_name(path))
			expected_style, _ := serde_json.value_index(expected, "ok").(string)
			expected_err, _ := serde_json.value_index(expected, "err").(string)
			style, err := path_style(path, &snapshot)
			defer delete(style)
			testing.expect_value(t, style, expected_style)
			testing.expect_value(t, err.? or_else "", expected_err)
		}
	}

	cjk, cjk_err := snapshot_style(&snapshot, .Cjk)
	defer delete(cjk)
	testing.expect_value(t, cjk_err, nil)
	testing.expect_value(t, cjk, serde_json.value_index(golden, "cjk").(string) or_else "")
	countries := snapshot_countries_identity_style(&snapshot)
	defer delete(countries)
	testing.expect_value(t, countries, serde_json.value_index(golden, "countries_identity").(string) or_else "")
	terrain := snapshot_terrain_source(&snapshot)
	defer serde_json.value_destroy(&terrain)
	testing.expect_value(
		t,
		serde_json.to_string(terrain, context.temp_allocator),
		serde_json.value_index(golden, "terrain_source").(string) or_else "",
	)
	earthquakes := snapshot_earthquakes_source(&snapshot)
	defer serde_json.value_destroy(&earthquakes)
	testing.expect_value(
		t,
		serde_json.to_string(earthquakes, context.temp_allocator),
		serde_json.value_index(golden, "earthquakes_source").(string) or_else "",
	)
}

@(test)
port__snapshot__a_file_that_is_gone_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	snapshot, liberty := installed(t)
	defer snapshot_destroy(&snapshot)
	bytes_, err := snapshot_read(&snapshot, "styles/liberty.json")
	defer delete(bytes_)
	testing.expect(t, bytes_ == nil)
	testing.expect_value(t, err.? or_else "", fmt.tprintf("%s: %s", liberty, testkit.MISSING_FILE_TEXT))
}

// The errors of reading a directory, a path that the manifest doesn't name, and
// a style that isn't UTF-8.
@(test)
port__snapshot__what_cannot_be_read_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	snapshot, liberty := installed(t)
	defer snapshot_destroy(&snapshot)

	testing.expect_value(t, os.write_entire_file(liberty, "{\"a\": \"\xff\"}"), nil)
	style, err := snapshot_globe_style(&snapshot)
	testing.expect_value(t, style, "")
	testing.expect_value(
		t,
		err.? or_else "",
		`the style is JSON: Error("invalid unicode code point", line: 1, column: 8)`,
	)

	testing.expect_value(t, os.remove(liberty), nil)
	testing.expect_value(t, os.make_directory(liberty), nil)
	style, err = snapshot_globe_style(&snapshot)
	testing.expect_value(t, style, "")
	directory := "Incorrect function. (os error 1)" when ODIN_OS == .Windows else "Is a directory (os error 21)"
	testing.expect_value(t, err.? or_else "", fmt.tprintf("%s: %s", liberty, directory))

	bytes_: [dynamic]u8
	bytes_, err = snapshot_read(&snapshot, `x"y`)
	testing.expect(t, bytes_ == nil)
	testing.expect_value(t, err.? or_else "", `the fixtures have no x"y`)
}

// The manifest names what the snapshot's procs end the program without: each
// tile set and file.
@(test)
port__snapshot__the_manifest_names_every_tile_set_and_file :: proc(t: ^testing.T) {
	testkit.begin(t)
	snapshot := Snapshot {
		manifest = manifest_current(),
	}
	archives := [Tiles]string {
		.Street     = "tiles/street.pmtiles",
		.Street_Mlt = "tiles/street-mlt.pmtiles",
		.World      = "tiles/world.pmtiles",
		.Cjk        = "tiles/cjk.pmtiles",
		.Flight     = "tiles/flight.pmtiles",
		.Terrain    = "tiles/terrain.pmtiles",
	}
	for archive, tiles in archives {
		testing.expect_value(t, snapshot_tile_set(&snapshot, tiles).archive, archive)
	}
	for file in ([]string{EARTHQUAKES, COUNTRIES}) {
		testing.expect(t, manifest_file(snapshot.manifest, file) != nil, file)
	}
}

// The calling test, `name`, run again in a process of its own, must die with
// `message`. A benchmark's build drops every `assert`, so what the message
// guards is checked by an `ensure`.
expect_child_panics :: proc(t: ^testing.T, name, message: string, loc := #caller_location) {
	child, ok := testkit.child_run(t, {name}, loc = loc)
	if !ok do return
	testing.expectf(t, !child.exited || child.exit_code != 0, "the child passed:\n%s", child.output, loc = loc)
	testing.expectf(t, strings.contains(child.output, message), "the child printed:\n%s", child.output, loc = loc)
}

@(test)
port__snapshot__the_path_of_a_file_it_does_not_name_panics :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.in_child_run() {
		expect_child_panics(t, #procedure, "the fixtures have no styles/none.json")
		return
	}
	snapshot := Snapshot {
		manifest = manifest_current(),
	}
	_ = snapshot_path(&snapshot, "styles/none.json", context.temp_allocator)
}

@(test)
port__snapshot__a_tile_set_it_does_not_name_panics :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.in_child_run() {
		expect_child_panics(t, #procedure, "no entry found for key")
		return
	}
	manifest, err := manifest_parse(
		transmute([]u8)string(
			`{"snapshot": "test", "base_url": "https://example.com/", "tile_sets": {}, "files": []}`,
		),
	)
	defer manifest_destroy(&manifest)
	testing.expect_value(t, err, nil)
	snapshot := Snapshot {
		manifest = &manifest,
	}
	_ = snapshot_tile_set(&snapshot, .Street)
}

@(test)
port__snapshot__an_area_without_a_center_on_the_earth_panics :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.in_child_run() {
		expect_child_panics(t, #procedure, "a coordinate")
		return
	}
	manifest, err := manifest_parse(
		transmute([]u8)string(
			`{"snapshot": "test", "base_url": "https://example.com/", ` +
			`"tile_sets": {"street": {"archive": "a", "area": [0, 90, 1, 92]}}, ` +
			`"files": [{"path": "a", "size": 1, "sha256": ""}]}`,
		),
	)
	defer manifest_destroy(&manifest)
	if !testing.expect_value(t, err, nil) do return
	snapshot := Snapshot {
		manifest = &manifest,
	}
	_ = snapshot_area_center(&snapshot, .Street)
}
