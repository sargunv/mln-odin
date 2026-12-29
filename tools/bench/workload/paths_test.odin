#+test
#+private file
package mln_tools_bench_workload

import "core:fmt"
import "core:os"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

@(test)
paths__tests__a_tile_holds_its_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	Tile :: struct {
		z: u8,
		x: u32,
		y: u32,
	}
	for tile in ([]Tile{{0, 0, 0}, {14, 2620, 6332}, {6, 10, 24}}) {
		x, y := tile_at(tile.z, tile_center(tile.z, tile.x, tile.y))
		testing.expect_value(t, [2]u32{x, y}, [2]u32{tile.x, tile.y})
	}
}

@(test)
paths__tests__paths_name_themselves :: proc(t: ^testing.T) {
	testkit.begin(t)
	for path in Path {
		parsed, err := path_parse(path_name(path))
		testing.expect_value(t, err, nil)
		testing.expect_value(t, parsed, path)
	}
	_, err := path_parse("moon")
	testing.expect(t, err != nil)
}

// Every 7th camera of each path is the oracle's, bit for bit.
@(test)
port__paths__cameras_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden, read_err := os.read_entire_file(
		testkit.package_file("testdata/tool-bench-workload-01/cameras.txt"),
		context.temp_allocator,
	)
	if !testing.expect_value(t, read_err, nil) {
		return
	}
	// A snapshot whose manifest is all that the cameras read.
	snapshot := Snapshot {
		manifest = manifest_current(),
	}
	checked := 0
	rest := string(golden)
	for line in support.lines_next(&rest) {
		path_text, after_path, _ := support.split_once(line, " ")
		frame_text, expected, _ := support.split_once(after_path, " ")
		path, path_err := path_parse(path_text)
		testing.expect_value(t, path_err, nil)
		frame, frame_ok := support.parse_int(int, frame_text)
		testing.expect(t, frame_ok)
		camera := path_camera(path, &snapshot)
		options := path_camera_call(camera, frame)
		center := options.center.? or_else {}
		bits :: proc(value: Maybe(f64)) -> string {
			number, ok := value.?
			return fmt.tprintf("%016x", transmute(u64)number) if ok else "-"
		}
		actual := fmt.tprintf(
			"%016x %016x %s %s %s",
			transmute(u64)center.lat,
			transmute(u64)center.lon,
			bits(options.zoom),
			bits(options.bearing),
			bits(options.pitch),
		)
		testing.expectf(
			t,
			testkit.golden_text(actual, expected),
			"%s frame %d: %s, Rust %s",
			path_text,
			frame,
			actual,
			expected,
		)
		options.center, options.zoom, options.bearing, options.pitch = nil, nil, nil, nil
		testing.expect(t, options == {}, path_text)
		checked += 1
	}
	testing.expect(t, checked >= len(Path))
}

// `MAX_PITCH` is the steepest pitch of every path's frames.
@(test)
port__paths__no_path_tilts_past_the_maximum :: proc(t: ^testing.T) {
	testkit.begin(t)
	snapshot := Snapshot {
		manifest = manifest_current(),
	}
	steepest: f64
	for path in Path {
		camera := path_camera(path, &snapshot)
		for frame in 0 ..< FRAMES {
			steepest = max(steepest, path_camera_call(camera, frame).pitch.? or_else 0)
		}
	}
	testing.expect_value(t, steepest, MAX_PITCH)
}

@(test)
port__paths__an_unknown_path_names_every_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := path_parse("mo\"on")
	testing.expect_value(
		t,
		err.? or_else "",
		`no camera path "mo\"on": street, overzoom, globe, identity, antimeridian, earthquakes, terrain, terrain-3d, ` +
		`labels, buildings, buildings-globe, buildings-vertical-perspective`,
	)
}
